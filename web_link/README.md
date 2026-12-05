# Clickable invitation links (App Links / Universal Links)

Not active yet: ElliMate has no domain. Until one is set up, invitations
share the **code only** (plus Copy / Share in the app). Firebase Dynamic
Links is discontinued and is not used.

## When you have a domain (e.g. `ellimate.app`)

1. Host these files on it over HTTPS (no redirects):
   - `/.well-known/assetlinks.json` (Android; already holds the release
     signing certificate SHA-256 and package `com.ellimate.ellimate`.
     If you publish on Google Play with Play App Signing, add the
     **app signing key** SHA-256 from Play Console → App integrity too.)
   - `/.well-known/apple-app-site-association` (iOS; replace `TEAMID`
     with your Apple Team ID, serve as `application/json`).
   - `/join/index.html` (landing page for people without the app).
2. In `android/app/src/main/AndroidManifest.xml`, uncomment the
   `autoVerify` intent filter and set `android:host` to the domain.
3. iOS: add the Associated Domains capability `applinks:YOUR_DOMAIN`.
4. Build with `--dart-define=INVITE_LINK_HOST=YOUR_DOMAIN`. Invitations
   then contain `https://YOUR_DOMAIN/join?code=…`.
5. Check: `adb shell pm get-app-links com.ellimate.ellimate` shows
   `verified` for the domain.

The app always shows the apartment name and asks for confirmation before
joining; the code is validated by the server (`preview_invite`, then `join_apartment_by_code`).
