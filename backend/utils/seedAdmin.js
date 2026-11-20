// Step 19C.9: no hardcoded fallback credentials. An admin account is only
// ever created from ADMIN_EMAIL + ADMIN_PASSWORD actually being set in the
// environment — never a well-known default. If either is missing, this
// deliberately does nothing (no account, no silent insecure creation) and
// logs a clear, actionable warning instead; it never prints the password
// itself, set or not. An existing admin account is never touched here —
// this only ever INSERTS the very first admin, once, and does not run
// again once one exists, so a later restart with ADMIN_PASSWORD changed
// (or removed) can never overwrite a real admin's current password.
async function seedAdmin() {
  const User = require('../models/User');
  const exists = await User.findOne({ role: 'admin' });
  if (exists) return;

  const email = process.env.ADMIN_EMAIL;
  const password = process.env.ADMIN_PASSWORD;
  if (!email || !password) {
    console.warn(
      '⚠ No admin account exists yet, and ADMIN_EMAIL/ADMIN_PASSWORD are not both set — ' +
      'skipping admin seeding. Set both in the environment and restart to create the first admin account.',
    );
    return;
  }

  await User.create({ name: 'Admin', email, password, role: 'admin' });
  console.log(`✓ Admin seeded → ${email}`);
}

module.exports = { seedAdmin };
