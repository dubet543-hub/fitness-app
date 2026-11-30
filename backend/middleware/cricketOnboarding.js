const AppSettings = require('../models/AppSettings');

// Server-side enforcement of Step 22's mandatory Cricket Player Details gate
// — placed after `authenticate`, same pattern as requireFeature in
// middleware/entitlements.js. Blocks every route it's mounted on whenever
// the rollout gate is on AND this athlete's profile is incomplete, so the
// gate can never be bypassed by a deep link, an app restart, or any
// hand-crafted request — only by actually completing the form. Never
// mounted on routes/auth.js itself, which must always stay reachable
// (login, register, /me, and the cricket-profile save endpoint this gate
// exists to route someone toward).
//
// Mirrors routes/auth.js's userPayload() exactly: same settings lookup,
// same "off" default (zero behavior change until an operator explicitly
// enables cricketOnboardingGateEnabled), same admin bypass as requireFeature.
async function requireCricketProfileComplete(req, res, next) {
  try {
    if (req.user?.role === 'admin') return next();
    const settings = await AppSettings.cricketOnboarding();
    if (!settings.cricketOnboardingGateEnabled) return next();
    if (req.user.cricketProfileComplete()) return next();

    res.status(403).json({
      code: 'PROFILE_INCOMPLETE',
      error: 'Complete your Cricket Player Details before continuing.',
    });
  } catch (err) {
    next(err);
  }
}

module.exports = { requireCricketProfileComplete };
