-- ============================================================
-- ElliMate tests for migration 008 (shared expenses)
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
  v_code  TEXT;
  v_exp   UUID;
  v_exp2  UUID;
  v_pay   UUID;
  v_pay2  UUID;
  v_count INT;
  v_sum   NUMERIC;
  v_txt   TEXT;
  v_ok    BOOLEAN;
  v_shares JSONB;
BEGIN
  RAISE NOTICE '=== STARTING ELLIMATE 008 TEST SUITE ===';

  INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    (v_admin, 'admin8@test.com', '{"name":"Ada"}'),
    (v_bob,   'bob8@test.com',   '{"name":"Bob"}'),
    (v_cara,  'cara8@test.com',  '{"name":"Cara"}'),
    (v_dan,   'dan8@test.com',   '{"name":"Dan"}');

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_apt := (public.create_apartment_with_admin('Flat E', NULL, '', NULL) ->> 'id')::UUID;
  RESET ROLE; -- (009: only admins read the code, through get_invite_info)
  SELECT invite_code INTO v_code FROM public.apartments WHERE id = v_apt;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  PERFORM public.join_apartment_by_code(v_code);

  v_shares := jsonb_build_array(jsonb_build_object('user_id', v_admin),
                                jsonb_build_object('user_id', v_bob),
                                jsonb_build_object('user_id', v_cara));

  -- ----------------------------------------------------------
  -- TEST 1: equal split adds up exactly, NGN by default, notifies
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_exp := public.save_expense(v_apt, 'Electricity bill', 1000.00, 'equal', v_shares,
                               p_category => 'electricity', p_due_date => CURRENT_DATE + 7);
  SELECT COUNT(*), SUM(amount) INTO v_count, v_sum FROM public.expense_shares WHERE expense_id = v_exp;
  IF v_count <> 3 OR v_sum <> 1000.00 THEN RAISE EXCEPTION 'FAIL [1]: % shares summing to %', v_count, v_sum; END IF;
  SELECT string_agg(amount::TEXT, ',' ORDER BY amount DESC) INTO v_txt FROM public.expense_shares WHERE expense_id = v_exp;
  IF v_txt <> '333.34,333.33,333.33' THEN RAISE EXCEPTION 'FAIL [1]: split %', v_txt; END IF;
  SELECT currency INTO v_txt FROM public.expenses WHERE id = v_exp;
  IF v_txt <> 'NGN' THEN RAISE EXCEPTION 'FAIL [1]: currency %', v_txt; END IF;
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.notifications
  WHERE type = 'expense' AND user_id IN (v_bob, v_cara) AND message LIKE 'Your share: NGN 333.3%';
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [1]: % share notifications', v_count; END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE type = 'expense' AND user_id = v_admin) THEN
    RAISE EXCEPTION 'FAIL [1]: admin notified about own expense';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [1]: Equal split is exact (333.34/333.33/333.33), NGN default, members notified.';

  -- ----------------------------------------------------------
  -- TEST 2: percentage and custom splits validate and add up
  -- ----------------------------------------------------------
  v_exp2 := public.save_expense(v_apt, 'Internet', 100.01, 'percentage',
    jsonb_build_array(jsonb_build_object('user_id', v_admin, 'percentage', 50),
                      jsonb_build_object('user_id', v_bob, 'percentage', 30),
                      jsonb_build_object('user_id', v_cara, 'percentage', 20)),
    p_category => 'internet');
  SELECT SUM(amount) INTO v_sum FROM public.expense_shares WHERE expense_id = v_exp2;
  IF v_sum <> 100.01 THEN RAISE EXCEPTION 'FAIL [2]: percentage shares sum to %', v_sum; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'Bad', 100, 'percentage',
      jsonb_build_array(jsonb_build_object('user_id', v_admin, 'percentage', 50),
                        jsonb_build_object('user_id', v_bob, 'percentage', 40)));
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%expense_split_mismatch%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [2]: percentages not adding to 100 accepted.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'Bad', 100, 'custom',
      jsonb_build_array(jsonb_build_object('user_id', v_admin, 'amount', 60),
                        jsonb_build_object('user_id', v_bob, 'amount', 30)));
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%expense_split_mismatch%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [2]: custom amounts not adding to total accepted.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'Bad', 10.005, 'equal', v_shares);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%expense_invalid_amount%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [2]: sub-cent amount accepted.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'Bad', 10, 'equal',
      jsonb_build_array(jsonb_build_object('user_id', v_dan)));
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%assignee_not_member%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [2]: non-member assigned a share.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'Bad', 10, 'equal', v_shares, p_currency => 'BTC');
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%expense_invalid_details%' OR SQLERRM LIKE '%expense_invalid_currency%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [2]: unknown currency accepted.'; END IF;
  RAISE NOTICE 'PASS [2]: Percentage/custom splits are exact and validated.';

  -- ----------------------------------------------------------
  -- TEST 3: only admins write; outsiders see nothing
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'Sneaky', 5, 'equal', v_shares);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%unauthorized%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: member created an expense.'; END IF;
  v_ok := FALSE;
  BEGIN
    INSERT INTO public.expenses (apartment_id, title, total_amount) VALUES (v_apt, 'x', 1);
  EXCEPTION WHEN OTHERS THEN v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: direct insert allowed.'; END IF;
  v_ok := FALSE;
  BEGIN
    UPDATE public.expense_shares SET amount = 0 WHERE expense_id = v_exp;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    v_ok := v_count = 0;
  EXCEPTION WHEN OTHERS THEN v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: member changed a share directly.'; END IF;
  v_ok := FALSE;
  BEGIN
    PERFORM public.delete_expense(v_exp);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%unauthorized%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [3]: member deleted an expense.'; END IF;

  SELECT COUNT(*) INTO v_count FROM public.expenses WHERE apartment_id = v_apt;
  IF v_count <> 2 THEN RAISE EXCEPTION 'FAIL [3]: member sees % expenses', v_count; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.expenses;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [3]: outsider sees expenses'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.expense_shares;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [3]: outsider sees shares'; END IF;
  RAISE NOTICE 'PASS [3]: Only admins create/edit/delete; outsiders see nothing.';

  -- ----------------------------------------------------------
  -- TEST 4: payment confirmations start pending; limits enforced
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_pay := public.submit_expense_payment(v_exp, 200.00, 'Bank transfer ref 123');
  SELECT status INTO v_txt FROM public.expense_payments WHERE id = v_pay;
  IF v_txt <> 'pending' THEN RAISE EXCEPTION 'FAIL [4]: new payment is %', v_txt; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.submit_expense_payment(v_exp, 133.35);   -- 200 + 133.35 > 333.34 (largest share)
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%expense_overpayment%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [4]: overpayment accepted.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.review_expense_payment(v_pay, TRUE);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%unauthorized%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [4]: member verified their own payment.'; END IF;

  v_ok := FALSE;
  BEGIN
    PERFORM public.submit_expense_payment(v_exp, 10, NULL, v_apt::TEXT || '/' || v_cara::TEXT || '/x.jpg');
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%invalid_receipt%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [4]: proof in someone else''s folder accepted.'; END IF;

  -- Cara cannot see Bob's payment record; the admin can
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.expense_payments;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [4]: roommate sees another''s payment'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM public.expense_payments;
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [4]: admin sees % payments', v_count; END IF;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_admin AND type = 'expense'
                 AND message = 'Bob says they paid NGN 200.00.') THEN
    RAISE EXCEPTION 'FAIL [4]: admin not asked to verify';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [4]: Payments start pending, cannot exceed the share, payers cannot self-verify.';

  -- ----------------------------------------------------------
  -- TEST 5: admin verifies / rejects
  -- ----------------------------------------------------------
  PERFORM public.review_expense_payment(v_pay, TRUE);
  SELECT status INTO v_txt FROM public.expense_payments WHERE id = v_pay;
  IF v_txt <> 'verified' THEN RAISE EXCEPTION 'FAIL [5]: status %', v_txt; END IF;
  v_ok := FALSE;
  BEGIN
    PERFORM public.review_expense_payment(v_pay, FALSE);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%payment_not_pending%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [5]: verified payment reviewed twice.'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  v_pay2 := public.submit_expense_payment(v_exp, 333.33);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  PERFORM public.review_expense_payment(v_pay2, FALSE, 'No transfer received');
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_cara)::TEXT, true);
  -- After a rejection the full share can be confirmed again
  v_pay2 := public.submit_expense_payment(v_exp, 333.33);
  PERFORM public.cancel_expense_payment(v_pay2);
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_bob AND title = 'Payment verified: Electricity bill') THEN
    RAISE EXCEPTION 'FAIL [5]: payer not told about verification';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id = v_cara
                 AND message = 'NGN 333.33 was not confirmed: No transfer received.') THEN
    RAISE EXCEPTION 'FAIL [5]: payer not told about rejection';
  END IF;
  IF EXISTS (SELECT 1 FROM public.notifications WHERE data ->> 'payment_id' = v_pay::TEXT) THEN
    RAISE EXCEPTION 'FAIL [5]: verify request notification not cleared';
  END IF;
  SET LOCAL ROLE authenticated;
  RAISE NOTICE 'PASS [5]: Admins verify or reject; payers are told; pending ones can be withdrawn.';

  -- ----------------------------------------------------------
  -- TEST 6: once paid, the split cannot change (details can)
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'Electricity bill', 1200.00, 'equal', v_shares, p_expense_id => v_exp);
  EXCEPTION WHEN OTHERS THEN v_ok := SQLERRM LIKE '%expense_has_payments%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [6]: total changed after a verified payment.'; END IF;
  PERFORM public.save_expense(v_apt, 'Electricity (Nov)', 1000.00, 'equal', v_shares,
                              p_expense_id => v_exp, p_category => 'electricity', p_description => 'PHCN');
  SELECT title INTO v_txt FROM public.expenses WHERE id = v_exp;
  IF v_txt <> 'Electricity (Nov)' THEN RAISE EXCEPTION 'FAIL [6]: details not updated'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.expense_payments WHERE expense_id = v_exp AND status = 'verified';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [6]: payment records lost'; END IF;

  -- Without payments the split can change freely
  PERFORM public.save_expense(v_apt, 'Internet', 90.00, 'custom',
    jsonb_build_array(jsonb_build_object('user_id', v_bob, 'amount', 45),
                      jsonb_build_object('user_id', v_cara, 'amount', 45)),
    p_expense_id => v_exp2, p_category => 'internet');
  SELECT COUNT(*), SUM(amount) INTO v_count, v_sum FROM public.expense_shares WHERE expense_id = v_exp2;
  IF v_count <> 2 OR v_sum <> 90 THEN RAISE EXCEPTION 'FAIL [6]: re-split wrong (% / %)', v_count, v_sum; END IF;
  RAISE NOTICE 'PASS [6]: Paid expenses keep their split; details stay editable.';

  -- ----------------------------------------------------------
  -- TEST 7: receipts are private to the apartment
  -- ----------------------------------------------------------
  v_txt := v_apt::TEXT || '/' || v_admin::TEXT || '/receipt.pdf';
  PERFORM public.save_expense(v_apt, 'Internet', 90.00, 'custom',
    jsonb_build_array(jsonb_build_object('user_id', v_bob, 'amount', 45),
                      jsonb_build_object('user_id', v_cara, 'amount', 45)),
    p_expense_id => v_exp2, p_receipt_path => v_txt);
  RESET ROLE;
  INSERT INTO storage.objects (bucket_id, name) VALUES ('expense-receipts', v_txt);
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'expense-receipts';
  IF v_count <> 1 THEN RAISE EXCEPTION 'FAIL [7]: roommate sees % receipts', v_count; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_dan)::TEXT, true);
  SELECT COUNT(*) INTO v_count FROM storage.objects WHERE bucket_id = 'expense-receipts';
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [7]: outsider sees receipts'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bob)::TEXT, true);
  v_ok := FALSE;
  BEGIN
    PERFORM public.save_expense(v_apt, 'x', 1, 'equal', v_shares,
                                p_receipt_path => v_apt::TEXT || '/' || v_cara::TEXT || '/r.pdf');
  EXCEPTION WHEN OTHERS THEN v_ok := TRUE;
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'FAIL [7]: foreign receipt accepted'; END IF;
  RAISE NOTICE 'PASS [7]: Receipts visible to the apartment only.';

  -- ----------------------------------------------------------
  -- TEST 8: admin deletes; shares and payments go with it
  -- ----------------------------------------------------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::TEXT, true);
  PERFORM public.delete_expense(v_exp);
  RESET ROLE;
  SELECT COUNT(*) INTO v_count FROM public.expense_shares WHERE expense_id = v_exp;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [8]: shares left'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.expense_payments WHERE expense_id = v_exp;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [8]: payments left'; END IF;
  SELECT COUNT(*) INTO v_count FROM public.notifications WHERE data ->> 'expense_id' = v_exp::TEXT;
  IF v_count <> 0 THEN RAISE EXCEPTION 'FAIL [8]: notifications left'; END IF;
  RAISE NOTICE 'PASS [8]: Deleting an expense removes its shares, payments and notices.';

  RAISE NOTICE '=== ALL 008 TESTS PASSED ===';
END $$;

ROLLBACK;
