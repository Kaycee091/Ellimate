-- ============================================================
-- ElliMate migration 012: member permissions.
--
-- Admins choose, per apartment, what ordinary members may do:
--   manage_roles     make other members admins / regular members
--                    (only the main admin can switch this on or off)
--   create_polls     create polls (and edit / close / delete their own)
--   create_expenses  create shared expenses (and edit / delete their own)
--   manage_chores    create and assign chores (and edit / delete their own)
--   post_updates     post apartment updates (and edit / delete their own)
--   start_calls      start or schedule voice and video meetings
--
-- Defaults keep today's behaviour: only admins do the first five,
-- everyone may start meetings. Turning a permission off stops new actions
-- at once and deletes nothing. Admins keep every power they had; the main
-- admin cannot be demoted, removed or replaced by anyone else.
--
-- Every check is in the database (RLS policies and the existing
-- functions), so a modified app or a direct API call gains nothing.
-- The existing functions are patched in place: each patch checks that the
-- expected code is there exactly once and stops the migration otherwise.
-- Safe to run more than once. No data is deleted. Runs as one
-- transaction: if any check fails, nothing is changed.
-- ============================================================

BEGIN;

-- ------------------------------------------------------------
-- 1. SETTINGS TABLE
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.apartment_member_permissions (
  apartment_id UUID PRIMARY KEY REFERENCES public.apartments(id) ON DELETE CASCADE,
  manage_roles BOOLEAN NOT NULL DEFAULT FALSE,
  create_polls BOOLEAN NOT NULL DEFAULT FALSE,
  create_expenses BOOLEAN NOT NULL DEFAULT FALSE,
  manage_chores BOOLEAN NOT NULL DEFAULT FALSE,
  post_updates BOOLEAN NOT NULL DEFAULT FALSE,
  start_calls BOOLEAN NOT NULL DEFAULT TRUE,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL
);

INSERT INTO public.apartment_member_permissions (apartment_id)
SELECT id FROM public.apartments
ON CONFLICT (apartment_id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.trg_apartment_default_permissions()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.apartment_member_permissions (apartment_id)
  VALUES (NEW.id) ON CONFLICT (apartment_id) DO NOTHING;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_apartment_default_permissions() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS on_apartment_created_permissions ON public.apartments;
CREATE TRIGGER on_apartment_created_permissions
  AFTER INSERT ON public.apartments
  FOR EACH ROW EXECUTE FUNCTION public.trg_apartment_default_permissions();

ALTER TABLE public.apartment_member_permissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members see their apartment's member permissions"
  ON public.apartment_member_permissions;
CREATE POLICY "Members see their apartment's member permissions"
  ON public.apartment_member_permissions FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id));

-- Changed only through set_member_permissions().
REVOKE ALL ON public.apartment_member_permissions FROM anon, authenticated;
GRANT SELECT ON public.apartment_member_permissions TO authenticated;

-- ------------------------------------------------------------
-- 2. CHECKS
-- ------------------------------------------------------------
-- Is this permission switched on for ordinary members? (No row: defaults.)
CREATE OR REPLACE FUNCTION app_security.member_permission(p_apartment_id UUID, p_permission TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(
    (SELECT CASE p_permission
              WHEN 'manage_roles'    THEN p.manage_roles
              WHEN 'create_polls'    THEN p.create_polls
              WHEN 'create_expenses' THEN p.create_expenses
              WHEN 'manage_chores'   THEN p.manage_chores
              WHEN 'post_updates'    THEN p.post_updates
              WHEN 'start_calls'     THEN p.start_calls
              ELSE FALSE
            END
     FROM public.apartment_member_permissions p
     WHERE p.apartment_id = p_apartment_id),
    p_permission = 'start_calls');
$$;

-- May the caller do this in the apartment? Admins always; members when
-- the permission is on.
CREATE OR REPLACE FUNCTION app_security.member_may(p_apartment_id UUID, p_permission TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT app_security.is_apartment_admin(p_apartment_id)
      OR (app_security.is_apartment_member(p_apartment_id)
          AND app_security.member_permission(p_apartment_id, p_permission));
$$;

-- May the caller change an existing item? Admins always; members only
-- their own items, and only while the permission is on.
CREATE OR REPLACE FUNCTION app_security.may_change(
  p_apartment_id UUID, p_permission TEXT, p_created_by UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT app_security.is_apartment_admin(p_apartment_id)
      OR (p_created_by IS NOT NULL
          AND p_created_by = (SELECT auth.uid())
          AND app_security.member_may(p_apartment_id, p_permission));
$$;

REVOKE ALL ON FUNCTION app_security.member_permission(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app_security.member_may(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app_security.may_change(UUID, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.member_permission(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION app_security.member_may(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION app_security.may_change(UUID, TEXT, UUID) TO authenticated, service_role;

-- ------------------------------------------------------------
-- 3. CHANGING THE SETTINGS (admins; manage_roles: main admin only)
-- ------------------------------------------------------------
DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.apartment_activity'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) LIKE '%action%'
  LOOP
    EXECUTE format('ALTER TABLE public.apartment_activity DROP CONSTRAINT %I', r.conname);
  END LOOP;
END $$;
ALTER TABLE public.apartment_activity ADD CONSTRAINT apartment_activity_action_check
  CHECK (action IN (
    'member_joined', 'member_left', 'member_removed',
    'admin_promoted', 'admin_demoted', 'ownership_transferred',
    'invite_regenerated', 'invite_revoked', 'invite_sharing_changed',
    'message_deleted_by_admin', 'attachment_deleted_by_admin',
    'member_permissions_changed'));

CREATE OR REPLACE FUNCTION public.set_member_permissions(p_apartment_id UUID, p_changes JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_old public.apartment_member_permissions;
  v_new public.apartment_member_permissions;
  v_changed JSONB := '{}'::JSONB;
  v_key TEXT;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_changes IS NULL OR jsonb_typeof(p_changes) <> 'object'
     OR EXISTS (SELECT 1 FROM jsonb_each(p_changes) e
                WHERE e.key NOT IN ('manage_roles', 'create_polls', 'create_expenses',
                                    'manage_chores', 'post_updates', 'start_calls')
                   OR jsonb_typeof(e.value) <> 'boolean') THEN
    RAISE EXCEPTION 'invalid_permissions';
  END IF;

  INSERT INTO public.apartment_member_permissions (apartment_id)
  VALUES (p_apartment_id) ON CONFLICT (apartment_id) DO NOTHING;
  SELECT * INTO v_old FROM public.apartment_member_permissions
  WHERE apartment_id = p_apartment_id FOR UPDATE;

  -- Role management is the main admin's: only they may hand it to members.
  IF p_changes ? 'manage_roles'
     AND (p_changes ->> 'manage_roles')::BOOLEAN IS DISTINCT FROM v_old.manage_roles
     AND NOT app_security.is_apartment_owner(p_apartment_id) THEN
    RAISE EXCEPTION 'only_owner';
  END IF;

  UPDATE public.apartment_member_permissions SET
    manage_roles    = COALESCE((p_changes ->> 'manage_roles')::BOOLEAN, manage_roles),
    create_polls    = COALESCE((p_changes ->> 'create_polls')::BOOLEAN, create_polls),
    create_expenses = COALESCE((p_changes ->> 'create_expenses')::BOOLEAN, create_expenses),
    manage_chores   = COALESCE((p_changes ->> 'manage_chores')::BOOLEAN, manage_chores),
    post_updates    = COALESCE((p_changes ->> 'post_updates')::BOOLEAN, post_updates),
    start_calls     = COALESCE((p_changes ->> 'start_calls')::BOOLEAN, start_calls),
    updated_at = NOW(),
    updated_by = v_caller
  WHERE apartment_id = p_apartment_id
  RETURNING * INTO v_new;

  FOR v_key IN SELECT jsonb_object_keys(p_changes) LOOP
    IF (to_jsonb(v_old) -> v_key) IS DISTINCT FROM (to_jsonb(v_new) -> v_key) THEN
      v_changed := v_changed || jsonb_build_object(v_key, to_jsonb(v_new) -> v_key);
    END IF;
  END LOOP;
  IF v_changed <> '{}'::JSONB THEN
    PERFORM app_security.log_activity(p_apartment_id, 'member_permissions_changed', NULL, v_changed);
  END IF;

  RETURN to_jsonb(v_new) - 'updated_by';
END;
$$;
REVOKE ALL ON FUNCTION public.set_member_permissions(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_member_permissions(UUID, JSONB) TO authenticated;

-- ------------------------------------------------------------
-- 4. ENFORCEMENT IN THE EXISTING FUNCTIONS
-- ------------------------------------------------------------
-- Replaces exactly one match of a regular expression in a function's
-- definition. Already patched (the new text is present): nothing to do.
CREATE OR REPLACE FUNCTION pg_temp.ellimate_patch(p_fn TEXT, p_pattern TEXT, p_new TEXT, p_marker TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
  v_def TEXT := pg_get_functiondef(p_fn::regproc::oid);
  v_n INT;
BEGIN
  IF position(p_marker IN v_def) > 0 THEN RETURN; END IF;
  SELECT COUNT(*) INTO v_n FROM regexp_matches(v_def, p_pattern, 'g');
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'migration 012: % has % matches for its permission check (expected 1); nothing was changed', p_fn, v_n;
  END IF;
  EXECUTE regexp_replace(v_def, p_pattern, p_new);
END;
$$;

-- Polls: create when allowed; edit / open / close / delete own while allowed.
SELECT pg_temp.ellimate_patch('public.save_poll',
  $p$IF NOT app_security\.is_apartment_admin\(p_apartment_id\) THEN RAISE EXCEPTION 'unauthorized'; END IF;$p$,
  $n$IF NOT (CASE WHEN p_poll_id IS NULL THEN app_security.member_may(p_apartment_id, 'create_polls') ELSE app_security.may_change(p_apartment_id, 'create_polls', (SELECT created_by FROM public.polls WHERE id = p_poll_id AND apartment_id = p_apartment_id)) END) THEN RAISE EXCEPTION 'unauthorized'; END IF;$n$,
  'member_may(p_apartment_id, ''create_polls'')');

SELECT pg_temp.ellimate_patch('public.set_poll_status',
  $p$IF NOT app_security\.is_apartment_admin\(v_poll\.apartment_id\) THEN RAISE EXCEPTION 'unauthorized'; END IF;$p$,
  $n$IF NOT app_security.may_change(v_poll.apartment_id, 'create_polls', v_poll.created_by) THEN RAISE EXCEPTION 'unauthorized'; END IF;$n$,
  'may_change(v_poll.apartment_id');

SELECT pg_temp.ellimate_patch('public.delete_poll',
  $p$IF NOT app_security\.is_apartment_admin\(v_poll\.apartment_id\) THEN RAISE EXCEPTION 'unauthorized'; END IF;$p$,
  $n$IF NOT app_security.may_change(v_poll.apartment_id, 'create_polls', v_poll.created_by) THEN RAISE EXCEPTION 'unauthorized'; END IF;$n$,
  'may_change(v_poll.apartment_id');

-- A member who drafted a poll can open their own draft.
SELECT pg_temp.ellimate_patch('public.get_poll_results',
  $p$\(v_poll\.status = 'draft' AND NOT v_admin\)$p$,
  $n$(v_poll.status = 'draft' AND NOT v_admin AND v_poll.created_by IS DISTINCT FROM v_caller)$n$,
  'v_poll.created_by IS DISTINCT FROM v_caller');

-- Expenses: create when allowed; edit / delete own while allowed.
-- Verifying payments stays with admins.
SELECT pg_temp.ellimate_patch('public.save_expense',
  $p$IF NOT app_security\.is_apartment_admin\(p_apartment_id\) THEN RAISE EXCEPTION 'unauthorized'; END IF;$p$,
  $n$IF NOT (CASE WHEN p_expense_id IS NULL THEN app_security.member_may(p_apartment_id, 'create_expenses') ELSE app_security.may_change(p_apartment_id, 'create_expenses', (SELECT created_by FROM public.expenses WHERE id = p_expense_id AND apartment_id = p_apartment_id)) END) THEN RAISE EXCEPTION 'unauthorized'; END IF;$n$,
  'member_may(p_apartment_id, ''create_expenses'')');

SELECT pg_temp.ellimate_patch('public.delete_expense',
  $p$IF NOT app_security\.is_apartment_admin\(v_exp\.apartment_id\) THEN RAISE EXCEPTION 'unauthorized'; END IF;$p$,
  $n$IF NOT app_security.may_change(v_exp.apartment_id, 'create_expenses', v_exp.created_by) THEN RAISE EXCEPTION 'unauthorized'; END IF;$n$,
  'may_change(v_exp.apartment_id');

-- Chores: create and assign when allowed; edit own while allowed.
SELECT pg_temp.ellimate_patch('public.save_chore',
  $p$IF NOT app_security\.is_apartment_admin\(p_apartment_id\) THEN$p$,
  $n$IF NOT (CASE WHEN p_chore_id IS NULL THEN app_security.member_may(p_apartment_id, 'manage_chores') ELSE app_security.may_change(p_apartment_id, 'manage_chores', (SELECT created_by FROM public.chores WHERE id = p_chore_id AND apartment_id = p_apartment_id)) END) THEN$n$,
  'member_may(p_apartment_id, ''manage_chores'')');

-- Meetings: starting or scheduling one needs start_calls (joining does not).
SELECT pg_temp.ellimate_patch('public.create_meeting',
  $p$IF NOT app_security\.is_apartment_member\(p_apartment_id\) THEN RAISE EXCEPTION 'unauthorized'; END IF;$p$,
  $n$IF NOT app_security.is_apartment_member(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF NOT app_security.member_may(p_apartment_id, 'start_calls') THEN RAISE EXCEPTION 'calls_not_allowed'; END IF;$n$,
  'calls_not_allowed');

SELECT pg_temp.ellimate_patch('public.start_meeting',
  $p$IF v_meeting\.host_id IS DISTINCT FROM v_caller THEN RAISE EXCEPTION 'unauthorized'; END IF;$p$,
  $n$IF v_meeting.host_id IS DISTINCT FROM v_caller THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF NOT app_security.member_may(v_meeting.apartment_id, 'start_calls') THEN RAISE EXCEPTION 'calls_not_allowed'; END IF;$n$,
  'calls_not_allowed');

-- Roles: the main admin always; others (members or admins) only when
-- manage_roles is on, never for themselves. The main admin's own role and
-- ownership stay protected by the existing checks (cannot_change_owner_role,
-- transfer_apartment_ownership is main-admin only).
SELECT pg_temp.ellimate_patch('public.set_member_role',
  $p$IF NOT app_security\.is_apartment_owner\(p_apartment_id\) THEN\s+RAISE EXCEPTION 'only_owner';\s+END IF;$p$,
  $n$IF NOT (app_security.is_apartment_owner(p_apartment_id)
          OR (app_security.is_apartment_member(p_apartment_id)
              AND app_security.member_permission(p_apartment_id, 'manage_roles')
              AND p_user_id IS DISTINCT FROM (SELECT auth.uid()))) THEN
    RAISE EXCEPTION 'only_owner';
  END IF;$n$,
  'member_permission(p_apartment_id, ''manage_roles'')');

SELECT pg_temp.ellimate_patch('public.set_member_role',
  $p$'The main admin made you an admin of '$p$,
  $n$'You were made an admin of '$n$,
  'You were made an admin of ');

DROP FUNCTION pg_temp.ellimate_patch(TEXT, TEXT, TEXT, TEXT);

-- ------------------------------------------------------------
-- 5. ENFORCEMENT IN TABLE POLICIES
-- ------------------------------------------------------------
-- Apartment updates
DROP POLICY IF EXISTS "Admins can create updates" ON public.apartment_updates;
DROP POLICY IF EXISTS "Allowed members can create updates" ON public.apartment_updates;
CREATE POLICY "Allowed members can create updates"
  ON public.apartment_updates FOR INSERT TO authenticated
  WITH CHECK (
    created_by = (SELECT auth.uid())
    AND app_security.member_may(apartment_id, 'post_updates')
  );

DROP POLICY IF EXISTS "Admins can update announcements" ON public.apartment_updates;
DROP POLICY IF EXISTS "Admins or allowed authors can edit updates" ON public.apartment_updates;
CREATE POLICY "Admins or allowed authors can edit updates"
  ON public.apartment_updates FOR UPDATE TO authenticated
  USING (app_security.may_change(apartment_id, 'post_updates', created_by))
  WITH CHECK (
    app_security.may_change(apartment_id, 'post_updates', created_by)
    AND (created_by = (SELECT auth.uid()) OR app_security.is_apartment_admin(apartment_id))
  );

DROP POLICY IF EXISTS "Admins can delete updates" ON public.apartment_updates;
DROP POLICY IF EXISTS "Admins or allowed authors can delete updates" ON public.apartment_updates;
CREATE POLICY "Admins or allowed authors can delete updates"
  ON public.apartment_updates FOR DELETE TO authenticated
  USING (app_security.may_change(apartment_id, 'post_updates', created_by));

-- The author of an update cannot be swapped by an edit.
CREATE OR REPLACE FUNCTION public.trg_keep_update_author()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.created_by := OLD.created_by;
  NEW.apartment_id := OLD.apartment_id;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS keep_update_author ON public.apartment_updates;
CREATE TRIGGER keep_update_author
  BEFORE UPDATE ON public.apartment_updates
  FOR EACH ROW EXECUTE FUNCTION public.trg_keep_update_author();

-- Chores (direct writes; save_chore is checked above)
DROP POLICY IF EXISTS "Admins can create chores" ON public.chores;
DROP POLICY IF EXISTS "Allowed members can create chores" ON public.chores;
CREATE POLICY "Allowed members can create chores"
  ON public.chores FOR INSERT TO authenticated
  WITH CHECK (
    app_security.is_apartment_admin(apartment_id)
    OR (created_by = (SELECT auth.uid())
        AND app_security.member_may(apartment_id, 'manage_chores'))
  );

DROP POLICY IF EXISTS "Admins can edit chores" ON public.chores;
DROP POLICY IF EXISTS "Admins or allowed creators can edit chores" ON public.chores;
CREATE POLICY "Admins or allowed creators can edit chores"
  ON public.chores FOR UPDATE TO authenticated
  USING (app_security.may_change(apartment_id, 'manage_chores', created_by))
  WITH CHECK (app_security.may_change(apartment_id, 'manage_chores', created_by));

DROP POLICY IF EXISTS "Admins can delete chores" ON public.chores;
DROP POLICY IF EXISTS "Admins or allowed creators can delete chores" ON public.chores;
CREATE POLICY "Admins or allowed creators can delete chores"
  ON public.chores FOR DELETE TO authenticated
  USING (app_security.may_change(apartment_id, 'manage_chores', created_by));

DROP POLICY IF EXISTS "Admins can add chore categories" ON public.chore_categories;
DROP POLICY IF EXISTS "Allowed members can add chore categories" ON public.chore_categories;
CREATE POLICY "Allowed members can add chore categories"
  ON public.chore_categories FOR INSERT TO authenticated
  WITH CHECK (app_security.member_may(apartment_id, 'manage_chores')
              AND created_by = (SELECT auth.uid()));

-- Polls: custom categories, and drafts visible to their creator too
DROP POLICY IF EXISTS "Admins add poll categories" ON public.poll_categories;
DROP POLICY IF EXISTS "Allowed members add poll categories" ON public.poll_categories;
CREATE POLICY "Allowed members add poll categories"
  ON public.poll_categories FOR INSERT TO authenticated
  WITH CHECK (app_security.member_may(apartment_id, 'create_polls')
              AND created_by = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Members view polls" ON public.polls;
CREATE POLICY "Members view polls"
  ON public.polls FOR SELECT TO authenticated
  USING (
    app_security.is_apartment_member(apartment_id)
    AND created_at >= app_security.member_since(apartment_id)
    AND (status <> 'draft'
         OR app_security.is_apartment_admin(apartment_id)
         OR created_by = (SELECT auth.uid()))
  );

-- ------------------------------------------------------------
-- 6. REALTIME (the app updates as soon as an admin changes a setting)
-- ------------------------------------------------------------
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables
                     WHERE pubname = 'supabase_realtime'
                       AND schemaname = 'public'
                       AND tablename = 'apartment_member_permissions') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.apartment_member_permissions;
  END IF;
END $$;

COMMIT;
