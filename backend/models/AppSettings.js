const mongoose = require('mongoose');

// Singleton document (key: 'billing') holding admin-tunable defaults for the
// subscription system. Changing these applies immediately — no deploy.
const appSettingsSchema = new mongoose.Schema({
  key: { type: String, required: true, unique: true },

  // Free-trial length for new signups, in days.
  trialDays: { type: Number, default: 15, min: 0 },

  // Default continued-access window after a term expires. A per-athlete
  // graceDays on the subscription overrides this.
  graceDays: { type: Number, default: 7, min: 0 },

  // Motion Lab (key: 'motionLab') — server-authoritative counterpart to the
  // release holdback + preview allowlist previously hardcoded in
  // lib/screens/explore_tab.dart (`_bioLabPreviewEmails`) and the cooldown
  // duration in lib/services/local_log_store.dart (`bcaInterval`). Same
  // values preserved exactly; only the source of truth moves server-side.
  motionLabGeneralRelease: { type: Boolean, default: false },
  motionLabPreviewEmails:  { type: [String], default: ['playreview@solidcoreats.com'] },
  motionLabCooldownDays:   { type: Number, default: 14, min: 1 },

  // Step 22 (key: 'cricketOnboarding') — the mandatory Cricket Player
  // Details gate. Defaults OFF, same reason as every other feature flag in
  // this file: shipping this code must change nothing for current users
  // until an operator deliberately turns it on. While off,
  // User.cricketProfileComplete() always reports true for every account
  // (new and existing alike) regardless of what cricketProfile actually
  // holds, so nobody is gated. Turning it on is the one, explicit,
  // controlled-rollout action — not a gradual per-cohort mechanism, by
  // design: simpler, and consistent with how motionLabGeneralRelease
  // itself is a single switch, not a phased one.
  cricketOnboardingGateEnabled: { type: Boolean, default: false },

  // key: 'appVersion' — drives the in-app "update available" prompt.
  // Compared against the running app's own marketing version
  // (pubspec.yaml's version, e.g. "1.0.1") on both platforms — build
  // numbers differ per-platform for the same release, so the marketing
  // version string is the only thing that's actually comparable across
  // iOS and Android. `latest` just shows an optional/dismissible banner;
  // a running version below `minimum` shows a non-dismissible block
  // screen. Leaving `minimum` blank/equal-to-latest disables hard-blocking
  // entirely — soft nudge only.
  appVersionLatest:  { type: String, default: '' },
  appVersionMinimum: { type: String, default: '' },
  appVersionMessage: { type: String, default: '' }, // optional custom copy; falls back to a default in the app

  updatedAt: { type: Date, default: Date.now },
});

appSettingsSchema.statics.billing = async function () {
  // Upsert so the singleton always exists and first read seeds the defaults.
  return this.findOneAndUpdate(
    { key: 'billing' },
    { $setOnInsert: { key: 'billing' } },
    { new: true, upsert: true }
  );
};

appSettingsSchema.statics.motionLab = async function () {
  return this.findOneAndUpdate(
    { key: 'motionLab' },
    {
      $setOnInsert: {
        key: 'motionLab',
        motionLabGeneralRelease: false,
        motionLabPreviewEmails: ['playreview@solidcoreats.com'],
        motionLabCooldownDays: 14,
      },
    },
    { new: true, upsert: true }
  );
};

appSettingsSchema.statics.cricketOnboarding = async function () {
  return this.findOneAndUpdate(
    { key: 'cricketOnboarding' },
    { $setOnInsert: { key: 'cricketOnboarding', cricketOnboardingGateEnabled: false } },
    { new: true, upsert: true }
  );
};

appSettingsSchema.statics.appVersion = async function () {
  return this.findOneAndUpdate(
    { key: 'appVersion' },
    { $setOnInsert: { key: 'appVersion', appVersionLatest: '', appVersionMinimum: '', appVersionMessage: '' } },
    { new: true, upsert: true }
  );
};

module.exports = mongoose.model('AppSettings', appSettingsSchema);
