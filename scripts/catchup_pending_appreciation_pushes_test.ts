import {
  CATCHUP_BODY,
  catchupPayload,
  catchupUserIds,
} from "./catchup_pending_appreciation_pushes.ts";

Deno.test("one push per user with a pending linked note and a token", () => {
  const ids = catchupUserIds(
    [
      { recipient_id: "user-a", author_id: "author-1" },
      { recipient_id: "user-a", author_id: "author-2" },
      { recipient_id: "user-b", author_id: "author-1" },
      { recipient_id: "user-c", author_id: "author-1" },
      { recipient_id: "user-d", author_id: "user-d" },
      { recipient_id: null, author_id: "author-1" },
    ],
    [
      { user_id: "user-a", token: "aaa" },
      { user_id: "user-a", token: "aaa-2" },
      { user_id: "user-b", token: "   " },
      { user_id: "user-c", token: "ccc" },
      { user_id: "user-d", token: "ddd" },
      { user_id: null, token: "zzz" },
    ],
  );
  ids.sort();
  assertEquals(ids, ["user-a", "user-c"]);
});

Deno.test("catch-up copy is one sentence and opens the pending tab", () => {
  const payload = catchupPayload("user-a");
  assertEquals(payload.body, CATCHUP_BODY);
  assertEquals(payload.body, "Someone appreciated you, tap to see it.");
  assertEquals(payload.type, "gratitude_pending");
  assertEquals(payload.data.type, "gratitude_pending");
  assertEquals(payload.user_id, "user-a");
});

function assertEquals(actual: unknown, expected: unknown) {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) {
    throw new Error(`expected ${right} but got ${left}`);
  }
}
