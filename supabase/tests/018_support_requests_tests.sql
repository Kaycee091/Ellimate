-- ============================================================
-- ElliMate: support requests (migration 018)
-- 018_support_requests_tests.sql
--
-- Made-up accounts only (emails @example.invalid): a Super Admin, a
-- member with an apartment, a second member, an apartment main admin and
-- an account without an apartment. Ends by raising 'ALL_TESTS_PASSED', so
-- everything is rolled back.
-- ============================================================

DO $$
DECLARE
  v_tag TEXT := 'sr' || substr(md5(random()::TEXT), 1, 8);
  v_super UUID := gen_random_uuid();
  v_owner UUID := gen_random_uuid();
  v_m1 UUID := gen_random_uuid();
  v_m2 UUID := gen_random_uuid();
  v_loner UUID := gen_random_uuid();
  v_a UUID; v_code TEXT; v_req UUID; v_req2 UUID;
  v_j JSONB; v_n INT; v_u UUID; i INT;
BEGIN
  FOREACH v_u IN ARRAY ARRAY[v_super, v_owner, v_m1, v_m2, v_loner] LOOP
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
  v_a := (public.create_apartment_with_admin('Flat S ' || v_tag, NULL, NULL, v_owner) ->> 'id')::UUID;
  RESET ROLE;
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_a;
  SET LOCAL ROLE authenticated;
  FOREACH v_u IN ARRAY ARRAY[v_m1, v_m2] LOOP
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_u::TEXT, 'role', 'authenticated')::TEXT, true);
    PERFORM public.join_apartment_by_code(v_code, v_u);
  END LOOP;
  RESET ROLE;
  PERFORM platform.grant_super_admin(v_tag || '-' || left(v_super::TEXT, 8) || '@example.invalid', 'test');

  -- ---------- 1. anonymous: nothing ----------
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
  BEGIN
    PERFORM public.submit_support_request('other', 'Hello there', 'Anonymous message text');
    RAISE EXCEPTION 'FAIL: anon submitted';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN PERFORM public.my_support_requests(); RAISE EXCEPTION 'FAIL: anon listed';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RESET ROLE;

  -- ---------- 2. member submits; apartment comes from the server ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m1::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.submit_support_request('problem', '  Laundry slots ' || v_tag || '  ',
                                        'The booking button does nothing on my phone.', '1.0.0+5');
  v_req := (v_j ->> 'id')::UUID;
  IF v_j ->> 'status' <> 'open' THEN RAISE EXCEPTION 'FAIL: new request status %', v_j; END IF;

  BEGIN PERFORM public.submit_support_request('root', 'Subject', 'Long enough message'); RAISE EXCEPTION 'FAIL: bad category';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'invalid_category' THEN RAISE; END IF; END;
  BEGIN PERFORM public.submit_support_request('other', '  a ', 'Long enough message'); RAISE EXCEPTION 'FAIL: short subject';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'invalid_subject' THEN RAISE; END IF; END;
  BEGIN PERFORM public.submit_support_request('other', 'Subject', 'short'); RAISE EXCEPTION 'FAIL: short message';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'invalid_message' THEN RAISE; END IF; END;
  BEGIN PERFORM public.submit_support_request('other', 'Subject', repeat('x', 4001)); RAISE EXCEPTION 'FAIL: long message';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'invalid_message' THEN RAISE; END IF; END;

  -- Own list: present, trimmed, no internal note field.
  v_j := public.my_support_requests();
  IF jsonb_array_length(v_j) <> 1 OR v_j -> 0 ->> 'subject' <> 'Laundry slots ' || v_tag THEN
    RAISE EXCEPTION 'FAIL: own list %', v_j;
  END IF;
  IF (v_j -> 0) ? 'admin_note' OR NOT ((v_j -> 0) ? 'message') THEN RAISE EXCEPTION 'FAIL: own list fields'; END IF;

  -- No direct table access, and nobody else's requests.
  BEGIN PERFORM 1 FROM platform.support_requests; RAISE EXCEPTION 'FAIL: table readable';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m2::TEXT, 'role', 'authenticated')::TEXT, true);
  IF jsonb_array_length(public.my_support_requests()) <> 0 THEN RAISE EXCEPTION 'FAIL: roommate sees request'; END IF;

  -- Apartment main admin is not a platform admin.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner::TEXT, 'role', 'authenticated')::TEXT, true);
  BEGIN PERFORM public.admin_list_support_requests(); RAISE EXCEPTION 'FAIL: apartment admin listed';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM public.admin_update_support_request(v_req, 'closed'); RAISE EXCEPTION 'FAIL: apartment admin closed';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;

  -- Account without an apartment can still ask for help.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_loner::TEXT, 'role', 'authenticated')::TEXT, true);
  v_req2 := (public.submit_support_request('account', 'Cannot join ' || v_tag, 'My invitation code says expired.') ->> 'id')::UUID;

  -- ---------- 3. rate limit: 5 per hour ----------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m2::TEXT, 'role', 'authenticated')::TEXT, true);
  FOR i IN 1..5 LOOP
    PERFORM public.submit_support_request('feedback', 'Idea ' || i || ' ' || v_tag, 'Some feedback text here.');
  END LOOP;
  BEGIN
    PERFORM public.submit_support_request('feedback', 'Idea 6 ' || v_tag, 'Some feedback text here.');
    RAISE EXCEPTION 'FAIL: rate limit';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'too_many_requests' THEN RAISE; END IF; END;
  RESET ROLE;

  IF (SELECT apartment_id FROM platform.support_requests WHERE id = v_req) IS DISTINCT FROM v_a THEN
    RAISE EXCEPTION 'FAIL: apartment not recorded';
  END IF;
  IF (SELECT apartment_id FROM platform.support_requests WHERE id = v_req2) IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: loner got an apartment';
  END IF;

  -- ---------- 4. Super Admin inbox ----------
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.admin_list_support_requests(p_search := v_tag);
  IF (v_j ->> 'total')::INT <> 7 THEN RAISE EXCEPTION 'FAIL: inbox total %', v_j ->> 'total'; END IF;
  v_j := public.admin_list_support_requests(p_search := 'Laundry slots ' || v_tag);
  IF (v_j ->> 'total')::INT <> 1
     OR v_j -> 'rows' -> 0 ->> 'apartment_name' <> 'Flat S ' || v_tag
     OR v_j -> 'rows' -> 0 ->> 'user_email' NOT LIKE v_tag || '-%'
     OR v_j -> 'rows' -> 0 ->> 'app_version' <> '1.0.0+5' THEN
    RAISE EXCEPTION 'FAIL: inbox row %', v_j -> 'rows' -> 0;
  END IF;
  v_j := public.admin_list_support_requests(p_search := v_tag, p_limit := 3, p_offset := 6);
  IF jsonb_array_length(v_j -> 'rows') <> 1 THEN RAISE EXCEPTION 'FAIL: inbox paging'; END IF;
  BEGIN PERFORM public.admin_list_support_requests(p_status := 'done'); RAISE EXCEPTION 'FAIL: bad status';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'invalid_status' THEN RAISE; END IF; END;

  v_j := public.admin_update_support_request(v_req, 'in_progress', 'Asked for phone model');
  IF NOT (v_j ->> 'changed')::BOOLEAN THEN RAISE EXCEPTION 'FAIL: update'; END IF;
  v_j := public.admin_update_support_request(v_req, 'in_progress', 'Asked for phone model');
  IF (v_j ->> 'changed')::BOOLEAN THEN RAISE EXCEPTION 'FAIL: repeat update changed'; END IF;
  PERFORM public.admin_update_support_request(v_req, 'closed', 'Fixed in 1.0.0+6');
  v_j := public.admin_list_support_requests(p_status := 'closed', p_search := v_tag);
  IF (v_j ->> 'total')::INT <> 1 OR v_j -> 'rows' -> 0 ->> 'closed_at' IS NULL THEN
    RAISE EXCEPTION 'FAIL: closed filter %', v_j;
  END IF;
  BEGIN PERFORM public.admin_update_support_request(gen_random_uuid(), 'closed'); RAISE EXCEPTION 'FAIL: missing request';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'request_not_found' THEN RAISE; END IF; END;

  -- The member sees the new status but not the note.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_m1::TEXT, 'role', 'authenticated')::TEXT, true);
  v_j := public.my_support_requests();
  IF v_j -> 0 ->> 'status' <> 'closed' OR v_j::TEXT LIKE '%1.0.0+6%' THEN RAISE EXCEPTION 'FAIL: member view %', v_j; END IF;
  RESET ROLE;

  -- Audit: two changes, note text not copied into the log.
  SELECT count(*) INTO v_n FROM platform.audit_log
  WHERE action = 'support_request_updated' AND details ->> 'request_id' = v_req::TEXT AND actor_id = v_super;
  IF v_n <> 2 THEN RAISE EXCEPTION 'FAIL: audit entries %', v_n; END IF;
  IF EXISTS (SELECT 1 FROM platform.audit_log WHERE details::TEXT LIKE '%phone model%') THEN
    RAISE EXCEPTION 'FAIL: note copied into audit log';
  END IF;

  -- ---------- 5. suspended accounts cannot submit ----------
  INSERT INTO platform.account_status (user_id, status, reason) VALUES (v_loner, 'suspended', 'test');
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_loner::TEXT, 'role', 'authenticated')::TEXT, true);
  BEGIN
    PERFORM public.submit_support_request('account', 'Why suspended', 'Please tell me why this happened.');
    RAISE EXCEPTION 'FAIL: suspended account submitted';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  RESET ROLE;

  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END;
$$;
