const mongoose = require('mongoose');

// Append-only audit trail for the trusted Motion Lab migration endpoint
// (Step 19C.8) — mirrors the existing SubscriptionAudit pattern. Every
// attempt is recorded, successful or not, so a rejected or duplicate
// record is just as visible as one that actually imported. Nothing in the
// codebase updates or deletes these documents.
const motionLabMigrationAuditSchema = new mongoose.Schema({
  admin:          { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  athlete:        { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  tool:           { type: String, required: true },
  idempotencyKey: { type: String, required: true },
  assessedAt:     { type: Date },
  // created | duplicate (exact retry) | conflict (key reused, different
  // payload) | rejected (validation/date/batch-size failure)
  outcome:        { type: String, required: true },
  reason:         { type: String, default: '' },
  cooldownGateSetTo: { type: Date }, // the resulting MotionLabCooldown.nextEligibleAt, if touched
  createdAt:      { type: Date, default: Date.now, index: true },
});

motionLabMigrationAuditSchema.index({ athlete: 1, tool: 1, createdAt: -1 });

module.exports = mongoose.model('MotionLabMigrationAudit', motionLabMigrationAuditSchema);
