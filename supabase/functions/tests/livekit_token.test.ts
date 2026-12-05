// Run with:  node --test supabase/functions/tests/livekit_token.test.ts
// (Node 22.18+ runs TypeScript directly.) Checks the LiveKit tokens the
// meeting-token function issues: signature, lifetime, identity, grants.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { createAccessToken, httpUrl, participantGrant } from "../meeting-token/livekit.ts";

const decode = (part: string) => JSON.parse(Buffer.from(part, "base64url").toString("utf8"));

test("token is a valid HS256 JWT signed with the API secret", async () => {
  const token = await createAccessToken({
    apiKey: "APIkey123", apiSecret: "s3cret-value", identity: "user-1", name: "Ada",
    grant: participantGrant("ellimate-m1", "video"), ttlSeconds: 600, now: 1_000_000,
  });
  const [h, p, sig] = token.split(".");
  assert.deepEqual(decode(h), { alg: "HS256", typ: "JWT" });
  const expected = createHmac("sha256", "s3cret-value").update(`${h}.${p}`).digest("base64url");
  assert.equal(sig, expected);
  const wrong = createHmac("sha256", "other-secret").update(`${h}.${p}`).digest("base64url");
  assert.notEqual(sig, wrong);
});

test("claims: issuer, identity, short lifetime, one room only", async () => {
  const token = await createAccessToken({
    apiKey: "APIkey123", apiSecret: "x", identity: "user-1", name: "Ada",
    metadata: JSON.stringify({ is_host: true }),
    grant: participantGrant("ellimate-m1", "video"), ttlSeconds: 600, now: 1_000_000,
  });
  const c = decode(token.split(".")[1]);
  assert.equal(c.iss, "APIkey123");
  assert.equal(c.sub, "user-1");
  assert.equal(c.name, "Ada");
  assert.equal(c.exp - c.iat, 600);
  assert.ok(c.nbf <= c.iat);
  assert.equal(c.video.room, "ellimate-m1");
  assert.equal(c.video.roomJoin, true);
  assert.equal(c.video.roomAdmin, undefined);
  assert.equal(c.video.roomCreate, undefined);
  assert.deepEqual(c.video.canPublishSources, ["camera", "microphone"]);
});

test("voice meetings cannot publish video", () => {
  assert.deepEqual(participantGrant("r", "voice").canPublishSources, ["microphone"]);
  assert.deepEqual(participantGrant("r", "anything-else").canPublishSources, ["microphone"]);
});

test("the secret never appears in the token", async () => {
  const secret = "VERY-SECRET-VALUE-1234567890";
  const token = await createAccessToken({
    apiKey: "k", apiSecret: secret, identity: "u", grant: participantGrant("r", "voice"), ttlSeconds: 60,
  });
  assert.equal(token.includes(secret), false);
  assert.equal(Buffer.from(token.split(".")[1], "base64url").toString().includes(secret), false);
});

test("refuses missing keys and long lifetimes", async () => {
  const grant = participantGrant("r", "voice");
  await assert.rejects(createAccessToken({ apiKey: "", apiSecret: "s", grant, ttlSeconds: 60 }));
  await assert.rejects(createAccessToken({ apiKey: "k", apiSecret: "", grant, ttlSeconds: 60 }));
  await assert.rejects(createAccessToken({ apiKey: "k", apiSecret: "s", grant, ttlSeconds: 86400 }));
  await assert.rejects(createAccessToken({ apiKey: "k", apiSecret: "s", grant, ttlSeconds: 0 }));
});

test("server API url from the websocket url", () => {
  assert.equal(httpUrl("wss://x.livekit.cloud"), "https://x.livekit.cloud");
  assert.equal(httpUrl("ws://localhost:7880/"), "http://localhost:7880");
});
