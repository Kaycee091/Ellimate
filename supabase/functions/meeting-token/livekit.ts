// LiveKit access tokens (HS256 JWTs) without extra dependencies.
// Format: https://docs.livekit.io/home/get-started/authentication/
// Pure module (Web Crypto only) so it runs in Deno and in Node tests.

export interface VideoGrant {
  room?: string;
  roomJoin?: boolean;
  roomCreate?: boolean;
  roomAdmin?: boolean;
  roomList?: boolean;
  canPublish?: boolean;
  canSubscribe?: boolean;
  canPublishData?: boolean;
  canPublishSources?: string[];
  canUpdateOwnMetadata?: boolean;
}

export interface TokenOptions {
  apiKey: string;
  apiSecret: string;
  grant: VideoGrant;
  identity?: string;
  name?: string;
  metadata?: string;
  /** Lifetime in seconds (LiveKit checks it when connecting). */
  ttlSeconds: number;
  /** Seconds since the epoch; defaults to now. */
  now?: number;
}

export function base64Url(input: Uint8Array | string): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function hmacSha256(secret: string, data: string): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data)));
}

export async function createAccessToken(o: TokenOptions): Promise<string> {
  if (!o.apiKey || !o.apiSecret) throw new Error("LiveKit API key/secret missing");
  if (!(o.ttlSeconds > 0 && o.ttlSeconds <= 3600)) throw new Error("ttl must be 1..3600 s");
  const now = o.now ?? Math.floor(Date.now() / 1000);
  const claims: Record<string, unknown> = {
    iss: o.apiKey,
    nbf: now - 10,
    iat: now,
    exp: now + o.ttlSeconds,
    video: o.grant,
  };
  if (o.identity) {
    claims.sub = o.identity;
    claims.jti = o.identity;
  }
  if (o.name) claims.name = o.name;
  if (o.metadata) claims.metadata = o.metadata;

  const unsigned = `${base64Url(JSON.stringify({ alg: "HS256", typ: "JWT" }))}.${
    base64Url(JSON.stringify(claims))
  }`;
  return `${unsigned}.${base64Url(await hmacSha256(o.apiSecret, unsigned))}`;
}

/** What a member may do in a meeting room. Voice meetings never publish video. */
export function participantGrant(room: string, kind: string): VideoGrant {
  return {
    room,
    roomJoin: true,
    canSubscribe: true,
    canPublish: true,
    canPublishData: true,
    canPublishSources: kind === "video" ? ["camera", "microphone"] : ["microphone"],
    canUpdateOwnMetadata: false,
  };
}

/** wss://host → https://host for the server API. */
export function httpUrl(livekitUrl: string): string {
  return livekitUrl.replace(/^ws(s?):\/\//, "http$1://").replace(/\/+$/, "");
}
