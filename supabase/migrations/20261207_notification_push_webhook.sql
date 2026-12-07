-- Wire notifications INSERT to the send-apns edge function with a Supabase
-- Database Webhook (pg_net + supabase_functions.http_request).
--
-- This replaces 20261012_dispatch_notification_push.sql. That trigger reads
-- Vault secret `send_apns_service_role`, which was never created, so inserts
-- succeeded and pushes never fired. Do not create that Vault secret.
--
-- The service-role JWT is not stored in this file. After applying, add it on
-- the webhook (Dashboard → Database → Webhooks, or the SQL at the bottom).
-- The deployed send-apns must be the version that unwraps the webhook
-- envelope before this trigger will deliver anything.
--
-- Also installs the accept/heart notification inserts from
-- 20261127_notify_accept_and_heart.sql, which were never applied, and the
-- pending-recipient insert from 20261012_notify_recipient_on_gratitude_insert.sql
-- (including when recipient_id is linked later). Those triggers insert future
-- rows only. They do not backfill old accepts or hearts.
--
-- anon and authenticated cannot INSERT into notifications. service_role
-- bypasses RLS. The SECURITY DEFINER functions below run as postgres, which
-- also bypasses RLS. The web app and iOS app insert these rows with the
-- signed-in user, not the service role; those calls start failing and the
-- triggers are the replacement.

CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'net'
      AND p.proname = 'http_post'
  ) THEN
    RAISE EXCEPTION 'pg_net http_post is required for the send-apns database webhook';
  END IF;
END $$;

-- Same helper the Dashboard installs the first time a Database Webhook is
-- created. This project has the admin role and pg_net, but not the schema.
-- Failures are swallowed so a push outage cannot roll back the notification
-- insert (same guarantee as the old Vault trigger).
CREATE SCHEMA IF NOT EXISTS supabase_functions;

CREATE TABLE IF NOT EXISTS supabase_functions.migrations (
  version text PRIMARY KEY,
  inserted_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO supabase_functions.migrations (version)
VALUES ('initial'), ('20210809183423_update_grants')
ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS supabase_functions.hooks (
  id bigserial PRIMARY KEY,
  hook_table_id integer NOT NULL,
  hook_name text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  request_id bigint
);

CREATE INDEX IF NOT EXISTS supabase_functions_hooks_request_id_idx
  ON supabase_functions.hooks USING btree (request_id);

CREATE INDEX IF NOT EXISTS supabase_functions_hooks_h_table_id_h_name_idx
  ON supabase_functions.hooks USING btree (hook_table_id, hook_name);

COMMENT ON TABLE supabase_functions.hooks IS
  'Supabase Functions Hooks: audit trail for triggered database webhooks.';

ALTER TABLE supabase_functions.hooks ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION supabase_functions.http_request()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = supabase_functions
AS $function$
DECLARE
  request_id bigint;
  payload jsonb;
  url text := TG_ARGV[0]::text;
  method text := TG_ARGV[1]::text;
  headers jsonb DEFAULT '{}'::jsonb;
  params jsonb DEFAULT '{}'::jsonb;
  timeout_ms integer DEFAULT 1000;
BEGIN
  IF url IS NULL OR url = 'null' THEN
    RAISE EXCEPTION 'url argument is missing';
  END IF;

  IF method IS NULL OR method = 'null' THEN
    RAISE EXCEPTION 'method argument is missing';
  END IF;

  IF TG_ARGV[2] IS NULL OR TG_ARGV[2] = 'null' THEN
    headers = '{"Content-Type": "application/json"}'::jsonb;
  ELSE
    headers = TG_ARGV[2]::jsonb;
  END IF;

  IF TG_ARGV[3] IS NULL OR TG_ARGV[3] = 'null' THEN
    params = '{}'::jsonb;
  ELSE
    params = TG_ARGV[3]::jsonb;
  END IF;

  IF TG_ARGV[4] IS NULL OR TG_ARGV[4] = 'null' THEN
    timeout_ms = 1000;
  ELSE
    timeout_ms = TG_ARGV[4]::integer;
  END IF;

  CASE
    WHEN method = 'GET' THEN
      SELECT http_get INTO request_id FROM net.http_get(
        url,
        params,
        headers,
        timeout_ms
      );
    WHEN method = 'POST' THEN
      payload = jsonb_build_object(
        'old_record', OLD,
        'record', NEW,
        'type', TG_OP,
        'table', TG_TABLE_NAME,
        'schema', TG_TABLE_SCHEMA
      );

      SELECT http_post INTO request_id FROM net.http_post(
        url,
        payload,
        params,
        headers,
        timeout_ms
      );
    ELSE
      RAISE EXCEPTION 'method argument % is invalid', method;
  END CASE;

  INSERT INTO supabase_functions.hooks (hook_table_id, hook_name, request_id)
  VALUES (TG_RELID, TG_NAME, request_id);

  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    RAISE WARNING 'supabase_functions.http_request failed: %', SQLERRM;
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION supabase_functions.http_request() FROM PUBLIC;
GRANT USAGE ON SCHEMA supabase_functions TO postgres, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION supabase_functions.http_request() TO postgres, anon, authenticated, service_role;

COMMENT ON FUNCTION supabase_functions.http_request() IS
  'Database Webhook trigger. POSTs the standard {type, table, schema, record, old_record} envelope via pg_net. Errors never roll back the row.';

-- ---------------------------------------------------------------------------
-- Accept + heart notification rows (20261127), missing on prod.
-- APNs fan-out is the webhook below, not the Vault trigger.
-- ---------------------------------------------------------------------------

CREATE UNIQUE INDEX IF NOT EXISTS uniq_gratitude_received_notification
  ON public.notifications (user_id, gratitude_id)
  WHERE type = 'gratitude_received';

CREATE UNIQUE INDEX IF NOT EXISTS uniq_heart_received_notification
  ON public.notifications (user_id, from_user_id, gratitude_id)
  WHERE type = 'heart_received';

CREATE OR REPLACE FUNCTION public.notify_author_on_gratitude_accepted()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  actor uuid;
BEGIN
  IF NEW.status IS DISTINCT FROM 'accepted' THEN
    RETURN NEW;
  END IF;
  -- Only fire on the transition into accepted (not re-updates).
  IF TG_OP = 'UPDATE' AND OLD.status IS NOT DISTINCT FROM 'accepted' THEN
    RETURN NEW;
  END IF;
  IF NEW.author_id IS NULL THEN
    RETURN NEW;
  END IF;

  actor := COALESCE(NEW.recipient_id, CASE WHEN TG_OP = 'UPDATE' THEN OLD.recipient_id ELSE NULL END);
  IF actor IS NOT NULL AND actor = NEW.author_id THEN
    RETURN NEW;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.notifications n
    WHERE n.user_id = NEW.author_id
      AND n.gratitude_id = NEW.id
      AND n.type = 'gratitude_received'
    LIMIT 1
  ) THEN
    RETURN NEW;
  END IF;

  BEGIN
    INSERT INTO public.notifications (user_id, type, gratitude_id, from_user_id)
    VALUES (NEW.author_id, 'gratitude_received', NEW.id, actor);
  EXCEPTION
    WHEN unique_violation THEN
      NULL;
  END;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_author_on_gratitude_accepted ON public.gratitudes;
CREATE TRIGGER trg_notify_author_on_gratitude_accepted
  AFTER UPDATE OF status ON public.gratitudes
  FOR EACH ROW
  EXECUTE FUNCTION public.notify_author_on_gratitude_accepted();

COMMENT ON FUNCTION public.notify_author_on_gratitude_accepted() IS
  'Inserts gratitude_received for the author when status becomes accepted (push via the notifications webhook).';

CREATE OR REPLACE FUNCTION public.notify_parties_on_heart_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  author uuid;
  recipient uuid;
  target uuid;
BEGIN
  SELECT g.author_id, g.recipient_id
    INTO author, recipient
  FROM public.gratitudes g
  WHERE g.id = NEW.gratitude_id;

  IF author IS NULL THEN
    RETURN NEW;
  END IF;

  FOREACH target IN ARRAY ARRAY[author, recipient]
  LOOP
    IF target IS NULL THEN
      CONTINUE;
    END IF;
    IF target = NEW.user_id THEN
      CONTINUE;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.notifications n
      WHERE n.user_id = target
        AND n.from_user_id = NEW.user_id
        AND n.gratitude_id = NEW.gratitude_id
        AND n.type = 'heart_received'
      LIMIT 1
    ) THEN
      CONTINUE;
    END IF;

    BEGIN
      INSERT INTO public.notifications (user_id, type, gratitude_id, from_user_id)
      VALUES (target, 'heart_received', NEW.gratitude_id, NEW.user_id);
    EXCEPTION
      WHEN unique_violation THEN
        NULL;
    END;
  END LOOP;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_parties_on_heart_insert ON public.hearts;
CREATE TRIGGER trg_notify_parties_on_heart_insert
  AFTER INSERT ON public.hearts
  FOR EACH ROW
  EXECUTE FUNCTION public.notify_parties_on_heart_insert();

COMMENT ON FUNCTION public.notify_parties_on_heart_insert() IS
  'Inserts heart_received for author and recipient (excluding the hearter).';

-- Pending inbox row for a linked member. Covers gratitude INSERT (web/iOS
-- create already sets recipient_id) and a later recipient_id link (claim).
-- Client inserts of gratitude_pending are denied once INSERT is locked down.
CREATE OR REPLACE FUNCTION public.notify_recipient_on_gratitude_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.recipient_id IS NOT DISTINCT FROM OLD.recipient_id THEN
    RETURN NEW;
  END IF;

  IF NEW.recipient_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.recipient_id = NEW.author_id THEN
    RETURN NEW;
  END IF;

  IF COALESCE(NEW.status, 'pending') IS DISTINCT FROM 'pending' THEN
    RETURN NEW;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.notifications n
    WHERE n.user_id = NEW.recipient_id
      AND n.gratitude_id = NEW.id
      AND n.type = 'gratitude_pending'
    LIMIT 1
  ) THEN
    RETURN NEW;
  END IF;

  BEGIN
    INSERT INTO public.notifications (user_id, type, gratitude_id, from_user_id)
    VALUES (NEW.recipient_id, 'gratitude_pending', NEW.id, NEW.author_id);
  EXCEPTION
    WHEN unique_violation THEN
      NULL;
  END;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_recipient_on_gratitude_insert ON public.gratitudes;
CREATE TRIGGER trg_notify_recipient_on_gratitude_insert
  AFTER INSERT ON public.gratitudes
  FOR EACH ROW
  EXECUTE FUNCTION public.notify_recipient_on_gratitude_insert();

DROP TRIGGER IF EXISTS trg_notify_recipient_on_gratitude_recipient ON public.gratitudes;
CREATE TRIGGER trg_notify_recipient_on_gratitude_recipient
  AFTER UPDATE OF recipient_id ON public.gratitudes
  FOR EACH ROW
  EXECUTE FUNCTION public.notify_recipient_on_gratitude_insert();

COMMENT ON FUNCTION public.notify_recipient_on_gratitude_insert() IS
  'Inserts gratitude_pending when a pending appreciation is created for, or later linked to, a member recipient.';

-- Repair a missing inbox row for a pending note the caller already belongs to.
-- The caller must be that note's recipient or author. The row is always for
-- the recipient. A second call finds the existing row and does not insert, so
-- the notifications webhook sends at most one push.
CREATE OR REPLACE FUNCTION public.ensure_pending_gratitude_notification(p_gratitude_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_author uuid;
  v_recipient uuid;
  v_status text;
  v_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required'
      USING ERRCODE = '42501';
  END IF;

  IF p_gratitude_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT g.author_id, g.recipient_id, COALESCE(g.status, 'pending')
    INTO v_author, v_recipient, v_status
  FROM public.gratitudes g
  WHERE g.id = p_gratitude_id;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  IF v_uid IS DISTINCT FROM v_recipient AND v_uid IS DISTINCT FROM v_author THEN
    RETURN NULL;
  END IF;

  IF v_status IS DISTINCT FROM 'pending' THEN
    RETURN NULL;
  END IF;

  IF v_recipient IS NULL OR v_recipient = v_author THEN
    RETURN NULL;
  END IF;

  SELECT n.id
    INTO v_id
  FROM public.notifications n
  WHERE n.user_id = v_recipient
    AND n.gratitude_id = p_gratitude_id
    AND n.type = 'gratitude_pending'
  LIMIT 1;

  IF v_id IS NOT NULL THEN
    RETURN v_id;
  END IF;

  INSERT INTO public.notifications (user_id, type, gratitude_id, from_user_id)
  VALUES (v_recipient, 'gratitude_pending', p_gratitude_id, v_author)
  RETURNING id INTO v_id;

  RETURN v_id;
EXCEPTION
  WHEN unique_violation THEN
    SELECT n.id
      INTO v_id
    FROM public.notifications n
    WHERE n.user_id = v_recipient
      AND n.gratitude_id = p_gratitude_id
      AND n.type = 'gratitude_pending'
    LIMIT 1;
    RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION public.ensure_pending_gratitude_notification(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.ensure_pending_gratitude_notification(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.ensure_pending_gratitude_notification(uuid) TO authenticated;

COMMENT ON FUNCTION public.ensure_pending_gratitude_notification(uuid) IS
  'Inserts one gratitude_pending for the recipient when the caller is that pending note''s author or recipient and the inbox row is missing.';

-- Close the push-spam hole: notifications_insert_system was WITH CHECK (true)
-- for public, and anon has INSERT. Drop that policy and the grants.
-- service_role has BYPASSRLS. Trigger functions above are SECURITY DEFINER
-- owned by postgres, which also has BYPASSRLS, so they can still insert.
DROP POLICY IF EXISTS notifications_insert_system ON public.notifications;

REVOKE INSERT ON TABLE public.notifications FROM PUBLIC;
REVOKE INSERT ON TABLE public.notifications FROM anon;
REVOKE INSERT ON TABLE public.notifications FROM authenticated;

GRANT INSERT ON TABLE public.notifications TO service_role;

-- Retire the Vault dispatcher if 20261012 was applied. It no-ops without the
-- secret and would double-send if that secret were added later.
DROP TRIGGER IF EXISTS trg_dispatch_notification_push ON public.notifications;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'dispatch_notification_push'
  ) THEN
    EXECUTE $comment$
      COMMENT ON FUNCTION public.dispatch_notification_push() IS
        'Unused. Push uses the send_apns_on_notification_insert database webhook, not Vault secret send_apns_service_role.'
    $comment$;
  END IF;
END $$;

DROP TRIGGER IF EXISTS send_apns_on_notification_insert ON public.notifications;

-- Allowlist matches PUSH_TYPES in supabase/functions/send-apns/logic.ts.
-- Header is Content-Type only. send-apns rejects the call until the owner
-- adds Authorization: Bearer <service_role key> (Project Settings → API).
-- Do not commit that key, and do not put it in Vault.
CREATE TRIGGER send_apns_on_notification_insert
  AFTER INSERT ON public.notifications
  FOR EACH ROW
  WHEN (
    NEW.type = ANY (ARRAY[
      'gratitude_pending',
      'gratitude_received',
      'heart_received',
      'email_bounced',
      'competition_winner'
    ]::text[])
  )
  EXECUTE FUNCTION supabase_functions.http_request(
    'https://dsftvyuzmhlqadhbubgw.supabase.co/functions/v1/send-apns',
    'POST',
    '{"Content-Type":"application/json"}',
    '{}',
    '10000'
  );

COMMENT ON TRIGGER send_apns_on_notification_insert ON public.notifications IS
  'Database Webhook: POST the new row to send-apns. Needs an Authorization Bearer service_role header before Apple is contacted.';
