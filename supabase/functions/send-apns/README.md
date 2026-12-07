# send-apns Edge Function

Delivers iOS remote notifications through APNs using tokens in `device_push_tokens`.

## One-time Apple setup

1. [Apple Developer](https://developer.apple.com/account) → **Certificates, Identifiers & Profiles**
2. Enable **Push Notifications** on App ID `com.openthanks.gratitude`
3. **Keys** → create a key with **Apple Push Notifications service (APNs)** → download the `.p8` (once)
4. Note **Key ID**, **Team ID** (`XA73L5SR8P` for OpenThanks), and keep the `.p8` contents

## Supabase secrets (Edge Function)

```bash
supabase secrets set \
  APNS_KEY="$(cat AuthKey_XXXXXX.p8 | sed ':a;N;$!ba;s/\n/\\n/g')" \
  APNS_KEY_ID="YOUR_KEY_ID" \
  APNS_TEAM_ID="XA73L5SR8P"
```

The function always sends topic `com.openthanks.gratitude`. If `APNS_TOPIC` is still `com.openthanks.app`, that value is ignored. You can delete the old secret.

`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are usually injected automatically for Edge Functions.

Production tokens (`device_push_tokens.environment = production`) go to `api.push.apple.com`. Sandbox tokens go to `api.sandbox.push.apple.com`. Any other environment is skipped.

## Deploy

```bash
cd /path/to/OpenThanks
supabase functions deploy send-apns --project-ref dsftvyuzmhlqadhbubgw
```

## Auto-fire on `notifications` INSERT

Apply migration `20261207_notification_push_webhook.sql`. It installs a Database Webhook (`supabase_functions.http_request` + `pg_net`) on `public.notifications` INSERT for:

- `gratitude_pending`
- `gratitude_received`
- `heart_received`
- `email_bounced`
- `competition_winner`

It also installs the accept, heart, and pending-recipient notification inserts if those triggers are still missing. It does not backfill old rows.

`anon` and `authenticated` lose `INSERT` on `notifications`. The web app (`app/api/gratitudes/route.ts`, `app/api/hearts/route.ts`) and the iOS app insert those rows with the signed-in user, not the service role. Those inserts start returning permission denied. The triggers above write the same rows. Service-role jobs keep working: Friday reminders, pay-it-forward reminders, pending-member reminders, email-bounce alerts, and web claim attach.

Do **not** create Vault secret `send_apns_service_role`. The migration drops `trg_dispatch_notification_push` so that path cannot double-send later.

The webhook body is the standard envelope (`type`, `table`, `schema`, `record`). This function unwraps INSERT payloads.

The migration does not embed the service-role key. Until you add it, send-apns returns 401 and no push is attempted:

1. Deploy this function first (the copy currently in prod does not unwrap the envelope, and it still defaults the topic to `com.openthanks.app`).
2. Apply the migration.
3. Dashboard → **Database** → **Webhooks** → `send_apns_on_notification_insert` → add header `Authorization: Bearer <service_role key>` (Project Settings → API). The key stays in the webhook config, not in git and not in Vault.

Or run this once in the SQL editor, with the real key substituted. Do not commit it:

```sql
drop trigger if exists send_apns_on_notification_insert on public.notifications;
create trigger send_apns_on_notification_insert
  after insert on public.notifications
  for each row
  when (new.type = any (array[
    'gratitude_pending',
    'gratitude_received',
    'heart_received',
    'email_bounced',
    'competition_winner'
  ]::text[]))
  execute function supabase_functions.http_request(
    'https://dsftvyuzmhlqadhbubgw.supabase.co/functions/v1/send-apns',
    'POST',
    '{"Content-Type":"application/json","Authorization":"Bearer <SERVICE_ROLE_KEY>"}',
    '{}',
    '10000'
  );
```

## Test send

```bash
curl -i "https://dsftvyuzmhlqadhbubgw.supabase.co/functions/v1/send-apns" \
  -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "user_id": "USER_UUID",
    "title": "Test from OpenThanks",
    "body": "If you see this, APNs is working.",
    "data": { "type": "test" }
  }'
```

Debug builds register **sandbox** tokens; TestFlight / App Store use **production**. The function picks the host from each row’s `environment`.

## Related migrations

- `20261012_notify_recipient_on_gratitude_insert.sql` — inserts `gratitude_pending` when a pending appreciation is created for a member `recipient_id`
- `20261207_notification_push_webhook.sql` — Database Webhook above, plus accept/heart notification rows
- `scripts/catchup_pending_appreciation_pushes.ts` — one-time push for users who already have an unaccepted note and a device token (`--dry-run` prints the count; `--send` delivers)
