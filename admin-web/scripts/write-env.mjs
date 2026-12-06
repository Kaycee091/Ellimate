// Writes admin-web/.env.local (git-ignored) from the app's ../.env.json:
// only the public project URL and the public anon key, the same values the
// mobile app ships with. Never the service-role key: the dashboard does not
// need it, and every privileged check runs in the database.
import { existsSync, readFileSync, writeFileSync } from "node:fs";

const src = new URL("../../.env.json", import.meta.url);
const out = new URL("../.env.local", import.meta.url);
if (!existsSync(src)) {
  if (existsSync(out)) process.exit(0);
  console.error("Missing ../.env.json (SUPABASE_URL, SUPABASE_ANON_KEY).");
  process.exit(1);
}
const env = JSON.parse(readFileSync(src, "utf8"));
const url = String(env.SUPABASE_URL ?? "");
const anon = String(env.SUPABASE_ANON_KEY ?? "");
if (!/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(url) || !anon) {
  console.error("SUPABASE_URL / SUPABASE_ANON_KEY missing or invalid in .env.json");
  process.exit(1);
}
// Refuse a secret / service-role key by mistake.
function isPublicKey(k) {
  if (k.startsWith("sb_publishable_")) return true;
  if (k.startsWith("sb_secret_")) return false;
  const parts = k.split(".");
  if (parts.length !== 3) return false;
  try {
    return JSON.parse(Buffer.from(parts[1], "base64url").toString()).role === "anon";
  } catch {
    return false;
  }
}
if (!isPublicKey(anon)) {
  console.error("Refusing: SUPABASE_ANON_KEY is not a public (anon / publishable) key.");
  process.exit(1);
}
writeFileSync(out, `VITE_SUPABASE_URL=${url}\nVITE_SUPABASE_ANON_KEY=${anon}\n`);
console.log("admin-web/.env.local written (public URL + anon key).");
