-- ============================================================
-- ElliMate tests for migration 005 (Phase A extensions)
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
  v_cat   UUID;
  v_chore UUID;
  v_series UUID;
  v_msg   UUID;
  v_reply UUID;
  v_json  JSONB;
  v_count INT;
  v_ok    BOOLEAN;
  v_text  TEXT;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 005 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_admin, 'admin5@test.com', '{"name":"Ada"}'),
    (v_bob,   'bob5@test.com',   '{"name":"Bob"}'),
    (v_cara,  'cara5@test.com',  '{"name":"Cara"}'),
    (v_dan,   'dan5@test.com',   '{"name":"Dan"}');

  SET LOCAL ROLE authenticated;

  -- Flat A: Ada (admin), Bob, Cara. Flat B: Dan (admin).
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_apt := (public.create_apartment_with_admin('Flat A', NULL, '', NULL) ->> 'id')::UUID;
  RESET ROLE; -- (009: only admins read the code, through get_invite_info)
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  v_apt2 := (public.create_apartment_with_admin('Flat B', NULL, '', NULL) ->> 'id')::UUID;

  -- ----------------------------------------------------------
  -- TEST 1: custom categories (admins only, per apartment)
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  INSERT INTO public.chore_categories (apartment_id, name, created_by)
  VALUES (v_apt, 'Balcony', v_admin) RETURNING id INTO v_cat;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chore_categories (apartment_id, name, created_by) VALUES (v_apt, 'Sneaky', v_bob);
  EXCEPTION WHEN insufficient_privilege THEN v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [1]: member created a category.'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.chore_categories WHERE apartment_id = v_apt;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [1]: member cannot see categories.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.chore_categories WHERE apartment_id = v_apt;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [1]: outsider sees categories.'; END IF;
  RAISE NOTICE 'PASS [1]: Admins manage custom categories; members read them.';

  -- ----------------------------------------------------------
  -- TEST 2: save_chore with several assignees + custom category
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_json := public.save_chore(
    p_apartment_id => v_apt, p_title => 'Clean balcony', p_due_date => CURRENT_DATE,
    p_custom_category_id => v_cat, p_assignees => ARRAY[v_bob, v_cara, v_bob],
    p_recurrence => 'weekly', p_recurrence_interval => 2);
  v_chore := (v_json ->> 'id')::UUID;
  v_series := (v_json ->> 'series_id')::UUID;
  IF v_json ->> 'category' <> 'custom' OR jsonb_array_length(v_json -> 'chore_assignees') <> 2
     OR (v_json ->> 'recurrence_interval')::INT <> 2 THEN
    RAISE EXCEPTION 'FAIL [2]: save_chore result wrong: %', v_json;
  END IF;
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE type = 'chore' AND title = 'New chore: Clean balcony' AND user_id IN (v_bob, v_cara);
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [2]: % assignees notified (expected 2).', v_count; END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [2]: Admin assigned a chore to several members; both notified.';

  -- ----------------------------------------------------------
  -- TEST 3: only admins can save chores; categories from other
  --         apartments and outsiders as assignees are rejected
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.save_chore(p_apartment_id => v_apt, p_title => 'x', p_due_date => CURRENT_DATE);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%unauthorized%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: member saved a chore.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.save_chore(p_apartment_id => v_apt, p_title => 'x', p_due_date => CURRENT_DATE,
                              p_assignees => ARRAY[v_dan]);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%assignee_not_member%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: outsider assigned.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.save_chore(p_apartment_id => v_apt2, p_title => 'x', p_due_date => CURRENT_DATE,
                              p_custom_category_id => v_cat);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%invalid_category%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: foreign category accepted.'; END IF;

  -- Members cannot write assignees directly
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chore_assignees (chore_id, user_id) VALUES (v_chore, v_bob);
  EXCEPTION WHEN insufficient_privilege THEN v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: direct assignee write allowed.'; END IF;
  RAISE NOTICE 'PASS [3]: Only admins save chores; bad assignees/categories rejected.';

  -- ----------------------------------------------------------
  -- TEST 4: completion rights with several assignees
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_json := public.save_chore(p_apartment_id => v_apt, p_title => 'Bob only',
                              p_due_date => CURRENT_DATE, p_assignees => ARRAY[v_bob]);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.set_chore_completed((v_json ->> 'id')::UUID, TRUE);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%not_your_chore%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [4]: non-assignee completed.'; END IF;

  -- Cara is one of the balcony assignees
  v_json := public.set_chore_completed(v_chore, TRUE);
  IF v_json ->> 'status' <> 'completed' THEN RAISE EXCEPTION 'FAIL [4]: assignee could not complete.'; END IF;
  RAISE NOTICE 'PASS [4]: Any listed assignee (and only they) can complete.';

  -- ----------------------------------------------------------
  -- TEST 5: custom interval + assignees copied, no duplicates
  -- ----------------------------------------------------------
  PERFORM public.set_chore_completed(v_chore, FALSE);
  PERFORM public.set_chore_completed(v_chore, TRUE);
  PERFORM public.refresh_chore_schedule(v_apt, CURRENT_DATE);
  SELECT COUNT(*) INTO v_count FROM public.chores WHERE series_id = v_series;
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [5]: series has % instances.', v_count; END IF;
  SELECT id INTO v_chore FROM public.chores WHERE series_id = v_series AND due_date = CURRENT_DATE + 14;
  IF v_chore IS NULL THEN RAISE EXCEPTION 'FAIL [5]: "every 2 weeks" not honoured.'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.chore_assignees WHERE chore_id = v_chore;
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [5]: assignees not copied (%).', v_count; END IF;
  RAISE NOTICE 'PASS [5]: Every-2-weeks chore repeats once, with its assignees.';

  -- ----------------------------------------------------------
  -- TEST 6: completion history (undo is recorded, rows are read-only)
  -- ----------------------------------------------------------
  SELECT COUNT(*) INTO v_count FROM public.chore_completions
  WHERE series_id = v_series AND undone_at IS NULL;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: % live completions (expected 1).', v_count; END IF;
  SELECT COUNT(*) INTO v_count FROM public.chore_completions
  WHERE series_id = v_series AND undone_at IS NOT NULL;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: undo not recorded.'; END IF;

  UPDATE public.chore_completions SET completed_by = v_cara WHERE series_id = v_series;
  DELETE FROM public.chore_completions WHERE series_id = v_series;
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.chore_completions WHERE series_id = v_series;
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [6]: history was modified.'; END IF;
  SET LOCAL ROLE authenticated;

  -- History survives deleting the chore
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  DELETE FROM public.chores WHERE series_id = v_series;
  SELECT COUNT(*) INTO v_count FROM public.chore_completions WHERE series_id = v_series AND title = 'Clean balcony';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [6]: history lost on delete.'; END IF;
  RAISE NOTICE 'PASS [6]: Completion history is kept, read-only, and survives deletion.';

  -- ----------------------------------------------------------
  -- TEST 7: chat replies and photos
  -- ----------------------------------------------------------
  -- (Everything in this test shares one NOW(); backdate joining so
  --  "newer than when you joined" is meaningful for unread counts.)
  RESET ROLE;
  UPDATE public.apartment_members SET joined_at = NOW() - INTERVAL '1 hour' WHERE apartment_id = v_apt;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  INSERT INTO public.chat_messages (apartment_id, user_id, message)
  VALUES (v_apt, v_bob, 'Who took my milk?') RETURNING id INTO v_msg;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  INSERT INTO public.chat_messages (apartment_id, user_id, message, reply_to_id)
  VALUES (v_apt, v_cara, 'Sorry, will replace it', v_msg) RETURNING id INTO v_reply;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title = 'Cara replied to you') THEN
    RAISE EXCEPTION 'FAIL [7]: reply notification missing.';
  END IF;
  SET LOCAL ROLE authenticated;

  -- Photo-only message in own folder is fine; someone else's folder is not
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  INSERT INTO public.chat_messages (apartment_id, user_id, message, image_path)
  VALUES (v_apt, v_cara, '', v_apt::TEXT || '/' || v_cara::TEXT || '/p1.jpg') RETURNING id INTO v_msg;
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chat_messages (apartment_id, user_id, message, image_path)
    VALUES (v_apt, v_cara, '', v_apt::TEXT || '/' || v_bob::TEXT || '/p2.jpg');
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%invalid_image%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [7]: photo path outside own folder accepted.'; END IF;

  -- Reply to a message from another apartment is rejected
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chat_messages (apartment_id, user_id, message, reply_to_id)
    VALUES (v_apt2, v_dan, 'peek', v_reply);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%invalid_reply%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [7]: cross-apartment reply accepted.'; END IF;

  -- Storage: member sees the photo; outsider does not; after delete nobody else does
  RESET ROLE;
  INSERT INTO storage.objects (bucket_id, name) VALUES ('chat-images', v_apt::TEXT || '/' || v_cara::TEXT || '/p1.jpg');
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'chat-images';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [7]: member cannot see chat photo.'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'chat-images';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [7]: outsider sees chat photo.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_json := public.delete_chat_message(v_msg);
  IF v_json ->> 'image_path' IS NOT NULL THEN RAISE EXCEPTION 'FAIL [7]: photo not detached.'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'chat-images';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [7]: deleted photo still readable.'; END IF;
  RAISE NOTICE 'PASS [7]: Replies and photos work and stay inside the apartment.';

  -- ----------------------------------------------------------
  -- TEST 8: read receipts and unread counts
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_count := public.get_chat_unread_count(v_apt);
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [8]: Bob unread = % (expected 1).', v_count; END IF;
  PERFORM public.mark_chat_read(v_apt);
  IF public.get_chat_unread_count(v_apt) <> 0 THEN RAISE EXCEPTION 'FAIL [8]: unread not cleared.'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE user_id = v_bob AND type = 'chat' AND NOT is_read;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [8]: chat notifications not marked read.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  -- (since 009 the private read position is visible to its owner only;
  --  roommates see the shareable receipt in chat_receipts)
  SELECT COUNT(*) INTO v_count FROM public.chat_receipts WHERE apartment_id = v_apt AND user_id = v_bob AND read_at IS NOT NULL;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [8]: roommate cannot see read receipt.'; END IF;
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chat_reads (apartment_id, user_id) VALUES (v_apt, v_bob);
  EXCEPTION WHEN insufficient_privilege THEN v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [8]: read receipt forged.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.chat_reads WHERE apartment_id = v_apt;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [8]: outsider sees read receipts.'; END IF;
  IF public.get_chat_unread_count(v_apt) <> 0 THEN RAISE EXCEPTION 'FAIL [8]: outsider unread count leaks.'; END IF;
  RAISE NOTICE 'PASS [8]: Read receipts and unread counts are correct and private.';

  -- ----------------------------------------------------------
  -- TEST 9: profile privacy choices
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  INSERT INTO public.profile_contact (user_id, phone, phone_visibility, bio, bio_visibility)
  VALUES (v_bob, '+234 801 000 0000', 'admins', 'Night-shift nurse', 'members');

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_json := public.get_roommate_profile(v_bob);
  IF v_json ->> 'phone' IS NOT NULL OR v_json ->> 'bio' <> 'Night-shift nurse' THEN
    RAISE EXCEPTION 'FAIL [9]: member view wrong: %', v_json;
  END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_json := public.get_roommate_profile(v_bob);
  IF v_json ->> 'phone' <> '+234 801 000 0000' THEN RAISE EXCEPTION 'FAIL [9]: admin cannot see shared phone.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  UPDATE public.profile_contact SET phone_visibility = 'private' WHERE user_id = v_bob;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_json := public.get_roommate_profile(v_bob);
  IF v_json ->> 'phone' IS NOT NULL THEN RAISE EXCEPTION 'FAIL [9]: private phone shown to admin.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.get_roommate_profile(v_bob);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%unauthorized%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [9]: outsider opened a profile.'; END IF;
  RAISE NOTICE 'PASS [9]: Members control who sees their phone and bio.';

  RAISE NOTICE '=== ALL 005 TESTS PASSED ===';
END $$;

ROLLBACK;
