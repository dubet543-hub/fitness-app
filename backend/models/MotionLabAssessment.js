const mongoose = require('mongoose');
const { TOOLS } = require('../utils/motionLab');

// Mirrors the on-device Posture/Running/Bowling analysis results
// (lib/posture_screen.dart, lib/running_analysis_screen.dart,
// lib/bowling_analysis_screen.dart), currently stored only in the Flutter
// app's local history (LocalLogStore) — this collection is Step 19C.2's
// server-side counterpart for them. `results`' shape genuinely differs per
// tool, so it's validated in the route handler (utils/motionLab.js's
// validateResults) against each tool's exact known fields, rather than
// forced into one rigid Mongoose sub-schema.
const motionLabAssessmentSchema = new mongoose.Schema({
  athlete:        { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  tool:           { type: String, required: true, enum: TOOLS },
  assessedAt:     { type: Date, required: true },
  results:        { type: mongoose.Schema.Types.Mixed, required: true },
  // Scientific-accuracy upgrade (Motion Lab terminology/interpretation
  // rework): which measurement algorithm and interpretation-threshold set
  // produced this record. Absent on every assessment saved before the
  // upgrade — that absence IS the "legacy" marker (see
  // utils/motionLab.js's isLegacyAssessment). Never backfilled onto old
  // records: an old record's measurements were never re-derived under the
  // new algorithm, so claiming a version for it would be a fabricated
  // retroactive validation, not a real one.
  algorithmVersion:  { type: String },
  thresholdVersion:  { type: String },
  // Per-tool capture-acceptance metadata (framing/visibility checks that
  // passed before any measurement was computed) — informational, not used
  // by any eligibility/cooldown logic. Shape is tool-specific and described
  // alongside each tool's Finding validator in utils/motionLab.js.
  captureQuality: { type: mongoose.Schema.Types.Mixed },
  // Client-generated, stable per assessment — lets a retried or
  // offline-queued submission be re-sent safely without creating a
  // duplicate record (see the unique index below and routes/motionLab.js).
  idempotencyKey: { type: String, required: true, trim: true, maxlength: 128 },
  // 'live' (the athlete submitted this just now, via POST /assessments) or
  // 'migration' (backfilled from on-device legacy history by the trusted,
  // admin-only migration endpoint — see routes/motionLabMigration.js and
  // Step 19C.8). Never settable by the athlete-facing endpoint.
  source:         { type: String, enum: ['live', 'migration'], default: 'live' },
  createdAt:      { type: Date, default: Date.now },
  updatedAt:      { type: Date, default: Date.now },
});

// The authoritative duplicate guard — a client (or two devices) retrying the
// same submission hits this constraint, not just an application-level check,
// so it holds even under concurrent requests.
motionLabAssessmentSchema.index({ athlete: 1, idempotencyKey: 1 }, { unique: true });
// Supports the GET history endpoint's per-tool, newest-first listing.
motionLabAssessmentSchema.index({ athlete: 1, tool: 1, assessedAt: -1 });

motionLabAssessmentSchema.pre('save', function (next) {
  this.updatedAt = new Date();
  next();
});

module.exports = mongoose.model('MotionLabAssessment', motionLabAssessmentSchema);
