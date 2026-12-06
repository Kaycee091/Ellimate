-- 019: Laundry booking history (slots that have ended).
--
-- public.laundry_history(apartment, before_end, before_id, limit)
--   Bookings whose slot has ENDED, newest first, in pages (keyset cursor).
--   "Ended" = booking_date + end_time in the booker's own time zone
--   (tz_offset_minutes, stored when booking) is at or before the SERVER's
--   clock, so a phone with a wrong date or time zone cannot move bookings
--   in or out of history. The stored duration (end_time) is used, never an
--   assumed one hour.
--   Cancelled bookings are included once their slot time has passed, with
--   their status unchanged. Nothing is updated or deleted.
--
--   SECURITY INVOKER: the caller's own row-level security applies, so a
--   member sees only their apartment's bookings, and only from their own
--   time in the apartment (migration 014).
--
--   Also returns server_now and next_end_at (the next moment a booking of
--   this apartment ends) so the app can refresh exactly when one expires.
--
-- Safe to run again.

CREATE INDEX IF NOT EXISTS laundry_bookings_apt_slot_end_idx
  ON public.laundry_bookings (
    apartment_id,
    ((booking_date + end_time) - make_interval(mins => tz_offset_minutes)) DESC,
    id DESC);

CREATE OR REPLACE FUNCTION public.laundry_history(
  p_apartment_id UUID,
  p_before_end TIMESTAMPTZ DEFAULT NULL,
  p_before_id UUID DEFAULT NULL,
  p_limit INT DEFAULT 30)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH now_utc AS (
    SELECT (NOW() AT TIME ZONE 'UTC') AS t
  ),
  b AS (
    -- end_utc: the slot's end as a UTC wall-clock timestamp.
    SELECT lb.*,
           ((lb.booking_date + lb.end_time) - make_interval(mins => lb.tz_offset_minutes)) AS end_utc
    FROM public.laundry_bookings lb
    WHERE lb.apartment_id = p_apartment_id
  ),
  page AS (
    SELECT b.* FROM b, now_utc
    WHERE b.end_utc <= now_utc.t
      AND (p_before_end IS NULL
           OR (b.end_utc, b.id) < ((p_before_end AT TIME ZONE 'UTC'),
                                   COALESCE(p_before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::UUID)))
    ORDER BY b.end_utc DESC, b.id DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 30), 1), 100)
  )
  SELECT jsonb_build_object(
    'server_now', NOW(),
    'next_end_at', (SELECT min(b.end_utc) AT TIME ZONE 'UTC' FROM b, now_utc WHERE b.end_utc > now_utc.t),
    'rows', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
          'id', p.id,
          'apartment_id', p.apartment_id,
          'user_id', p.user_id,
          'booking_date', p.booking_date,
          'start_time', p.start_time,
          'end_time', p.end_time,
          'status', p.status,
          'tz_offset_minutes', p.tz_offset_minutes,
          'created_at', p.created_at,
          'updated_at', p.updated_at,
          'ended_at', p.end_utc AT TIME ZONE 'UTC',
          'profiles', CASE WHEN pr.id IS NULL THEN NULL ELSE
            jsonb_build_object('id', pr.id, 'name', pr.name, 'avatar_url', pr.avatar_url) END)
        ORDER BY p.end_utc DESC, p.id DESC)
      FROM page p
      LEFT JOIN public.profiles pr ON pr.id = p.user_id), '[]'::JSONB));
$$;

REVOKE ALL ON FUNCTION public.laundry_history(UUID, TIMESTAMPTZ, UUID, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.laundry_history(UUID, TIMESTAMPTZ, UUID, INT) TO authenticated;
