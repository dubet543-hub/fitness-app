// Admin management of the Motion Lab pilot/preview allowlist — Step
// 19C.11, Phase 3 ("safe pilot access"). Mounted inside routes/admin.js
// (inherits authenticate + requireAdmin), always available regardless of
// ENABLE_MOTION_LAB_API or ENABLE_MOTION_LAB_MIGRATION — reading/editing
// this list is harmless prep work even while the feature itself is off.
//
// Reuses the EXISTING AppSettings.motionLab().motionLabPreviewEmails field
// and checkEligibility()'s existing case-insensitive allowlist check
// (utils/motionLabEligibility.js) rather than inventing a second gating
// mechanism — that field already does exactly what a "server-controlled,
// account-level pilot gate" needs: motionLabGeneralRelease stays false, so
// the ONLY accounts that can reach the Motion Lab API at all (once/if
// ENABLE_MOTION_LAB_API is ever turned on in a given environment) are
// whichever emails are on this list. Deliberately add/remove ONE entry at
// a time, never a bulk replace — a bulk PUT could accidentally drop the
// existing Play Store review email in the same request that adds a pilot
// tester, which this design makes structurally impossible.

const router = require('express').Router();
const AppSettings = require('../models/AppSettings');
const { audit } = require('../utils/entitlements');

function normalizeEmail(raw) {
  return typeof raw === 'string' ? raw.trim().toLowerCase() : null;
}

// GET /api/admin/motion-lab/pilot-accounts
router.get('/pilot-accounts', async (req, res) => {
  try {
    const settings = await AppSettings.motionLab();
    res.json({
      motionLabGeneralRelease: settings.motionLabGeneralRelease,
      pilotAccounts: settings.motionLabPreviewEmails,
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// POST /api/admin/motion-lab/pilot-accounts — body: { email }
// Adds one email to the allowlist. A no-op (200, not an error) if it's
// already present — this endpoint is idempotent.
router.post('/pilot-accounts', async (req, res) => {
  try {
    const email = normalizeEmail(req.body.email);
    if (!email || !email.includes('@')) {
      return res.status(400).json({ error: 'A valid email address is required' });
    }
    const settings = await AppSettings.motionLab();
    const before = [...settings.motionLabPreviewEmails];
    if (!settings.motionLabPreviewEmails.includes(email)) {
      settings.motionLabPreviewEmails.push(email);
      settings.updatedAt = new Date();
      await settings.save();
      await audit(req.user._id, req.user._id, 'motion_lab_pilot_account_added',
        { pilotAccounts: before }, { pilotAccounts: settings.motionLabPreviewEmails }, `Added ${email}`);
    }
    res.json({ pilotAccounts: settings.motionLabPreviewEmails });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// PUT /api/admin/motion-lab/general-release — body: { enabled }
// Flips the release holdback itself. Once true, every account's access to
// Posture/Running/Bowling is governed purely by the existing subscription
// entitlement check in utils/motionLabEligibility.js (does this athlete's
// plan include this tool's feature?) — the preview-email allowlist above
// stops mattering at that point, since the holdback it exists to bypass is
// off. Separate endpoint (not folded into pilot-accounts) because this is a
// one-way-feeling, whole-product release switch, not a per-account edit.
router.put('/general-release', async (req, res) => {
  try {
    const { enabled } = req.body;
    if (typeof enabled !== 'boolean') {
      return res.status(400).json({ error: '"enabled" must be a boolean' });
    }
    const settings = await AppSettings.motionLab();
    const before = settings.motionLabGeneralRelease;
    settings.motionLabGeneralRelease = enabled;
    settings.updatedAt = new Date();
    await settings.save();
    await audit(req.user._id, req.user._id, 'motion_lab_general_release_changed',
      { motionLabGeneralRelease: before }, { motionLabGeneralRelease: enabled },
      enabled ? 'Motion Lab opened to all subscribers' : 'Motion Lab held back again');
    res.json({ motionLabGeneralRelease: settings.motionLabGeneralRelease });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// DELETE /api/admin/motion-lab/pilot-accounts/:email
router.delete('/pilot-accounts/:email', async (req, res) => {
  try {
    const email = normalizeEmail(req.params.email);
    const settings = await AppSettings.motionLab();
    const before = [...settings.motionLabPreviewEmails];
    settings.motionLabPreviewEmails = settings.motionLabPreviewEmails.filter((e) => e !== email);
    if (settings.motionLabPreviewEmails.length !== before.length) {
      settings.updatedAt = new Date();
      await settings.save();
      await audit(req.user._id, req.user._id, 'motion_lab_pilot_account_removed',
        { pilotAccounts: before }, { pilotAccounts: settings.motionLabPreviewEmails }, `Removed ${email}`);
    }
    res.json({ pilotAccounts: settings.motionLabPreviewEmails });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
