-- ============================================================
-- ElliMate tests for migration 004
-- Chores (permissions, completion, recurrence without duplicates),
-- chat edit / soft delete ownership, admin roommate profiles.
--
-- Run after all migrations. Everything is rolled back at the end.
-- ============================================================

BEGIN;

DO $$
DECLARE
  v_admin UUID := gen_random_uuid();
  v_bob   UUID := gen_random_uuid();
  v_cara  UUID := gen_random_uuid();
  v_dan   UUID := gen_random_uuid();
  v_apt   UUID;
  v_apt2  UUID;
  v_code  TEXT;
  v_chore UUID;
  v_chore2 UUID;
  v_series UUID;
  v_msg   UUID;
  v_count INT;
  v_ok    BOOLEAN;
  v_json  JSONB;
  v_text  TEXT;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 004 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_admin, 'admin4@test.com', '{"name":"Ada Admin"}'),
    (v_bob,   'bob4@test.com',   '{"name":"Bob"}'),
    (v_cara,  'cara4@test.com',  '{"name":"Cara"}'),
    (v_dan,   'dan4@test.com',   '{"name":"Dan"}');

  SET LOCAL ROLE authenticated;

  -- Apartment 1: Ada (admin) + Bob. Apartment 2: Cara (admin) + Dan.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_apt := (public.create_apartment_with_admin('Flat A', NULL, '', NULL) ->> 'id')::UUID;
  RESET ROLE; -- (009: only admins read the code, through get_invite_info)
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_apt2 := (public.create_apartment_with_admin('Flat B', NULL, '', NULL) ->> 'id')::UUID;
  RESET ROLE; -- (009: only admins read the code, through get_invite_info)
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt2;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);

  -- ----------------------------------------------------------
  -- TEST 1: admin creates a chore assigned to a member
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  INSERT INTO public.chores (apartment_id, title, description, category, assigned_to, due_date, due_time, status, created_by)
  VALUES (v_apt, '  Clean kitchen ', 'Wipe counters', 'kitchen_cleaning', v_bob, CURRENT_DATE + 1, '18:00', 'completed', v_bob)
  RETURNING id INTO v_chore;
  IF NOT EXISTS (
    SELECT 1 FROM public.chores
    WHERE id = v_chore AND title = 'Clean kitchen' AND created_by = v_admin AND status = 'pending'
  ) THEN
    RAISE EXCEPTION 'FAIL [1]: chore not created as expected (creator/status must be forced).';
  END IF;
  RAISE NOTICE 'PASS [1]: Admin created a chore; creator and status are set by the server.';

  -- ----------------------------------------------------------
  -- TEST 2: the assignee is notified, the admin is not
  -- ----------------------------------------------------------
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE user_id = v_bob AND type = 'chore' AND data ->> 'chore_id' = v_chore::TEXT;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [2]: assignee got % notifications.', v_count; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE user_id = v_admin AND type = 'chore';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [2]: creator notified about own chore.'; END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [2]: Assignee notified about the new chore.';

  -- ----------------------------------------------------------
  -- TEST 3: cannot assign to someone outside the apartment
  -- ----------------------------------------------------------
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chores (apartment_id, title, assigned_to, due_date)
    VALUES (v_apt, 'Bad', v_dan, CURRENT_DATE);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%assignee_not_member%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: chore assigned to a non-member.'; END IF;
  RAISE NOTICE 'PASS [3]: Assignee must belong to the apartment.';

  -- ----------------------------------------------------------
  -- TEST 4: member sees the chore; other apartments do not
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.chores WHERE id = v_chore AND assigned_to = v_bob;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [4]: member cannot see assigned chore.'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.chores WHERE apartment_id = v_apt;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [4]: outsider can see chores.'; END IF;
  RAISE NOTICE 'PASS [4]: Members see their apartment chores; outsiders see none.';

  -- ----------------------------------------------------------
  -- TEST 5: member cannot create, edit, reassign or delete chores
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chores (apartment_id, title, due_date) VALUES (v_apt, 'Sneaky', CURRENT_DATE);
  EXCEPTION WHEN insufficient_privilege THEN
    v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [5]: member created a chore.'; END IF;

  UPDATE public.chores SET title = 'Hacked', assigned_to = NULL WHERE id = v_chore;
  DELETE FROM public.chores WHERE id = v_chore;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.chores WHERE id = v_chore AND title = 'Clean kitchen' AND assigned_to = v_bob) THEN
    RAISE EXCEPTION 'FAIL [5]: member edited or deleted a chore.';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [5]: Members cannot create, edit, reassign or delete chores.';

  -- ----------------------------------------------------------
  -- TEST 6: assignee marks it completed; admin sees it + is notified
  -- ----------------------------------------------------------
  v_json := public.set_chore_completed(v_chore, TRUE);
  IF v_json ->> 'status' <> 'completed' OR (v_json ->> 'completed_by')::UUID <> v_bob THEN
    RAISE EXCEPTION 'FAIL [6]: completion not recorded: %', v_json;
  END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.chores WHERE id = v_chore AND status = 'completed';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: admin does not see completion.'; END IF;
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE user_id = v_admin AND type = 'chore' AND title = 'Chore completed';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: admin not notified of completion.'; END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [6]: Member completed the chore; admin sees it and is notified.';

  -- ----------------------------------------------------------
  -- TEST 7: completion rights (someone else's chore / everyone's /
  --         other apartment)
  -- ----------------------------------------------------------
  INSERT INTO public.chores (apartment_id, title, assigned_to, due_date)
  VALUES (v_apt, 'Admin only chore', v_admin, CURRENT_DATE) RETURNING id INTO v_chore2;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.set_chore_completed(v_chore2, TRUE);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%not_your_chore%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [7]: member completed a chore assigned to someone else.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.set_chore_completed(v_chore2, TRUE);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%chore_not_found%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [7]: outsider completed a chore.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  INSERT INTO public.chores (apartment_id, title, assigned_to, due_date)
  VALUES (v_apt, 'Everyone chore', NULL, CURRENT_DATE) RETURNING id INTO v_chore2;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_json := public.set_chore_completed(v_chore2, TRUE);
  IF v_json ->> 'status' <> 'completed' THEN RAISE EXCEPTION 'FAIL [7]: member could not complete shared chore.'; END IF;
  RAISE NOTICE 'PASS [7]: Only the assignee (or anyone, for shared chores, or an admin) can complete.';

  -- ----------------------------------------------------------
  -- TEST 8: recurring chores never duplicate
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  INSERT INTO public.chores (apartment_id, title, assigned_to, due_date, recurrence)
  VALUES (v_apt, 'Take out bins', v_bob, CURRENT_DATE, 'weekly')
  RETURNING id, series_id INTO v_chore, v_series;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  PERFORM public.set_chore_completed(v_chore, TRUE);
  PERFORM public.set_chore_completed(v_chore, FALSE);
  PERFORM public.set_chore_completed(v_chore, TRUE);
  PERFORM public.refresh_chore_schedule(v_apt, CURRENT_DATE);
  PERFORM public.refresh_chore_schedule(v_apt, CURRENT_DATE);

  SELECT COUNT(*) INTO v_count FROM public.chores WHERE series_id = v_series;
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [8]: weekly series has % instances (expected 2).', v_count; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.chores
    WHERE series_id = v_series AND due_date = CURRENT_DATE + 7 AND status = 'pending' AND assigned_to = v_bob
  ) THEN
    RAISE EXCEPTION 'FAIL [8]: next weekly instance not created for next week.';
  END IF;

  -- Overdue daily chore rolls forward once, to today
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  INSERT INTO public.chores (apartment_id, title, due_date, recurrence)
  VALUES (v_apt, 'Sweep hall', CURRENT_DATE - 3, 'daily')
  RETURNING series_id INTO v_series;
  PERFORM public.refresh_chore_schedule(v_apt, CURRENT_DATE);
  PERFORM public.refresh_chore_schedule(v_apt, CURRENT_DATE);
  SELECT COUNT(*) INTO v_count FROM public.chores WHERE series_id = v_series;
  IF v_count <> 2 OR NOT EXISTS (
    SELECT 1 FROM public.chores WHERE series_id = v_series AND due_date = CURRENT_DATE
  ) THEN
    RAISE EXCEPTION 'FAIL [8]: overdue daily chore produced % instances.', v_count;
  END IF;

  -- Monthly
  INSERT INTO public.chores (apartment_id, title, due_date, recurrence)
  VALUES (v_apt, 'Deep clean', DATE '2030-01-31', 'monthly')
  RETURNING id, series_id INTO v_chore, v_series;
  PERFORM public.set_chore_completed(v_chore, TRUE);
  IF NOT EXISTS (SELECT 1 FROM public.chores WHERE series_id = v_series AND due_date = DATE '2030-02-28') THEN
    RAISE EXCEPTION 'FAIL [8]: monthly recurrence wrong.';
  END IF;

  -- Generated instances are not announced
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE type = 'chore' AND title LIKE 'New chore: Take out bins%';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [8]: recurring instances sent % notifications.', v_count; END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [8]: Recurring chores (daily/weekly/monthly) never duplicate.';

  -- ----------------------------------------------------------
  -- TEST 9: admin edits and reassigns; assignee notified
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  INSERT INTO public.chores (apartment_id, title, assigned_to, due_date)
  VALUES (v_apt, 'Mop floor', v_admin, CURRENT_DATE + 2) RETURNING id INTO v_chore;
  UPDATE public.chores SET title = 'Mop all floors', assigned_to = v_bob, category = 'mopping' WHERE id = v_chore;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.chores WHERE id = v_chore AND title = 'Mop all floors' AND assigned_to = v_bob) THEN
    RAISE EXCEPTION 'FAIL [9]: admin edit failed.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title = 'Chore assigned to you: Mop all floors') THEN
    RAISE EXCEPTION 'FAIL [9]: reassignment not notified.';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [9]: Admin can edit and reassign chores.';

  -- ----------------------------------------------------------
  -- TEST 10: chat - owner edits; others cannot
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  INSERT INTO public.chat_messages (apartment_id, user_id, message)
  VALUES (v_apt, v_bob, 'Hello flat') RETURNING id INTO v_msg;

  v_json := public.edit_chat_message(v_msg, '  Hello everyone  ');
  IF v_json ->> 'message' <> 'Hello everyone' OR v_json ->> 'edited_at' IS NULL THEN
    RAISE EXCEPTION 'FAIL [10]: edit not saved: %', v_json;
  END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  SELECT message INTO v_text FROM public.chat_messages WHERE id = v_msg;
  IF v_text <> 'Hello everyone' THEN RAISE EXCEPTION 'FAIL [10]: roommate does not see edit.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.edit_chat_message(v_msg, 'Admin was here');
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%not_your_message%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [10]: admin edited another user''s message.'; END IF;

  UPDATE public.chat_messages SET message = 'direct' WHERE id = v_msg;
  RESET ROLE;
  SELECT message INTO v_text FROM public.chat_messages WHERE id = v_msg;
  IF v_text <> 'Hello everyone' THEN RAISE EXCEPTION 'FAIL [10]: direct UPDATE bypassed ownership.'; END IF;
  SELECT message INTO v_text FROM public.notifications
  WHERE user_id = v_admin AND type = 'chat' AND data ->> 'message_id' = v_msg::TEXT;
  IF v_text <> 'Hello everyone' THEN RAISE EXCEPTION 'FAIL [10]: notification copy not updated (%).', v_text; END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [10]: Only the sender can edit; roommates see the edited text.';

  -- ----------------------------------------------------------
  -- TEST 11: chat - owner soft-deletes; others cannot
  -- ----------------------------------------------------------
  -- (From 006 an apartment admin may also delete members' messages; that
  --  is tested in 007_*. Someone outside the apartment never can.)
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.delete_chat_message(v_msg);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%not_your_message%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [11]: outsider deleted a message.'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);

  DELETE FROM public.chat_messages WHERE id = v_msg;  -- no DELETE policy: no-op
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  DELETE FROM public.chat_messages WHERE id = v_msg;  -- not even the owner
  SELECT COUNT(*) INTO v_count FROM public.chat_messages WHERE id = v_msg;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [11]: message hard-deleted.'; END IF;

  v_json := public.delete_chat_message(v_msg);
  IF v_json ->> 'deleted_at' IS NULL OR v_json ->> 'message' <> '' THEN
    RAISE EXCEPTION 'FAIL [11]: soft delete wrong: %', v_json;
  END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  SELECT message INTO v_text FROM public.chat_messages WHERE id = v_msg AND deleted_at IS NOT NULL;
  IF v_text IS DISTINCT FROM '' THEN RAISE EXCEPTION 'FAIL [11]: deleted content still readable.'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE data ->> 'message_id' = v_msg::TEXT;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [11]: notification copy of deleted message remains.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.edit_chat_message(v_msg, 'resurrect');
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%message_deleted%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [11]: deleted message was edited.'; END IF;

  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chat_messages (apartment_id, user_id, message, edited_at)
    VALUES (v_apt, v_bob, 'fake edited', NOW());
  EXCEPTION WHEN insufficient_privilege THEN
    v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [11]: pre-edited message inserted.'; END IF;
  RAISE NOTICE 'PASS [11]: Only the sender can delete; content is erased for everyone.';

  -- ----------------------------------------------------------
  -- TEST 12: roommate profiles
  -- ----------------------------------------------------------
  INSERT INTO public.profile_contact (user_id, phone) VALUES (v_bob, '+234 801 234 5678');

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.profile_contact WHERE user_id = v_bob;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [12]: contact table readable by others.'; END IF;

  v_json := public.get_roommate_profile(v_bob);
  IF v_json ->> 'name' <> 'Bob' OR v_json ->> 'email' <> 'bob4@test.com'
     OR v_json ->> 'phone' <> '+234 801 234 5678' OR v_json ->> 'role' <> 'member'
     OR v_json ->> 'joined_at' IS NULL OR v_json ->> 'apartment_name' <> 'Flat A'
     OR (v_json ->> 'chores_completed')::INT < 1 THEN
    RAISE EXCEPTION 'FAIL [12]: admin profile view wrong: %', v_json;
  END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.get_roommate_profile(v_dan);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%unauthorized%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [12]: admin viewed a profile from another apartment.'; END IF;

  -- Regular members: 004 refused them; from 005 they may open the
  -- directory profile but never see details shared with admins only.
  INSERT INTO public.profile_contact (user_id, phone) VALUES (v_admin, '+234 700 000 0000');
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    v_json := public.get_roommate_profile(v_admin);
    v_ok := v_json ->> 'phone' IS NULL;  -- 005+: admins-only phone hidden
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%unauthorized%';  -- 004: refused outright
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [12]: regular member saw admin-only details.'; END IF;

  -- Members keep their normal access (name/avatar of roommates)
  SELECT COUNT(*) INTO v_count FROM public.profiles WHERE id IN (v_admin, v_bob);
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [12]: member lost normal profile access.'; END IF;
  RAISE NOTICE 'PASS [12]: Admins see roommate profiles (incl. phone) only in their apartment.';

  -- ----------------------------------------------------------
  -- TEST 13: removed member's pending chores become shared
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  PERFORM public.remove_apartment_member(v_apt, v_bob);
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.chores
  WHERE apartment_id = v_apt AND assigned_to = v_bob AND status = 'pending';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [13]: removed member still owns % chores.', v_count; END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [13]: Removing a roommate unassigns their pending chores.';

  -- ----------------------------------------------------------
  -- TEST 14: last member leaving deletes apartment and its chores
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  PERFORM public.leave_apartment();
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.chores WHERE apartment_id = v_apt;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [14]: chores left behind (%).', v_count; END IF;
  RAISE NOTICE 'PASS [14]: Deleting an apartment removes its chores cleanly.';

  RAISE NOTICE '=== ALL 004 TESTS PASSED ===';
END $$;

ROLLBACK;
