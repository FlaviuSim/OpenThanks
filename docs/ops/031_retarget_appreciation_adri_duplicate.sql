-- =============================================================================
-- Retarget appreciation: adrianaredondo (ghost) → adriana-redondo (real)
-- Executed against production (dsftvyuzmhlqadhbubgw / db.openthanks.com) on
-- 2026-12-15. Kept for audit / replay reference. Do NOT re-run against production.
-- =============================================================================
--
-- Why
--   Paloma (susana-paloma-osorio) thanked Adriana Redondo from Android.
--   recipient_name was @adriana-redondo, but recipient_id pointed at a
--   duplicate Apple Sign in account (adrianaredondo / posteo.de) that only
--   signed in once in Aug 2026. Real Adri uses Google adriana@armonia.earth
--   (@adriana-redondo). Accept returned:
--     "You are not the recipient of this appreciation"
--
-- Resolved IDs
--   gratitude  7016cbdb-5241-428b-a754-d2923accfcb1
--   author     susana-paloma-osorio  58201d29-f0ce-41e7-85b4-961e6e8585ab
--   was        adrianaredondo        74be040b-db32-4d07-9484-ac02537a2880
--   now        adriana-redondo       c22658c0-9f17-4a07-98d2-533767cd634a
--
-- Changes
--   gratitudes.recipient_id / name / email → real Adri
--   deleted ghost gratitude_pending; recipient_id UPDATE trigger inserted
--   gratitude_pending for adriana-redondo
--
-- Follow-up (same session)
--   Applied scripts/027_claim_by_token.sql (claim_gratitude_by_token RPC;
--   dropped insecure gratitudes_update_claim).
--   Emailed claim links to Adri (armonia.earth) and Vanessa
--   (vanessarave19@gmail.com) from flaviu@openthanks.com.
-- =============================================================================

BEGIN;

UPDATE public.gratitudes
SET
  recipient_id = 'c22658c0-9f17-4a07-98d2-533767cd634a',
  recipient_name = 'Adriana Redondo',
  recipient_email = 'adriana@armonia.earth'
WHERE id = '7016cbdb-5241-428b-a754-d2923accfcb1'
  AND status = 'pending'
  AND recipient_id = '74be040b-db32-4d07-9484-ac02537a2880';

DELETE FROM public.notifications
WHERE gratitude_id = '7016cbdb-5241-428b-a754-d2923accfcb1'
  AND type = 'gratitude_pending'
  AND user_id = '74be040b-db32-4d07-9484-ac02537a2880';

COMMIT;
