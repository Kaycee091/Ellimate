-- 015: Meeting-start alerts ring.
--
-- Nothing new is sent: the "X started the meeting" notification already
-- goes, once, at the moment a meeting actually goes live (instant meetings
-- in create_meeting, scheduled ones in start_meeting, which locks the row
-- and returns early when it is already live), only to the people who may
-- join it (can_join_meeting: everyone for "all", host + invitees for
-- "invited"), never to whoever started it, and only by push when their
-- notification preferences allow it (notify_user).
--
-- This marks that notification so the app and the send-push function can
-- give it the ringing "Meeting started" channel: its data gains
--   event = 'meeting_started', meeting_title, meeting_kind.
-- A meeting passed here with status 'live' is always a start (every other
-- caller -- update, cancel, "starting soon" -- works on scheduled
-- meetings). Same signature, same recipients. Safe to run again.

CREATE OR REPLACE FUNCTION app_security.notify_meeting(p_meeting public.meetings, p_title TEXT, p_message TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_member RECORD;
  v_data JSONB := jsonb_build_object(
    'route', '/meetings/' || p_meeting.id,
    'meeting_id', p_meeting.id,
    'apartment_id', p_meeting.apartment_id);
BEGIN
  IF p_meeting.status = 'live' THEN
    v_data := v_data || jsonb_build_object(
      'event', 'meeting_started',
      'meeting_title', p_meeting.title,
      'meeting_kind', p_meeting.kind);
  END IF;

  FOR v_member IN
    SELECT am.user_id FROM public.apartment_members am
    WHERE am.apartment_id = p_meeting.apartment_id
      AND app_security.can_join_meeting(p_meeting.id, am.user_id)
  LOOP
    PERFORM app_security.notify_user(
      v_member.user_id, 'meeting', p_title, p_message, v_data, 'meetings');
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION app_security.notify_meeting(public.meetings, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
