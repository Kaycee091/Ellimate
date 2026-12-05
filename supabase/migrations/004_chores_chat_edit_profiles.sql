-- ============================================================
-- ElliMate migration 004
--   1. Apartment chores (admin-managed, recurring without duplicates)
--   2. Chat message editing and soft deletion (owner only)
--   3. Admin roommate profiles (scoped to the admin's apartment)
--
-- Safe to re-run. Run after 001, 002 and 003. No existing data is
-- removed: new tables/columns are added and a few policies/checks
-- are replaced with stricter equivalents.l
-- ============================================================

-- ============================================================
-- 0. SHARED: notification type + preference for chores
-- ============================================================
DO $$
DECLARE
  c TEXT;
BEGIN
  -- Replace the notifications.type CHECK so 'chore' is allowed
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.notifications'::regclass
      AND contype = 'c'
      AND pg_get_constraintdef(oid) ILIKE '%type%'
  LOOP
    EXECUTE format('ALTER TABLE public.notifications DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.notifications
  ADD CONSTRAINT notifications_type_check
  CHECK (type IN ('chat', 'laundry', 'update', 'system', 'general', 'chore'));

ALTER TABLE public.notification_preferences
  ADD COLUMN IF NOT EXISTS chores BOOLEAN NOT NULL DEFAULT TRUE;

-- ============================================================
-- 1. CHORES
-- ============================================================
CREATE TABLE IF NOT EXISTS public.chores (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  -- All instances of one recurring chore share a series id
  series_id UUID NOT NULL DEFAULT gen_random_uuid(),
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 120),
  description TEXT CHECK (description IS NULL OR length(description) <= 1000),
  category TEXT NOT NULL DEFAULT 'general_cleaning'
    CHECK (category IN ('kitchen_cleaning', 'bathroom_cleaning', 'sweeping',
                        'mopping', 'waste_disposal', 'general_cleaning', 'other')),
  -- NULL = assigned to everyone in the apartment
  assigned_to UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  due_date DATE NOT NULL,
  due_time TIME,
  recurrence TEXT NOT NULL DEFAULT 'none'
    CHECK (recurrence IN ('none', 'daily', 'weekly', 'monthly')),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'completed')),
  completed_at TIMESTAMPTZ,
  completed_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT chores_series_due_unique UNIQUE (series_id, due_date),
  CONSTRAINT chores_completion_consistent
    CHECK ((status = 'completed') = (completed_at IS NOT NULL))
);

CREATE INDEX IF NOT EXISTS chores_apartment_due_idx
  ON public.chores(apartment_id, status, due_date);
CREATE INDEX IF NOT EXISTS chores_assigned_to_idx
  ON public.chores(assigned_to) WHERE assigned_to IS NOT NULL;

-- ------------------------------------------------------------
-- 1.1 Validation / integrity trigger
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.trg_validate_chore()
RETURNS TRIGGER
LANGUAGE plpgsql
-- SECURITY INVOKER on purpose: current_user then tells a direct write by an
-- app user (role authenticated) from one made inside our SECURITY DEFINER
-- functions (table owner), e.g. a recurring instance being generated.
SET search_path = ''
AS $$
DECLARE
  v_from_client BOOLEAN := current_user IN ('authenticated', 'anon');
BEGIN
  IF TG_OP = 'UPDATE' THEN
    -- Identity columns never change
    NEW.id := OLD.id;
    NEW.apartment_id := OLD.apartment_id;
    NEW.series_id := OLD.series_id;
    NEW.created_by := OLD.created_by;
    NEW.created_at := OLD.created_at;
  ELSE
    IF v_from_client THEN
      NEW.created_by := (SELECT auth.uid());
      NEW.series_id := gen_random_uuid();
      NEW.status := 'pending';
      NEW.completed_at := NULL;
      NEW.completed_by := NULL;
    END IF;
  END IF;

  NEW.title := trim(NEW.title);
  NEW.description := NULLIF(trim(COALESCE(NEW.description, '')), '');
  NEW.updated_at := NOW();

  IF NEW.assigned_to IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.assigned_to IS DISTINCT FROM OLD.assigned_to) THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.apartment_members
      WHERE apartment_id = NEW.apartment_id AND user_id = NEW.assigned_to
    ) THEN
      RAISE EXCEPTION 'assignee_not_member';
    END IF;
  END IF;

  IF NEW.status = 'completed' THEN
    NEW.completed_at := COALESCE(NEW.completed_at, NOW());
    NEW.completed_by := COALESCE(NEW.completed_by, (SELECT auth.uid()));
  ELSE
    NEW.completed_at := NULL;
    NEW.completed_by := NULL;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validate_chore ON public.chores;
CREATE TRIGGER trg_validate_chore
  BEFORE INSERT OR UPDATE ON public.chores
  FOR EACH ROW EXECUTE FUNCTION public.trg_validate_chore();

-- ------------------------------------------------------------
-- 1.2 Recurrence: create the next instance of a series exactly once
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION app_security.spawn_next_chore(
  p_chore_id UUID,
  p_today DATE DEFAULT CURRENT_DATE
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_chore public.chores;
  v_step INTERVAL;
  v_next DATE;
  v_new_id UUID;
BEGIN
  SELECT * INTO v_chore FROM public.chores WHERE id = p_chore_id;
  IF NOT FOUND OR v_chore.recurrence = 'none' THEN
    RETURN NULL;
  END IF;

  -- Only the latest instance of a series may create the next one
  IF EXISTS (
    SELECT 1 FROM public.chores
    WHERE series_id = v_chore.series_id AND due_date > v_chore.due_date
  ) THEN
    RETURN NULL;
  END IF;

  v_step := CASE v_chore.recurrence
    WHEN 'daily' THEN INTERVAL '1 day'
    WHEN 'weekly' THEN INTERVAL '7 days'
    ELSE INTERVAL '1 month'
  END;

  -- Skip missed periods so a long-forgotten chore yields one new instance
  -- (today or later), not a pile of overdue copies.
  v_next := (v_chore.due_date + v_step)::DATE;
  WHILE v_next < p_today LOOP
    v_next := (v_next + v_step)::DATE;
  END LOOP;

  PERFORM set_config('ellimate.chore_spawn', 'on', true);
  INSERT INTO public.chores (
    apartment_id, series_id, title, description, category, assigned_to,
    created_by, due_date, due_time, recurrence, status
  ) VALUES (
    v_chore.apartment_id, v_chore.series_id, v_chore.title, v_chore.description,
    v_chore.category, v_chore.assigned_to, v_chore.created_by, v_next,
    v_chore.due_time, v_chore.recurrence, 'pending'
  )
  ON CONFLICT (series_id, due_date) DO NOTHING
  RETURNING id INTO v_new_id;
  PERFORM set_config('ellimate.chore_spawn', 'off', true);

  RETURN v_new_id;
END;
$$;
REVOKE ALL ON FUNCTION app_security.spawn_next_chore(UUID, DATE) FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------
-- 1.3 Notifications for chores
-- ------------------------------------------------------------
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
  v_data JSONB := jsonb_build_object('route', '/chores', 'chore_id', NEW.id,
                                     'apartment_id', NEW.apartment_id);
  v_due TEXT := to_char(NEW.due_date, 'Dy DD Mon')
    || COALESCE(' ' || to_char(NEW.due_time, 'HH24:MI'), '');
BEGIN
  -- Auto-generated recurring instances are not announced
  IF current_setting('ellimate.chore_spawn', true) = 'on' THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT'
     OR (TG_OP = 'UPDATE' AND NEW.assigned_to IS DISTINCT FROM OLD.assigned_to
         AND NEW.status = 'pending') THEN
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
        v_data, 'chores'
      );
    END LOOP;
  ELSIF TG_OP = 'UPDATE' AND NEW.status = 'completed' AND OLD.status = 'pending' THEN
    SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_actor_name
    FROM public.profiles WHERE id = NEW.completed_by;

    FOR v_member IN
      SELECT user_id FROM public.apartment_members
      WHERE apartment_id = NEW.apartment_id AND role = 'admin'
        AND user_id IS DISTINCT FROM NEW.completed_by
    LOOP
      PERFORM app_security.notify_user(
        v_member.user_id, 'chore', 'Chore completed',
        COALESCE(v_actor_name, 'A roommate') || ' completed "' || NEW.title || '".',
        v_data, 'chores'
      );
    END LOOP;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_chore_changed ON public.chores;
CREATE TRIGGER on_chore_changed
  AFTER INSERT OR UPDATE ON public.chores
  FOR EACH ROW EXECUTE FUNCTION public.trg_notify_chore();

-- Completing the latest instance of a recurring chore schedules the next one
CREATE OR REPLACE FUNCTION public.trg_chore_completed_spawn()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status = 'completed' AND OLD.status = 'pending' AND NEW.recurrence <> 'none' THEN
    PERFORM app_security.spawn_next_chore(NEW.id);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_chore_completed_spawn ON public.chores;
CREATE TRIGGER on_chore_completed_spawn
  AFTER UPDATE OF status ON public.chores
  FOR EACH ROW EXECUTE FUNCTION public.trg_chore_completed_spawn();

-- A roommate who leaves (or is removed) no longer owns pending chores:
-- they fall back to "everyone" until an admin reassigns them.
CREATE OR REPLACE FUNCTION public.trg_unassign_chores_on_leave()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.chores
  SET assigned_to = NULL
  WHERE apartment_id = OLD.apartment_id
    AND assigned_to = OLD.user_id
    AND status = 'pending';
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS on_member_left_unassign_chores ON public.apartment_members;
CREATE TRIGGER on_member_left_unassign_chores
  AFTER DELETE ON public.apartment_members
  FOR EACH ROW EXECUTE FUNCTION public.trg_unassign_chores_on_leave();

-- ------------------------------------------------------------
-- 1.4 RLS: members read, only admins write
-- ------------------------------------------------------------
ALTER TABLE public.chores ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members can view apartment chores" ON public.chores;
CREATE POLICY "Members can view apartment chores"
  ON public.chores FOR SELECT
  TO authenticated
  USING (app_security.is_apartment_member(apartment_id));

DROP POLICY IF EXISTS "Admins can create chores" ON public.chores;
CREATE POLICY "Admins can create chores"
  ON public.chores FOR INSERT
  TO authenticated
  WITH CHECK (app_security.is_apartment_admin(apartment_id));

DROP POLICY IF EXISTS "Admins can edit chores" ON public.chores;
CREATE POLICY "Admins can edit chores"
  ON public.chores FOR UPDATE
  TO authenticated
  USING (app_security.is_apartment_admin(apartment_id))
  WITH CHECK (app_security.is_apartment_admin(apartment_id));

DROP POLICY IF EXISTS "Admins can delete chores" ON public.chores;
CREATE POLICY "Admins can delete chores"
  ON public.chores FOR DELETE
  TO authenticated
  USING (app_security.is_apartment_admin(apartment_id));

GRANT SELECT, INSERT, UPDATE, DELETE ON public.chores TO authenticated;

-- ------------------------------------------------------------
-- 1.5 RPC: mark a chore done / not done
--   Allowed for the assignee, for anyone when assigned to everyone,
--   and for admins. Members cannot change any other field.
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_chore_completed(
  p_chore_id UUID,
  p_completed BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_chore public.chores;
  v_is_admin BOOLEAN;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT * INTO v_chore FROM public.chores WHERE id = p_chore_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chore_not_found';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE apartment_id = v_chore.apartment_id AND user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'chore_not_found';
  END IF;

  v_is_admin := EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE apartment_id = v_chore.apartment_id AND user_id = v_caller AND role = 'admin'
  );

  IF NOT v_is_admin AND v_chore.assigned_to IS NOT NULL AND v_chore.assigned_to <> v_caller THEN
    RAISE EXCEPTION 'not_your_chore';
  END IF;

  UPDATE public.chores
  SET status = CASE WHEN p_completed THEN 'completed' ELSE 'pending' END,
      completed_by = CASE WHEN p_completed THEN v_caller ELSE NULL END,
      completed_at = CASE WHEN p_completed THEN COALESCE(completed_at, NOW()) ELSE NULL END
  WHERE id = p_chore_id
  RETURNING * INTO v_chore;

  RETURN row_to_json(v_chore)::JSONB;
END;
$$;
REVOKE ALL ON FUNCTION public.set_chore_completed(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_chore_completed(UUID, BOOLEAN) TO authenticated;

-- ------------------------------------------------------------
-- 1.6 RPC: roll recurring chores forward (idempotent)
--   Called by the app when the chores screen opens, and by pg_cron.
--   For every recurring series whose latest instance is overdue, the
--   next instance is created once. Re-running creates nothing new.
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.refresh_chore_schedule(
  p_apartment_id UUID,
  p_today DATE DEFAULT NULL
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_today DATE;
  v_chore RECORD;
  v_created INT := 0;
BEGIN
  IF (SELECT auth.uid()) IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.apartment_members
    WHERE apartment_id = p_apartment_id AND user_id = (SELECT auth.uid())
  ) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  -- The client's local date, kept within a day of the server's
  v_today := LEAST(GREATEST(COALESCE(p_today, CURRENT_DATE), CURRENT_DATE - 1), CURRENT_DATE + 1);

  FOR v_chore IN
    SELECT c.id FROM public.chores c
    WHERE c.apartment_id = p_apartment_id
      AND c.recurrence <> 'none'
      AND c.due_date < v_today
      AND NOT EXISTS (
        SELECT 1 FROM public.chores n
        WHERE n.series_id = c.series_id AND n.due_date > c.due_date
      )
  LOOP
    IF app_security.spawn_next_chore(v_chore.id, v_today) IS NOT NULL THEN
      v_created := v_created + 1;
    END IF;
  END LOOP;

  RETURN v_created;
END;
$$;
REVOKE ALL ON FUNCTION public.refresh_chore_schedule(UUID, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.refresh_chore_schedule(UUID, DATE) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.process_chore_schedule()
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_apt RECORD;
  v_total INT := 0;
BEGIN
  FOR v_apt IN
    SELECT DISTINCT apartment_id FROM public.chores WHERE recurrence <> 'none'
  LOOP
    v_total := v_total + public.refresh_chore_schedule(v_apt.apartment_id, CURRENT_DATE);
  END LOOP;
  RETURN v_total;
END;
$$;
REVOKE ALL ON FUNCTION public.process_chore_schedule() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_chore_schedule() TO service_role;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'ellimate-chore-schedule';
    PERFORM cron.schedule(
      'ellimate-chore-schedule', '15 * * * *',
      'SELECT public.process_chore_schedule();'
    );
  ELSE
    RAISE NOTICE 'pg_cron not enabled: recurring chores still roll forward when the Chores screen is opened.';
  END IF;
END $$;

-- ============================================================
-- 2. CHAT: EDIT + SOFT DELETE (OWNER ONLY)
-- ============================================================
ALTER TABLE public.chat_messages ADD COLUMN IF NOT EXISTS edited_at TIMESTAMPTZ;
ALTER TABLE public.chat_messages ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

-- Deleted messages keep their row (so the conversation shows "message
-- deleted") but their text is erased.
DO $$
DECLARE
  c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.chat_messages'::regclass
      AND contype = 'c'
      AND pg_get_constraintdef(oid) ILIKE '%message%'
  LOOP
    EXECUTE format('ALTER TABLE public.chat_messages DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.chat_messages
  ADD CONSTRAINT chat_messages_message_check CHECK (
    (deleted_at IS NULL AND length(trim(message)) > 0 AND length(message) <= 5000)
    OR (deleted_at IS NOT NULL AND message = '')
  );

-- New messages cannot be created pre-edited or pre-deleted
DROP POLICY IF EXISTS "Members can send messages" ON public.chat_messages;
CREATE POLICY "Members can send messages"
  ON public.chat_messages FOR INSERT
  TO authenticated
  WITH CHECK (
    user_id = (SELECT auth.uid())
    AND app_security.is_apartment_member(apartment_id)
    AND edited_at IS NULL
    AND deleted_at IS NULL
  );

-- Hard deletes are no longer allowed from the app (not even by admins on
-- other people's messages). Messages are removed with delete_chat_message().
-- There is still no UPDATE policy: edits only go through edit_chat_message().
DROP POLICY IF EXISTS "Users can delete own messages or admin can delete" ON public.chat_messages;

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
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF length(v_text) = 0 OR length(v_text) > 5000 THEN
    RAISE EXCEPTION 'invalid_message';
  END IF;

  SELECT * INTO v_msg FROM public.chat_messages WHERE id = p_message_id FOR UPDATE;
  IF NOT FOUND OR v_msg.user_id <> v_caller THEN
    -- Same error for "missing" and "not yours": nothing is revealed
    RAISE EXCEPTION 'not_your_message';
  END IF;
  IF v_msg.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'message_deleted';
  END IF;
  IF NOT app_security.is_apartment_member(v_msg.apartment_id) THEN
    RAISE EXCEPTION 'not_your_message';
  END IF;

  IF v_text = v_msg.message THEN
    RETURN row_to_json(v_msg)::JSONB;
  END IF;

  UPDATE public.chat_messages
  SET message = v_text, edited_at = NOW(), updated_at = NOW()
  WHERE id = p_message_id
  RETURNING * INTO v_msg;

  -- Keep notification copies in step with the message
  UPDATE public.notifications
  SET message = left(v_text, 200)
  WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;

  RETURN row_to_json(v_msg)::JSONB;
END;
$$;
REVOKE ALL ON FUNCTION public.edit_chat_message(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.edit_chat_message(UUID, TEXT) TO authenticated;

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
  IF NOT FOUND OR v_msg.user_id <> v_caller THEN
    RAISE EXCEPTION 'not_your_message';
  END IF;
  IF v_msg.deleted_at IS NOT NULL THEN
    RETURN row_to_json(v_msg)::JSONB;
  END IF;

  UPDATE public.chat_messages
  SET message = '', deleted_at = NOW(), updated_at = NOW()
  WHERE id = p_message_id
  RETURNING * INTO v_msg;

  -- Remove notification copies so the text cannot be read there either
  DELETE FROM public.notifications
  WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;

  RETURN row_to_json(v_msg)::JSONB;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_chat_message(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_chat_message(UUID) TO authenticated;

-- ============================================================
-- 3. ADMIN ROOMMATE PROFILES
-- ============================================================

-- Optional contact details. Only the owner can read or write this table;
-- apartment admins see it through get_roommate_profile(). A member shares
-- their phone with admins by entering it (the app says so next to the field).
CREATE TABLE IF NOT EXISTS public.profile_contact (
  user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  phone TEXT CHECK (phone IS NULL OR phone ~ '^[0-9+() .-]{5,25}$'),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.profile_contact ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users manage their own contact details" ON public.profile_contact;
CREATE POLICY "Users manage their own contact details"
  ON public.profile_contact FOR ALL
  TO authenticated
  USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid()));

GRANT SELECT, INSERT, UPDATE, DELETE ON public.profile_contact TO authenticated;

CREATE OR REPLACE FUNCTION public.get_roommate_profile(p_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_apartment_id UUID;
  v_result JSONB;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  -- The caller must be an admin of an apartment the target belongs to
  SELECT me.apartment_id INTO v_apartment_id
  FROM public.apartment_members me
  JOIN public.apartment_members them
    ON them.apartment_id = me.apartment_id AND them.user_id = p_user_id
  WHERE me.user_id = v_caller AND me.role = 'admin'
  LIMIT 1;

  IF v_apartment_id IS NULL THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  SELECT jsonb_build_object(
    'id', p.id,
    'name', p.name,
    'email', p.email,
    'avatar_url', p.avatar_url,
    'phone', c.phone,
    'member_since', p.created_at,
    'role', m.role,
    'joined_at', m.joined_at,
    'apartment_name', a.name,
    'chores_pending', (SELECT COUNT(*) FROM public.chores ch
                       WHERE ch.apartment_id = v_apartment_id
                         AND ch.assigned_to = p.id AND ch.status = 'pending'),
    'chores_completed', (SELECT COUNT(*) FROM public.chores ch
                         WHERE ch.apartment_id = v_apartment_id
                           AND ch.completed_by = p.id AND ch.status = 'completed')
  ) INTO v_result
  FROM public.profiles p
  JOIN public.apartment_members m
    ON m.user_id = p.id AND m.apartment_id = v_apartment_id
  JOIN public.apartments a ON a.id = v_apartment_id
  LEFT JOIN public.profile_contact c ON c.user_id = p.id
  WHERE p.id = p_user_id;

  RETURN v_result;
END;
$$;
REVOKE ALL ON FUNCTION public.get_roommate_profile(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_roommate_profile(UUID) TO authenticated;

-- Account deletion also clears contact details (row cascades with the
-- profile only if the profile is deleted, which it is not: it is anonymised)
CREATE OR REPLACE FUNCTION public.trg_clear_contact_on_anonymise()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.name = 'Former Resident' AND NEW.email = '' AND OLD.email <> '' THEN
    DELETE FROM public.profile_contact WHERE user_id = NEW.id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_profile_anonymised ON public.profiles;
CREATE TRIGGER on_profile_anonymised
  AFTER UPDATE OF name, email ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.trg_clear_contact_on_anonymise();

-- ============================================================
-- 4. REALTIME: chores (chat_messages is already published)
-- ============================================================
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'chores'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.chores;
  END IF;
END $$;

ALTER TABLE public.chores REPLICA IDENTITY FULL;
