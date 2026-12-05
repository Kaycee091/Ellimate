// ElliMate — send-push Edge Function
//
// Delivers every new row in public.notifications to the recipient's devices
// through Firebase Cloud Messaging (HTTP v1 API).
//
// Wiring (see README "Push notifications"):
//   1. supabase secrets set FCM_SERVICE_ACCOUNT="$(cat service-account.json)"
//      supabase secrets set PUSH_WEBHOOK_SECRET=<random string>
//   2. supabase functions deploy send-push --no-verify-jwt
//   3. Dashboard → Database → Webhooks → new webhook on table
//      `notifications`, event INSERT, type "Supabase Edge Functions",
//      function `send-push`, HTTP header  x-webhook-secret: <same string>
//
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided automatically.
//
// Security: requests without the shared secret are refused (also when the
// secret is not configured). Only the notification id is taken from the
// request; the row itself is read from the database, sent only when its
// push flag is on (migration 010: user preferences), claimed atomically so
// webhook retries never send twice, and the outcome is stored in
// notifications.push_status / push_sent_at.

import { createClient } from "jsr:@supabase/supabase-js@2";

interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

interface NotificationRow {
  id: string;
  user_id: string;
  type: string;
  title: string;
  message: string;
  data: Record<string, unknown> | null;
  push: boolean;
  push_status: string | null;
}

// Must match the channels the app creates (lib/core/constants/app_constants.dart)
const CHANNELS: Record<string, string> = {
  chat: "chat_channel",
  laundry: "laundry_channel",
  chore: "chores_channel",
  expense: "expenses_channel",
  poll: "polls_channel",
  meeting: "meetings_channel",
  system: "membership_channel",
};

function base64Url(input: ArrayBuffer | string): string {
  const bytes = typeof input === "string"
    ? new TextEncoder().encode(input)
    : new Uint8Array(input);
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToDer(pem: string): ArrayBuffer {
  const body = pem
    .replace(/-----BEGIN PRIVATE KEY-----/, "")
    .replace(/-----END PRIVATE KEY-----/, "")
    .replace(/\\n/g, "")
    .replace(/\s+/g, "");
  const raw = atob(body);
  const der = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) der[i] = raw.charCodeAt(i);
  return der.buffer;
}

let cachedToken: { value: string; expiresAt: number } | null = null;

/** OAuth2 access token for the FCM API, from the service account. */
async function getAccessToken(sa: ServiceAccount): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedToken && cachedToken.expiresAt - 60 > now) return cachedToken.value;

  const header = base64Url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = base64Url(JSON.stringify({
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const unsigned = `${header}.${claims}`;

  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(unsigned),
  );
  const jwt = `${unsigned}.${base64Url(signature)}`;

  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });
  if (!res.ok) {
    throw new Error(`Google OAuth failed: ${res.status} ${await res.text()}`);
  }
  const json = await res.json();
  cachedToken = { value: json.access_token, expiresAt: now + json.expires_in };
  return cachedToken.value;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function sameSecret(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  // Fail closed: no secret configured means nobody may call this.
  const secret = Deno.env.get("PUSH_WEBHOOK_SECRET") ?? "";
  const given = req.headers.get("x-webhook-secret") ?? "";
  if (!secret || !sameSecret(given, secret)) {
    return json({ error: "unauthorized" }, 401);
  }

  const saRaw = Deno.env.get("FCM_SERVICE_ACCOUNT");
  if (!saRaw) return json({ error: "FCM_SERVICE_ACCOUNT secret is not set" }, 500);
  let sa: ServiceAccount;
  try {
    sa = JSON.parse(saRaw);
  } catch {
    return json({ error: "FCM_SERVICE_ACCOUNT is not valid JSON" }, 500);
  }

  let payload: { type?: string; table?: string; record?: { id?: unknown } };
  try {
    payload = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }
  const id = payload.record?.id;
  if (
    payload.type !== "INSERT" || payload.table !== "notifications" ||
    typeof id !== "string" || !/^[0-9a-f-]{36}$/i.test(id)
  ) {
    return json({ skipped: true });
  }

  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false } },
  );

  // Claim the row: only a pending notification with push on is sent, once.
  const { data: claimed, error: claimError } = await supabase
    .from("notifications")
    .update({ push_status: "sending" })
    .eq("id", id)
    .eq("push", true)
    .eq("push_status", "pending")
    .select("id, user_id, type, title, message, data, push, push_status")
    .maybeSingle();
  if (claimError) return json({ error: claimError.message }, 500);
  if (!claimed) return json({ skipped: true }); // push off, already sent, or unknown
  const n = claimed as NotificationRow;

  const finish = async (status: string, extra: Record<string, unknown> = {}) => {
    await supabase
      .from("notifications")
      .update({ push_status: status, push_sent_at: new Date().toISOString() })
      .eq("id", n.id);
    return json({ status, ...extra });
  };

  const { data: devices, error } = await supabase
    .from("device_tokens")
    .select("token")
    .eq("user_id", n.user_id);
  if (error) {
    await finish("failed");
    return json({ error: error.message }, 500);
  }
  if (!devices || devices.length === 0) return finish("no_devices");

  let accessToken: string;
  try {
    accessToken = await getAccessToken(sa);
  } catch (e) {
    console.error(`FCM auth failed: ${(e as Error).message}`);
    return finish("failed");
  }
  const route = typeof n.data?.route === "string" ? n.data.route : "/notifications";

  let sent = 0;
  let failed = 0;
  const stale: string[] = [];

  await Promise.all(devices.map(async ({ token }) => {
    const res = await fetch(
      `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${accessToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          message: {
            token,
            notification: { title: n.title, body: n.message },
            // FCM data values must be strings
            data: { route, type: n.type, notification_id: n.id },
            android: {
              priority: "high",
              // Same tag = the phone replaces instead of stacking a duplicate
              notification: {
                channel_id: CHANNELS[n.type] ?? "update_channel",
                tag: n.id,
                icon: "ic_notification",
                color: "#E86F4D",
              },
            },
            apns: {
              headers: { "apns-collapse-id": n.id.slice(0, 64) },
              payload: { aps: { sound: "default" } },
            },
          },
        }),
      },
    );

    if (res.ok) {
      sent++;
      return;
    }
    const body = await res.text();
    // Token no longer valid (app uninstalled, token rotated, ...)
    if (
      res.status === 404 || body.includes("UNREGISTERED") ||
      (res.status === 400 && body.includes("registration token"))
    ) {
      stale.push(token);
    } else {
      failed++;
      console.error(`FCM send failed (${res.status}): ${body.slice(0, 300)}`);
    }
  }));

  if (stale.length > 0) {
    await supabase.from("device_tokens").delete().in("token", stale);
  }

  const status = sent === 0
    ? (failed === 0 ? "no_devices" : "failed")
    : (failed > 0 ? "partial" : "sent");
  return finish(status, { sent, failed, removed: stale.length });
});
