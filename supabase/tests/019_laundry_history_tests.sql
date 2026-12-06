-- ============================================================
-- ElliMate: laundry booking history (migration 019)
-- 019_laundry_history_tests.sql
--
-- Made-up accounts only (emails @example.invalid). Builds bookings around
-- the server's current time in several time zones (UTC-12 … UTC+14), then
-- checks that only slots that have ENDED appear, newest first, with their
-- stored status, in pages, and only for people allowed to see them. Ends by
-- raising 'ALL_TESTS_PASSED', so everything is rolled back.
-- ============================================================

-- Inserts a booking whose slot ends at the UTC instant p_end_utc, written
-- the way the app stores it: local date + local times + the booker's UTC
-- offset. p_local_end_hour picks the local wall-clock end (so bookings on
-- the same local date do not overlap); the offset follows from it.
CREATE OR REPLACE FUNCTION pg_temp.book(
  p_apt UUID, p_user UUID, p_end_utc TIMESTAMP, p_local_end_hour INT,
  p_status TEXT, p_minutes INT DEFAULT 60, p_created TIMESTAMPTZ DEFAULT NOW())
RETURNS UUID LANGUAGE plpgsql AS $f$
DECLARE
  v_date DATE := p_end_utc::DATE;
  v_offset INT;
  v_id UUID;
BEGIN
  LOOP
    v_offset := (EXTRACT(EPOCH FROM ((v_date + make_time(p_local_end_hour, 0, 0)) - p_end_utc)) / 60)::INT;
    EXIT WHEN v_offset BETWEEN -840 AND 840;
    v_date := v_date + CASE WHEN v_offset < -840 THEN 1 ELSE -1 END;
  END LOOP;
  INSERT INTO public.laundry_bookings
    (apartment_id, user_id, booking_date, start_time, end_time, status, tz_offset_minutes, created_at)
  VALUES (p_apt, p_user, v_date,
          make_time(p_local_end_hour, 0, 0) - make_interval(mins => p_minutes),
          make_time(p_local_end_hour, 0, 0), p_status, v_offset, p_created)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$f$;

DO $$
DECLARE
  v_tag TEXT := 'lh' || substr(md5(random()::TEXT), 1, 8);
  v_owner UUID := gen_random_uuid();
  v_m1 UUID := gen_random_uuid();
  v_late UUID := gen_random_uuid();
  v_other UUID := gen_random_uuid();
  v_a UUID; v_b UUID; v_code TEXT;
  v_now TIMESTAMP := date_trunc('minute', NOW() AT TIME ZONE 'UTC');
  v_future UUID; v_current UUID; v_hour_ago UUID; v_days_ago UUID; v_cancel_past UUID;
  v_cancel_future UUID; v_stale UUID; v_almost UUID; v_west UUID; v_east UUID; v_long UUID;
  v_old UUID; v_other_booking UUID;
  v_j JSONB; v_ids UUID[]; v_all UUID[]; v_page1 JSONB; v_page2 JSONB; v_u UUID;
  v_count_before INT; v_updated_before TIMESTAMPTZ; v_prev TIMESTAMPTZ; v_e JSONB;
BEGIN
  FOREACH v_u IN ARRAY ARRAY[v_owner, v_m1, v_late, v_other] LOOP
    INSERT INTO auth.users (instance_id, id, aud, role, email, encrypted_password,
                            raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                            email_confirmed_at)
    VALUES ('00000000-0000-0000-0000-000000000000', v_u, 'authenticated', 'authenticated',
            v_tag || '-' || left(v_u::TEXT, 8) || '@example.invalid', '',
            '{"provider":"email","providers":["email"]}', '{}', NOW(), NOW(), NOW());
    INSERT INTO public.profiles (id, name, email)
    VALUES (v_u, 'Test ' || v_tag || ' ' || left(v_u::TEXT, 4),
            v_tag || '-' || left(v_u::TEXT, 8) || '@example.invalid')
    ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name;
  END LOOP;

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner::TEXT, 'role', 'authenticated')::TEXT, true);
  v_a := (public.create_apartment_with_admin('Flat L ' || v_tag, NULL, NULL, v_owner) ->> 'id')::UUID;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_other::TEXT, 'role', 'authenticated')::TEXT, true);
  v_b := (public.create_apartment_with_admin('Flat M ' || v_tag, NULL, NULL, v_other) ->> 'id')::UUID;
  RESET ROLE;
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_a;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m1::TEXT, 'role', 'authenticated')::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code, v_m1);
  RESET ROLE;
  -- Owner and m1 have lived there for a month; the latecomer joins below.
  UPDATE public.apartment_members SET history_from = NOW() - INTERVAL '30 days', joined_at = NOW() - INTERVAL '30 days'
  WHERE apartment_id = v_a;

  -- ---------- bookings around "now" (server clock) ----------
  v_future        := pg_temp.book(v_a, v_owner, v_now + INTERVAL '3 hours', 20, 'upcoming');
  v_current       := pg_temp.book(v_a, v_m1,    v_now + INTERVAL '30 minutes', 19, 'current');
  v_almost        := pg_temp.book(v_a, v_m1,    v_now + INTERVAL '1 minute', 13, 'current');
  v_hour_ago      := pg_temp.book(v_a, v_owner, v_now - INTERVAL '1 hour', 18, 'completed');
  v_days_ago      := pg_temp.book(v_a, v_m1,    v_now - INTERVAL '3 days', 17, 'completed');
  v_cancel_past   := pg_temp.book(v_a, v_m1,    v_now - INTERVAL '2 hours', 16, 'cancelled');
  v_cancel_future := pg_temp.book(v_a, v_owner, v_now + INTERVAL '5 hours', 15, 'cancelled');
  -- Ended 10 minutes ago, but the 5-minute schedule has not marked it yet.
  v_stale         := pg_temp.book(v_a, v_owner, v_now - INTERVAL '10 minutes', 14, 'upcoming');
  -- A 2-hour booking: its own end_time counts, not an assumed hour.
  v_long          := pg_temp.book(v_a, v_owner, v_now - INTERVAL '5 hours', 12, 'completed', 120);

  -- Fixed time-zone / midnight cases, four days back:
  --   UTC-5, local 22:00-23:00 -> ends 04:00 UTC on the NEXT date.
  INSERT INTO public.laundry_bookings (apartment_id, user_id, booking_date, start_time, end_time, status, tz_offset_minutes)
  VALUES (v_a, v_owner, CURRENT_DATE - 4, '22:00', '23:00', 'completed', -300) RETURNING id INTO v_west;
  --   UTC+14, local 06:00-07:00 -> ends 17:00 UTC on the PREVIOUS date.
  INSERT INTO public.laundry_bookings (apartment_id, user_id, booking_date, start_time, end_time, status, tz_offset_minutes)
  VALUES (v_a, v_m1, CURRENT_DATE - 4, '06:00', '07:00', 'completed', 840) RETURNING id INTO v_east;

  -- From before the latecomer joined (made and held 10 days ago).
  v_old := pg_temp.book(v_a, v_owner, v_now - INTERVAL '10 days', 11, 'completed', 60, NOW() - INTERVAL '10 days');
  -- Another apartment's past booking.
  v_other_booking := pg_temp.book(v_b, v_other, v_now - INTERVAL '1 hour', 18, 'completed');

  SELECT count(*), max(updated_at) INTO v_count_before, v_updated_before
  FROM public.laundry_bookings WHERE apartment_id IN (v_a, v_b);

  -- Latecomer joins now.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_late::TEXT, 'role', 'authenticated')::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code, v_late);
  RESET ROLE;

  -- ---------- 1. a member of the apartment ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m1::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.laundry_history(v_a, NULL, NULL, 100);
  SELECT array_agg((e ->> 'id')::UUID) INTO v_ids FROM jsonb_array_elements(v_j -> 'rows') e;
  v_all := v_ids;

  IF NOT (v_ids @> ARRAY[v_hour_ago, v_days_ago, v_cancel_past, v_stale, v_long, v_west, v_east, v_old]) THEN
    RAISE EXCEPTION 'FAIL: ended bookings missing %', v_ids;
  END IF;
  IF v_ids && ARRAY[v_future, v_current, v_almost, v_cancel_future, v_other_booking] THEN
    RAISE EXCEPTION 'FAIL: unfinished or foreign booking in history %', v_ids;
  END IF;
  IF array_length(v_ids, 1) <> 8 THEN RAISE EXCEPTION 'FAIL: % rows (want 8)', array_length(v_ids, 1); END IF;

  -- Newest first by the moment the slot ended.
  v_prev := NULL;
  FOR v_e IN SELECT * FROM jsonb_array_elements(v_j -> 'rows') LOOP
    IF v_prev IS NOT NULL AND (v_e ->> 'ended_at')::TIMESTAMPTZ > v_prev THEN
      RAISE EXCEPTION 'FAIL: not newest first';
    END IF;
    v_prev := (v_e ->> 'ended_at')::TIMESTAMPTZ;
    IF (v_e ->> 'ended_at')::TIMESTAMPTZ > (v_j ->> 'server_now')::TIMESTAMPTZ THEN
      RAISE EXCEPTION 'FAIL: ended_at in the future';
    END IF;
  END LOOP;
  IF (v_j -> 'rows' -> 0 ->> 'id')::UUID <> v_stale THEN RAISE EXCEPTION 'FAIL: newest should be the one ended 10 min ago'; END IF;

  -- Statuses are returned exactly as stored.
  IF (SELECT e ->> 'status' FROM jsonb_array_elements(v_j -> 'rows') e WHERE (e ->> 'id')::UUID = v_stale) <> 'upcoming'
     OR (SELECT e ->> 'status' FROM jsonb_array_elements(v_j -> 'rows') e WHERE (e ->> 'id')::UUID = v_cancel_past) <> 'cancelled'
     OR (SELECT e ->> 'status' FROM jsonb_array_elements(v_j -> 'rows') e WHERE (e ->> 'id')::UUID = v_hour_ago) <> 'completed' THEN
    RAISE EXCEPTION 'FAIL: statuses changed';
  END IF;

  -- Time zones: the end instant follows the stored offset across midnight.
  IF (SELECT (e ->> 'ended_at')::TIMESTAMPTZ FROM jsonb_array_elements(v_j -> 'rows') e WHERE (e ->> 'id')::UUID = v_west)
     <> ((CURRENT_DATE - 3) + TIME '04:00') AT TIME ZONE 'UTC' THEN
    RAISE EXCEPTION 'FAIL: UTC-5 booking end';
  END IF;
  IF (SELECT (e ->> 'ended_at')::TIMESTAMPTZ FROM jsonb_array_elements(v_j -> 'rows') e WHERE (e ->> 'id')::UUID = v_east)
     <> ((CURRENT_DATE - 5) + TIME '17:00') AT TIME ZONE 'UTC' THEN
    RAISE EXCEPTION 'FAIL: UTC+14 booking end';
  END IF;
  IF (SELECT (e ->> 'ended_at')::TIMESTAMPTZ FROM jsonb_array_elements(v_j -> 'rows') e WHERE (e ->> 'id')::UUID = v_long)
     <> (v_now - INTERVAL '5 hours') AT TIME ZONE 'UTC' THEN
    RAISE EXCEPTION 'FAIL: 2-hour booking end';
  END IF;
  IF (SELECT e -> 'profiles' ->> 'name' FROM jsonb_array_elements(v_j -> 'rows') e WHERE (e ->> 'id')::UUID = v_hour_ago)
     IS DISTINCT FROM (SELECT name FROM public.profiles WHERE id = v_owner) THEN
    RAISE EXCEPTION 'FAIL: booker name';
  END IF;

  -- The next expiry is the booking ending in 1 minute.
  IF (v_j ->> 'next_end_at')::TIMESTAMPTZ <> (v_now + INTERVAL '1 minute') AT TIME ZONE 'UTC' THEN
    RAISE EXCEPTION 'FAIL: next_end_at % ', v_j ->> 'next_end_at';
  END IF;

  -- Pages: 3 + 3 + 2, no gaps or repeats, same order.
  v_page1 := public.laundry_history(v_a, NULL, NULL, 3);
  v_page2 := public.laundry_history(v_a, (v_page1 -> 'rows' -> 2 ->> 'ended_at')::TIMESTAMPTZ,
                                    (v_page1 -> 'rows' -> 2 ->> 'id')::UUID, 3);
  v_j := public.laundry_history(v_a, (v_page2 -> 'rows' -> 2 ->> 'ended_at')::TIMESTAMPTZ,
                                (v_page2 -> 'rows' -> 2 ->> 'id')::UUID, 3);
  SELECT array_agg((e ->> 'id')::UUID ORDER BY ord) INTO v_ids
  FROM (SELECT e, 1 AS p, n AS ord FROM jsonb_array_elements(v_page1 -> 'rows') WITH ORDINALITY x(e, n)
        UNION ALL SELECT e, 2, 10 + n FROM jsonb_array_elements(v_page2 -> 'rows') WITH ORDINALITY x(e, n)
        UNION ALL SELECT e, 3, 20 + n FROM jsonb_array_elements(v_j -> 'rows') WITH ORDINALITY x(e, n)) s;
  IF v_ids IS DISTINCT FROM v_all THEN RAISE EXCEPTION 'FAIL: paging % vs %', v_ids, v_all; END IF;
  IF jsonb_array_length(v_j -> 'rows') <> 2 THEN RAISE EXCEPTION 'FAIL: last page size'; END IF;

  -- ---------- 2. the latecomer: nothing from before they joined ----------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_late::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.laundry_history(v_a, NULL, NULL, 100);
  SELECT array_agg((e ->> 'id')::UUID) INTO v_ids FROM jsonb_array_elements(v_j -> 'rows') e;
  IF v_old = ANY(COALESCE(v_ids, '{}')) THEN RAISE EXCEPTION 'FAIL: latecomer sees older booking'; END IF;

  -- ---------- 3. another apartment's member: nothing ----------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_other::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.laundry_history(v_a, NULL, NULL, 100);
  IF jsonb_array_length(v_j -> 'rows') <> 0 THEN RAISE EXCEPTION 'FAIL: other apartment sees history'; END IF;
  IF v_j ->> 'next_end_at' IS NOT NULL THEN RAISE EXCEPTION 'FAIL: other apartment sees schedule'; END IF;
  v_j := public.laundry_history(v_b, NULL, NULL, 100);
  IF jsonb_array_length(v_j -> 'rows') <> 1 THEN RAISE EXCEPTION 'FAIL: own apartment history'; END IF;
  RESET ROLE;

  -- ---------- 4. signed out: refused ----------
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
  BEGIN
    PERFORM public.laundry_history(v_a);
    RAISE EXCEPTION 'FAIL: anon read history';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  RESET ROLE;

  -- ---------- 5. nothing was changed or deleted ----------
  IF (SELECT count(*) FROM public.laundry_bookings WHERE apartment_id IN (v_a, v_b)) <> v_count_before
     OR (SELECT max(updated_at) FROM public.laundry_bookings WHERE apartment_id IN (v_a, v_b)) <> v_updated_before THEN
    RAISE EXCEPTION 'FAIL: history changed records';
  END IF;

  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END;
$$;
