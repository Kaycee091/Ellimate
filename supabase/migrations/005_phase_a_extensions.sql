-- ============================================================
-- ElliMate migration 005 — Phase A extensions
--   Chores: several assignees, more + custom categories, custom repeat
--           interval ("every N weeks"), completion history.
--   Chat:   replies, photos (private bucket), read receipts, unread counts.
--   Profiles: members choose who sees their phone / bio; every member
--           can open roommates' profiles (admins see what is shared with
--           admins).
--
-- Additive and safe to re-run. Run after 004. Existing chores keep their
-- assignee (copied into chore_assignees); nothing is deleted.
-- ============================================================

-- ============================================================
-- 1. CHORES
-- ============================================================

-- 1.1 Admin-defined categories
CREATE TABLE IF NOT EXISTS public.chore_categories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 40),
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE UNIQUE INDEX IF NOT EXISTS chore_categories_apartment_name_idx
  ON public.chore_categories(apartment_id, lower(trim(name)));

ALTER TABLE public.chore_categories ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members can view chore categories" ON public.chore_categories;
CREATE POLICY "Members can view chore categories"
  ON public.chore_categories FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id));

DROP POLICY IF EXISTS "Admins can add chore categories" ON public.chore_categories;
CREATE POLICY "Admins can add chore categories"
  ON public.chore_categories FOR INSERT TO authenticated
  WITH CHECK (app_security.is_apartment_admin(apartment_id)
              AND created_by = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Admins can delete chore categories" ON public.chore_categories;
CREATE POLICY "Admins can delete chore categories"
  ON public.chore_categories FOR DELETE TO authenticated
  USING (app_security.is_apartment_admin(apartment_id));

GRANT SELECT, INSERT, DELETE ON public.chore_categories TO authenticated;

-- 1.2 New columns on chores
ALTER TABLE public.chores
  ADD COLUMN IF NOT EXISTS custom_category_id UUID
    REFERENCES public.chore_categories(id) ON DELETE SET NULL;
ALTER TABLE public.chores
  ADD COLUMN IF NOT EXISTS recurrence_interval INT NOT NULL DEFAULT 1;

DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.chores'::regclass AND contype = 'c'
      AND (pg_get_constraintdef(oid) ILIKE '%category%'
           OR pg_get_constraintdef(oid) ILIKE '%recurrence_interval%')
  LOOP
    EXECUTE format('ALTER TABLE public.chores DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.chores ADD CONSTRAINT chores_category_check
  CHECK (category IN ('kitchen_cleaning', 'bathroom_cleaning', 'sweeping', 'mopping',
                      'waste_disposal', 'washing_dishes', 'laundry_area_cleaning',
                      'general_cleaning', 'other', 'custom'));
ALTER TABLE public.chores ADD CONSTRAINT chores_recurrence_interval_check
  CHECK (recurrence_interval BETWEEN 1 AND 365);

-- 1.3 Assignees (no rows = everyone in the apartment)
CREATE TABLE IF NOT EXISTS public.chore_assignees (
  chore_id UUID NOT NULL REFERENCES public.chores(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  PRIMARY KEY (chore_id, user_id)
);
CREATE INDEX IF NOT EXISTS chore_assignees_user_idx ON public.chore_assignees(user_id);

ALTER TABLE public.chore_assignees ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members can view chore assignees" ON public.chore_assignees;
CREATE POLICY "Members can view chore assignees"
  ON public.chore_assignees FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.chores c
    WHERE c.id = chore_id AND app_security.is_apartment_member(c.apartment_id)
  ));
-- No write policies: assignees are only written by save_chore().
GRANT SELECT ON public.chore_assignees TO authenticated;

-- Move existing single assignees across (idempotent)
INSERT INTO public.chore_assignees (chore_id, user_id)
SELECT id, assigned_to FROM public.chores WHERE assigned_to IS NOT NULL
ON CONFLICT DO NOTHING;

-- Older app versions set the single assigned_to column directly: mirror it
-- into chore_assignees so permissions and lists stay correct.
CREATE OR REPLACE FUNCTION public.trg_sync_legacy_assignee()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.assigned_to IS NOT NULL
     AND NEW.assigned_to IS NOT NULL AND OLD.assigned_to <> NEW.assigned_to THEN
    DELETE FROM public.chore_assignees
    WHERE chore_id = NEW.id AND user_id = OLD.assigned_to;
  END IF;
  IF NEW.assigned_to IS NOT NULL THEN
    INSERT INTO public.chore_assignees (chore_id, user_id)
    VALUES (NEW.id, NEW.assigned_to)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_chore_legacy_assignee ON public.chores;
CREATE TRIGGER on_chore_legacy_assignee
  AFTER INSERT OR UPDATE OF assigned_to ON public.chores
  FOR EACH ROW EXECUTE FUNCTION public.trg_sync_legacy_assignee();

-- 1.4 Completion history (kept even if the chore is later deleted)
CREATE TABLE IF NOT EXISTS public.chore_completions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  chore_id UUID REFERENCES public.chores(id) ON DELETE SET NULL,
  series_id UUID NOT NULL,
  title TEXT NOT NULL,
  due_date DATE NOT NULL,
  completed_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  completed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  undone_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS chore_completions_apartment_idx
  ON public.chore_completions(apartment_id, completed_at DESC);
CREATE INDEX IF NOT EXISTS chore_completions_chore_idx
  ON public.chore_completions(chore_id) WHERE undone_at IS NULL;

ALTER TABLE public.chore_completions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Members can view chore history" ON public.chore_completions;
CREATE POLICY "Members can view chore history"
  ON public.chore_completions FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id));
-- No write policies: history is written by triggers only.
GRANT SELECT ON public.chore_completions TO authenticated;

-- 1.5 Validation trigger (adds custom category check)
CREATE OR REPLACE FUNCTION public.trg_validate_chore()
RETURNS TRIGGER
LANGUAGE plpgsql
-- SECURITY INVOKER on purpose: current_user tells a direct write by an app
-- user (role authenticated) from one made inside our SECURITY DEFINER
-- functions (table owner).
SET search_path = ''
AS $$
DECLARE
  v_from_client BOOLEAN := current_user IN ('authenticated', 'anon');
BEGIN
  IF TG_OP = 'UPDATE' THEN
    NEW.id := OLD.id;
    NEW.apartment_id := OLD.apartment_id;
    NEW.series_id := OLD.series_id;
    NEW.created_by := OLD.created_by;
    NEW.created_at := OLD.created_at;
  ELSIF v_from_client THEN
    NEW.created_by := (SELECT auth.uid());
    NEW.series_id := gen_random_uuid();
    NEW.status := 'pending';
    NEW.completed_at := NULL;
    NEW.completed_by := NULL;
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

  IF NEW.custom_category_id IS NOT NULL
     AND (TG_OP = 'INSERT' OR NEW.custom_category_id IS DISTINCT FROM OLD.custom_category_id) THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.chore_categories
      WHERE id = NEW.custom_category_id AND apartment_id = NEW.apartment_id
    ) THEN
      RAISE EXCEPTION 'invalid_category';
    END IF;
    NEW.category := 'custom';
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

-- 1.6 Who may tick a chore off
CREATE OR REPLACE FUNCTION app_security.can_complete_chore(p_chore_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.chores c
    JOIN public.apartment_members m
      ON m.apartment_id = c.apartment_id AND m.user_id = p_user_id
    WHERE c.id = p_chore_id
      AND (
        m.role = 'admin'
        OR NOT EXISTS (SELECT 1 FROM public.chore_assignees a WHERE a.chore_id = c.id)
        OR EXISTS (SELECT 1 FROM public.chore_assignees a
                   WHERE a.chore_id = c.id AND a.user_id = p_user_id)
      )
  );
$$;
REVOKE ALL ON FUNCTION app_security.can_complete_chore(UUID, UUID) FROM PUBLIC, anon, authenticated;

-- 1.7 Recurrence: copy assignees, honour the interval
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

  IF EXISTS (
    SELECT 1 FROM public.chores
    WHERE series_id = v_chore.series_id AND due_date > v_chore.due_date
  ) THEN
    RETURN NULL;
  END IF;

  v_step := CASE v_chore.recurrence
    WHEN 'daily' THEN make_interval(days => v_chore.recurrence_interval)
    WHEN 'weekly' THEN make_interval(days => 7 * v_chore.recurrence_interval)
    ELSE make_interval(months => v_chore.recurrence_interval)
  END;

  v_next := (v_chore.due_date + v_step)::DATE;
  WHILE v_next < p_today LOOP
    v_next := (v_next + v_step)::DATE;
  END LOOP;

  PERFORM set_config('ellimate.chore_spawn', 'on', true);
  INSERT INTO public.chores (
    apartment_id, series_id, title, description, category, custom_category_id,
    assigned_to, created_by, due_date, due_time, recurrence, recurrence_interval, status
  ) VALUES (
    v_chore.apartment_id, v_chore.series_id, v_chore.title, v_chore.description,
    v_chore.category, v_chore.custom_category_id, v_chore.assigned_to, v_chore.created_by, v_next,
    v_chore.due_time, v_chore.recurrence, v_chore.recurrence_interval, 'pending'
  )
  ON CONFLICT (series_id, due_date) DO NOTHING
  RETURNING id INTO v_new_id;
  PERFORM set_config('ellimate.chore_spawn', 'off', true);

  IF v_new_id IS NOT NULL THEN
    INSERT INTO public.chore_assignees (chore_id, user_id)
    SELECT v_new_id, a.user_id FROM public.chore_assignees a
    JOIN public.apartment_members m
      ON m.user_id = a.user_id AND m.apartment_id = v_chore.apartment_id
    WHERE a.chore_id = v_chore.id
    ON CONFLICT DO NOTHING;
  END IF;

  RETURN v_new_id;
END;
$$;
REVOKE ALL ON FUNCTION app_security.spawn_next_chore(UUID, DATE) FROM PUBLIC, anon, authenticated;

-- 1.8 Notifications. save_chore() sends its own assignment notices (it
--     knows every assignee) and switches the trigger's copy off; direct
--     inserts/updates (older app versions) are still announced here.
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
      SELECT user_id FROM public.apartment_members
      WHERE apartment_id = NEW.apartment_id AND role = 'admin'
        AND user_id IS DISTINCT FROM NEW.completed_by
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

-- 1.9 Completion history
CREATE OR REPLACE FUNCTION public.trg_log_chore_completion()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status = 'completed' AND OLD.status = 'pending' THEN
    INSERT INTO public.chore_completions
      (apartment_id, chore_id, series_id, title, due_date, completed_by, completed_at)
    VALUES
      (NEW.apartment_id, NEW.id, NEW.series_id, NEW.title, NEW.due_date,
       NEW.completed_by, NEW.completed_at);
  ELSIF NEW.status = 'pending' AND OLD.status = 'completed' THEN
    UPDATE public.chore_completions SET undone_at = NOW()
    WHERE chore_id = NEW.id AND undone_at IS NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_chore_completion_log ON public.chores;
CREATE TRIGGER on_chore_completion_log
  AFTER UPDATE OF status ON public.chores
  FOR EACH ROW EXECUTE FUNCTION public.trg_log_chore_completion();

-- 1.10 Mark done / not done (assignees, everyone-chores, admins)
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
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT * INTO v_chore FROM public.chores WHERE id = p_chore_id FOR UPDATE;
  IF NOT FOUND OR NOT app_security.is_apartment_member(v_chore.apartment_id) THEN
    RAISE EXCEPTION 'chore_not_found';
  END IF;

  IF NOT app_security.can_complete_chore(p_chore_id, v_caller) THEN
    RAISE EXCEPTION 'not_your_chore';
  END IF;

  UPDATE public.chores
  SET status = CASE WHEN p_completed THEN 'completed' ELSE 'pending' END,
      completed_by = CASE WHEN p_completed THEN v_caller ELSE NULL END,
      completed_at = CASE WHEN p_completed THEN COALESCE(completed_at, NOW()) ELSE NULL END
  WHERE id = p_chore_id
  RETURNING * INTO v_chore;

  RETURN row_to_json(v_chore)::JSONB || jsonb_build_object(
    'chore_assignees',
    COALESCE((SELECT jsonb_agg(jsonb_build_object('user_id', user_id))
              FROM public.chore_assignees WHERE chore_id = p_chore_id), '[]'::jsonb)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.set_chore_completed(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_chore_completed(UUID, BOOLEAN) TO authenticated;

-- 1.11 Create / edit a chore with its assignees in one step (admins)
CREATE OR REPLACE FUNCTION public.save_chore(
  p_apartment_id UUID,
  p_title TEXT,
  p_due_date DATE,
  p_chore_id UUID DEFAULT NULL,
  p_description TEXT DEFAULT NULL,
  p_category TEXT DEFAULT 'general_cleaning',
  p_custom_category_id UUID DEFAULT NULL,
  p_assignees UUID[] DEFAULT '{}',
  p_due_time TIME DEFAULT NULL,
  p_recurrence TEXT DEFAULT 'none',
  p_recurrence_interval INT DEFAULT 1
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
  v_assignees UUID[];
  v_old UUID[] := '{}';
  v_new_people UUID[];
  v_chore public.chores;
  v_member RECORD;
  v_due TEXT;
  v_is_new BOOLEAN := p_chore_id IS NULL;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF NOT app_security.is_apartment_admin(p_apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  SELECT COALESCE(array_agg(DISTINCT u), '{}') INTO v_assignees
  FROM unnest(COALESCE(p_assignees, '{}')) u WHERE u IS NOT NULL;

  IF EXISTS (
    SELECT 1 FROM unnest(v_assignees) u
    WHERE NOT EXISTS (SELECT 1 FROM public.apartment_members
                      WHERE apartment_id = p_apartment_id AND user_id = u)
  ) THEN
    RAISE EXCEPTION 'assignee_not_member';
  END IF;

  -- This function sends the assignment notices itself (see trg_notify_chore)
  PERFORM set_config('ellimate.chore_save', 'on', true);

  IF v_is_new THEN
    INSERT INTO public.chores (
      apartment_id, title, description, category, custom_category_id, created_by,
      due_date, due_time, recurrence, recurrence_interval, status
    ) VALUES (
      p_apartment_id, p_title, p_description,
      CASE WHEN p_custom_category_id IS NOT NULL THEN 'custom' ELSE p_category END,
      p_custom_category_id, v_caller, p_due_date, p_due_time, p_recurrence,
      COALESCE(p_recurrence_interval, 1), 'pending'
    )
    RETURNING * INTO v_chore;
  ELSE
    SELECT COALESCE(array_agg(user_id), '{}') INTO v_old
    FROM public.chore_assignees WHERE chore_id = p_chore_id;

    UPDATE public.chores SET
      title = p_title,
      description = p_description,
      category = CASE WHEN p_custom_category_id IS NOT NULL THEN 'custom' ELSE p_category END,
      custom_category_id = p_custom_category_id,
      due_date = p_due_date,
      due_time = p_due_time,
      recurrence = p_recurrence,
      recurrence_interval = COALESCE(p_recurrence_interval, 1),
      assigned_to = NULL
    WHERE id = p_chore_id AND apartment_id = p_apartment_id
    RETURNING * INTO v_chore;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'chore_not_found';
    END IF;

    DELETE FROM public.chore_assignees
    WHERE chore_id = p_chore_id AND NOT (user_id = ANY (v_assignees));
  END IF;

  INSERT INTO public.chore_assignees (chore_id, user_id)
  SELECT v_chore.id, u FROM unnest(v_assignees) u
  ON CONFLICT DO NOTHING;

  -- Tell the people who now have this chore (not the admin doing it)
  v_due := to_char(v_chore.due_date, 'Dy DD Mon')
    || COALESCE(' ' || to_char(v_chore.due_time, 'HH24:MI'), '');
  IF v_is_new OR v_chore.status = 'pending' THEN
    v_new_people := CASE
      WHEN cardinality(v_assignees) = 0 AND v_is_new THEN
        (SELECT array_agg(user_id) FROM public.apartment_members
         WHERE apartment_id = p_apartment_id)
      ELSE (SELECT COALESCE(array_agg(u), '{}') FROM unnest(v_assignees) u
            WHERE v_is_new OR NOT (u = ANY (v_old)))
    END;

    FOR v_member IN
      SELECT u AS user_id FROM unnest(COALESCE(v_new_people, '{}')) u
      WHERE u <> v_caller
    LOOP
      PERFORM app_security.notify_user(
        v_member.user_id, 'chore',
        CASE WHEN v_is_new THEN 'New chore: ' ELSE 'Chore assigned to you: ' END || v_chore.title,
        'Due ' || v_due || '.',
        jsonb_build_object('route', '/chores', 'chore_id', v_chore.id,
                           'apartment_id', v_chore.apartment_id),
        'chores'
      );
    END LOOP;
  END IF;

  PERFORM set_config('ellimate.chore_save', 'off', true);

  RETURN row_to_json(v_chore)::JSONB || jsonb_build_object(
    'chore_assignees',
    COALESCE((SELECT jsonb_agg(jsonb_build_object('user_id', user_id))
              FROM public.chore_assignees WHERE chore_id = v_chore.id), '[]'::jsonb)
  );
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'chores_series_due_unique';
END;
$$;
REVOKE ALL ON FUNCTION public.save_chore(UUID, TEXT, DATE, UUID, TEXT, TEXT, UUID, UUID[], TIME, TEXT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_chore(UUID, TEXT, DATE, UUID, TEXT, TEXT, UUID, UUID[], TIME, TEXT, INT) TO authenticated;

-- 1.12 Someone leaving gives up their pending chores (history stays)
CREATE OR REPLACE FUNCTION public.trg_unassign_chores_on_leave()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  DELETE FROM public.chore_assignees a
  USING public.chores c
  WHERE a.chore_id = c.id
    AND c.apartment_id = OLD.apartment_id
    AND c.status = 'pending'
    AND a.user_id = OLD.user_id;

  UPDATE public.chores
  SET assigned_to = NULL
  WHERE apartment_id = OLD.apartment_id
    AND assigned_to = OLD.user_id
    AND status = 'pending';
  RETURN OLD;
END;
$$;

-- ============================================================
-- 2. CHAT: replies, photos, read receipts, unread counts
-- ============================================================
ALTER TABLE public.chat_messages
  ADD COLUMN IF NOT EXISTS reply_to_id UUID REFERENCES public.chat_messages(id) ON DELETE SET NULL;
ALTER TABLE public.chat_messages ADD COLUMN IF NOT EXISTS image_path TEXT;

DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.chat_messages'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) ILIKE '%message%'
  LOOP
    EXECUTE format('ALTER TABLE public.chat_messages DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.chat_messages ADD CONSTRAINT chat_messages_message_check CHECK (
  (deleted_at IS NULL AND length(message) <= 5000
     AND (length(trim(message)) > 0 OR image_path IS NOT NULL))
  OR (deleted_at IS NOT NULL AND message = '' AND image_path IS NULL)
);

CREATE INDEX IF NOT EXISTS chat_messages_reply_to_idx
  ON public.chat_messages(reply_to_id) WHERE reply_to_id IS NOT NULL;

-- Replies must stay inside the apartment; photos must live in the
-- sender's own folder of this apartment.
CREATE OR REPLACE FUNCTION public.trg_validate_chat_message()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.reply_to_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.chat_messages
    WHERE id = NEW.reply_to_id AND apartment_id = NEW.apartment_id
  ) THEN
    RAISE EXCEPTION 'invalid_reply';
  END IF;

  IF NEW.image_path IS NOT NULL
     AND NEW.image_path NOT LIKE NEW.apartment_id::TEXT || '/' || NEW.user_id::TEXT || '/%' THEN
    RAISE EXCEPTION 'invalid_image';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validate_chat_message ON public.chat_messages;
CREATE TRIGGER trg_validate_chat_message
  BEFORE INSERT ON public.chat_messages
  FOR EACH ROW EXECUTE FUNCTION public.trg_validate_chat_message();

-- Notifications: photo text + "replied to you"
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
BEGIN
  SELECT COALESCE(NULLIF(name, ''), 'A roommate') INTO v_sender
  FROM public.profiles WHERE id = NEW.user_id;
  v_sender := COALESCE(v_sender, 'A roommate');

  IF NEW.reply_to_id IS NOT NULL THEN
    SELECT user_id INTO v_reply_to_user FROM public.chat_messages WHERE id = NEW.reply_to_id;
  END IF;

  v_body := CASE
    WHEN length(trim(NEW.message)) = 0 THEN '📷 Photo'
    WHEN NEW.image_path IS NOT NULL THEN '📷 ' || left(NEW.message, 190)
    ELSE left(NEW.message, 200)
  END;

  FOR v_member IN
    SELECT user_id FROM public.apartment_members
    WHERE apartment_id = NEW.apartment_id AND user_id != NEW.user_id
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

-- Edit: a photo may have an empty caption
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
  IF length(v_text) = 0 AND v_msg.image_path IS NULL THEN
    RAISE EXCEPTION 'invalid_message';
  END IF;

  IF v_text = v_msg.message THEN
    RETURN row_to_json(v_msg)::JSONB;
  END IF;

  UPDATE public.chat_messages
  SET message = v_text, edited_at = NOW(), updated_at = NOW()
  WHERE id = p_message_id
  RETURNING * INTO v_msg;

  UPDATE public.notifications
  SET message = CASE WHEN v_text = '' THEN '📷 Photo' ELSE left(v_text, 200) END
  WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;

  RETURN row_to_json(v_msg)::JSONB;
END;
$$;

-- Delete: also detaches the photo (the app then removes the file)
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
  SET message = '', image_path = NULL, deleted_at = NOW(), updated_at = NOW()
  WHERE id = p_message_id
  RETURNING * INTO v_msg;

  DELETE FROM public.notifications
  WHERE type = 'chat' AND data ->> 'message_id' = p_message_id::TEXT;

  RETURN row_to_json(v_msg)::JSONB;
END;
$$;

-- Read receipts
CREATE TABLE IF NOT EXISTS public.chat_reads (
  apartment_id UUID NOT NULL REFERENCES public.apartments(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  last_read_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (apartment_id, user_id)
);

ALTER TABLE public.chat_reads ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Members can see who read the chat" ON public.chat_reads;
CREATE POLICY "Members can see who read the chat"
  ON public.chat_reads FOR SELECT TO authenticated
  USING (app_security.is_apartment_member(apartment_id));
-- Written only by mark_chat_read()
GRANT SELECT ON public.chat_reads TO authenticated;

CREATE OR REPLACE FUNCTION public.mark_chat_read(p_apartment_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller UUID := (SELECT auth.uid());
BEGIN
  IF v_caller IS NULL OR NOT app_security.is_apartment_member(p_apartment_id) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  INSERT INTO public.chat_reads (apartment_id, user_id, last_read_at)
  VALUES (p_apartment_id, v_caller, NOW())
  ON CONFLICT (apartment_id, user_id) DO UPDATE SET last_read_at = EXCLUDED.last_read_at;

  -- Chat notifications for this apartment are now read too
  UPDATE public.notifications SET is_read = TRUE
  WHERE user_id = v_caller AND type = 'chat' AND is_read = FALSE
    AND data ->> 'apartment_id' = p_apartment_id::TEXT;
END;
$$;
REVOKE ALL ON FUNCTION public.mark_chat_read(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_chat_read(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_chat_unread_count(p_apartment_id UUID)
RETURNS INT
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN NOT app_security.is_apartment_member(p_apartment_id) THEN 0 ELSE (
    SELECT COUNT(*)::INT FROM public.chat_messages cm
    WHERE cm.apartment_id = p_apartment_id
      AND cm.user_id <> (SELECT auth.uid())
      AND cm.deleted_at IS NULL
      AND cm.created_at > COALESCE(
        (SELECT last_read_at FROM public.chat_reads
         WHERE apartment_id = p_apartment_id AND user_id = (SELECT auth.uid())),
        (SELECT joined_at FROM public.apartment_members
         WHERE apartment_id = p_apartment_id AND user_id = (SELECT auth.uid())
         ORDER BY joined_at LIMIT 1)
      )
  ) END;
$$;
REVOKE ALL ON FUNCTION public.get_chat_unread_count(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_chat_unread_count(UUID) TO authenticated;

-- Private bucket for chat photos: <apartment_id>/<user_id>/<file>
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('chat-images', 'chat-images', false, 5242880,
        ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif'])
ON CONFLICT (id) DO UPDATE SET
  public = false,
  file_size_limit = 5242880,
  allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

-- Readable only while a live (not deleted) message in an apartment you
-- belong to points at it; uploaders can always see their own files.
DROP POLICY IF EXISTS "Chat photos readable by apartment members" ON storage.objects;
CREATE POLICY "Chat photos readable by apartment members"
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'chat-images'
    AND (
      (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
      OR EXISTS (
        SELECT 1 FROM public.chat_messages cm
        WHERE cm.image_path = name AND cm.deleted_at IS NULL
          AND app_security.is_apartment_member(cm.apartment_id)
      )
    )
  );

DROP POLICY IF EXISTS "Members upload chat photos to own folder" ON storage.objects;
CREATE POLICY "Members upload chat photos to own folder"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'chat-images'
    AND (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
    AND app_security.is_apartment_member(((storage.foldername(name))[1])::UUID)
  );

DROP POLICY IF EXISTS "Users delete own chat photos" ON storage.objects;
CREATE POLICY "Users delete own chat photos"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'chat-images'
    AND (storage.foldername(name))[2] = (SELECT auth.uid())::TEXT
  );

-- ============================================================
-- 3. PROFILES: privacy choices + member directory
-- ============================================================
ALTER TABLE public.profile_contact
  ADD COLUMN IF NOT EXISTS phone_visibility TEXT NOT NULL DEFAULT 'admins';
ALTER TABLE public.profile_contact ADD COLUMN IF NOT EXISTS bio TEXT;
ALTER TABLE public.profile_contact
  ADD COLUMN IF NOT EXISTS bio_visibility TEXT NOT NULL DEFAULT 'members';

DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid = 'public.profile_contact'::regclass AND contype = 'c'
      AND (pg_get_constraintdef(oid) ILIKE '%visibility%' OR pg_get_constraintdef(oid) ILIKE '%bio%')
  LOOP
    EXECUTE format('ALTER TABLE public.profile_contact DROP CONSTRAINT %I', c);
  END LOOP;
END $$;

ALTER TABLE public.profile_contact ADD CONSTRAINT profile_contact_visibility_check
  CHECK (phone_visibility IN ('private', 'admins', 'members')
         AND bio_visibility IN ('private', 'admins', 'members'));
ALTER TABLE public.profile_contact ADD CONSTRAINT profile_contact_bio_check
  CHECK (bio IS NULL OR length(bio) <= 300);

-- Any member may open a roommate's profile. Optional details are returned
-- only as the roommate chose: 'members' (everyone in the apartment),
-- 'admins' (apartment admins only) or 'private' (nobody).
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
  v_viewer_admin BOOLEAN;
  v_contact public.profile_contact;
  v_result JSONB;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  -- A shared apartment (admin role there preferred)
  SELECT me.apartment_id, me.role = 'admin' INTO v_apartment_id, v_viewer_admin
  FROM public.apartment_members me
  JOIN public.apartment_members them
    ON them.apartment_id = me.apartment_id AND them.user_id = p_user_id
  WHERE me.user_id = v_caller
  ORDER BY (me.role = 'admin') DESC
  LIMIT 1;

  IF v_apartment_id IS NULL THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;

  SELECT * INTO v_contact FROM public.profile_contact WHERE user_id = p_user_id;

  SELECT jsonb_build_object(
    'id', p.id,
    'name', p.name,
    'email', p.email,
    'avatar_url', p.avatar_url,
    'phone', CASE
      WHEN p_user_id = v_caller
        OR v_contact.phone_visibility = 'members'
        OR (v_contact.phone_visibility = 'admins' AND v_viewer_admin)
      THEN v_contact.phone END,
    'bio', CASE
      WHEN p_user_id = v_caller
        OR v_contact.bio_visibility = 'members'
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
REVOKE ALL ON FUNCTION public.get_roommate_profile(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_roommate_profile(UUID) TO authenticated;

-- ============================================================
-- 4. REALTIME
-- ============================================================
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['chore_assignees', 'chore_completions', 'chat_reads'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t
    ) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END $$;

ALTER TABLE public.chat_reads REPLICA IDENTITY FULL;
