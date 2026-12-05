-- ============================================================
-- ElliMate tests for migration 012 (member permissions).
-- Run after all migrations; everything is rolled back.
-- Users: Ada (main admin), Dan (admin), Bob and Cara (members),
-- Finn (main admin of another apartment).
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
  v_dan  UUID := gen_random_uuid();
  v_bob  UUID := gen_random_uuid();
  v_cara UUID := gen_random_uuid();
  v_finn UUID := gen_random_uuid();
  v_apt  UUID;
  v_apt2 UUID;
  v_code TEXT;
  v_res  JSONB;
  v_count INT;
  v_poll UUID;
  v_exp  UUID;
  v_upd  UUID;
  v_chore UUID;
  v_txt  TEXT;
  v_shares JSONB;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 012 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_ada,  'ada12@test.com',  '{"name":"Ada"}'),
    (v_dan,  'dan12@test.com',  '{"name":"Dan"}'),
    (v_bob,  'bob12@test.com',  '{"name":"Bob"}'),
    (v_cara, 'cara12@test.com', '{"name":"Cara"}'),
    (v_finn, 'finn12@test.com', '{"name":"Finn"}');

  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  v_res := public.create_apartment_with_admin('Flat Twelve', NULL, 'IGNORED', NULL);
  v_apt := (v_res ->> 'id')::UUID;
  v_code := v_res ->> 'invite_code';
  PERFORM public.t_as(v_dan);  PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_bob);  PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_cara); PERFORM public.join_apartment_by_code(v_code);
  PERFORM public.t_as(v_ada);  PERFORM public.set_member_role(v_apt, v_dan, 'admin');
  PERFORM public.t_as(v_finn);
  v_apt2 := (public.create_apartment_with_admin('Elsewhere', NULL, 'IGNORED', NULL) ->> 'id')::UUID;
  RESET ROLE;
  v_shares := jsonb_build_array(jsonb_build_object('user_id', v_bob),
                                jsonb_build_object('user_id', v_cara));

  -- ----------------------------------------------------------
  -- TEST 1: defaults keep today's behaviour; settings are private
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  SELECT to_jsonb(p) - 'updated_at' - 'updated_by' - 'apartment_id' INTO v_res
  FROM public.apartment_member_permissions p WHERE apartment_id = v_apt;
  IF v_res IS DISTINCT FROM '{"manage_roles":false,"create_polls":false,"create_expenses":false,"manage_chores":false,"post_updates":false,"start_calls":true}'::JSONB THEN
    RAISE EXCEPTION 'FAIL [1]: defaults %', v_res;
  END IF;
  -- Another apartment's settings are invisible
  SELECT COUNT(*) INTO v_count FROM public.apartment_member_permissions WHERE apartment_id = v_apt2;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [1]: sees another apartment'; END IF;
  -- Nobody writes the table directly
  PERFORM public.t_expect_error(
    format('UPDATE public.apartment_member_permissions SET create_polls = TRUE WHERE apartment_id = %L', v_apt),
    'permission denied', '1a');
  PERFORM public.t_as(v_ada);
  PERFORM public.t_expect_error(
    format('INSERT INTO public.apartment_member_permissions (apartment_id) VALUES (%L)', gen_random_uuid()),
    'permission denied', '1b');
  RESET ROLE;
  RAISE NOTICE 'PASS [1]: Every apartment has settings (new ones too); defaults keep admin-only creation and open meetings; members read only their own apartment''s; no direct writes.';

  -- ----------------------------------------------------------
  -- TEST 2: who may change the settings
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(
    format('SELECT public.set_member_permissions(%L, ''{"create_polls":true}'')', v_apt), 'unauthorized', '2a');
  PERFORM public.t_as(v_finn);
  PERFORM public.t_expect_error(
    format('SELECT public.set_member_permissions(%L, ''{"create_polls":true}'')', v_apt), 'unauthorized', '2b');
  PERFORM public.t_as(v_dan);
  PERFORM public.t_expect_error(
    format('SELECT public.set_member_permissions(%L, ''{"manage_roles":true}'')', v_apt), 'only_owner', '2c');
  PERFORM public.t_expect_error(
    format('SELECT public.set_member_permissions(%L, ''{"be_owner":true}'')', v_apt), 'invalid_permissions', '2d');
  PERFORM public.t_expect_error(
    format('SELECT public.set_member_permissions(%L, ''{"create_polls":"yes"}'')', v_apt), 'invalid_permissions', '2e');
  -- An admin may switch the others; sending an unchanged manage_roles is fine
  v_res := public.set_member_permissions(v_apt, '{"create_polls":true,"post_updates":true,"manage_roles":false}');
  IF NOT (v_res ->> 'create_polls')::BOOLEAN OR NOT (v_res ->> 'post_updates')::BOOLEAN THEN
    RAISE EXCEPTION 'FAIL [2]: not saved %', v_res;
  END IF;
  RESET ROLE;
  SELECT COUNT(*), MIN(details::TEXT) INTO v_count, v_txt FROM public.apartment_activity
  WHERE apartment_id = v_apt AND action = 'member_permissions_changed';
  IF v_count <> 1 OR v_txt NOT LIKE '%create_polls%' OR v_txt LIKE '%manage_roles%' THEN
    RAISE EXCEPTION 'FAIL [2]: audit % %', v_count, v_txt;
  END IF;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"create_polls":true}');  -- no change: no entry
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.apartment_activity
  WHERE apartment_id = v_apt AND action = 'member_permissions_changed';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [2]: no-op logged'; END IF;
  -- Reset for the next tests
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"create_polls":false,"post_updates":false}');
  RESET ROLE;
  RAISE NOTICE 'PASS [2]: Only this apartment''s admins change settings; only the main admin can hand out role management; bad input refused; real changes are logged once.';

  -- ----------------------------------------------------------
  -- TEST 3: polls
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(
    format('SELECT public.save_poll(%L, ''Pizza?'', ''["Yes","No"]''::jsonb)', v_apt), 'unauthorized', '3a');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"create_polls":true}');
  PERFORM public.t_as(v_bob);
  v_poll := public.save_poll(v_apt, 'Pizza?', '["Yes","No"]'::JSONB);  -- draft
  SELECT COUNT(*) INTO v_count FROM public.polls WHERE id = v_poll;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [3]: creator cannot see own draft'; END IF;
  PERFORM public.get_poll_results(v_poll);
  PERFORM public.t_as(v_cara);
  SELECT COUNT(*) INTO v_count FROM public.polls WHERE id = v_poll;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [3]: another member sees the draft'; END IF;
  -- Cara may create polls too, but not change Bob's
  PERFORM public.t_expect_error(
    format('SELECT public.save_poll(%L, ''Hijack'', ''["a","b"]''::jsonb, %L)', v_apt, v_poll), 'unauthorized', '3b');
  PERFORM public.t_expect_error(format('SELECT public.delete_poll(%L)', v_poll), 'unauthorized', '3c');
  PERFORM public.t_as(v_bob);
  PERFORM public.set_poll_status(v_poll, 'active');
  -- Switched off: Bob can no longer create or change, the poll stays
  PERFORM public.t_as(v_dan);
  PERFORM public.set_member_permissions(v_apt, '{"create_polls":false}');
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.set_poll_status(%L, ''closed'')', v_poll), 'unauthorized', '3d');
  PERFORM public.t_expect_error(
    format('SELECT public.save_poll(%L, ''More'', ''["a","b"]''::jsonb)', v_apt), 'unauthorized', '3e');
  SELECT COUNT(*) INTO v_count FROM public.polls WHERE id = v_poll AND status = 'active';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [3]: poll lost or changed'; END IF;
  -- Members can still vote; admins still manage
  PERFORM public.t_as(v_cara);
  PERFORM public.cast_poll_vote(v_poll, (SELECT id FROM public.poll_options WHERE poll_id = v_poll ORDER BY position LIMIT 1));
  PERFORM public.t_as(v_dan);
  PERFORM public.set_poll_status(v_poll, 'closed');
  RESET ROLE;
  RAISE NOTICE 'PASS [3]: Polls: members create only when allowed, see their own drafts, change only their own; switching off stops new actions and keeps the poll; voting and admins unaffected.';

  -- ----------------------------------------------------------
  -- TEST 4: shared expenses
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(
    format('SELECT public.save_expense(%L, ''Gas'', 10, ''equal'', %L::jsonb)', v_apt, v_shares), 'unauthorized', '4a');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"create_expenses":true}');
  PERFORM public.t_as(v_bob);
  v_exp := public.save_expense(v_apt, 'Gas', 10, 'equal', v_shares);
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(format('SELECT public.delete_expense(%L)', v_exp), 'unauthorized', '4b');
  PERFORM public.t_expect_error(
    format('SELECT public.save_expense(%L, ''Gas!'', 12, ''equal'', %L::jsonb, %L)', v_apt, v_shares, v_exp),
    'unauthorized', '4c');
  PERFORM public.t_as(v_bob);
  PERFORM public.save_expense(v_apt, 'Gas bill', 10, 'equal', v_shares, v_exp);
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"create_expenses":false}');
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.delete_expense(%L)', v_exp), 'unauthorized', '4d');
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.expenses WHERE id = v_exp AND title = 'Gas bill') THEN
    RAISE EXCEPTION 'FAIL [4]: expense lost';
  END IF;
  RAISE NOTICE 'PASS [4]: Expenses: members create when allowed and change only their own; switching off keeps the expense and stops changes.';

  -- ----------------------------------------------------------
  -- TEST 5: chores
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(
    format('SELECT public.save_chore(p_apartment_id => %L, p_title => ''Bins'', p_due_date => CURRENT_DATE)', v_apt),
    'unauthorized', '5a');
  PERFORM public.t_expect_error(
    format('INSERT INTO public.chores (apartment_id, title, due_date, created_by) VALUES (%L, ''x'', CURRENT_DATE, %L)', v_apt, v_bob),
    'row-level security', '5b');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"manage_chores":true}');
  PERFORM public.t_as(v_bob);
  v_chore := (public.save_chore(p_apartment_id => v_apt, p_title => 'Bins', p_due_date => CURRENT_DATE,
                                p_assignees => ARRAY[v_cara]) ->> 'id')::UUID;
  PERFORM public.t_as(v_cara);
  PERFORM public.t_expect_error(
    format('SELECT public.save_chore(p_apartment_id => %L, p_title => ''Mine now'', p_due_date => CURRENT_DATE, p_chore_id => %L)', v_apt, v_chore),
    'unauthorized', '5c');
  DELETE FROM public.chores WHERE id = v_chore;   -- silently filtered by RLS
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"manage_chores":false}');
  PERFORM public.t_as(v_bob);
  DELETE FROM public.chores WHERE id = v_chore;   -- permission off: filtered too
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.chores WHERE id = v_chore) THEN RAISE EXCEPTION 'FAIL [5]: chore deleted'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.chore_assignees WHERE chore_id = v_chore AND user_id = v_cara) THEN
    RAISE EXCEPTION 'FAIL [5]: assignment missing';
  END IF;
  RAISE NOTICE 'PASS [5]: Chores: members create and assign when allowed, only their own afterwards; others and switched-off members cannot change or delete them.';

  -- ----------------------------------------------------------
  -- TEST 6: apartment updates
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(
    format('INSERT INTO public.apartment_updates (apartment_id, created_by, title, description, category) VALUES (%L, %L, ''Hi'', ''x'', ''general'')', v_apt, v_bob),
    'row-level security', '6a');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"post_updates":true}');
  PERFORM public.t_as(v_bob);
  INSERT INTO public.apartment_updates (apartment_id, created_by, title, description, category)
  VALUES (v_apt, v_bob, 'Party Friday', 'Bring snacks', 'general') RETURNING id INTO v_upd;
  -- Posting as someone else is refused
  PERFORM public.t_expect_error(
    format('INSERT INTO public.apartment_updates (apartment_id, created_by, title, description, category) VALUES (%L, %L, ''Fake'', ''x'', ''general'')', v_apt, v_ada),
    'row-level security', '6b');
  UPDATE public.apartment_updates SET title = 'Party Saturday', created_by = v_ada WHERE id = v_upd;
  PERFORM public.t_as(v_cara);
  UPDATE public.apartment_updates SET title = 'Hacked' WHERE id = v_upd;   -- filtered
  DELETE FROM public.apartment_updates WHERE id = v_upd;                    -- filtered
  RESET ROLE;
  SELECT title INTO v_txt FROM public.apartment_updates WHERE id = v_upd AND created_by = v_bob;
  IF v_txt IS DISTINCT FROM 'Party Saturday' THEN RAISE EXCEPTION 'FAIL [6]: update now %', v_txt; END IF;
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_dan);
  PERFORM public.set_member_permissions(v_apt, '{"post_updates":false}');
  PERFORM public.t_as(v_bob);
  DELETE FROM public.apartment_updates WHERE id = v_upd;                    -- off: filtered
  PERFORM public.t_as(v_dan);
  UPDATE public.apartment_updates SET title = 'Party (moved)' WHERE id = v_upd;  -- admins still can
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.apartment_updates WHERE id = v_upd AND title = 'Party (moved)' AND created_by = v_bob) THEN
    RAISE EXCEPTION 'FAIL [6]: admin edit or kept update';
  END IF;
  RAISE NOTICE 'PASS [6]: Updates: members post (as themselves) only when allowed; authors cannot be swapped; others cannot edit or delete; admins still manage.';

  -- ----------------------------------------------------------
  -- TEST 7: voice and video meetings
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  v_res := public.create_meeting(v_apt, 'Chat', 'voice', 'all', NULL, NOW() + INTERVAL '5 minutes');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"start_calls":false}');
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(
    format('SELECT public.create_meeting(%L, ''Now'', ''voice'')', v_apt), 'calls_not_allowed', '7a');
  PERFORM public.t_expect_error(
    format('SELECT public.start_meeting(%L)', v_res ->> 'id'), 'calls_not_allowed', '7b');
  PERFORM public.t_as(v_dan);
  PERFORM public.create_meeting(v_apt, 'Admin call', 'video');   -- admins unaffected
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.meetings WHERE id = (v_res ->> 'id')::UUID AND status = 'scheduled') THEN
    RAISE EXCEPTION 'FAIL [7]: scheduled meeting changed';
  END IF;
  RAISE NOTICE 'PASS [7]: Meetings: members start/schedule calls only while allowed; existing meetings kept; admins unaffected.';

  -- ----------------------------------------------------------
  -- TEST 8: roles and the main admin's protection
  -- ----------------------------------------------------------
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''admin'')', v_apt, v_cara), 'only_owner', '8a');
  PERFORM public.t_as(v_dan);
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''admin'')', v_apt, v_cara), 'only_owner', '8b');
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"manage_roles":true}');
  PERFORM public.t_as(v_bob);
  PERFORM public.set_member_role(v_apt, v_cara, 'admin');
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''admin'')', v_apt, v_bob), 'only_owner', '8c');
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''member'')', v_apt, v_ada), 'cannot_change_owner_role', '8d');
  PERFORM public.t_as(v_dan);
  PERFORM public.t_expect_error(format('SELECT public.transfer_apartment_ownership(%L, %L)', v_apt, v_dan), 'only_owner', '8e');
  PERFORM public.t_expect_error(format('SELECT public.remove_apartment_member(%L, %L)', v_apt, v_ada), 'cannot_remove_owner', '8f');
  PERFORM public.t_as(v_finn);
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''member'')', v_apt, v_cara), 'only_owner', '8g');
  RESET ROLE;
  IF (SELECT role FROM public.apartment_members WHERE apartment_id = v_apt AND user_id = v_cara) <> 'admin' THEN
    RAISE EXCEPTION 'FAIL [8]: promotion not applied';
  END IF;
  IF (SELECT owner_id FROM public.apartments WHERE id = v_apt) <> v_ada THEN RAISE EXCEPTION 'FAIL [8]: owner changed'; END IF;
  SELECT message INTO v_txt FROM public.notifications WHERE user_id = v_cara AND title = 'You are now an admin';
  IF v_txt NOT LIKE 'You were made an admin%' THEN RAISE EXCEPTION 'FAIL [8]: notice %', v_txt; END IF;
  -- Switched off again: Bob can no longer change roles
  SET LOCAL ROLE authenticated;
  PERFORM public.t_as(v_ada);
  PERFORM public.set_member_permissions(v_apt, '{"manage_roles":false}');
  PERFORM public.t_as(v_bob);
  PERFORM public.t_expect_error(format('SELECT public.set_member_role(%L, %L, ''member'')', v_apt, v_cara), 'only_owner', '8h');
  RESET ROLE;
  RAISE NOTICE 'PASS [8]: Roles: main admin always; others only while role management is on and never for themselves; the main admin cannot be demoted, removed or replaced.';

  RAISE NOTICE '=== ALL 012 TESTS PASSED ===';
END $$;

ROLLBACK;
