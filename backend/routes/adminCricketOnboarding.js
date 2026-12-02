// Admin control for the mandatory Cricket Player Details onboarding gate
// (middleware/cricketOnboarding.js's requireCricketProfileComplete).
// Mounted inside routes/admin.js (inherits authenticate + requireAdmin).
//
// This is a BLANKET switch — there is no "only accounts created after this
// date" exemption. Turning it on immediately requires every athlete,
// including ones who signed up long before this gate existed, to complete
// their Cricket Player Details before Sessions, Body Composition, Motion
// Lab, Subscriptions, Calorie Calculator, or Preparation Calendar will work
// for them again. That's a deliberate, explicit product decision (made by
// the account owner, not inferred here) — not a bug and not something this
// route should try to soften.

const router = require('express').Router();
const AppSettings = require('../models/AppSettings');
const { audit } = require('../utils/entitlements');

// GET /api/admin/cricket-onboarding — current gate state
router.get('/cricket-onboarding', async (req, res) => {
  try {
    const settings = await AppSettings.cricketOnboarding();
    res.json({ cricketOnboardingGateEnabled: settings.cricketOnboardingGateEnabled });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// PUT /api/admin/cricket-onboarding — body: { enabled }
router.put('/cricket-onboarding', async (req, res) => {
  try {
    const { enabled } = req.body;
    if (typeof enabled !== 'boolean') {
      return res.status(400).json({ error: '"enabled" must be a boolean' });
    }
    const settings = await AppSettings.cricketOnboarding();
    const before = settings.cricketOnboardingGateEnabled;
    settings.cricketOnboardingGateEnabled = enabled;
    settings.updatedAt = new Date();
    await settings.save();
    await audit(req.user._id, req.user._id, 'cricket_onboarding_gate_changed',
      { cricketOnboardingGateEnabled: before }, { cricketOnboardingGateEnabled: enabled },
      enabled
        ? 'Cricket Player Details made mandatory for every athlete'
        : 'Cricket Player Details onboarding gate turned off');
    res.json({ cricketOnboardingGateEnabled: settings.cricketOnboardingGateEnabled });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
