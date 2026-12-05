-- ============================================================
-- ElliMate tests for migration 010 (notification delivery) and the
-- invitation sharing rules. Run after all migrations; rolled back.
-- Users: Ada (main admin), Bob (member), Cara (member, pushes off),
-- Finn (outsider in another apartment).
-- ============================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.t_expect_error(p_sql TEXT, p_expected TEXT, p_label TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || p_expected || '%' THEN
      RETURN;
    END IF;
    RAISE EXCEPTION 'FAIL [%]: expected "%" but got "%"', p_label, p_expected, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: "%" was allowed', p_label, p_sql;
END;
$$;
GRANT EXECUTE ON FUNCTION public.t_expect_error(TEXT, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.t_as(p_user UUID)
RETURNS VOID
LANGUAGE sql
AS $$ SELECT set_config('request.jwt.claims', json_build_object('sub', p_user)::TEXT, true); $$;
GRANT EXECUTE ON FUNCTION public.t_as(UUID) TO authenticated;

DO $$
DECLARE
  v_ada  UUID := gen_random_uuid();
  v_bob  UUID := gen_random_uuid();
  v_cara UUID := gen_random_uuid();
  v_finn UUID := gen_random_uuid();
  v_apt  UUID;
  v_apt2 UUID;
  v_code TEXT;
  v_code2 TEXT;
  v_res JSONB;
  v_info JSONB;
  v_count INT;
  v_poll UUID;
  v_opt UUID;
  v_nid UUID;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 010 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_ada,  'ada10@test.com',  '{"name":"Ada"}'),
    (v_bob,  'bob10@test.com',  '{"name":"Bob"}'),
    (v_cara, 'cara10@test.com', '{"name":"Cara"}'),
    (v_finn, 'finn10@test.com', '{"name":"Finn"}');

  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_res := public.create_apartment_with_admin('Flat Ten', NULL, 'IGNORED', NULL);
  v_apt := (v_res ->> 'id')::UUID;
  v_code := v_res ->> 'invite_code';
  PERFORM public.t_as(v_bob);  PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_cara); PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_finn);
  v_res := public.create_apartment_with_admin('Other Flat', NULL, 'IGNORED', NULL);
  v_apt2 := (v_res ->> 'id')::UUID;
  v_code2 := v_res ->> 'invite_code';

  RESET ROLE;
  UPDATE public.apartment_members
  SET history_from = NOW() - INTERVAL '6 hours', joined_at = NOW() - INTERVAL '6 hours'
  WHERE apartment_id = v_apt;
  INSERT INTO public.notification_preferences (user_id) VALUES (v_cara) ON CONFLICT (user_id) DO NOTHING;
  UPDATE public.notification_preferences SET enabled = FALSE WHERE user_id = v_cara;
  DELETE FROM public.notifications WHERE user_id IN (v_ada, v_bob, v_cara, v_finn);
  SET LOCAL ROLE authenticated;

  -- ----------------------------------------------------------
  -- TEST 1: targeting, self-exclusion, push flag, in-app kept
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_ada);
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_ada, 'Dinner at 8');
  INSERT INTO public.apartment_updates (apartment_id, created_by, title, description)
  VALUES (v_apt, v_ada, 'Water off', 'Tomorrow 9-11');
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_ada) THEN
    RAISE EXCEPTION 'FAIL [1]: author notified about own message/update';
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE user_id = v_bob AND push AND push_status = 'pending' AND type IN ('chat', 'update');
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [1]: Bob has % pending pushes', v_count; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE user_id = v_cara AND NOT push AND push_status = 'off' AND type IN ('chat', 'update');
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [1]: Cara (pushes off) has % in-app rows', v_count; END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_finn) THEN
    RAISE EXCEPTION 'FAIL [1]: other apartment notified';
  END IF;
  -- Exactly one row per recipient per event (no duplicates)
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id IN (v_bob, v_cara)
             GROUP BY user_id, type, title HAVING COUNT(*) > 1) THEN
    RAISE EXCEPTION 'FAIL [1]: duplicate notifications';
  END IF;
  RAISE NOTICE 'PASS [1]: Others are notified once; the author is not; push off keeps the in-app history; other apartments untouched.';

  -- ----------------------------------------------------------
  -- TEST 2: category switch only stops the push
  -- ----------------------------------------------------------
  INSERT INTO public.notification_preferences (user_id) VALUES (v_bob) ON CONFLICT (user_id) DO NOTHING;
  UPDATE public.notification_preferences SET chat_messages = FALSE WHERE user_id = v_bob;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_ada, 'Second');
  INSERT INTO public.apartment_updates (apartment_id, created_by, title, description)
  VALUES (v_apt, v_ada, 'Bins', 'Out tonight');
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND type = 'chat' AND message LIKE '%Second%' AND NOT push) THEN
    RAISE EXCEPTION 'FAIL [2]: muted chat not kept in-app without push';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND type = 'update' AND title LIKE '%Bins%' AND push) THEN
    RAISE EXCEPTION 'FAIL [2]: other categories lost their push';
  END IF;
  RAISE NOTICE 'PASS [2]: A category switch stops only that category''s push.';

  -- ----------------------------------------------------------
  -- TEST 3: read/unread and isolation from the client side
  -- ----------------------------------------------------------
  SELECT id INTO v_nid FROM public.notifications WHERE user_id = v_bob LIMIT 1;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  UPDATE public.notifications SET is_read = TRUE WHERE id = v_nid;
  IF NOT (SELECT is_read FROM public.notifications WHERE id = v_nid) THEN RAISE EXCEPTION 'FAIL [3]: mark read'; END IF;
  UPDATE public.notifications SET is_read = TRUE WHERE user_id = v_bob AND NOT is_read;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE NOT is_read) THEN RAISE EXCEPTION 'FAIL [3]: mark all read'; END IF;
  PERFORM public.t_expect_error(format('UPDATE public.notifications SET push = FALSE WHERE id = %L', v_nid), 'permission denied', '3a');
  PERFORM public.t_expect_error(format('UPDATE public.notifications SET push_status = ''sent'' WHERE id = %L', v_nid), 'permission denied', '3b');
  PERFORM public.t_expect_error(format(
    'INSERT INTO public.notifications (user_id, type, title, message) VALUES (%L, ''system'', ''x'', ''y'')', v_bob),
    'permission denied', '3c');
  -- Cara's rows are invisible and untouchable for Bob
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE user_id = v_cara;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [3]: Bob reads Cara''s notifications'; END IF;
  UPDATE public.notifications SET is_read = TRUE WHERE user_id = v_cara;
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara AND is_read) THEN
    RAISE EXCEPTION 'FAIL [3]: Bob changed Cara''s notifications';
  END IF;
  RAISE NOTICE 'PASS [3]: Users mark their own notifications read (one or all); push fields, inserts and others'' rows are off limits.';

  -- ----------------------------------------------------------
  -- TEST 4: polls - creator not told, reminders once, closure to all
  -- ----------------------------------------------------------
  DELETE FROM public.notifications WHERE user_id IN (v_ada, v_bob, v_cara);
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_poll := public.save_poll(v_apt, 'Paint colour', '["Blue","Green"]'::JSONB,
                             p_activate => TRUE, p_expires_at => NOW() + INTERVAL '1 hour');
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_ada AND type = 'poll') THEN
    RAISE EXCEPTION 'FAIL [4]: creator notified of own poll';
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'poll' AND title LIKE 'New poll:%';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [4]: % new-poll notifications', v_count; END IF;

  -- Poll opened long enough ago to get a reminder; Bob already voted
  UPDATE public.polls SET created_at = NOW() - INTERVAL '5 hours', activated_at = NOW() - INTERVAL '5 hours'
  WHERE id = v_poll;
  SELECT id INTO v_opt FROM public.poll_options WHERE poll_id = v_poll ORDER BY position LIMIT 1;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.cast_poll_vote(v_poll, v_opt);
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', '', true);   -- pg_cron: nobody signed in
  PERFORM public.process_poll_schedule();
  PERFORM public.process_poll_schedule();   -- second run: no repeat
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'poll' AND title LIKE 'Poll closing soon:%';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [4]: % reminders (want Ada and Cara once)', v_count; END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title LIKE 'Poll closing soon:%') THEN
    RAISE EXCEPTION 'FAIL [4]: voter reminded';
  END IF;

  -- Deadline passes; Bob's app happens to notice it first: he is told too
  UPDATE public.polls SET expires_at = NOW() - INTERVAL '1 minute' WHERE id = v_poll;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.refresh_polls(v_apt);
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'poll' AND title LIKE 'Poll closed:%';
  IF v_count <> 3 THEN RAISE EXCEPTION 'FAIL [4]: % closure notifications (want 3)', v_count; END IF;
  PERFORM public.process_poll_schedule();
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'poll' AND title LIKE 'Poll closed:%';
  IF v_count <> 3 THEN RAISE EXCEPTION 'FAIL [4]: closure repeated (%)', v_count; END IF;

  -- An admin closing a poll is not told about it
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_poll := public.save_poll(v_apt, 'Movie night', '["Fri","Sat"]'::JSONB, p_activate => TRUE);
  PERFORM public.set_poll_status(v_poll, 'closed');
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_ada AND title = 'Poll closed: Movie night') THEN
    RAISE EXCEPTION 'FAIL [4]: admin told about own closing';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title = 'Poll closed: Movie night') THEN
    RAISE EXCEPTION 'FAIL [4]: members not told about closing';
  END IF;
  RAISE NOTICE 'PASS [4]: Polls: new-poll to others, one reminder to non-voters, closure to everyone once, admin not told about own close.';

  -- ----------------------------------------------------------
  -- TEST 5: laundry booking confirmation stays in-app, no push
  -- ----------------------------------------------------------
  DELETE FROM public.notifications WHERE user_id = v_bob;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  INSERT INTO public.laundry_bookings (apartment_id, user_id, booking_date, start_time, end_time)
  VALUES (v_apt, v_bob, CURRENT_DATE + 2, '10:00', '11:00');
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND type = 'laundry' AND NOT push) THEN
    RAISE EXCEPTION 'FAIL [5]: booking confirmation missing or pushed';
  END IF;
  RAISE NOTICE 'PASS [5]: A user''s own booking is confirmed in the history without a phone alert.';

  -- ----------------------------------------------------------
  -- TEST 6: invitation sharing (admin vs member, on vs off, apartments)
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_info := public.get_invite_info(v_apt);
  IF v_info ->> 'code' <> v_code OR NOT (v_info ->> 'can_manage')::BOOLEAN THEN RAISE EXCEPTION 'FAIL [6]: admin %', v_info; END IF;

  PERFORM public.t_as(v_bob);   -- sharing off (default)
  v_info := public.get_invite_info(v_apt);
  IF v_info ->> 'code' IS NOT NULL OR (v_info ->> 'can_share')::BOOLEAN OR (v_info ->> 'can_manage')::BOOLEAN THEN
    RAISE EXCEPTION 'FAIL [6]: member sees the code with sharing off: %', v_info;
  END IF;
  PERFORM public.t_expect_error(format('SELECT invite_code FROM public.apartments WHERE id = %L', v_apt), 'permission denied', '6a');
  PERFORM public.t_expect_error(format('SELECT public.set_invite_sharing(%L, true)', v_apt), 'unauthorized', '6b');

  PERFORM public.t_as(v_ada);
  PERFORM public.set_invite_sharing(v_apt, TRUE);
  PERFORM public.t_as(v_bob);   -- sharing on
  v_info := public.get_invite_info(v_apt);
  IF v_info ->> 'code' <> v_code OR NOT (v_info ->> 'can_share')::BOOLEAN OR (v_info ->> 'can_manage')::BOOLEAN THEN
    RAISE EXCEPTION 'FAIL [6]: member cannot share with sharing on: %', v_info;
  END IF;
  PERFORM public.t_expect_error(format('SELECT public.regenerate_apartment_invite_code(%L)', v_apt), 'unauthorized', '6c');
  PERFORM public.t_expect_error(format('SELECT public.revoke_apartment_invite_code(%L)', v_apt), 'unauthorized', '6d');
  -- Never another apartment's code
  PERFORM public.t_expect_error(format('SELECT public.get_invite_info(%L)', v_apt2), 'unauthorized', '6e');
  PERFORM public.t_as(v_finn);
  PERFORM public.t_expect_error(format('SELECT public.get_invite_info(%L)', v_apt), 'unauthorized', '6f');

  -- Admin revokes: members lose the code at once; old code refused
  PERFORM public.t_as(v_ada);
  PERFORM public.revoke_apartment_invite_code(v_apt);
  PERFORM public.t_as(v_bob);
  v_info := public.get_invite_info(v_apt);
  IF v_info ->> 'code' IS NOT NULL OR (v_info ->> 'active')::BOOLEAN THEN RAISE EXCEPTION 'FAIL [6]: revoked code visible %', v_info; END IF;
  PERFORM public.t_as(v_finn);
  PERFORM public.t_expect_error(format('SELECT public.preview_invite(%L)', v_code), 'invalid_invite_code', '6g');
  -- Regenerate: members see the new code (sharing still on)
  PERFORM public.t_as(v_ada);
  PERFORM public.regenerate_apartment_invite_code(v_apt);
  PERFORM public.t_as(v_bob);
  v_info := public.get_invite_info(v_apt);
  IF v_info ->> 'code' IS NULL OR v_info ->> 'code' = v_code THEN RAISE EXCEPTION 'FAIL [6]: regenerate %', v_info; END IF;
  -- Sharing off again: hidden again
  PERFORM public.t_as(v_ada);
  PERFORM public.set_invite_sharing(v_apt, FALSE);
  PERFORM public.t_as(v_bob);
  IF public.get_invite_info(v_apt) ->> 'code' IS NOT NULL THEN RAISE EXCEPTION 'FAIL [6]: code visible after sharing off'; END IF;
  RESET ROLE;
  RAISE NOTICE 'PASS [6]: Admins always see/manage the code; members see and share it only while allowed; revoke/regenerate apply at once; never across apartments.';

  -- ----------------------------------------------------------
  -- TEST 7: delivery summary is per user
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_cara);
  v_res := public.my_push_delivery_summary();
  IF (v_res -> 'last_7_days' ->> 'off')::INT < 1 OR (v_res -> 'last_7_days') ? 'pending' THEN
    RAISE EXCEPTION 'FAIL [7]: summary %', v_res;
  END IF;
  RESET ROLE;
  RAISE NOTICE 'PASS [7]: Delivery summary covers only the caller''s notifications.';

  RAISE NOTICE '=== ALL 010 TESTS PASSED ===';
END $$;

ROLLBACK;
