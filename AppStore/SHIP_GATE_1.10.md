# Ship gate — OpenThanks 1.10 (3)

## Build

- Marketing version: **1.10**
- Build: **3**
- Archive **Release** (Product → Archive) and upload via Organizer / Transporter

## What’s New

Paste from `METADATA.md` → **What’s New (1.10)**.

## Before upload

1. ~~Apply on production Supabase~~ **Done** (`appreciation_views` + `appreciation_views_rls_fix` on `open-thanks` / `dsftvyuzmhlqadhbubgw`)
2. ~~Confirm `record_appreciation_view` RPC~~ **Done** (`authenticated` can execute; web `/api/views` returns 401 when signed out = live)
3. TestFlight smoke:
   - Guest browse → Sign in with Apple
   - Log out (no stuck heart; no stacked-sheet warning)
   - Own post: eye count after another signed-in account scrolls past in the feed
   - Compose → send → share
   - Home search (no preference-loop freeze)
   - Delete Account on a spare test account

## Connect

- Screenshots: iPhone 6.9" + iPad 13" (no age-gate welcome)
- Privacy nutrition labels unchanged (Product Interaction already declared)
- Export compliance: exempt encryption (`ITSAppUsesNonExemptEncryption = false`)
