-- ============================================================
-- ElliMate migration 008 — Admin Apartment Invitation Code Management
--   1. Allows invite_code to be NULL when revoked, with a partial unique
--      index enforcing uniqueness among active codes.
--   2. Tracks invite_code_updated_at and invite_code_revoked_at.
--   3. Adds secure RPCs:
--      - regenerate_apartment_invite_code(p_apartment_id)
--      - revoke_apartment_invite_code(p_apartment_id)
--   4. Ensures join_apartment_by_code rejects NULL/revoked/outdated codes.
--
-- Safe to re-run. Preserves all existing apartments and members.
-- ============================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Schema updates on public.apartments
ALTER TABLE public.apartments
  ALTER COLUMN invite_code DROP NOT NULL;

ALTER TABLE public.apartments
  ADD COLUMN IF NOT EXISTS invite_code_updated_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS invite_code_revoked_at TIMESTAMPTZ;

-- Backfill last-updated timestamp for existing apartments with active codes
UPDATE public.apartments
SET invite_code_updated_at = COALESCE(invite_code_updated_at, created_at)
WHERE invite_code IS NOT NULL AND invite_code_updated_at IS NULL;

-- Replace full unique constraint/index with partial unique index for active codes
DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.apartments'::regclass
      AND (contype = 'u' OR contype = 'c')
      AND pg_get_constraintdef(oid) LIKE '%invite_code%'
  LOOP
    EXECUTE format('ALTER TABLE public.apartments DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

DROP INDEX IF EXISTS public.apartments_invite_code_idx;
CREATE UNIQUE INDEX IF NOT EXISTS apartments_invite_code_active_idx
  ON public.apartments (invite_code)
  WHERE invite_code IS NOT NULL;

ALTER TABLE public.apartments
  ADD CONSTRAINT apartments_invite_code_check
  CHECK (invite_code IS NULL OR length(trim(invite_code)) >= 4);

-- 2. Secure helper to generate a random 6-char alphanumeric code
CREATE OR REPLACE FUNCTION app_security.generate_invite_code()
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_chars TEXT := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  v_bytes BYTEA := extensions.gen_random_bytes(6);
  v_code TEXT := '';
  v_i INT;
BEGIN
  FOR v_i IN 0..5 LOOP
    v_code := v_code || substr(v_chars, (get_byte(v_bytes, v_i) % length(v_chars)) + 1, 1);
  END LOOP;
  RETURN v_code;
END;
$$;

REVOKE ALL ON FUNCTION app_security.generate_invite_code() FROM PUBLIC, anon, authenticated;

-- 3. Admin-only: Regenerate apartment invitation code (atomic, concurrency-safe)
CREATE OR REPLACE FUNCTION public.regenerate_apartment_invite_code(
  p_apartment_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_code TEXT;
  v_attempts INT := 0;
  v_apartment public.apartments;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  LOOP
    v_attempts := v_attempts + 1;
    v_code := app_security.generate_invite_code();
    BEGIN
      UPDATE public.apartments
      SET invite_code = v_code,
          invite_code_updated_at = NOW(),
          invite_code_revoked_at = NULL,
          updated_at = NOW()
      WHERE id = p_apartment_id
      RETURNING * INTO v_apartment;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'not_found';
      END IF;

      RETURN row_to_json(v_apartment)::JSONB;
    EXCEPTION WHEN unique_violation THEN
      IF v_attempts >= 20 THEN
        RAISE EXCEPTION 'code_generation_failed';
      END IF;
    END;
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION public.regenerate_apartment_invite_code(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.regenerate_apartment_invite_code(UUID) TO authenticated, service_role;

-- 4. Admin-only: Revoke apartment invitation code (keeps existing members intact)
CREATE OR REPLACE FUNCTION public.revoke_apartment_invite_code(
  p_apartment_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_apartment public.apartments;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  UPDATE public.apartments
  SET invite_code = NULL,
      invite_code_revoked_at = NOW(),
      updated_at = NOW()
  WHERE id = p_apartment_id
  RETURNING * INTO v_apartment;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_found';
  END IF;

  RETURN row_to_json(v_apartment)::JSONB;
END;
$$;

REVOKE ALL ON FUNCTION public.revoke_apartment_invite_code(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.revoke_apartment_invite_code(UUID) TO authenticated, service_role;

-- 5. Update join_apartment_by_code to explicitly reject NULL/revoked codes
CREATE OR REPLACE FUNCTION public.join_apartment_by_code(
  p_invite_code TEXT,
  p_user_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID;
  v_clean_code TEXT;
  v_apartment public.apartments;
BEGIN
  v_caller_id := (SELECT auth.uid());
  IF v_caller_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF p_user_id IS NOT NULL AND p_user_id != v_caller_id THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  v_clean_code := upper(trim(COALESCE(p_invite_code, '')));
  IF length(v_clean_code) = 0 THEN
    RAISE EXCEPTION 'invalid_invite_code';
  END IF;

  SELECT * INTO v_apartment
  FROM public.apartments
  WHERE invite_code IS NOT NULL
    AND invite_code = v_clean_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'invalid_invite_code';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE apartment_id = v_apartment.id AND user_id = v_caller_id
  ) THEN
    RAISE EXCEPTION 'already_member';
  END IF;

  IF EXISTS (SELECT 1 FROM public.apartment_members WHERE user_id = v_caller_id) THEN
    RAISE EXCEPTION 'already_in_apartment';
  END IF;

  INSERT INTO public.profiles (id, name, email)
  VALUES (v_caller_id, 'Resident', '')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.apartment_members (apartment_id, user_id, role)
  VALUES (v_apartment.id, v_caller_id, 'member');

  RETURN row_to_json(v_apartment)::JSONB;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'already_in_apartment';
END;
$$;

REVOKE ALL ON FUNCTION public.join_apartment_by_code(TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_apartment_by_code(TEXT, UUID) TO authenticated, service_role;

