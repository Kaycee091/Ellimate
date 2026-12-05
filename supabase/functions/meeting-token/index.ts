// ElliMate — meeting-token Edge Function
//
// Issues short-lived LiveKit room tokens for apartment meetings, and closes
// a room for everyone when its host ends the meeting.
//
//   POST { "meeting_id": "<uuid>", "action": "join" | "end" }
//   Authorization: Bearer <the user's Supabase session token>
//
// join: the user is identified from their session (never from the body);
//       app_join_meeting() (service role) checks membership, invitation
//       and that the meeting is live, and records the join.
// end:  end_meeting() runs as the user (host or apartment admin only),
//       then the LiveKit room is deleted so every device disconnects.
//
// Secrets (supabase secrets set ...): LIVEKIT_URL (wss://…), LIVEKIT_API_KEY,
// LIVEKIT_API_SECRET. SUPABASE_URL, SUPABASE_ANON_KEY and
// SUPABASE_SERVICE_ROLE_KEY are provided automatically.
// Deploy WITH JWT verification:  supabase functions deploy meeting-token

import { createClient } from "jsr:@supabase/supabase-js@2";
import { createAccessToken, httpUrl, participantGrant } from "./livekit.ts";

const TOKEN_TTL_SECONDS = 600; // only used while connecting

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

function dbError(message: string): Response {
  for (const [code, status] of [
    ["meeting_not_found", 404],
    ["meeting_not_live", 409],
    ["unauthorized", 403],
    ["not_authenticated", 401],
  ] as const) {
    if (message.includes(code)) return json({ error: code }, status);
  }
  console.error(`meeting-token: ${message}`);
  return json({ error: "server_error" }, 500);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("LIVEKIT_URL") ?? "";
  const apiKey = Deno.env.get("LIVEKIT_API_KEY") ?? "";
  const apiSecret = Deno.env.get("LIVEKIT_API_SECRET") ?? "";
  if (!url || !apiKey || !apiSecret) return json({ error: "livekit_not_configured" }, 503);

  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json({ error: "not_authenticated" }, 401);

  let body: { meeting_id?: unknown; action?: unknown };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }
  const meetingId = body.meeting_id;
  const action = body.action ?? "join";
  if (typeof meetingId !== "string" || !/^[0-9a-f-]{36}$/i.test(meetingId) ||
      (action !== "join" && action !== "end")) {
    return json({ error: "invalid_request" }, 400);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const asUser = createClient(supabaseUrl, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: auth } },
    auth: { persistSession: false },
  });
  const admin = createClient(supabaseUrl, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });

  const { data: userData, error: userError } = await asUser.auth.getUser(auth.slice(7));
  const user = userData?.user;
  if (userError || !user) return json({ error: "not_authenticated" }, 401);

  if (action === "end") {
    const { error } = await asUser.rpc("end_meeting", { p_meeting_id: meetingId });
    if (error) return dbError(error.message);
    const { data: room } = await admin.rpc("app_meeting_room", { p_meeting_id: meetingId });
    if (typeof room === "string" && room) {
      const token = await createAccessToken({
        apiKey,
        apiSecret,
        grant: { room, roomCreate: true, roomAdmin: true },
        ttlSeconds: 60,
      });
      const res = await fetch(`${httpUrl(url)}/twirp/livekit.RoomService/DeleteRoom`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ room }),
      });
      // 404: nobody was connected, the room is already gone
      if (!res.ok && res.status !== 404) {
        console.error(`LiveKit DeleteRoom ${res.status}: ${(await res.text()).slice(0, 200)}`);
      }
    }
    return json({ ended: true });
  }

  const { data, error } = await admin.rpc("app_join_meeting", {
    p_user_id: user.id,
    p_meeting_id: meetingId,
  });
  if (error) return dbError(error.message);
  const info = data as { room: string; identity: string; name: string; kind: string; is_host: boolean; title: string };

  const token = await createAccessToken({
    apiKey,
    apiSecret,
    identity: info.identity,
    name: info.name,
    metadata: JSON.stringify({ is_host: info.is_host }),
    grant: participantGrant(info.room, info.kind),
    ttlSeconds: TOKEN_TTL_SECONDS,
  });
  return json({ url, token, room: info.room, kind: info.kind, is_host: info.is_host, title: info.title });
});
