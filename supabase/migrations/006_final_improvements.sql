-- ============================================================
-- ElliMate migration 006 — Final Improvements
--   1. Notification recipients (laundry cancellations, chore completions)
--   2. Roommate profile access & email/phone/bio privacy + apartment isolation
--   3. Administrator chat moderation (soft-delete with deleted_by audit)
--   4. Chat files, pictures & attachments (chat-attachments private bucket)
--
-- Additive and safe to re-run. Preserves all existing data & RLS.
-- ============================================================

-- ============================================================
-- 1. NOTIFICATION RECIPIENTS
-- ============================================================

-- 1.1 Notify other apartment members when a laundry slot is cancelled
--     (so affected roommates know a slot became available).
CREATE OR REPLACE FUNCTION public.trg_notify_booking_cancelled()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user_name TEXT;
  v_member RECORD;
BEGIN
  IF NEW.status = 'cancelled' AND OLD.status <> 'cancelled' THEN
    SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_user_name
    FROM public.profiles WHERE id = NEW.user_id;

    FOR v_member IN
      SELECT user_id FROM public.apartment_members
      WHERE apartment_id = NEW.apartment_id
        AND user_id <> NEW.user_id
    LOOP
      PERFORM app_security.notify_user(
        v_member.user_id,
        'laundry',
        'Laundry slot available',
        COALESCE(v_user_name, 'A roommate') || ' cancelled their slot on '
          || to_char(NEW.booking_date, 'Dy DD Mon') || ' at '
          || to_char(NEW.start_time, 'HH24:MI') || '-' || to_char(NEW.end_time, 'HH24:MI') || '.',
        jsonb_build_object(
          'route', '/laundry',
          'apartment_id', NEW.apartment_id,
          'booking_id', NEW.id
        ),
        'laundry_reminders'
      );
    END LOOP;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_laundry_booking_cancelled ON public.laundry_bookings;
CREATE TRIGGER on_laundry_booking_cancelled
  AFTER UPDATE OF status ON public.laundry_bookings
  FOR EACH ROW EXECUTE FUNCTION public.trg_notify_booking_cancelled();

-- 1.2 Chores completion: notify apartment admins AND co-assignees (excluding actor)
CREATE OR REPLACE FUNCTION public.trg_notify_chore()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor UUID := (SELECT auth.uid());
  v_actor_name TEXT;
  v_member RECORD;
  v_due TEXT := to_char(NEW.due_date, 'Dy DD Mon')
    || COALESCE(' ' || to_char(NEW.due_time, 'HH24:MI'), '');
BEGIN
  IF current_setting('ellimate.chore_spawn', true) = 'on' THEN
    RETURN NEW;
  END IF;

  IF COALESCE(current_setting('ellimate.chore_save', true), 'off') <> 'on'
     AND (TG_OP = 'INSERT'
          OR (TG_OP = 'UPDATE' AND NEW.assigned_to IS DISTINCT FROM OLD.assigned_to
              AND NEW.assigned_to IS NOT NULL AND NEW.status = 'pending')) THEN
    FOR v_member IN
      SELECT user_id FROM public.apartment_members
      WHERE apartment_id = NEW.apartment_id
        AND (NEW.assigned_to IS NULL OR user_id = NEW.assigned_to)
        AND user_id IS DISTINCT FROM v_actor
    LOOP
      PERFORM app_security.notify_user(
        v_member.user_id, 'chore',
        CASE WHEN TG_OP = 'INSERT' THEN 'New chore: ' ELSE 'Chore assigned to you: ' END
          || NEW.title,
        'Due ' || v_due || '.',
        jsonb_build_object('route', '/chores', 'chore_id', NEW.id,
                           'apartment_id', NEW.apartment_id),
        'chores'
      );
    END LOOP;
  ELSIF TG_OP = 'UPDATE' AND NEW.status = 'completed' AND OLD.status = 'pending' THEN
    SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_actor_name
    FROM public.profiles WHERE id = NEW.completed_by;

    FOR v_member IN
      SELECT DISTINCT m.user_id
      FROM public.apartment_members m
      LEFT JOIN public.chore_assignees ca
        ON ca.chore_id = NEW.id AND ca.user_id = m.user_id
      WHERE m.apartment_id = NEW.apartment_id
        AND m.user_id IS DISTINCT FROM NEW.completed_by
        AND (m.role = 'admin' OR ca.user_id IS NOT NULL)
    LOOP
      PERFORM app_security.notify_user(
        v_member.user_id, 'chore', 'Chore completed',
        COALESCE(v_actor_name, 'A roommate') || ' completed "' || NEW.title || '".',
        jsonb_build_object('route', '/chores', 'chore_id', NEW.id,
                           'apartment_id', NEW.apartment_id),
        'chores'
      );
    END LOOP;
  END IF;
  RETURN NEW;
END;
$$;

-- ============================================================
-- 2. ROOMMATE PROFILE ACCESS & PRIVACY
-- ============================================================

ALTER TABLE public.profile_contact
  ADD COLUMN IF NOT EXISTS email_visibility TEXT NOT NULL DEFAULT 'members';

DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.profile_contact'::regclass
      AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%email_visibility%'
  LOOP
    EXECUTE format('ALTER TABLE public.profile_contact DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.profile_contact
  ADD CONSTRAINT profile_contact_email_visibility_check
  CHECK (email_visibility IN ('members', 'admins', 'private'));

-- All apartment members can view fellow apartment members' profiles.
-- Private fields are never exposed even to admins.
-- If p_apartment_id is supplied, both caller and target must share that apartment.
CREATE OR REPLACE FUNCTION public.get_roommate_profile(
  p_user_id UUID,
  p_apartment_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_apartment_id UUID;
  v_viewer_admin BOOLEAN;
  v_contact public.profile_contact;
  v_result JSONB;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT me.apartment_id, me.role = 'admin' INTO v_apartment_id, v_viewer_admin
  FROM public.apartment_members me
  JOIN public.apartment_members them
    ON them.apartment_id = me.apartment_id AND them.user_id = p_user_id
  WHERE me.user_id = v_caller
    AND (p_apartment_id IS NULL OR me.apartment_id = p_apartment_id)
  ORDER BY (me.role = 'admin') DESC
  LIMIT 1;

  IF v_apartment_id IS NULL THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  SELECT * INTO v_contact FROM public.profile_contact WHERE user_id = p_user_id;

  SELECT jsonb_build_object(
    'id', p.id,
    'name', p.name,
    'email', CASE
      WHEN p_user_id = v_caller
        OR COALESCE(v_contact.email_visibility, 'members') = 'members'
        OR (v_contact.email_visibility = 'admins' AND v_viewer_admin)
      THEN p.email ELSE NULL END,
    'avatar_url', p.avatar_url,
    'phone', CASE
      WHEN p_user_id = v_caller
        OR v_contact.phone_visibility = 'members'
        OR (v_contact.phone_visibility = 'admins' AND v_viewer_admin)
      THEN v_contact.phone END,
    'bio', CASE
      WHEN p_user_id = v_caller
        OR COALESCE(v_contact.bio_visibility, 'members') = 'members'
        OR (v_contact.bio_visibility = 'admins' AND v_viewer_admin)
      THEN v_contact.bio END,
    'member_since', p.created_at,
    'role', m.role,
    'joined_at', m.joined_at,
    'apartment_name', a.name,
    'viewer_is_admin', v_viewer_admin,
    'chores_pending', (SELECT COUNT(*) FROM public.chores ch
                       JOIN public.chore_assignees ca ON ca.chore_id = ch.id
                       WHERE ch.apartment_id = v_apartment_id
                         AND ca.user_id = p.id AND ch.status = 'pending'),
    'chores_completed', (SELECT COUNT(*) FROM public.chore_completions cc
                         WHERE cc.apartment_id = v_apartment_id
                           AND cc.completed_by = p.id AND cc.undone_at IS NULL)
  ) INTO v_result
  FROM public.profiles p
  JOIN public.apartment_members m
    ON m.user_id = p.id AND m.apartment_id = v_apartment_id
  JOIN public.apartments a ON a.id = v_apartment_id
  WHERE p.id = p_user_id;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.get_roommate_profile(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_roommate_profile(UUID, UUID) TO authenticated;

-- ============================================================
-- 3. ADMINISTRATOR CHAT MODERATION & 4. CHAT ATTACHMENTS
-- ============================================================

ALTER TABLE public.chat_messages
  ADD COLUMN IF NOT EXISTS deleted_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS attachment_path TEXT,
  ADD COLUMN IF NOT EXISTS attachment_name TEXT,
  ADD COLUMN IF NOT EXISTS attachment_mime TEXT,
  ADD COLUMN IF NOT EXISTS attachment_size BIGINT,
  ADD COLUMN IF NOT EXISTS attachment_type TEXT;

DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.chat_messages'::regclass
      AND contype = 'c'
      AND (pg_get_constraintdef(oid) LIKE '%attachment_type%'
           OR pg_get_constraintdef(oid) LIKE '%message%')
  LOOP
    EXECUTE format('ALTER TABLE public.chat_messages DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.chat_messages
  ADD CONSTRAINT chat_messages_attachment_type_check
  CHECK (attachment_type IS NULL OR attachment_type IN ('image', 'document', 'video', 'audio', 'file'));

ALTER TABLE public.chat_messages
  ADD CONSTRAINT chat_messages_content_check
  CHECK (
    deleted_at IS NOT NULL
    OR length(trim(COALESCE(message, ''))) > 0
    OR attachment_path IS NOT NULL
    OR image_path IS NOT NULL
  );

-- Soft-delete: author can delete own message; apartment admin can delete any
-- message in their own apartment. Content & attachment metadata are cleared.
CREATE OR REPLACE FUNCTION public.delete_chat_message(p_message_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_msg public.chat_messages;
  v_is_admin BOOLEAN;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT * INTO v_msg FROM public.chat_messages WHERE id = p_message_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_found';
  END IF;

  IF NOT app_security.is_apartment_member(v_msg.apartment_id) THEN
    RAISE EXCEPTION 'not_your_message';
  END IF;

  v_is_admin := app_security.is_apartment_admin(v_msg.apartment_id);

  IF v_msg.user_id <> v_caller AND NOT v_is_admin THEN
    RAISE EXCEPTION 'not_your_message';
  END IF;

  IF v_msg.deleted_at IS NOT NULL THEN
    RETURN to_jsonb(v_msg);
  END IF;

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

  RETURN to_jsonb(v_msg);
END;
$$;

REVOKE ALL ON FUNCTION public.delete_chat_message(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_chat_message(UUID) TO authenticated;

-- Update chat notification trigger for attachments (images, documents, video, audio, files)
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

-- Private storage bucket for all apartment chat attachments (25 MB limit)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'chat-attachments',
  'chat-attachments',
  false,
  26214400, -- 25 MB limit
  ARRAY[
    'image/jpeg', 'image/jpg', 'image/png', 'image/webp', 'image/gif',
    'application/pdf',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'application/vnd.ms-powerpoint',
    'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'text/plain', 'text/csv',
    'video/mp4', 'video/quicktime', 'video/webm',
    'audio/mpeg', 'audio/mp4', 'audio/x-m4a', 'audio/wav', 'audio/aac', 'audio/ogg',
    'application/octet-stream'
  ]
)
ON CONFLICT (id) DO UPDATE SET
  public = false,
  file_size_limit = 26214400;

-- Storage path convention: <apartment_id>/<user_id>/<filename>
DROP POLICY IF EXISTS "Apartment members can view chat attachments" ON storage.objects;
CREATE POLICY "Apartment members can view chat attachments"
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'chat-attachments'
    AND app_security.is_apartment_member(((storage.foldername(name))[1])::UUID)
  );

DROP POLICY IF EXISTS "Apartment members can upload chat attachments" ON storage.objects;
CREATE POLICY "Apartment members can upload chat attachments"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'chat-attachments'
    AND app_security.is_apartment_member(((storage.foldername(name))[1])::UUID)
    AND (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
  );

DROP POLICY IF EXISTS "Owners or admins can delete chat attachments" ON storage.objects;
CREATE POLICY "Owners or admins can delete chat attachments"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'chat-attachments'
    AND (
      (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
      OR app_security.is_apartment_admin(((storage.foldername(name))[1])::UUID)
    )
  );

