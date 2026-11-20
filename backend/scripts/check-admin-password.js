// Step 19C.11, Phase 5 — a safe, READ-ONLY check for whether a previously
// seeded admin account is still using the old hardcoded fallback password
// that existed before Step 19C.9 removed it from server.js/utils/seedAdmin.js.
//
// This can happen on a deployment where ADMIN_PASSWORD was never actually
// set in the real environment before that fix shipped: the OLD code would
// have silently created an admin with a well-known default password, and
// — since neither that old code nor the new code ever overwrites an
// EXISTING admin's password automatically — that account's password is
// still the old default today, and nothing in this codebase will ever fix
// it on its own. An authorised operator must check and, if needed, rotate
// it manually.
//
// This script NEVER prints or logs the real password (set or not), never
// prints the password hash, and NEVER modifies the account — it only
// reports, as booleans, whether the known-bad legacy default still works.
// If it reports true, immediately run scripts/set-admin-password.js with a
// new, strong NEW_ADMIN_PASSWORD for that same account.
//
// Usage:
//   node scripts/check-admin-password.js
//   ADMIN_EMAIL=someone@else.com node scripts/check-admin-password.js

require('dotenv').config();
const mongoose = require('mongoose');
const User = require('../models/User');

const KNOWN_LEGACY_DEFAULTS = [
  { email: 'admin@solidcore.com', password: 'SolidCore@2024' },
];

(async () => {
  await mongoose.connect(process.env.MONGODB_URI);
  try {
    const targetEmail = process.env.ADMIN_EMAIL;
    const admins = targetEmail
      ? await User.find({ email: targetEmail, role: 'admin' })
      : await User.find({ role: 'admin' });

    if (admins.length === 0) {
      console.log('No admin account found' + (targetEmail ? ` for ${targetEmail}` : '') + ' — nothing to check.');
      return;
    }

    let anyAtRisk = false;
    for (const admin of admins) {
      let atRisk = false;
      for (const legacy of KNOWN_LEGACY_DEFAULTS) {
        if (admin.email.toLowerCase() !== legacy.email.toLowerCase()) continue;
        // comparePassword only ever returns a boolean — this never reads,
        // decrypts, or exposes the real stored hash, and this script
        // never calls admin.save(), so the account is never touched.
        if (await admin.comparePassword(legacy.password)) atRisk = true;
      }
      console.log(`${admin.email}: ${atRisk ? '⚠ STILL USING THE KNOWN LEGACY DEFAULT PASSWORD — rotate it now' : '✓ not using a known legacy default'}`);
      anyAtRisk = anyAtRisk || atRisk;
    }

    if (anyAtRisk) {
      console.log('\nNext step: NEW_ADMIN_PASSWORD=\'<a new, strong password>\' ADMIN_EMAIL=<that account\'s email> node scripts/set-admin-password.js');
      process.exitCode = 1; // non-zero so this is easy to script/alert on
    }
  } finally {
    await mongoose.disconnect();
  }
})().catch((e) => { console.error('✗', e.message); process.exit(1); });
