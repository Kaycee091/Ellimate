-- ============================================================
-- 010: notification delivery
--
-- * Every notification is kept in the in-app history. Preferences (the
--   master switch and each category) now decide only whether the phone
--   also gets a push: notifications.push.
-- * Nobody is notified about their own action (the one exception, a
--   laundry booking confirmation, stays in the history without a push).
-- * Push delivery is recorded per notification (push_status, set by the
--   send-push Edge Function) so delivery can be verified.
-- * Poll reminders: members who have not voted get one reminder about
--   two hours before a poll closes.
-- * Clients may only change is_read on their own notifications.
--
-- Re-runnable. Needs 009. No data is deleted.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Delivery columns
-- ------------------------------------------------------------
ALTER TABLE public.notifications
  ADD COLUMN IF NOT EXISTS push BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS push_status TEXT,
  ADD COLUMN IF NOT EXISTS push_sent_at TIMESTAMPTZ;

ALTER TABLE public.notifications DROP CONSTRAINT IF EXISTS notifications_push_status_check;
ALTER TABLE public.notifications
  ADD CONSTRAINT notifications_push_status_check CHECK (
    push_status IS NULL OR push_status IN
      ('pending', 'sending', 'off', 'sent', 'partial', 'failed', 'no_devices'));

-- Rows created before 010 keep push_status NULL (not recorded).

-- Clients read their notifications and mark them read; nothing else.
REVOKE INSERT, UPDATE ON public.notifications FROM anon, authenticated;
GRANT UPDATE (is_read) ON public.notifications TO authenticated;

-- ------------------------------------------------------------
-- 2. notify_user: always in-app, push per preferences, never self
-- ------------------------------------------------------------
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
  v_category BOOLEAN := TRUE;
  v_master BOOLEAN := TRUE;
  v_push BOOLEAN;
  v_self BOOLEAN;
BEGIN
  IF p_user_id IS NULL THEN
    RETURN;
  END IF;

  -- Only current members hear about an apartment
  IF p_data IS NOT NULL AND p_data ? 'apartment_id' AND NOT EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE user_id = p_user_id AND apartment_id::TEXT = p_data ->> 'apartment_id'
  ) THEN
    RETURN;
  END IF;

  -- The person who did something is not told about it. Server events
  -- that someone's app merely triggered (a poll reaching its deadline)
  -- set ellimate.notify_include_actor for the transaction.
  -- (No signed-in user, e.g. pg_cron: nobody is "self".)
  v_self := COALESCE(p_user_id = (SELECT auth.uid()), FALSE)
            AND COALESCE(current_setting('ellimate.notify_include_actor', TRUE), '') <> 'on';
  IF v_self AND p_pref IS DISTINCT FROM 'booking_confirmations' THEN
    RETURN;
  END IF;

  SELECT enabled INTO v_master
  FROM public.notification_preferences WHERE user_id = p_user_id;
  IF p_pref IS NOT NULL THEN
    EXECUTE format(
      'SELECT %I FROM public.notification_preferences WHERE user_id = $1', p_pref
    ) INTO v_category USING p_user_id;
  END IF;
  v_push := COALESCE(v_master, TRUE) AND COALESCE(v_category, TRUE) AND NOT v_self;

  INSERT INTO public.notifications (user_id, type, title, message, data, push, push_status)
  VALUES (
    p_user_id,
    p_type,
    left(COALESCE(NULLIF(trim(p_title), ''), 'ElliMate'), 200),
    left(COALESCE(NULLIF(trim(p_message), ''), '-'), 500),
    p_data,
    v_push,
    CASE WHEN v_push THEN 'pending' ELSE 'off' END
  );
END;
$$;
REVOKE ALL ON FUNCTION app_security.notify_user(UUID, TEXT, TEXT, TEXT, JSONB, TEXT) FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------
-- 3. Polls: closing at the deadline reaches everyone; reminders
-- ------------------------------------------------------------
ALTER TABLE public.polls
  ADD COLUMN IF NOT EXISTS reminder_sent_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION app_security.close_expired_polls(p_apartment_id UUID DEFAULT NULL)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_poll public.polls;
  v_member RECORD;
  v_count INT := 0;
BEGIN
  -- Whoever's app noticed the deadline is told like everyone else
  PERFORM set_config('ellimate.notify_include_actor', 'on', TRUE);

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

  -- One reminder, about two hours before the end, to members who have
  -- not voted yet. Only for polls that were open for at least three hours.
  FOR v_poll IN
    UPDATE public.polls
    SET reminder_sent_at = NOW()
    WHERE status = 'active' AND reminder_sent_at IS NULL
      AND expires_at IS NOT NULL
      AND expires_at > NOW()
      AND expires_at <= NOW() + INTERVAL '2 hours'
      AND COALESCE(activated_at, created_at) <= expires_at - INTERVAL '3 hours'
      AND (p_apartment_id IS NULL OR apartment_id = p_apartment_id)
    RETURNING *
  LOOP
    FOR v_member IN
      SELECT m.user_id FROM public.apartment_members m
      WHERE m.apartment_id = v_poll.apartment_id
        AND m.history_from <= v_poll.created_at
        AND NOT EXISTS (SELECT 1 FROM public.poll_votes v
                        WHERE v.poll_id = v_poll.id AND v.user_id = m.user_id)
    LOOP
      PERFORM app_security.notify_user(
        v_member.user_id, 'poll', 'Poll closing soon: ' || v_poll.title,
        'Voting ends ' || to_char(v_poll.expires_at AT TIME ZONE 'UTC', 'Dy DD Mon HH24:MI')
          || ' UTC. You have not voted yet.',
        jsonb_build_object('route', '/polls/' || v_poll.id, 'poll_id', v_poll.id,
                           'apartment_id', v_poll.apartment_id, 'kind', 'reminder'),
        'polls'
      );
    END LOOP;
  END LOOP;

  PERFORM set_config('ellimate.notify_include_actor', '', TRUE);
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION app_security.close_expired_polls(UUID) FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------
-- 4. Delivery report for the signed-in user (own rows only)
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_push_delivery_summary()
RETURNS JSONB
LANGUAGE sql
SECURITY INVOKER
STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'devices', (SELECT COUNT(*) FROM public.device_tokens WHERE user_id = (SELECT auth.uid())),
    'last_7_days', COALESCE((
      SELECT jsonb_object_agg(COALESCE(push_status, 'unknown'), n)
      FROM (SELECT push_status, COUNT(*) AS n FROM public.notifications
            WHERE user_id = (SELECT auth.uid()) AND created_at > NOW() - INTERVAL '7 days'
            GROUP BY push_status) s), '{}'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.my_push_delivery_summary() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_push_delivery_summary() TO authenticated;
