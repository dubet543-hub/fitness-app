// Public, unauthenticated read endpoint for the in-app "update available"
// prompt — deliberately reachable before sign-in, so even a user stuck on
// a broken old build can be told to update from the very first screen.
// Nothing here is sensitive: just version numbers and an optional message.

const router = require('express').Router();
const AppSettings = require('../models/AppSettings');
const { checkVersion } = require('../utils/appVersion');

// GET /api/app-version?current=1.0.1
router.get('/', async (req, res) => {
  try {
    const current = typeof req.query.current === 'string' ? req.query.current : '';
    const settings = await AppSettings.appVersion();
    const { updateAvailable, updateRequired } = checkVersion(current, settings);
    res.json({
      current,
      latest: settings.appVersionLatest,
      minimum: settings.appVersionMinimum,
      message: settings.appVersionMessage,
      updateAvailable,
      updateRequired,
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
