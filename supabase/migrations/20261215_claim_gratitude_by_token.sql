-- Claim a pending appreciation by its secret token.
-- Applied to production 2026-12-15 (Supabase migration claim_gratitude_by_token).
-- Source of truth for the script text: v0-gratitude-network/scripts/027_claim_by_token.sql
--
-- Drops gratitudes_update_claim (any authenticated user could UPDATE any
-- pending row that had a claim_token). Replaces it with claim_gratitude_by_token
-- so iOS / signed-in clients can attach recipient_id only when they present
-- the secret token. Web attach uses the service role in lib/claim-attach.ts.

DROP POLICY IF EXISTS gratitudes_update_claim ON public.gratitudes;

CREATE OR REPLACE FUNCTION public.claim_gratitude_by_token(p_token text)
RETURNS public.gratitudes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_token uuid;
  v_row public.gratitudes;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required'
      USING ERRCODE = '42501';
  END IF;

  IF p_token IS NULL OR btrim(p_token) = '' THEN
    RETURN NULL;
  END IF;

  BEGIN
    v_token := btrim(p_token)::uuid;
  EXCEPTION
    WHEN invalid_text_representation THEN
      RETURN NULL;
  END;

  UPDATE public.gratitudes
  SET recipient_id = v_uid
  WHERE id = (
    SELECT id
    FROM public.gratitudes
    WHERE claim_token = v_token
      AND status = 'pending'
      AND (recipient_id IS NULL OR recipient_id = v_uid)
      AND author_id IS DISTINCT FROM v_uid
    ORDER BY created_at
    LIMIT 1
    FOR UPDATE
  )
  RETURNING * INTO v_row;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  RETURN v_row;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_gratitude_by_token(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.claim_gratitude_by_token(text) FROM anon;
GRANT EXECUTE ON FUNCTION public.claim_gratitude_by_token(text) TO authenticated;

COMMENT ON FUNCTION public.claim_gratitude_by_token(text) IS
  'Signed-in user claims a pending appreciation by secret claim_token. Sets recipient_id to auth.uid() only. Does not take a note already assigned to someone else, and the author cannot claim their own note. Execute is granted to authenticated only.';
