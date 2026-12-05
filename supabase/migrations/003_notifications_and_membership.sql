-- ============================================================
-- ElliMate Migration 003
-- Notifications pipeline, membership management, laundry
-- reminders and data-integrity fixes.
--
-- Safe to run more than once (idempotent). Run AFTER 001 and 002.
-- ============================================================

-- ============================================================
-- 1. SCHEMA ADDITIONS
-- ============================================================

-- Laundry bookings store local wall-clock date/time. To know the real
-- instant a slot starts (for reminders and validation) we also store the
-- booker's UTC offset in minutes (e.g. +60 for West Africa Time).
ALTER TABLE public.laundry_bookings
  ADD COLUMN IF NOT EXISTS tz_offset_minutes INT NOT NULL DEFAULT 0
    CHECK (tz_offset_minutes BETWEEN -840 AND 840);

ALTER TABLE public.laundry_bookings
  ADD COLUMN IF NOT EXISTS reminder_sent BOOLEAN NOT NULL DEFAULT FALSE;

-- A user belongs to at most one apartment. The app assumes this everywhere
-- (home, chat, laundry). Enforce it when the existing data allows it.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT user_id FROM public.apartment_members
    GROUP BY user_id HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS apartment_members_one_apartment_per_user
      ON public.apartment_members(user_id);
  ELSE
    RAISE NOTICE 'Some users belong to several apartments; one-apartment index not created. Clean up duplicates and re-run.';
  END IF;
END $$;

-- ============================================================
-- 2. INTERNAL NOTIFICATION HELPER
-- ============================================================
-- Inserts a notification for a user if their preference allows it.
-- p_pref is the notification_preferences column name to check, or NULL
-- for notifications that cannot be switched off (system messages).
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
BEGIN
  IF p_pref IS NOT NULL THEN
    EXECUTE format(
      'SELECT %I FROM public.notification_preferences WHERE user_id = $1',
      p_pref
    ) INTO v_enabled USING p_user_id;
    -- No preferences row means defaults (all enabled)
    v_enabled := COALESCE(v_enabled, TRUE);
  END IF;

  IF NOT v_enabled THEN
    RETURN;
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

-- ============================================================
-- 3. NOTIFICATION TRIGGERS
-- ============================================================

-- 3.1 New chat message -> notify every other member
CREATE OR REPLACE FUNCTION public.trg_notify_chat_message()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_sender TEXT;
  v_member RECORD;
BEGIN
  SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_sender
  FROM public.profiles WHERE id = NEW.user_id;

  FOR v_member IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = NEW.apartment_id AND user_id != NEW.user_id
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id,
      'chat',
      COALESCE(v_sender, 'A roommate'),
      left(NEW.message, 200),
      jsonb_build_object('route', '/chat', 'apartment_id', NEW.apartment_id, 'message_id', NEW.id),
      'chat_messages'
    );
  END LOOP;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_chat_message_created ON public.chat_messages;
CREATE TRIGGER on_chat_message_created
  AFTER INSERT ON public.chat_messages
  FOR EACH ROW EXECUTE FUNCTION public.trg_notify_chat_message();

-- 3.2 New apartment update -> notify every other member
CREATE OR REPLACE FUNCTION public.trg_notify_apartment_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_member RECORD;
BEGIN
  FOR v_member IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = NEW.apartment_id AND user_id != NEW.created_by
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id,
      'update',
      'New update: ' || NEW.title,
      left(NEW.description, 200),
      jsonb_build_object('route', '/updates', 'apartment_id', NEW.apartment_id, 'update_id', NEW.id),
      'apartment_updates'
    );
  END LOOP;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_apartment_update_created ON public.apartment_updates;
CREATE TRIGGER on_apartment_update_created
  AFTER INSERT ON public.apartment_updates
  FOR EACH ROW EXECUTE FUNCTION public.trg_notify_apartment_update();

-- 3.3 New laundry booking -> confirmation to the booker
CREATE OR REPLACE FUNCTION public.trg_notify_booking_created()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM app_security.notify_user(
    NEW.user_id,
    'laundry',
    'Laundry slot booked',
    'Your slot on ' || to_char(NEW.booking_date, 'Dy DD Mon') || ' at '
      || to_char(NEW.start_time, 'HH24:MI') || '-' || to_char(NEW.end_time, 'HH24:MI')
      || ' is confirmed.',
    jsonb_build_object('route', '/laundry', 'booking_id', NEW.id),
    'booking_confirmations'
  );
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_laundry_booking_created ON public.laundry_bookings;
CREATE TRIGGER on_laundry_booking_created
  AFTER INSERT ON public.laundry_bookings
  FOR EACH ROW EXECUTE FUNCTION public.trg_notify_booking_created();

-- 3.4 New member joined -> tell existing members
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

  FOR v_member IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = NEW.apartment_id AND user_id != NEW.user_id
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id,
      'system',
      'New roommate',
      COALESCE(v_name, 'A new roommate') || ' joined your apartment.',
      jsonb_build_object('route', '/roommates', 'apartment_id', NEW.apartment_id),
      NULL
    );
  END LOOP;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_apartment_member_joined ON public.apartment_members;
CREATE TRIGGER on_apartment_member_joined
  AFTER INSERT ON public.apartment_members
  FOR EACH ROW EXECUTE FUNCTION public.trg_notify_member_joined();

-- Trigger functions are not meant to be called directly
REVOKE ALL ON FUNCTION public.trg_notify_chat_message() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.trg_notify_apartment_update() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.trg_notify_booking_created() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.trg_notify_member_joined() FROM PUBLIC, anon, authenticated;

-- Clients should not be able to forge notifications for themselves either;
-- all notifications now come from the server.
DROP POLICY IF EXISTS "Users can insert own notifications" ON public.notifications;

-- ============================================================
-- 4. APARTMENT RPCs (REPLACED)
-- ============================================================

-- 4.1 Create apartment: one apartment per user, server-side unique invite code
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
  v_caller_id UUID;
  v_apartment public.apartments;
  v_clean_name TEXT;
  v_code TEXT;
  v_chars CONSTANT TEXT := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_attempt INT := 0;
BEGIN
  v_caller_id := (SELECT auth.uid());
  IF v_caller_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF p_user_id IS NOT NULL AND p_user_id != v_caller_id THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  IF EXISTS (SELECT 1 FROM public.apartment_members WHERE user_id = v_caller_id) THEN
    RAISE EXCEPTION 'already_in_apartment';
  END IF;

  v_clean_name := trim(p_name);
  IF v_clean_name IS NULL OR length(v_clean_name) = 0 THEN
    RAISE EXCEPTION 'invalid_apartment_name';
  END IF;

  -- Use the client's code if it is valid and free, otherwise generate one.
  v_code := upper(trim(COALESCE(p_invite_code, '')));
  WHILE length(v_code) < 4
     OR EXISTS (SELECT 1 FROM public.apartments WHERE invite_code = v_code) LOOP
    v_attempt := v_attempt + 1;
    IF v_attempt > 20 THEN
      RAISE EXCEPTION 'invite_code_conflict';
    END IF;
    v_code := '';
    FOR i IN 1..6 LOOP
      v_code := v_code || substr(v_chars, 1 + floor(random() * length(v_chars))::INT, 1);
    END LOOP;
  END LOOP;

  INSERT INTO public.profiles (id, name, email)
  VALUES (v_caller_id, 'Resident', '')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.apartments (name, description, invite_code, created_by)
  VALUES (v_clean_name, NULLIF(trim(p_description), ''), v_code, v_caller_id)
  RETURNING * INTO v_apartment;

  INSERT INTO public.apartment_members (apartment_id, user_id, role)
  VALUES (v_apartment.id, v_caller_id, 'admin');

  RETURN row_to_json(v_apartment)::JSONB;
EXCEPTION WHEN unique_violation THEN
  -- Either a concurrent invite-code clash or the user joined elsewhere meanwhile
  IF EXISTS (SELECT 1 FROM public.apartment_members WHERE user_id = v_caller_id) THEN
    RAISE EXCEPTION 'already_in_apartment';
  END IF;
  RAISE EXCEPTION 'invite_code_conflict';
END;
$$;

-- 4.2 Join apartment: one apartment per user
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

  v_clean_code := upper(trim(p_invite_code));
  IF v_clean_code IS NULL OR length(v_clean_code) = 0 THEN
    RAISE EXCEPTION 'invalid_invite_code';
  END IF;

  SELECT * INTO v_apartment FROM public.apartments WHERE invite_code = v_clean_code;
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

-- 4.3 Leave apartment (admin hand-over / empty apartment clean-up)
CREATE OR REPLACE FUNCTION public.leave_apartment()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID;
  v_membership public.apartment_members;
  v_successor UUID;
  v_other_admins INT;
BEGIN
  v_caller_id := (SELECT auth.uid());
  IF v_caller_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT * INTO v_membership FROM public.apartment_members
  WHERE user_id = v_caller_id
  ORDER BY joined_at
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_member';
  END IF;

  -- Free the leaver's upcoming laundry slots
  UPDATE public.laundry_bookings
  SET status = 'cancelled', updated_at = NOW()
  WHERE apartment_id = v_membership.apartment_id
    AND user_id = v_caller_id
    AND status IN ('upcoming', 'current');

  IF v_membership.role = 'admin' THEN
    SELECT COUNT(*) INTO v_other_admins FROM public.apartment_members
    WHERE apartment_id = v_membership.apartment_id
      AND user_id != v_caller_id AND role = 'admin';

    IF v_other_admins = 0 THEN
      SELECT user_id INTO v_successor FROM public.apartment_members
      WHERE apartment_id = v_membership.apartment_id AND user_id != v_caller_id
      ORDER BY joined_at
      LIMIT 1;

      IF v_successor IS NULL THEN
        -- Last person out: remove the apartment and all its data
        DELETE FROM public.apartments WHERE id = v_membership.apartment_id;
        RETURN;
      END IF;

      UPDATE public.apartment_members SET role = 'admin'
      WHERE apartment_id = v_membership.apartment_id AND user_id = v_successor;

      PERFORM app_security.notify_user(
        v_successor, 'system', 'You are now the apartment admin',
        'The previous admin left, so you can now post updates and manage roommates.',
        jsonb_build_object('route', '/settings/apartment'), NULL
      );
    END IF;
  END IF;

  DELETE FROM public.apartment_members
  WHERE apartment_id = v_membership.apartment_id AND user_id = v_caller_id;
END;
$$;

-- 4.4 Admin removes a roommate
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
  v_caller_id UUID;
  v_apartment_name TEXT;
BEGIN
  v_caller_id := (SELECT auth.uid());
  IF v_caller_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE apartment_id = p_apartment_id AND user_id = v_caller_id AND role = 'admin'
  ) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  IF p_user_id = v_caller_id THEN
    RAISE EXCEPTION 'cannot_remove_self';
  END IF;

  DELETE FROM public.apartment_members
  WHERE apartment_id = p_apartment_id AND user_id = p_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_member';
  END IF;

  UPDATE public.laundry_bookings
  SET status = 'cancelled', updated_at = NOW()
  WHERE apartment_id = p_apartment_id
    AND user_id = p_user_id
    AND status IN ('upcoming', 'current');

  SELECT name INTO v_apartment_name FROM public.apartments WHERE id = p_apartment_id;

  PERFORM app_security.notify_user(
    p_user_id, 'system', 'Removed from apartment',
    'You were removed from ' || COALESCE(v_apartment_name, 'your apartment') || '.',
    jsonb_build_object('route', '/apartment/setup'), NULL
  );
END;
$$;

-- ============================================================
-- 5. LAUNDRY RPCs (REPLACED)
-- ============================================================

-- v2 adds the client's UTC offset so the server can validate against the
-- user's real "now" and send reminders at the right time. It has its own
-- name so it can never clash with the original 5-argument function.
CREATE OR REPLACE FUNCTION public.book_laundry_slot_v2(
  p_apartment_id UUID,
  p_user_id UUID,
  p_booking_date DATE,
  p_start_time TIME,
  p_end_time TIME,
  p_tz_offset_minutes INT DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID;
  v_booking public.laundry_bookings;
  v_offset INT := COALESCE(p_tz_offset_minutes, 0);
  v_slot_end_utc TIMESTAMPTZ;
BEGIN
  v_caller_id := (SELECT auth.uid());
  IF v_caller_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF p_user_id != v_caller_id THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  IF p_end_time <= p_start_time THEN
    RAISE EXCEPTION 'invalid_time_range';
  END IF;

  IF v_offset NOT BETWEEN -840 AND 840 THEN
    RAISE EXCEPTION 'invalid_timezone';
  END IF;

  -- Slot must not be over already (in the booker's local time)
  v_slot_end_utc := ((p_booking_date + p_end_time) - make_interval(mins => v_offset)) AT TIME ZONE 'UTC';
  IF v_slot_end_utc <= NOW() THEN
    RAISE EXCEPTION 'invalid_booking_date';
  END IF;

  IF p_booking_date > CURRENT_DATE + 60 THEN
    RAISE EXCEPTION 'booking_too_far_ahead';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE apartment_id = p_apartment_id AND user_id = v_caller_id
  ) THEN
    RAISE EXCEPTION 'not_member';
  END IF;

  INSERT INTO public.laundry_bookings
    (apartment_id, user_id, booking_date, start_time, end_time, status, tz_offset_minutes)
  VALUES
    (p_apartment_id, v_caller_id, p_booking_date, p_start_time, p_end_time, 'upcoming', v_offset)
  RETURNING * INTO v_booking;

  RETURN row_to_json(v_booking)::JSONB;
EXCEPTION
  WHEN exclusion_violation THEN
    RAISE EXCEPTION 'slot_taken';
  WHEN unique_violation THEN
    RAISE EXCEPTION 'slot_taken';
END;
$$;

REVOKE ALL ON FUNCTION public.create_apartment_with_admin(TEXT, TEXT, TEXT, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.join_apartment_by_code(TEXT, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.leave_apartment() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_apartment_member(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.book_laundry_slot_v2(UUID, UUID, DATE, TIME, TIME, INT) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.create_apartment_with_admin(TEXT, TEXT, TEXT, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.join_apartment_by_code(TEXT, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.leave_apartment() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.remove_apartment_member(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.book_laundry_slot_v2(UUID, UUID, DATE, TIME, TIME, INT) TO authenticated, service_role;

-- ============================================================
-- 6. LAUNDRY HOUSEKEEPING (REMINDERS + STATUS)
-- ============================================================
-- Sends a reminder ~15 minutes before a slot and keeps the status column
-- (upcoming -> current -> completed) accurate. Scheduled with pg_cron below.
CREATE OR REPLACE FUNCTION public.process_laundry_schedule()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking RECORD;
BEGIN
  -- Reminders for slots starting within the next 15 minutes
  FOR v_booking IN
    SELECT b.*
    FROM public.laundry_bookings b
    WHERE b.status = 'upcoming'
      AND b.reminder_sent = FALSE
      AND ((b.booking_date + b.start_time) - make_interval(mins => b.tz_offset_minutes)) AT TIME ZONE 'UTC'
          BETWEEN NOW() AND NOW() + INTERVAL '15 minutes'
  LOOP
    PERFORM app_security.notify_user(
      v_booking.user_id,
      'laundry',
      'Laundry reminder',
      'Your laundry slot starts at ' || to_char(v_booking.start_time, 'HH24:MI') || '.',
      jsonb_build_object('route', '/laundry', 'booking_id', v_booking.id),
      'laundry_reminders'
    );
    UPDATE public.laundry_bookings SET reminder_sent = TRUE WHERE id = v_booking.id;
  END LOOP;

  -- upcoming -> current
  UPDATE public.laundry_bookings b
  SET status = 'current', updated_at = NOW()
  WHERE b.status = 'upcoming'
    AND ((b.booking_date + b.start_time) - make_interval(mins => b.tz_offset_minutes)) AT TIME ZONE 'UTC' <= NOW()
    AND ((b.booking_date + b.end_time) - make_interval(mins => b.tz_offset_minutes)) AT TIME ZONE 'UTC' > NOW();

  -- upcoming/current -> completed
  UPDATE public.laundry_bookings b
  SET status = 'completed', updated_at = NOW()
  WHERE b.status IN ('upcoming', 'current')
    AND ((b.booking_date + b.end_time) - make_interval(mins => b.tz_offset_minutes)) AT TIME ZONE 'UTC' <= NOW();
END;
$$;

REVOKE ALL ON FUNCTION public.process_laundry_schedule() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_laundry_schedule() TO service_role;

-- Schedule every 5 minutes when pg_cron is available
-- (Dashboard -> Database -> Extensions -> enable "pg_cron" first, then re-run).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'ellimate-laundry-schedule';
    PERFORM cron.schedule(
      'ellimate-laundry-schedule',
      '*/5 * * * *',
      'SELECT public.process_laundry_schedule();'
    );
  ELSE
    RAISE NOTICE 'pg_cron not enabled: laundry reminders/status updates are not scheduled. Enable pg_cron and re-run this migration.';
  END IF;
END $$;

-- ============================================================
-- 7. SECURE ACCOUNT DELETION (REPLACED: also handles members,
--    not only admins, and frees current slots)
-- ============================================================
CREATE OR REPLACE FUNCTION public.delete_user_account(uid UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID;
  v_apt RECORD;
  v_successor_id UUID;
BEGIN
  v_caller_id := (SELECT auth.uid());
  IF v_caller_id IS NULL OR v_caller_id != uid THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  FOR v_apt IN
    SELECT apartment_id, role FROM public.apartment_members WHERE user_id = v_caller_id
  LOOP
    SELECT user_id INTO v_successor_id
    FROM public.apartment_members
    WHERE apartment_id = v_apt.apartment_id AND user_id != v_caller_id
    ORDER BY (role = 'admin') DESC, joined_at ASC
    LIMIT 1;

    IF v_successor_id IS NULL THEN
      DELETE FROM public.apartments WHERE id = v_apt.apartment_id;
    ELSIF v_apt.role = 'admin' AND NOT EXISTS (
      SELECT 1 FROM public.apartment_members
      WHERE apartment_id = v_apt.apartment_id AND user_id != v_caller_id AND role = 'admin'
    ) THEN
      UPDATE public.apartment_members SET role = 'admin'
      WHERE apartment_id = v_apt.apartment_id AND user_id = v_successor_id;
    END IF;

    IF v_successor_id IS NOT NULL THEN
      UPDATE public.apartments SET created_by = v_successor_id
      WHERE id = v_apt.apartment_id AND created_by = v_caller_id;
    END IF;
  END LOOP;

  UPDATE public.laundry_bookings
  SET status = 'cancelled', updated_at = NOW()
  WHERE user_id = v_caller_id AND status IN ('upcoming', 'current');

  DELETE FROM public.apartment_members WHERE user_id = v_caller_id;
  DELETE FROM public.device_tokens WHERE user_id = v_caller_id;
  DELETE FROM public.notification_preferences WHERE user_id = v_caller_id;
  DELETE FROM public.notifications WHERE user_id = v_caller_id;

  UPDATE public.profiles
  SET name = 'Former Resident', email = '', avatar_url = NULL, updated_at = NOW()
  WHERE id = v_caller_id;

  -- Remove stored avatar files
  BEGIN
    DELETE FROM storage.objects
    WHERE bucket_id = 'profile-images' AND (storage.foldername(name))[1] = v_caller_id::text;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  BEGIN
    DELETE FROM auth.users WHERE id = v_caller_id;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_user_account(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_user_account(UUID) TO authenticated, service_role;

-- ============================================================
-- 8. REALTIME: live notifications, laundry and updates
-- ============================================================
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['notifications', 'laundry_bookings', 'apartment_updates'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t
    ) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END $$;

ALTER TABLE public.notifications REPLICA IDENTITY FULL;
ALTER TABLE public.laundry_bookings REPLICA IDENTITY FULL;
ALTER TABLE public.apartment_updates REPLICA IDENTITY FULL;
