-- ============================================================
-- ElliMate tests for migration 011 (voice notes and meetings).
-- Run after all migrations; everything is rolled back.
-- Users: Ada (main admin), Bob (member), Cara (member),
-- Finn (admin of another apartment).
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
  v_res JSONB;
  v_count INT;
  v_path TEXT;
  v_path2 TEXT;
  v_msg UUID := gen_random_uuid();
  v_m1 UUID;
  v_m2 UUID;
  v_m3 UUID;
  v_txt TEXT;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 011 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_ada,  'ada11@test.com',  '{"name":"Ada"}'),
    (v_bob,  'bob11@test.com',  '{"name":"Bob"}'),
    (v_cara, 'cara11@test.com', '{"name":"Cara"}'),
    (v_finn, 'finn11@test.com', '{"name":"Finn"}');

  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_res := public.create_apartment_with_admin('Flat Eleven', NULL, 'IGNORED', NULL);
  v_apt := (v_res ->> 'id')::UUID;
  v_code := v_res ->> 'invite_code';
  PERFORM public.t_as(v_bob);  PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_cara); PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_finn);
  v_apt2 := (public.create_apartment_with_admin('Elsewhere', NULL, 'IGNORED', NULL) ->> 'id')::UUID;
  RESET ROLE;
  DELETE FROM public.notifications WHERE user_id IN (v_ada, v_bob, v_cara, v_finn);

  -- ----------------------------------------------------------
  -- TEST 1: voice-note storage rules
  -- ----------------------------------------------------------
  IF (SELECT public FROM storage.buckets WHERE id = 'voice-notes') THEN
    RAISE EXCEPTION 'FAIL [1]: voice-notes bucket is public';
  END IF;
  IF (SELECT file_size_limit FROM storage.buckets WHERE id = 'voice-notes') > 10485760 THEN
    RAISE EXCEPTION 'FAIL [1]: size limit';
  END IF;
  v_path := v_apt || '/' || v_bob || '/rec1.m4a';
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  INSERT INTO storage.objects (bucket_id, name, metadata)
  VALUES ('voice-notes', v_path, '{"size": 20000, "mimetype": "audio/mp4"}');
  -- Not into someone else's folder, nor another apartment
  PERFORM public.t_expect_error(format(
    'INSERT INTO storage.objects (bucket_id, name) VALUES (''voice-notes'', %L)', v_apt || '/' || v_cara || '/x.m4a'),
    'row-level security', '1a');
  PERFORM public.t_expect_error(format(
    'INSERT INTO storage.objects (bucket_id, name) VALUES (''voice-notes'', %L)', v_apt2 || '/' || v_bob || '/x.m4a'),
    'row-level security', '1b');
  -- Before the message exists only Bob can read it
  PERFORM public.t_as(v_cara);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'voice-notes' AND name = v_path;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [1]: Cara reads an unsent recording'; END IF;
  RAISE NOTICE 'PASS [1]: Private bucket; members record only into their own folder; unsent recordings are private.';

  -- ----------------------------------------------------------
  -- TEST 2: sending a voice note
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_bob);
  -- invalid: too long, wrong type, missing file, waveform out of range
  PERFORM public.t_expect_error(format(
    'INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_name, attachment_mime, attachment_size, attachment_type, voice_duration_ms)
     VALUES (%L, %L, '''', %L, ''Voice note'', ''audio/mp4'', 20000, ''voice'', 400000)', v_apt, v_bob, v_path),
    'invalid_voice_note', '2a');
  PERFORM public.t_expect_error(format(
    'INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_name, attachment_mime, attachment_size, attachment_type, voice_duration_ms)
     VALUES (%L, %L, '''', %L, ''Voice note'', ''application/pdf'', 20000, ''voice'', 4000)', v_apt, v_bob, v_path),
    'invalid_voice_note', '2b');
  PERFORM public.t_expect_error(format(
    'INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_name, attachment_mime, attachment_size, attachment_type, voice_duration_ms)
     VALUES (%L, %L, '''', %L, ''Voice note'', ''audio/mp4'', 20000, ''voice'', 4000)', v_apt, v_bob, v_apt || '/' || v_bob || '/missing.m4a'),
    'invalid_voice_note', '2c');
  PERFORM public.t_expect_error(format(
    'INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_name, attachment_mime, attachment_size, attachment_type, voice_duration_ms, voice_waveform)
     VALUES (%L, %L, '''', %L, ''Voice note'', ''audio/mp4'', 20000, ''voice'', 4000, ''{10,500}'')', v_apt, v_bob, v_path),
    'invalid_voice_note', '2d');
  PERFORM public.t_expect_error(format(
    'INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_name, attachment_mime, attachment_size, attachment_type, voice_duration_ms)
     VALUES (%L, %L, '''', %L, ''Voice note'', ''audio/mp4'', 20000000, ''voice'', 4000)', v_apt, v_bob, v_path),
    'invalid_voice_note', '2e');

  INSERT INTO public.chat_messages (id, apartment_id, user_id, message, attachment_path, attachment_name,
                                    attachment_mime, attachment_size, attachment_type, voice_duration_ms, voice_waveform)
  VALUES (v_msg, v_apt, v_bob, '', v_path, 'Voice note', 'audio/mp4', 20000, 'voice', 12500, '{5,40,80,20}');
  -- the same recording cannot be posted twice
  PERFORM public.t_expect_error(format(
    'INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_name, attachment_mime, attachment_size, attachment_type, voice_duration_ms)
     VALUES (%L, %L, '''', %L, ''Voice note'', ''audio/mp4'', 20000, ''voice'', 12500)', v_apt, v_bob, v_path),
    'duplicate key', '2f');
  -- nor swapped later (direct writes change nothing; the trigger refuses too)
  BEGIN
    UPDATE public.chat_messages SET voice_duration_ms = 1000 WHERE id = v_msg;
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  IF (SELECT voice_duration_ms FROM public.chat_messages WHERE id = v_msg) <> 12500 THEN
    RAISE EXCEPTION 'FAIL [2g]: recording details changed';
  END IF;

  RESET ROLE;
  SELECT message INTO v_txt FROM public.notifications WHERE user_id = v_cara AND type = 'chat';
  IF v_txt IS DISTINCT FROM '🎤 Voice note (0:12)' THEN RAISE EXCEPTION 'FAIL [2]: notification "%"', v_txt; END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND type = 'chat') THEN
    RAISE EXCEPTION 'FAIL [2]: sender notified';
  END IF;
  RAISE NOTICE 'PASS [2]: Voice notes are validated (length, type, size, waveform, file exists), posted once, named in notifications.';

  -- ----------------------------------------------------------
  -- TEST 3: who can listen; deletion; orphans
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_cara);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'voice-notes' AND name = v_path;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [3]: roommate cannot listen'; END IF;
  SELECT voice_duration_ms INTO v_count FROM public.chat_messages WHERE id = v_msg;
  IF v_count <> 12500 THEN RAISE EXCEPTION 'FAIL [3]: duration not visible'; END IF;
  PERFORM public.t_as(v_finn);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'voice-notes' AND name = v_path;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [3]: other apartment can listen'; END IF;
  -- Cara cannot delete Bob's recording
  PERFORM public.t_as(v_cara);
  DELETE FROM storage.objects WHERE bucket_id = 'voice-notes' AND name = v_path;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM storage.objects WHERE name = v_path) THEN RAISE EXCEPTION 'FAIL [3]: member deleted another''s file'; END IF;

  -- Bob deletes the message for everyone: listeners lose access, details cleared
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  v_res := public.delete_chat_message(v_msg);
  IF NOT (v_res -> 'removed_paths') ? v_path THEN RAISE EXCEPTION 'FAIL [3]: removed paths %', v_res; END IF;
  PERFORM public.t_as(v_cara);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'voice-notes' AND name = v_path;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [3]: deleted voice note still readable'; END IF;
  RESET ROLE;
  IF (SELECT voice_duration_ms FROM public.chat_messages WHERE id = v_msg) IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL [3]: voice details kept after delete';
  END IF;

  -- Orphans: old, unreferenced recordings only (service role)
  v_path2 := v_apt || '/' || v_bob || '/fresh.m4a';
  INSERT INTO storage.objects (bucket_id, name, created_at) VALUES ('voice-notes', v_path2, NOW());
  UPDATE storage.objects SET created_at = NOW() - INTERVAL '2 days' WHERE name = v_path;
  SELECT COUNT(*) INTO v_count FROM public.voice_note_orphans(24, 100) o WHERE o IN (v_path, v_path2);
  IF v_count <> 1 OR NOT EXISTS (SELECT 1 FROM public.voice_note_orphans(24, 100) o WHERE o = v_path) THEN
    RAISE EXCEPTION 'FAIL [3]: orphan list wrong';
  END IF;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error('SELECT public.voice_note_orphans(24, 10)', 'permission denied', '3b');
  RESET ROLE;
  RAISE NOTICE 'PASS [3]: Only the apartment listens; deleting removes access; only owners/admins delete files; orphans listed for the service role only.';

  -- ----------------------------------------------------------
  -- TEST 4: creating and scheduling meetings
  -- ----------------------------------------------------------
  DELETE FROM public.notifications WHERE user_id IN (v_ada, v_bob, v_cara, v_finn);
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);   -- any member may create
  PERFORM public.t_expect_error(format('SELECT public.create_meeting(%L, ''Late'', ''voice'', ''all'', NULL, NOW() - INTERVAL ''1 hour'')', v_apt),
    'meeting_time_invalid', '4a');
  PERFORM public.t_expect_error(format('SELECT public.create_meeting(%L, ''X'', ''hologram'')', v_apt), 'meeting_invalid', '4b');
  PERFORM public.t_expect_error(format('SELECT public.create_meeting(%L, ''Sneaky'', ''voice'')', v_apt2), 'unauthorized', '4c');
  v_res := public.create_meeting(v_apt, 'House rules', 'video', 'all', NULL, NOW() + INTERVAL '3 hours', 'Bins and guests');
  v_m1 := (v_res ->> 'id')::UUID;
  IF v_res ->> 'status' <> 'scheduled' OR (v_res ->> 'host_id')::UUID <> v_bob THEN RAISE EXCEPTION 'FAIL [4]: %', v_res; END IF;
  PERFORM public.t_expect_error(format('INSERT INTO public.meetings (apartment_id, host_id, title, kind) VALUES (%L, %L, ''x'', ''voice'')', v_apt, v_bob),
    'permission denied', '4d');
  PERFORM public.t_expect_error(format('UPDATE public.meetings SET status = ''live'' WHERE id = %L', v_m1), 'permission denied', '4e');
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'meeting' AND title = 'Meeting scheduled: House rules';
  IF v_count <> 2 OR EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND type = 'meeting') THEN
    RAISE EXCEPTION 'FAIL [4]: % scheduled notifications (host must not be told)', v_count;
  END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_finn) THEN RAISE EXCEPTION 'FAIL [4]: other apartment told'; END IF;
  RAISE NOTICE 'PASS [4]: Members schedule meetings (future times only, valid type); writes only through functions; everyone else is told once.';

  -- ----------------------------------------------------------
  -- TEST 5: invited-only meetings and access
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(format('SELECT public.create_meeting(%L, ''Private'', ''voice'', ''invited'', ARRAY[%L]::UUID[])', v_apt, v_finn),
    'meeting_invalid_invitee', '5a');
  v_res := public.create_meeting(v_apt, 'Rent talk', 'voice', 'invited', ARRAY[v_bob]::UUID[], NOW() + INTERVAL '1 day');
  v_m2 := (v_res ->> 'id')::UUID;
  PERFORM public.t_as(v_cara);  -- not invited: cannot see it at all
  IF EXISTS (SELECT 1 FROM public.meetings WHERE id = v_m2) THEN RAISE EXCEPTION 'FAIL [5]: uninvited member sees meeting'; END IF;
  IF EXISTS (SELECT 1 FROM public.meeting_invitees WHERE meeting_id = v_m2) THEN RAISE EXCEPTION 'FAIL [5]: uninvited sees list'; END IF;
  PERFORM public.t_expect_error(format('SELECT public.cancel_meeting(%L)', v_m2), 'meeting_not_found', '5b');
  PERFORM public.t_as(v_bob);
  IF NOT EXISTS (SELECT 1 FROM public.meetings WHERE id = v_m2) THEN RAISE EXCEPTION 'FAIL [5]: invitee cannot see meeting'; END IF;
  PERFORM public.t_expect_error(format('SELECT public.cancel_meeting(%L)', v_m2), 'unauthorized', '5c');   -- not host/admin
  PERFORM public.t_as(v_finn);
  IF EXISTS (SELECT 1 FROM public.meetings WHERE apartment_id = v_apt) THEN RAISE EXCEPTION 'FAIL [5]: other apartment sees meetings'; END IF;
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara AND title LIKE '%Rent talk%') THEN
    RAISE EXCEPTION 'FAIL [5]: uninvited member notified';
  END IF;

  -- Edit: invite Cara instead of Bob -> Cara told about the meeting, Bob told he is off the list
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.update_meeting(v_m2, 'Rent talk', 'voice', 'invited', ARRAY[v_cara]::UUID[], NOW() + INTERVAL '2 days');
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara AND title = 'Meeting updated: Rent talk') THEN
    RAISE EXCEPTION 'FAIL [5]: new invitee not told';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND message = 'You are no longer invited to this meeting.') THEN
    RAISE EXCEPTION 'FAIL [5]: removed invitee not told';
  END IF;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  IF EXISTS (SELECT 1 FROM public.meetings WHERE id = v_m2) THEN RAISE EXCEPTION 'FAIL [5]: removed invitee still sees it'; END IF;
  -- Cancel: invitees told, meeting kept as history
  PERFORM public.t_as(v_ada);
  PERFORM public.cancel_meeting(v_m2);
  RESET ROLE;
  IF (SELECT status FROM public.meetings WHERE id = v_m2) <> 'cancelled' THEN RAISE EXCEPTION 'FAIL [5]: not cancelled'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara AND title = 'Meeting cancelled: Rent talk') THEN
    RAISE EXCEPTION 'FAIL [5]: cancellation not told';
  END IF;
  RAISE NOTICE 'PASS [5]: Invited-only meetings are invisible to others; only host/admins edit or cancel; changes and cancellations reach the right people.';

  -- ----------------------------------------------------------
  -- TEST 6: joining (what the meeting-token function relies on)
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT public.app_join_meeting(%L, %L)', v_cara, v_m1), 'permission denied', '6a');
  PERFORM public.t_expect_error(format('SELECT public.start_meeting(%L)', v_m1), 'unauthorized', '6b');  -- not host
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.start_meeting(%L)', v_m1), 'meeting_too_early', '6c');
  RESET ROLE;
  PERFORM public.t_expect_error(format('SELECT public.app_join_meeting(%L, %L)', v_cara, v_m1), 'meeting_not_live', '6d');
  UPDATE public.meetings SET scheduled_at = NOW() + INTERVAL '5 minutes' WHERE id = v_m1;
  DELETE FROM public.notifications WHERE type = 'meeting';
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  v_res := public.start_meeting(v_m1);
  IF v_res ->> 'status' <> 'live' THEN RAISE EXCEPTION 'FAIL [6]: not live'; END IF;
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE type = 'meeting' AND title = 'Bob started the meeting';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [6]: % started notifications', v_count; END IF;

  v_res := public.app_join_meeting(v_cara, v_m1);
  IF v_res ->> 'room' <> 'ellimate-' || v_m1 OR (v_res ->> 'is_host')::BOOLEAN OR v_res ->> 'kind' <> 'video' THEN
    RAISE EXCEPTION 'FAIL [6]: join %', v_res;
  END IF;
  PERFORM public.app_join_meeting(v_cara, v_m1);   -- reconnect: still one open record
  SELECT COUNT(*) INTO v_count FROM public.meeting_participants WHERE meeting_id = v_m1 AND user_id = v_cara AND left_at IS NULL;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: % open records', v_count; END IF;
  PERFORM public.t_expect_error(format('SELECT public.app_join_meeting(%L, %L)', v_finn, v_m1), 'meeting_not_found', '6e');
  PERFORM public.t_expect_error(format('SELECT public.app_join_meeting(%L, %L)', v_bob, v_m2), 'meeting_not_found', '6f');
  RAISE NOTICE 'PASS [6]: Only the host starts (not too early); joining needs a live meeting the user may join; records do not duplicate; clients cannot call the join function.';

  -- ----------------------------------------------------------
  -- TEST 7: leaving, ending, history, members leaving the apartment
  -- ----------------------------------------------------------
  PERFORM public.app_join_meeting(v_ada, v_m1);
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_cara);
  PERFORM public.leave_meeting(v_m1);
  PERFORM public.t_expect_error(format('SELECT public.end_meeting(%L)', v_m1), 'unauthorized', '7a');
  PERFORM public.t_as(v_ada);   -- an admin may end it for everyone
  PERFORM public.end_meeting(v_m1);
  RESET ROLE;
  IF (SELECT status FROM public.meetings WHERE id = v_m1) <> 'ended'
     OR (SELECT ended_at FROM public.meetings WHERE id = v_m1) IS NULL THEN
    RAISE EXCEPTION 'FAIL [7]: not ended';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meeting_participants WHERE meeting_id = v_m1 AND left_at IS NULL) THEN
    RAISE EXCEPTION 'FAIL [7]: open attendance after end';
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.meeting_participants WHERE meeting_id = v_m1;
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [7]: history has % rows', v_count; END IF;
  IF public.app_meeting_room(v_m1) <> 'ellimate-' || v_m1 THEN RAISE EXCEPTION 'FAIL [7]: room name'; END IF;
  PERFORM public.t_expect_error(format('SELECT public.app_join_meeting(%L, %L)', v_cara, v_m1), 'meeting_not_live', '7b');

  -- A member who leaves the apartment drops out of its live meetings
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_m3 := (public.create_meeting(v_apt, 'Quick sync', 'voice') ->> 'id')::UUID;
  RESET ROLE;
  PERFORM public.app_join_meeting(v_cara, v_m3);
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_cara);
  PERFORM public.leave_apartment();
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM public.meeting_participants WHERE meeting_id = v_m3 AND user_id = v_cara AND left_at IS NULL) THEN
    RAISE EXCEPTION 'FAIL [7]: former member still in the meeting';
  END IF;
  PERFORM public.t_expect_error(format('SELECT public.app_join_meeting(%L, %L)', v_cara, v_m3), 'meeting_not_found', '7c');
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(format('SELECT public.create_meeting(%L, ''Second'', ''voice'')', v_apt), 'meeting_already_live', '7d');
  RESET ROLE;
  RAISE NOTICE 'PASS [7]: Leave/end close attendance; history kept; ended rooms refuse joins; former members drop out; one live meeting per host.';

  -- ----------------------------------------------------------
  -- TEST 8: schedule processing and preferences
  -- ----------------------------------------------------------
  DELETE FROM public.notifications WHERE type = 'meeting';
  INSERT INTO public.notification_preferences (user_id) VALUES (v_bob) ON CONFLICT (user_id) DO NOTHING;
  UPDATE public.notification_preferences SET meetings = FALSE WHERE user_id = v_bob;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_m2 := (public.create_meeting(v_apt, 'Soon', 'voice', 'all', NULL, NOW() + INTERVAL '2 hours') ->> 'id')::UUID;
  RESET ROLE;
  UPDATE public.meetings SET scheduled_at = NOW() + INTERVAL '5 minutes' WHERE id = v_m2;
  PERFORM set_config('request.jwt.claims', '', true);   -- pg_cron: nobody signed in
  PERFORM public.process_meeting_schedule();
  PERFORM public.process_meeting_schedule();
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE title = 'Meeting soon: Soon';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [8]: % reminders (want host Ada and Bob, once)', v_count; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title = 'Meeting soon: Soon' AND NOT push) THEN
    RAISE EXCEPTION 'FAIL [8]: meetings preference ignored';
  END IF;
  UPDATE public.meetings SET scheduled_at = NOW() - INTERVAL '13 hours' WHERE id = v_m2;
  UPDATE public.meetings SET started_at = NOW() - INTERVAL '3 hours' WHERE id = v_m3;
  UPDATE public.meeting_participants SET left_at = NOW() - INTERVAL '3 hours' WHERE meeting_id = v_m3;
  PERFORM public.process_meeting_schedule();
  IF (SELECT status FROM public.meetings WHERE id = v_m2) <> 'cancelled' THEN RAISE EXCEPTION 'FAIL [8]: stale scheduled meeting kept'; END IF;
  IF (SELECT status FROM public.meetings WHERE id = v_m3) <> 'ended' THEN RAISE EXCEPTION 'FAIL [8]: abandoned live meeting kept'; END IF;
  RAISE NOTICE 'PASS [8]: One "starting soon" reminder; meetings preference stops the push only; never-started and abandoned meetings close.';

  RAISE NOTICE '=== ALL 011 TESTS PASSED ===';
END $$;

ROLLBACK;
