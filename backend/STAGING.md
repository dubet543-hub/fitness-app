# Staging deployment — controlled Motion Lab pilot (Step 19C.13)

This describes an **isolated staging environment**, separate from the
production service described in `DEPLOY.md`. Nothing here has been deployed —
this is the configuration an authorised operator would use to actually stand
one up, once approved.

## Why a separate service, not a flag on production

The existing architecture already supports this cleanly with **zero code
changes**: every environment-specific value (`MONGODB_URI`, `JWT_SECRET`,
`ADMIN_EMAIL`/`ADMIN_PASSWORD`, the two Motion Lab feature flags) is read
from the environment at startup — nothing is hardcoded to a specific
database, cluster, or deployment. A staging service is simply a **second
Render Web Service**, pointed at a **second MongoDB Atlas database**, with
its own environment variables. It never touches production's database,
secrets, or traffic.

## Step 20A update

The configuration below is now backed by concrete artifacts rather than
instructions alone:

- `backend/render.staging.yaml` — a ready-to-use Render Blueprint for the
  separate staging service described in §2, kept entirely apart from the
  real `render.yaml`. Creating a Blueprint from it is the one actual cloud
  action still pending explicit approval — nothing has been deployed by
  writing this file.
- `assets/config.staging.json.example` — a template an operator copies
  over `assets/config.json` only for a one-off staging build (§6). It is
  deliberately **not** listed in `pubspec.yaml`'s `assets:`, so its mere
  presence in the repo changes nothing about any real build.
- `ApiService.baseUrl` (new, read-only getter) + a debug-only startup log
  in `main.dart` (`✓ API base URL: …`, stripped entirely from release
  builds via `kDebugMode`) — the Flutter-side equivalent of `server.js`'s
  own `✓ Database: …` log (Step 19C.14), so a staging build's actual
  target backend can be confirmed by eye before trusting any test result
  from it.

**On secure-storage namespacing and installation identifiers** (reviewed
per Step 20A, Phase 4): staging and production already cannot share a
session or be mistaken for one another, independent of anything else —
`JWT_SECRET` is required to be a distinct, independently generated value
per environment (§2 below), so a token minted by one is simply rejected
(`401`, handled gracefully — not a crash) if ever sent to the other, even
if a stale token happens to still be sitting in secure storage. Locally
cached per-account data (`LocalLogStore`) is already scoped by the
backend's own athlete id (Step 19C.7's account-isolation work), which
holds regardless of which backend issued that id. Given that, this step
deliberately did **not** introduce Android product flavors / a separate
iOS scheme for a distinct app identifier: Flutter requires `--flavor` on
every single build/run command once any product flavor exists, which
would silently break every existing build invocation in this repo and in
any CI unless all of them were updated — a large blast radius for a
change that isn't actually load-bearing for the isolation that matters.
The practical residual risk is narrow and non-technical: an internal pilot
tester who also has the real app installed for personal use could
overwrite it by installing a staging build (same `com.solidcore.ams`
bundle id). Mitigation is operational, not code: install staging builds on
a dedicated test device, or uninstall/reinstall between sessions — not a
gap worth a build-system change.

## Step 20B update — distinct installation identifiers, implemented and verified

Step 20A deliberately did not give staging a distinct Android
`applicationId`/iOS bundle id, reasoning that Android product flavors (the
obvious mechanism) force every `flutter build`/`flutter run` invocation to
pass `--flavor`, breaking every existing build command. Step 20B found a
mechanism that avoids that cost entirely, so staging now gets its own
installation identity:

- **Android** (`android/app/build.gradle.kts`): `applicationId` is built as
  `"com.solidcore.ams$solidcoreStagingSuffix"`, where
  `solidcoreStagingSuffix` reads a Gradle project property — which Gradle
  itself exposes from an `ORG_GRADLE_PROJECT_<name>` environment variable,
  a standard Gradle mechanism, not a Flutter/product-flavor feature.
  Empty/unset resolves to `""`, so the plain `flutter build apk --debug`
  (or `flutter run`) is unaffected.
- **iOS** (`ios/Runner.xcodeproj/project.pbxproj`, Runner target only —
  RunnerTests untouched): `PRODUCT_BUNDLE_IDENTIFIER` is
  `"com.solidcore.ams$(SOLIDCORE_BUNDLE_SUFFIX)"`. Xcode resolves an
  undefined `$()` reference against the inherited process environment, so
  an unset `SOLIDCORE_BUNDLE_SUFFIX` resolves to empty and the identifier
  is unchanged.

**Both directions were verified empirically against this repo**, not
assumed from reading the config:

```
flutter build apk --debug                                        # → com.solidcore.ams        (unchanged)
ORG_GRADLE_PROJECT_solidcoreStagingSuffix=.staging flutter build apk --debug   # → com.solidcore.ams.staging

flutter build ios --debug --no-codesign                           # → com.solidcore.ams        (unchanged)
SOLIDCORE_BUNDLE_SUFFIX=.staging flutter build ios --debug --no-codesign      # → com.solidcore.ams.staging
```

One real gotcha surfaced only by actually running the staging-suffixed
Android build (never visible from reading the code): the Google Services
plugin failed the build outright (`No matching client found for package
name 'com.solidcore.ams.staging' in google-services.json`), because that
file only has a registered client for the production applicationId.
Fixed by applying `com.google.gms.google-services` conditionally — skipped
entirely when `solidcoreStagingSuffix` is non-empty. **Consequence: Google
Sign-In is unavailable on a staging-suffixed Android build.** This is
acceptable and was already the documented assumption: staging pilot
testers always have email/password or OTP sign-in regardless (§4), so no
test account depends on Google Sign-In working there. iOS's Google
client-id handling (`GOOGLE_IOS_CLIENT_ID` in `assets/config.json`) is
unaffected since it goes through `GoogleSignIn`'s own config, not a
bundle-id-matched native services file.

With distinct installation identifiers now in place, "separate secure
token storage namespaces" and "separate local cache namespaces" (the
remaining two items Step 20B asked to review) fall out for free: Android's
SharedPreferences/Keystore and iOS's Keychain/App Sandbox are both
natively sandboxed per applicationId/bundle id by the OS itself — a
staging-suffixed install cannot read or write either store belonging to
the production-identified install, full stop, independent of anything
this app's own code does. This now sits on top of, not instead of, the
two safeguards Step 20A already relied on (distinct `JWT_SECRET` per
environment; `LocalLogStore`'s existing per-account scoping) — three
independent layers, not one.

## 1. Separate staging database

Create a **new database** inside Atlas — either a new, separate cluster, or
(cheaper, fine for a pilot) a new database name within the existing cluster,
e.g. `solidcore-staging` instead of production's database name. Either way,
`MONGODB_URI` for staging must point at this new, empty database — never at
production's. A fresh database starts with **no athlete records, no legacy
Motion Lab history, no subscriptions** — which is exactly the clean slate a
pilot needs; there is nothing to migrate or isolate because nothing is there
yet.

A fresh staging database also needs no separate index-creation step: every
index this app relies on (`User.email`, `MotionLabAssessment`'s
`{athlete,idempotencyKey}` and `{athlete,tool,assessedAt}`,
`MotionLabCooldown`'s `{athlete,tool}`, etc.) is declared directly on its
Mongoose schema via `schema.index(...)`/inline `unique:`/`index:` options,
never by a separate out-of-band migration script, and `autoIndex` is never
overridden off anywhere in this codebase — so Mongoose creates every one of
them automatically the first time each model is used against the new,
empty database. There is nothing to run for this beyond standing the
database up.

## 2. Separate environment variables and secrets

Use `backend/render.staging.yaml` (Step 20A) as the authoritative
Blueprint for this — it declares every key below with the correct
`sync: false`/literal-`value` split already decided, so creating the
Render service from it is the actual mechanism, not just a reference
table:

| Variable | Staging value |
|---|---|
| `MONGODB_URI` | The new staging database's connection string (§1) — **not** production's |
| `JWT_SECRET` | A fresh, independently generated random secret — never production's. A staging token must never be valid against production, or vice versa. |
| `JWT_EXPIRES_IN` | `7d` (same as production — no reason to differ) |
| `ADMIN_EMAIL` / `ADMIN_PASSWORD` | A **test-only** admin account, distinct credentials from production's. See §3. |
| `CORS_ORIGINS` | The staging service's own URL |
| `ENABLE_MOTION_LAB_API` | `true` — **staging only** (§5) |
| `ENABLE_MOTION_LAB_MIGRATION` | Leave unset unless a specific, authorised synthetic-data migration test is actively underway — see Step 19C.8's report; turn it back off immediately after |
| `GOOGLE_CLIENT_IDS` / `APPLE_CLIENT_IDS` / `RESEND_API_KEY` / `MAIL_FROM` / Razorpay / Apple IAP keys | Either a staging/sandbox credential set if one exists for that provider, or left unset — sign-in via email/password still works either way for dedicated test accounts (§4), which don't need federated sign-in or real payments to be tested as a pilot. |

No production secret is ever reused on staging, and no staging secret is
ever written back into `render.yaml`, `.env.example`, or any committed file
— exactly like production's own secrets (`sync: false` in `render.yaml`)
never are.

## 3. Test-only administrator account

Seed a staging admin via `ADMIN_EMAIL`/`ADMIN_PASSWORD` set directly in the
staging service's environment (Step 19C.9's `utils/seedAdmin.js` creates it
automatically on first boot, exactly as it does for production — no special
staging code path). Use an email and password that do not exist anywhere in
production.

## 4. Dedicated test athlete accounts — no production data

Pilot testers sign up as **brand-new accounts directly against staging**
(`/api/auth/register`, or OTP sign-in) — never by copying or exporting any
real production athlete record. A fresh staging database has no existing
users at all, so this is automatic as long as nothing is ever imported from
production into it. This is also exactly what satisfies Step 19C.11's §9
requirement ("pilot accounts must be verified to have no unresolved legacy
cooldown") — a brand-new account, by construction, has no local legacy
SharedPreferences history at all, since it has never been signed into on a
device that had the pre-isolation app installed.

## 5. The pilot allowlist — restricting WHO can use it, even with the API on

Turning on `ENABLE_MOTION_LAB_API` makes the route *reachable*, but
`motionLabGeneralRelease` defaults to `false` (Step 19C.3/19C.11) — so the
**only** accounts that can actually pass eligibility are whichever emails
are on `AppSettings.motionLab().motionLabPreviewEmails`. On a fresh staging
database, that list starts as just the default,
`playreview@solidcoreats.com` (preserved automatically — nothing deletes or
overwrites it). Add each approved pilot tester's email via the Step 19C.11
endpoint, authenticated as the staging admin (§3):

```
POST https://<staging-url>/api/admin/motion-lab/pilot-accounts
Authorization: Bearer <staging-admin-token>
Content-Type: application/json

{ "email": "pilot-tester-1@example.com" }
```

This is **one email added at a time, never a bulk replace** (by design —
see `routes/motionLabPilot.js`), so there is no way for this step to
accidentally drop the review account. `GET` the same path to confirm the
current list; `DELETE
/api/admin/motion-lab/pilot-accounts/<email>` removes one.

**`motionLabGeneralRelease` itself is never touched by this endpoint** —
there is no path, deliberate or accidental, from "add a pilot tester" to
"enable general release." Flipping that would need its own, separate,
explicit action directly against `AppSettings`, which this staging setup
does not do.

## 6. The Flutter staging build

A build pointed at staging needs its own `assets/config.json`, **separate
from the one in this repo that ships to real users** (that file points at
the real production URL and must never be changed for this). Step 20A adds
a ready-made template for exactly this:

```
cp assets/config.staging.json.example assets/config.json   # edit the URL first

# Android — distinct applicationId, Google Sign-In skipped (Step 20B):
ORG_GRADLE_PROJECT_solidcoreStagingSuffix=.staging flutter build apk --debug

# iOS — distinct bundle id:
SOLIDCORE_BUNDLE_SUFFIX=.staging flutter build ios --debug --no-codesign

git checkout -- assets/config.json   # ALWAYS restore the real file immediately after
```

`assets/config.staging.json.example` is not referenced by `pubspec.yaml`'s
`assets:` list, so it has zero effect on any build until deliberately
copied over the real file — and the `git checkout` step afterwards is the
one thing to never skip, so a staging URL can never accidentally ship to a
production build from a dirty working tree.

Build this as its own artifact, installed only on pilot testers' own
devices via TestFlight/internal testing tracks or a direct debug/profile
build — never the same build artifact distributed to real users. Real
users' app installs keep pointing at production, with this flag absent,
exactly as today. After launching a build made this way, confirm the
debug console shows `✓ API base URL: https://<staging-service>...` (Step
20A's new startup log) before relying on anything it reports.

## 7. What stays off, even on staging

- `motionLabGeneralRelease` — stays `false`. The pilot works entirely
  through the allowlist (§5), not general availability.
- `ENABLE_MOTION_LAB_MIGRATION` — stays unset unless one specific,
  time-boxed, synthetic-data test explicitly needs it, then turned back off.
- Billing/payment credentials — not required for this pilot's test
  accounts; leave real Razorpay/Apple IAP keys out of staging entirely if
  they're not otherwise needed, since there is no live billing being
  tested here.

## Verification — confirming isolation before relying on it (Step 19C.14)

The two guarantees this whole document rests on — staging can never
accidentally talk to production's database, and staging can never touch
real money or real subscriptions — are currently **configuration
discipline**, not something enforced in code (there is deliberately no
separate staging code path at all; see "Why a separate service" above).
That means they are only as good as actually checking them. Do this before,
and again right after, standing up the staging service:

**Cannot accidentally connect to production MongoDB:**
- [ ] Open the staging Render service's env vars and the production
      service's env vars side by side. Confirm `MONGODB_URI` differs in
      both the database name and (if using a shared cluster) read the
      cluster host too — they must not be identical strings.
- [ ] After staging boots, read its logs for the `✓ Database: <name>`
      line (`server.js` now logs this on every startup — Step 19C.14 — and
      deliberately never logs the full URI, since that carries
      credentials). Confirm `<name>` matches staging's intended database
      (e.g. `solidcore-staging`), not production's.
- [ ] Confirm the staging database was empty before first use (§1) — a
      database that unexpectedly already has athlete records is itself a
      sign something pointed at the wrong place.
- [ ] Atlas Network Access / database-user scoping: use a staging-specific
      DB user if the cluster is shared, so even a pasted-wrong-URI mistake
      would fail to authenticate rather than silently reach production
      data.

**Cannot process real payments or alter production subscriptions:**
- [ ] Confirm `RAZORPAY_KEY_ID` / `RAZORPAY_KEY_SECRET` are either **unset**
      on the staging service, or set only to that provider's own
      *sandbox/test-mode* credentials — never production's live keys
      (§2/§7). The app's existing subscription flow talks to whichever
      keys its own backend is configured with; it has no separate
      "staging" payment path of its own, so this is the only thing standing
      between a mistake here and a real charge.
- [ ] Confirm `APPLE_IAP_SHARED_SECRET` is either unset on staging or set
      to a value distinct from production's — StoreKit purchases made
      against a staging-pointed build would still be sandbox transactions
      (Apple's own test infrastructure) as long as the build itself isn't
      signed for production App Store distribution (§6).
- [ ] Confirm staging's `MONGODB_URI` database (just verified above) is the
      one `routes/subscription.js` and `utils/entitlements.js` read and
      write — since it's a distinct, empty database, there is no
      production `Subscription`/`AppSettings` document for staging code to
      reach, read, or alter, structurally, not just by convention.
- [ ] If a payment provider's webhook URL is configured in that provider's
      own dashboard (Razorpay/Apple), confirm it still points at
      production's URL, not staging's — staging should never be a webhook
      destination for a provider also wired to real production billing.

None of this requires creating or deploying any external resource by
itself — it's the checklist to run through at the moment a staging service
is actually stood up, which this document still does not do (see below).

## Step 20B, Phase 5 — staging deployment checkpoint

Everything below is prepared and locally verified; nothing has been
deployed. This is the exact information needed to grant approval.

**1. Render service configuration** — `backend/render.staging.yaml`:
service name `solidcore-staging`, same backend source/build/start
commands as production, `ENABLE_MOTION_LAB_API=true`,
`ENABLE_MOTION_LAB_MIGRATION=false`, Razorpay/Apple IAP keys omitted
entirely (not blank — absent), free plan.

**2. MongoDB isolation plan** — a new, empty database (either a new
database name on the existing Atlas cluster, e.g. `solidcore-staging`, or
a separate cluster if preferred), with its own database user scoped to
`readWrite` on that database only — never production's user, never
production's connection string. See §1–2 above and the index-verification
procedure below.

**3. Estimated billable resources** — Render: free tier (`plan: free` in
the Blueprint) covers a pilot's traffic; Render's free tier spins down
after inactivity (cold-start delay on the next request), acceptable for a
pilot, not production. MongoDB Atlas: **$0** if using a new database name
within the existing free/shared (M0) cluster tier rather than a new
dedicated cluster — recommended for this pilot's scale. A separate
dedicated Atlas cluster would carry its own monthly cost and is not
necessary here.

**4. Environment variables required** (names only — no values; every
secret is `sync: false` in the Blueprint): `MONGODB_URI`, `JWT_SECRET`,
`JWT_EXPIRES_IN` (literal `7d`), `ADMIN_EMAIL`, `ADMIN_PASSWORD`,
`CORS_ORIGINS`, `ENABLE_MOTION_LAB_API` (literal `true`),
`ENABLE_MOTION_LAB_MIGRATION` (literal `false`), optionally
`GOOGLE_CLIENT_IDS`/`APPLE_CLIENT_IDS`/`RESEND_API_KEY`/`MAIL_FROM`.

**5. Index readiness verification** — `backend/scripts/verify-staging-indexes.js`
(new, Step 20B Phase 2): read-only, waits for each model's own index
build to finish, then reads the real indexes back from MongoDB and checks
key shape/uniqueness/sparseness against a hand-written expectation —
does not merely trust that `schema.index(...)` declarations exist. Run
once against the real staging database, right after it's created:
`MONGODB_URI='<staging connection string>' node scripts/verify-staging-indexes.js`.
Not yet run against a real database in this sandbox (none exists yet) —
its comparison logic was unit-tested in isolation and its syntax verified,
but actual execution against staging is a Phase 8 step, not claimed done.

**6. Staging Flutter build instructions** — see §6 above (config swap +
the two environment-variable-driven build commands for distinct
installation identity, Step 20B Phase 4).

**7. Production isolation verification** — distinct `MONGODB_URI`
(visible via the `✓ Database: …` startup log), distinct `JWT_SECRET`
(cross-environment tokens are cryptographically rejected), distinct
installation identifiers on both platforms (OS-sandboxed storage, verified
empirically this phase), and payment credentials omitted from staging
entirely (verified in code: `paymentsConfigured()` returns `false`,
`createOrder()` throws rather than silently succeeding).

**8. Rollback plan** — delete the Render Blueprint/service; drop the
staging-only Atlas database and user. Production is never touched by
either action, since nothing in this plan modifies `render.yaml`, the
production database, or any production credential.

## Current status

**Nothing in this document has been deployed.** This is the configuration
to use if and when a staging rollout is explicitly approved — see the Step
19C.13 report for exactly which end-to-end tests this would unblock once
it's actually stood up.
