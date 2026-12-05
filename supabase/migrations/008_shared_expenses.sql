-- ============================================================
-- ElliMate migration 008: Shared expenses and bill splitting
-- Run after 007. Safe to re-run.
--
-- * Admins create, edit and delete apartment expenses and split them
--   equally, by custom amounts or by percentages.
-- * Members see the expenses, their share, and confirm payments.
-- * A payment only counts as paid once an apartment admin VERIFIES it.
--   No money moves through the app (no payment processing).
-- * Amounts are NUMERIC(14,2) (exact decimals) with a currency per
--   expense; NGN is the default.
-- * All writes go through SECURITY DEFINER functions; tables are
--   read-only for clients and protected by RLS.
-- ============================================================

-- ------------------------------------------------------------
-- 0. Notification type + preference
-- ------------------------------------------------------------
DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.notifications'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) ILIKE '%type%'
  LOOP
    EXECUTE format('ALTER TABLE public.notifications DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.notifications
  ADD CONSTRAINT notifications_type_check
  CHECK (type IN ('chat', 'laundry', 'update', 'system', 'general', 'chore', 'expense'));

ALTER TABLE public.notification_preferences
  ADD COLUMN IF NOT EXISTS expenses BOOLEAN NOT NULL DEFAULT TRUE;

-- ------------------------------------------------------------
-- 1. Tables
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.expenses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 120),
  description TEXT CHECK (description IS NULL OR length(description) <= 1000),
  category TEXT NOT NULL DEFAULT 'other' CHECK (category IN (
    'electricity', 'water', 'internet', 'waste_disposal', 'cleaning_supplies',
    'security', 'repairs', 'shared_groceries', 'other')),
  total_amount NUMERIC(14, 2) NOT NULL CHECK (total_amount > 0),
  currency TEXT NOT NULL DEFAULT 'NGN'
    CHECK (currency IN ('NGN', 'USD', 'EUR', 'GBP', 'GHS', 'KES', 'ZAR')),
  split_method TEXT NOT NULL DEFAULT 'equal'
    CHECK (split_method IN ('equal', 'custom', 'percentage')),
  due_date DATE,
  receipt_path TEXT,
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS expenses_apartment_idx
  ON public.expenses(apartment_id, created_at DESC);

-- Who owes what. A person leaving keeps the record (user_id becomes NULL
-- only if their account is deleted) so the apartment's books stay whole.
CREATE TABLE IF NOT EXISTS public.expense_shares (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_id UUID NOT NULL REFERENCES public.expenses(id) ON DELETE CASCADE,
  user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount >= 0),
  percentage NUMERIC(6, 3) CHECK (percentage IS NULL OR (percentage > 0 AND percentage <= 100)),
  UNIQUE (expense_id, user_id)
);
CREATE INDEX IF NOT EXISTS expense_shares_user_idx ON public.expense_shares(user_id);

-- Payment confirmations. 'pending' until an admin verifies or rejects.
CREATE TABLE IF NOT EXISTS public.expense_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_id UUID NOT NULL REFERENCES public.expenses(id) ON DELETE CASCADE,
  user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  note TEXT CHECK (note IS NULL OR length(note) <= 500),
  proof_path TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'verified', 'rejected')),
  submitted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  reviewed_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  reviewed_at TIMESTAMPTZ,
  review_note TEXT CHECK (review_note IS NULL OR length(review_note) <= 500)
);
CREATE INDEX IF NOT EXISTS expense_payments_expense_idx ON public.expense_payments(expense_id);
CREATE INDEX IF NOT EXISTS expense_payments_user_idx ON public.expense_payments(user_id);

-- ------------------------------------------------------------
-- 2. Row level security (read-only for clients)
-- ------------------------------------------------------------
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.expense_shares ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.expense_payments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members can view expenses" ON public.expenses;
CREATE POLICY "Members can view expenses"
  ON public.expenses FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id));

DROP POLICY IF EXISTS "Members can view expense shares" ON public.expense_shares;
CREATE POLICY "Members can view expense shares"
  ON public.expense_shares FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.expenses e
    WHERE e.id = expense_id AND app_security.is_apartment_member(e.apartment_id)
  ));

-- Payment records: the payer sees their own; admins see all of the apartment's.
DROP POLICY IF EXISTS "Payers and admins can view payments" ON public.expense_payments;
CREATE POLICY "Payers and admins can view payments"
  ON public.expense_payments FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.expenses e
    WHERE e.id = expense_id
      AND app_security.is_apartment_member(e.apartment_id)
      AND (user_id = (SELECT auth.uid()) OR app_security.is_apartment_admin(e.apartment_id))
  ));

REVOKE INSERT, UPDATE, DELETE ON public.expenses, public.expense_shares, public.expense_payments
  FROM anon, authenticated;
GRANT SELECT ON public.expenses, public.expense_shares, public.expense_payments TO authenticated;

-- ------------------------------------------------------------
-- 3. Helpers
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION app_security.format_money(p_amount NUMERIC, p_currency TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT p_currency || ' ' || trim(to_char(p_amount, 'FM999,999,999,990.00'))
$$;

-- Turns the requested split into exact share amounts (2 decimals) that
-- add up to the total. Raises a readable error code when invalid.
CREATE OR REPLACE FUNCTION app_security.compute_expense_shares(
  p_apartment_id UUID,
  p_total NUMERIC,
  p_method TEXT,
  p_shares JSONB
)
RETURNS TABLE (user_id UUID, amount NUMERIC, percentage NUMERIC)
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count INT;
  v_cents BIGINT := (p_total * 100)::BIGINT;
  v_sum NUMERIC;
BEGIN
  IF p_shares IS NULL OR jsonb_typeof(p_shares) <> 'array' OR jsonb_array_length(p_shares) = 0 THEN
    RAISE EXCEPTION 'expense_no_members';
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _exp_req (
    ord INT, user_id UUID, amount NUMERIC, percentage NUMERIC
  ) ON COMMIT DROP;
  TRUNCATE _exp_req;

  INSERT INTO _exp_req
  SELECT row_number() OVER (ORDER BY (s ->> 'user_id')),
         (s ->> 'user_id')::UUID,
         NULLIF(s ->> 'amount', '')::NUMERIC,
         NULLIF(s ->> 'percentage', '')::NUMERIC
  FROM jsonb_array_elements(p_shares) s;

  IF EXISTS (SELECT 1 FROM _exp_req r WHERE r.user_id IS NULL)
     OR (SELECT COUNT(*) FROM _exp_req) <> (SELECT COUNT(DISTINCT r.user_id) FROM _exp_req r) THEN
    RAISE EXCEPTION 'expense_invalid_members';
  END IF;
  IF EXISTS (
    SELECT 1 FROM _exp_req r
    WHERE NOT EXISTS (SELECT 1 FROM public.apartment_members m
                      WHERE m.apartment_id = p_apartment_id AND m.user_id = r.user_id)
  ) THEN
    RAISE EXCEPTION 'assignee_not_member';
  END IF;

  SELECT COUNT(*) INTO v_count FROM _exp_req;

  IF p_method = 'equal' THEN
    -- Whole cents each; the leftover cents go one each to the first people.
    RETURN QUERY
    SELECT r.user_id,
           ((v_cents / v_count) + CASE WHEN r.ord <= (v_cents % v_count) THEN 1 ELSE 0 END)::NUMERIC / 100,
           NULL::NUMERIC
    FROM _exp_req r ORDER BY r.ord;

  ELSIF p_method = 'custom' THEN
    IF EXISTS (SELECT 1 FROM _exp_req r
               WHERE r.amount IS NULL OR r.amount < 0 OR r.amount <> round(r.amount, 2)) THEN
      RAISE EXCEPTION 'expense_invalid_amount';
    END IF;
    SELECT SUM(r.amount) INTO v_sum FROM _exp_req r;
    IF v_sum <> p_total THEN
      RAISE EXCEPTION 'expense_split_mismatch';
    END IF;
    RETURN QUERY SELECT r.user_id, r.amount, NULL::NUMERIC FROM _exp_req r ORDER BY r.ord;

  ELSIF p_method = 'percentage' THEN
    IF EXISTS (SELECT 1 FROM _exp_req r
               WHERE r.percentage IS NULL OR r.percentage <= 0 OR r.percentage > 100
                  OR r.percentage <> round(r.percentage, 3)) THEN
      RAISE EXCEPTION 'expense_invalid_percentage';
    END IF;
    SELECT SUM(r.percentage) INTO v_sum FROM _exp_req r;
    IF v_sum <> 100 THEN
      RAISE EXCEPTION 'expense_split_mismatch';
    END IF;
    -- Round each share down to the cent, then hand out the leftover cents
    -- to the largest remainders so the shares add up exactly.
    RETURN QUERY
    WITH raw AS (
      SELECT r.ord, r.user_id, r.percentage,
             floor(v_cents * r.percentage / 100)::BIGINT AS base,
             (v_cents * r.percentage / 100) - floor(v_cents * r.percentage / 100) AS frac
      FROM _exp_req r
    ), ranked AS (
      SELECT raw.*, row_number() OVER (ORDER BY frac DESC, ord) AS rk,
             v_cents - SUM(base) OVER () AS leftover
      FROM raw
    )
    SELECT ranked.user_id,
           (base + CASE WHEN rk <= leftover THEN 1 ELSE 0 END)::NUMERIC / 100,
           ranked.percentage
    FROM ranked ORDER BY ord;
  ELSE
    RAISE EXCEPTION 'expense_invalid_split';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION app_security.compute_expense_shares(UUID, NUMERIC, TEXT, JSONB) FROM PUBLIC, anon, authenticated;

-- A file path in someone's own folder of this apartment: <apartment>/<user>/<file>
CREATE OR REPLACE FUNCTION app_security.is_own_upload(p_path TEXT, p_apartment_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT p_path IS NULL OR p_path LIKE p_apartment_id::TEXT || '/' || (SELECT auth.uid())::TEXT || '/%'
$$;

-- ------------------------------------------------------------
-- 4. Admin: create / edit an expense
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.save_expense(
  p_apartment_id UUID,
  p_title TEXT,
  p_total_amount NUMERIC,
  p_split_method TEXT,
  p_shares JSONB,
  p_expense_id UUID DEFAULT NULL,
  p_description TEXT DEFAULT NULL,
  p_category TEXT DEFAULT 'other',
  p_currency TEXT DEFAULT 'NGN',
  p_due_date DATE DEFAULT NULL,
  p_receipt_path TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_old public.expenses;
  v_id UUID;
  v_has_payments BOOLEAN := FALSE;
  v_changed BOOLEAN;
  v_member RECORD;
  v_title TEXT := trim(COALESCE(p_title, ''));
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_total_amount IS NULL OR p_total_amount <= 0 OR p_total_amount <> round(p_total_amount, 2)
     OR p_total_amount > 999999999999.99 THEN
    RAISE EXCEPTION 'expense_invalid_amount';
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _exp_new (user_id UUID, amount NUMERIC, percentage NUMERIC) ON COMMIT DROP;
  TRUNCATE _exp_new;
  INSERT INTO _exp_new
  SELECT * FROM app_security.compute_expense_shares(p_apartment_id, p_total_amount, p_split_method, p_shares);

  IF p_expense_id IS NOT NULL THEN
    SELECT * INTO v_old FROM public.expenses
    WHERE id = p_expense_id AND apartment_id = p_apartment_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'expense_not_found'; END IF;

    -- Receipts must be uploaded by the admin editing, or stay as they were.
    IF p_receipt_path IS DISTINCT FROM v_old.receipt_path
       AND NOT app_security.is_own_upload(p_receipt_path, p_apartment_id) THEN
      RAISE EXCEPTION 'invalid_receipt';
    END IF;

    v_has_payments := EXISTS (SELECT 1 FROM public.expense_payments
                              WHERE expense_id = p_expense_id AND status IN ('pending', 'verified'));
    v_changed := p_total_amount <> v_old.total_amount
      OR p_currency IS DISTINCT FROM v_old.currency
      OR EXISTS (SELECT n.user_id, n.amount FROM _exp_new n
                 EXCEPT SELECT s.user_id, s.amount FROM public.expense_shares s WHERE s.expense_id = p_expense_id)
      OR EXISTS (SELECT s.user_id, s.amount FROM public.expense_shares s WHERE s.expense_id = p_expense_id
                 EXCEPT SELECT n.user_id, n.amount FROM _exp_new n);
    IF v_has_payments AND v_changed THEN
      -- Changing who owes what after people paid would corrupt the records.
      RAISE EXCEPTION 'expense_has_payments';
    END IF;

    UPDATE public.expenses SET
      title = v_title,
      description = NULLIF(trim(COALESCE(p_description, '')), ''),
      category = p_category,
      total_amount = p_total_amount,
      currency = p_currency,
      split_method = p_split_method,
      due_date = p_due_date,
      receipt_path = p_receipt_path,
      updated_at = NOW()
    WHERE id = p_expense_id;
    v_id := p_expense_id;

    IF v_changed THEN
      DELETE FROM public.expense_shares WHERE expense_id = v_id;
      INSERT INTO public.expense_shares (expense_id, user_id, amount, percentage)
      SELECT v_id, n.user_id, n.amount, n.percentage FROM _exp_new n;
    ELSE
      UPDATE public.expense_shares s SET percentage = n.percentage
      FROM _exp_new n WHERE s.expense_id = v_id AND s.user_id = n.user_id;
    END IF;
  ELSE
    IF NOT app_security.is_own_upload(p_receipt_path, p_apartment_id) THEN
      RAISE EXCEPTION 'invalid_receipt';
    END IF;
    INSERT INTO public.expenses (apartment_id, title, description, category, total_amount,
                                 currency, split_method, due_date, receipt_path, created_by)
    VALUES (p_apartment_id, v_title, NULLIF(trim(COALESCE(p_description, '')), ''), p_category,
            p_total_amount, p_currency, p_split_method, p_due_date, p_receipt_path, v_caller)
    RETURNING id INTO v_id;

    INSERT INTO public.expense_shares (expense_id, user_id, amount, percentage)
    SELECT v_id, n.user_id, n.amount, n.percentage FROM _exp_new n;
  END IF;

  -- Tell the people who owe something (new expense, or their share changed)
  IF p_expense_id IS NULL OR v_changed THEN
    FOR v_member IN SELECT n.user_id, n.amount FROM _exp_new n WHERE n.user_id <> v_caller AND n.amount > 0
    LOOP
      PERFORM app_security.notify_user(
        v_member.user_id, 'expense',
        CASE WHEN p_expense_id IS NULL THEN 'New expense: ' ELSE 'Expense updated: ' END || v_title,
        'Your share: ' || app_security.format_money(v_member.amount, p_currency)
          || COALESCE(' · due ' || to_char(p_due_date, 'Dy DD Mon'), '') || '.',
        jsonb_build_object('route', '/expenses/' || v_id, 'expense_id', v_id,
                           'apartment_id', p_apartment_id),
        'expenses'
      );
    END LOOP;
  END IF;

  RETURN v_id;
EXCEPTION
  WHEN check_violation THEN RAISE EXCEPTION 'expense_invalid_details';
END;
$$;
REVOKE ALL ON FUNCTION public.save_expense(UUID, TEXT, NUMERIC, TEXT, JSONB, UUID, TEXT, TEXT, TEXT, DATE, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_expense(UUID, TEXT, NUMERIC, TEXT, JSONB, UUID, TEXT, TEXT, TEXT, DATE, TEXT) TO authenticated;

-- ------------------------------------------------------------
-- 5. Admin: delete an expense (and its shares and payment records)
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_expense(p_expense_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_exp public.expenses;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_exp FROM public.expenses WHERE id = p_expense_id;
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_exp.apartment_id) THEN
    RAISE EXCEPTION 'expense_not_found';
  END IF;
  IF NOT app_security.is_apartment_admin(v_exp.apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;

  DELETE FROM public.notifications
  WHERE type = 'expense' AND data ->> 'expense_id' = p_expense_id::TEXT;
  DELETE FROM public.expenses WHERE id = p_expense_id;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_expense(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_expense(UUID) TO authenticated;

-- ------------------------------------------------------------
-- 6. Member: confirm a payment (always starts as 'pending')
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_expense_payment(
  p_expense_id UUID,
  p_amount NUMERIC,
  p_note TEXT DEFAULT NULL,
  p_proof_path TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_exp public.expenses;
  v_share NUMERIC;
  v_claimed NUMERIC;
  v_id UUID;
  v_name TEXT;
  v_admin RECORD;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_exp FROM public.expenses WHERE id = p_expense_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_exp.apartment_id) THEN
    RAISE EXCEPTION 'expense_not_found';
  END IF;

  SELECT amount INTO v_share FROM public.expense_shares
  WHERE expense_id = p_expense_id AND user_id = v_caller;
  IF v_share IS NULL OR v_share = 0 THEN RAISE EXCEPTION 'expense_not_your_share'; END IF;

  IF p_amount IS NULL OR p_amount <= 0 OR p_amount <> round(p_amount, 2) THEN
    RAISE EXCEPTION 'expense_invalid_amount';
  END IF;

  SELECT COALESCE(SUM(amount), 0) INTO v_claimed FROM public.expense_payments
  WHERE expense_id = p_expense_id AND user_id = v_caller AND status IN ('pending', 'verified');
  IF v_claimed + p_amount > v_share THEN
    RAISE EXCEPTION 'expense_overpayment';
  END IF;

  IF NOT app_security.is_own_upload(p_proof_path, v_exp.apartment_id) THEN
    RAISE EXCEPTION 'invalid_receipt';
  END IF;

  INSERT INTO public.expense_payments (expense_id, user_id, amount, note, proof_path, status)
  VALUES (p_expense_id, v_caller, p_amount, NULLIF(trim(COALESCE(p_note, '')), ''), p_proof_path, 'pending')
  RETURNING id INTO v_id;

  SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_name FROM public.profiles WHERE id = v_caller;
  FOR v_admin IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = v_exp.apartment_id AND role = 'admin' AND user_id <> v_caller
  LOOP
    PERFORM app_security.notify_user(
      v_admin.user_id, 'expense',
      'Payment to verify: ' || v_exp.title,
      v_name || ' says they paid ' || app_security.format_money(p_amount, v_exp.currency) || '.',
      jsonb_build_object('route', '/expenses/' || v_exp.id, 'expense_id', v_exp.id,
                         'payment_id', v_id, 'apartment_id', v_exp.apartment_id),
      'expenses'
    );
  END LOOP;

  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_expense_payment(UUID, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_expense_payment(UUID, NUMERIC, TEXT, TEXT) TO authenticated;

-- Payer withdraws a confirmation that has not been reviewed yet
CREATE OR REPLACE FUNCTION public.cancel_expense_payment(p_payment_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  DELETE FROM public.expense_payments
  WHERE id = p_payment_id AND user_id = (SELECT auth.uid()) AND status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'payment_not_pending'; END IF;
  DELETE FROM public.notifications
  WHERE type = 'expense' AND data ->> 'payment_id' = p_payment_id::TEXT;
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_expense_payment(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_expense_payment(UUID) TO authenticated;

-- ------------------------------------------------------------
-- 7. Admin: verify or reject a payment confirmation
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.review_expense_payment(
  p_payment_id UUID,
  p_approve BOOLEAN,
  p_note TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_pay public.expense_payments;
  v_exp public.expenses;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_pay FROM public.expense_payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'payment_not_found'; END IF;
  SELECT * INTO v_exp FROM public.expenses WHERE id = v_pay.expense_id;
  IF NOT app_security.is_apartment_admin(v_exp.apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF v_pay.status <> 'pending' THEN RAISE EXCEPTION 'payment_not_pending'; END IF;

  UPDATE public.expense_payments SET
    status = CASE WHEN p_approve THEN 'verified' ELSE 'rejected' END,
    reviewed_by = v_caller,
    reviewed_at = NOW(),
    review_note = NULLIF(trim(COALESCE(p_note, '')), '')
  WHERE id = p_payment_id;

  DELETE FROM public.notifications
  WHERE type = 'expense' AND data ->> 'payment_id' = p_payment_id::TEXT;

  IF v_pay.user_id IS NOT NULL AND v_pay.user_id <> v_caller THEN
    PERFORM app_security.notify_user(
      v_pay.user_id, 'expense',
      CASE WHEN p_approve THEN 'Payment verified: ' ELSE 'Payment not confirmed: ' END || v_exp.title,
      app_security.format_money(v_pay.amount, v_exp.currency)
        || CASE WHEN p_approve THEN ' was confirmed by your admin.'
                ELSE ' was not confirmed' || COALESCE(': ' || NULLIF(trim(COALESCE(p_note, '')), ''), '') || '.' END,
      jsonb_build_object('route', '/expenses/' || v_exp.id, 'expense_id', v_exp.id,
                         'apartment_id', v_exp.apartment_id),
      'expenses'
    );
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.review_expense_payment(UUID, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.review_expense_payment(UUID, BOOLEAN, TEXT) TO authenticated;

-- ------------------------------------------------------------
-- 8. Receipts and payment proofs: private bucket
--    Path: <apartment_id>/<user_id>/<file>
-- ------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('expense-receipts', 'expense-receipts', false, 10485760, NULL)
ON CONFLICT (id) DO UPDATE SET public = false, file_size_limit = 10485760, allowed_mime_types = NULL;

DROP POLICY IF EXISTS "Members upload expense files" ON storage.objects;
CREATE POLICY "Members upload expense files"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'expense-receipts'
    AND (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
    AND app_security.is_apartment_member(((storage.foldername(name))[1])::UUID)
  );

DROP POLICY IF EXISTS "Authorized members view expense files" ON storage.objects;
CREATE POLICY "Authorized members view expense files"
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'expense-receipts'
    AND (
      (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
      -- expense receipts: everyone in the apartment
      OR EXISTS (SELECT 1 FROM public.expenses e
                 WHERE e.receipt_path = name AND app_security.is_apartment_member(e.apartment_id))
      -- payment proofs: the payer (own folder above) and the admins
      OR EXISTS (SELECT 1 FROM public.expense_payments p
                 JOIN public.expenses e ON e.id = p.expense_id
                 WHERE p.proof_path = name AND app_security.is_apartment_admin(e.apartment_id))
    )
  );

DROP POLICY IF EXISTS "Members delete own expense files" ON storage.objects;
CREATE POLICY "Members delete own expense files"
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'expense-receipts' AND (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT);

-- ------------------------------------------------------------
-- 9. Realtime
-- ------------------------------------------------------------
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['expenses', 'expense_shares', 'expense_payments'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
                   WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END $$;
