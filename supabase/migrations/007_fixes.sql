-- ============================================================
-- ElliMate migration 007 — fixes after 006
--   1. Roommate profiles: 006 added get_roommate_profile(uuid, uuid) next
--      to 005's get_roommate_profile(uuid). PostgREST cannot choose between
--      them (error PGRST203), so opening any roommate profile failed.
--      The old one-argument version is removed.
--   2. Chat attachments: any file type is accepted (25 MB limit), files are
--      readable only while a live message in your apartment points at them,
--      and must be uploaded into the sender's own folder.
--   3. Deleting a message (by its sender or an apartment admin) again
--      removes the notification copies of its text; editing the caption of
--      an attachment may leave it empty.
--
-- Safe to re-run. Run after 006. No data is removed.
-- ============================================================

-- 1. ----------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_roommate_profile(UUID);

-- 2. ----------------------------------------------------------------------
UPDATE storage.buckets
SET public = false,
    file_size_limit = 26214400,   -- 25 MB
    allowed_mime_types = NULL     -- every file type
WHERE id = 'chat-attachments';

DROP POLICY IF EXISTS "Apartment members can view chat attachments" ON storage.objects;
CREATE POLICY "Apartment members can view chat attachments"
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'chat-attachments'
    AND (
      -- the uploader (needed between upload and sending the message)
      (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
      -- roommates, while a message that is not deleted uses the file
      OR EXISTS (
        SELECT 1 FROM public.chat_messages cm
        WHERE cm.attachment_path = name
          AND cm.deleted_at IS NULL
          AND app_security.is_apartment_member(cm.apartment_id)
      )
    )
  );

CREATE INDEX IF NOT EXISTS chat_messages_attachment_path_idx
  ON public.chat_messages(attachment_path) WHERE attachment_path IS NOT NULL;
CREATE INDEX IF NOT EXISTS chat_messages_image_path_idx
  ON public.chat_messages(image_path) WHERE image_path IS NOT NULL;

-- Replies stay in the apartment; files must be in the sender's own folder.
CREATE OR REPLACE FUNCTION public.trg_validate_chat_message()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_prefix TEXT := NEW.apartment_id::TEXT || '/' || NEW.user_id::TEXT || '/%';
BEGIN
  IF NEW.reply_to_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.chat_messages
    WHERE id = NEW.reply_to_id AND apartment_id = NEW.apartment_id
  ) THEN
    RAISE EXCEPTION 'invalid_reply';
  END IF;

  IF NEW.image_path IS NOT NULL AND NEW.image_path NOT LIKE v_prefix THEN
    RAISE EXCEPTION 'invalid_image';
  END IF;

  IF NEW.attachment_path IS NOT NULL AND NEW.attachment_path NOT LIKE v_prefix THEN
    RAISE EXCEPTION 'invalid_attachment';
  END IF;

  IF NEW.attachment_name IS NOT NULL THEN
    NEW.attachment_name := left(NEW.attachment_name, 255);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validate_chat_message ON public.chat_messages;
CREATE TRIGGER trg_validate_chat_message
  BEFORE INSERT ON public.chat_messages
  FOR EACH ROW EXECUTE FUNCTION public.trg_validate_chat_message();

-- 3. ----------------------------------------------------------------------
-- Sender can delete their own message; an apartment admin can delete any
-- message in their apartment's chat. Text and attachment are cleared.
CREATE OR REPLACE FUNCTION public.delete_chat_message(p_message_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_msg public.chat_messages;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT * INTO v_msg FROM public.chat_messages WHERE id = p_message_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_msg.apartment_id) THEN
    RAISE EXCEPTION 'not_your_message';
  END IF;

  IF v_msg.user_id <> v_caller
     AND NOT app_security.is_apartment_admin(v_msg.apartment_id) THEN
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

  -- Notification copies of the text go too
  DELETE FROM public.notifications
  WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;

  RETURN to_jsonb(v_msg);
END;
$$;
REVOKE ALL ON FUNCTION public.delete_chat_message(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_chat_message(UUID) TO authenticated;

-- Only the sender edits. A message with a file may have an empty caption.
CREATE OR REPLACE FUNCTION public.edit_chat_message(
  p_message_id UUID,
  p_message TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_msg public.chat_messages;
  v_text TEXT := trim(COALESCE(p_message, ''));
  v_has_file BOOLEAN;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF length(v_text) > 5000 THEN
    RAISE EXCEPTION 'invalid_message';
  END IF;

  SELECT * INTO v_msg FROM public.chat_messages WHERE id = p_message_id FOR UPDATE;
  IF NOT FOUND OR v_msg.user_id <> v_caller
     OR NOT app_security.is_apartment_member(v_msg.apartment_id) THEN
    RAISE EXCEPTION 'not_your_message';
  END IF;
  IF v_msg.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'message_deleted';
  END IF;

  v_has_file := v_msg.image_path IS NOT NULL OR v_msg.attachment_path IS NOT NULL;
  IF length(v_text) = 0 AND NOT v_has_file THEN
    RAISE EXCEPTION 'invalid_message';
  END IF;

  IF v_text = v_msg.message THEN
    RETURN to_jsonb(v_msg);
  END IF;

  UPDATE public.chat_messages
  SET message = v_text, edited_at = NOW(), updated_at = NOW()
  WHERE id = p_message_id
  RETURNING * INTO v_msg;

  UPDATE public.notifications
  SET message = CASE WHEN v_text = '' THEN '📎 Attachment' ELSE left(v_text, 200) END
  WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;

  RETURN to_jsonb(v_msg);
END;
$$;
REVOKE ALL ON FUNCTION public.edit_chat_message(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.edit_chat_message(UUID, TEXT) TO authenticated;
