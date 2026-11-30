-- Fix appreciation_views RLS so clients can upsert their own view rows.
-- Upsert needs SELECT on the caller's existing row; party-only SELECT blocked that
-- and produced: "new row violates row-level security policy".

GRANT SELECT, INSERT, UPDATE ON public.appreciation_views TO authenticated;

DROP POLICY IF EXISTS appreciation_views_select_parties ON public.appreciation_views;
CREATE POLICY appreciation_views_select_parties
  ON public.appreciation_views
  FOR SELECT
  TO authenticated
  USING (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1
      FROM public.gratitudes g
      WHERE g.id = appreciation_views.gratitude_id
        AND (g.author_id = auth.uid() OR g.recipient_id = auth.uid())
    )
  );

DROP POLICY IF EXISTS appreciation_views_insert_own ON public.appreciation_views;
CREATE POLICY appreciation_views_insert_own
  ON public.appreciation_views
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS appreciation_views_update_own ON public.appreciation_views;
CREATE POLICY appreciation_views_update_own
  ON public.appreciation_views
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

-- Preferred client path: one RPC, bypasses upsert SELECT edge cases.
CREATE OR REPLACE FUNCTION public.record_appreciation_view(p_gratitude_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_author uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT g.author_id INTO v_author
  FROM public.gratitudes g
  WHERE g.id = p_gratitude_id;

  IF v_author IS NULL THEN
    RETURN;
  END IF;

  -- Author peeking at their own note isn't a meaningful "seen".
  IF v_author = v_uid THEN
    RETURN;
  END IF;

  INSERT INTO public.appreciation_views AS v (gratitude_id, user_id, last_viewed_at)
  VALUES (p_gratitude_id, v_uid, NOW())
  ON CONFLICT (gratitude_id, user_id) DO UPDATE
    SET last_viewed_at = EXCLUDED.last_viewed_at;
END;
$$;

REVOKE ALL ON FUNCTION public.record_appreciation_view(uuid) FROM public;
GRANT EXECUTE ON FUNCTION public.record_appreciation_view(uuid) TO authenticated;

COMMENT ON FUNCTION public.record_appreciation_view(uuid) IS
  'Records that the signed-in caller opened an appreciation (skips author self-views).';
