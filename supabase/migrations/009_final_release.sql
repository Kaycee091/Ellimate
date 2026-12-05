-- ============================================================
-- ElliMate migration 009: final release
-- Run after 008_shared_expenses.sql. Safe to re-run.
-- (It also contains everything from 008_invite_code_management.sql,
--  so that file does not need to be run separately.)
--
--  1. Main administrator (owner) + several administrators, role changes
--     only through secure functions, apartment activity history.
--  2. Invitation codes: secure generation, revoke / regenerate, members
--     may share only when the apartment allows it, invite preview.
--  3. New members only see content created after they joined.
--  4. Chat: "delete for me" (per-user hiding), attachment deletion,
--     main-administrator protection, read receipts with a privacy setting.
--  5. Polls and voting.
--  6. Notifications: master switch, poll + membership categories, never
--     to former members, one device token per device.
--  7. Expenses: every member sees who has paid; ISO 4217 currencies with
--     their own number of decimal places.
-- ============================================================

-- ------------------------------------------------------------
-- 0. Notification types and preferences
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
  CHECK (type IN ('chat', 'laundry', 'update', 'system', 'general', 'chore', 'expense', 'poll'));

ALTER TABLE public.notification_preferences
  ADD COLUMN IF NOT EXISTS enabled BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS polls BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS membership BOOLEAN NOT NULL DEFAULT TRUE;

-- Respects the master switch and the category switch, and never notifies
-- someone about an apartment they no longer belong to.
CREATE OR REPLACE FUNCTION app_security.notify_user(
  p_user_id UUID,
  p_type TEXT,
  p_title TEXT,
  p_message TEXT,
  p_data JSONB DEFAULT NULL,
  p_pref TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_enabled BOOLEAN := TRUE;
  v_master BOOLEAN := TRUE;
BEGIN
  IF p_user_id IS NULL THEN
    RETURN;
  END IF;

  IF p_data IS NOT NULL AND p_data ? 'apartment_id' AND NOT EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE user_id = p_user_id AND apartment_id::TEXT = p_data ->> 'apartment_id'
  ) THEN
    RETURN;
  END IF;

  IF p_pref IS NOT NULL THEN
    EXECUTE format(
      'SELECT enabled, %I FROM public.notification_preferences WHERE user_id = $1',
      p_pref
    ) INTO v_master, v_enabled USING p_user_id;
    IF NOT COALESCE(v_master, TRUE) OR NOT COALESCE(v_enabled, TRUE) THEN
      RETURN;
    END IF;
  END IF;

  INSERT INTO public.notifications (user_id, type, title, message, data)
  VALUES (
    p_user_id,
    p_type,
    left(COALESCE(NULLIF(trim(p_title), ''), 'ElliMate'), 200),
    left(COALESCE(NULLIF(trim(p_message), ''), '-'), 500),
    p_data
  );
END;
$$;
REVOKE ALL ON FUNCTION app_security.notify_user(UUID, TEXT, TEXT, TEXT, JSONB, TEXT) FROM PUBLIC, anon, authenticated;

-- One row per physical device: a token moves to whoever signed in last.
CREATE OR REPLACE FUNCTION public.register_device_token(p_token TEXT, p_platform TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF p_token IS NULL OR length(trim(p_token)) = 0 OR length(p_token) > 4096 THEN
    RAISE EXCEPTION 'invalid_token';
  END IF;
  IF p_platform NOT IN ('android', 'ios', 'web') THEN RAISE EXCEPTION 'invalid_platform'; END IF;

  DELETE FROM public.device_tokens WHERE token = p_token AND user_id <> v_caller;
  INSERT INTO public.device_tokens (user_id, token, platform)
  VALUES (v_caller, p_token, p_platform)
  ON CONFLICT (user_id, token) DO UPDATE SET platform = EXCLUDED.platform, updated_at = NOW();
END;
$$;
REVOKE ALL ON FUNCTION public.register_device_token(TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_device_token(TEXT, TEXT) TO authenticated;

-- ------------------------------------------------------------
-- 1. Owner, roles, membership history
-- ------------------------------------------------------------
ALTER TABLE public.apartments
  ADD COLUMN IF NOT EXISTS owner_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS members_can_share_invite BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS invite_code_updated_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS invite_code_revoked_at TIMESTAMPTZ;

-- Existing members keep all the history they could already see
-- ('-infinity'); people who join from now on start at their join time.
ALTER TABLE public.apartment_members
  ADD COLUMN IF NOT EXISTS history_from TIMESTAMPTZ NOT NULL DEFAULT '-infinity';
ALTER TABLE public.apartment_members ALTER COLUMN history_from SET DEFAULT NOW();

-- Owner: the creator if still an admin, else the longest-serving admin,
-- else the longest-serving member.
UPDATE public.apartments a
SET owner_id = COALESCE(
  (SELECT m.user_id FROM public.apartment_members m
   WHERE m.apartment_id = a.id AND m.user_id = a.created_by AND m.role = 'admin'),
  (SELECT m.user_id FROM public.apartment_members m
   WHERE m.apartment_id = a.id AND m.role = 'admin' ORDER BY m.joined_at LIMIT 1),
  (SELECT m.user_id FROM public.apartment_members m
   WHERE m.apartment_id = a.id ORDER BY m.joined_at LIMIT 1)
)
WHERE a.owner_id IS NULL
   OR NOT EXISTS (SELECT 1 FROM public.apartment_members m
                  WHERE m.apartment_id = a.id AND m.user_id = a.owner_id);

UPDATE public.apartment_members m SET role = 'admin'
FROM public.apartments a
WHERE a.id = m.apartment_id AND a.owner_id = m.user_id AND m.role <> 'admin';

CREATE OR REPLACE FUNCTION app_security.is_apartment_owner(p_apartment_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.apartments
    WHERE id = p_apartment_id AND owner_id = (SELECT auth.uid())
  ) AND app_security.is_apartment_member(p_apartment_id);
$$;
REVOKE ALL ON FUNCTION app_security.is_apartment_owner(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.is_apartment_owner(UUID) TO authenticated;

-- When the caller's visible apartment history starts (NULL if not a member)
CREATE OR REPLACE FUNCTION app_security.member_since(p_apartment_id UUID)
RETURNS TIMESTAMPTZ
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT history_from FROM public.apartment_members
  WHERE apartment_id = p_apartment_id AND user_id = (SELECT auth.uid());
$$;
REVOKE ALL ON FUNCTION app_security.member_since(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.member_since(UUID) TO authenticated;

-- Activity history (role changes, membership, invitations, moderation)
CREATE TABLE IF NOT EXISTS public.apartment_activity (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  actor_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  action TEXT NOT NULL CHECK (action IN (
    'member_joined', 'member_left', 'member_removed',
    'admin_promoted', 'admin_demoted', 'ownership_transferred',
    'invite_regenerated', 'invite_revoked', 'invite_sharing_changed',
    'message_deleted_by_admin', 'attachment_deleted_by_admin')),
  target_user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  details JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS apartment_activity_apartment_idx
  ON public.apartment_activity(apartment_id, created_at DESC);

ALTER TABLE public.apartment_activity ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Members can view apartment activity" ON public.apartment_activity;
CREATE POLICY "Members can view apartment activity"
  ON public.apartment_activity FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id)
         AND created_at >= app_security.member_since(apartment_id));
REVOKE INSERT, UPDATE, DELETE ON public.apartment_activity FROM anon, authenticated;
GRANT SELECT ON public.apartment_activity TO authenticated;

CREATE OR REPLACE FUNCTION app_security.log_activity(
  p_apartment_id UUID, p_action TEXT, p_target UUID DEFAULT NULL, p_details JSONB DEFAULT NULL
)
RETURNS VOID
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  INSERT INTO public.apartment_activity (apartment_id, actor_id, action, target_user_id, details)
  SELECT p_apartment_id, (SELECT auth.uid()), p_action, p_target, p_details
  WHERE EXISTS (SELECT 1 FROM public.apartments WHERE id = p_apartment_id);
$$;
REVOKE ALL ON FUNCTION app_security.log_activity(UUID, TEXT, UUID, JSONB) FROM PUBLIC, anon, authenticated;

-- Membership rows are written only by the functions below; ownership and
-- the invitation code cannot be changed with a plain UPDATE.
DROP POLICY IF EXISTS "Admins can add members directly" ON public.apartment_members;
DROP POLICY IF EXISTS "Admins can update member roles" ON public.apartment_members;
DROP POLICY IF EXISTS "Members can leave or admins remove members" ON public.apartment_members;
REVOKE INSERT, UPDATE, DELETE ON public.apartment_members FROM anon, authenticated;
GRANT SELECT ON public.apartment_members TO authenticated;

REVOKE UPDATE ON public.apartments FROM anon, authenticated;
GRANT UPDATE (name, description, updated_at) ON public.apartments TO authenticated;
REVOKE INSERT, DELETE ON public.apartments FROM anon, authenticated;

-- Only admins (and members when sharing is allowed) may read the code:
-- every other column stays readable; the code comes from get_invite_info().
REVOKE SELECT ON public.apartments FROM anon, authenticated;
GRANT SELECT (id, name, description, created_by, created_at, updated_at, owner_id,
              members_can_share_invite, invite_code_updated_at, invite_code_revoked_at)
  ON public.apartments TO authenticated;

-- Activity + owner hand-over when someone leaves, is removed or deletes
-- their account (whatever the route, the apartment keeps an owner).
CREATE OR REPLACE FUNCTION public.trg_member_left()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_owner UUID;
  v_successor UUID;
BEGIN
  SELECT owner_id INTO v_owner FROM public.apartments WHERE id = OLD.apartment_id;
  IF NOT FOUND THEN
    RETURN OLD;  -- the apartment itself is being deleted
  END IF;

  IF v_owner IS NULL OR v_owner = OLD.user_id THEN
    SELECT user_id INTO v_successor FROM public.apartment_members
    WHERE apartment_id = OLD.apartment_id AND user_id <> OLD.user_id
    ORDER BY (role = 'admin') DESC, joined_at
    LIMIT 1;

    IF v_successor IS NOT NULL THEN
      UPDATE public.apartment_members SET role = 'admin'
      WHERE apartment_id = OLD.apartment_id AND user_id = v_successor;
      UPDATE public.apartments SET owner_id = v_successor, updated_at = NOW()
      WHERE id = OLD.apartment_id;
      INSERT INTO public.apartment_activity (apartment_id, actor_id, action, target_user_id, details)
      VALUES (OLD.apartment_id, NULL, 'ownership_transferred', v_successor,
              jsonb_build_object('reason', 'previous_owner_left'));
      PERFORM app_security.notify_user(
        v_successor, 'system', 'You are now the main admin',
        'The previous main admin left, so you now manage the apartment, its admins and its invitation code.',
        jsonb_build_object('route', '/settings/apartment', 'apartment_id', OLD.apartment_id), NULL
      );
    END IF;
  END IF;
  RETURN OLD;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_member_left() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS on_apartment_member_left ON public.apartment_members;
CREATE TRIGGER on_apartment_member_left
  AFTER DELETE ON public.apartment_members
  FOR EACH ROW EXECUTE FUNCTION public.trg_member_left();

-- New roommate: activity entry + notification (membership category)
CREATE OR REPLACE FUNCTION public.trg_notify_member_joined()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_name TEXT;
  v_member RECORD;
BEGIN
  SELECT COALESCE(NULLIF(name, ''), 'A new roommate') INTO v_name
  FROM public.profiles WHERE id = NEW.user_id;

  INSERT INTO public.apartment_activity (apartment_id, actor_id, action, target_user_id)
  VALUES (NEW.apartment_id, NEW.user_id, 'member_joined', NEW.user_id);

  FOR v_member IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = NEW.apartment_id AND user_id <> NEW.user_id
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id,
      'system',
      'New roommate',
      COALESCE(v_name, 'A new roommate') || ' joined your apartment.',
      jsonb_build_object('route', '/roommates', 'apartment_id', NEW.apartment_id,
                         'user_id', NEW.user_id),
      'membership'
    );
  END LOOP;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_notify_member_joined() FROM PUBLIC, anon, authenticated;

-- Main admin promotes / demotes
CREATE OR REPLACE FUNCTION public.set_member_role(
  p_apartment_id UUID,
  p_user_id UUID,
  p_role TEXT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_old TEXT;
  v_apartment TEXT;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF p_role NOT IN ('admin', 'member') THEN RAISE EXCEPTION 'invalid_role'; END IF;
  -- Serialise role changes for this apartment
  PERFORM 1 FROM public.apartments WHERE id = p_apartment_id FOR UPDATE;
  IF NOT app_security.is_apartment_owner(p_apartment_id) THEN
    RAISE EXCEPTION 'only_owner';
  END IF;
  IF EXISTS (SELECT 1 FROM public.apartments WHERE id = p_apartment_id AND owner_id = p_user_id) THEN
    RAISE EXCEPTION 'cannot_change_owner_role';
  END IF;

  SELECT role INTO v_old FROM public.apartment_members
  WHERE apartment_id = p_apartment_id AND user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_member'; END IF;
  IF v_old = p_role THEN RETURN; END IF;

  UPDATE public.apartment_members SET role = p_role
  WHERE apartment_id = p_apartment_id AND user_id = p_user_id;

  PERFORM app_security.log_activity(
    p_apartment_id,
    CASE WHEN p_role = 'admin' THEN 'admin_promoted' ELSE 'admin_demoted' END,
    p_user_id, jsonb_build_object('from', v_old, 'to', p_role));

  SELECT name INTO v_apartment FROM public.apartments WHERE id = p_apartment_id;
  PERFORM app_security.notify_user(
    p_user_id, 'system',
    CASE WHEN p_role = 'admin' THEN 'You are now an admin' ELSE 'Admin role removed' END,
    CASE WHEN p_role = 'admin'
         THEN 'The main admin made you an admin of ' || COALESCE(v_apartment, 'your apartment') || '.'
         ELSE 'You are now a regular member of ' || COALESCE(v_apartment, 'your apartment') || '.' END,
    jsonb_build_object('route', '/roommates', 'apartment_id', p_apartment_id), NULL
  );
END;
$$;
REVOKE ALL ON FUNCTION public.set_member_role(UUID, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_member_role(UUID, UUID, TEXT) TO authenticated;

-- Main admin hands the main-admin role to another member (who becomes an
-- admin). The previous owner stays an admin.
CREATE OR REPLACE FUNCTION public.transfer_apartment_ownership(
  p_apartment_id UUID,
  p_new_owner UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_apartment TEXT;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  PERFORM 1 FROM public.apartments WHERE id = p_apartment_id FOR UPDATE;
  IF NOT app_security.is_apartment_owner(p_apartment_id) THEN
    RAISE EXCEPTION 'only_owner';
  END IF;
  IF p_new_owner IS NULL OR p_new_owner = v_caller THEN RAISE EXCEPTION 'invalid_new_owner'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.apartment_members
                 WHERE apartment_id = p_apartment_id AND user_id = p_new_owner) THEN
    RAISE EXCEPTION 'not_member';
  END IF;

  UPDATE public.apartment_members SET role = 'admin'
  WHERE apartment_id = p_apartment_id AND user_id = p_new_owner;
  UPDATE public.apartments SET owner_id = p_new_owner, updated_at = NOW()
  WHERE id = p_apartment_id
  RETURNING name INTO v_apartment;

  PERFORM app_security.log_activity(p_apartment_id, 'ownership_transferred', p_new_owner,
                                    jsonb_build_object('from', v_caller));
  PERFORM app_security.notify_user(
    p_new_owner, 'system', 'You are now the main admin',
    'You now manage ' || COALESCE(v_apartment, 'the apartment') || ', its admins and its invitation code.',
    jsonb_build_object('route', '/settings/apartment', 'apartment_id', p_apartment_id), NULL
  );
END;
$$;
REVOKE ALL ON FUNCTION public.transfer_apartment_ownership(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_apartment_ownership(UUID, UUID) TO authenticated;

-- Admin removes a roommate. Nobody removes the main admin; only the main
-- admin removes other admins.
CREATE OR REPLACE FUNCTION public.remove_apartment_member(
  p_apartment_id UUID,
  p_user_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID := (SELECT auth.uid());
  v_apartment_name TEXT;
  v_owner UUID;
  v_target_role TEXT;
BEGIN
  IF v_caller_id IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_user_id = v_caller_id THEN RAISE EXCEPTION 'cannot_remove_self'; END IF;

  SELECT owner_id, name INTO v_owner, v_apartment_name FROM public.apartments
  WHERE id = p_apartment_id FOR UPDATE;
  IF p_user_id = v_owner THEN RAISE EXCEPTION 'cannot_remove_owner'; END IF;

  SELECT role INTO v_target_role FROM public.apartment_members
  WHERE apartment_id = p_apartment_id AND user_id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_member'; END IF;
  IF v_target_role = 'admin' AND v_caller_id IS DISTINCT FROM v_owner THEN
    RAISE EXCEPTION 'only_owner_removes_admins';
  END IF;

  DELETE FROM public.apartment_members
  WHERE apartment_id = p_apartment_id AND user_id = p_user_id;

  UPDATE public.laundry_bookings
  SET status = 'cancelled', updated_at = NOW()
  WHERE apartment_id = p_apartment_id
    AND user_id = p_user_id
    AND status IN ('upcoming', 'current');

  PERFORM app_security.log_activity(p_apartment_id, 'member_removed', p_user_id, NULL);

  PERFORM app_security.notify_user(
    p_user_id, 'system', 'Removed from apartment',
    'You were removed from ' || COALESCE(v_apartment_name, 'your apartment') || '.',
    jsonb_build_object('route', '/apartment/setup'), NULL
  );
END;
$$;
REVOKE ALL ON FUNCTION public.remove_apartment_member(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.remove_apartment_member(UUID, UUID) TO authenticated;

-- Leave: the owner hand-over happens in trg_member_left(); the last
-- person out removes the apartment.
CREATE OR REPLACE FUNCTION public.leave_apartment()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID := (SELECT auth.uid());
  v_membership public.apartment_members;
BEGIN
  IF v_caller_id IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;

  SELECT * INTO v_membership FROM public.apartment_members
  WHERE user_id = v_caller_id ORDER BY joined_at LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_member'; END IF;

  PERFORM 1 FROM public.apartments WHERE id = v_membership.apartment_id FOR UPDATE;

  UPDATE public.laundry_bookings
  SET status = 'cancelled', updated_at = NOW()
  WHERE apartment_id = v_membership.apartment_id
    AND user_id = v_caller_id
    AND status IN ('upcoming', 'current');

  IF NOT EXISTS (SELECT 1 FROM public.apartment_members
                 WHERE apartment_id = v_membership.apartment_id AND user_id <> v_caller_id) THEN
    DELETE FROM public.apartments WHERE id = v_membership.apartment_id;
    RETURN;
  END IF;

  PERFORM app_security.log_activity(v_membership.apartment_id, 'member_left', v_caller_id, NULL);
  DELETE FROM public.apartment_members
  WHERE apartment_id = v_membership.apartment_id AND user_id = v_caller_id;
END;
$$;
REVOKE ALL ON FUNCTION public.leave_apartment() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.leave_apartment() TO authenticated;

-- ------------------------------------------------------------
-- 2. Invitation codes
-- ------------------------------------------------------------
ALTER TABLE public.apartments ALTER COLUMN invite_code DROP NOT NULL;

UPDATE public.apartments
SET invite_code_updated_at = COALESCE(invite_code_updated_at, created_at)
WHERE invite_code IS NOT NULL AND invite_code_updated_at IS NULL;

-- One active code per apartment, unique across apartments; NULL = revoked
DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.apartments'::regclass
      AND contype IN ('u', 'c')
      AND pg_get_constraintdef(oid) LIKE '%invite_code%'
  LOOP
    EXECUTE format('ALTER TABLE public.apartments DROP CONSTRAINT %I', c);
  END LOOP;
END $$;
DROP INDEX IF EXISTS public.apartments_invite_code_idx;
CREATE UNIQUE INDEX IF NOT EXISTS apartments_invite_code_active_idx
  ON public.apartments (invite_code) WHERE invite_code IS NOT NULL;
ALTER TABLE public.apartments
  ADD CONSTRAINT apartments_invite_code_check
  CHECK (invite_code IS NULL OR length(trim(invite_code)) >= 4);

-- 8 characters from a 32-letter alphabet without look-alikes (0/O, 1/I),
-- taken from the cryptographically secure random bytes of
-- gen_random_uuid() (256 is a multiple of 32, so there is no bias).
CREATE OR REPLACE FUNCTION app_security.generate_invite_code()
RETURNS TEXT
LANGUAGE plpgsql
VOLATILE
SET search_path = ''
AS $$
DECLARE
  v_chars CONSTANT TEXT := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_bytes BYTEA := uuid_send(gen_random_uuid());
  v_code TEXT := '';
  v_i INT;
BEGIN
  -- bytes 0-5 and 10-11 are fully random in a version-4 UUID
  FOREACH v_i IN ARRAY ARRAY[0, 1, 2, 3, 4, 5, 10, 11] LOOP
    v_code := v_code || substr(v_chars, (get_byte(v_bytes, v_i) % 32) + 1, 1);
  END LOOP;
  RETURN v_code;
END;
$$;
REVOKE ALL ON FUNCTION app_security.generate_invite_code() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION app_security.unique_invite_code()
RETURNS TEXT
LANGUAGE plpgsql
VOLATILE
SET search_path = ''
AS $$
DECLARE
  v_code TEXT;
BEGIN
  FOR i IN 1..20 LOOP
    v_code := app_security.generate_invite_code();
    IF NOT EXISTS (SELECT 1 FROM public.apartments WHERE invite_code = v_code) THEN
      RETURN v_code;
    END IF;
  END LOOP;
  RAISE EXCEPTION 'invite_code_conflict';
END;
$$;
REVOKE ALL ON FUNCTION app_security.unique_invite_code() FROM PUBLIC, anon, authenticated;

-- Public view of an apartment row (never includes the invitation code)
CREATE OR REPLACE FUNCTION app_security.apartment_json(p_apartment public.apartments, p_with_code BOOLEAN)
RETURNS JSONB
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN p_with_code THEN to_jsonb(p_apartment)
              ELSE to_jsonb(p_apartment) - 'invite_code' END;
$$;
REVOKE ALL ON FUNCTION app_security.apartment_json(public.apartments, BOOLEAN) FROM PUBLIC, anon, authenticated;

-- Create apartment: the server always generates the code.
CREATE OR REPLACE FUNCTION public.create_apartment_with_admin(
  p_name TEXT,
  p_description TEXT,
  p_invite_code TEXT,
  p_user_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID := (SELECT auth.uid());
  v_apartment public.apartments;
  v_clean_name TEXT := trim(COALESCE(p_name, ''));
BEGIN
  IF v_caller_id IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF p_user_id IS NOT NULL AND p_user_id <> v_caller_id THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF EXISTS (SELECT 1 FROM public.apartment_members WHERE user_id = v_caller_id) THEN
    RAISE EXCEPTION 'already_in_apartment';
  END IF;
  IF length(v_clean_name) = 0 OR length(v_clean_name) > 100 THEN
    RAISE EXCEPTION 'invalid_apartment_name';
  END IF;

  INSERT INTO public.profiles (id, name, email)
  VALUES (v_caller_id, 'Resident', '')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.apartments (name, description, invite_code, invite_code_updated_at,
                                 created_by, owner_id)
  VALUES (v_clean_name, NULLIF(trim(p_description), ''), app_security.unique_invite_code(), NOW(),
          v_caller_id, v_caller_id)
  RETURNING * INTO v_apartment;

  INSERT INTO public.apartment_members (apartment_id, user_id, role, history_from)
  VALUES (v_apartment.id, v_caller_id, 'admin', '-infinity');

  RETURN app_security.apartment_json(v_apartment, TRUE);
EXCEPTION WHEN unique_violation THEN
  IF EXISTS (SELECT 1 FROM public.apartment_members WHERE user_id = v_caller_id) THEN
    RAISE EXCEPTION 'already_in_apartment';
  END IF;
  RAISE EXCEPTION 'invite_code_conflict';
END;
$$;
REVOKE ALL ON FUNCTION public.create_apartment_with_admin(TEXT, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_apartment_with_admin(TEXT, TEXT, TEXT, UUID) TO authenticated;

-- Join: only the current active code works.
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
  v_caller_id UUID := (SELECT auth.uid());
  v_clean_code TEXT := upper(trim(COALESCE(p_invite_code, '')));
  v_apartment public.apartments;
BEGIN
  IF v_caller_id IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF p_user_id IS NOT NULL AND p_user_id <> v_caller_id THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF length(v_clean_code) = 0 THEN RAISE EXCEPTION 'invalid_invite_code'; END IF;

  SELECT * INTO v_apartment FROM public.apartments
  WHERE invite_code IS NOT NULL AND invite_code = v_clean_code
  FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_invite_code'; END IF;

  IF EXISTS (SELECT 1 FROM public.apartment_members
             WHERE apartment_id = v_apartment.id AND user_id = v_caller_id) THEN
    RAISE EXCEPTION 'already_member';
  END IF;
  IF EXISTS (SELECT 1 FROM public.apartment_members WHERE user_id = v_caller_id) THEN
    RAISE EXCEPTION 'already_in_apartment';
  END IF;

  INSERT INTO public.profiles (id, name, email)
  VALUES (v_caller_id, 'Resident', '')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.apartment_members (apartment_id, user_id, role, history_from)
  VALUES (v_apartment.id, v_caller_id, 'member', NOW());

  RETURN app_security.apartment_json(v_apartment, FALSE);
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'already_in_apartment';
END;
$$;
REVOKE ALL ON FUNCTION public.join_apartment_by_code(TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_apartment_by_code(TEXT, UUID) TO authenticated;

-- What a person may see before confirming a join: the name and size only.
CREATE OR REPLACE FUNCTION public.preview_invite(p_invite_code TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_code TEXT := upper(trim(COALESCE(p_invite_code, '')));
  v_apartment public.apartments;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF length(v_code) = 0 THEN RAISE EXCEPTION 'invalid_invite_code'; END IF;
  SELECT * INTO v_apartment FROM public.apartments
  WHERE invite_code IS NOT NULL AND invite_code = v_code;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_invite_code'; END IF;

  RETURN jsonb_build_object(
    'apartment_name', v_apartment.name,
    'member_count', (SELECT COUNT(*) FROM public.apartment_members WHERE apartment_id = v_apartment.id),
    'already_member', EXISTS (SELECT 1 FROM public.apartment_members
                              WHERE apartment_id = v_apartment.id AND user_id = v_caller),
    'in_other_apartment', EXISTS (SELECT 1 FROM public.apartment_members
                                  WHERE user_id = v_caller AND apartment_id <> v_apartment.id)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.preview_invite(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.preview_invite(TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_invite_info(p_apartment_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
DECLARE
  v_apartment public.apartments;
  v_admin BOOLEAN;
  v_can_share BOOLEAN;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_member(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT * INTO v_apartment FROM public.apartments WHERE id = p_apartment_id;
  v_admin := app_security.is_apartment_admin(p_apartment_id);
  v_can_share := v_admin OR v_apartment.members_can_share_invite;
  RETURN jsonb_build_object(
    'code', CASE WHEN v_can_share THEN v_apartment.invite_code END,
    'active', v_apartment.invite_code IS NOT NULL,
    'updated_at', v_apartment.invite_code_updated_at,
    'revoked_at', v_apartment.invite_code_revoked_at,
    'members_can_share', v_apartment.members_can_share_invite,
    'can_manage', v_admin,
    'can_share', v_can_share
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_invite_info(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_invite_info(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.regenerate_apartment_invite_code(p_apartment_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_apartment public.apartments;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  -- The row lock makes concurrent requests run one after the other.
  PERFORM 1 FROM public.apartments WHERE id = p_apartment_id FOR UPDATE;
  UPDATE public.apartments
  SET invite_code = app_security.unique_invite_code(),
      invite_code_updated_at = NOW(),
      invite_code_revoked_at = NULL,
      updated_at = NOW()
  WHERE id = p_apartment_id
  RETURNING * INTO v_apartment;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found'; END IF;
  PERFORM app_security.log_activity(p_apartment_id, 'invite_regenerated', NULL, NULL);
  RETURN app_security.apartment_json(v_apartment, TRUE);
END;
$$;
REVOKE ALL ON FUNCTION public.regenerate_apartment_invite_code(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.regenerate_apartment_invite_code(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.revoke_apartment_invite_code(p_apartment_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_apartment public.apartments;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE public.apartments
  SET invite_code = NULL,
      invite_code_revoked_at = NOW(),
      updated_at = NOW()
  WHERE id = p_apartment_id
  RETURNING * INTO v_apartment;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found'; END IF;
  PERFORM app_security.log_activity(p_apartment_id, 'invite_revoked', NULL, NULL);
  RETURN app_security.apartment_json(v_apartment, TRUE);
END;
$$;
REVOKE ALL ON FUNCTION public.revoke_apartment_invite_code(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.revoke_apartment_invite_code(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_invite_sharing(p_apartment_id UUID, p_members_can_share BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE public.apartments
  SET members_can_share_invite = COALESCE(p_members_can_share, FALSE), updated_at = NOW()
  WHERE id = p_apartment_id AND members_can_share_invite IS DISTINCT FROM COALESCE(p_members_can_share, FALSE);
  IF FOUND THEN
    PERFORM app_security.log_activity(p_apartment_id, 'invite_sharing_changed', NULL,
                                      jsonb_build_object('members_can_share', COALESCE(p_members_can_share, FALSE)));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.set_invite_sharing(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_invite_sharing(UUID, BOOLEAN) TO authenticated;

-- ------------------------------------------------------------
-- 3. New members only see content from after they joined
-- ------------------------------------------------------------
-- Per-user "delete for me" (needed by the chat policy below)
CREATE TABLE IF NOT EXISTS public.chat_message_hidden (
  message_id UUID NOT NULL REFERENCES public.chat_messages(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  -- TRUE: only the attachment is hidden; the text stays visible
  attachment_only BOOLEAN NOT NULL DEFAULT FALSE,
  hidden_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (message_id, user_id)
);
CREATE INDEX IF NOT EXISTS chat_message_hidden_user_idx ON public.chat_message_hidden(user_id);
ALTER TABLE public.chat_message_hidden ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Users see what they hid" ON public.chat_message_hidden;
CREATE POLICY "Users see what they hid"
  ON public.chat_message_hidden FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
REVOKE INSERT, UPDATE, DELETE ON public.chat_message_hidden FROM anon, authenticated;
GRANT SELECT ON public.chat_message_hidden TO authenticated;

DROP POLICY IF EXISTS "Members can view apartment chat" ON public.chat_messages;
CREATE POLICY "Members can view apartment chat"
  ON public.chat_messages FOR SELECT TO authenticated
  USING (
    app_security.is_apartment_member(apartment_id)
    AND created_at >= app_security.member_since(apartment_id)
    AND NOT EXISTS (
      SELECT 1 FROM public.chat_message_hidden h
      WHERE h.message_id = chat_messages.id AND h.user_id = (SELECT auth.uid()) AND NOT h.attachment_only
    )
  );

-- Membership checks used inside policies (SECURITY DEFINER so the policies
-- do not call each other in a loop)
CREATE OR REPLACE FUNCTION app_security.is_chore_assignee(p_chore_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.chore_assignees
                 WHERE chore_id = p_chore_id AND user_id = (SELECT auth.uid()));
$$;
REVOKE ALL ON FUNCTION app_security.is_chore_assignee(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.is_chore_assignee(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION app_security.has_expense_share(p_expense_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.expense_shares
                 WHERE expense_id = p_expense_id AND user_id = (SELECT auth.uid()));
$$;
REVOKE ALL ON FUNCTION app_security.has_expense_share(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.has_expense_share(UUID) TO authenticated;

-- Visitor and event announcements (with a date and time)
DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.apartment_updates'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) ILIKE '%category%'
  LOOP
    EXECUTE format('ALTER TABLE public.apartment_updates DROP CONSTRAINT %I', c);
  END LOOP;
END $$;
ALTER TABLE public.apartment_updates ADD CONSTRAINT apartment_updates_category_check
  CHECK (category IN ('general','maintenance','cleaning','water','electricity','parcel','security','visitor','event','other'));

DROP POLICY IF EXISTS "Members can view apartment updates" ON public.apartment_updates;
CREATE POLICY "Members can view apartment updates"
  ON public.apartment_updates FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id)
         AND created_at >= app_security.member_since(apartment_id));

DROP POLICY IF EXISTS "Members can view apartment chores" ON public.chores;
CREATE POLICY "Members can view apartment chores"
  ON public.chores FOR SELECT TO authenticated
  USING (
    app_security.is_apartment_member(apartment_id)
    AND (
      created_at >= app_security.member_since(apartment_id)
      OR assigned_to = (SELECT auth.uid())
      OR app_security.is_chore_assignee(id)
    )
  );

-- (chore_assignees already checks through chores, so it follows the rule above)

DROP POLICY IF EXISTS "Members can view chore history" ON public.chore_completions;
CREATE POLICY "Members can view chore history"
  ON public.chore_completions FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id)
         AND completed_at >= app_security.member_since(apartment_id));

DROP POLICY IF EXISTS "Members can view expenses" ON public.expenses;
CREATE POLICY "Members can view expenses"
  ON public.expenses FOR SELECT TO authenticated
  USING (
    app_security.is_apartment_member(apartment_id)
    AND (
      created_at >= app_security.member_since(apartment_id)
      OR app_security.has_expense_share(id)
    )
  );
-- (expense_shares / expense_payments check through expenses)

-- Unread count only counts what the member can see
CREATE OR REPLACE FUNCTION public.get_chat_unread_count(p_apartment_id UUID)
RETURNS INT
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN NOT app_security.is_apartment_member(p_apartment_id) THEN 0 ELSE (
    SELECT COUNT(*)::INT FROM public.chat_messages cm
    WHERE cm.apartment_id = p_apartment_id
      AND cm.user_id <> (SELECT auth.uid())
      AND cm.deleted_at IS NULL
      AND cm.created_at >= app_security.member_since(p_apartment_id)
      AND NOT EXISTS (SELECT 1 FROM public.chat_message_hidden h
                      WHERE h.message_id = cm.id AND h.user_id = (SELECT auth.uid())
                        AND NOT h.attachment_only)
      AND cm.created_at > COALESCE(
        (SELECT last_read_at FROM public.chat_reads
         WHERE apartment_id = p_apartment_id AND user_id = (SELECT auth.uid())),
        (SELECT joined_at FROM public.apartment_members
         WHERE apartment_id = p_apartment_id AND user_id = (SELECT auth.uid())
         ORDER BY joined_at LIMIT 1)
      )
  ) END;
$$;
REVOKE ALL ON FUNCTION public.get_chat_unread_count(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_chat_unread_count(UUID) TO authenticated;

-- ------------------------------------------------------------
-- 4. Chat deletion rules and read receipts
-- ------------------------------------------------------------
ALTER TABLE public.chat_messages
  ADD COLUMN IF NOT EXISTS attachment_deleted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS attachment_deleted_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL;

-- The caller may act on this message: a member who can see it
CREATE OR REPLACE FUNCTION app_security.can_see_message(p_msg public.chat_messages)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT app_security.is_apartment_member(p_msg.apartment_id)
     AND p_msg.created_at >= app_security.member_since(p_msg.apartment_id);
$$;
REVOKE ALL ON FUNCTION app_security.can_see_message(public.chat_messages) FROM PUBLIC, anon, authenticated;

-- May delete for everyone: the sender, or an admin. An admin who is not
-- the main admin cannot delete the main admin's messages.
CREATE OR REPLACE FUNCTION app_security.can_delete_for_everyone(p_msg public.chat_messages)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p_msg.user_id = (SELECT auth.uid())
      OR (app_security.is_apartment_admin(p_msg.apartment_id)
          AND (app_security.is_apartment_owner(p_msg.apartment_id)
               OR NOT EXISTS (SELECT 1 FROM public.apartments a
                              WHERE a.id = p_msg.apartment_id AND a.owner_id = p_msg.user_id)));
$$;
REVOKE ALL ON FUNCTION app_security.can_delete_for_everyone(public.chat_messages) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.delete_chat_message(p_message_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_msg public.chat_messages;
  v_old public.chat_messages;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;

  SELECT * INTO v_msg FROM public.chat_messages WHERE id = p_message_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.can_see_message(v_msg) THEN
    RAISE EXCEPTION 'not_your_message';
  END IF;
  IF NOT app_security.can_delete_for_everyone(v_msg) THEN
    IF app_security.is_apartment_admin(v_msg.apartment_id) THEN
      RAISE EXCEPTION 'protected_owner_message';
    END IF;
    RAISE EXCEPTION 'not_your_message';
  END IF;
  IF v_msg.deleted_at IS NOT NULL THEN
    RETURN to_jsonb(v_msg);
  END IF;
  v_old := v_msg;

  UPDATE public.chat_messages
  SET message = '',
      image_path = NULL,
      attachment_path = NULL,
      attachment_name = NULL,
      attachment_mime = NULL,
      attachment_size = NULL,
      attachment_type = NULL,
      deleted_at = NOW(),
      deleted_by = v_caller,
      updated_at = NOW()
  WHERE id = p_message_id
  RETURNING * INTO v_msg;

  DELETE FROM public.notifications
  WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;

  IF v_old.user_id <> v_caller THEN
    -- Audit: who and when, never the deleted content
    PERFORM app_security.log_activity(v_old.apartment_id, 'message_deleted_by_admin', v_old.user_id,
                                      jsonb_build_object('message_id', p_message_id));
  END IF;

  -- The caller removes the files from storage with these paths
  RETURN to_jsonb(v_msg) || jsonb_build_object(
    'removed_paths', to_jsonb(array_remove(ARRAY[v_old.attachment_path, v_old.image_path], NULL)));
END;
$$;
REVOKE ALL ON FUNCTION public.delete_chat_message(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_chat_message(UUID) TO authenticated;

-- Remove only the attachment, for everyone. A message left with no text
-- and no file becomes a deleted message.
CREATE OR REPLACE FUNCTION public.delete_chat_attachment(p_message_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_msg public.chat_messages;
  v_old public.chat_messages;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_msg FROM public.chat_messages WHERE id = p_message_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.can_see_message(v_msg) THEN RAISE EXCEPTION 'not_your_message'; END IF;
  IF NOT app_security.can_delete_for_everyone(v_msg) THEN
    IF app_security.is_apartment_admin(v_msg.apartment_id) THEN
      RAISE EXCEPTION 'protected_owner_message';
    END IF;
    RAISE EXCEPTION 'not_your_message';
  END IF;
  IF v_msg.deleted_at IS NOT NULL OR (v_msg.attachment_path IS NULL AND v_msg.image_path IS NULL) THEN
    RAISE EXCEPTION 'no_attachment';
  END IF;
  v_old := v_msg;

  UPDATE public.chat_messages
  SET image_path = NULL,
      attachment_path = NULL,
      attachment_name = NULL,
      attachment_mime = NULL,
      attachment_size = NULL,
      attachment_type = NULL,
      attachment_deleted_at = NOW(),
      attachment_deleted_by = v_caller,
      deleted_at = CASE WHEN length(trim(message)) = 0 THEN NOW() END,
      deleted_by = CASE WHEN length(trim(message)) = 0 THEN v_caller END,
      updated_at = NOW()
  WHERE id = p_message_id
  RETURNING * INTO v_msg;

  IF v_msg.deleted_at IS NOT NULL THEN
    DELETE FROM public.notifications
    WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;
  END IF;

  IF v_old.user_id <> v_caller THEN
    PERFORM app_security.log_activity(v_old.apartment_id, 'attachment_deleted_by_admin', v_old.user_id,
                                      jsonb_build_object('message_id', p_message_id));
  END IF;

  RETURN to_jsonb(v_msg) || jsonb_build_object(
    'removed_paths', to_jsonb(array_remove(ARRAY[v_old.attachment_path, v_old.image_path], NULL)));
END;
$$;
REVOKE ALL ON FUNCTION public.delete_chat_attachment(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_chat_attachment(UUID) TO authenticated;

-- "Delete for me": anyone can hide any message (or just its attachment)
-- they can see. Other members are not affected.
CREATE OR REPLACE FUNCTION public.hide_chat_message(p_message_id UUID, p_attachment_only BOOLEAN DEFAULT FALSE)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_msg public.chat_messages;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_msg FROM public.chat_messages WHERE id = p_message_id;
  IF NOT FOUND OR NOT app_security.can_see_message(v_msg) THEN RAISE EXCEPTION 'not_your_message'; END IF;
  IF COALESCE(p_attachment_only, FALSE)
     AND v_msg.attachment_path IS NULL AND v_msg.image_path IS NULL THEN
    RAISE EXCEPTION 'no_attachment';
  END IF;

  INSERT INTO public.chat_message_hidden (message_id, user_id, attachment_only)
  VALUES (p_message_id, v_caller, COALESCE(p_attachment_only, FALSE))
  ON CONFLICT (message_id, user_id) DO UPDATE
    SET attachment_only = public.chat_message_hidden.attachment_only AND EXCLUDED.attachment_only,
        hidden_at = NOW();

  IF NOT COALESCE(p_attachment_only, FALSE) THEN
    UPDATE public.notifications SET is_read = TRUE
    WHERE user_id = v_caller AND type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.hide_chat_message(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.hide_chat_message(UUID, BOOLEAN) TO authenticated;

-- Storage: admins who are not the main admin cannot delete the main
-- admin's files.
DROP POLICY IF EXISTS "Owners or admins can delete chat attachments" ON storage.objects;
CREATE POLICY "Owners or admins can delete chat attachments"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'chat-attachments'
    AND (
      (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
      OR (
        app_security.is_apartment_admin(((storage.foldername(name))[1])::UUID)
        AND (
          app_security.is_apartment_owner(((storage.foldername(name))[1])::UUID)
          OR NOT EXISTS (SELECT 1 FROM public.apartments a
                         WHERE a.id = ((storage.foldername(name))[1])::UUID
                           AND a.owner_id::TEXT = (storage.foldername(name))[2])
        )
      )
    )
  );

-- Read receipts setting (on by default)
CREATE TABLE IF NOT EXISTS public.user_settings (
  user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  read_receipts BOOLEAN NOT NULL DEFAULT TRUE,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
ALTER TABLE public.user_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Users view own settings" ON public.user_settings;
CREATE POLICY "Users view own settings"
  ON public.user_settings FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
REVOKE INSERT, UPDATE, DELETE ON public.user_settings FROM anon, authenticated;
GRANT SELECT ON public.user_settings TO authenticated;

-- What other members may see: when each member last had the chat
-- delivered and (only if they share read receipts) last read it.
CREATE TABLE IF NOT EXISTS public.chat_receipts (
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  delivered_at TIMESTAMPTZ,
  read_at TIMESTAMPTZ,
  PRIMARY KEY (apartment_id, user_id)
);
ALTER TABLE public.chat_receipts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Members see chat receipts" ON public.chat_receipts;
CREATE POLICY "Members see chat receipts"
  ON public.chat_receipts FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id));
REVOKE INSERT, UPDATE, DELETE ON public.chat_receipts FROM anon, authenticated;
GRANT SELECT ON public.chat_receipts TO authenticated;

-- The private last-read time (unread badge) is now visible to its owner only
DROP POLICY IF EXISTS "Members can see who read the chat" ON public.chat_reads;
CREATE POLICY "Members can see who read the chat"
  ON public.chat_reads FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

CREATE OR REPLACE FUNCTION app_security.read_receipts_on(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE((SELECT read_receipts FROM public.user_settings WHERE user_id = p_user_id), TRUE);
$$;
REVOKE ALL ON FUNCTION app_security.read_receipts_on(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.set_read_receipts(p_enabled BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  INSERT INTO public.user_settings (user_id, read_receipts, updated_at)
  VALUES (v_caller, COALESCE(p_enabled, TRUE), NOW())
  ON CONFLICT (user_id) DO UPDATE SET read_receipts = EXCLUDED.read_receipts, updated_at = NOW();
  IF NOT COALESCE(p_enabled, TRUE) THEN
    -- Stop showing anything about this person's reading
    UPDATE public.chat_receipts SET read_at = NULL WHERE user_id = v_caller;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.set_read_receipts(BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_read_receipts(BOOLEAN) TO authenticated;

-- The app received the chat (it was open and loaded new messages)
CREATE OR REPLACE FUNCTION public.mark_chat_delivered(p_apartment_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
BEGIN
  IF v_caller IS NULL OR NOT app_security.is_apartment_member(p_apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;
  INSERT INTO public.chat_receipts (apartment_id, user_id, delivered_at)
  VALUES (p_apartment_id, v_caller, NOW())
  ON CONFLICT (apartment_id, user_id) DO UPDATE SET delivered_at = EXCLUDED.delivered_at;
END;
$$;
REVOKE ALL ON FUNCTION public.mark_chat_delivered(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_chat_delivered(UUID) TO authenticated;

-- The member is looking at the chat. Called by the chat screen only while
-- it is visible; notifications never call this.
CREATE OR REPLACE FUNCTION public.mark_chat_read(p_apartment_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_share BOOLEAN;
BEGIN
  IF v_caller IS NULL OR NOT app_security.is_apartment_member(p_apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  INSERT INTO public.chat_reads (apartment_id, user_id, last_read_at)
  VALUES (p_apartment_id, v_caller, NOW())
  ON CONFLICT (apartment_id, user_id) DO UPDATE SET last_read_at = EXCLUDED.last_read_at;

  v_share := app_security.read_receipts_on(v_caller);
  INSERT INTO public.chat_receipts (apartment_id, user_id, delivered_at, read_at)
  VALUES (p_apartment_id, v_caller, NOW(), CASE WHEN v_share THEN NOW() END)
  ON CONFLICT (apartment_id, user_id) DO UPDATE
    SET delivered_at = EXCLUDED.delivered_at, read_at = EXCLUDED.read_at;

  UPDATE public.notifications SET is_read = TRUE
  WHERE user_id = v_caller AND type = 'chat' AND is_read = FALSE
    AND data ->> 'apartment_id' = p_apartment_id::TEXT;
END;
$$;
REVOKE ALL ON FUNCTION public.mark_chat_read(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_chat_read(UUID) TO authenticated;

-- ------------------------------------------------------------
-- 5. Polls
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.poll_categories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 40),
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE UNIQUE INDEX IF NOT EXISTS poll_categories_name_idx
  ON public.poll_categories(apartment_id, lower(trim(name)));

CREATE TABLE IF NOT EXISTS public.polls (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 150),
  description TEXT CHECK (description IS NULL OR length(description) <= 1000),
  category TEXT NOT NULL DEFAULT 'other' CHECK (category IN (
    'apartment_decisions', 'cleaning_chores', 'shared_expenses', 'purchases',
    'maintenance', 'laundry', 'apartment_rules', 'meetings_events',
    'general_suggestions', 'other', 'custom')),
  custom_category_id UUID REFERENCES public.poll_categories(id) ON DELETE SET NULL,
  is_anonymous BOOLEAN NOT NULL DEFAULT FALSE,
  allow_vote_change BOOLEAN NOT NULL DEFAULT TRUE,
  results_visibility TEXT NOT NULL DEFAULT 'always'
    CHECK (results_visibility IN ('always', 'after_vote', 'after_close')),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'closed')),
  expires_at TIMESTAMPTZ,
  activated_at TIMESTAMPTZ,
  closed_at TIMESTAMPTZ,
  total_votes INT NOT NULL DEFAULT 0,
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS polls_apartment_idx ON public.polls(apartment_id, created_at DESC);
CREATE INDEX IF NOT EXISTS polls_expiry_idx ON public.polls(expires_at) WHERE status = 'active';

CREATE TABLE IF NOT EXISTS public.poll_options (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  poll_id UUID NOT NULL REFERENCES public.polls(id) ON DELETE CASCADE,
  label TEXT NOT NULL CHECK (length(trim(label)) BETWEEN 1 AND 100),
  position INT NOT NULL,
  UNIQUE (poll_id, position)
);

-- One vote per member per poll (primary key)
CREATE TABLE IF NOT EXISTS public.poll_votes (
  poll_id UUID NOT NULL REFERENCES public.polls(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  option_id UUID NOT NULL REFERENCES public.poll_options(id) ON DELETE CASCADE,
  voted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (poll_id, user_id)
);
CREATE INDEX IF NOT EXISTS poll_votes_option_idx ON public.poll_votes(option_id);

ALTER TABLE public.poll_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.polls ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.poll_options ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.poll_votes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members view poll categories" ON public.poll_categories;
CREATE POLICY "Members view poll categories"
  ON public.poll_categories FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id));
DROP POLICY IF EXISTS "Admins add poll categories" ON public.poll_categories;
CREATE POLICY "Admins add poll categories"
  ON public.poll_categories FOR INSERT TO authenticated
  WITH CHECK (app_security.is_apartment_admin(apartment_id) AND created_by = (SELECT auth.uid()));
DROP POLICY IF EXISTS "Admins delete poll categories" ON public.poll_categories;
CREATE POLICY "Admins delete poll categories"
  ON public.poll_categories FOR DELETE TO authenticated
  USING (app_security.is_apartment_admin(apartment_id));
REVOKE UPDATE ON public.poll_categories FROM anon, authenticated;
GRANT SELECT, INSERT, DELETE ON public.poll_categories TO authenticated;

-- Drafts are visible to admins only; new members see polls created after
-- they joined.
DROP POLICY IF EXISTS "Members view polls" ON public.polls;
CREATE POLICY "Members view polls"
  ON public.polls FOR SELECT TO authenticated
  USING (
    app_security.is_apartment_member(apartment_id)
    AND created_at >= app_security.member_since(apartment_id)
    AND (status <> 'draft' OR app_security.is_apartment_admin(apartment_id))
  );
DROP POLICY IF EXISTS "Members view poll options" ON public.poll_options;
CREATE POLICY "Members view poll options"
  ON public.poll_options FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.polls p WHERE p.id = poll_id));
-- Everyone sees only their own vote; counts come from get_poll_results()
DROP POLICY IF EXISTS "Members view own vote" ON public.poll_votes;
CREATE POLICY "Members view own vote"
  ON public.poll_votes FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

REVOKE INSERT, UPDATE, DELETE ON public.polls, public.poll_options, public.poll_votes FROM anon, authenticated;
GRANT SELECT ON public.polls, public.poll_options, public.poll_votes TO authenticated;

CREATE OR REPLACE FUNCTION app_security.poll_category_label(p_poll public.polls)
RETURNS TEXT
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT CASE p_poll.category
    WHEN 'apartment_decisions' THEN 'Apartment decisions'
    WHEN 'cleaning_chores' THEN 'Cleaning and chores'
    WHEN 'shared_expenses' THEN 'Shared expenses'
    WHEN 'purchases' THEN 'Purchases'
    WHEN 'maintenance' THEN 'Maintenance'
    WHEN 'laundry' THEN 'Laundry'
    WHEN 'apartment_rules' THEN 'Apartment rules'
    WHEN 'meetings_events' THEN 'Meetings and events'
    WHEN 'general_suggestions' THEN 'General suggestions'
    WHEN 'custom' THEN COALESCE((SELECT name FROM public.poll_categories WHERE id = p_poll.custom_category_id), 'Other')
    ELSE 'Other' END;
$$;
REVOKE ALL ON FUNCTION app_security.poll_category_label(public.polls) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION app_security.notify_poll(p_poll public.polls, p_opened BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_member RECORD;
BEGIN
  FOR v_member IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = p_poll.apartment_id
      AND (NOT p_opened OR user_id IS DISTINCT FROM p_poll.created_by)
      AND history_from <= p_poll.created_at
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id, 'poll',
      CASE WHEN p_opened THEN 'New poll: ' ELSE 'Poll closed: ' END || p_poll.title,
      CASE WHEN p_opened
           THEN app_security.poll_category_label(p_poll) || ' · '
                || COALESCE('vote before ' || to_char(p_poll.expires_at AT TIME ZONE 'UTC', 'Dy DD Mon HH24:MI') || ' UTC',
                            'tap to vote')
           ELSE 'Voting has ended. Tap to see the results.' END,
      jsonb_build_object('route', '/polls/' || p_poll.id, 'poll_id', p_poll.id,
                         'apartment_id', p_poll.apartment_id),
      'polls'
    );
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION app_security.notify_poll(public.polls, BOOLEAN) FROM PUBLIC, anon, authenticated;

-- Close every active poll whose expiry has passed (server clock)
CREATE OR REPLACE FUNCTION app_security.close_expired_polls(p_apartment_id UUID DEFAULT NULL)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_poll public.polls;
  v_count INT := 0;
BEGIN
  FOR v_poll IN
    UPDATE public.polls
    SET status = 'closed', closed_at = expires_at, updated_at = NOW()
    WHERE status = 'active' AND expires_at IS NOT NULL AND expires_at <= NOW()
      AND (p_apartment_id IS NULL OR apartment_id = p_apartment_id)
    RETURNING *
  LOOP
    v_count := v_count + 1;
    PERFORM app_security.notify_poll(v_poll, FALSE);
  END LOOP;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION app_security.close_expired_polls(UUID) FROM PUBLIC, anon, authenticated;

-- Called by the polls screen (and by pg_cron for everyone)
CREATE OR REPLACE FUNCTION public.refresh_polls(p_apartment_id UUID)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT app_security.is_apartment_member(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN app_security.close_expired_polls(p_apartment_id);
END;
$$;
REVOKE ALL ON FUNCTION public.refresh_polls(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.refresh_polls(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.process_poll_schedule()
RETURNS INT
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT app_security.close_expired_polls(NULL);
$$;
REVOKE ALL ON FUNCTION public.process_poll_schedule() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_poll_schedule() TO service_role;

-- Admin creates or edits a poll. Once anyone has voted, only the title,
-- description, category and expiry can change.
CREATE OR REPLACE FUNCTION public.save_poll(
  p_apartment_id UUID,
  p_title TEXT,
  p_options JSONB,
  p_poll_id UUID DEFAULT NULL,
  p_description TEXT DEFAULT NULL,
  p_category TEXT DEFAULT 'other',
  p_custom_category_id UUID DEFAULT NULL,
  p_is_anonymous BOOLEAN DEFAULT FALSE,
  p_allow_vote_change BOOLEAN DEFAULT TRUE,
  p_results_visibility TEXT DEFAULT 'always',
  p_expires_at TIMESTAMPTZ DEFAULT NULL,
  p_activate BOOLEAN DEFAULT FALSE
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_old public.polls;
  v_poll public.polls;
  v_labels TEXT[];
  v_old_labels TEXT[];
  v_id UUID;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;

  IF p_options IS NULL OR jsonb_typeof(p_options) <> 'array' THEN RAISE EXCEPTION 'poll_invalid_options'; END IF;
  SELECT array_agg(trim(o #>> '{}') ORDER BY ord) INTO v_labels
  FROM jsonb_array_elements(p_options) WITH ORDINALITY AS t(o, ord);
  IF v_labels IS NULL OR array_length(v_labels, 1) < 2 OR array_length(v_labels, 1) > 10
     OR EXISTS (SELECT 1 FROM unnest(v_labels) l WHERE l IS NULL OR length(l) = 0 OR length(l) > 100)
     OR (SELECT COUNT(DISTINCT lower(l)) FROM unnest(v_labels) l) <> array_length(v_labels, 1) THEN
    RAISE EXCEPTION 'poll_invalid_options';
  END IF;
  IF p_expires_at IS NOT NULL AND p_expires_at <= NOW() THEN RAISE EXCEPTION 'poll_expiry_in_past'; END IF;
  IF p_category = 'custom' AND NOT EXISTS (
    SELECT 1 FROM public.poll_categories WHERE id = p_custom_category_id AND apartment_id = p_apartment_id
  ) THEN
    RAISE EXCEPTION 'poll_invalid_category';
  END IF;

  IF p_poll_id IS NOT NULL THEN
    SELECT * INTO v_old FROM public.polls
    WHERE id = p_poll_id AND apartment_id = p_apartment_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'poll_not_found'; END IF;
    IF v_old.status = 'closed' THEN RAISE EXCEPTION 'poll_closed'; END IF;

    SELECT array_agg(label ORDER BY position) INTO v_old_labels
    FROM public.poll_options WHERE poll_id = p_poll_id;
    IF EXISTS (SELECT 1 FROM public.poll_votes WHERE poll_id = p_poll_id)
       AND (v_old_labels IS DISTINCT FROM v_labels
            OR v_old.is_anonymous IS DISTINCT FROM COALESCE(p_is_anonymous, FALSE)
            OR v_old.allow_vote_change IS DISTINCT FROM COALESCE(p_allow_vote_change, TRUE)
            OR v_old.results_visibility IS DISTINCT FROM COALESCE(p_results_visibility, 'always')) THEN
      RAISE EXCEPTION 'poll_has_votes';
    END IF;

    UPDATE public.polls SET
      title = trim(COALESCE(p_title, '')),
      description = NULLIF(trim(COALESCE(p_description, '')), ''),
      category = COALESCE(p_category, 'other'),
      custom_category_id = CASE WHEN p_category = 'custom' THEN p_custom_category_id END,
      is_anonymous = COALESCE(p_is_anonymous, FALSE),
      allow_vote_change = COALESCE(p_allow_vote_change, TRUE),
      results_visibility = COALESCE(p_results_visibility, 'always'),
      expires_at = p_expires_at,
      updated_at = NOW()
    WHERE id = p_poll_id;
    v_id := p_poll_id;

    IF v_old_labels IS DISTINCT FROM v_labels THEN
      DELETE FROM public.poll_options WHERE poll_id = v_id;
      INSERT INTO public.poll_options (poll_id, label, position)
      SELECT v_id, l, ord::INT FROM unnest(v_labels) WITH ORDINALITY AS u(l, ord);
    END IF;
  ELSE
    INSERT INTO public.polls (apartment_id, title, description, category, custom_category_id,
                              is_anonymous, allow_vote_change, results_visibility, expires_at, created_by)
    VALUES (p_apartment_id, trim(COALESCE(p_title, '')), NULLIF(trim(COALESCE(p_description, '')), ''),
            COALESCE(p_category, 'other'), CASE WHEN p_category = 'custom' THEN p_custom_category_id END,
            COALESCE(p_is_anonymous, FALSE), COALESCE(p_allow_vote_change, TRUE),
            COALESCE(p_results_visibility, 'always'), p_expires_at, v_caller)
    RETURNING id INTO v_id;
    INSERT INTO public.poll_options (poll_id, label, position)
    SELECT v_id, l, ord::INT FROM unnest(v_labels) WITH ORDINALITY AS u(l, ord);
  END IF;

  IF COALESCE(p_activate, FALSE) THEN
    UPDATE public.polls SET status = 'active', activated_at = NOW(), updated_at = NOW()
    WHERE id = v_id AND status = 'draft'
    RETURNING * INTO v_poll;
    IF FOUND THEN
      PERFORM app_security.notify_poll(v_poll, TRUE);
    END IF;
  END IF;

  RETURN v_id;
EXCEPTION
  WHEN check_violation THEN RAISE EXCEPTION 'poll_invalid_details';
END;
$$;
REVOKE ALL ON FUNCTION public.save_poll(UUID, TEXT, JSONB, UUID, TEXT, TEXT, UUID, BOOLEAN, BOOLEAN, TEXT, TIMESTAMPTZ, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_poll(UUID, TEXT, JSONB, UUID, TEXT, TEXT, UUID, BOOLEAN, BOOLEAN, TEXT, TIMESTAMPTZ, BOOLEAN) TO authenticated;

-- Admin opens (draft -> active), closes, or reopens a poll that has not expired
CREATE OR REPLACE FUNCTION public.set_poll_status(p_poll_id UUID, p_status TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_poll public.polls;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_poll FROM public.polls WHERE id = p_poll_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_poll.apartment_id) THEN
    RAISE EXCEPTION 'poll_not_found';
  END IF;
  IF NOT app_security.is_apartment_admin(v_poll.apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_status = v_poll.status THEN RETURN; END IF;

  IF p_status = 'active' THEN
    IF v_poll.expires_at IS NOT NULL AND v_poll.expires_at <= NOW() THEN
      RAISE EXCEPTION 'poll_expiry_in_past';
    END IF;
    UPDATE public.polls
    SET status = 'active', closed_at = NULL, updated_at = NOW(),
        activated_at = COALESCE(activated_at, NOW())
    WHERE id = p_poll_id RETURNING * INTO v_poll;
    PERFORM app_security.notify_poll(v_poll, TRUE);
  ELSIF p_status = 'closed' THEN
    IF v_poll.status <> 'active' THEN RAISE EXCEPTION 'poll_not_active'; END IF;
    UPDATE public.polls SET status = 'closed', closed_at = NOW(), updated_at = NOW()
    WHERE id = p_poll_id RETURNING * INTO v_poll;
    PERFORM app_security.notify_poll(v_poll, FALSE);
  ELSE
    RAISE EXCEPTION 'invalid_status';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.set_poll_status(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_poll_status(UUID, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_poll(p_poll_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_poll public.polls;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_poll FROM public.polls WHERE id = p_poll_id;
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_poll.apartment_id) THEN
    RAISE EXCEPTION 'poll_not_found';
  END IF;
  IF NOT app_security.is_apartment_admin(v_poll.apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  DELETE FROM public.notifications WHERE type = 'poll' AND data ->> 'poll_id' = p_poll_id::TEXT;
  DELETE FROM public.polls WHERE id = p_poll_id;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_poll(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_poll(UUID) TO authenticated;

-- Member votes (or changes their vote when the poll allows it)
CREATE OR REPLACE FUNCTION public.cast_poll_vote(p_poll_id UUID, p_option_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_poll public.polls;
  v_current UUID;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  -- The lock serialises votes with closing and keeps total_votes exact
  SELECT * INTO v_poll FROM public.polls WHERE id = p_poll_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_poll.apartment_id)
     OR v_poll.created_at < app_security.member_since(v_poll.apartment_id)
     OR v_poll.status = 'draft' THEN
    RAISE EXCEPTION 'poll_not_found';
  END IF;
  IF v_poll.status = 'active' AND v_poll.expires_at IS NOT NULL AND v_poll.expires_at <= NOW() THEN
    PERFORM app_security.close_expired_polls(v_poll.apartment_id);
    RAISE EXCEPTION 'poll_closed';
  END IF;
  IF v_poll.status <> 'active' THEN RAISE EXCEPTION 'poll_closed'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.poll_options WHERE id = p_option_id AND poll_id = p_poll_id) THEN
    RAISE EXCEPTION 'poll_invalid_option';
  END IF;

  SELECT option_id INTO v_current FROM public.poll_votes
  WHERE poll_id = p_poll_id AND user_id = v_caller;
  IF FOUND THEN
    IF v_current = p_option_id THEN RETURN; END IF;
    IF NOT v_poll.allow_vote_change THEN RAISE EXCEPTION 'vote_locked'; END IF;
    UPDATE public.poll_votes SET option_id = p_option_id, updated_at = NOW()
    WHERE poll_id = p_poll_id AND user_id = v_caller;
    UPDATE public.polls SET updated_at = NOW() WHERE id = p_poll_id;
  ELSE
    INSERT INTO public.poll_votes (poll_id, user_id, option_id) VALUES (p_poll_id, v_caller, p_option_id);
    UPDATE public.polls SET total_votes = total_votes + 1, updated_at = NOW() WHERE id = p_poll_id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.cast_poll_vote(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cast_poll_vote(UUID, UUID) TO authenticated;

-- Results as the poll's settings allow. Voter names never appear for an
-- anonymous poll, not even to admins.
CREATE OR REPLACE FUNCTION public.get_poll_results(p_poll_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_poll public.polls;
  v_mine UUID;
  v_visible BOOLEAN;
  v_admin BOOLEAN;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_poll FROM public.polls WHERE id = p_poll_id;
  v_admin := FOUND AND app_security.is_apartment_admin(v_poll.apartment_id);
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_poll.apartment_id)
     OR v_poll.created_at < app_security.member_since(v_poll.apartment_id)
     OR (v_poll.status = 'draft' AND NOT v_admin) THEN
    RAISE EXCEPTION 'poll_not_found';
  END IF;

  SELECT option_id INTO v_mine FROM public.poll_votes WHERE poll_id = p_poll_id AND user_id = v_caller;
  v_visible := v_admin
    OR v_poll.status = 'closed'
    OR (v_poll.status = 'active' AND v_poll.expires_at IS NOT NULL AND v_poll.expires_at <= NOW())
    OR v_poll.results_visibility = 'always'
    OR (v_poll.results_visibility = 'after_vote' AND v_mine IS NOT NULL);

  RETURN jsonb_build_object(
    'poll_id', p_poll_id,
    'total_votes', v_poll.total_votes,
    'my_option_id', v_mine,
    'results_visible', v_visible,
    'server_time', NOW(),
    'options', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', o.id,
        'label', o.label,
        'position', o.position,
        'votes', CASE WHEN v_visible THEN
                   (SELECT COUNT(*) FROM public.poll_votes v WHERE v.option_id = o.id) END,
        'voters', CASE WHEN v_visible AND NOT v_poll.is_anonymous THEN COALESCE((
                    SELECT jsonb_agg(jsonb_build_object('user_id', p.id, 'name', p.name,
                                                        'avatar_url', p.avatar_url)
                                     ORDER BY v.voted_at)
                    FROM public.poll_votes v JOIN public.profiles p ON p.id = v.user_id
                    WHERE v.option_id = o.id), '[]'::JSONB) END
      ) ORDER BY o.position)
      FROM public.poll_options o WHERE o.poll_id = p_poll_id
    ), '[]'::JSONB)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_poll_results(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_poll_results(UUID) TO authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'ellimate-poll-schedule';
    PERFORM cron.schedule('ellimate-poll-schedule', '* * * * *', 'SELECT public.process_poll_schedule();');
  ELSE
    RAISE NOTICE 'pg_cron not enabled: expired polls close when someone opens the polls screen or votes.';
  END IF;
END $$;

-- ------------------------------------------------------------
-- 6. Expenses: currencies and paid status for everyone
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.currencies (
  code TEXT PRIMARY KEY CHECK (code ~ '^[A-Z]{3}$'),
  minor_units SMALLINT NOT NULL CHECK (minor_units BETWEEN 0 AND 3),
  name TEXT NOT NULL
);
ALTER TABLE public.currencies ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Anyone signed in can read currencies" ON public.currencies;
CREATE POLICY "Anyone signed in can read currencies"
  ON public.currencies FOR SELECT TO authenticated USING (TRUE);
REVOKE INSERT, UPDATE, DELETE ON public.currencies FROM anon, authenticated;
GRANT SELECT ON public.currencies TO authenticated;

INSERT INTO public.currencies (code, minor_units, name) VALUES
  ('AED', 2, 'UAE Dirham'),
  ('AFN', 2, 'Afghan Afghani'),
  ('ALL', 2, 'Albanian Lek'),
  ('AMD', 2, 'Armenian Dram'),
  ('AOA', 2, 'Angolan Kwanza'),
  ('ARS', 2, 'Argentine Peso'),
  ('AUD', 2, 'Australian Dollar'),
  ('AWG', 2, 'Aruban Florin'),
  ('AZN', 2, 'Azerbaijani Manat'),
  ('BAM', 2, 'Bosnia-Herzegovina Convertible Mark'),
  ('BBD', 2, 'Barbadian Dollar'),
  ('BDT', 2, 'Bangladeshi Taka'),
  ('BHD', 3, 'Bahraini Dinar'),
  ('BIF', 0, 'Burundian Franc'),
  ('BMD', 2, 'Bermudian Dollar'),
  ('BND', 2, 'Brunei Dollar'),
  ('BOB', 2, 'Bolivian Boliviano'),
  ('BRL', 2, 'Brazilian Real'),
  ('BSD', 2, 'Bahamian Dollar'),
  ('BTN', 2, 'Bhutanese Ngultrum'),
  ('BWP', 2, 'Botswana Pula'),
  ('BYN', 2, 'Belarusian Ruble'),
  ('BZD', 2, 'Belize Dollar'),
  ('CAD', 2, 'Canadian Dollar'),
  ('CDF', 2, 'Congolese Franc'),
  ('CHF', 2, 'Swiss Franc'),
  ('CLP', 0, 'Chilean Peso'),
  ('CNY', 2, 'Chinese Yuan'),
  ('COP', 2, 'Colombian Peso'),
  ('CRC', 2, 'Costa Rican Colón'),
  ('CUP', 2, 'Cuban Peso'),
  ('CVE', 2, 'Cape Verdean Escudo'),
  ('CZK', 2, 'Czech Koruna'),
  ('DJF', 0, 'Djiboutian Franc'),
  ('DKK', 2, 'Danish Krone'),
  ('DOP', 2, 'Dominican Peso'),
  ('DZD', 2, 'Algerian Dinar'),
  ('EGP', 2, 'Egyptian Pound'),
  ('ERN', 2, 'Eritrean Nakfa'),
  ('ETB', 2, 'Ethiopian Birr'),
  ('EUR', 2, 'Euro'),
  ('FJD', 2, 'Fijian Dollar'),
  ('FKP', 2, 'Falkland Islands Pound'),
  ('GBP', 2, 'Pound Sterling'),
  ('GEL', 2, 'Georgian Lari'),
  ('GHS', 2, 'Ghanaian Cedi'),
  ('GIP', 2, 'Gibraltar Pound'),
  ('GMD', 2, 'Gambian Dalasi'),
  ('GNF', 0, 'Guinean Franc'),
  ('GTQ', 2, 'Guatemalan Quetzal'),
  ('GYD', 2, 'Guyanese Dollar'),
  ('HKD', 2, 'Hong Kong Dollar'),
  ('HNL', 2, 'Honduran Lempira'),
  ('HTG', 2, 'Haitian Gourde'),
  ('HUF', 2, 'Hungarian Forint'),
  ('IDR', 2, 'Indonesian Rupiah'),
  ('ILS', 2, 'Israeli New Shekel'),
  ('INR', 2, 'Indian Rupee'),
  ('IQD', 3, 'Iraqi Dinar'),
  ('IRR', 2, 'Iranian Rial'),
  ('ISK', 0, 'Icelandic Króna'),
  ('JMD', 2, 'Jamaican Dollar'),
  ('JOD', 3, 'Jordanian Dinar'),
  ('JPY', 0, 'Japanese Yen'),
  ('KES', 2, 'Kenyan Shilling'),
  ('KGS', 2, 'Kyrgyzstani Som'),
  ('KHR', 2, 'Cambodian Riel'),
  ('KMF', 0, 'Comorian Franc'),
  ('KPW', 2, 'North Korean Won'),
  ('KRW', 0, 'South Korean Won'),
  ('KWD', 3, 'Kuwaiti Dinar'),
  ('KYD', 2, 'Cayman Islands Dollar'),
  ('KZT', 2, 'Kazakhstani Tenge'),
  ('LAK', 2, 'Lao Kip'),
  ('LBP', 2, 'Lebanese Pound'),
  ('LKR', 2, 'Sri Lankan Rupee'),
  ('LRD', 2, 'Liberian Dollar'),
  ('LSL', 2, 'Lesotho Loti'),
  ('LYD', 3, 'Libyan Dinar'),
  ('MAD', 2, 'Moroccan Dirham'),
  ('MDL', 2, 'Moldovan Leu'),
  ('MGA', 2, 'Malagasy Ariary'),
  ('MKD', 2, 'Macedonian Denar'),
  ('MMK', 2, 'Myanmar Kyat'),
  ('MNT', 2, 'Mongolian Tögrög'),
  ('MOP', 2, 'Macanese Pataca'),
  ('MRU', 2, 'Mauritanian Ouguiya'),
  ('MUR', 2, 'Mauritian Rupee'),
  ('MVR', 2, 'Maldivian Rufiyaa'),
  ('MWK', 2, 'Malawian Kwacha'),
  ('MXN', 2, 'Mexican Peso'),
  ('MYR', 2, 'Malaysian Ringgit'),
  ('MZN', 2, 'Mozambican Metical'),
  ('NAD', 2, 'Namibian Dollar'),
  ('NGN', 2, 'Nigerian Naira'),
  ('NIO', 2, 'Nicaraguan Córdoba'),
  ('NOK', 2, 'Norwegian Krone'),
  ('NPR', 2, 'Nepalese Rupee'),
  ('NZD', 2, 'New Zealand Dollar'),
  ('OMR', 3, 'Omani Rial'),
  ('PAB', 2, 'Panamanian Balboa'),
  ('PEN', 2, 'Peruvian Sol'),
  ('PGK', 2, 'Papua New Guinean Kina'),
  ('PHP', 2, 'Philippine Peso'),
  ('PKR', 2, 'Pakistani Rupee'),
  ('PLN', 2, 'Polish Złoty'),
  ('PYG', 0, 'Paraguayan Guaraní'),
  ('QAR', 2, 'Qatari Riyal'),
  ('RON', 2, 'Romanian Leu'),
  ('RSD', 2, 'Serbian Dinar'),
  ('RUB', 2, 'Russian Ruble'),
  ('RWF', 0, 'Rwandan Franc'),
  ('SAR', 2, 'Saudi Riyal'),
  ('SBD', 2, 'Solomon Islands Dollar'),
  ('SCR', 2, 'Seychellois Rupee'),
  ('SDG', 2, 'Sudanese Pound'),
  ('SEK', 2, 'Swedish Krona'),
  ('SGD', 2, 'Singapore Dollar'),
  ('SHP', 2, 'Saint Helena Pound'),
  ('SLE', 2, 'Sierra Leonean Leone'),
  ('SOS', 2, 'Somali Shilling'),
  ('SRD', 2, 'Surinamese Dollar'),
  ('SSP', 2, 'South Sudanese Pound'),
  ('STN', 2, 'São Tomé and Príncipe Dobra'),
  ('SVC', 2, 'Salvadoran Colón'),
  ('SYP', 2, 'Syrian Pound'),
  ('SZL', 2, 'Eswatini Lilangeni'),
  ('THB', 2, 'Thai Baht'),
  ('TJS', 2, 'Tajikistani Somoni'),
  ('TMT', 2, 'Turkmenistani Manat'),
  ('TND', 3, 'Tunisian Dinar'),
  ('TOP', 2, 'Tongan Paʻanga'),
  ('TRY', 2, 'Turkish Lira'),
  ('TTD', 2, 'Trinidad and Tobago Dollar'),
  ('TWD', 2, 'New Taiwan Dollar'),
  ('TZS', 2, 'Tanzanian Shilling'),
  ('UAH', 2, 'Ukrainian Hryvnia'),
  ('UGX', 0, 'Ugandan Shilling'),
  ('USD', 2, 'US Dollar'),
  ('UYU', 2, 'Uruguayan Peso'),
  ('UZS', 2, 'Uzbekistani Som'),
  ('VES', 2, 'Venezuelan Bolívar'),
  ('VND', 0, 'Vietnamese Đồng'),
  ('VUV', 0, 'Vanuatu Vatu'),
  ('WST', 2, 'Samoan Tālā'),
  ('XAF', 0, 'Central African CFA Franc'),
  ('XCD', 2, 'East Caribbean Dollar'),
  ('XCG', 2, 'Caribbean Guilder'),
  ('XOF', 0, 'West African CFA Franc'),
  ('XPF', 0, 'CFP Franc'),
  ('YER', 2, 'Yemeni Rial'),
  ('ZAR', 2, 'South African Rand'),
  ('ZMW', 2, 'Zambian Kwacha'),
  ('ZWG', 2, 'Zimbabwe Gold')
ON CONFLICT (code) DO UPDATE SET minor_units = EXCLUDED.minor_units, name = EXCLUDED.name;

-- Existing expenses keep their currency (all of the old list is included).
DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.expenses'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) ILIKE '%currency%'
  LOOP
    EXECUTE format('ALTER TABLE public.expenses DROP CONSTRAINT %I', c);
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'expenses_currency_fkey') THEN
    ALTER TABLE public.expenses
      ADD CONSTRAINT expenses_currency_fkey FOREIGN KEY (currency) REFERENCES public.currencies(code);
  END IF;
END $$;

-- Up to three decimal places (e.g. KWD). Unconstrained NUMERIC keeps each
-- amount exactly as written (1000.00 stays 1000.00, 500 yen stays 500);
-- the CHECKs cap the precision. Stored values are unchanged.
ALTER TABLE public.expenses ALTER COLUMN total_amount TYPE NUMERIC;
ALTER TABLE public.expense_shares ALTER COLUMN amount TYPE NUMERIC;
ALTER TABLE public.expense_payments ALTER COLUMN amount TYPE NUMERIC;
ALTER TABLE public.expenses DROP CONSTRAINT IF EXISTS expenses_amount_precision;
ALTER TABLE public.expenses ADD CONSTRAINT expenses_amount_precision
  CHECK (total_amount = round(total_amount, 3) AND total_amount < 1000000000000);
ALTER TABLE public.expense_shares DROP CONSTRAINT IF EXISTS expense_shares_amount_precision;
ALTER TABLE public.expense_shares ADD CONSTRAINT expense_shares_amount_precision
  CHECK (amount = round(amount, 3) AND amount < 1000000000000);
ALTER TABLE public.expense_payments DROP CONSTRAINT IF EXISTS expense_payments_amount_precision;
ALTER TABLE public.expense_payments ADD CONSTRAINT expense_payments_amount_precision
  CHECK (amount = round(amount, 3) AND amount < 1000000000000);

CREATE OR REPLACE FUNCTION app_security.currency_units(p_currency TEXT)
RETURNS INT
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT minor_units::INT FROM public.currencies WHERE code = p_currency;
$$;
REVOKE ALL ON FUNCTION app_security.currency_units(TEXT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION app_security.format_money(p_amount NUMERIC, p_currency TEXT)
RETURNS TEXT
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT p_currency || ' ' || trim(to_char(
    p_amount,
    'FM999,999,999,999,990' || CASE COALESCE(app_security.currency_units(p_currency), 2)
                                 WHEN 0 THEN '' WHEN 3 THEN '.000' ELSE '.00' END))
$$;

-- Everyone can see how much of each share is paid (verified) or waiting
-- for an admin; the payment records themselves stay private.
ALTER TABLE public.expense_shares
  ADD COLUMN IF NOT EXISTS paid_amount NUMERIC NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS pending_amount NUMERIC NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION app_security.refresh_share_paid(p_expense_id UUID, p_user_id UUID)
RETURNS VOID
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE public.expense_shares s SET
    paid_amount = COALESCE((SELECT SUM(amount) FROM public.expense_payments
                            WHERE expense_id = p_expense_id AND user_id = p_user_id AND status = 'verified'), 0),
    pending_amount = COALESCE((SELECT SUM(amount) FROM public.expense_payments
                               WHERE expense_id = p_expense_id AND user_id = p_user_id AND status = 'pending'), 0)
  WHERE s.expense_id = p_expense_id AND s.user_id = p_user_id;
$$;
REVOKE ALL ON FUNCTION app_security.refresh_share_paid(UUID, UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.trg_expense_payment_totals()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    PERFORM app_security.refresh_share_paid(OLD.expense_id, OLD.user_id);
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    PERFORM app_security.refresh_share_paid(NEW.expense_id, NEW.user_id);
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_expense_payment_totals() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS on_expense_payment_change ON public.expense_payments;
CREATE TRIGGER on_expense_payment_change
  AFTER INSERT OR UPDATE OR DELETE ON public.expense_payments
  FOR EACH ROW EXECUTE FUNCTION public.trg_expense_payment_totals();

-- Shares that are re-created when an expense is edited pick up the totals too
CREATE OR REPLACE FUNCTION public.trg_expense_share_totals()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM app_security.refresh_share_paid(NEW.expense_id, NEW.user_id);
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_expense_share_totals() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS on_expense_share_created ON public.expense_shares;
CREATE TRIGGER on_expense_share_created
  AFTER INSERT ON public.expense_shares
  FOR EACH ROW EXECUTE FUNCTION public.trg_expense_share_totals();

UPDATE public.expense_shares s SET
  paid_amount = COALESCE((SELECT SUM(amount) FROM public.expense_payments p
                          WHERE p.expense_id = s.expense_id AND p.user_id = s.user_id AND p.status = 'verified'), 0),
  pending_amount = COALESCE((SELECT SUM(amount) FROM public.expense_payments p
                             WHERE p.expense_id = s.expense_id AND p.user_id = s.user_id AND p.status = 'pending'), 0);

-- Splitting in the currency's own smallest unit (cents, fils, or whole yen)
DROP FUNCTION IF EXISTS app_security.compute_expense_shares(UUID, NUMERIC, TEXT, JSONB);
CREATE OR REPLACE FUNCTION app_security.compute_expense_shares(
  p_apartment_id UUID,
  p_total NUMERIC,
  p_method TEXT,
  p_shares JSONB,
  p_units INT
)
RETURNS TABLE (user_id UUID, amount NUMERIC, percentage NUMERIC)
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count INT;
  v_scale BIGINT := power(10, p_units)::BIGINT;
  v_minor BIGINT := (p_total * power(10, p_units))::BIGINT;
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
    RETURN QUERY
    SELECT r.user_id,
           round(((v_minor / v_count) + CASE WHEN r.ord <= (v_minor % v_count) THEN 1 ELSE 0 END)::NUMERIC / v_scale, p_units),
           NULL::NUMERIC
    FROM _exp_req r ORDER BY r.ord;

  ELSIF p_method = 'custom' THEN
    IF EXISTS (SELECT 1 FROM _exp_req r
               WHERE r.amount IS NULL OR r.amount < 0 OR r.amount <> round(r.amount, p_units)) THEN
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
    RETURN QUERY
    WITH raw AS (
      SELECT r.ord, r.user_id, r.percentage,
             floor(v_minor * r.percentage / 100)::BIGINT AS base,
             (v_minor * r.percentage / 100) - floor(v_minor * r.percentage / 100) AS frac
      FROM _exp_req r
    ), ranked AS (
      SELECT raw.*, row_number() OVER (ORDER BY frac DESC, ord) AS rk,
             v_minor - SUM(base) OVER () AS leftover
      FROM raw
    )
    SELECT ranked.user_id,
           round((base + CASE WHEN rk <= leftover THEN 1 ELSE 0 END)::NUMERIC / v_scale, p_units),
           ranked.percentage
    FROM ranked ORDER BY ord;
  ELSE
    RAISE EXCEPTION 'expense_invalid_split';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION app_security.compute_expense_shares(UUID, NUMERIC, TEXT, JSONB, INT) FROM PUBLIC, anon, authenticated;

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
  v_units INT := app_security.currency_units(p_currency);
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF v_units IS NULL THEN RAISE EXCEPTION 'expense_invalid_currency'; END IF;
  IF p_total_amount IS NULL OR p_total_amount <= 0 OR p_total_amount <> round(p_total_amount, v_units)
     OR p_total_amount > 999999999999 THEN
    RAISE EXCEPTION 'expense_invalid_amount';
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _exp_new (user_id UUID, amount NUMERIC, percentage NUMERIC) ON COMMIT DROP;
  TRUNCATE _exp_new;
  INSERT INTO _exp_new
  SELECT * FROM app_security.compute_expense_shares(p_apartment_id, p_total_amount, p_split_method, p_shares, v_units);

  IF p_expense_id IS NOT NULL THEN
    SELECT * INTO v_old FROM public.expenses
    WHERE id = p_expense_id AND apartment_id = p_apartment_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'expense_not_found'; END IF;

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
  WHEN check_violation OR foreign_key_violation THEN RAISE EXCEPTION 'expense_invalid_details';
END;
$$;
REVOKE ALL ON FUNCTION public.save_expense(UUID, TEXT, NUMERIC, TEXT, JSONB, UUID, TEXT, TEXT, TEXT, DATE, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_expense(UUID, TEXT, NUMERIC, TEXT, JSONB, UUID, TEXT, TEXT, TEXT, DATE, TEXT) TO authenticated;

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

  IF p_amount IS NULL OR p_amount <= 0
     OR p_amount <> round(p_amount, COALESCE(app_security.currency_units(v_exp.currency), 2)) THEN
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

-- ------------------------------------------------------------
-- 7. Realtime
-- ------------------------------------------------------------
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['apartment_members', 'chat_receipts', 'chat_message_hidden',
                           'polls', 'poll_options', 'poll_votes', 'apartment_activity'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
                   WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END $$;
