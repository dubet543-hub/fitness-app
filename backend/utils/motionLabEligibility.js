// Shared Motion Lab eligibility service (Step 19C.3) — the single place that
// evaluates whether an authenticated athlete may use a given tool right now.
// Both GET /api/motion-lab/eligibility and POST /api/motion-lab/assessments
// call this, so a user can never get a different answer from one endpoint
// than the other.
//
// Deliberately NOT special-cased for any role (including admin): this
// service exists to answer "can this account use this tool", and there's no
// existing product rule that an admin account itself gets to skip the
// release holdback or cooldown as an *athlete* — admins review data through
// the separate admin panel, which never calls this endpoint. The
// subscription-tier gate upstream of this service (middleware/entitlements'
// requireFeature) already has its own, separately-tested admin bypass for
// the admin-review use case; duplicating that bypass in here would be an
// invented exception, not a preserved one.

const AppSettings = require('../models/AppSettings');
const MotionLabCooldown = require('../models/MotionLabCooldown');
const { entitlementsFor } = require('./entitlements');
const { TOOLS } = require('./motionLab');

const REASON = {
  OK: 'OK',
  UNSUPPORTED_TOOL: 'UNSUPPORTED_TOOL',
  RELEASE_HELD_BACK: 'RELEASE_HELD_BACK',
  SUBSCRIPTION_REQUIRED: 'SUBSCRIPTION_REQUIRED',
  COOLDOWN_ACTIVE: 'COOLDOWN_ACTIVE',
};

/// Returns { tool, eligible, reasonCode, nextAvailableAt }. Never throws for
/// an ineligible-but-well-formed request — only for a genuine unexpected
/// error (caller's responsibility to turn that into a 500).
async function checkEligibility(user, tool) {
  if (!TOOLS.includes(tool)) {
    return { tool, eligible: false, reasonCode: REASON.UNSUPPORTED_TOOL, nextAvailableAt: null };
  }

  const settings = await AppSettings.motionLab();
  const isPreview = settings.motionLabPreviewEmails
    .map((e) => e.toLowerCase())
    .includes((user.email || '').toLowerCase());
  if (!settings.motionLabGeneralRelease && !isPreview) {
    return { tool, eligible: false, reasonCode: REASON.RELEASE_HELD_BACK, nextAvailableAt: null };
  }

  const ent = await entitlementsFor(user._id);
  if (!ent.features.includes(tool)) {
    return { tool, eligible: false, reasonCode: REASON.SUBSCRIPTION_REQUIRED, nextAvailableAt: null };
  }

  const now = new Date();
  const gate = await MotionLabCooldown.findOne({ athlete: user._id, tool });
  if (gate && gate.nextEligibleAt > now) {
    return { tool, eligible: false, reasonCode: REASON.COOLDOWN_ACTIVE, nextAvailableAt: gate.nextEligibleAt };
  }

  return { tool, eligible: true, reasonCode: REASON.OK, nextAvailableAt: null };
}

module.exports = { checkEligibility, REASON };
