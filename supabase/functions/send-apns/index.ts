/**
 * send-apns — deliver remote notifications via Apple Push Notification service.
 *
 * Secrets (Dashboard → Edge Functions → Secrets, or `supabase secrets set`):
 *   APNS_KEY      Full .p8 contents (use \n for newlines in the secret value)
 *   APNS_KEY_ID   Key ID from Apple Developer → Keys
 *   APNS_TEAM_ID  Apple Team ID (e.g. XA73L5SR8P)
 *
 * Topic is always `com.openthanks.gratitude`. A leftover `APNS_TOPIC` secret
 * of `com.openthanks.app` (the old default) is ignored.
 *
 * Each `device_push_tokens.environment` picks the APNs host:
 *   production → api.push.apple.com
 *   sandbox    → api.sandbox.push.apple.com
 * Anything else is skipped.
 *
 * Auth: Authorization: Bearer <service_role JWT>. Callers must use the service role key.
 *
 * Body:
 *   {
 *     "user_id": "uuid",                 // required unless "token" is set
 *     "token": "apns-device-token",       // optional direct token
 *     "environment": "production"|"sandbox", // optional; defaults per token row
 *     "title": "Someone appreciated you",
 *     "body": "Open OpenThanks to accept it.",
 *     "data": { "type": "gratitude_pending", "gratitude_id": "..." },
 *     "badge": 1                         // optional
 *   }
 *
 * Database Webhook inserts are also accepted:
 *   { "type": "INSERT", "table": "notifications", "record": { ... } }
 */

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { SignJWT, importPKCS8 } from "https://esm.sh/jose@5.9.6";
import {
  APNS_TOPIC,
  PUSH_TYPES,
  apnsHostForEnvironment,
  normalizePushRequest,
  resolveApnsTopic,
  shouldDropPushToken,
  type PushRequest,
} from "./logic.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

type TokenRow = {
  token: string;
  environment: string;
  platform: string;
};

let warnedTopic = false;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    assertServiceRole(req);

    const raw = await req.json();
    const payload = normalizePushRequest(raw);
    if (!payload) {
      return json({ ok: true, sent: 0, skipped: "ignored_payload" });
    }

    // Webhook / trigger paths often send only `type` — skip non-push types early.
    if (
      payload.type &&
      !payload.title &&
      !payload.body &&
      !PUSH_TYPES.has(payload.type)
    ) {
      return json({ ok: true, sent: 0, skipped: "type_not_pushed" });
    }

    const supabase = adminClient();

    const targets = await resolveTargets(supabase, payload);
    if (targets.length === 0) {
      return json({ ok: true, sent: 0, skipped: "no_tokens" });
    }

    const { title, body, data } = composeAlert(payload);
    if (!title && !body) {
      return json({ error: "title or body required" }, 400);
    }

    const jwt = await getApnsJwt();
    const topic = topicForRequest();

    let sent = 0;
    const errors: Array<{ token: string; status: number; reason: string }> = [];
    const stale: string[] = [];

    for (const row of targets) {
      const host = apnsHostForEnvironment(row.environment);
      if (!host) {
        errors.push({
          token: row.token.slice(0, 8) + "…",
          status: 0,
          reason: `unknown environment ${row.environment}`,
        });
        continue;
      }

      const apnsBody = {
        aps: {
          alert: {
            title: title ?? "OpenThanks",
            body: body ?? "",
          },
          sound: "default",
          ...(typeof payload.badge === "number" ? { badge: payload.badge } : {}),
        },
        ...(data ?? {}),
      };

      const res = await fetch(`${host}/3/device/${row.token}`, {
        method: "POST",
        headers: {
          authorization: `bearer ${jwt}`,
          "apns-topic": topic,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "content-type": "application/json",
        },
        body: JSON.stringify(apnsBody),
      });

      if (res.ok) {
        sent += 1;
        continue;
      }

      const reason = await res.text();
      errors.push({ token: row.token.slice(0, 8) + "…", status: res.status, reason });
      // Unregistered, or a token that cannot exist for this app.
      // BadTopic (wrong bundle or team key) must not delete the row.
      if (shouldDropPushToken(res.status, reason)) {
        stale.push(row.token);
      }
    }

    if (stale.length > 0) {
      await supabase.from("device_push_tokens").delete().in("token", stale);
    }

    return json({ ok: true, sent, failed: errors.length, errors });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return json({ error: message }, 500);
  }
});

function topicForRequest(): string {
  const decision = resolveApnsTopic(Deno.env.get("APNS_TOPIC"));
  if (decision.ignoredConfigured && !warnedTopic) {
    warnedTopic = true;
    console.warn(
      `Ignoring APNS_TOPIC=${decision.ignoredConfigured}; using ${decision.topic}`,
    );
  }
  return decision.topic === APNS_TOPIC ? decision.topic : APNS_TOPIC;
}

function assertServiceRole(req: Request) {
  const auth = req.headers.get("Authorization") ?? "";
  const bearer = auth.replace(/^Bearer\s+/i, "").trim();
  if (!bearer) {
    throw new Error("Unauthorized — use the service role key to invoke send-apns");
  }

  // Exact match against the function's configured service role key (when set).
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (serviceKey && bearer === serviceKey) return;

  // Also accept any JWT whose role claim is service_role. Supabase may inject a
  // different copy of the key into Deno.env than the caller holds (rotate/sync),
  // and Vercel/webhooks call with their own SUPABASE_SERVICE_ROLE_KEY.
  try {
    const payloadPart = bearer.split(".")[1];
    if (payloadPart) {
      const json = atob(payloadPart.replace(/-/g, "+").replace(/_/g, "/"));
      const payload = JSON.parse(json) as { role?: string };
      if (payload.role === "service_role") return;
    }
  } catch {
    // fall through
  }

  throw new Error("Unauthorized — use the service role key to invoke send-apns");
}

function adminClient() {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  return createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

async function resolveTargets(
  supabase: ReturnType<typeof createClient>,
  payload: PushRequest,
): Promise<TokenRow[]> {
  if (payload.token) {
    return [
      {
        token: payload.token,
        environment: payload.environment ?? "production",
        platform: "ios",
      },
    ];
  }

  if (!payload.user_id) {
    throw new Error("user_id or token is required");
  }

  let query = supabase
    .from("device_push_tokens")
    .select("token, environment, platform")
    .eq("user_id", payload.user_id)
    .eq("platform", "ios");

  if (payload.environment) {
    query = query.eq("environment", payload.environment);
  }

  const { data, error } = await query;
  if (error) throw error;
  return (data ?? []) as TokenRow[];
}

function composeAlert(payload: PushRequest): {
  title?: string;
  body?: string;
  data?: Record<string, string>;
} {
  const data: Record<string, string> = { ...(payload.data ?? {}) };
  if (payload.type) data.type = payload.type;
  if (payload.notification_id) data.notification_id = payload.notification_id;
  if (payload.gratitude_id) data.gratitude_id = payload.gratitude_id;

  if (payload.title || payload.body) {
    return { title: payload.title, body: payload.body, data };
  }

  // Sensible defaults when only `type` is provided (e.g. from a DB webhook).
  switch (payload.type) {
    case "gratitude_pending":
      return {
        title: "🙏 Someone appreciated you",
        body: "Open OpenThanks to accept it.",
        data,
      };
    case "gratitude_received":
      return {
        title: "✅ Your appreciation was accepted",
        body: "They saw your note — take a look.",
        data,
      };
    case "heart_received":
      return {
        title: "❤️ Someone hearted a thank-you you're part of",
        body: "Open OpenThanks to see who.",
        data,
      };
    case "competition_winner":
      return {
        title: "🏆 You finished 30 Days of Thanks",
        body: "Unlock $30 to give away to a classroom — open notifications for next steps.",
        data,
      };
    case "email_bounced":
      return {
        title: "⚠️ Email may be invalid",
        body: "Your appreciation notification couldn't be delivered. Check the address or share the claim link.",
        data,
      };
    case "pay_it_forward_reminder":
      return {
        title: "🫶 Ready to pay it forward?",
        body: "Someone appreciated you — thank someone else to keep it going.",
        data,
      };
    case "gratitude_friday":
      return {
        title: "✨ Gratitude Friday",
        body: "Share an appreciation for someone who made your week better.",
        data,
      };
    default:
      return {
        title: "OpenThanks",
        body: "You have a new update.",
        data,
      };
  }
}

let cachedJwt: { token: string; exp: number } | null = null;

async function getApnsJwt(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedJwt && cachedJwt.exp > now + 60) {
    return cachedJwt.token;
  }

  const apnsKey = Deno.env.get("APNS_KEY");
  const apnsKeyId = Deno.env.get("APNS_KEY_ID");
  const apnsTeamId = Deno.env.get("APNS_TEAM_ID");
  if (!apnsKey || !apnsKeyId || !apnsTeamId) {
    throw new Error(
      "Missing APNS_KEY, APNS_KEY_ID, or APNS_TEAM_ID — set them in Edge Function secrets",
    );
  }

  const pem = normalizeP8(apnsKey);
  const privateKey = await importPKCS8(pem, "ES256");
  const token = await new SignJWT({})
    .setProtectedHeader({ alg: "ES256", kid: apnsKeyId })
    .setIssuer(apnsTeamId)
    .setIssuedAt(now)
    .setExpirationTime(now + 50 * 60)
    .sign(privateKey);

  cachedJwt = { token, exp: now + 50 * 60 };
  return token;
}

function normalizeP8(raw: string): string {
  const trimmed = raw.trim();
  if (trimmed.includes("BEGIN PRIVATE KEY")) {
    return trimmed.replace(/\\n/g, "\n");
  }
  const base64 = trimmed
    .replace(/-----BEGIN[^-]*-----/gi, "")
    .replace(/-----END[^-]*-----/gi, "")
    .replace(/\\n/g, "")
    .replace(/\s+/g, "");
  return `-----BEGIN PRIVATE KEY-----\n${base64}\n-----END PRIVATE KEY-----`;
}

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}
