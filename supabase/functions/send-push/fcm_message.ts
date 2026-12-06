// Builds the FCM HTTP v1 message for one notification and one device.
// Pure (no Deno/Node APIs) so it can be unit-tested
// (supabase/functions/tests/fcm_message.test.ts).

export interface PushNotification {
  id: string;
  type: string;
  title: string;
  message: string;
  data: Record<string, unknown> | null;
}

// Must match the channels the app creates
// (lib/core/constants/app_constants.dart, NotificationService).
export const CHANNELS: Record<string, string> = {
  chat: "chat_channel",
  laundry: "laundry_channel",
  chore: "chores_channel",
  expense: "expenses_channel",
  poll: "polls_channel",
  meeting: "meetings_channel",
  system: "membership_channel",
};

/// The ringing channel for "a meeting you can join has started"
/// (migration 015 marks those notifications with event=meeting_started).
export const MEETING_START_CHANNEL = "meeting_start_channel";
/// android/app/src/main/res/raw/meeting_ring.wav (name without extension).
export const MEETING_START_SOUND = "meeting_ring";

export function isMeetingStart(n: PushNotification): boolean {
  return n.type === "meeting" && n.data?.event === "meeting_started";
}

export function buildFcmMessage(n: PushNotification, token: string) {
  const route = typeof n.data?.route === "string" ? n.data.route : "/notifications";
  const start = isMeetingStart(n);
  // FCM data values must be strings.
  const data: Record<string, string> = { route, type: n.type, notification_id: n.id };
  if (start) {
    data.event = "meeting_started";
    if (typeof n.data?.meeting_id === "string") data.meeting_id = n.data.meeting_id;
  }
  return {
    token,
    notification: { title: n.title, body: n.message },
    data,
    android: {
      priority: "high",
      notification: {
        channel_id: start ? MEETING_START_CHANNEL : (CHANNELS[n.type] ?? "update_channel"),
        // Same tag = the phone replaces instead of stacking a duplicate.
        tag: n.id,
        icon: "ic_notification",
        color: "#E86F4D",
        // Used on phones where the channel does not exist yet; the
        // channel's own sound wins once the app has created it.
        ...(start
          ? { sound: MEETING_START_SOUND, notification_priority: "PRIORITY_MAX", visibility: "PUBLIC" }
          : {}),
      },
    },
    apns: {
      headers: {
        "apns-collapse-id": n.id.slice(0, 64),
        ...(start ? { "apns-priority": "10" } : {}),
      },
      // iOS plays its standard alert sound (a custom tone needs a sound
      // file in the iOS app bundle). Silent mode and Focus still apply.
      payload: { aps: { sound: "default", ...(start ? { "interruption-level": "active" } : {}) } },
    },
  };
}
