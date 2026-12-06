-- ============================================================
-- ElliMate: new members do not see history from before they joined
-- 014_member_history_tests.sql
--
-- Builds a throw-away apartment (two made-up users, no real members),
-- with history two days old, then a new member joins. Checks what the new
-- member and the existing admin can see and do. Everything runs in one
-- statement that ends by raising 'ALL_TESTS_PASSED': PostgreSQL then rolls
-- the whole statement back, so nothing is ever saved (any failed check
-- raises its own error instead).
-- ============================================================

DO $$
DECLARE
  v_admin UUID := gen_random_uuid();
  v_new UUID := gen_random_uuid();
  v_apt UUID;
  v_code TEXT;
  v_old TIMESTAMPTZ := NOW() - INTERVAL '2 days';
  v_poll_old UUID; v_poll_new UUID;
  v_exp_old UUID; v_exp_new UUID;
  v_m_ended UUID; v_m_cancelled UUID; v_m_upcoming UUID; v_m_live UUID; v_m_new UUID;
  v_l_past UUID; v_l_future UUID;
  v_n INT;
  v_ids UUID[];

BEGIN
  INSERT INTO public.profiles (id, name, email) VALUES
    (v_admin, 'Test Admin', 'admin@example.invalid'),
    (v_new, 'Test Newcomer', 'new@example.invalid');

  -- ---------- the admin creates the apartment ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_admin::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
  v_apt := (public.create_apartment_with_admin('History Test Flat', NULL, NULL, v_admin) ->> 'id')::UUID;
  RESET ROLE;
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt;
  -- The admin has been there all along.
  UPDATE public.apartment_members SET history_from = '-infinity'
  WHERE apartment_id = v_apt AND user_id = v_admin;

  -- ---------- history from two days ago ----------
  INSERT INTO public.apartment_updates (apartment_id, created_by, title, description, created_at)
  VALUES (v_apt, v_admin, 'OLD update', 'before', v_old);
  INSERT INTO public.chat_messages (apartment_id, user_id, message, created_at)
  VALUES (v_apt, v_admin, 'OLD message', v_old);
  INSERT INTO public.polls (apartment_id, title, status, created_at, updated_at)
  VALUES (v_apt, 'OLD poll', 'active', v_old, v_old) RETURNING id INTO v_poll_old;
  INSERT INTO public.poll_options (poll_id, label, position) VALUES (v_poll_old, 'A', 0), (v_poll_old, 'B', 1);
  INSERT INTO public.chores (apartment_id, title, due_date, created_at, updated_at)
  VALUES (v_apt, 'OLD chore', CURRENT_DATE - 2, v_old, v_old);
  INSERT INTO public.chore_completions (apartment_id, series_id, title, due_date, completed_at)
  VALUES (v_apt, gen_random_uuid(), 'OLD chore done', CURRENT_DATE - 2, v_old);
  INSERT INTO public.expenses (apartment_id, title, total_amount, created_at, updated_at)
  VALUES (v_apt, 'OLD expense', 30, v_old, v_old) RETURNING id INTO v_exp_old;
  INSERT INTO public.expense_shares (expense_id, user_id, amount) VALUES (v_exp_old, v_admin, 30);
  INSERT INTO public.meetings (apartment_id, host_id, title, kind, status, started_at, ended_at, created_at, updated_at)
  VALUES (v_apt, v_admin, 'OLD ended call', 'video', 'ended', v_old, v_old + INTERVAL '1 hour', v_old, v_old)
  RETURNING id INTO v_m_ended;
  INSERT INTO public.meeting_participants (meeting_id, user_id, joined_at, left_at)
  VALUES (v_m_ended, v_admin, v_old, v_old + INTERVAL '1 hour');
  INSERT INTO public.meetings (apartment_id, host_id, title, kind, status, created_at, updated_at)
  VALUES (v_apt, v_admin, 'OLD cancelled call', 'voice', 'cancelled', v_old, v_old)
  RETURNING id INTO v_m_cancelled;
  INSERT INTO public.meetings (apartment_id, host_id, title, kind, status, scheduled_at, created_at, updated_at)
  VALUES (v_apt, v_admin, 'Upcoming call', 'voice', 'scheduled', NOW() + INTERVAL '1 day', v_old, v_old)
  RETURNING id INTO v_m_upcoming;
  INSERT INTO public.meetings (apartment_id, host_id, title, kind, status, started_at, created_at, updated_at)
  VALUES (v_apt, v_admin, 'Live call', 'video', 'live', NOW() - INTERVAL '5 minutes', v_old, v_old)
  RETURNING id INTO v_m_live;
  INSERT INTO public.laundry_bookings (apartment_id, user_id, booking_date, start_time, end_time, created_at, updated_at)
  VALUES (v_apt, v_admin, CURRENT_DATE - 2, '09:00', '10:00', v_old, v_old) RETURNING id INTO v_l_past;
  INSERT INTO public.laundry_bookings (apartment_id, user_id, booking_date, start_time, end_time, created_at, updated_at)
  VALUES (v_apt, v_admin, CURRENT_DATE + 2, '09:00', '10:00', v_old, v_old) RETURNING id INTO v_l_future;
  INSERT INTO public.apartment_activity (apartment_id, actor_id, action, created_at)
  VALUES (v_apt, v_admin, 'invite_regenerated', v_old);

  -- ---------- the newcomer joins with the code ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_new::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code, v_new);
  RESET ROLE;

  -- ---------- new things, after the join ----------
  INSERT INTO public.apartment_updates (apartment_id, created_by, title, description)
  VALUES (v_apt, v_admin, 'NEW update', 'after');
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_admin, 'NEW message');
  INSERT INTO public.polls (apartment_id, title, status) VALUES (v_apt, 'NEW poll', 'active') RETURNING id INTO v_poll_new;
  INSERT INTO public.poll_options (poll_id, label, position) VALUES (v_poll_new, 'A', 0), (v_poll_new, 'B', 1);
  INSERT INTO public.chores (apartment_id, title, due_date) VALUES (v_apt, 'NEW chore', CURRENT_DATE + 1);
  INSERT INTO public.expenses (apartment_id, title, total_amount) VALUES (v_apt, 'NEW expense', 20) RETURNING id INTO v_exp_new;
  INSERT INTO public.expense_shares (expense_id, user_id, amount) VALUES (v_exp_new, v_admin, 10), (v_exp_new, v_new, 10);
  INSERT INTO public.meetings (apartment_id, host_id, title, kind) VALUES (v_apt, v_admin, 'NEW call', 'voice')
  RETURNING id INTO v_m_new;

  -- ==========================================================
  -- What the NEWCOMER sees
  -- ==========================================================
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_new::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);

  SELECT count(*) INTO v_n FROM public.apartment_updates WHERE apartment_id = v_apt AND title LIKE 'OLD%';
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL updates: newcomer sees % old update(s)', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.apartment_updates WHERE apartment_id = v_apt AND title = 'NEW update';
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL updates: newcomer does not see the new update'; END IF;

  SELECT count(*) INTO v_n FROM public.chat_messages WHERE apartment_id = v_apt AND message = 'OLD message';
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL chat: newcomer sees old messages'; END IF;
  SELECT count(*) INTO v_n FROM public.chat_messages WHERE apartment_id = v_apt AND message = 'NEW message';
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL chat: newcomer does not see the new message'; END IF;
  -- The badge counts messages strictly after the join moment; inside this
  -- transaction the NEW message has the same now() as the join, so 0 here
  -- proves the OLD messages are not counted.
  IF public.get_chat_unread_count(v_apt) <> 0 THEN
    RAISE EXCEPTION 'FAIL chat: unread badge counts old messages (%)', public.get_chat_unread_count(v_apt);
  END IF;

  SELECT count(*) INTO v_n FROM public.polls WHERE apartment_id = v_apt AND title = 'OLD poll';
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL polls: newcomer sees the old poll'; END IF;
  SELECT count(*) INTO v_n FROM public.poll_options WHERE poll_id = v_poll_old;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL polls: newcomer sees old poll options'; END IF;
  SELECT count(*) INTO v_n FROM public.polls WHERE id = v_poll_new;
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL polls: newcomer does not see the new poll'; END IF;

  SELECT count(*) INTO v_n FROM public.chores WHERE apartment_id = v_apt AND title = 'OLD chore';
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL chores: newcomer sees the old chore'; END IF;
  SELECT count(*) INTO v_n FROM public.chore_completions WHERE apartment_id = v_apt;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL chores: newcomer sees old chore history'; END IF;
  SELECT count(*) INTO v_n FROM public.chores WHERE apartment_id = v_apt AND title = 'NEW chore';
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL chores: newcomer does not see the new chore'; END IF;

  SELECT count(*) INTO v_n FROM public.expenses WHERE id = v_exp_old;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL expenses: newcomer sees the old expense'; END IF;
  SELECT count(*) INTO v_n FROM public.expense_shares WHERE expense_id = v_exp_old;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL expenses: newcomer sees old expense shares'; END IF;
  SELECT count(*) INTO v_n FROM public.expense_shares WHERE expense_id = v_exp_new;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL expenses: newcomer does not see the new expense split (%)', v_n; END IF;

  SELECT array_agg(id) INTO v_ids FROM public.meetings WHERE apartment_id = v_apt;
  IF v_m_ended = ANY(v_ids) OR v_m_cancelled = ANY(v_ids) THEN
    RAISE EXCEPTION 'FAIL meetings: newcomer sees calls that ended or were cancelled before joining';
  END IF;
  IF NOT (v_m_upcoming = ANY(v_ids) AND v_m_live = ANY(v_ids) AND v_m_new = ANY(v_ids)) THEN
    RAISE EXCEPTION 'FAIL meetings: newcomer misses upcoming, live or new calls';
  END IF;
  SELECT count(*) INTO v_n FROM public.meeting_participants WHERE meeting_id = v_m_ended;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL meetings: newcomer sees who attended an old call'; END IF;
  IF NOT app_security.can_join_meeting(v_m_live, v_new) THEN
    RAISE EXCEPTION 'FAIL meetings: newcomer can no longer join a live call';
  END IF;

  SELECT count(*) INTO v_n FROM public.laundry_bookings WHERE id = v_l_past;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL laundry: newcomer sees a past booking from before joining'; END IF;
  SELECT count(*) INTO v_n FROM public.laundry_bookings WHERE id = v_l_future;
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL laundry: newcomer cannot see an upcoming booking (would double-book)'; END IF;

  SELECT count(*) INTO v_n FROM public.apartment_activity WHERE apartment_id = v_apt AND created_at < NOW();
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL activity: newcomer sees % old activity entries', v_n; END IF;

  -- The newcomer can still take part.
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_new, 'hello');
  SELECT count(*) INTO v_n FROM public.chat_messages WHERE apartment_id = v_apt AND user_id = v_new;
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL chat: newcomer cannot post'; END IF;
  RESET ROLE;

  -- ==========================================================
  -- The EXISTING admin still sees everything
  -- ==========================================================
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_admin::TEXT, 'role', 'authenticated', 'aud', 'authenticated')::TEXT, true);

  SELECT count(*) INTO v_n FROM public.apartment_updates WHERE apartment_id = v_apt;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL regression: admin sees % of 2 updates', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.chat_messages WHERE apartment_id = v_apt;
  IF v_n <> 3 THEN RAISE EXCEPTION 'FAIL regression: admin sees % of 3 messages', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.polls WHERE apartment_id = v_apt;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL regression: admin sees % of 2 polls', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.chores WHERE apartment_id = v_apt;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL regression: admin sees % of 2 chores', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.expenses WHERE apartment_id = v_apt;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL regression: admin sees % of 2 expenses', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.meetings WHERE apartment_id = v_apt;
  IF v_n <> 5 THEN RAISE EXCEPTION 'FAIL regression: admin sees % of 5 meetings', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.meeting_participants WHERE meeting_id = v_m_ended;
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL regression: admin lost old call attendance'; END IF;
  SELECT count(*) INTO v_n FROM public.laundry_bookings WHERE apartment_id = v_apt;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL regression: admin sees % of 2 laundry bookings', v_n; END IF;
  RESET ROLE;

  -- Everything above is undone by this error (nothing is saved).
  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END;
$$;
