// ElliMate — cleanup-voice-notes Edge Function
//
// Deletes voice-note recordings that no chat message uses any more
// (messages deleted for everyone, or a send that failed after uploading),
// once they are at least a day old. Existing messages are never touched:
// the list comes from public.voice_note_orphans() (migration 011).
//
//   POST  with header  x-cleanup-secret: <CLEANUP_SECRET>
//
// Secrets: CLEANUP_SECRET. Deploy: supabase functions deploy cleanup-voice-notes --no-verify-jwt
// Schedule it daily (Dashboard → Edge Functions → cleanup-voice-notes →
// Schedules, or any cron service), sending the header above.

import { createClient } from "jsr:@supabase/supabase-js@2";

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
  const secret = Deno.env.get("CLEANUP_SECRET") ?? "";
  if (!secret || !sameSecret(req.headers.get("x-cleanup-secret") ?? "", secret)) {
    return json({ error: "unauthorized" }, 401);
  }

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false } },
  );

  const { data, error } = await admin.rpc("voice_note_orphans", {
    p_min_age_hours: 24,
    p_limit: 500,
  });
  if (error) return json({ error: error.message }, 500);
  const paths = (data as string[] | null ?? []).filter((p) => typeof p === "string" && p.length > 0);
  if (paths.length === 0) return json({ removed: 0 });

  let removed = 0;
  for (let i = 0; i < paths.length; i += 100) {
    const batch = paths.slice(i, i + 100);
    const { error: rmError } = await admin.storage.from("voice-notes").remove(batch);
    if (rmError) {
      console.error(`cleanup-voice-notes: ${rmError.message}`);
      break;
    }
    removed += batch.length;
  }
  return json({ removed });
});
