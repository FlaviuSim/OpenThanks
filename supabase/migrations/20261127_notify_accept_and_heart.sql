-- Reliable push/inbox for accept + heart:
--   • author gets gratitude_received when a pending appreciation becomes accepted
--   • author and recipient get heart_received when someone hearts (not the actor)
--
-- Client paths still insert best-effort; these triggers cover claim/web/iOS
-- races and forgotten inserts. Deduped via unique indexes + EXISTS checks.
-- APNs fan-out stays on trg_dispatch_notification_push (notifications INSERT).

-- One accept notification per appreciation → author.
CREATE UNIQUE INDEX IF NOT EXISTS uniq_gratitude_received_notification
  ON public.notifications (user_id, gratitude_id)
  WHERE type = 'gratitude_received';

-- Heart uniqueness (author or recipient as user_id) — already present in
-- scripts/017_dedupe_heart_notifications.sql; keep idempotent.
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
  'Inserts gratitude_received for the author when status becomes accepted (push via dispatch).';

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
