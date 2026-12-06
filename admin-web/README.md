# ElliMate platform admin dashboard

A web dashboard for **ElliMate platform administrators (Super Admins)**. It is
separate from apartment admins. Being the Main Admin or an Administrator of an
apartment gives **no** access to this dashboard.

It shows platform-wide figures, every registered account (each person once),
apartments and their members, an activity feed, the admin audit log, and
support details. A Super Admin can suspend or reactivate an account, with a
reason. Nothing can be deleted from here.

It never shows chats, voice notes, expenses, files or other private apartment
content.

## Security model (read this first)

* **All authorization happens in the database.** The browser holds only the
  public (publishable) Supabase key. Every screen calls a `SECURITY DEFINER`
  function (`admin_*`, migration `017_platform_admin.sql`). Each of these
  starts with `app_security.require_platform_admin()`, which checks the caller's
  user id against `platform.admins` and raises `forbidden` otherwise. Hiding
  pages in the UI is only cosmetic.
* `platform.admins`, `platform.account_status` and `platform.audit_log` live in
  a schema that the API does not expose and that has no grants. No API key, not
  even the service-role key, can read or change them directly.
* **There is no way to become a Super Admin from the app or the API.**
  `platform.grant_super_admin` can only be run by the database owner, from the
  Supabase SQL editor.
* **Suspension** is enforced server-side, immediately, in four layers:
  1. The account is banned in Supabase Auth, so new sign-ins fail.
  2. Its sessions and refresh tokens are deleted, and its push tokens are
     removed.
  3. A PostgREST pre-request check (`app_security.reject_suspended_request`)
     rejects every API call that still carries a valid access token.
  4. A restrictive RLS policy on every table and on storage blocks reads and
     writes, even through Realtime.

  The user's roommates and apartment are untouched. Reactivation reverses
  layers 1, 3 and 4. The user then signs in again.
* Every suspension and reactivation, and every grant or revoke of Super Admin,
  is written to `platform.audit_log`. That log is append-only: triggers reject
  updates and deletes.
* A Super Admin cannot suspend themselves or another Super Admin. A suspended
  Super Admin loses dashboard access.
* The login session is kept in `sessionStorage`. Closing the tab signs you out.

## Create your first Super Admin

1. Make sure you have a normal ElliMate account, registered in the app.
2. Open the Supabase dashboard, go to **SQL Editor**, and run:

   ```sql
   select platform.grant_super_admin('you@example.com', 'Platform owner');
   ```

   Use your own email. If no account has that email, it fails with "No
   ElliMate account with that email".
3. Open the dashboard and sign in with that account's email and password.

To remove a Super Admin:

```sql
select platform.revoke_super_admin('someone@example.com');
```

To list them:

```sql
select a.user_id, u.email, a.granted_at, a.note
from platform.admins a join auth.users u on u.id = a.user_id;
```

## Develop

Requires Node 22.6 or newer.

```sh
npm install
npm run config   # writes .env.local from ../.env.json (URL + publishable key only)
npm run dev      # http://localhost:8097
npm test         # unit tests
npm run build    # type-check + production build into dist/
```

`npm run config` refuses secret keys (`sb_secret_…` or a service-role JWT). `.env.local` is git-ignored.

## Deploy (Firebase Hosting, separate site)

This deploys to its **own** Hosting site, `ellimate-admin`, in the existing
Firebase project `ellimate-46262`. It does not touch any other site or the
Flutter app. `firebase.json` here applies only to the `admin` target.

One-time setup (you run these; they need your Google login):

```sh
npm install -g firebase-tools
firebase login
firebase hosting:sites:create ellimate-admin --project ellimate-46262
```

If the name `ellimate-admin` is taken, pick another name. Then update the
`targets` entry in `.firebaserc` to match.

Every deploy:

```sh
cd admin-web
npm run build
firebase deploy --only hosting:admin
```

The dashboard is then at `https://ellimate-admin.web.app`.

The site sends a strict CSP, `X-Frame-Options: DENY`, `noindex`, and
`no-referrer`. If the Supabase project ever changes, update the host in both
`index.html` and `firebase.json`.

## Emergency rollback of the suspension API check

If the PostgREST pre-request check ever causes problems, run this in the SQL
editor:

```sql
alter role authenticator reset pgrst.db_pre_request;
notify pgrst, 'reload config';
```

Suspended accounts then remain blocked by the Auth ban and by RLS.

## Support requests

Migration `018_support_requests.sql` adds this feature.

**In the app:** members open Help & Support → **Send a request in the app**. They
choose a topic, write a subject and a message, and can follow each request's
status.
* The server records the member's apartment itself; it doesn't trust the app
  for this.
* Each member can send at most 5 requests an hour and 20 a day.
* Roommates can't see each other's requests.

**On the dashboard:** the Support page lists the requests, newest open ones
first, with a status filter and search.
* **Reply by email** opens a reply addressed to the member.
* **Update status** sets Open, In progress or Closed, with an internal note that
  members never see.
* Every change is written to the audit log; the note text is not copied there.

Requests are stored in `platform.support_requests`, which the API cannot reach
directly. Email to support.ellimate@gmail.com still works. Suspended accounts
can only use email.

## Visual test harness

`tests/harness/` builds the real UI against fictional fixture data, for
screenshots. To build it, run
`npx vite build --config tests/harness/vite.harness.config.ts`. The output goes
to `dist-harness/` and is never deployed.
