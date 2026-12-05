-- ============================================================
-- ElliMate tests for migration 009 (final release)
-- Run after all migrations. Everything is rolled back at the end.
-- Users: Ada (main admin), Bob (admin), Cara (member), Dan (member who is
-- removed), Eve (joins later), Finn (outsider).
-- ============================================================

BEGIN;

-- Runs a statement as the current user and checks it fails with the
-- expected error text.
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
  v_dan  UUID := gen_random_uuid();
  v_eve  UUID := gen_random_uuid();
  v_finn UUID := gen_random_uuid();
  v_apt  UUID;
  v_apt2 UUID;
  v_code TEXT;
  v_old_code TEXT;
  v_info JSONB;
  v_res JSONB;
  v_count INT;
  v_txt TEXT;
  v_msg_ada UUID;
  v_msg_bob UUID;
  v_msg_cara UUID;
  v_msg_old UUID;
  v_poll UUID;
  v_poll2 UUID;
  v_opt1 UUID;
  v_opt2 UUID;
  v_exp UUID;
  v_pay UUID;
  v_ts TIMESTAMPTZ;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 009 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_ada,  'ada9@test.com',  '{"name":"Ada"}'),
    (v_bob,  'bob9@test.com',  '{"name":"Bob"}'),
    (v_cara, 'cara9@test.com', '{"name":"Cara"}'),
    (v_dan,  'dan9@test.com',  '{"name":"Dan"}'),
    (v_eve,  'eve9@test.com',  '{"name":"Eve"}'),
    (v_finn, 'finn9@test.com', '{"name":"Finn"}');

  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_res := public.create_apartment_with_admin('Flat Nine', NULL, 'IGNORED', NULL);
  v_apt := (v_res ->> 'id')::UUID;
  v_code := v_res ->> 'invite_code';

  -- ----------------------------------------------------------
  -- TEST 1: secure server-generated code; creator is the main admin
  -- ----------------------------------------------------------
  IF v_code IS NULL OR v_code !~ '^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{8}$' THEN
    RAISE EXCEPTION 'FAIL [1]: code %', v_code;
  END IF;
  IF (SELECT owner_id FROM public.apartments WHERE id = v_apt) <> v_ada THEN
    RAISE EXCEPTION 'FAIL [1]: owner not set';
  END IF;
  PERFORM public.t_as(v_bob);   PERFORM public.join_apartment_by_code(lower(v_code));
  PERFORM public.t_as(v_cara);  v_res := public.join_apartment_by_code(v_code);
  IF v_res ? 'invite_code' THEN RAISE EXCEPTION 'FAIL [1]: join returned the code'; END IF;
  PERFORM public.t_as(v_dan);   PERFORM public.join_apartment_by_code(v_code);
  RAISE NOTICE 'PASS [1]: 8-character secure code, creator is main admin, join response hides the code.';

  -- Everyone so far "joined two hours ago" so later content is newer
  RESET ROLE;
  UPDATE public.apartment_members
  SET history_from = NOW() - INTERVAL '2 hours', joined_at = NOW() - INTERVAL '2 hours'
  WHERE apartment_id = v_apt;
  SET LOCAL ROLE authenticated;

  -- ----------------------------------------------------------
  -- TEST 2: roles - only the main admin promotes/demotes
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''admin'')', v_apt, v_cara), 'only_owner', '2a');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_role(v_apt, v_bob, 'admin');
  IF (SELECT role FROM public.apartment_members WHERE apartment_id = v_apt AND user_id = v_bob) <> 'admin' THEN
    RAISE EXCEPTION 'FAIL [2]: Bob not promoted';
  END IF;
  -- Bob is an admin but not the main admin
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''admin'')', v_apt, v_cara), 'only_owner', '2b');
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''member'')', v_apt, v_ada), 'only_owner', '2c');
  PERFORM public.t_expect_error(format('SELECT public.remove_apartment_member(%L, %L)', v_apt, v_ada), 'cannot_remove_owner', '2d');
  PERFORM public.t_expect_error(format('SELECT public.transfer_apartment_ownership(%L, %L)', v_apt, v_bob), 'only_owner', '2e');
  -- Plain table writes are refused
  PERFORM public.t_expect_error(format('UPDATE public.apartment_members SET role = ''member'' WHERE apartment_id = %L AND user_id = %L', v_apt, v_ada), 'permission denied', '2f');
  PERFORM public.t_expect_error(format('UPDATE public.apartments SET owner_id = %L WHERE id = %L', v_bob, v_apt), 'permission denied', '2g');
  PERFORM public.t_expect_error(format('DELETE FROM public.apartment_members WHERE apartment_id = %L AND user_id = %L', v_apt, v_ada), 'permission denied', '2h');
  PERFORM public.t_expect_error(format('INSERT INTO public.apartment_members (apartment_id, user_id, role) VALUES (%L, %L, ''admin'')', v_apt, v_finn), 'permission denied', '2i');
  -- Admins can still edit the name
  UPDATE public.apartments SET name = 'Flat 9' WHERE id = v_apt;
  IF (SELECT name FROM public.apartments WHERE id = v_apt) <> 'Flat 9' THEN RAISE EXCEPTION 'FAIL [2]: rename'; END IF;
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''member'')', v_apt, v_ada), 'cannot_change_owner_role', '2j');
  SELECT COUNT(*) INTO v_count FROM public.apartment_activity
  WHERE apartment_id = v_apt AND action = 'admin_promoted' AND target_user_id = v_bob AND actor_id = v_ada;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [2]: promotion not logged'; END IF;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title = 'You are now an admin') THEN
    RAISE EXCEPTION 'FAIL [2]: Bob not notified';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [2]: Only the main admin changes roles; admins cannot touch the main admin; direct writes refused; logged.';

  -- ----------------------------------------------------------
  -- TEST 3: removing members
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_role(v_apt, v_cara, 'admin');
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.remove_apartment_member(%L, %L)', v_apt, v_cara), 'only_owner_removes_admins', '3a');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_role(v_apt, v_cara, 'member');
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT public.remove_apartment_member(%L, %L)', v_apt, v_dan), 'unauthorized', '3b');
  RAISE NOTICE 'PASS [3]: Only the main admin removes admins; members cannot remove anyone.';

  -- ----------------------------------------------------------
  -- TEST 4: invitation codes
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT invite_code FROM public.apartments WHERE id = %L', v_apt), 'permission denied', '4a');
  v_info := public.get_invite_info(v_apt);
  IF v_info ->> 'code' IS NOT NULL OR (v_info ->> 'can_manage')::BOOLEAN THEN RAISE EXCEPTION 'FAIL [4]: member got %', v_info; END IF;
  PERFORM public.t_expect_error(format('SELECT public.regenerate_apartment_invite_code(%L)', v_apt), 'unauthorized', '4b');
  PERFORM public.t_expect_error(format('SELECT public.revoke_apartment_invite_code(%L)', v_apt), 'unauthorized', '4c');
  PERFORM public.t_expect_error(format('SELECT public.set_invite_sharing(%L, true)', v_apt), 'unauthorized', '4d');

  PERFORM public.t_as(v_bob);   -- an ordinary admin manages codes
  PERFORM public.set_invite_sharing(v_apt, TRUE);
  PERFORM public.t_as(v_cara);
  IF public.get_invite_info(v_apt) ->> 'code' <> v_code THEN RAISE EXCEPTION 'FAIL [4]: sharing allowed but no code'; END IF;

  PERFORM public.t_as(v_finn);
  v_info := public.preview_invite(v_code);
  IF v_info ->> 'apartment_name' <> 'Flat 9' OR (v_info ->> 'member_count')::INT <> 4 OR v_info ? 'invite_code' OR v_info ? 'id' THEN
    RAISE EXCEPTION 'FAIL [4]: preview %', v_info;
  END IF;

  PERFORM public.t_as(v_bob);
  v_old_code := v_code;
  v_code := public.regenerate_apartment_invite_code(v_apt) ->> 'invite_code';
  IF v_code = v_old_code THEN RAISE EXCEPTION 'FAIL [4]: same code'; END IF;
  PERFORM public.t_as(v_finn);
  PERFORM public.t_expect_error(format('SELECT public.join_apartment_by_code(%L)', v_old_code), 'invalid_invite_code', '4e');
  PERFORM public.t_expect_error(format('SELECT public.preview_invite(%L)', v_old_code), 'invalid_invite_code', '4f');

  PERFORM public.t_as(v_ada);
  PERFORM public.revoke_apartment_invite_code(v_apt);
  v_info := public.get_invite_info(v_apt);
  IF (v_info ->> 'active')::BOOLEAN OR v_info ->> 'code' IS NOT NULL OR v_info ->> 'revoked_at' IS NULL THEN
    RAISE EXCEPTION 'FAIL [4]: revoke info %', v_info;
  END IF;
  PERFORM public.t_as(v_finn);
  PERFORM public.t_expect_error(format('SELECT public.join_apartment_by_code(%L)', v_code), 'invalid_invite_code', '4g');
  SELECT COUNT(*) INTO v_count FROM public.apartment_members WHERE apartment_id = v_apt;
  PERFORM public.t_as(v_ada);
  SELECT COUNT(*) INTO v_count FROM public.apartment_members WHERE apartment_id = v_apt;
  IF v_count <> 4 THEN RAISE EXCEPTION 'FAIL [4]: members changed (%)', v_count; END IF;
  SELECT COUNT(*) INTO v_count FROM public.apartment_activity
  WHERE apartment_id = v_apt AND action IN ('invite_regenerated', 'invite_revoked', 'invite_sharing_changed');
  IF v_count <> 3 THEN RAISE EXCEPTION 'FAIL [4]: % invite log entries', v_count; END IF;
  v_code := public.regenerate_apartment_invite_code(v_apt) ->> 'invite_code';
  RAISE NOTICE 'PASS [4]: Codes hidden from members unless sharing is on; regenerate/revoke stop old codes at once; members kept; preview shows name and size only.';

  -- ----------------------------------------------------------
  -- TEST 5: content created before a member joined is hidden from them
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_ada);
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_ada, 'Old news') RETURNING id INTO v_msg_old;
  INSERT INTO public.apartment_updates (apartment_id, created_by, title, description) VALUES (v_apt, v_ada, 'Old update', 'Before Eve');
  PERFORM public.save_chore(v_apt, 'Old chore', CURRENT_DATE + 1);
  v_exp := public.save_expense(v_apt, 'Old bill', 30, 'equal',
    jsonb_build_array(jsonb_build_object('user_id', v_ada), jsonb_build_object('user_id', v_bob)));
  v_poll := public.save_poll(v_apt, 'Old poll', '["Yes","No"]'::JSONB, p_activate => TRUE);
  RESET ROLE;
  UPDATE public.chat_messages SET created_at = NOW() - INTERVAL '1 hour' WHERE apartment_id = v_apt;
  UPDATE public.apartment_updates SET created_at = NOW() - INTERVAL '1 hour' WHERE apartment_id = v_apt;
  SET LOCAL session_replication_role = replica;  -- the chore trigger keeps created_at
  UPDATE public.chores SET created_at = NOW() - INTERVAL '1 hour' WHERE apartment_id = v_apt;
  SET LOCAL session_replication_role = origin;
  UPDATE public.expenses SET created_at = NOW() - INTERVAL '1 hour' WHERE apartment_id = v_apt;
  UPDATE public.polls SET created_at = NOW() - INTERVAL '1 hour' WHERE apartment_id = v_apt;
  SET LOCAL ROLE authenticated;

  PERFORM public.t_as(v_eve);
  PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_ada);
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_ada, 'Welcome Eve') RETURNING id INTO v_msg_ada;

  PERFORM public.t_as(v_eve);
  SELECT COUNT(*) INTO v_count FROM public.chat_messages WHERE apartment_id = v_apt;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [5]: Eve sees % messages', v_count; END IF;
  SELECT concat_ws(',',
    CASE WHEN EXISTS (SELECT 1 FROM public.apartment_updates WHERE apartment_id = v_apt) THEN 'updates' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.chores WHERE apartment_id = v_apt) THEN 'chores' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.expenses WHERE apartment_id = v_apt) THEN 'expenses' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.expense_shares WHERE expense_id = v_exp) THEN 'shares' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.polls WHERE apartment_id = v_apt) THEN 'polls' END) INTO v_txt;
  IF v_txt <> '' THEN RAISE EXCEPTION 'FAIL [5]: Eve sees old %', v_txt; END IF;
  PERFORM public.t_expect_error(format('SELECT public.hide_chat_message(%L)', v_msg_old), 'not_your_message', '5a');
  PERFORM public.t_expect_error(format('SELECT public.get_poll_results(%L)', v_poll), 'poll_not_found', '5b');
  -- (one transaction = one NOW(): only the old message could be counted, and must not be)
  IF public.get_chat_unread_count(v_apt) <> 0 THEN RAISE EXCEPTION 'FAIL [5]: Eve unread %', public.get_chat_unread_count(v_apt); END IF;

  PERFORM public.t_as(v_cara);  -- existing member keeps history
  SELECT COUNT(*) INTO v_count FROM public.chat_messages WHERE apartment_id = v_apt;
  IF v_count <> 2 OR NOT EXISTS (SELECT 1 FROM public.apartment_updates WHERE apartment_id = v_apt)
     OR NOT EXISTS (SELECT 1 FROM public.chores WHERE apartment_id = v_apt)
     OR NOT EXISTS (SELECT 1 FROM public.expenses WHERE apartment_id = v_apt)
     OR NOT EXISTS (SELECT 1 FROM public.polls WHERE apartment_id = v_apt) THEN
    RAISE EXCEPTION 'FAIL [5]: existing member lost history';
  END IF;

  PERFORM public.t_as(v_ada);
  PERFORM public.remove_apartment_member(v_apt, v_dan);
  PERFORM public.t_as(v_dan);   -- former member loses everything
  IF EXISTS (SELECT 1 FROM public.chat_messages WHERE apartment_id = v_apt)
     OR EXISTS (SELECT 1 FROM public.polls WHERE apartment_id = v_apt)
     OR EXISTS (SELECT 1 FROM public.apartments WHERE id = v_apt) THEN
    RAISE EXCEPTION 'FAIL [5]: former member still sees content';
  END IF;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.chat_messages WHERE id = v_msg_old) THEN
    RAISE EXCEPTION 'FAIL [5]: old record deleted';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [5]: New member sees only newer chat/updates/chores/expenses/polls; existing members keep history; former members see nothing; nothing deleted.';

  -- ----------------------------------------------------------
  -- TEST 6: deleting for me / for everyone
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_bob);
  INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_name, attachment_type)
  VALUES (v_apt, v_bob, 'See file', v_apt || '/' || v_bob || '/plan.pdf', 'plan.pdf', 'document')
  RETURNING id INTO v_msg_bob;
  PERFORM public.t_as(v_cara);
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_cara, 'Hi all') RETURNING id INTO v_msg_cara;

  -- Cara hides Bob's attachment only, then Bob's whole message, for herself
  PERFORM public.hide_chat_message(v_msg_bob, TRUE);
  IF NOT EXISTS (SELECT 1 FROM public.chat_messages WHERE id = v_msg_bob) THEN RAISE EXCEPTION 'FAIL [6]: attachment hide hid the text'; END IF;
  PERFORM public.hide_chat_message(v_msg_bob);
  IF EXISTS (SELECT 1 FROM public.chat_messages WHERE id = v_msg_bob) THEN RAISE EXCEPTION 'FAIL [6]: hide for me failed'; END IF;
  PERFORM public.t_expect_error(format('INSERT INTO public.chat_message_hidden (message_id, user_id) VALUES (%L, %L)', v_msg_ada, v_ada), 'permission denied', '6a');
  PERFORM public.t_expect_error(format('SELECT public.delete_chat_message(%L)', v_msg_bob), 'not_your_message', '6b');
  PERFORM public.t_expect_error(format('SELECT public.delete_chat_attachment(%L)', v_msg_bob), 'not_your_message', '6c');
  DELETE FROM public.chat_messages WHERE id = v_msg_ada;  -- no DELETE policy: no-op
  PERFORM public.t_as(v_bob);
  IF NOT EXISTS (SELECT 1 FROM public.chat_messages WHERE id = v_msg_bob AND deleted_at IS NULL) THEN
    RAISE EXCEPTION 'FAIL [6]: hiding affected the sender';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.chat_messages WHERE id = v_msg_ada) THEN RAISE EXCEPTION 'FAIL [6]: direct delete worked'; END IF;

  -- Sender deletes own attachment for everyone; text stays
  v_res := public.delete_chat_attachment(v_msg_bob);
  IF v_res -> 'removed_paths' ->> 0 <> v_apt || '/' || v_bob || '/plan.pdf' OR v_res ->> 'deleted_at' IS NOT NULL
     OR v_res ->> 'message' <> 'See file' OR v_res ->> 'attachment_deleted_by' <> v_bob::TEXT THEN
    RAISE EXCEPTION 'FAIL [6]: attachment delete %', v_res;
  END IF;

  -- Bob (admin, not main) deletes Cara's message, but not Ada's
  PERFORM public.delete_chat_message(v_msg_cara);
  PERFORM public.t_expect_error(format('SELECT public.delete_chat_message(%L)', v_msg_ada), 'protected_owner_message', '6d');
  PERFORM public.t_as(v_ada);
  PERFORM public.delete_chat_message(v_msg_bob);   -- main admin deletes an admin's message
  SELECT COUNT(*) INTO v_count FROM public.chat_messages WHERE id IN (v_msg_cara, v_msg_bob) AND deleted_at IS NOT NULL AND message = '';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [6]: deleted for everyone %', v_count; END IF;
  SELECT COUNT(*) INTO v_count FROM public.apartment_activity
  WHERE apartment_id = v_apt AND action = 'message_deleted_by_admin';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [6]: % moderation log entries', v_count; END IF;
  PERFORM public.delete_chat_message(v_msg_ada);   -- own message
  RAISE NOTICE 'PASS [6]: Hide for me (message or attachment) only affects that user; sender/admin delete for everyone; admins cannot delete the main admin''s messages; logged without content.';

  -- ----------------------------------------------------------
  -- TEST 7: read receipts and privacy
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_bob);
  PERFORM public.mark_chat_delivered(v_apt);
  PERFORM public.mark_chat_read(v_apt);
  PERFORM public.t_as(v_cara);
  SELECT read_at INTO v_ts FROM public.chat_receipts WHERE apartment_id = v_apt AND user_id = v_bob;
  IF v_ts IS NULL THEN RAISE EXCEPTION 'FAIL [7]: Cara cannot see Bob''s read receipt'; END IF;
  IF EXISTS (SELECT 1 FROM public.chat_reads WHERE user_id = v_bob) THEN
    RAISE EXCEPTION 'FAIL [7]: private read position visible';
  END IF;
  PERFORM public.t_expect_error(format('UPDATE public.chat_receipts SET read_at = NOW() WHERE user_id = %L', v_cara), 'permission denied', '7a');
  PERFORM public.t_as(v_bob);
  PERFORM public.set_read_receipts(FALSE);
  PERFORM public.mark_chat_read(v_apt);
  PERFORM public.t_as(v_cara);
  SELECT read_at, delivered_at INTO v_ts, v_ts FROM public.chat_receipts WHERE apartment_id = v_apt AND user_id = v_bob;
  IF (SELECT read_at FROM public.chat_receipts WHERE apartment_id = v_apt AND user_id = v_bob) IS NOT NULL
     OR (SELECT delivered_at FROM public.chat_receipts WHERE apartment_id = v_apt AND user_id = v_bob) IS NULL THEN
    RAISE EXCEPTION 'FAIL [7]: receipts off still shows reading';
  END IF;
  PERFORM public.t_as(v_finn);
  IF EXISTS (SELECT 1 FROM public.chat_receipts WHERE apartment_id = v_apt) THEN RAISE EXCEPTION 'FAIL [7]: outsider sees receipts'; END IF;
  PERFORM public.t_as(v_bob);
  IF (SELECT read_receipts FROM public.user_settings WHERE user_id = v_bob) THEN RAISE EXCEPTION 'FAIL [7]: setting'; END IF;
  PERFORM public.set_read_receipts(TRUE);
  RAISE NOTICE 'PASS [7]: Read/delivered receipts visible to members; turning receipts off hides reading; private read position hidden; no direct writes.';

  -- ----------------------------------------------------------
  -- TEST 8: polls
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT public.save_poll(%L, ''X'', ''["a","b"]''::jsonb)', v_apt), 'unauthorized', '8a');
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(format('SELECT public.save_poll(%L, ''X'', ''["a"]''::jsonb)', v_apt), 'poll_invalid_options', '8b');
  PERFORM public.t_expect_error(format('SELECT public.save_poll(%L, ''X'', ''["a","A"]''::jsonb)', v_apt), 'poll_invalid_options', '8c');
  PERFORM public.t_expect_error(format('SELECT public.save_poll(%L, ''X'', ''["a","b"]''::jsonb, p_expires_at => NOW() - interval ''1 minute'')', v_apt), 'poll_expiry_in_past', '8d');
  v_poll := public.save_poll(v_apt, 'Paint the hall?', '["Blue","Green","Leave it"]'::JSONB,
                             p_category => 'apartment_decisions', p_results_visibility => 'after_vote',
                             p_allow_vote_change => TRUE, p_expires_at => NOW() + INTERVAL '1 day');
  PERFORM public.t_as(v_cara);
  IF EXISTS (SELECT 1 FROM public.polls WHERE id = v_poll) THEN RAISE EXCEPTION 'FAIL [8]: draft visible to member'; END IF;
  PERFORM public.t_as(v_ada);
  PERFORM public.set_poll_status(v_poll, 'active');
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE type = 'poll' AND data ->> 'poll_id' = v_poll::TEXT AND title = 'New poll: Paint the hall?';
  IF v_count <> 3 THEN RAISE EXCEPTION 'FAIL [8]: % poll notifications (Bob, Cara, Eve expected)', v_count; END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE type = 'poll' AND user_id IN (v_ada, v_dan) AND data ->> 'poll_id' = v_poll::TEXT) THEN
    RAISE EXCEPTION 'FAIL [8]: creator or former member notified';
  END IF;
  SET LOCAL ROLE authenticated;

  PERFORM public.t_as(v_cara);
  SELECT id INTO v_opt1 FROM public.poll_options WHERE poll_id = v_poll AND position = 1;
  SELECT id INTO v_opt2 FROM public.poll_options WHERE poll_id = v_poll AND position = 2;
  v_res := public.get_poll_results(v_poll);
  IF (v_res ->> 'results_visible')::BOOLEAN OR v_res -> 'options' -> 0 ->> 'votes' IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL [8]: results shown before voting %', v_res;
  END IF;
  PERFORM public.cast_poll_vote(v_poll, v_opt1);
  PERFORM public.cast_poll_vote(v_poll, v_opt1);   -- same vote again: no double count
  PERFORM public.cast_poll_vote(v_poll, v_opt2);   -- change allowed
  PERFORM public.t_expect_error(format('INSERT INTO public.poll_votes (poll_id, user_id, option_id) VALUES (%L, %L, %L)', v_poll, v_cara, v_opt1), 'permission denied', '8e');
  PERFORM public.t_as(v_eve);
  PERFORM public.cast_poll_vote(v_poll, v_opt2);
  v_res := public.get_poll_results(v_poll);
  IF (v_res ->> 'total_votes')::INT <> 2 OR (v_res -> 'options' -> 1 ->> 'votes')::INT <> 2
     OR (v_res -> 'options' -> 0 ->> 'votes')::INT <> 0
     OR jsonb_array_length(v_res -> 'options' -> 1 -> 'voters') <> 2
     OR (v_res ->> 'my_option_id')::UUID <> v_opt2 THEN
    RAISE EXCEPTION 'FAIL [8]: results %', v_res;
  END IF;
  -- Votes are private rows
  IF (SELECT COUNT(*) FROM public.poll_votes WHERE poll_id = v_poll) <> 1 THEN RAISE EXCEPTION 'FAIL [8]: other votes visible'; END IF;
  -- Editing after votes: options locked, title can change
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.save_poll(%L, ''Paint?'', ''["Blue","Red","Leave it"]''::jsonb, %L, p_category => ''apartment_decisions'', p_results_visibility => ''after_vote'', p_expires_at => NOW() + interval ''1 day'')', v_apt, v_poll), 'poll_has_votes', '8f');
  PERFORM public.save_poll(v_apt, 'Paint the hallway?', '["Blue","Green","Leave it"]'::JSONB, v_poll,
                           p_category => 'apartment_decisions', p_results_visibility => 'after_vote',
                           p_expires_at => NOW() + INTERVAL '2 days');
  IF (SELECT total_votes FROM public.polls WHERE id = v_poll) <> 2 THEN RAISE EXCEPTION 'FAIL [8]: edit lost votes'; END IF;

  -- Anonymous poll, vote cannot be changed, then expiry closes it
  v_poll2 := public.save_poll(v_apt, 'Quiet hours at 10pm?', '["Yes","No"]'::JSONB,
                              p_is_anonymous => TRUE, p_allow_vote_change => FALSE, p_activate => TRUE,
                              p_expires_at => NOW() + INTERVAL '1 hour');
  SELECT id INTO v_opt1 FROM public.poll_options WHERE poll_id = v_poll2 AND position = 1;
  SELECT id INTO v_opt2 FROM public.poll_options WHERE poll_id = v_poll2 AND position = 2;
  PERFORM public.t_as(v_cara);
  PERFORM public.cast_poll_vote(v_poll2, v_opt1);
  PERFORM public.t_expect_error(format('SELECT public.cast_poll_vote(%L, %L)', v_poll2, v_opt2), 'vote_locked', '8g');
  PERFORM public.t_as(v_ada);
  v_res := public.get_poll_results(v_poll2);
  IF v_res -> 'options' -> 0 -> 'voters' <> 'null'::JSONB OR (v_res -> 'options' -> 0 ->> 'votes')::INT <> 1 THEN
    RAISE EXCEPTION 'FAIL [8]: anonymous poll exposed voters %', v_res;
  END IF;
  RESET ROLE;
  UPDATE public.polls SET expires_at = NOW() - INTERVAL '1 second' WHERE id = v_poll2;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_eve);
  PERFORM public.t_expect_error(format('SELECT public.cast_poll_vote(%L, %L)', v_poll2, v_opt2), 'poll_closed', '8h');
  RESET ROLE;
  IF (SELECT status FROM public.polls WHERE id = v_poll2) <> 'active' THEN
    -- the failed vote's transaction rolled back the lazy close; the schedule closes it:
    NULL;
  END IF;
  PERFORM public.process_poll_schedule();
  IF (SELECT status FROM public.polls WHERE id = v_poll2) <> 'closed' THEN RAISE EXCEPTION 'FAIL [8]: expired poll still open'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE type = 'poll' AND data ->> 'poll_id' = v_poll2::TEXT AND title LIKE 'Poll closed:%';
  IF v_count <> 4 THEN RAISE EXCEPTION 'FAIL [8]: % close notifications', v_count; END IF;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(format('SELECT public.set_poll_status(%L, ''active'')', v_poll2), 'poll_expiry_in_past', '8i');
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT public.delete_poll(%L)', v_poll), 'unauthorized', '8j');
  PERFORM public.t_as(v_bob);
  PERFORM public.delete_poll(v_poll);
  RAISE NOTICE 'PASS [8]: Polls: admin-only create/activate/close/delete, drafts hidden, one vote each, change only when allowed, results per settings, anonymous voters hidden, expiry closes on the server clock, notifications.';

  -- ----------------------------------------------------------
  -- TEST 9: notification switches and former members
  -- ----------------------------------------------------------
  RESET ROLE;
  INSERT INTO public.notification_preferences (user_id) VALUES (v_cara) ON CONFLICT (user_id) DO NOTHING;
  UPDATE public.notification_preferences SET enabled = FALSE WHERE user_id = v_cara;
  INSERT INTO public.notification_preferences (user_id) VALUES (v_bob) ON CONFLICT (user_id) DO NOTHING;
  UPDATE public.notification_preferences SET membership = FALSE WHERE user_id = v_bob;
  DELETE FROM public.notifications WHERE user_id IN (v_bob, v_cara, v_dan);
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_apt, v_ada, 'Ping');
  PERFORM public.t_as(v_finn);
  PERFORM public.join_apartment_by_code(v_code);
  RESET ROLE;
  -- Switched off (migration 010): still in the in-app history, never pushed
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara AND type <> 'system' AND push) THEN
    RAISE EXCEPTION 'FAIL [9]: master switch ignored';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara AND type = 'chat') THEN
    RAISE EXCEPTION 'FAIL [9]: in-app history lost with push off';
  END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title = 'New roommate' AND push) THEN
    RAISE EXCEPTION 'FAIL [9]: membership switch ignored';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND type = 'chat') THEN
    RAISE EXCEPTION 'FAIL [9]: Bob missed chat notification';
  END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_dan) THEN
    RAISE EXCEPTION 'FAIL [9]: former member notified';
  END IF;
  PERFORM app_security.notify_user(v_dan, 'chat', 't', 'm', jsonb_build_object('apartment_id', v_apt), 'chat_messages');
  IF EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_dan) THEN
    RAISE EXCEPTION 'FAIL [9]: notify_user reached a non-member';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [9]: Master switch and membership switch respected; former members never notified.';

  -- ----------------------------------------------------------
  -- TEST 10: currencies, decimals, paid status visible to all
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(format('SELECT public.save_expense(%L, ''Rent'', 1000.5, ''equal'', %L::jsonb, p_currency => ''JPY'')', v_apt,
    jsonb_build_array(jsonb_build_object('user_id', v_ada), jsonb_build_object('user_id', v_bob))), 'expense_invalid_amount', '10a');
  PERFORM public.t_expect_error(format('SELECT public.save_expense(%L, ''Rent'', 10, ''equal'', %L::jsonb, p_currency => ''XXX'')', v_apt,
    jsonb_build_array(jsonb_build_object('user_id', v_ada))), 'expense_invalid_currency', '10b');
  v_exp := public.save_expense(v_apt, 'Gas', 1000, 'equal',
    jsonb_build_array(jsonb_build_object('user_id', v_ada), jsonb_build_object('user_id', v_bob), jsonb_build_object('user_id', v_cara)),
    p_currency => 'JPY');
  SELECT string_agg(amount::TEXT, ',' ORDER BY amount DESC) INTO v_txt FROM public.expense_shares WHERE expense_id = v_exp;
  IF v_txt <> '334,333,333' THEN RAISE EXCEPTION 'FAIL [10]: JPY split %', v_txt; END IF;
  v_exp := public.save_expense(v_apt, 'Water', 10.001, 'equal',
    jsonb_build_array(jsonb_build_object('user_id', v_bob), jsonb_build_object('user_id', v_cara)),
    p_currency => 'KWD');
  SELECT string_agg(amount::TEXT, ',' ORDER BY amount DESC) INTO v_txt FROM public.expense_shares WHERE expense_id = v_exp;
  IF v_txt <> '5.001,5.000' THEN RAISE EXCEPTION 'FAIL [10]: KWD split %', v_txt; END IF;
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT public.submit_expense_payment(%L, 1.0005)', v_exp), 'expense_invalid_amount', '10c');
  v_pay := public.submit_expense_payment(v_exp, 2.5);
  PERFORM public.t_as(v_ada);
  PERFORM public.review_expense_payment(v_pay, TRUE);
  PERFORM public.t_as(v_cara);
  v_pay := public.submit_expense_payment(v_exp, 1);
  PERFORM public.t_as(v_eve);   -- a member without a share sees who paid
  SELECT paid_amount::TEXT || '/' || pending_amount::TEXT INTO v_txt
  FROM public.expense_shares WHERE expense_id = v_exp AND user_id = v_cara;
  IF v_txt <> '2.5/1' THEN RAISE EXCEPTION 'FAIL [10]: paid status %', v_txt; END IF;
  IF EXISTS (SELECT 1 FROM public.expense_payments WHERE expense_id = v_exp) THEN
    RAISE EXCEPTION 'FAIL [10]: payment records visible to other members';
  END IF;
  RESET ROLE;
  SELECT app_security.format_money(1234.5, 'JPY') || ' | ' || app_security.format_money(1.5, 'KWD') INTO v_txt;
  IF v_txt <> 'JPY 1,235 | KWD 1.500' THEN RAISE EXCEPTION 'FAIL [10]: format %', v_txt; END IF;
  IF (SELECT COUNT(*) FROM public.currencies) < 150 THEN RAISE EXCEPTION 'FAIL [10]: currency list'; END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [10]: ISO currencies with 0/2/3 decimals split exactly; every member sees paid/pending per share; payment records stay private.';

  -- ----------------------------------------------------------
  -- TEST 11: ownership transfer and the owner leaving
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(format('SELECT public.transfer_apartment_ownership(%L, %L)', v_apt, v_dan), 'not_member', '11a');
  PERFORM public.transfer_apartment_ownership(v_apt, v_cara);
  IF (SELECT owner_id FROM public.apartments WHERE id = v_apt) <> v_cara
     OR (SELECT role FROM public.apartment_members WHERE apartment_id = v_apt AND user_id = v_cara) <> 'admin'
     OR (SELECT role FROM public.apartment_members WHERE apartment_id = v_apt AND user_id = v_ada) <> 'admin' THEN
    RAISE EXCEPTION 'FAIL [11]: transfer';
  END IF;
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''member'')', v_apt, v_bob), 'only_owner', '11b');
  PERFORM public.t_as(v_cara);
  PERFORM public.set_member_role(v_apt, v_ada, 'member');
  PERFORM public.leave_apartment();
  PERFORM public.t_as(v_bob);
  IF (SELECT owner_id FROM public.apartments WHERE id = v_apt) <> v_bob THEN
    RAISE EXCEPTION 'FAIL [11]: owner hand-over went to %', (SELECT owner_id FROM public.apartments WHERE id = v_apt);
  END IF;
  RAISE NOTICE 'PASS [11]: Main admin transfers ownership deliberately; when the owner leaves, the longest-serving admin takes over.';

  -- ----------------------------------------------------------
  -- TEST 12: a device token belongs to one account
  -- ----------------------------------------------------------
  PERFORM public.t_as(v_eve);
  PERFORM public.register_device_token('device-token-xyz', 'android');
  PERFORM public.register_device_token('device-token-xyz', 'android');
  PERFORM public.t_as(v_finn);
  PERFORM public.register_device_token('device-token-xyz', 'android');
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.device_tokens WHERE token = 'device-token-xyz';
  IF v_count <> 1 OR (SELECT user_id FROM public.device_tokens WHERE token = 'device-token-xyz') <> v_finn THEN
    RAISE EXCEPTION 'FAIL [12]: token rows %', v_count;
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [12]: One device token row per device; it follows the last account signed in.';

  RAISE NOTICE '=== ALL 009 TESTS PASSED ===';
END $$;

ROLLBACK;
