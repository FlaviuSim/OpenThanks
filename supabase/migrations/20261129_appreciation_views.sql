-- Who viewed an appreciation (signed-in only). Visible to author + recipient,
-- similar to hearts list UX but private to the parties on the note.

CREATE TABLE IF NOT EXISTS public.appreciation_views (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  gratitude_id UUID NOT NULL REFERENCES public.gratitudes(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_viewed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (gratitude_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_appreciation_views_gratitude_id
  ON public.appreciation_views (gratitude_id, last_viewed_at DESC);

CREATE INDEX IF NOT EXISTS idx_appreciation_views_user_id
  ON public.appreciation_views (user_id);

ALTER TABLE public.appreciation_views ENABLE ROW LEVEL SECURITY;

-- Parties on the appreciation can list who has seen it.
DROP POLICY IF EXISTS appreciation_views_select_parties ON public.appreciation_views;
CREATE POLICY appreciation_views_select_parties
  ON public.appreciation_views
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.gratitudes g
      WHERE g.id = appreciation_views.gratitude_id
        AND (g.author_id = auth.uid() OR g.recipient_id = auth.uid())
    )
  );

-- Anyone signed in can record their own view (clients only fire on real opens).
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

COMMENT ON TABLE public.appreciation_views IS
  'Signed-in viewers of an appreciation; readable by author and recipient only.';
