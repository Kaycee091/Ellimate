-- 013: Realtime for the remaining shared settings.
--
-- The app keeps apartment data live over Supabase Realtime. These tables
-- changed only on the device that made the change, because they were not
-- part of the supabase_realtime publication:
--   apartments                (name, description, owner, invitation sharing)
--   chore_categories          (an apartment's own chore categories)
--   poll_categories           (an apartment's own poll categories)
--   notification_preferences  (the user's notification settings, other devices)
--   user_settings             (read-receipt privacy, other devices)
--
-- Nothing else changes. Realtime evaluates each subscriber's RLS SELECT
-- policies before delivering a change, so members still only receive rows
-- they are already allowed to read; DELETE events carry only the primary
-- key. No data is modified and no policy is relaxed. Safe to run again.

DO $$
DECLARE
  t TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    RAISE NOTICE 'supabase_realtime publication not found; skipping';
    RETURN;
  END IF;
  FOREACH t IN ARRAY ARRAY[
    'apartments',
    'chore_categories',
    'poll_categories',
    'notification_preferences',
    'user_settings'
  ] LOOP
    IF to_regclass('public.' || t) IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM pg_publication_tables
                       WHERE pubname = 'supabase_realtime'
                         AND schemaname = 'public' AND tablename = t) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END;
$$;
