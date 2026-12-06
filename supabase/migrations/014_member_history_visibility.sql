-- 014: New members do not see what happened before they joined.
--
-- Since migration 009 every membership has `history_from` (the join time;
-- '-infinity' for members who were there before 009). Updates, chat
-- messages (and their files and voice notes), polls, chores, chore history,
-- expenses (and receipts, shares, payments) and the activity log already
-- hide rows older than that. Two kinds of history did not:
--
--   * Meetings (voice and video calls): every past meeting open to all,
--     with its attendance and invitation lists.
--   * Laundry bookings: past bookings.
--
-- Rules after this migration, for a member who joined at time T:
--   * A meeting is visible if it was created at or after T, OR it is still
--     scheduled or live (an upcoming or ongoing call is not history; they
--     may attend it), OR it ended at or after T (they were already here).
--     Joining a call is unchanged (app_security.can_join_meeting).
--   * A laundry booking is visible if it was made at or after T, OR its
--     day is on or after T's date (today's and future bookings stay visible
--     so nobody books over them; the server checks clashes either way).
--
-- Members from before 009 ('-infinity') keep seeing everything. No data is
-- changed or deleted. Safe to run again.

CREATE OR REPLACE FUNCTION app_security.can_view_meeting(p_meeting_id UUID, p_user_id UUID)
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
      AND (m.created_at >= am.history_from
           OR m.status IN ('scheduled', 'live')
           OR m.ended_at >= am.history_from)
  );
$$;
REVOKE ALL ON FUNCTION app_security.can_view_meeting(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_security.can_view_meeting(UUID, UUID) TO authenticated;

DROP POLICY IF EXISTS "Members see the meetings they may join" ON public.meetings;
DROP POLICY IF EXISTS "Members see meetings since they joined" ON public.meetings;
CREATE POLICY "Members see meetings since they joined" ON public.meetings
  FOR SELECT TO authenticated
  USING (app_security.can_view_meeting(id, (SELECT auth.uid())));

DROP POLICY IF EXISTS "Meeting attendance visible with the meeting" ON public.meeting_participants;
CREATE POLICY "Meeting attendance visible with the meeting" ON public.meeting_participants
  FOR SELECT TO authenticated
  USING (app_security.can_view_meeting(meeting_id, (SELECT auth.uid())));

DROP POLICY IF EXISTS "Meeting invitees visible with the meeting" ON public.meeting_invitees;
CREATE POLICY "Meeting invitees visible with the meeting" ON public.meeting_invitees
  FOR SELECT TO authenticated
  USING (app_security.can_view_meeting(meeting_id, (SELECT auth.uid())));

DROP POLICY IF EXISTS "Members can view apartment laundry bookings" ON public.laundry_bookings;
CREATE POLICY "Members can view apartment laundry bookings" ON public.laundry_bookings
  FOR SELECT TO authenticated
  USING (
    app_security.is_apartment_member(apartment_id)
    AND (created_at >= app_security.member_since(apartment_id)
         OR booking_date >= (app_security.member_since(apartment_id) AT TIME ZONE 'UTC')::date)
  );
