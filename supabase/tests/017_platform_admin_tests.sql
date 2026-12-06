-- ============================================================
-- ElliMate: platform admin (migration 017)
-- 017_platform_admin_tests.sql
--
-- Made-up accounts only (emails @example.invalid): a Super Admin, a second
-- Super Admin, an apartment main admin, two members of another apartment
-- and one account without an apartment. Checks who may use the admin
-- functions, what they return, and that suspension really blocks an
-- account on the server. Runs in one statement that ends by raising
-- 'ALL_TESTS_PASSED', so PostgreSQL rolls everything back: nothing is
-- saved and nobody is notified.
-- ============================================================

DO $$
DECLARE
  v_tag TEXT := 'pa' || substr(md5(random()::TEXT), 1, 8);
  v_super UUID := gen_random_uuid();
  v_super2 UUID := gen_random_uuid();
  v_owner UUID := gen_random_uuid();
  v_m1 UUID := gen_random_uuid();
  v_target UUID := gen_random_uuid();
  v_loner UUID := gen_random_uuid();
  v_a UUID; v_b UUID; v_code TEXT; v_meeting UUID;
  v_j JSONB; v_n INT; v_ok BOOLEAN; v_u UUID;
  v_users_before INT;

BEGIN
  -- ---------- accounts ----------
  FOREACH v_u IN ARRAY ARRAY[v_super, v_super2, v_owner, v_m1, v_target, v_loner] LOOP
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
  UPDATE public.profiles SET name = 'Loner ' || v_tag WHERE id = v_loner;
  UPDATE public.profiles SET name = 'Target ' || v_tag WHERE id = v_target;

  -- Apartment A: owner (main admin) + super admin as a member.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner::TEXT, 'role', 'authenticated')::TEXT, true);
  v_a := (public.create_apartment_with_admin('Flat A ' || v_tag, NULL, NULL, v_owner) ->> 'id')::UUID;
  RESET ROLE;
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_a;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super::TEXT, 'role', 'authenticated')::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code, v_super);
  -- Apartment B: m1 (main admin) + target.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m1::TEXT, 'role', 'authenticated')::TEXT, true);
  v_b := (public.create_apartment_with_admin('Flat B ' || v_tag, NULL, NULL, v_m1) ->> 'id')::UUID;
  RESET ROLE;
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_b;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_target::TEXT, 'role', 'authenticated')::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code, v_target);
  RESET ROLE;

  INSERT INTO public.device_tokens (user_id, token, platform) VALUES (v_target, 'test-token-' || v_tag, 'android');
  INSERT INTO public.meetings (apartment_id, host_id, title, kind, status, started_at)
  VALUES (v_b, v_m1, 'Live ' || v_tag, 'voice', 'live', NOW()) RETURNING id INTO v_meeting;

  -- Bootstrap: only from the database (SQL editor).
  PERFORM platform.grant_super_admin(v_tag || '-' || left(v_super::TEXT, 8) || '@example.invalid', 'test');
  PERFORM platform.grant_super_admin(v_tag || '-' || left(v_super2::TEXT, 8) || '@example.invalid');

  -- ---------- 1. anonymous: no access at all ----------
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
  BEGIN
    PERFORM public.admin_overview();
    RAISE EXCEPTION 'FAIL: anon ran admin_overview';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  RESET ROLE;

  -- ---------- 2. ordinary member and apartment main admin: refused ----------
  FOREACH v_u IN ARRAY ARRAY[v_target, v_owner] LOOP
    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_u::TEXT, 'role', 'authenticated')::TEXT, true);
    IF (public.admin_whoami() ->> 'is_platform_admin')::BOOLEAN THEN
      RAISE EXCEPTION 'FAIL: % is reported as platform admin', v_u;
    END IF;
    IF public.admin_whoami() ? 'email' THEN RAISE EXCEPTION 'FAIL: whoami leaks data to non-admins'; END IF;
    BEGIN PERFORM public.admin_overview(); RAISE EXCEPTION 'FAIL: non-admin overview';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM public.admin_list_users(); RAISE EXCEPTION 'FAIL: non-admin list users';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM public.admin_get_apartment(v_a); RAISE EXCEPTION 'FAIL: non-admin apartment';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM public.admin_set_account_status(v_loner, 'suspended', 'nope'); RAISE EXCEPTION 'FAIL: non-admin suspend';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM 1 FROM platform.admins; RAISE EXCEPTION 'FAIL: platform schema readable';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM platform.grant_super_admin('x@example.invalid'); RAISE EXCEPTION 'FAIL: self-grant possible';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    RESET ROLE;
  END LOOP;

  -- ---------- 3. Super Admin ----------
  SELECT count(*) INTO v_users_before FROM auth.users WHERE deleted_at IS NULL;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.admin_whoami();
  IF NOT (v_j ->> 'is_platform_admin')::BOOLEAN THEN RAISE EXCEPTION 'FAIL: super admin not recognised'; END IF;

  v_j := public.admin_overview();
  IF (v_j ->> 'users_total')::INT <> v_users_before THEN
    RAISE EXCEPTION 'FAIL: users_total % <> %', v_j ->> 'users_total', v_users_before;
  END IF;
  IF (v_j ->> 'users_without_apartment')::INT < 2 THEN  -- loner, super2 (+ any real ones)
    RAISE EXCEPTION 'FAIL: users_without_apartment %', v_j ->> 'users_without_apartment';
  END IF;

  -- Unique accounts, not memberships.
  v_j := public.admin_list_users(p_search := v_tag);
  IF (v_j ->> 'total')::INT <> 6 THEN RAISE EXCEPTION 'FAIL: search total % (want 6)', v_j ->> 'total'; END IF;
  v_j := public.admin_list_users(p_search := v_tag, p_limit := 2);
  IF jsonb_array_length(v_j -> 'rows') <> 2 OR (v_j ->> 'total')::INT <> 6 THEN
    RAISE EXCEPTION 'FAIL: pagination';
  END IF;
  v_j := public.admin_list_users(p_search := v_tag, p_limit := 2, p_offset := 4);
  IF jsonb_array_length(v_j -> 'rows') <> 2 THEN RAISE EXCEPTION 'FAIL: last page'; END IF;
  v_j := public.admin_list_users(p_search := 'Loner ' || v_tag);
  IF (v_j ->> 'total')::INT <> 1 OR jsonb_array_length(v_j -> 'rows' -> 0 -> 'memberships') <> 0 THEN
    RAISE EXCEPTION 'FAIL: search by name / user without apartment';
  END IF;
  v_j := public.admin_list_users(p_search := v_tag, p_without_apartment := true);
  IF (v_j ->> 'total')::INT <> 2 THEN RAISE EXCEPTION 'FAIL: without-apartment filter %', v_j ->> 'total'; END IF;
  v_j := public.admin_list_users(p_search := v_tag, p_apartment_id := v_b);
  IF (v_j ->> 'total')::INT <> 2 THEN RAISE EXCEPTION 'FAIL: apartment filter %', v_j ->> 'total'; END IF;
  v_j := public.admin_list_users(p_search := left(v_owner::TEXT, 8));
  IF v_j -> 'rows' -> 0 -> 'memberships' -> 0 ->> 'role' <> 'main_admin' THEN
    RAISE EXCEPTION 'FAIL: main admin role label %', v_j -> 'rows' -> 0 -> 'memberships';
  END IF;
  v_j := public.admin_list_users(p_search := v_tag, p_registered_from := NOW() + INTERVAL '1 day');
  IF (v_j ->> 'total')::INT <> 0 THEN RAISE EXCEPTION 'FAIL: date filter'; END IF;
  v_j := public.admin_list_users(p_search := '%');
  v_n := (v_j ->> 'total')::INT;
  IF v_n <> 0 AND NOT EXISTS (SELECT 1 FROM auth.users WHERE email LIKE '%\%%') THEN
    RAISE EXCEPTION 'FAIL: wildcard not escaped (% rows)', v_n;
  END IF;
  BEGIN PERFORM public.admin_list_users(p_status := 'banana'); RAISE EXCEPTION 'FAIL: bad status accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'invalid_status' THEN RAISE; END IF;
  END;

  v_j := public.admin_get_user(v_loner);
  IF jsonb_array_length(v_j -> 'memberships') <> 0 OR v_j ->> 'status' <> 'active' THEN
    RAISE EXCEPTION 'FAIL: get_user loner';
  END IF;
  IF v_j::TEXT ILIKE '%encrypted_password%' OR v_j::TEXT ILIKE '%token%"%:%"test-token%' THEN
    RAISE EXCEPTION 'FAIL: secrets in user details';
  END IF;
  v_j := public.admin_get_user(v_target);
  IF (v_j ->> 'devices_registered')::INT <> 1 OR v_j -> 'memberships' -> 0 ->> 'role' <> 'member' THEN
    RAISE EXCEPTION 'FAIL: get_user target %', v_j;
  END IF;
  IF jsonb_array_length(v_j -> 'membership_history') < 1 THEN
    RAISE EXCEPTION 'FAIL: membership history missing';
  END IF;

  v_j := public.admin_list_apartments(p_search := v_tag);
  IF (v_j ->> 'total')::INT <> 2 THEN RAISE EXCEPTION 'FAIL: apartment search'; END IF;
  v_j := public.admin_get_apartment(v_a);
  IF jsonb_array_length(v_j -> 'members') <> 2 OR v_j -> 'members' -> 0 ->> 'role' <> 'main_admin'
     OR (v_j -> 'members' -> 0 ->> 'user_id')::UUID <> v_owner THEN
    RAISE EXCEPTION 'FAIL: apartment members %', v_j -> 'members';
  END IF;
  IF v_j ? 'invite_code' THEN RAISE EXCEPTION 'FAIL: invite code exposed'; END IF;

  v_j := public.admin_activity(200);
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_j) e
                 WHERE e ->> 'type' = 'user_registered' AND (e ->> 'user_id')::UUID = v_loner) THEN
    RAISE EXCEPTION 'FAIL: registration missing from activity';
  END IF;
  IF v_j::TEXT ILIKE '%@example.invalid%' THEN RAISE EXCEPTION 'FAIL: emails in activity'; END IF;
  IF jsonb_array_length(public.admin_growth(30)) <> 30 THEN RAISE EXCEPTION 'FAIL: growth series'; END IF;

  -- ---------- 4. Suspension ----------
  RESET ROLE;
  IF NOT app_security.can_join_meeting(v_meeting, v_target) THEN RAISE EXCEPTION 'FAIL: setup meeting'; END IF;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super::TEXT, 'role', 'authenticated')::TEXT, true);

  BEGIN PERFORM public.admin_set_account_status(v_target, 'suspended', ' '); RAISE EXCEPTION 'FAIL: no reason accepted';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'reason_required' THEN RAISE; END IF; END;
  BEGIN PERFORM public.admin_set_account_status(v_super, 'suspended', 'self'); RAISE EXCEPTION 'FAIL: self-suspend';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'cannot_change_own_account' THEN RAISE; END IF; END;
  BEGIN PERFORM public.admin_set_account_status(v_super2, 'suspended', 'other admin'); RAISE EXCEPTION 'FAIL: admin suspended';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'cannot_suspend_super_admin' THEN RAISE; END IF; END;

  v_j := public.admin_set_account_status(v_target, 'suspended', 'Spam reports from roommates');
  IF NOT (v_j ->> 'changed')::BOOLEAN THEN RAISE EXCEPTION 'FAIL: suspend'; END IF;
  v_j := public.admin_set_account_status(v_target, 'suspended', 'again');
  IF (v_j ->> 'changed')::BOOLEAN THEN RAISE EXCEPTION 'FAIL: repeated suspend changed something'; END IF;
  v_j := public.admin_list_users(p_search := v_tag, p_status := 'suspended');
  IF (v_j ->> 'total')::INT <> 1 THEN RAISE EXCEPTION 'FAIL: status filter'; END IF;
  RESET ROLE;

  SELECT count(*) INTO v_n FROM platform.audit_log
  WHERE target_user_id = v_target AND action = 'account_suspended'
    AND details ->> 'reason' = 'Spam reports from roommates' AND actor_id = v_super;
  IF v_n <> 1 THEN RAISE EXCEPTION 'FAIL: audit rows for suspension %', v_n; END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = v_target AND banned_until > NOW() + INTERVAL '100 years') THEN
    RAISE EXCEPTION 'FAIL: sign-in not blocked';
  END IF;
  IF EXISTS (SELECT 1 FROM public.device_tokens WHERE user_id = v_target) THEN
    RAISE EXCEPTION 'FAIL: devices still registered';
  END IF;
  IF app_security.can_join_meeting(v_meeting, v_target) THEN RAISE EXCEPTION 'FAIL: suspended can join calls'; END IF;

  -- The suspended account itself, with a still-valid token:
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_target::TEXT, 'role', 'authenticated')::TEXT, true);
  BEGIN
    PERFORM app_security.reject_suspended_request();
    RAISE EXCEPTION 'FAIL: API request of a suspended account allowed';
  EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM <> 'account_suspended' THEN RAISE; END IF;
  END;
  SELECT count(*) INTO v_n FROM public.apartment_members;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL: suspended account still reads members (%)', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.profiles;
  IF v_n <> 0 THEN RAISE EXCEPTION 'FAIL: suspended account still reads profiles'; END IF;
  BEGIN
    INSERT INTO public.chat_messages (apartment_id, user_id, message) VALUES (v_b, v_target, 'hi');
    RAISE EXCEPTION 'FAIL: suspended account could post';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  -- Members who are not suspended are unaffected.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m1::TEXT, 'role', 'authenticated')::TEXT, true);
  PERFORM app_security.reject_suspended_request();
  SELECT count(*) INTO v_n FROM public.apartment_members WHERE apartment_id = v_b;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL: roommate lost access (%)', v_n; END IF;

  -- Reactivate.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.admin_set_account_status(v_target, 'active');
  IF NOT (v_j ->> 'changed')::BOOLEAN THEN RAISE EXCEPTION 'FAIL: reactivate'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_target::TEXT, 'role', 'authenticated')::TEXT, true);
  PERFORM app_security.reject_suspended_request();
  SELECT count(*) INTO v_n FROM public.apartment_members WHERE apartment_id = v_b;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL: access not restored (%)', v_n; END IF;
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM auth.users WHERE id = v_target AND banned_until IS NOT NULL) THEN
    RAISE EXCEPTION 'FAIL: still banned after reactivation';
  END IF;
  IF NOT app_security.can_join_meeting(v_meeting, v_target) THEN RAISE EXCEPTION 'FAIL: calls not restored'; END IF;
  SELECT count(*) INTO v_n FROM platform.audit_log WHERE target_user_id = v_target;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL: audit entries % (want 2)', v_n; END IF;

  -- Super Admin audit view.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.admin_audit_log(10);
  IF v_j -> 'rows' -> 0 ->> 'action' <> 'account_reactivated' THEN RAISE EXCEPTION 'FAIL: audit view'; END IF;
  RESET ROLE;

  -- ---------- 5. The audit log cannot be changed ----------
  BEGIN
    UPDATE platform.audit_log SET action = 'x' WHERE target_user_id = v_target;
    RAISE EXCEPTION 'FAIL: audit log updated';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'audit_log_is_append_only' THEN RAISE; END IF;
  END;
  BEGIN
    DELETE FROM platform.audit_log WHERE target_user_id = v_target;
    RAISE EXCEPTION 'FAIL: audit log deleted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'audit_log_is_append_only' THEN RAISE; END IF;
  END;

  -- ---------- 6. A suspended Super Admin loses the dashboard ----------
  INSERT INTO platform.account_status (user_id, status, reason) VALUES (v_super2, 'suspended', 'test');
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super2::TEXT, 'role', 'authenticated')::TEXT, true);
  IF (public.admin_whoami() ->> 'is_platform_admin')::BOOLEAN THEN
    RAISE EXCEPTION 'FAIL: suspended super admin still admin';
  END IF;
  RESET ROLE;

  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END;
$$;
