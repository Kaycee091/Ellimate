-- ============================================================
-- ElliMate: meeting-start alerts (migration 015)
-- 015_meeting_start_alert_tests.sql
--
-- Throw-away apartment with four made-up users (no real members): a host,
-- two members and one member who turned meeting notifications off. Checks
-- who gets the ringing "meeting started" notification, that it is sent once
-- per start, and that other meeting notifications do not ring. Everything
-- runs in one statement that ends by raising 'ALL_TESTS_PASSED', so
-- PostgreSQL rolls it all back (queued pushes included): nothing is saved.
-- ============================================================

DO $$
DECLARE
  v_host UUID := gen_random_uuid();
  v_m1 UUID := gen_random_uuid();   -- invited
  v_m2 UUID := gen_random_uuid();   -- not invited
  v_m3 UUID := gen_random_uuid();   -- invited, meeting notifications off
  v_apt UUID;
  v_code TEXT;
  v_invited UUID;
  v_all UUID;
  v_n INT;
  v_row RECORD;
  v_u UUID;
BEGIN
  INSERT INTO public.profiles (id, name, email) VALUES
    (v_host, 'Test Host', 'host@example.invalid'),
    (v_m1, 'Test One', 'one@example.invalid'),
    (v_m2, 'Test Two', 'two@example.invalid'),
    (v_m3, 'Test Three', 'three@example.invalid');

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_host::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
  v_apt := (public.create_apartment_with_admin('Ring Test Flat', NULL, NULL, v_host) ->> 'id')::UUID;
  RESET ROLE;
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt;

  FOREACH v_u IN ARRAY ARRAY[v_m1, v_m2, v_m3] LOOP
    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claims', json_build_object(
      'sub', v_u::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
    PERFORM public.join_apartment_by_code(v_code, v_u);
    RESET ROLE;
  END LOOP;

  INSERT INTO public.notification_preferences (user_id, meetings) VALUES (v_m3, FALSE)
  ON CONFLICT (user_id) DO UPDATE SET meetings = FALSE;

  -- Only meeting notifications from here on are looked at.
  DELETE FROM public.notifications WHERE user_id IN (v_host, v_m1, v_m2, v_m3);

  -- ---------- 1. scheduled, invite-only meeting ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_host::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
  v_invited := (public.create_meeting(v_apt, 'Rent talk', 'voice', 'invited',
                ARRAY[v_m1, v_m3], NOW() + INTERVAL '5 minutes') ->> 'id')::UUID;
  RESET ROLE;

  SELECT count(*) INTO v_n FROM public.notifications
  WHERE data ->> 'meeting_id' = v_invited::TEXT AND data ? 'event';
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL: "meeting scheduled" is marked as a start (%)', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.notifications
  WHERE data ->> 'meeting_id' = v_invited::TEXT AND user_id IN (v_m1, v_m3);
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL: invitees did not get "scheduled" (%)', v_n; END IF;

  -- ---------- 2. it actually starts (later than planned is fine) ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_host::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
  PERFORM public.start_meeting(v_invited);
  -- A second start (double tap, retry after a reconnect) changes nothing.
  PERFORM public.start_meeting(v_invited);
  RESET ROLE;

  -- Invited members: exactly one start alert each.
  FOREACH v_u IN ARRAY ARRAY[v_m1, v_m3] LOOP
    SELECT count(*) INTO v_n FROM public.notifications
    WHERE user_id = v_u AND data ->> 'meeting_id' = v_invited::TEXT
      AND data ->> 'event' = 'meeting_started';
    IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL: invitee % got % start alerts (want 1)', v_u, v_n; END IF;
  END LOOP;
  -- Not invited, and the host who started it: none.
  SELECT count(*) INTO v_n FROM public.notifications
  WHERE user_id IN (v_m2, v_host) AND data ->> 'meeting_id' = v_invited::TEXT;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL: unrelated member or host notified (%)', v_n; END IF;

  -- What the alert carries.
  SELECT * INTO v_row FROM public.notifications
  WHERE user_id = v_m1 AND data ->> 'event' = 'meeting_started';
  IF v_row.type <> 'meeting'
     OR v_row.data ->> 'meeting_title' <> 'Rent talk'
     OR v_row.data ->> 'meeting_kind' <> 'voice'
     OR v_row.data ->> 'route' <> '/meetings/' || v_invited
     OR v_row.data ->> 'apartment_id' <> v_apt::TEXT
     OR v_row.title NOT LIKE 'Test Host started the meeting'
     OR NOT v_row.push OR v_row.push_status <> 'pending' THEN
    RAISE EXCEPTION 'FAIL: start alert content % / % / push %', v_row.title, v_row.data, v_row.push;
  END IF;

  -- Meeting notifications off: kept in the list, no push (so no ring).
  SELECT * INTO v_row FROM public.notifications
  WHERE user_id = v_m3 AND data ->> 'event' = 'meeting_started';
  IF v_row.push OR v_row.push_status <> 'off' THEN
    RAISE EXCEPTION 'FAIL: preferences ignored for the start alert';
  END IF;

  -- ---------- 3. instant meeting for everyone ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_host::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
  PERFORM public.end_meeting(v_invited);
  v_all := (public.create_meeting(v_apt, 'House check-in', 'video') ->> 'id')::UUID;
  RESET ROLE;

  SELECT count(DISTINCT user_id) INTO v_n FROM public.notifications
  WHERE data ->> 'meeting_id' = v_all::TEXT AND data ->> 'event' = 'meeting_started'
    AND data ->> 'meeting_kind' = 'video';
  IF v_n <> 3 THEN RAISE EXCEPTION 'FAIL: instant meeting alerted % members (want 3)', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.notifications
  WHERE data ->> 'meeting_id' = v_all::TEXT AND user_id = v_host;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL: the host was alerted about their own meeting'; END IF;
  SELECT count(*) INTO v_n FROM public.notifications
  WHERE data ->> 'meeting_id' = v_all::TEXT;
  IF v_n <> 3 THEN RAISE EXCEPTION 'FAIL: duplicate alerts for one start (%)', v_n; END IF;

  -- Ending sends nothing that rings.
  SELECT count(*) INTO v_n FROM public.notifications
  WHERE data ->> 'meeting_id' = v_invited::TEXT AND data ->> 'event' = 'meeting_started';
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL: ending the meeting rang again (%)', v_n; END IF;

  -- Unrelated apartment members never see the invite-only meeting.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_m2::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
  SELECT count(*) INTO v_n FROM public.meetings WHERE id = v_invited;
  RESET ROLE;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL: uninvited member can open the invite-only meeting'; END IF;

  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END;
$$;
