// node --test --experimental-strip-types supabase/functions/tests/
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  buildFcmMessage,
  isMeetingStart,
  MEETING_START_CHANNEL,
  MEETING_START_SOUND,
} from "../send-push/fcm_message.ts";

const base = {
  id: "11111111-2222-3333-4444-555555555555",
  type: "meeting",
  title: "Ada started the meeting",
  message: "House chat is live. Tap to join.",
};

test("a meeting start rings on the dedicated channel", () => {
  const n = {
    ...base,
    data: {
      route: "/meetings/m1",
      meeting_id: "m1",
      apartment_id: "a1",
      event: "meeting_started",
      meeting_title: "House chat",
    },
  };
  assert.equal(isMeetingStart(n), true);
  const m = buildFcmMessage(n, "tok");
  assert.equal(m.android.notification.channel_id, MEETING_START_CHANNEL);
  assert.equal((m.android.notification as Record<string, unknown>).sound, MEETING_START_SOUND);
  assert.equal(m.android.notification.tag, n.id);
  assert.deepEqual(m.data, {
    route: "/meetings/m1",
    type: "meeting",
    notification_id: n.id,
    event: "meeting_started",
    meeting_id: "m1",
  });
  assert.equal(m.notification.title, "Ada started the meeting");
  // Never bypasses silent mode / Focus (no critical alerts).
  assert.equal(m.apns.payload.aps.sound, "default");
  assert.notEqual((m.apns.payload.aps as Record<string, unknown>)["interruption-level"], "critical");
});

test("other meeting notifications keep the normal meetings channel", () => {
  for (const title of ["Meeting scheduled: x", "Meeting soon: x", "Meeting cancelled: x"]) {
    const n = { ...base, title, data: { route: "/meetings/m1", meeting_id: "m1" } };
    assert.equal(isMeetingStart(n), false);
    const m = buildFcmMessage(n, "tok");
    assert.equal(m.android.notification.channel_id, "meetings_channel");
    assert.equal((m.android.notification as Record<string, unknown>).sound, undefined);
    assert.equal(m.data.event, undefined);
  }
});

test("the event marker only counts on meeting notifications", () => {
  const n = { ...base, type: "chat", data: { event: "meeting_started" } };
  assert.equal(isMeetingStart(n), false);
  assert.equal(buildFcmMessage(n, "t").android.notification.channel_id, "chat_channel");
});

test("all data values are strings and route has a fallback", () => {
  const m = buildFcmMessage({ ...base, type: "weird", data: null }, "t");
  assert.equal(m.data.route, "/notifications");
  assert.equal(m.android.notification.channel_id, "update_channel");
  for (const v of Object.values(m.data)) assert.equal(typeof v, "string");
});
