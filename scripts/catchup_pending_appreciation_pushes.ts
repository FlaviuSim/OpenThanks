/**
 * One-time catch-up for people who already have an unaccepted appreciation
 * and a device token, but never got a push (the notifications webhook was
 * not installed).
 *
 * One request per user, not per note. send-apns then delivers each of that
 * user's tokens to the matching APNs host.
 *
 *   deno run --allow-net --allow-env scripts/catchup_pending_appreciation_pushes.ts --dry-run
 *   deno run --allow-net --allow-env scripts/catchup_pending_appreciation_pushes.ts --send
 *
 * SUPABASE_SERVICE_ROLE_KEY is required. SUPABASE_URL defaults to the
 * open-thanks project. --dry-run prints the user count and does not call
 * send-apns. A run with neither flag does nothing.
 *
 * Predicate (also used for the read-only count):
 *   gratitudes.status = 'pending'
 *   recipient_id is not null          -- linked account
 *   recipient_id is distinct from author_id
 *   a non-empty device_push_tokens row exists for recipient_id
 */

const DEFAULT_URL = "https://dsftvyuzmhlqadhbubgw.supabase.co";
const PAGE = 1000;

export const CATCHUP_BODY = "Someone appreciated you, tap to see it.";

export type PendingNote = {
  recipient_id: string | null;
  author_id: string | null;
};

export type PushToken = {
  user_id: string | null;
  token: string | null;
};

export function catchupUserIds(notes: PendingNote[], tokens: PushToken[]): string[] {
  const withToken = new Set<string>();
  for (const row of tokens) {
    if (!row.user_id) continue;
    if (!row.token || row.token.trim().length === 0) continue;
    withToken.add(row.user_id);
  }

  const users = new Set<string>();
  for (const note of notes) {
    if (!note.recipient_id) continue;
    if (note.recipient_id === note.author_id) continue;
    if (!withToken.has(note.recipient_id)) continue;
    users.add(note.recipient_id);
  }
  return [...users];
}

export function catchupPayload(userId: string) {
  return {
    user_id: userId,
    type: "gratitude_pending",
    body: CATCHUP_BODY,
    data: { type: "gratitude_pending" },
  };
}

async function main(args: string[]) {
  const dryRun = args.includes("--dry-run");
  const send = args.includes("--send");
  if (dryRun === send) {
    console.error(
      "Pass exactly one of --dry-run or --send.\n" +
        "  --dry-run  print how many users would be notified\n" +
        "  --send     deliver one push per user",
    );
    Deno.exit(2);
  }

  const url = (Deno.env.get("SUPABASE_URL") ?? DEFAULT_URL).replace(/\/$/, "");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (!key) {
    console.error("SUPABASE_SERVICE_ROLE_KEY is required");
    Deno.exit(1);
  }

  const notes = await fetchAll<PendingNote>(
    url,
    key,
    "gratitudes?select=recipient_id,author_id&status=eq.pending&recipient_id=not.is.null&order=id.asc",
  );
  const tokens = await fetchAll<PushToken>(
    url,
    key,
    "device_push_tokens?select=user_id,token&token=not.is.null&order=id.asc",
  );
  const userIds = catchupUserIds(notes, tokens);
  console.log(`count=${userIds.length}`);

  if (dryRun) {
    console.log(`dry-run: ${userIds.length} user(s) would receive one push`);
    return;
  }

  let sent = 0;
  let failed = 0;
  for (const userId of userIds) {
    const res = await fetch(`${url}/functions/v1/send-apns`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${key}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(catchupPayload(userId)),
    });
    if (res.ok) {
      sent += 1;
      continue;
    }
    failed += 1;
    const detail = (await res.text()).slice(0, 300);
    console.error(`send failed status=${res.status} body=${detail}`);
  }
  console.log(`sent=${sent} failed=${failed}`);
  if (failed > 0) Deno.exit(1);
}

async function fetchAll<T>(url: string, key: string, pathAndQuery: string): Promise<T[]> {
  const rows: T[] = [];
  for (let offset = 0; offset < 100_000; offset += PAGE) {
    const res = await fetch(
      `${url}/rest/v1/${pathAndQuery}&limit=${PAGE}&offset=${offset}`,
      {
        headers: {
          apikey: key,
          Authorization: `Bearer ${key}`,
          Accept: "application/json",
        },
      },
    );
    if (res.status === 416) break;
    if (!res.ok) {
      const detail = (await res.text()).slice(0, 300);
      throw new Error(`GET ${pathAndQuery} status=${res.status} body=${detail}`);
    }
    const page = await res.json() as T[];
    rows.push(...page);
    if (page.length < PAGE) break;
  }
  return rows;
}

if (import.meta.main) {
  await main(Deno.args);
}
