# Production environment checklist (Step 19C.14, Phase 6)

For an authorized operator to run against the **real** production service.
Nothing here was executed by this assistant — it never had, and never
requested, access to production credentials, the production database, or
the production Render service. Every step below is read-only or
explicitly scoped to something safe to prepare in advance.

## 1. Admin password

Run against production (not staging):

```
node backend/scripts/check-admin-password.js
```

This only compares the stored hash against one known legacy default
password (`admin@solidcore.com` / the pre-19C.9 hardcoded fallback) and
prints `true`/`false` — it never reads, logs, or exposes the real
password or hash, and never writes to the account. If it reports the
legacy default is still active, rotate it immediately:

```
NEW_ADMIN_PASSWORD='<new, strong password>' ADMIN_EMAIL=<account> node backend/scripts/set-admin-password.js
```

## 2. MongoDB Atlas access restrictions

- [ ] Network Access allows only Render's egress (or `0.0.0.0/0` only if
      the platform's IPs are dynamic and no IP-allowlist alternative
      exists — document why if so).
- [ ] The production database user has least-privilege (`readWrite` on
      the production database only — not an Atlas project owner/admin
      role).
- [ ] No other service, staging included, shares this database user's
      credentials (see `STAGING.md`'s verification checklist).

## 3. Environment variables

Confirm each of these is set to a real, unique, non-default value in the
production Render service (never printed here, never committed to git):
`MONGODB_URI`, `JWT_SECRET`, `ADMIN_EMAIL`, `ADMIN_PASSWORD`,
`CORS_ORIGINS` (scoped to the real admin web origin only),
`RAZORPAY_KEY_ID`/`RAZORPAY_KEY_SECRET` (live, not sandbox),
`APPLE_IAP_SHARED_SECRET`, `APPLE_APP_STORE_ID`, `GOOGLE_CLIENT_IDS`/
`APPLE_CLIENT_IDS`, `RESEND_API_KEY`/`MAIL_FROM`.

## 4. Dependency security

```
cd backend && npm audit
```

Should report 0 vulnerabilities (confirmed in Step 19C.14 Phase 2 as of
this engagement's `npm install express@4.22.3` + `npm audit fix`). Re-run
this before every production deploy, since new advisories can appear
against already-installed versions.

## 5. Feature flags remain disabled

Confirm, in the production Render service's actual env vars:

- [ ] `ENABLE_MOTION_LAB_API` — unset or `false`.
- [ ] `ENABLE_MOTION_LAB_MIGRATION` — unset or `false`.
- [ ] `AppSettings.motionLab().motionLabGeneralRelease` — `false` (query
      read-only; do not modify).

All three are off by default and nothing in this engagement has changed
that default — this step is confirming the real deployment agrees with
the code's default, not changing anything.

## 6. Backend rollback plan

- Render keeps prior deploys; rollback is "redeploy the previous commit
  SHA" from the Render dashboard (or `render deploy --commit <sha>` if
  using the CLI). No database migration in this engagement is
  irreversible on its own (the admin-only migration endpoint writes new
  `MotionLabAssessment`/`MotionLabCooldown` documents and an audit trail —
  it never deletes or overwrites existing athlete data), so a code
  rollback alone is sufficient; it does not need an accompanying data
  rollback.
- Keep the previous commit SHA noted before every deploy.

## 7. Mobile release rollback plan

- Android: Play Console supports halting a staged rollout or reverting to
  the previous release track.
- iOS: App Store Connect does not support "unpublishing" a version once
  live, but does support submitting an expedited new build; keep the
  previous build's `.ipa`/dSYM archived so a fix-forward build can be
  prepared quickly if needed.
- Both app stores: `assets/config.json`'s `API_BASE_URL` is baked in at
  build time — a mobile rollback does not need a backend rollback to
  match it, since the backend stays backward-compatible (no breaking API
  changes have shipped in this engagement; all new endpoints are
  additive and flag-gated off by default).

## 8. Database backups

- [ ] Confirm Atlas's automated backup/snapshot schedule is enabled on
      the production cluster (Atlas project → Backup).
- [ ] Confirm the retention window covers at least the planned release
      window (e.g. 7+ days) so a bad deploy can be caught and the
      database restored to a pre-deploy snapshot if truly necessary.
- [ ] This is a read-only confirmation step — do not trigger a manual
      snapshot or restore without separate, explicit authorization.

## What this checklist deliberately does NOT do

No step above was executed against the real production service by this
assistant. No production credential was accessed, read, rotated, or
printed. No production feature flag, subscription, or billing
configuration was modified. This document is the list an authorized
human operator runs through — it is not a report that these checks have
already passed in production.
