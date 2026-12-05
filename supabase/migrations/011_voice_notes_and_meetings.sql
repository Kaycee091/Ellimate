-- ============================================================
-- 011: voice notes in chat, and live apartment meetings
--
-- Voice notes
--   * Private bucket `voice-notes` (10 MB, audio only), path
--     <apartment_id>/<user_id>/<file>. Readable by the uploader and, while
--     a message that is not deleted uses the file, by its apartment.
--   * chat_messages.attachment_type 'voice' + duration and waveform,
--     validated on the server (size, type, length, the file must exist in
--     the sender's folder, one message per recording).
--   * Orphaned recordings are listed for the cleanup Edge Function.
--
-- Meetings
--   * meetings / meeting_invitees / meeting_participants (history kept).
--   * Members read the meetings they may join; every change goes through
--     the RPCs below. Room tokens are issued only by the meeting-token
--     Edge Function, which calls app_join_meeting() with the service role
--     after checking the caller.
--   * Notifications: scheduled, updated, cancelled, starting soon,
--     started (category "meetings", push per preferences).
--   * No audio or video is stored.
--
-- Re-runnable. Needs 010. No data is deleted.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Voice notes
-- ------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('voice-notes', 'voice-notes', false, 10485760,
        ARRAY['audio/mp4', 'audio/m4a', 'audio/x-m4a', 'audio/aac',
              'audio/ogg', 'audio/opus', 'audio/webm', 'audio/wav'])
ON CONFLICT (id) DO UPDATE SET
  public = false,
  file_size_limit = 10485760,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Voice notes: uploader and apartment can listen" ON storage.objects;
CREATE POLICY "Voice notes: uploader and apartment can listen"
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'voice-notes'
    AND (
      (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
      OR EXISTS (
        SELECT 1 FROM public.chat_messages cm
        WHERE cm.attachment_path = name
          AND cm.attachment_type = 'voice'
          AND cm.deleted_at IS NULL
          AND app_security.is_apartment_member(cm.apartment_id)
      )
    )
  );

DROP POLICY IF EXISTS "Voice notes: members record into their own folder" ON storage.objects;
CREATE POLICY "Voice notes: members record into their own folder"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'voice-notes'
    AND app_security.is_apartment_member(((storage.foldername(name))[1])::UUID)
    AND (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
  );

-- Same rule as chat attachments (migration 009)
DROP POLICY IF EXISTS "Voice notes: owner or admins delete" ON storage.objects;
CREATE POLICY "Voice notes: owner or admins delete"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'voice-notes'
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

ALTER TABLE public.chat_messages
  ADD COLUMN IF NOT EXISTS voice_duration_ms INT,
  ADD COLUMN IF NOT EXISTS voice_waveform SMALLINT[];

DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.chat_messages'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) LIKE '%attachment_type%'
      AND pg_get_constraintdef(oid) LIKE '%document%'
  LOOP
    EXECUTE format('ALTER TABLE public.chat_messages DROP CONSTRAINT %I', c);
  END LOOP;
END $$;
ALTER TABLE public.chat_messages
  ADD CONSTRAINT chat_messages_attachment_type_check
  CHECK (attachment_type IS NULL OR attachment_type IN ('image', 'document', 'video', 'audio', 'file', 'voice'));

-- One message per recording: a retried send can never post it twice
CREATE UNIQUE INDEX IF NOT EXISTS chat_messages_voice_path_uidx
  ON public.chat_messages(attachment_path) WHERE attachment_type = 'voice';

CREATE OR REPLACE FUNCTION public.trg_validate_voice_note()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_meta JSONB;
BEGIN
  -- Deleting the file (for everyone) clears the voice details too
  IF NEW.attachment_path IS NULL OR NEW.attachment_type IS DISTINCT FROM 'voice' THEN
    NEW.voice_duration_ms := NULL;
    NEW.voice_waveform := NULL;
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.attachment_path IS NOT DISTINCT FROM OLD.attachment_path
     AND NEW.voice_duration_ms IS NOT DISTINCT FROM OLD.voice_duration_ms
     AND NEW.voice_waveform IS NOT DISTINCT FROM OLD.voice_waveform THEN
    RETURN NEW;   -- e.g. a caption edit
  END IF;
  IF TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'invalid_voice_note';   -- recordings cannot be swapped
  END IF;

  IF NEW.voice_duration_ms IS NULL OR NEW.voice_duration_ms < 500 OR NEW.voice_duration_ms > 300000 THEN
    RAISE EXCEPTION 'invalid_voice_note';
  END IF;
  IF NEW.voice_waveform IS NOT NULL AND (
       COALESCE(array_length(NEW.voice_waveform, 1), 0) > 64
       OR EXISTS (SELECT 1 FROM unnest(NEW.voice_waveform) w WHERE w IS NULL OR w < 0 OR w > 100)) THEN
    RAISE EXCEPTION 'invalid_voice_note';
  END IF;
  IF NEW.attachment_mime IS NULL OR NEW.attachment_mime NOT IN
       ('audio/mp4', 'audio/m4a', 'audio/x-m4a', 'audio/aac', 'audio/ogg', 'audio/opus', 'audio/webm', 'audio/wav') THEN
    RAISE EXCEPTION 'invalid_voice_note';
  END IF;
  IF NEW.attachment_size IS NULL OR NEW.attachment_size <= 0 OR NEW.attachment_size > 10485760 THEN
    RAISE EXCEPTION 'invalid_voice_note';
  END IF;

  -- The recording must have been uploaded to the voice-notes bucket (the
  -- folder check in trg_validate_chat_message keeps it the sender's own)
  SELECT metadata INTO v_meta FROM storage.objects
  WHERE bucket_id = 'voice-notes' AND name = NEW.attachment_path;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'invalid_voice_note';
  END IF;
  IF v_meta IS NOT NULL AND (
       COALESCE((v_meta ->> 'size')::BIGINT, 0) > 10485760
       OR COALESCE(v_meta ->> 'mimetype', 'audio/') NOT LIKE 'audio/%') THEN
    RAISE EXCEPTION 'invalid_voice_note';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_validate_voice_note() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS validate_voice_note ON public.chat_messages;
CREATE TRIGGER validate_voice_note
  BEFORE INSERT OR UPDATE OF attachment_path, attachment_type, voice_duration_ms, voice_waveform
  ON public.chat_messages
  FOR EACH ROW EXECUTE FUNCTION public.trg_validate_voice_note();

-- Chat notifications name voice notes
CREATE OR REPLACE FUNCTION public.trg_notify_chat_message()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_sender TEXT;
  v_member RECORD;
  v_reply_to_user UUID;
  v_body TEXT;
  v_prefix TEXT;
BEGIN
  SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_sender
  FROM public.profiles WHERE id = NEW.user_id;
  v_sender := COALESCE(v_sender, 'A roommate');

  IF NEW.reply_to_id IS NOT NULL THEN
    SELECT user_id INTO v_reply_to_user FROM public.chat_messages WHERE id = NEW.reply_to_id;
  END IF;

  v_prefix := CASE
    WHEN NEW.attachment_type = 'voice' THEN
      '🎤 Voice note (' || (NEW.voice_duration_ms / 60000) || ':'
        || lpad(((NEW.voice_duration_ms / 1000) % 60)::TEXT, 2, '0') || ')'
    WHEN NEW.attachment_type = 'image' OR NEW.image_path IS NOT NULL THEN '📷 Photo'
    WHEN NEW.attachment_type = 'video' THEN '🎥 Video'
    WHEN NEW.attachment_type = 'audio' THEN '🎵 Audio'
    WHEN NEW.attachment_type = 'document' THEN '📄 ' || COALESCE(NEW.attachment_name, 'Document')
    WHEN NEW.attachment_path IS NOT NULL THEN '📎 ' || COALESCE(NEW.attachment_name, 'Attachment')
    ELSE NULL
  END;

  v_body := CASE
    WHEN length(trim(COALESCE(NEW.message, ''))) = 0 AND v_prefix IS NOT NULL THEN v_prefix
    WHEN v_prefix IS NOT NULL THEN v_prefix || ': ' || left(NEW.message, 160)
    ELSE left(NEW.message, 200)
  END;

  FOR v_member IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = NEW.apartment_id AND user_id <> NEW.user_id
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id,
      'chat',
      CASE WHEN v_member.user_id = v_reply_to_user
           THEN v_sender || ' replied to you' ELSE v_sender END,
      v_body,
      jsonb_build_object('route', '/chat', 'apartment_id', NEW.apartment_id, 'message_id', NEW.id),
      'chat_messages'
    );
  END LOOP;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_notify_chat_message() FROM PUBLIC, anon, authenticated;

-- Recordings no message uses any more (deleted messages, failed sends).
-- Only the cleanup Edge Function (service role) calls this.
CREATE OR REPLACE FUNCTION public.voice_note_orphans(p_min_age_hours INT DEFAULT 24, p_limit INT DEFAULT 500)
RETURNS SETOF TEXT
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT o.name FROM storage.objects o
  WHERE o.bucket_id = 'voice-notes'
    AND o.created_at < NOW() - make_interval(hours => GREATEST(p_min_age_hours, 1))
    AND NOT EXISTS (SELECT 1 FROM public.chat_messages cm WHERE cm.attachment_path = o.name)
  ORDER BY o.created_at
  LIMIT LEAST(GREATEST(p_limit, 1), 1000);
$$;
REVOKE ALL ON FUNCTION public.voice_note_orphans(INT, INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.voice_note_orphans(INT, INT) TO service_role;

-- ------------------------------------------------------------
-- 2. Meetings: tables
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.meetings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  host_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 120),
  description TEXT CHECK (description IS NULL OR length(description) <= 1000),
  kind TEXT NOT NULL CHECK (kind IN ('voice', 'video')),
  audience TEXT NOT NULL DEFAULT 'all' CHECK (audience IN ('all', 'invited')),
  status TEXT NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'live', 'ended', 'cancelled')),
  scheduled_at TIMESTAMPTZ,
  started_at TIMESTAMPTZ,
  ended_at TIMESTAMPTZ,
  reminder_sent_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS meetings_apartment_idx ON public.meetings(apartment_id, created_at DESC);
CREATE INDEX IF NOT EXISTS meetings_open_idx ON public.meetings(status, scheduled_at)
  WHERE status IN ('scheduled', 'live');

CREATE TABLE IF NOT EXISTS public.meeting_invitees (
  meeting_id UUID NOT NULL REFERENCES public.meetings(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  PRIMARY KEY (meeting_id, user_id)
);
CREATE INDEX IF NOT EXISTS meeting_invitees_user_idx ON public.meeting_invitees(user_id);

CREATE TABLE IF NOT EXISTS public.meeting_participants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  meeting_id UUID NOT NULL REFERENCES public.meetings(id) ON DELETE CASCADE,
  user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  joined_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  left_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS meeting_participants_meeting_idx ON public.meeting_participants(meeting_id, joined_at);
CREATE UNIQUE INDEX IF NOT EXISTS meeting_participants_open_uidx
  ON public.meeting_participants(meeting_id, user_id) WHERE left_at IS NULL;

-- May this user take part in this meeting? (member of its apartment, and
-- everyone is invited, or they host it, or they are on the list)
CREATE OR REPLACE FUNCTION app_security.can_join_meeting(p_meeting_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.meetings m
    JOIN public.apartment_members am
      ON am.apartment_id = m.apartment_id AND am.user_id = p_user_id
    WHERE m.id = p_meeting_id
      AND (m.audience = 'all' OR m.host_id = p_user_id
           OR EXISTS (SELECT 1 FROM public.meeting_invitees i
                      WHERE i.meeting_id = m.id AND i.user_id = p_user_id))
  );
$$;
REVOKE ALL ON FUNCTION app_security.can_join_meeting(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.can_join_meeting(UUID, UUID) TO authenticated, service_role;

ALTER TABLE public.meetings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meeting_invitees ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meeting_participants ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members see the meetings they may join" ON public.meetings;
CREATE POLICY "Members see the meetings they may join"
  ON public.meetings FOR SELECT TO authenticated
  USING (app_security.can_join_meeting(id, (SELECT auth.uid())));

DROP POLICY IF EXISTS "Meeting invitees visible with the meeting" ON public.meeting_invitees;
CREATE POLICY "Meeting invitees visible with the meeting"
  ON public.meeting_invitees FOR SELECT TO authenticated
  USING (app_security.can_join_meeting(meeting_id, (SELECT auth.uid())));

DROP POLICY IF EXISTS "Meeting attendance visible with the meeting" ON public.meeting_participants;
CREATE POLICY "Meeting attendance visible with the meeting"
  ON public.meeting_participants FOR SELECT TO authenticated
  USING (app_security.can_join_meeting(meeting_id, (SELECT auth.uid())));

-- Reads only; every change goes through the functions below
REVOKE INSERT, UPDATE, DELETE ON public.meetings, public.meeting_invitees, public.meeting_participants
  FROM anon, authenticated;
GRANT SELECT ON public.meetings, public.meeting_invitees, public.meeting_participants TO authenticated;
REVOKE ALL ON public.meetings, public.meeting_invitees, public.meeting_participants FROM anon;

-- ------------------------------------------------------------
-- 3. Meeting notifications
-- ------------------------------------------------------------
ALTER TABLE public.notification_preferences
  ADD COLUMN IF NOT EXISTS meetings BOOLEAN NOT NULL DEFAULT TRUE;

ALTER TABLE public.notifications DROP CONSTRAINT IF EXISTS notifications_type_check;
ALTER TABLE public.notifications
  ADD CONSTRAINT notifications_type_check
  CHECK (type IN ('chat', 'laundry', 'update', 'system', 'general', 'chore', 'expense', 'poll', 'meeting'));

-- Tells everyone who may join (never the person who acted: notify_user)
CREATE OR REPLACE FUNCTION app_security.notify_meeting(p_meeting public.meetings, p_title TEXT, p_message TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_member RECORD;
BEGIN
  FOR v_member IN
    SELECT am.user_id FROM public.apartment_members am
    WHERE am.apartment_id = p_meeting.apartment_id
      AND app_security.can_join_meeting(p_meeting.id, am.user_id)
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id, 'meeting', p_title, p_message,
      jsonb_build_object('route', '/meetings/' || p_meeting.id, 'meeting_id', p_meeting.id,
                         'apartment_id', p_meeting.apartment_id),
      'meetings'
    );
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION app_security.notify_meeting(public.meetings, TEXT, TEXT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION app_security.meeting_when(p_at TIMESTAMPTZ)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT to_char(p_at AT TIME ZONE 'UTC', 'Dy DD Mon HH24:MI') || ' UTC';
$$;

CREATE OR REPLACE FUNCTION app_security.meeting_kind_label(p_kind TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN p_kind = 'video' THEN 'Video meeting' ELSE 'Voice meeting' END;
$$;

CREATE OR REPLACE FUNCTION app_security.meeting_json(p_meeting public.meetings)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT to_jsonb(p_meeting) || jsonb_build_object(
    'invitees', COALESCE((SELECT jsonb_agg(user_id) FROM public.meeting_invitees WHERE meeting_id = p_meeting.id), '[]'::JSONB)
  );
$$;
REVOKE ALL ON FUNCTION app_security.meeting_json(public.meetings) FROM PUBLIC, anon, authenticated;

-- Invitees must be members of the apartment; the host is always included
CREATE OR REPLACE FUNCTION app_security.set_meeting_invitees(p_meeting public.meetings, p_invitees UUID[])
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  DELETE FROM public.meeting_invitees WHERE meeting_id = p_meeting.id;
  IF p_meeting.audience = 'invited' THEN
    IF EXISTS (SELECT 1 FROM unnest(COALESCE(p_invitees, '{}'::UUID[])) u
               WHERE NOT EXISTS (SELECT 1 FROM public.apartment_members am
                                 WHERE am.apartment_id = p_meeting.apartment_id AND am.user_id = u)) THEN
      RAISE EXCEPTION 'meeting_invalid_invitee';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM unnest(COALESCE(p_invitees, '{}'::UUID[])) u
                   WHERE u IS DISTINCT FROM p_meeting.host_id) THEN
      RAISE EXCEPTION 'meeting_no_invitees';
    END IF;
    INSERT INTO public.meeting_invitees (meeting_id, user_id)
    SELECT DISTINCT p_meeting.id, u
    FROM unnest(array_append(COALESCE(p_invitees, '{}'::UUID[]), p_meeting.host_id)) u
    WHERE u IS NOT NULL;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION app_security.set_meeting_invitees(public.meetings, UUID[]) FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------
-- 4. Meeting RPCs
-- ------------------------------------------------------------
-- Any member creates a meeting: instant (starts now) or scheduled.
CREATE OR REPLACE FUNCTION public.create_meeting(
  p_apartment_id UUID,
  p_title TEXT,
  p_kind TEXT,
  p_audience TEXT DEFAULT 'all',
  p_invitees UUID[] DEFAULT NULL,
  p_scheduled_at TIMESTAMPTZ DEFAULT NULL,
  p_description TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_meeting public.meetings;
  v_host_name TEXT;
  v_instant BOOLEAN := p_scheduled_at IS NULL;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF NOT app_security.is_apartment_member(p_apartment_id) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_kind NOT IN ('voice', 'video') OR p_audience NOT IN ('all', 'invited') THEN
    RAISE EXCEPTION 'meeting_invalid';
  END IF;
  IF p_title IS NULL OR length(trim(p_title)) NOT BETWEEN 1 AND 120
     OR length(COALESCE(p_description, '')) > 1000 THEN
    RAISE EXCEPTION 'meeting_invalid';
  END IF;
  IF NOT v_instant AND (p_scheduled_at <= NOW() OR p_scheduled_at > NOW() + INTERVAL '366 days') THEN
    RAISE EXCEPTION 'meeting_time_invalid';
  END IF;
  -- One live meeting per host: a double tap cannot start two
  IF v_instant AND EXISTS (SELECT 1 FROM public.meetings
                           WHERE host_id = v_caller AND status = 'live') THEN
    RAISE EXCEPTION 'meeting_already_live';
  END IF;

  INSERT INTO public.meetings (apartment_id, host_id, title, description, kind, audience,
                               status, scheduled_at, started_at)
  VALUES (p_apartment_id, v_caller, trim(p_title), NULLIF(trim(COALESCE(p_description, '')), ''),
          p_kind, p_audience,
          CASE WHEN v_instant THEN 'live' ELSE 'scheduled' END,
          p_scheduled_at, CASE WHEN v_instant THEN NOW() END)
  RETURNING * INTO v_meeting;
  PERFORM app_security.set_meeting_invitees(v_meeting, p_invitees);

  SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_host_name FROM public.profiles WHERE id = v_caller;
  IF v_instant THEN
    PERFORM app_security.notify_meeting(v_meeting,
      COALESCE(v_host_name, 'A roommate') || ' started a meeting',
      app_security.meeting_kind_label(v_meeting.kind) || ': ' || v_meeting.title || '. Tap to join.');
  ELSE
    PERFORM app_security.notify_meeting(v_meeting,
      'Meeting scheduled: ' || v_meeting.title,
      app_security.meeting_kind_label(v_meeting.kind) || ' on ' || app_security.meeting_when(v_meeting.scheduled_at)
        || ', hosted by ' || COALESCE(v_host_name, 'a roommate') || '.');
  END IF;
  RETURN app_security.meeting_json(v_meeting);
END;
$$;
REVOKE ALL ON FUNCTION public.create_meeting(UUID, TEXT, TEXT, TEXT, UUID[], TIMESTAMPTZ, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_meeting(UUID, TEXT, TEXT, TEXT, UUID[], TIMESTAMPTZ, TEXT) TO authenticated;

-- Host (or an apartment admin) edits a meeting that has not started
CREATE OR REPLACE FUNCTION public.update_meeting(
  p_meeting_id UUID,
  p_title TEXT,
  p_kind TEXT,
  p_audience TEXT,
  p_invitees UUID[],
  p_scheduled_at TIMESTAMPTZ,
  p_description TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_meeting public.meetings;
  v_before UUID[];
  v_user UUID;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_meeting FROM public.meetings WHERE id = p_meeting_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.can_join_meeting(p_meeting_id, v_caller) THEN
    RAISE EXCEPTION 'meeting_not_found';
  END IF;
  IF v_meeting.host_id IS DISTINCT FROM v_caller AND NOT app_security.is_apartment_admin(v_meeting.apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;
  IF v_meeting.status <> 'scheduled' THEN RAISE EXCEPTION 'meeting_not_editable'; END IF;
  IF p_kind NOT IN ('voice', 'video') OR p_audience NOT IN ('all', 'invited')
     OR p_title IS NULL OR length(trim(p_title)) NOT BETWEEN 1 AND 120
     OR length(COALESCE(p_description, '')) > 1000 THEN
    RAISE EXCEPTION 'meeting_invalid';
  END IF;
  IF p_scheduled_at IS NULL OR p_scheduled_at <= NOW() OR p_scheduled_at > NOW() + INTERVAL '366 days' THEN
    RAISE EXCEPTION 'meeting_time_invalid';
  END IF;

  -- People who could join before the change also hear about it
  SELECT array_agg(am.user_id) INTO v_before FROM public.apartment_members am
  WHERE am.apartment_id = v_meeting.apartment_id
    AND app_security.can_join_meeting(v_meeting.id, am.user_id);

  UPDATE public.meetings
  SET title = trim(p_title), description = NULLIF(trim(COALESCE(p_description, '')), ''),
      kind = p_kind, audience = p_audience, scheduled_at = p_scheduled_at,
      reminder_sent_at = CASE WHEN p_scheduled_at IS DISTINCT FROM scheduled_at THEN NULL ELSE reminder_sent_at END,
      updated_at = NOW()
  WHERE id = p_meeting_id RETURNING * INTO v_meeting;
  PERFORM app_security.set_meeting_invitees(v_meeting, p_invitees);

  PERFORM app_security.notify_meeting(v_meeting, 'Meeting updated: ' || v_meeting.title,
    app_security.meeting_kind_label(v_meeting.kind) || ' on ' || app_security.meeting_when(v_meeting.scheduled_at) || '.');
  -- Removed from the list: told once, without a link to a meeting they can no longer see
  FOREACH v_user IN ARRAY COALESCE(v_before, '{}'::UUID[]) LOOP
    IF NOT app_security.can_join_meeting(v_meeting.id, v_user) THEN
      PERFORM app_security.notify_user(v_user, 'meeting', 'Meeting changed: ' || v_meeting.title,
        'You are no longer invited to this meeting.',
        jsonb_build_object('route', '/meetings', 'apartment_id', v_meeting.apartment_id), 'meetings');
    END IF;
  END LOOP;
  RETURN app_security.meeting_json(v_meeting);
END;
$$;
REVOKE ALL ON FUNCTION public.update_meeting(UUID, TEXT, TEXT, TEXT, UUID[], TIMESTAMPTZ, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_meeting(UUID, TEXT, TEXT, TEXT, UUID[], TIMESTAMPTZ, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.cancel_meeting(p_meeting_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_meeting public.meetings;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_meeting FROM public.meetings WHERE id = p_meeting_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.can_join_meeting(p_meeting_id, v_caller) THEN
    RAISE EXCEPTION 'meeting_not_found';
  END IF;
  IF v_meeting.host_id IS DISTINCT FROM v_caller AND NOT app_security.is_apartment_admin(v_meeting.apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;
  IF v_meeting.status <> 'scheduled' THEN RAISE EXCEPTION 'meeting_not_editable'; END IF;
  UPDATE public.meetings SET status = 'cancelled', updated_at = NOW()
  WHERE id = p_meeting_id RETURNING * INTO v_meeting;
  PERFORM app_security.notify_meeting(v_meeting, 'Meeting cancelled: ' || v_meeting.title,
    'The meeting planned for ' || app_security.meeting_when(v_meeting.scheduled_at) || ' will not take place.');
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_meeting(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_meeting(UUID) TO authenticated;

-- The host starts a scheduled meeting (from 15 minutes before its time)
CREATE OR REPLACE FUNCTION public.start_meeting(p_meeting_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_meeting public.meetings;
  v_host_name TEXT;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_meeting FROM public.meetings WHERE id = p_meeting_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.can_join_meeting(p_meeting_id, v_caller) THEN
    RAISE EXCEPTION 'meeting_not_found';
  END IF;
  IF v_meeting.status = 'live' THEN RETURN app_security.meeting_json(v_meeting); END IF;
  IF v_meeting.host_id IS DISTINCT FROM v_caller THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF v_meeting.status <> 'scheduled' THEN RAISE EXCEPTION 'meeting_not_editable'; END IF;
  IF v_meeting.scheduled_at > NOW() + INTERVAL '15 minutes' THEN RAISE EXCEPTION 'meeting_too_early'; END IF;
  IF EXISTS (SELECT 1 FROM public.meetings WHERE host_id = v_caller AND status = 'live') THEN
    RAISE EXCEPTION 'meeting_already_live';
  END IF;

  UPDATE public.meetings SET status = 'live', started_at = NOW(), updated_at = NOW()
  WHERE id = p_meeting_id RETURNING * INTO v_meeting;
  SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_host_name FROM public.profiles WHERE id = v_caller;
  PERFORM app_security.notify_meeting(v_meeting,
    COALESCE(v_host_name, 'A roommate') || ' started the meeting',
    v_meeting.title || ' is live. Tap to join.');
  RETURN app_security.meeting_json(v_meeting);
END;
$$;
REVOKE ALL ON FUNCTION public.start_meeting(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_meeting(UUID) TO authenticated;

-- Ends a live meeting for everyone (host or apartment admin). The app
-- also asks the meeting-token function to close the LiveKit room.
CREATE OR REPLACE FUNCTION public.end_meeting(p_meeting_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_meeting public.meetings;
BEGIN
  IF v_caller IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_meeting FROM public.meetings WHERE id = p_meeting_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.can_join_meeting(p_meeting_id, v_caller) THEN
    RAISE EXCEPTION 'meeting_not_found';
  END IF;
  IF v_meeting.host_id IS DISTINCT FROM v_caller AND NOT app_security.is_apartment_admin(v_meeting.apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;
  IF v_meeting.status <> 'live' THEN RETURN; END IF;
  UPDATE public.meetings SET status = 'ended', ended_at = NOW(), updated_at = NOW()
  WHERE id = p_meeting_id;
  UPDATE public.meeting_participants SET left_at = NOW()
  WHERE meeting_id = p_meeting_id AND left_at IS NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.end_meeting(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.end_meeting(UUID) TO authenticated;

-- Called only by the meeting-token Edge Function (service role) after it
-- verified the caller's session. Checks everything again, records the
-- join and returns what the room token needs.
CREATE OR REPLACE FUNCTION public.app_join_meeting(p_user_id UUID, p_meeting_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_meeting public.meetings;
  v_name TEXT;
BEGIN
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT * INTO v_meeting FROM public.meetings WHERE id = p_meeting_id;
  IF NOT FOUND OR NOT app_security.can_join_meeting(p_meeting_id, p_user_id) THEN
    RAISE EXCEPTION 'meeting_not_found';
  END IF;
  IF v_meeting.status <> 'live' THEN RAISE EXCEPTION 'meeting_not_live'; END IF;

  INSERT INTO public.meeting_participants (meeting_id, user_id)
  VALUES (p_meeting_id, p_user_id)
  ON CONFLICT (meeting_id, user_id) WHERE left_at IS NULL DO NOTHING;

  SELECT COALESCE(NULLIF(name, ''), 'Roommate') INTO v_name FROM public.profiles WHERE id = p_user_id;
  RETURN jsonb_build_object(
    'room', 'ellimate-' || v_meeting.id,
    'identity', p_user_id,
    'name', COALESCE(v_name, 'Roommate'),
    'kind', v_meeting.kind,
    'title', v_meeting.title,
    'is_host', v_meeting.host_id = p_user_id
  );
END;
$$;
REVOKE ALL ON FUNCTION public.app_join_meeting(UUID, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_join_meeting(UUID, UUID) TO service_role;

-- Used by the Edge Function before closing a room for everyone
CREATE OR REPLACE FUNCTION public.app_meeting_room(p_meeting_id UUID)
RETURNS TEXT
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT 'ellimate-' || id FROM public.meetings WHERE id = p_meeting_id AND status = 'ended';
$$;
REVOKE ALL ON FUNCTION public.app_meeting_room(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.app_meeting_room(UUID) TO service_role;

-- The caller leaves (closes their open attendance record)
CREATE OR REPLACE FUNCTION public.leave_meeting(p_meeting_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  UPDATE public.meeting_participants SET left_at = NOW()
  WHERE meeting_id = p_meeting_id AND user_id = (SELECT auth.uid()) AND left_at IS NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.leave_meeting(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.leave_meeting(UUID) TO authenticated;

-- Former members leave every meeting of the apartment at once
CREATE OR REPLACE FUNCTION public.trg_meeting_member_left()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.meeting_participants p SET left_at = NOW()
  FROM public.meetings m
  WHERE p.meeting_id = m.id AND m.apartment_id = OLD.apartment_id
    AND p.user_id = OLD.user_id AND p.left_at IS NULL;
  DELETE FROM public.meeting_invitees i
  USING public.meetings m
  WHERE i.meeting_id = m.id AND m.apartment_id = OLD.apartment_id
    AND i.user_id = OLD.user_id AND m.status IN ('scheduled', 'live');
  RETURN OLD;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_meeting_member_left() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS on_member_left_meetings ON public.apartment_members;
CREATE TRIGGER on_member_left_meetings
  AFTER DELETE ON public.apartment_members
  FOR EACH ROW EXECUTE FUNCTION public.trg_meeting_member_left();

-- Every minute (pg_cron): "starting soon" reminders, meetings never
-- started, and live meetings everyone left long ago.
CREATE OR REPLACE FUNCTION public.process_meeting_schedule()
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_meeting public.meetings;
  v_count INT := 0;
BEGIN
  FOR v_meeting IN
    UPDATE public.meetings SET reminder_sent_at = NOW()
    WHERE status = 'scheduled' AND reminder_sent_at IS NULL
      AND scheduled_at <= NOW() + INTERVAL '10 minutes'
      AND scheduled_at > NOW() - INTERVAL '30 minutes'
    RETURNING *
  LOOP
    v_count := v_count + 1;
    PERFORM app_security.notify_meeting(v_meeting, 'Meeting soon: ' || v_meeting.title,
      app_security.meeting_kind_label(v_meeting.kind) || ' at ' || app_security.meeting_when(v_meeting.scheduled_at)
        || '. You can join once the host starts it.');
  END LOOP;

  UPDATE public.meetings SET status = 'cancelled', updated_at = NOW()
  WHERE status = 'scheduled' AND scheduled_at < NOW() - INTERVAL '12 hours';

  UPDATE public.meetings m SET status = 'ended', ended_at = NOW(), updated_at = NOW()
  WHERE m.status = 'live' AND m.started_at < NOW() - INTERVAL '2 hours'
    AND NOT EXISTS (SELECT 1 FROM public.meeting_participants p
                    WHERE p.meeting_id = m.id
                      AND (p.left_at IS NULL OR p.left_at > NOW() - INTERVAL '2 hours'));
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.process_meeting_schedule() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_meeting_schedule() TO service_role;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'ellimate-meeting-schedule';
    PERFORM cron.schedule('ellimate-meeting-schedule', '* * * * *', 'SELECT public.process_meeting_schedule();');
  ELSE
    RAISE NOTICE 'pg_cron not enabled: meeting reminders will not be sent.';
  END IF;
END $$;

-- ------------------------------------------------------------
-- 5. Realtime
-- ------------------------------------------------------------
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['meetings', 'meeting_participants', 'meeting_invitees'] LOOP
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
       AND NOT EXISTS (SELECT 1 FROM pg_publication_tables
                       WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END $$;
