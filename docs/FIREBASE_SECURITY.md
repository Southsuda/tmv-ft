# Firebase RTDB: what is open today, and the rules that close it

Written at the end of the TV port, deliberately **not applied**. Everything below was measured, not inferred.

## What is open right now (verified 2026-10-26)

```
GET  /.json?shallow=true   -> {"latest_ng":true,"watchlists":true,"continue_watching":true,
                               "dl_link":true,"latest":true,"profiles":true}
PUT  /__tvprobe.json       -> HTTP 200, read back, DELETEd
```

No auth header on either request. So the database backing the sync layer and the TV pairing flow is
**world-readable and world-writable**: anyone with the project URL can read every profile, watchlist and
progress record, rewrite them, or mine a pairing code and redirect a television onto their own account.

This is not introduced by the port. The port *depends* on it: `PairingService` writes `pairing/{CODE}` from an
anonymous/absent session and `SyncService` writes `profiles/{ownerId}/...` where `ownerId` is `admin` for every
anonymous user (`ownerIdForUser`). Both would stop working under strict per-user rules, which is why the fix is
two steps rather than one.

## Step 1 — rules (`docs/firebase_rules_proposal.json`)

Deploy with:

```bash
firebase deploy --only database --project tutv-15fa9
```

What the file does:

| Path | Rule | Why |
| --- | --- | --- |
| root | read/write **false** | the default flips from "open" to "closed"; everything below is explicit |
| `pairing/{CODE}` | read while the node is younger than **5 minutes** | the six characters *are* the capability; a 300 s TTL bounds how long a guessed code is worth anything |
| `pairing/{CODE}` write | create **or** one-shot approval | create: `!data.exists()` plus `createdAt`/`device`; approve: only from `auth != null`, only while `ownerId` is still absent, only inside the window; delete allowed so the TV can spend the node |
| `pairing/**` other keys | rejected | stops the node being used as free storage |
| `profiles|watchlists|continue_watching/{uid}` | `auth != null && auth.uid == $uid` | a session may only touch its own bucket |
| `latest`, `latest_ng`, `dl_link` | read-only, public | they are not written by this app; kept as-is so nothing else breaks |

## Step 2 — the app change this requires (not done)

Step 1 breaks sync and pairing **as the app is written today**, for one reason:

```dart
// lib/core/auth_service.dart — ownerIdForUser
anonymous  -> 'admin'      // every anonymous session shares one bucket
real user  -> auth.uid
```

Under the rules above, an anonymous TV writes `profiles/admin/...` while `auth.uid` is some other value, so
`auth.uid == $uid` fails. The order of work is therefore:

1. Make `ownerId` always the real `auth.uid`, including for anonymous sessions (anonymous uids are stable per
   install, so per-device isolation is fine and arguably better than one shared `admin` bucket).
2. Migrate existing data: read `profiles/admin`, `watchlists/admin`, `continue_watching/admin` and write it under
   the new uid for each user who signs in once (`--dart-define=MIGRATE_ADMIN_BUCKET=true` plus a one-shot key).
3. Keep the `admin` alias working for a transition window, then remove it.
4. **Then** deploy the rules.

The port's pairing flow survives step 1 untouched: the TV still polls `pairing/{code}/ownerId`, and the phone
still writes it — only the *value* changes from a shared `admin` to the approver's real uid.

## Residual risk even after both steps

* A pairing code is 6 characters from a 32-symbol alphabet (~10^9), readable by anyone who guesses it inside the
  5-minute window. If that is not acceptable, add a server-side approval (Cloud Function on write) or lengthen
  the code; do not "fix" it by hiding the read, because the TV has no credential to authenticate the read with.
* `latest`, `latest_ng`, `dl_link` stay world-readable. They are not part of this app's data model and should be
  reviewed separately before anything else is made private.

## What I did not do

I did not deploy, and I did not change `ownerIdForUser`. Both are one-way doors on live user data: deploying the
rules first breaks sync for every existing user, and changing `ownerId` without the migration orphans their
watchlists. The files here are the reviewed plan, not a half-applied change.

The rules file is also **not yet validated by Firebase itself** — it parses as JSON and follows the documented
RTDB rule language, but it has not been through `firebase emulators:start --only database` or the CLI's
validator, and it was written without the ability to run either against this project. Validate against the
emulator and test the four cases (create, approve, expired read, cross-uid read) before deploying.
