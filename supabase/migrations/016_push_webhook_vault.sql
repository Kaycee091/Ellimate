-- 016: Push webhook with its secret in a header (read from Vault).
--
-- The dashboard webhook "send-push-on-notification" passed the shared
-- secret as a URL query parameter instead of the x-webhook-secret header,
-- so send-push refused every call (401) and pushes to closed phones were
-- not delivered. This replaces it with a trigger that:
--   * reads the secret and the function URL from Supabase Vault
--     (names below; set them once, never in this file or in Git),
--   * sends only the new notification's id (send-push reads the row
--     itself with the service role, claims it and checks preferences),
--   * only for rows that are waiting for a push (push on, status pending),
--   * never makes the INSERT fail: without the Vault entries, or if the
--     request cannot be queued, the notification is still saved (and is
--     still shown in the app; only the push is skipped).
--
-- Setup (once per project, by an operator, values never committed):
--   select vault.create_secret('<random>', 'ellimate_push_webhook_secret');
--   select vault.create_secret('https://<ref>.supabase.co/functions/v1/send-push',
--                              'ellimate_send_push_url');
--   supabase secrets set PUSH_WEBHOOK_SECRET=<same random>
--
-- Safe to run again.

CREATE OR REPLACE FUNCTION app_security.trg_send_push()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_secret TEXT;
  v_url TEXT;
BEGIN
  IF NOT NEW.push OR NEW.push_status IS DISTINCT FROM 'pending' THEN
    RETURN NEW;
  END IF;
  BEGIN
    SELECT decrypted_secret INTO v_secret
    FROM vault.decrypted_secrets WHERE name = 'ellimate_push_webhook_secret';
    SELECT decrypted_secret INTO v_url
    FROM vault.decrypted_secrets WHERE name = 'ellimate_send_push_url';
    IF v_secret IS NULL OR v_url IS NULL THEN
      RAISE WARNING 'send-push: Vault entries missing, push skipped';
      RETURN NEW;
    END IF;
    PERFORM net.http_post(
      url := v_url,
      body := jsonb_build_object(
        'type', 'INSERT', 'table', 'notifications', 'schema', 'public',
        'record', jsonb_build_object('id', NEW.id)),
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'x-webhook-secret', v_secret),
      timeout_milliseconds := 5000
    );
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'send-push: request not queued (%)', SQLSTATE;
  END;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION app_security.trg_send_push() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS "send-push-on-notification" ON public.notifications;
DROP TRIGGER IF EXISTS ellimate_send_push ON public.notifications;
CREATE TRIGGER ellimate_send_push
  AFTER INSERT ON public.notifications
  FOR EACH ROW EXECUTE FUNCTION app_security.trg_send_push();
