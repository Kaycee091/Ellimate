-- ============================================================
-- ElliMate tests for migrations 006 + 007
-- Admin chat moderation, attachments of any type, attachment privacy,
-- roommate profile function (no ambiguous overload), laundry
-- cancellation notices.
-- Run after all migrations. Everything is rolled back at the end.
-- ============================================================

BEGIN;

DO $$
DECLARE
  v_admin UUID := gen_random_uuid();
  v_bob   UUID := gen_random_uuid();
  v_cara  UUID := gen_random_uuid();
  v_dan   UUID := gen_random_uuid();
  v_apt   UUID;
  v_apt2  UUID;
  v_code  TEXT;
  v_msg   UUID;
  v_msg2  UUID;
  v_path  TEXT;
  v_json  JSONB;
  v_count INT;
  v_ok    BOOLEAN;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 006/007 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_admin, 'admin7@test.com', '{"name":"Ada"}'),
    (v_bob,   'bob7@test.com',   '{"name":"Bob"}'),
    (v_cara,  'cara7@test.com',  '{"name":"Cara"}'),
    (v_dan,   'dan7@test.com',   '{"name":"Dan"}');

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_apt := (public.create_apartment_with_admin('Flat A', NULL, '', NULL) ->> 'id')::UUID;
  RESET ROLE; -- (009: only admins read the code, through get_invite_info)
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  v_apt2 := (public.create_apartment_with_admin('Flat B', NULL, '', NULL) ->> 'id')::UUID;

  -- ----------------------------------------------------------
  -- TEST 1: any file type can be attached (own folder only)
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_path := v_apt::TEXT || '/' || v_bob::TEXT || '/abc_setup.zip';
  INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path,
                                    attachment_name, attachment_mime, attachment_size, attachment_type)
  VALUES (v_apt, v_bob, '', v_path, 'setup.zip', 'application/zip', 1024, 'file')
  RETURNING id INTO v_msg;

  v_ok := FALSE;
  BEGIN
    INSERT INTO public.chat_messages (apartment_id, user_id, message, attachment_path, attachment_type)
    VALUES (v_apt, v_bob, '', v_apt::TEXT || '/' || v_cara::TEXT || '/x.pdf', 'document');
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%invalid_attachment%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [1]: attachment in someone else''s folder accepted.'; END IF;

  RESET ROLE;
  IF EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'chat-attachments' AND allowed_mime_types IS NOT NULL) THEN
    RAISE EXCEPTION 'FAIL [1]: bucket still restricts file types.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara AND message LIKE '📎 setup.zip%') THEN
    RAISE EXCEPTION 'FAIL [1]: attachment notification text missing.';
  END IF;
  INSERT INTO storage.objects (bucket_id, name) VALUES ('chat-attachments', v_path);
  INSERT INTO storage.objects (bucket_id, name)
  VALUES ('chat-attachments', v_apt::TEXT || '/' || v_bob::TEXT || '/orphan.pdf');
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [1]: Any file type can be sent; files must be in the sender''s folder.';

  -- ----------------------------------------------------------
  -- TEST 2: attachment visibility
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'chat-attachments';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [2]: roommate sees % files (expected 1, not the orphan).', v_count; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'chat-attachments';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [2]: uploader sees % own files.', v_count; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'chat-attachments';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [2]: outsider sees chat files.'; END IF;
  RAISE NOTICE 'PASS [2]: Attachments are visible only to the apartment.';

  -- ----------------------------------------------------------
  -- TEST 3: members cannot delete or edit others'' messages
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.delete_chat_message(v_msg);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%not_your_message%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: member deleted a roommate''s message.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.edit_chat_message(v_msg, 'changed');
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%not_your_message%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: member edited a roommate''s message.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.delete_chat_message(v_msg);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%not_your_message%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: admin of another apartment deleted a message.'; END IF;
  RAISE NOTICE 'PASS [3]: Members (and other apartments'' admins) cannot touch others'' messages.';

  -- ----------------------------------------------------------
  -- TEST 4: caption of an attachment may be edited to empty
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_json := public.edit_chat_message(v_msg, 'Router setup files');
  v_json := public.edit_chat_message(v_msg, '');
  IF v_json ->> 'message' <> '' OR v_json ->> 'edited_at' IS NULL THEN
    RAISE EXCEPTION 'FAIL [4]: caption edit wrong: %', v_json;
  END IF;
  RAISE NOTICE 'PASS [4]: Attachment captions can be edited (even to empty).';

  -- ----------------------------------------------------------
  -- TEST 5: admin moderation
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  INSERT INTO public.chat_messages (apartment_id, user_id, message)
  VALUES (v_apt, v_cara, 'rude message') RETURNING id INTO v_msg2;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.edit_chat_message(v_msg2, 'admin rewrite');
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%not_your_message%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [5]: admin edited a member''s message.'; END IF;

  v_json := public.delete_chat_message(v_msg2);
  IF v_json ->> 'deleted_at' IS NULL OR (v_json ->> 'deleted_by')::UUID <> v_admin
     OR v_json ->> 'message' <> '' THEN
    RAISE EXCEPTION 'FAIL [5]: admin delete wrong: %', v_json;
  END IF;
  v_json := public.delete_chat_message(v_msg);   -- the attachment message
  IF v_json ->> 'attachment_path' IS NOT NULL THEN RAISE EXCEPTION 'FAIL [5]: attachment not cleared.'; END IF;

  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE data ->> 'message_id' IN (v_msg::TEXT, v_msg2::TEXT);
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [5]: % notification copies remain.', v_count; END IF;
  SET LOCAL ROLE authenticated;

  -- Deleted attachment is no longer readable by roommates
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'chat-attachments';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [5]: deleted attachment still readable.'; END IF;
  RAISE NOTICE 'PASS [5]: Admins can delete (not edit) members'' messages; content and files disappear.';

  -- ----------------------------------------------------------
  -- TEST 6: roommate profile function is not ambiguous
  -- ----------------------------------------------------------
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'get_roommate_profile';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: % get_roommate_profile versions exist.', v_count; END IF;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_json := public.get_roommate_profile(v_bob);
  IF v_json ->> 'name' <> 'Bob' THEN RAISE EXCEPTION 'FAIL [6]: profile not returned.'; END IF;
  v_json := public.get_roommate_profile(v_bob, v_apt);
  IF v_json ->> 'name' <> 'Bob' THEN RAISE EXCEPTION 'FAIL [6]: profile with apartment not returned.'; END IF;
  RAISE NOTICE 'PASS [6]: Roommate profiles open (single function, both call styles).';

  -- ----------------------------------------------------------
  -- TEST 7: cancelling a laundry slot tells the other roommates
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_json := public.book_laundry_slot_v2(v_apt, v_bob, CURRENT_DATE + 2, '10:00', '11:00', 0);
  PERFORM public.cancel_laundry_booking((v_json ->> 'id')::UUID);
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE title = 'Laundry slot available' AND user_id IN (v_admin, v_cara);
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [7]: % roommates told about the free slot.', v_count; END IF;
  RAISE NOTICE 'PASS [7]: Cancelled laundry slots are announced to roommates.';

  RAISE NOTICE '=== ALL 006/007 TESTS PASSED ===';
END $$;

ROLLBACK;
