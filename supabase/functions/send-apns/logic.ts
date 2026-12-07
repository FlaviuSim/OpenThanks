/**
 * Pure send-apns decisions. Kept out of index.ts so tests can import them
 * without starting the HTTP server.
 */

export const APNS_TOPIC = "com.openthanks.gratitude";

/** Retired bundle id. A leftover APNS_TOPIC secret must not win. */
export const LEGACY_APNS_TOPIC = "com.openthanks.app";

export const PRODUCTION_APNS_HOST = "https://api.push.apple.com";
export const SANDBOX_APNS_HOST = "https://api.sandbox.push.apple.com";

/** Types that get a phone push. Keep in sync with the webhook WHEN clause. */
export const PUSH_TYPES = new Set([
  "gratitude_pending",
  "gratitude_received",
  "heart_received",
  "email_bounced",
  "competition_winner",
]);

export type PushRequest = {
  user_id?: string;
  token?: string;
  environment?: "sandbox" | "production";
  title?: string;
  body?: string;
  data?: Record<string, string>;
  badge?: number;
  /** When set, derive title/body from notification type (optional helper). */
  type?: string;
  notification_id?: string;
  gratitude_id?: string;
};

export type TopicDecision = {
  topic: string;
  /** Set when APNS_TOPIC was present and was not the shipping bundle id. */
  ignoredConfigured: string | null;
};

/**
 * Always send as `com.openthanks.gratitude`.
 * An empty secret and the old `com.openthanks.app` default are ignored.
 */
export function resolveApnsTopic(configured: string | null | undefined): TopicDecision {
  const topic = configured?.trim() ?? "";
  if (topic === "" || topic === APNS_TOPIC) {
    return { topic: APNS_TOPIC, ignoredConfigured: null };
  }
  return { topic: APNS_TOPIC, ignoredConfigured: topic };
}

/**
 * Drop tokens Apple will never accept again.
 * BadTopic / a wrong team key must not wipe the table while the topic changes.
 */
export function shouldDropPushToken(status: number, reason: string): boolean {
  if (status === 410) return true;
  if (status !== 400) return false;
  return reason.includes("BadDeviceToken") || reason.includes("DeviceTokenNotForTopic");
}

/**
 * Production tokens go to production APNs. Sandbox tokens go to sandbox.
 * Any other environment is skipped so a mislabeled token is not delivered
 * to the wrong Apple host.
 */
export function apnsHostForEnvironment(
  environment: string | null | undefined,
): string | null {
  switch ((environment ?? "").trim().toLowerCase()) {
    case "production":
      return PRODUCTION_APNS_HOST;
    case "sandbox":
      return SANDBOX_APNS_HOST;
    default:
      return null;
  }
}

/**
 * Accepts either a direct push body or a Supabase Database Webhook envelope
 * (`{ type: "INSERT", table: "notifications", record: { ... } }`).
 */
export function normalizePushRequest(raw: unknown): PushRequest | null {
  if (!raw || typeof raw !== "object") return null;
  const body = raw as Record<string, unknown>;

  if (
    typeof body.type === "string" &&
    (body.type === "INSERT" || body.type === "UPDATE" || body.type === "DELETE") &&
    body.record &&
    typeof body.record === "object"
  ) {
    if (body.type !== "INSERT") return null;
    const record = body.record as Record<string, unknown>;
    const userId = asString(record.user_id);
    const notifType = asString(record.type);
    if (!userId || !notifType) return null;
    return {
      user_id: userId,
      type: notifType,
      notification_id: asString(record.id),
      gratitude_id: asString(record.gratitude_id),
    };
  }

  return body as PushRequest;
}

function asString(value: unknown): string | undefined {
  if (typeof value === "string" && value.length > 0) return value;
  if (typeof value === "number") return String(value);
  return undefined;
}
