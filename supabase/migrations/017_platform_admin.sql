-- 017: Platform administration (web admin dashboard).
--
-- A platform-wide Super Admin role, separate from apartment admins, plus
-- account suspension and an audit log. Nothing here changes existing data
-- or what members can see.
--
--   platform schema (never exposed through the API; no grants to anon,
--   authenticated or service_role):
--     platform.admins          who is a Super Admin (granted only by the
--                              project owner in the SQL editor)
--     platform.account_status  active / suspended, with the reason
--     platform.audit_log       append-only record of admin actions
--
--   public.admin_* functions: what the dashboard calls. Each one checks,
--   on the server, that the caller is a Super Admin (never trusting the
--   browser) and returns only what the dashboard shows: no passwords,
--   tokens, messages, voice notes, expenses or files.
--
--   Suspension is enforced on the server, immediately:
--     1. every REST / RPC request of a suspended account is refused
--        (PostgREST pre-request check),
--     2. a RESTRICTIVE row-level-security policy on every public table and
--        on storage.objects hides everything from a suspended account
--        (this also covers Realtime and file downloads),
--     3. their Auth sessions are revoked and sign-in is blocked
--        (auth.users.banned_until), their devices stop receiving pushes,
--     4. they cannot join calls (can_join_meeting).
--
-- Bootstrap (see admin-web/README.md): in the Supabase SQL editor, as the
-- project owner:   select platform.grant_super_admin('you@example.com');
-- There is no API endpoint that grants Super Admin.
--
-- Safe to run again.

-- ---------------------------------------------------------------------
-- 1. Tables
-- ---------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS platform;
REVOKE ALL ON SCHEMA platform FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE IF NOT EXISTS platform.admins (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role TEXT NOT NULL DEFAULT 'super_admin' CHECK (role = 'super_admin'),
  granted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  granted_by TEXT NOT NULL DEFAULT current_user,
  note TEXT
);

CREATE TABLE IF NOT EXISTS platform.account_status (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  status TEXT NOT NULL CHECK (status IN ('active', 'suspended')),
  reason TEXT,
  changed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  changed_by UUID
);
CREATE INDEX IF NOT EXISTS account_status_suspended_idx
  ON platform.account_status(user_id) WHERE status = 'suspended';

CREATE TABLE IF NOT EXISTS platform.audit_log (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  actor_id UUID,
  actor_label TEXT,
  action TEXT NOT NULL,
  target_user_id UUID,
  target_apartment_id UUID,
  details JSONB NOT NULL DEFAULT '{}'::JSONB
);
CREATE INDEX IF NOT EXISTS audit_log_created_idx ON platform.audit_log(created_at DESC);
CREATE INDEX IF NOT EXISTS audit_log_target_idx ON platform.audit_log(target_user_id, created_at DESC);

ALTER TABLE platform.admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.account_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA platform FROM PUBLIC, anon, authenticated, service_role;

-- The audit log is append-only.
CREATE OR REPLACE FUNCTION platform.audit_log_is_append_only()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  RAISE EXCEPTION 'audit_log_is_append_only';
END;
$$;
DROP TRIGGER IF EXISTS audit_log_no_change ON platform.audit_log;
CREATE TRIGGER audit_log_no_change BEFORE UPDATE OR DELETE ON platform.audit_log
  FOR EACH ROW EXECUTE FUNCTION platform.audit_log_is_append_only();
DROP TRIGGER IF EXISTS audit_log_no_truncate ON platform.audit_log;
CREATE TRIGGER audit_log_no_truncate BEFORE TRUNCATE ON platform.audit_log
  FOR EACH STATEMENT EXECUTE FUNCTION platform.audit_log_is_append_only();

CREATE INDEX IF NOT EXISTS apartments_created_at_idx ON public.apartments(created_at DESC);

-- ---------------------------------------------------------------------
-- 2. Checks
-- ---------------------------------------------------------------------
-- Is the signed-in user a Super Admin (and not suspended)?
CREATE OR REPLACE FUNCTION app_security.is_platform_admin()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM platform.admins a
    WHERE a.user_id = (SELECT auth.uid())
      AND NOT EXISTS (SELECT 1 FROM platform.account_status s
                      WHERE s.user_id = a.user_id AND s.status = 'suspended'));
$$;
REVOKE ALL ON FUNCTION app_security.is_platform_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app_security.is_platform_admin() TO anon, authenticated;

-- Is the signed-in user suspended?
CREATE OR REPLACE FUNCTION app_security.is_suspended()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM platform.account_status
                 WHERE user_id = (SELECT auth.uid()) AND status = 'suspended');
$$;
REVOKE ALL ON FUNCTION app_security.is_suspended() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app_security.is_suspended() TO anon, authenticated, service_role;

-- Is this user suspended? (server-side use only)
CREATE OR REPLACE FUNCTION app_security.user_is_suspended(p_user_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM platform.account_status
                 WHERE user_id = p_user_id AND status = 'suspended');
$$;
REVOKE ALL ON FUNCTION app_security.user_is_suspended(UUID) FROM PUBLIC, anon, authenticated;

-- Every admin_* function starts with this.
CREATE OR REPLACE FUNCTION app_security.require_platform_admin()
RETURNS UUID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_uid UUID := (SELECT auth.uid());
BEGIN
  IF v_uid IS NULL OR NOT app_security.is_platform_admin() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;
  RETURN v_uid;
END;
$$;
REVOKE ALL ON FUNCTION app_security.require_platform_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.require_platform_admin() TO authenticated;

-- ---------------------------------------------------------------------
-- 3. Suspension enforcement
-- ---------------------------------------------------------------------
-- 3a. Every API request (tables and RPCs) of a suspended account.
CREATE OR REPLACE FUNCTION app_security.reject_suspended_request()
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF app_security.is_suspended() THEN
    RAISE EXCEPTION 'account_suspended' USING ERRCODE = '42501',
      HINT = 'This ElliMate account has been suspended.';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION app_security.reject_suspended_request() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app_security.reject_suspended_request() TO anon, authenticated, service_role;
ALTER ROLE authenticator SET pgrst.db_pre_request = 'app_security.reject_suspended_request';
NOTIFY pgrst, 'reload config';

-- 3b. Row-level security: a suspended account sees and changes nothing
-- (tables, Realtime, Storage). RESTRICTIVE: combined with AND, so it can
-- only remove access, never add any.
DO $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND c.relrowsecurity
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',
                   'Suspended accounts have no access', r.relname);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I AS RESTRICTIVE FOR ALL TO authenticated '
      'USING (NOT (SELECT app_security.is_suspended())) '
      'WITH CHECK (NOT (SELECT app_security.is_suspended()))',
      'Suspended accounts have no access', r.relname);
  END LOOP;
END;
$$;

DROP POLICY IF EXISTS "Suspended accounts have no file access" ON storage.objects;
CREATE POLICY "Suspended accounts have no file access" ON storage.objects
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT app_security.is_suspended()))
  WITH CHECK (NOT (SELECT app_security.is_suspended()));

-- 3c. Calls: the meeting-token function joins with the service role, so the
-- check is in the join rule itself. Otherwise unchanged from 011.
CREATE OR REPLACE FUNCTION app_security.can_join_meeting(p_meeting_id UUID, p_user_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.meetings m
    JOIN public.apartment_members am
      ON am.apartment_id = m.apartment_id AND am.user_id = p_user_id
    WHERE m.id = p_meeting_id
      AND (m.audience = 'all' OR m.host_id = p_user_id
           OR EXISTS (SELECT 1 FROM public.meeting_invitees i
                      WHERE i.meeting_id = m.id AND i.user_id = p_user_id))
  ) AND NOT app_security.user_is_suspended(p_user_id);
$$;

-- ---------------------------------------------------------------------
-- 4. Bootstrap (SQL editor only; not callable through the API)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION platform.grant_super_admin(p_email TEXT, p_note TEXT DEFAULT NULL)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID;
BEGIN
  SELECT id INTO v_user FROM auth.users
  WHERE lower(email) = lower(trim(p_email)) AND deleted_at IS NULL;
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'No ElliMate account with that email. Sign up in the app first.';
  END IF;
  INSERT INTO platform.admins (user_id, note) VALUES (v_user, p_note)
  ON CONFLICT (user_id) DO NOTHING;
  IF FOUND THEN
    INSERT INTO platform.audit_log (actor_label, action, target_user_id, details)
    VALUES ('database:' || session_user, 'super_admin_granted', v_user,
            jsonb_build_object('note', p_note));
  END IF;
  RETURN 'Super Admin: ' || p_email;
END;
$$;

CREATE OR REPLACE FUNCTION platform.revoke_super_admin(p_email TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID;
BEGIN
  SELECT id INTO v_user FROM auth.users WHERE lower(email) = lower(trim(p_email));
  DELETE FROM platform.admins WHERE user_id = v_user;
  IF FOUND THEN
    INSERT INTO platform.audit_log (actor_label, action, target_user_id)
    VALUES ('database:' || session_user, 'super_admin_revoked', v_user);
  END IF;
  RETURN 'No longer Super Admin: ' || p_email;
END;
$$;
REVOKE ALL ON FUNCTION platform.grant_super_admin(TEXT, TEXT) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION platform.revoke_super_admin(TEXT) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION platform.audit_log_is_append_only() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- 5. Dashboard functions
-- ---------------------------------------------------------------------
-- Role label of a membership.
CREATE OR REPLACE FUNCTION app_security.platform_role_label(p_owner UUID, p_user UUID, p_role TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_owner = p_user THEN 'main_admin'
              WHEN p_role = 'admin' THEN 'admin' ELSE 'member' END;
$$;

-- Who am I? (any signed-in user; reveals nothing about others)
CREATE OR REPLACE FUNCTION public.admin_whoami()
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_uid UUID := (SELECT auth.uid());
BEGIN
  IF v_uid IS NULL OR NOT app_security.is_platform_admin() THEN
    RETURN jsonb_build_object('is_platform_admin', false);
  END IF;
  RETURN (SELECT jsonb_build_object(
    'is_platform_admin', true, 'user_id', u.id, 'email', u.email,
    'name', p.name, 'avatar_url', p.avatar_url)
    FROM auth.users u LEFT JOIN public.profiles p ON p.id = u.id WHERE u.id = v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_overview()
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM app_security.require_platform_admin();
  RETURN (
    WITH u AS (SELECT id, created_at FROM auth.users WHERE deleted_at IS NULL)
    SELECT jsonb_build_object(
      'users_total', (SELECT count(*) FROM u),
      'users_new_today', (SELECT count(*) FROM u WHERE created_at >= date_trunc('day', NOW())),
      'users_new_7d', (SELECT count(*) FROM u WHERE created_at >= NOW() - INTERVAL '7 days'),
      'users_new_30d', (SELECT count(*) FROM u WHERE created_at >= NOW() - INTERVAL '30 days'),
      'users_without_apartment', (SELECT count(*) FROM u
          WHERE NOT EXISTS (SELECT 1 FROM public.apartment_members m WHERE m.user_id = u.id)),
      'users_suspended', (SELECT count(*) FROM platform.account_status s JOIN u ON u.id = s.user_id
                          WHERE s.status = 'suspended'),
      'apartments_total', (SELECT count(*) FROM public.apartments),
      'apartments_new_30d', (SELECT count(*) FROM public.apartments
                             WHERE created_at >= NOW() - INTERVAL '30 days'),
      'memberships_total', (SELECT count(*) FROM public.apartment_members),
      'super_admins', (SELECT count(*) FROM platform.admins),
      'generated_at', NOW()));
END;
$$;

-- New users and apartments per day, with running totals.
CREATE OR REPLACE FUNCTION public.admin_growth(p_days INT DEFAULT 90)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_days INT := LEAST(GREATEST(COALESCE(p_days, 90), 7), 365);
  v_start DATE := (NOW() AT TIME ZONE 'UTC')::DATE - (v_days - 1);
BEGIN
  PERFORM app_security.require_platform_admin();
  RETURN COALESCE((
    WITH days AS (SELECT generate_series(v_start, (NOW() AT TIME ZONE 'UTC')::DATE, '1 day')::DATE d),
    nu AS (SELECT (created_at AT TIME ZONE 'UTC')::DATE d, count(*) n FROM auth.users
           WHERE deleted_at IS NULL AND created_at >= v_start GROUP BY 1),
    na AS (SELECT (created_at AT TIME ZONE 'UTC')::DATE d, count(*) n FROM public.apartments
           WHERE created_at >= v_start GROUP BY 1),
    base AS (SELECT
      (SELECT count(*) FROM auth.users WHERE deleted_at IS NULL AND created_at < v_start) u0,
      (SELECT count(*) FROM public.apartments WHERE created_at < v_start) a0),
    s AS (
      SELECT days.d, COALESCE(nu.n, 0) new_users, COALESCE(na.n, 0) new_apartments,
             base.u0 + sum(COALESCE(nu.n, 0)) OVER (ORDER BY days.d) users_total,
             base.a0 + sum(COALESCE(na.n, 0)) OVER (ORDER BY days.d) apartments_total
      FROM days CROSS JOIN base
      LEFT JOIN nu ON nu.d = days.d LEFT JOIN na ON na.d = days.d)
    SELECT jsonb_agg(jsonb_build_object('day', d, 'new_users', new_users,
             'new_apartments', new_apartments, 'users_total', users_total,
             'apartments_total', apartments_total) ORDER BY d)
    FROM s), '[]'::JSONB);
END;
$$;

-- Escapes LIKE wildcards in a search term.
CREATE OR REPLACE FUNCTION app_security.like_pattern(p_term TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT '%' || replace(replace(replace(trim(p_term), '\', '\\'), '%', '\%'), '_', '\_') || '%';
$$;

CREATE OR REPLACE FUNCTION public.admin_list_users(
  p_search TEXT DEFAULT NULL,
  p_apartment_id UUID DEFAULT NULL,
  p_status TEXT DEFAULT NULL,
  p_registered_from TIMESTAMPTZ DEFAULT NULL,
  p_registered_to TIMESTAMPTZ DEFAULT NULL,
  p_without_apartment BOOLEAN DEFAULT FALSE,
  p_limit INT DEFAULT 25,
  p_offset INT DEFAULT 0
)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 25), 1), 100);
  v_offset INT := GREATEST(COALESCE(p_offset, 0), 0);
  v_like TEXT := CASE WHEN COALESCE(trim(p_search), '') = '' THEN NULL
                      ELSE app_security.like_pattern(left(p_search, 100)) END;
BEGIN
  PERFORM app_security.require_platform_admin();
  IF p_status IS NOT NULL AND p_status NOT IN ('active', 'suspended') THEN
    RAISE EXCEPTION 'invalid_status';
  END IF;
  RETURN (
    WITH base AS (
      SELECT u.id, u.email, u.created_at, u.last_sign_in_at,
             p.name, p.avatar_url, COALESCE(s.status, 'active') AS status
      FROM auth.users u
      LEFT JOIN public.profiles p ON p.id = u.id
      LEFT JOIN platform.account_status s ON s.user_id = u.id
      WHERE u.deleted_at IS NULL
        AND (v_like IS NULL OR u.email ILIKE v_like OR p.name ILIKE v_like)
        AND (p_apartment_id IS NULL OR EXISTS (
              SELECT 1 FROM public.apartment_members m
              WHERE m.user_id = u.id AND m.apartment_id = p_apartment_id))
        AND (p_status IS NULL OR COALESCE(s.status, 'active') = p_status)
        AND (p_registered_from IS NULL OR u.created_at >= p_registered_from)
        AND (p_registered_to IS NULL OR u.created_at < p_registered_to)
        AND (NOT COALESCE(p_without_apartment, FALSE) OR NOT EXISTS (
              SELECT 1 FROM public.apartment_members m WHERE m.user_id = u.id))
    ),
    page AS (SELECT * FROM base ORDER BY created_at DESC, id LIMIT v_limit OFFSET v_offset)
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM base),
      'limit', v_limit, 'offset', v_offset,
      'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'id', page.id, 'email', page.email, 'name', page.name,
          'avatar_url', page.avatar_url, 'created_at', page.created_at,
          'last_sign_in_at', page.last_sign_in_at, 'status', page.status,
          'is_super_admin', EXISTS (SELECT 1 FROM platform.admins a WHERE a.user_id = page.id),
          'memberships', COALESCE((SELECT jsonb_agg(jsonb_build_object(
              'apartment_id', ap.id, 'apartment_name', ap.name,
              'role', app_security.platform_role_label(ap.owner_id, m.user_id, m.role),
              'joined_at', m.joined_at) ORDER BY m.joined_at)
            FROM public.apartment_members m JOIN public.apartments ap ON ap.id = m.apartment_id
            WHERE m.user_id = page.id), '[]'::JSONB))
        ORDER BY page.created_at DESC, page.id) FROM page), '[]'::JSONB)));
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_get_user(p_user_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_out JSONB;
BEGIN
  PERFORM app_security.require_platform_admin();
  SELECT jsonb_build_object(
    'id', u.id, 'email', u.email, 'name', p.name, 'avatar_url', p.avatar_url,
    'created_at', u.created_at, 'email_confirmed_at', u.email_confirmed_at,
    'last_sign_in_at', u.last_sign_in_at,
    'sign_in_methods', COALESCE(u.raw_app_meta_data -> 'providers', '[]'::JSONB),
    'status', COALESCE(s.status, 'active'), 'status_reason', s.reason,
    'status_changed_at', s.changed_at,
    'is_super_admin', EXISTS (SELECT 1 FROM platform.admins a WHERE a.user_id = u.id),
    'devices_registered', (SELECT count(*) FROM public.device_tokens d WHERE d.user_id = u.id),
    'memberships', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'apartment_id', ap.id, 'apartment_name', ap.name,
        'role', app_security.platform_role_label(ap.owner_id, m.user_id, m.role),
        'joined_at', m.joined_at) ORDER BY m.joined_at)
      FROM public.apartment_members m JOIN public.apartments ap ON ap.id = m.apartment_id
      WHERE m.user_id = u.id), '[]'::JSONB),
    -- Membership history: joins, departures and role changes only.
    'membership_history', COALESCE((SELECT jsonb_agg(h ORDER BY h ->> 'at' DESC) FROM (
        SELECT jsonb_build_object('at', a.created_at, 'action', a.action,
                 'apartment_id', a.apartment_id, 'apartment_name', ap.name) h
        FROM public.apartment_activity a
        LEFT JOIN public.apartments ap ON ap.id = a.apartment_id
        WHERE (a.target_user_id = u.id OR (a.actor_id = u.id AND a.action IN ('member_joined', 'member_left')))
          AND a.action IN ('member_joined', 'member_left', 'member_removed', 'admin_promoted',
                           'admin_demoted', 'ownership_transferred')
        ORDER BY a.created_at DESC LIMIT 100) x), '[]'::JSONB),
    'audit', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'at', l.created_at, 'action', l.action, 'actor', l.actor_label,
        'details', l.details) ORDER BY l.created_at DESC)
      FROM (SELECT * FROM platform.audit_log WHERE target_user_id = u.id
            ORDER BY created_at DESC LIMIT 100) l), '[]'::JSONB))
  INTO v_out
  FROM auth.users u
  LEFT JOIN public.profiles p ON p.id = u.id
  LEFT JOIN platform.account_status s ON s.user_id = u.id
  WHERE u.id = p_user_id AND u.deleted_at IS NULL;
  IF v_out IS NULL THEN RAISE EXCEPTION 'user_not_found'; END IF;
  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_apartments(
  p_search TEXT DEFAULT NULL, p_limit INT DEFAULT 25, p_offset INT DEFAULT 0)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 25), 1), 100);
  v_offset INT := GREATEST(COALESCE(p_offset, 0), 0);
  v_like TEXT := CASE WHEN COALESCE(trim(p_search), '') = '' THEN NULL
                      ELSE app_security.like_pattern(left(p_search, 100)) END;
BEGIN
  PERFORM app_security.require_platform_admin();
  RETURN (
    WITH base AS (
      SELECT ap.id, ap.name, ap.created_at, ap.owner_id,
             (SELECT count(*) FROM public.apartment_members m WHERE m.apartment_id = ap.id) members
      FROM public.apartments ap
      WHERE v_like IS NULL OR ap.name ILIKE v_like OR ap.id::TEXT = trim(p_search)
    ),
    page AS (SELECT * FROM base ORDER BY created_at DESC, id LIMIT v_limit OFFSET v_offset)
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM base), 'limit', v_limit, 'offset', v_offset,
      'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'id', page.id, 'name', page.name, 'created_at', page.created_at,
          'member_count', page.members,
          'status', CASE WHEN page.members > 0 THEN 'active' ELSE 'empty' END,
          'main_admin', (SELECT jsonb_build_object('id', u.id, 'name', p.name, 'email', u.email)
                         FROM auth.users u LEFT JOIN public.profiles p ON p.id = u.id
                         WHERE u.id = page.owner_id))
        ORDER BY page.created_at DESC, page.id) FROM page), '[]'::JSONB)));
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_get_apartment(p_apartment_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_out JSONB;
BEGIN
  PERFORM app_security.require_platform_admin();
  SELECT jsonb_build_object(
    'id', ap.id, 'name', ap.name, 'created_at', ap.created_at,
    'invite_active', ap.invite_code IS NOT NULL AND ap.invite_code_revoked_at IS NULL,
    'main_admin_id', ap.owner_id,
    'members', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'user_id', m.user_id, 'name', p.name, 'email', u.email, 'avatar_url', p.avatar_url,
        'role', app_security.platform_role_label(ap.owner_id, m.user_id, m.role),
        'joined_at', m.joined_at, 'status', COALESCE(s.status, 'active'))
        ORDER BY (m.user_id = ap.owner_id) DESC, m.role, m.joined_at)
      FROM public.apartment_members m
      LEFT JOIN auth.users u ON u.id = m.user_id
      LEFT JOIN public.profiles p ON p.id = m.user_id
      LEFT JOIN platform.account_status s ON s.user_id = m.user_id
      WHERE m.apartment_id = ap.id), '[]'::JSONB),
    -- Membership events only (no messages, expenses or files).
    'membership_history', COALESCE((SELECT jsonb_agg(h ORDER BY h ->> 'at' DESC) FROM (
        SELECT jsonb_build_object('at', a.created_at, 'action', a.action,
                 'user_id', COALESCE(a.target_user_id, a.actor_id),
                 'user_name', (SELECT name FROM public.profiles WHERE id = COALESCE(a.target_user_id, a.actor_id))) h
        FROM public.apartment_activity a
        WHERE a.apartment_id = ap.id
          AND a.action IN ('member_joined', 'member_left', 'member_removed', 'admin_promoted',
                           'admin_demoted', 'ownership_transferred')
        ORDER BY a.created_at DESC LIMIT 100) x), '[]'::JSONB))
  INTO v_out
  FROM public.apartments ap WHERE ap.id = p_apartment_id;
  IF v_out IS NULL THEN RAISE EXCEPTION 'apartment_not_found'; END IF;
  RETURN v_out;
END;
$$;

-- Platform activity: registrations, new apartments, joins / departures and
-- administration. Names only; no emails, messages or other content.
CREATE OR REPLACE FUNCTION public.admin_activity(p_limit INT DEFAULT 50, p_before TIMESTAMPTZ DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 200);
  v_before TIMESTAMPTZ := COALESCE(p_before, 'infinity'::TIMESTAMPTZ);
BEGIN
  PERFORM app_security.require_platform_admin();
  RETURN COALESCE((
    SELECT jsonb_agg(e ORDER BY (e ->> 'at')::TIMESTAMPTZ DESC) FROM (
      SELECT * FROM (
        (SELECT jsonb_build_object('at', u.created_at, 'type', 'user_registered',
                  'user_id', u.id, 'user_name', p.name) e
         FROM auth.users u LEFT JOIN public.profiles p ON p.id = u.id
         WHERE u.deleted_at IS NULL AND u.created_at < v_before
         ORDER BY u.created_at DESC LIMIT v_limit)
        UNION ALL
        (SELECT jsonb_build_object('at', ap.created_at, 'type', 'apartment_created',
                  'apartment_id', ap.id, 'apartment_name', ap.name,
                  'user_id', ap.created_by, 'user_name', p.name)
         FROM public.apartments ap LEFT JOIN public.profiles p ON p.id = ap.created_by
         WHERE ap.created_at < v_before
         ORDER BY ap.created_at DESC LIMIT v_limit)
        UNION ALL
        (SELECT jsonb_build_object('at', a.created_at, 'type', a.action,
                  'apartment_id', a.apartment_id, 'apartment_name', ap.name,
                  'user_id', COALESCE(a.target_user_id, a.actor_id), 'user_name', p.name)
         FROM public.apartment_activity a
         LEFT JOIN public.apartments ap ON ap.id = a.apartment_id
         LEFT JOIN public.profiles p ON p.id = COALESCE(a.target_user_id, a.actor_id)
         WHERE a.action IN ('member_joined', 'member_left', 'member_removed')
           AND a.created_at < v_before
         ORDER BY a.created_at DESC LIMIT v_limit)
        UNION ALL
        (SELECT jsonb_build_object('at', l.created_at, 'type', l.action,
                  'user_id', l.target_user_id, 'user_name', p.name, 'actor', l.actor_label)
         FROM platform.audit_log l LEFT JOIN public.profiles p ON p.id = l.target_user_id
         WHERE l.created_at < v_before
         ORDER BY l.created_at DESC LIMIT v_limit)
      ) all_events
      ORDER BY (e ->> 'at')::TIMESTAMPTZ DESC LIMIT v_limit) x(e)), '[]'::JSONB);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_audit_log(p_limit INT DEFAULT 50, p_offset INT DEFAULT 0)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 200);
  v_offset INT := GREATEST(COALESCE(p_offset, 0), 0);
BEGIN
  PERFORM app_security.require_platform_admin();
  RETURN jsonb_build_object(
    'total', (SELECT count(*) FROM platform.audit_log),
    'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'id', l.id, 'at', l.created_at, 'action', l.action, 'actor', l.actor_label,
        'target_user_id', l.target_user_id, 'target_name', p.name,
        'details', l.details) ORDER BY l.created_at DESC, l.id DESC)
      FROM (SELECT * FROM platform.audit_log ORDER BY created_at DESC, id DESC
            LIMIT v_limit OFFSET v_offset) l
      LEFT JOIN public.profiles p ON p.id = l.target_user_id), '[]'::JSONB));
END;
$$;

-- Suspend / reactivate an account. Requires a reason to suspend; never a
-- Super Admin or yourself; recorded in the audit log.
CREATE OR REPLACE FUNCTION public.admin_set_account_status(
  p_user_id UUID, p_status TEXT, p_reason TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_actor UUID := app_security.require_platform_admin();
  v_actor_email TEXT;
  v_previous TEXT;
  v_reason TEXT := NULLIF(left(trim(COALESCE(p_reason, '')), 500), '');
BEGIN
  IF p_status NOT IN ('active', 'suspended') THEN RAISE EXCEPTION 'invalid_status'; END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = p_user_id AND deleted_at IS NULL) THEN
    RAISE EXCEPTION 'user_not_found';
  END IF;
  IF p_user_id = v_actor THEN RAISE EXCEPTION 'cannot_change_own_account'; END IF;
  IF p_status = 'suspended' THEN
    IF EXISTS (SELECT 1 FROM platform.admins WHERE user_id = p_user_id) THEN
      RAISE EXCEPTION 'cannot_suspend_super_admin';
    END IF;
    IF v_reason IS NULL OR length(v_reason) < 3 THEN RAISE EXCEPTION 'reason_required'; END IF;
  END IF;

  SELECT status INTO v_previous FROM platform.account_status WHERE user_id = p_user_id FOR UPDATE;
  v_previous := COALESCE(v_previous, 'active');
  IF v_previous = p_status THEN
    RETURN jsonb_build_object('user_id', p_user_id, 'status', p_status, 'changed', false);
  END IF;

  INSERT INTO platform.account_status (user_id, status, reason, changed_at, changed_by)
  VALUES (p_user_id, p_status, v_reason, NOW(), v_actor)
  ON CONFLICT (user_id) DO UPDATE
    SET status = EXCLUDED.status, reason = EXCLUDED.reason,
        changed_at = EXCLUDED.changed_at, changed_by = EXCLUDED.changed_by;

  IF p_status = 'suspended' THEN
    -- No new sign-ins or token refreshes; existing sessions end.
    UPDATE auth.users SET banned_until = '2999-12-31 00:00:00+00' WHERE id = p_user_id;
    DELETE FROM auth.sessions WHERE user_id = p_user_id;
    DELETE FROM auth.refresh_tokens WHERE user_id = p_user_id::TEXT;
    -- No more pushes to their phones (re-registered after reactivation).
    DELETE FROM public.device_tokens WHERE user_id = p_user_id;
  ELSE
    UPDATE auth.users SET banned_until = NULL WHERE id = p_user_id;
  END IF;

  SELECT email INTO v_actor_email FROM auth.users WHERE id = v_actor;
  INSERT INTO platform.audit_log (actor_id, actor_label, action, target_user_id, details)
  VALUES (v_actor, v_actor_email,
          CASE WHEN p_status = 'suspended' THEN 'account_suspended' ELSE 'account_reactivated' END,
          p_user_id,
          jsonb_build_object('reason', v_reason, 'previous_status', v_previous));

  RETURN jsonb_build_object('user_id', p_user_id, 'status', p_status, 'changed', true);
END;
$$;

DO $$
DECLARE
  f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'public.admin_whoami()',
    'public.admin_overview()',
    'public.admin_growth(integer)',
    'public.admin_list_users(text, uuid, text, timestamptz, timestamptz, boolean, integer, integer)',
    'public.admin_get_user(uuid)',
    'public.admin_list_apartments(text, integer, integer)',
    'public.admin_get_apartment(uuid)',
    'public.admin_activity(integer, timestamptz)',
    'public.admin_audit_log(integer, integer)',
    'public.admin_set_account_status(uuid, text, text)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, service_role', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION app_security.platform_role_label(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION app_security.like_pattern(TEXT) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------
-- 6. Live dashboard: "something changed" pings on a private Realtime
-- topic only Super Admins may receive. No personal data in the payload.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app_security.trg_platform_pulse()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  BEGIN
    PERFORM realtime.send(jsonb_build_object('table', TG_TABLE_NAME, 'op', TG_OP),
                          'changed', 'platform-admin', true);
  EXCEPTION WHEN OTHERS THEN
    NULL; -- never block the change itself
  END;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION app_security.trg_platform_pulse() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS platform_pulse ON public.profiles;
CREATE TRIGGER platform_pulse AFTER INSERT OR DELETE ON public.profiles
  FOR EACH STATEMENT EXECUTE FUNCTION app_security.trg_platform_pulse();
DROP TRIGGER IF EXISTS platform_pulse ON public.apartments;
CREATE TRIGGER platform_pulse AFTER INSERT OR DELETE ON public.apartments
  FOR EACH STATEMENT EXECUTE FUNCTION app_security.trg_platform_pulse();
DROP TRIGGER IF EXISTS platform_pulse ON public.apartment_members;
CREATE TRIGGER platform_pulse AFTER INSERT OR DELETE ON public.apartment_members
  FOR EACH STATEMENT EXECUTE FUNCTION app_security.trg_platform_pulse();
DROP TRIGGER IF EXISTS platform_pulse ON platform.audit_log;
CREATE TRIGGER platform_pulse AFTER INSERT ON platform.audit_log
  FOR EACH STATEMENT EXECUTE FUNCTION app_security.trg_platform_pulse();

DROP POLICY IF EXISTS "Super Admins receive platform updates" ON realtime.messages;
CREATE POLICY "Super Admins receive platform updates" ON realtime.messages
  FOR SELECT TO authenticated
  USING (realtime.topic() = 'platform-admin' AND (SELECT app_security.is_platform_admin()));
