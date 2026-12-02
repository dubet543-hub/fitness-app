// Admin config for the in-app "update available" prompt. Mounted inside
// routes/admin.js (inherits authenticate + requireAdmin). See
// routes/appVersion.js for the athlete-facing read endpoint this drives.

const router = require('express').Router();
const AppSettings = require('../models/AppSettings');
const { audit } = require('../utils/entitlements');

// GET /api/admin/app-version
router.get('/app-version', async (req, res) => {
  try {
    const settings = await AppSettings.appVersion();
    res.json({
      appVersionLatest: settings.appVersionLatest,
      appVersionMinimum: settings.appVersionMinimum,
      appVersionMessage: settings.appVersionMessage,
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// PUT /api/admin/app-version — body: { latest?, minimum?, message? }
router.put('/app-version', async (req, res) => {
  try {
    const { latest, minimum, message } = req.body;
    const versionRx = /^\d+(\.\d+){0,3}$/; // dot-separated numeric parts, 1-4 segments; blank allowed separately
    if (latest !== undefined && latest !== '' && !versionRx.test(latest)) {
      return res.status(400).json({ error: 'latest must be a dot-separated version like "1.0.1", or empty' });
    }
    if (minimum !== undefined && minimum !== '' && !versionRx.test(minimum)) {
      return res.status(400).json({ error: 'minimum must be a dot-separated version like "1.0.1", or empty' });
    }
    const settings = await AppSettings.appVersion();
    const before = { appVersionLatest: settings.appVersionLatest, appVersionMinimum: settings.appVersionMinimum, appVersionMessage: settings.appVersionMessage };
    if (latest !== undefined) settings.appVersionLatest = latest;
    if (minimum !== undefined) settings.appVersionMinimum = minimum;
    if (message !== undefined) settings.appVersionMessage = message;
    settings.updatedAt = new Date();
    await settings.save();
    const after = { appVersionLatest: settings.appVersionLatest, appVersionMinimum: settings.appVersionMinimum, appVersionMessage: settings.appVersionMessage };
    await audit(req.user._id, req.user._id, 'app_version_config_changed', before, after, 'Update-available prompt config changed');
    res.json(after);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
