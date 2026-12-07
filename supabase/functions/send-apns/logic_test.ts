import {
  APNS_TOPIC,
  LEGACY_APNS_TOPIC,
  PRODUCTION_APNS_HOST,
  PUSH_TYPES,
  SANDBOX_APNS_HOST,
  apnsHostForEnvironment,
  normalizePushRequest,
  resolveApnsTopic,
  shouldDropPushToken,
} from "./logic.ts";

Deno.test("topic is the shipping bundle, never the retired app id", () => {
  assertEquals(resolveApnsTopic(undefined).topic, APNS_TOPIC);
  assertEquals(resolveApnsTopic("").topic, APNS_TOPIC);
  assertEquals(resolveApnsTopic("  ").topic, APNS_TOPIC);
  assertEquals(resolveApnsTopic(LEGACY_APNS_TOPIC).topic, APNS_TOPIC);
  assertEquals(resolveApnsTopic(` ${LEGACY_APNS_TOPIC} `).topic, APNS_TOPIC);
  assertEquals(resolveApnsTopic(APNS_TOPIC).topic, APNS_TOPIC);

  const legacy = resolveApnsTopic(LEGACY_APNS_TOPIC);
  assertEquals(legacy.ignoredConfigured, LEGACY_APNS_TOPIC);
  assertEquals(resolveApnsTopic(APNS_TOPIC).ignoredConfigured, null);
  assertEquals(resolveApnsTopic(undefined).ignoredConfigured, null);
});

Deno.test("production and sandbox tokens use different APNs hosts", () => {
  assertEquals(apnsHostForEnvironment("production"), PRODUCTION_APNS_HOST);
  assertEquals(apnsHostForEnvironment("PRODUCTION"), PRODUCTION_APNS_HOST);
  assertEquals(apnsHostForEnvironment(" sandbox "), SANDBOX_APNS_HOST);
  assertEquals(apnsHostForEnvironment("sandbox"), SANDBOX_APNS_HOST);
  assertEquals(PRODUCTION_APNS_HOST.includes("sandbox"), false);
  assertEquals(SANDBOX_APNS_HOST.includes("sandbox"), true);
});

Deno.test("only dead tokens are deleted", () => {
  assertEquals(shouldDropPushToken(410, ""), true);
  assertEquals(shouldDropPushToken(400, '{"reason":"BadDeviceToken"}'), true);
  assertEquals(shouldDropPushToken(400, '{"reason":"DeviceTokenNotForTopic"}'), true);
  assertEquals(shouldDropPushToken(400, '{"reason":"BadTopic"}'), false);
  assertEquals(shouldDropPushToken(403, '{"reason":"InvalidProviderToken"}'), false);
  assertEquals(shouldDropPushToken(429, "TooManyRequests"), false);
});

Deno.test("unknown environments are not sent to production", () => {
  assertEquals(apnsHostForEnvironment("development"), null);
  assertEquals(apnsHostForEnvironment(""), null);
  assertEquals(apnsHostForEnvironment(null), null);
  assertEquals(apnsHostForEnvironment(undefined), null);
});

Deno.test("database webhook INSERT envelope becomes a push request", () => {
  const parsed = normalizePushRequest({
    type: "INSERT",
    table: "notifications",
    schema: "public",
    record: {
      id: "notif-1",
      user_id: "user-1",
      type: "gratitude_pending",
      gratitude_id: "grat-1",
    },
    old_record: null,
  });
  assertEquals(parsed, {
    user_id: "user-1",
    type: "gratitude_pending",
    notification_id: "notif-1",
    gratitude_id: "grat-1",
  });
});

Deno.test("webhook updates and incomplete records are ignored", () => {
  assertEquals(
    normalizePushRequest({
      type: "UPDATE",
      record: { user_id: "user-1", type: "gratitude_pending" },
    }),
    null,
  );
  assertEquals(
    normalizePushRequest({ type: "INSERT", record: { type: "heart_received" } }),
    null,
  );
  assertEquals(normalizePushRequest(null), null);
});

Deno.test("direct push bodies pass through", () => {
  const body = {
    user_id: "user-1",
    body: "Someone appreciated you, tap to see it.",
    type: "gratitude_pending",
  };
  assertEquals(normalizePushRequest(body), body);
});

Deno.test("push allowlist matches the webhook migration", () => {
  assertEquals(
    [...PUSH_TYPES].sort(),
    [
      "competition_winner",
      "email_bounced",
      "gratitude_pending",
      "gratitude_received",
      "heart_received",
    ],
  );
});

function assertEquals(actual: unknown, expected: unknown) {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) {
    throw new Error(`expected ${right} but got ${left}`);
  }
}
