-- ============================================================
-- ElliMate tests for migration 003
-- Notifications, preferences, one-apartment rule, leave/remove,
-- timezone-aware booking, reminders and account deletion.
--
-- Run after all migrations. Everything is rolled back at the end.
-- ============================================================

BEGIN;

DO $$
DECLARE
  v_admin UUID := gen_random_uuid();
  v_bob   UUID := gen_random_uuid();
  v_cara  UUID := gen_random_uuid();
  v_apt   UUID;
  v_apt2  UUID;
  v_code  TEXT;
  v_booking JSONB;
  v_count INT;
  v_text  TEXT;
  v_ok    BOOLEAN;
  v_start TIMESTAMP;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 003 TEST SUITE ===';

  -- Users are created through auth.users so the signup trigger runs
  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_admin, 'admin@test.com', '{"name":"Ada Admin"}'),
    (v_bob,   'bob@test.com',   '{"name":"Bob"}'),
    (v_cara,  'cara@test.com',  '{"name":"Cara"}');

  -- ----------------------------------------------------------
  -- TEST 1: create apartment, server generates code when needed
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_apt := (public.create_apartment_with_admin('Flat 1', NULL, '', NULL) ->> 'id')::UUID;
  RESET ROLE; -- (009: only admins read the code, through get_invite_info)
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt;
  SET LOCAL ROLE authenticated;
  IF v_code IS NULL OR length(v_code) NOT IN (6, 8) THEN  -- 8 since 009
    RAISE EXCEPTION 'FAIL [1]: server did not generate an invite code (%).', v_code;
  END IF;
  RAISE NOTICE 'PASS [1]: Apartment created with server-generated invite code.';

  -- ----------------------------------------------------------
  -- TEST 2: a user cannot be in two apartments
  -- ----------------------------------------------------------
  v_ok := FALSE;
  BEGIN
    PERFORM public.create_apartment_with_admin('Flat 2', NULL, 'ZZZZZZ', NULL);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%already_in_apartment%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [2]: second apartment allowed.'; END IF;
  RAISE NOTICE 'PASS [2]: One apartment per user enforced on create.';

  -- ----------------------------------------------------------
  -- TEST 3: joining notifies existing members
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  PERFORM public.join_apartment_by_code(lower(v_code), NULL);

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE user_id = v_admin AND type = 'system' AND message LIKE 'Bob joined%';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [3]: join notification count = %', v_count; END IF;
  RAISE NOTICE 'PASS [3]: Members are notified when someone joins.';

  -- ----------------------------------------------------------
  -- TEST 4: chat message notifies others (not the sender),
  --         respecting the chat_messages preference
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code, NULL);
  UPDATE public.notification_preferences SET chat_messages = FALSE WHERE user_id = v_cara;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  INSERT INTO public.chat_messages (apartment_id, user_id, message)
  VALUES (v_apt, v_admin, 'Hello roommates');

  -- Read the inboxes as their owners (RLS)
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'chat';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [4]: Bob chat notifications = %', v_count; END IF;
  SELECT title INTO v_text FROM public.notifications WHERE type = 'chat';
  IF v_text <> 'Ada Admin' THEN RAISE EXCEPTION 'FAIL [4]: title = %', v_text; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  -- Muted category (migration 010): kept in the in-app history, no push
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'chat' AND push;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [4]: muted user pushed.'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'chat' AND NOT push;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [4]: muted user lost the in-app notification.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'chat';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [4]: sender notified of own message.'; END IF;
  RAISE NOTICE 'PASS [4]: Chat notifications go to others and respect preferences.';

  -- ----------------------------------------------------------
  -- TEST 5: clients cannot forge notifications
  -- ----------------------------------------------------------
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.notifications (user_id, type, title, message)
    VALUES (v_admin, 'general', 'fake', 'fake');
  EXCEPTION WHEN insufficient_privilege THEN
    v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [5]: client could insert a notification.'; END IF;
  RAISE NOTICE 'PASS [5]: Clients cannot insert notifications directly.';

  -- ----------------------------------------------------------
  -- TEST 6: apartment update notifies members
  -- ----------------------------------------------------------
  INSERT INTO public.apartment_updates (apartment_id, created_by, title, description, category)
  VALUES (v_apt, v_admin, 'Water off', 'Water is off from 2pm', 'water');
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'update';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: update notifications = %', v_count; END IF;
  RAISE NOTICE 'PASS [6]: Apartment updates notify members.';

  -- ----------------------------------------------------------
  -- TEST 7: timezone-aware booking (v2) + confirmation
  -- ----------------------------------------------------------
  v_booking := public.book_laundry_slot_v2(v_apt, v_bob, CURRENT_DATE + 2, '10:00', '11:00', 60);
  IF (v_booking ->> 'tz_offset_minutes')::INT <> 60 THEN
    RAISE EXCEPTION 'FAIL [7]: offset not stored.';
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE type = 'laundry' AND title = 'Laundry slot booked';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [7]: booking confirmation = %', v_count; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.book_laundry_slot_v2(v_apt, v_bob, CURRENT_DATE - 1, '10:00', '11:00', 0);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%invalid_booking_date%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [7]: past slot accepted.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.book_laundry_slot_v2(v_apt, v_bob, CURRENT_DATE + 2, '10:30', '11:30', 60);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%slot_taken%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [7]: overlap accepted.'; END IF;
  RAISE NOTICE 'PASS [7]: v2 booking stores offset, confirms, rejects past and overlapping slots.';

  -- ----------------------------------------------------------
  -- TEST 8: reminders and automatic status changes
  -- ----------------------------------------------------------
  RESET ROLE;
  v_start := (NOW() AT TIME ZONE 'UTC') + INTERVAL '10 minutes';
  INSERT INTO public.laundry_bookings (apartment_id, user_id, booking_date, start_time, end_time, tz_offset_minutes)
  VALUES (v_apt, v_cara, v_start::DATE, v_start::TIME,
          -- TIME + interval wraps past midnight, so cap it before it can.
          CASE WHEN v_start::TIME >= TIME '23:29:59' THEN TIME '23:59:59'
               ELSE v_start::TIME + INTERVAL '30 minutes' END, 0);
  -- One that is already over
  INSERT INTO public.laundry_bookings (apartment_id, user_id, booking_date, start_time, end_time, tz_offset_minutes)
  VALUES (v_apt, v_cara, CURRENT_DATE - 3, '08:00', '09:00', 0);

  PERFORM public.process_laundry_schedule();
  PERFORM public.process_laundry_schedule(); -- idempotent: no double reminder

  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE user_id = v_cara AND title = 'Laundry reminder';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [8]: reminders = %', v_count; END IF;

  SELECT COUNT(*) INTO v_count FROM public.laundry_bookings
  WHERE user_id = v_cara AND booking_date = CURRENT_DATE - 3 AND status = 'completed';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [8]: past booking not completed.'; END IF;
  RAISE NOTICE 'PASS [8]: Reminders sent once; finished bookings marked completed.';

  -- ----------------------------------------------------------
  -- TEST 9: only admins can remove members; removal cancels slots
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.remove_apartment_member(v_apt, v_cara);
  EXCEPTION WHEN OTHERS THEN
    v_ok := SQLERRM LIKE '%unauthorized%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [9]: member removed someone.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  PERFORM public.remove_apartment_member(v_apt, v_cara);

  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.apartment_members WHERE user_id = v_cara;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [9]: Cara still a member.'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.laundry_bookings
  WHERE user_id = v_cara AND status IN ('upcoming', 'current');
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [9]: Cara still has active bookings.'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE user_id = v_cara AND title = 'Removed from apartment';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [9]: Cara not told she was removed.'; END IF;
  RAISE NOTICE 'PASS [9]: Admin-only removal frees slots and notifies.';

  -- ----------------------------------------------------------
  -- TEST 10: admin leaving hands over to the next member
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  PERFORM public.leave_apartment();

  RESET ROLE;
  SELECT role INTO v_text FROM public.apartment_members WHERE user_id = v_bob;
  IF v_text <> 'admin' THEN RAISE EXCEPTION 'FAIL [10]: Bob not promoted (%).', v_text; END IF;
  SELECT COUNT(*) INTO v_count FROM public.apartment_members WHERE user_id = v_admin;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [10]: admin still a member.'; END IF;
  RAISE NOTICE 'PASS [10]: Leaving admin hands over to the next roommate.';

  -- ----------------------------------------------------------
  -- TEST 11: the former admin can now create a new apartment
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_apt2 := (public.create_apartment_with_admin('Flat 2', 'New place', 'NEWONE', NULL) ->> 'id')::UUID;
  IF v_apt2 IS NULL THEN RAISE EXCEPTION 'FAIL [11]: could not create after leaving.'; END IF;
  RAISE NOTICE 'PASS [11]: User can create a new apartment after leaving.';

  -- ----------------------------------------------------------
  -- TEST 12: last member leaving deletes the apartment
  -- ----------------------------------------------------------
  PERFORM public.leave_apartment();
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.apartments WHERE id = v_apt2;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [12]: empty apartment not deleted.'; END IF;
  RAISE NOTICE 'PASS [12]: Last member leaving removes the apartment.';

  -- ----------------------------------------------------------
  -- TEST 13: account deletion of the only admin (Bob)
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code, NULL);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  PERFORM public.delete_user_account(v_bob);

  RESET ROLE;
  SELECT role INTO v_text FROM public.apartment_members WHERE user_id = v_cara AND apartment_id = v_apt;
  IF v_text <> 'admin' THEN RAISE EXCEPTION 'FAIL [13]: Cara not promoted on deletion.'; END IF;
  SELECT name INTO v_text FROM public.profiles WHERE id = v_bob;
  IF v_text <> 'Former Resident' THEN RAISE EXCEPTION 'FAIL [13]: profile not anonymised.'; END IF;
  SELECT COUNT(*) INTO v_count FROM auth.users WHERE id = v_bob;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [13]: auth user not deleted.'; END IF;
  RAISE NOTICE 'PASS [13]: Account deletion hands over admin and anonymises the profile.';

  RAISE NOTICE '=== ALL 13 ELLIMATE 003 TESTS PASSED ===';
END $$;

ROLLBACK;
