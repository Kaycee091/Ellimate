-- 018: Support requests (in-app "Contact support" + dashboard inbox).
--
-- A member writes a request from Help & Support in the app; Super Admins
-- read and handle it in the platform dashboard. Email
-- (support.ellimate@gmail.com) stays available as before.
--
--   platform.support_requests  never exposed through the API (same
--                              schema and grants as migration 017).
--
--   Members (authenticated):
--     submit_support_request(category, subject, message, app_version)
--       the apartment is taken from the caller's membership on the server,
--       never from the client; limited to 5 per hour and 20 per day.
--     my_support_requests(limit)
--       only the caller's own requests, without internal admin notes.
--   Super Admins:
--     admin_list_support_requests(status, search, limit, offset)
--     admin_update_support_request(id, status, note)   -> audit log
--
-- Nothing existing is changed. Safe to run again.

CREATE TABLE IF NOT EXISTS platform.support_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  apartment_id UUID REFERENCES public.apartments(id) ON DELETE SET NULL,
  category TEXT NOT NULL CHECK (category IN ('account', 'apartment', 'problem', 'feedback', 'other')),
  subject TEXT NOT NULL CHECK (char_length(subject) BETWEEN 3 AND 120),
  message TEXT NOT NULL CHECK (char_length(message) BETWEEN 10 AND 4000),
  app_version TEXT CHECK (char_length(app_version) <= 40),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'closed')),
  admin_note TEXT CHECK (char_length(admin_note) <= 2000),
  handled_by UUID,
  closed_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS support_requests_status_idx
  ON platform.support_requests(status, created_at DESC);
CREATE INDEX IF NOT EXISTS support_requests_user_idx
  ON platform.support_requests(user_id, created_at DESC);

ALTER TABLE platform.support_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON platform.support_requests FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- Members
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_support_request(
  p_category TEXT, p_subject TEXT, p_message TEXT, p_app_version TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_uid UUID := (SELECT auth.uid());
  v_subject TEXT := trim(COALESCE(p_subject, ''));
  v_message TEXT := trim(COALESCE(p_message, ''));
  v_apartment UUID;
  v_row platform.support_requests;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not_signed_in' USING ERRCODE = '42501'; END IF;
  IF app_security.user_is_suspended(v_uid) THEN
    RAISE EXCEPTION 'account_suspended' USING ERRCODE = '42501';
  END IF;
  IF p_category IS NULL OR p_category NOT IN ('account', 'apartment', 'problem', 'feedback', 'other') THEN
    RAISE EXCEPTION 'invalid_category';
  END IF;
  IF char_length(v_subject) < 3 OR char_length(v_subject) > 120 THEN RAISE EXCEPTION 'invalid_subject'; END IF;
  IF char_length(v_message) < 10 OR char_length(v_message) > 4000 THEN RAISE EXCEPTION 'invalid_message'; END IF;

  -- Serialise this user's submissions so the limits cannot be raced.
  PERFORM pg_advisory_xact_lock(hashtextextended('support:' || v_uid::TEXT, 0));
  IF (SELECT count(*) FROM platform.support_requests
      WHERE user_id = v_uid AND created_at > NOW() - INTERVAL '1 hour') >= 5
     OR (SELECT count(*) FROM platform.support_requests
         WHERE user_id = v_uid AND created_at > NOW() - INTERVAL '1 day') >= 20 THEN
    RAISE EXCEPTION 'too_many_requests';
  END IF;

  SELECT apartment_id INTO v_apartment FROM public.apartment_members
  WHERE user_id = v_uid ORDER BY joined_at DESC LIMIT 1;

  INSERT INTO platform.support_requests (user_id, apartment_id, category, subject, message, app_version)
  VALUES (v_uid, v_apartment, p_category, v_subject, v_message,
          NULLIF(left(trim(COALESCE(p_app_version, '')), 40), ''))
  RETURNING * INTO v_row;

  RETURN jsonb_build_object('id', v_row.id, 'created_at', v_row.created_at, 'status', v_row.status);
END;
$$;

CREATE OR REPLACE FUNCTION public.my_support_requests(p_limit INT DEFAULT 20)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_uid UUID := (SELECT auth.uid());
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not_signed_in' USING ERRCODE = '42501'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'id', r.id, 'created_at', r.created_at, 'updated_at', r.updated_at,
      'category', r.category, 'subject', r.subject, 'message', r.message, 'status', r.status,
      'closed_at', r.closed_at) ORDER BY r.created_at DESC)
    FROM (SELECT * FROM platform.support_requests WHERE user_id = v_uid
          ORDER BY created_at DESC
          LIMIT LEAST(GREATEST(COALESCE(p_limit, 20), 1), 50)) r), '[]'::JSONB);
END;
$$;

-- ---------------------------------------------------------------------
-- Super Admins
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_list_support_requests(
  p_status TEXT DEFAULT NULL, p_search TEXT DEFAULT NULL,
  p_limit INT DEFAULT 25, p_offset INT DEFAULT 0)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 25), 1), 100);
  v_offset INT := GREATEST(COALESCE(p_offset, 0), 0);
  v_pattern TEXT := app_security.like_pattern(p_search);
BEGIN
  PERFORM app_security.require_platform_admin();
  IF p_status IS NOT NULL AND p_status NOT IN ('open', 'in_progress', 'closed') THEN
    RAISE EXCEPTION 'invalid_status';
  END IF;
  RETURN (
    WITH f AS (
      SELECT r.*, u.email AS user_email, p.name AS user_name, a.name AS apartment_name
      FROM platform.support_requests r
      LEFT JOIN auth.users u ON u.id = r.user_id
      LEFT JOIN public.profiles p ON p.id = r.user_id
      LEFT JOIN public.apartments a ON a.id = r.apartment_id
      WHERE (p_status IS NULL OR r.status = p_status)
        AND (v_pattern IS NULL
             OR r.subject ILIKE v_pattern OR r.message ILIKE v_pattern
             OR u.email ILIKE v_pattern OR p.name ILIKE v_pattern))
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM f),
      'open', (SELECT count(*) FROM platform.support_requests WHERE status = 'open'),
      'in_progress', (SELECT count(*) FROM platform.support_requests WHERE status = 'in_progress'),
      'limit', v_limit, 'offset', v_offset,
      'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'id', x.id, 'created_at', x.created_at, 'updated_at', x.updated_at,
          'category', x.category, 'subject', x.subject, 'message', x.message,
          'status', x.status, 'admin_note', x.admin_note, 'app_version', x.app_version,
          'closed_at', x.closed_at, 'user_id', x.user_id, 'user_email', x.user_email,
          'user_name', x.user_name, 'apartment_id', x.apartment_id,
          'apartment_name', x.apartment_name)
          ORDER BY CASE x.status WHEN 'open' THEN 0 WHEN 'in_progress' THEN 1 ELSE 2 END,
                   x.created_at DESC)
        FROM (SELECT * FROM f
              ORDER BY CASE status WHEN 'open' THEN 0 WHEN 'in_progress' THEN 1 ELSE 2 END,
                       created_at DESC
              LIMIT v_limit OFFSET v_offset) x), '[]'::JSONB)));
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_update_support_request(
  p_id UUID, p_status TEXT, p_note TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_actor UUID := app_security.require_platform_admin();
  v_actor_email TEXT;
  v_row platform.support_requests;
  v_note TEXT := NULLIF(left(trim(COALESCE(p_note, '')), 2000), '');
BEGIN
  IF p_status NOT IN ('open', 'in_progress', 'closed') THEN RAISE EXCEPTION 'invalid_status'; END IF;
  SELECT * INTO v_row FROM platform.support_requests WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'request_not_found'; END IF;
  IF v_row.status = p_status AND v_row.admin_note IS NOT DISTINCT FROM v_note THEN
    RETURN jsonb_build_object('id', p_id, 'status', p_status, 'changed', false);
  END IF;

  UPDATE platform.support_requests
  SET status = p_status, admin_note = v_note, handled_by = v_actor, updated_at = NOW(),
      closed_at = CASE WHEN p_status = 'closed' THEN COALESCE(closed_at, NOW()) ELSE NULL END
  WHERE id = p_id;

  SELECT email INTO v_actor_email FROM auth.users WHERE id = v_actor;
  -- The note itself stays on the request; the audit log only records that it changed.
  INSERT INTO platform.audit_log (actor_id, actor_label, action, target_user_id, target_apartment_id, details)
  VALUES (v_actor, v_actor_email, 'support_request_updated', v_row.user_id, v_row.apartment_id,
          jsonb_build_object('request_id', p_id, 'status', p_status,
                             'previous_status', v_row.status,
                             'note_changed', v_row.admin_note IS DISTINCT FROM v_note));

  RETURN jsonb_build_object('id', p_id, 'status', p_status, 'changed', true);
END;
$$;

DO $$
DECLARE
  f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'public.submit_support_request(text, text, text, text)',
    'public.my_support_requests(integer)',
    'public.admin_list_support_requests(text, text, integer, integer)',
    'public.admin_update_support_request(uuid, text, text)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, service_role', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END;
$$;

-- Live dashboard ping (reuses the private 'platform-admin' topic from 017).
DROP TRIGGER IF EXISTS platform_pulse ON platform.support_requests;
CREATE TRIGGER platform_pulse AFTER INSERT OR UPDATE ON platform.support_requests
  FOR EACH STATEMENT EXECUTE FUNCTION app_security.trg_platform_pulse();
