# ElliMate

> **Live together. Communicate better.**

ElliMate is a Flutter mobile application for apartment and roommate management. It helps people living together manage laundry schedules, apartment communication, announcements, notifications, and more.

---

## 📱 Features

- **Authentication** — Register, login, forgot password via Supabase Auth
- **Apartment Management** — Create or join an apartment with an invitation code or link; admins can share, regenerate or revoke the code
- **Administrators** — A main admin plus any number of admins; role changes and an activity history
- **Real-time Chat** — Group chat with attachments (open with any installed app), replies, edit, delete for me / for everyone, and read receipts (✓ sent, ✓✓ delivered, blue ✓✓ read) that members can turn off
- **Chores** — Assigned chores at the top of Home with a one-tap Done button
- **Voice Notes** — Record in chat (tap, or hold with slide-to-lock / slide-to-cancel), preview before sending, waveform playback that keeps playing while you move around the app; stored privately and played through short-lived links
- **Meetings** — Instant or scheduled group voice/video meetings (LiveKit) for all roommates or invited members, with live / upcoming / past lists, mute, camera, speaker and host "End for everyone"; nothing is recorded
- **Shared Expenses** — Bill splitting in any ISO 4217 currency; every member sees who has paid
- **Polls** — Admin polls with categories, anonymous voting, expiry and result visibility rules
- **App Lock** — Optional 6-digit PIN plus fingerprint / face unlock (checked only on the phone)
- **Laundry Scheduling** — Book and cancel time slots with race-condition-safe conflict prevention and reminders
- **Apartment Updates** — Admin-posted announcements with categories
- **Roommates** — View all apartment members
- **Profile** — Edit name and avatar (stored in Supabase Storage)
- **Notification Preferences** — Master switch plus per-category toggles
- **Notifications** — Created by the database for chat, updates, bookings, reminders and roommate changes; live in-app bell + on-device alerts, and push via Firebase Cloud Messaging when the app is closed
- **Offline Handling** — Friendly messages when connectivity is lost

---

## 🛠 Technology Stack

| Layer | Technology |
|---|---|
| Mobile Framework | Flutter / Dart |
| Backend / Database | Supabase (PostgreSQL) |
| Auth | Supabase Auth |
| Realtime | Supabase Realtime |
| File Storage | Supabase Storage |
| Push Notifications | Firebase Cloud Messaging |
| Local Notifications | flutter_local_notifications |
| State Management | Riverpod |
| Navigation | go_router |

---

## ⚙️ Prerequisites

- [Flutter SDK](https://docs.flutter.dev/get-started/install) (stable, ≥ 3.22)
- [Android Studio](https://developer.android.com/studio) + Android SDK
- [Supabase account](https://supabase.com)
- [Firebase project](https://console.firebase.google.com) (for push notifications)
- Java 17+ (for Android build)

---

## 🚀 Setup

### 1. Clone the repository

```bash
git clone <your-repo-url>
cd ellimate
```

### 2. Install Flutter dependencies

```bash
flutter pub get
```

### 3. Configure Supabase

1. Create a new project at [supabase.com](https://supabase.com).
2. **Enable `pg_cron`**: Dashboard → Database → Extensions → search `pg_cron` → enable.
   (Needed for laundry reminders and automatic booking status. Without it everything else still works.)
3. In the Supabase SQL editor, run these files **in order** (each is safe to re-run):
   ```
   supabase/migrations/001_initial_schema.sql        # tables, RLS, core RPCs
   supabase/migrations/002_storage_setup.sql         # profile-images bucket + policies
   supabase/migrations/003_notifications_and_membership.sql
   supabase/migrations/004_chores_chat_edit_profiles.sql
   supabase/migrations/005_phase_a_extensions.sql
   supabase/migrations/006_final_improvements.sql
   supabase/migrations/007_fixes.sql
   supabase/migrations/008_shared_expenses.sql
   supabase/migrations/009_final_release.sql
   supabase/migrations/010_notification_delivery.sql
   supabase/migrations/011_voice_notes_and_meetings.sql
   supabase/migrations/012_member_permissions.sql
   ```
   Do **not** run `008_invite_code_management.sql` separately: 009 already
   contains everything in it.
   Migration 003 adds: notifications created automatically by the database
   (chat, updates, booking confirmations, new roommates, laundry reminders),
   leave apartment / remove roommate, one-apartment-per-user, timezone-aware
   bookings, and realtime for notifications, laundry and updates.
   Migration 004 adds: apartment chores (admin-managed, daily/weekly/monthly
   repeats without duplicates), editing and deleting your own chat messages,
   and admin-only roommate profiles (with an optional phone number that only
   admins can see).
   Migration 005 adds: several assignees per chore, extra and custom chore
   categories, "every N days/weeks/months" repeats, chore completion
   history, chat replies and read tracking (unread badge), and roommate
   profiles with phone/bio visibility settings.
   Migration 006 adds: chat attachments (documents, video, audio, any file),
   admin deletion of members' chat messages, and laundry-cancellation notices.
   Migration 007 fixes 006: removes a duplicate roommate-profile function
   (profiles failed to open), accepts every file type up to 25 MB, keeps
   attachments private to the apartment, and removes deleted messages'
   notifications.
   Migration 008 adds: shared expenses and bill splitting (equal, custom
   amounts or percentages; NGN by default, exact decimal amounts), receipts,
   member payment confirmations that only count once an admin verifies them,
   and expense notifications. No money is moved by the app.
   Migration 009 adds: a main admin and several admins, invitation code
   management (regenerate / revoke / member sharing), new members only seeing
   content from after they joined, chat "delete for me", attachment removal
   and read receipts, polls and voting (expiry needs `pg_cron`),
   notification master switch and poll / membership categories, and
   expenses visible to every member in any ISO 4217 currency.
   Migration 010 adds: every notification kept in the in-app list (the
   preferences now only decide whether the phone gets a push), no
   notifications about your own actions, poll reminders two hours before
   closing, and push delivery status per notification (`push_status`).
   Apply 010 **before** deploying the updated `send-push` function.
   Migration 011 adds: voice notes (private `voice-notes` bucket, length /
   type / size checks, one message per recording, an orphan list for the
   cleanup function) and apartment meetings (meetings, invitees and
   attendance history; changes only through database functions; members see
   only meetings they may join; `meetings` notification preference;
   reminders 10 minutes before and automatic closing via `pg_cron`).
   Existing messages and attachments are not changed.
   Migration 012 adds: **Member permissions** (Apartment settings) — admins
   decide whether regular members may manage roles (main admin only),
   create polls, shared expenses, chores and updates, and start calls. The
   database enforces every rule; defaults keep the previous behaviour. It
   runs as one transaction and stops without changing anything if a
   function it patches is not what it expects.
4. (Optional) Verify: run the files in `supabase/tests/` in the SQL editor —
   each prints `PASS` lines and rolls back everything it creates.
5. Copy your **anon/publishable key** from Supabase Dashboard → Settings → API.

### 3b. Configure email (signup & password-reset codes)

The app verifies email with a **6-digit code** (not a link) for both signup and
password reset.

1. Dashboard → Authentication → Sign In / Providers → **Email**: enable
   **Confirm email**, and set **Email OTP length** to **6**.
2. Dashboard → Authentication → **Emails → Templates**:
   - *Confirm signup* → paste `supabase/templates/confirm_signup.html`
   - *Reset password* → paste `supabase/templates/reset_password.html`

   Both use `{{ .Token }}`, which is the 6-digit code the user types in the app.
3. Dashboard → Authentication → Emails → **SMTP Settings**: enable custom SMTP.
   Supabase's built-in sender only delivers to your own team's addresses and
   is limited to a few emails per hour. For Brevo:
   | Field | Value |
   |---|---|
   | Host | `smtp-relay.brevo.com` |
   | Port | `587` |
   | Username | your Brevo SMTP login |
   | Password | your Brevo SMTP key |
   | Sender email | an address on a domain verified in Brevo |
4. Dashboard → Authentication → **Rate Limits**: raise *emails sent per hour*
   after enabling custom SMTP.

### 4. Set environment variables

The project URL is pre-configured to `https://zkrhigrtyyxfqkpqblfh.supabase.co`.

Add your Supabase anon/publishable key to `.env.json`:

```json
{
  "SUPABASE_URL": "https://zkrhigrtyyxfqkpqblfh.supabase.co",
  "SUPABASE_ANON_KEY": "your-anon-or-publishable-key"
}
```

Or pass it via `--dart-define`:

```bash
flutter run --dart-define=SUPABASE_ANON_KEY=your-anon-or-publishable-key
```

### 5. Push notifications (optional)

How notifications work:

- The **database creates them** (migration 003) — no client can forge one.
- **While the app is open**, they arrive instantly over Supabase Realtime and
  are shown on the phone and in the in-app bell on Home. This works with no
  extra setup.
- **When the app is closed**, they are delivered as push notifications via
  Firebase Cloud Messaging. This needs the steps below.

**App side**

1. Create a Firebase project at [console.firebase.google.com](https://console.firebase.google.com).
2. Add an Android app with package name `com.ellimate.ellimate`.
3. Download `google-services.json` and place it at `android/app/google-services.json`.
   The Gradle build applies the Google Services plugin automatically when this
   file exists. The app then registers each device in the `device_tokens` table.
4. iOS (needs a Mac, Xcode and an Apple Developer account): add an iOS app with
   bundle id `com.ellimate.ellimate`, put `GoogleService-Info.plist` in
   `ios/Runner/` (add it to the Runner target in Xcode), enable the **Push
   Notifications** capability, and upload an APNs key in Firebase → Project
   settings → Cloud Messaging.

**Server side** (requires the [Supabase CLI](https://supabase.com/docs/guides/cli))

1. Firebase console → Project settings → Service accounts → **Generate new private key** (downloads a JSON file).
2. Set the secrets and deploy the function:
   ```bash
   supabase link --project-ref zkrhigrtyyxfqkpqblfh
   supabase secrets set FCM_SERVICE_ACCOUNT="$(cat path/to/service-account.json)"
   supabase secrets set PUSH_WEBHOOK_SECRET=some-long-random-string
   supabase functions deploy send-push --no-verify-jwt
   ```
3. Dashboard → Database → **Webhooks** → Create:
   - Table `notifications`, event **Insert**
   - Type **Supabase Edge Functions**, function `send-push`, method POST
   - HTTP header `x-webhook-secret` = the same random string
   The function refuses every request if `PUSH_WEBHOOK_SECRET` is not set.
4. Verify: after a roommate posts something, `select push_status, count(*)
   from notifications where created_at > now() - interval '1 hour' group by 1;`
   should show `sent` (or `no_devices` / `off`). `pending` rows that never
   change mean the webhook is not calling the function.

> ⚠️ Do NOT commit `google-services.json` or the service-account JSON.

### 5b. Live meetings (LiveKit) and voice-note cleanup

Meetings need a LiveKit server. Without one the Meetings page still lists,
schedules and ends meetings, but joining shows "Live calls are not set up yet".

1. Create a project at [LiveKit Cloud](https://cloud.livekit.io) (or run your
   own LiveKit server) and create an API key.
2. Store the credentials as Edge Function secrets — **never** in the app:
   ```bash
   supabase secrets set LIVEKIT_URL=wss://your-project.livekit.cloud
   supabase secrets set LIVEKIT_API_KEY=...
   supabase secrets set LIVEKIT_API_SECRET=...
   supabase functions deploy meeting-token          # keeps JWT verification on
   ```
   The function checks the caller's session and apartment membership (via
   migration 011) and returns a room token valid for 10 minutes.
3. Redeploy `send-push` so meeting alerts use their own Android channel:
   `supabase functions deploy send-push --no-verify-jwt`.
4. Voice notes whose message was never sent are removed by
   `cleanup-voice-notes`:
   ```bash
   supabase secrets set CLEANUP_SECRET=some-long-random-string
   supabase functions deploy cleanup-voice-notes --no-verify-jwt
   ```
   Schedule it once a day (Dashboard → Integrations → Cron → HTTP request,
   POST to the function URL with header `x-cleanup-secret`). It refuses every
   request if `CLEANUP_SECRET` is not set.

On Android an active call keeps running when the app is minimised or the
screen locks: a foreground service shows an ongoing "Call in progress"
notification (tap to return, or Leave). The camera pauses in the
background and resumes on return. On iOS the `audio` background mode keeps
the call's audio; CallKit/PushKit are not used (meetings are joined, not
rung). Both need testing on real phones.

### 6. Clickable invitation links (needs a domain)

Without a domain, invitations share the code only (Copy / Share in the app).
To make them clickable `https://` links that open the app, follow
[`web_link/README.md`](web_link/README.md) and build with
`--dart-define=INVITE_LINK_HOST=your.domain`.

---

## 🏃 Running the App

### Development mode (recommended)

```bash
flutter run --dart-define-from-file=.env.json
```

Or directly via CLI flag:

```bash
flutter run --dart-define=SUPABASE_ANON_KEY=your-anon-key
```

### Run static analysis

```bash
flutter analyze
```

### Run tests

```bash
flutter test
node --test supabase/functions/tests/livekit_token.test.ts   # token signing (Node 22.6+)
```

---

## 📦 Building for Android

### Debug APK

```bash
flutter build apk --debug \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-anon-key
```

### Release APK

Release builds are signed with your own upload keystore, never the debug key.
Create `android/key.properties` (it is git-ignored, never commit it):

```properties
storePassword=...
keyPassword=...
keyAlias=...
storeFile=C:/path/to/your-keystore.jks
```

```bash
flutter build apk --release --dart-define-from-file=.env.json
```

Without `key.properties` the release build stops with an error instead of
falling back to debug signing.

Output: `build/app/outputs/flutter-apk/app-release.apk`

---

## 🗄 Database Migrations

Schema lives in `supabase/migrations/` (001 → 012, run in order; skip
`008_invite_code_management.sql`, which 009 includes).

Run via Supabase SQL editor, or with the Supabase CLI:

```bash
supabase db push
```

---

## 🔐 Security Notes

- Row Level Security (RLS) is enabled on all tables.
- Users can only read/write data belonging to their apartment.
- Laundry slot conflicts are prevented at the database level using a `UNIQUE` constraint and a transactional RPC function.
- The Supabase service-role key is **never** used in the Flutter client.
- Secrets are passed via `--dart-define` at build time, not hard-coded.
- Role changes, invitation codes, deletions, votes and payments go through
  `SECURITY DEFINER` functions that check membership and role on the server.
- The app-lock PIN never leaves the phone: only a salted PBKDF2-HMAC-SHA256
  hash is kept in Android Keystore / iOS Keychain secure storage. Fingerprints
  and faces are checked by the operating system; the app never sees them.

---

## 🧪 Test Checklist

- [ ] Register new account → 6-digit code email arrives → verify
- [ ] Login / logout
- [ ] Forgot password → code email → set new password → log in with it
- [ ] Create apartment
- [ ] Join apartment with invite code
- [ ] Invalid invite code
- [ ] Duplicate join / joining while already in an apartment
- [ ] Send and receive chat messages in real time
- [ ] Book laundry slot → confirmation notification
- [ ] Conflict booking (two users, same slot)
- [ ] Cancel your own booking
- [ ] Laundry reminder ~15 min before a slot (needs pg_cron)
- [ ] Post apartment update (admin only) → roommates notified
- [ ] Delete an update (admin)
- [ ] View roommates; admin removes a roommate
- [ ] Leave apartment (admin hand-over; last member deletes apartment)
- [ ] Notification bell badge, open notification → correct screen
- [ ] Edit profile + upload avatar
- [ ] Toggle notification preferences (e.g. mute chat → no chat notifications)
- [ ] Delete account
- [ ] Session persistence (close & reopen app)
- [ ] Offline behavior (home shows retry, not apartment setup)

---

## 📁 Project Structure

```
lib/
  main.dart              # App entry point
  app/
    app.dart             # Root widget
    router.dart          # go_router configuration
    theme/               # Colors, typography, theme
  core/
    constants/           # App-wide constants
    errors/              # Exception classes
    services/            # Riverpod providers
    utils/               # Helper utilities
  features/
    auth/                # Auth screens, repository, providers
    apartment/           # Apartment creation/joining
    home/                # Home dashboard + shell
    laundry/             # Laundry scheduling
    chat/                # Real-time group chat
    updates/             # Apartment announcements
    roommates/           # Member list
    profile/             # Profile management
    settings/            # All settings screens
    notifications/       # Notification list
  shared/
    models/              # Data models
    widgets/             # Reusable UI components
supabase/
  migrations/            # 001 → 012 (see "Configure Supabase" above)
  tests/                 # SQL test suites (run after migrations)
  templates/             # Email templates (6-digit codes)
  functions/send-push/   # Edge Function: FCM push delivery
  functions/meeting-token/        # Edge Function: LiveKit room tokens
  functions/cleanup-voice-notes/  # Edge Function: removes unsent recordings
```

---

## 📞 Support

Contact: support.ellimate@gmail.com
