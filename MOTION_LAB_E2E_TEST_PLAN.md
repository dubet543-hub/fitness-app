# Motion Lab end-to-end test plan (Step 19C.14, Phase 4)

Reproducible procedures for the 20 required Motion Lab scenarios. Each is
marked **Automated** (already covered by an existing test file and runs
with no device) or **Manual** (requires an actual device/simulator and a
human to drive it — this sandbox cannot do this itself; see Step 19C.12's
report for why). Run manual items against the staging environment
(`STAGING.md`), never production.

| # | Scenario | Type | How to verify |
|---|---|---|---|
| 1 | Registration | Automated + Manual | Automated: `backend/test-api.js` exercises `/api/auth/register`. Manual: on-device, register a brand-new staging account, confirm it lands on the home tab with no legacy data. |
| 2 | Login / logout | Automated + Manual | Automated: `backend/test-api.js` login; `backend/test-token-version.js` covers logout-equivalent revocation. Manual: log in, confirm token persists via `flutter_secure_storage`; log out, confirm `/whoami`-equivalent calls now fail. |
| 3 | Session restoration | Manual | Kill and relaunch the app without logging out; confirm it lands signed-in on the same account (not the login screen), via `SecureTokenStore`. |
| 4 | Server eligibility | Automated + Manual | Automated: `backend/test-motion-lab-eligibility.js`. Manual: toggle `MOTION_LAB_SERVER_ELIGIBILITY` on a staging build, confirm the Explore tab's Motion Lab card reflects the server's allow/deny, not a stale local cache. |
| 5 | Posture assessment | Manual | On-device: run a full Posture capture → analysis → save flow on a staging build; confirm the result screen renders and a record appears via GET history. |
| 6 | Running assessment | Manual | Same flow as #5 for `running_analysis_screen.dart`. |
| 7 | Bowling assessment | Manual | Same flow as #5 for `bowling_analysis_screen.dart`. |
| 8 | MongoDB saving | Automated + Manual | Automated: `backend/test-motion-lab.js` asserts `MotionLabAssessment.create()` is called with correct fields. Manual: after #5–7, inspect the staging database directly (read-only) to confirm the document exists with the right `athleteId`/`tool`/`source`. |
| 9 | Server-backed history | Automated + Manual | Automated: `backend/test-motion-lab.js` GET endpoint. Manual: on a second staging device/account session, confirm the same account's history list matches what was saved on the first device. |
| 10 | Cooldown enforcement | Automated + Manual | Automated: `backend/test-motion-lab.js` + `backend/test-motion-lab-migration.js` (gate `$max` logic). Manual: attempt a second assessment of the same tool inside the 14-day window on-device; confirm the UI shows the cooldown state rather than allowing a duplicate capture. |
| 11 | Duplicate submission | Automated + Manual | Automated: `backend/test-motion-lab.js` idempotencyKey / E11000 duplicate-key simulation. Manual: on-device, trigger a double-tap/double-submit on the save action (e.g. airplane-mode retry) and confirm only one record is created. |
| 12 | Failed network requests | Manual | On-device: enable airplane mode mid-assessment-save; confirm a clear error state is shown (not a crash or silent loss), and that retrying after reconnecting succeeds without a duplicate (see #11). |
| 13 | Account switching | Automated + Manual | Automated: `test/local_log_store_*_test.dart` (account isolation, `StateError` on no account set). Manual: log out of account A, log into account B on the same device, confirm account A's local cache/history is not visible under B. |
| 14 | Cross-device sync | Manual | Log into the same staging account on two devices (or device + simulator); save an assessment on one, pull-to-refresh / revisit history on the other, confirm it appears — proves MongoDB, not local storage, is the source of truth. |
| 15 | Subscription denial | Automated + Manual | Automated: `backend/test-subscriptions.js` + `backend/test-motion-lab.js` eligibility-denial branch. Manual: on a staging account with no active subscription, confirm Motion Lab access is denied with the correct upsell/denial UI, not a silent failure. |
| 16 | Release-holdback denial | Automated + Manual | Automated: `backend/test-motion-lab-eligibility.js` (`motionLabGeneralRelease=false` branch). Manual: on a staging account NOT on the pilot allowlist, confirm Motion Lab is unreachable even with an active subscription. |
| 17 | Admin-controlled pilot access | Automated + Manual | Automated: `backend/test-motion-lab-pilot.js` (add/remove one email at a time). Manual: as staging admin, add a pilot tester's email via the documented endpoint (`STAGING.md` §5), confirm that account (and only that account) gains access; remove it, confirm access is revoked. |
| 18 | Secure storage | Automated + Manual | Automated: `test/secure_token_store_test.dart` (migration, read-failure fallback, timeout wrapper). Manual: confirm no plaintext token remains in `SharedPreferences` after the one-time migration runs on a real device. |
| 19 | App restart | Manual | Fully kill and relaunch the app (not just backgrounding) after being signed in with Motion Lab history; confirm session restoration (#3) and history (#9) both still work. |
| 20 | Legacy records remain quarantined | Automated + Manual | Automated: `backend/test-motion-lab-migration.js` (quarantine/no-auto-attribution checks). Manual: on a device with pre-19C.4 local Motion Lab history, confirm that history stays hidden/frozen and is never auto-attributed or auto-migrated into the new server-backed system (per the approved "freeze and hide" decision, Step 19C.11). |

## Automated items — run together

```
cd backend
node test-api.js
node test-token-version.js
node test-motion-lab-eligibility.js
node test-motion-lab.js
node test-motion-lab-migration.js
node test-motion-lab-pilot.js
node test-rate-limit.js
node test-subscriptions.js
cd ..
flutter test
```

All of the above passed as of Step 19C.14 Phase 2 (same two pre-existing
`test-subscriptions.js` failures and two pre-existing Flutter golden-test
failures, neither new).

## Execution plan (Step 20B, Phase 6)

**None of the 20 scenarios have been executed against a running staging
backend** — no staging backend exists yet (Step 20B is local preparation
only). The sequence below is the order to run them in once staging is
approved and stood up; nothing here should be read as a result.

1. **Stand up staging** (operator, after approval) — Atlas database/user,
   Render Blueprint from `backend/render.staging.yaml`, confirm the
   `✓ Database: …` startup log shows the staging name, run
   `scripts/verify-staging-indexes.js`.
2. **Create test-only accounts** — staging admin (seeded automatically on
   first boot) + a small number of dedicated pilot-tester accounts
   (#1 Registration), added to the pilot allowlist (#17).
3. **Authentication pass** — #2 Login/logout, #3 Session restoration, #18
   Secure token storage, #13 Account switching — all on the same staging
   build before touching Motion Lab itself, since every later scenario
   depends on auth working first.
4. **Eligibility gating pass** — #4 Server eligibility, #15 Subscription
   denial, #16 Release-holdback denial, #17 Pilot allowlist (add/remove,
   confirm access follows) — confirms the gate itself before testing what
   it's gating.
5. **Core assessment flow, one tool at a time** — #5 Posture → #8 MongoDB
   saving → #9 Server-backed history, then repeat the same save→history
   check for #6 Running and #7 Bowling. Catching a save/history defect on
   Posture first avoids debugging the same root cause three times.
6. **Resilience pass** — #10 Cooldown enforcement, #11 Duplicate
   submission, #12 Failed network requests — run against the account(s)
   already used in step 5, since cooldown state needs prior history to
   test against.
7. **Cross-cutting pass** — #14 Cross-device sync (second device/session,
   same account), #20 Legacy records remain quarantined (a device with
   genuine pre-19C.4 local history, if one is available for testing).
8. **App lifecycle pass** — #19 App restart, revisited alongside #3.

Each step's automated half (where one exists, per the table above) can
run independently and earlier, against the already-running local test
suites — those have executed and passed (Phase 7 below); only the manual
halves require the sequence above against a live staging backend.

## Manual items — require a real device or simulator

Items 1, 2 (manual half), 3, 5, 6, 7, 9 (manual half), 10 (manual half),
11 (manual half), 12, 13 (manual half), 14, 15 (manual half), 16 (manual
half), 17 (manual half), 18 (manual half), 19, 20 (manual half) all need a
physical device or working simulator interaction, which this sandbox
cannot drive (no `idb`, no accessible Simulator UI automation, no Android
emulator — confirmed repeatedly across this engagement; see Step 19C.12's
report). These must be run by a human against the **staging** environment
once it is actually stood up, never production.
