const mongoose = require('mongoose');

// Each document is ONE saved snapshot — an athlete tapping "Save" on the
// Calorie Calculator, not a "current inputs" document that gets overwritten.
// Exact mirror of MotionLabAssessment's shape/idempotency convention (see
// that model's own comment): the computed bmr/calorieRequirement are frozen
// at save time, so a later formula change never alters an already-saved
// record, and a history list is just a plain newest-first query.
const calorieCalculationSchema = new mongoose.Schema({
  athlete:  { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  savedAt:  { type: Date, required: true },

  // Inputs (Mifflin-St Jeor — see utils/calorieCalculator.js for the formula)
  name:     { type: String, default: '' },
  age:      { type: Number, required: true, min: 0 },
  gender:   { type: String, required: true }, // 'M' / 'F', free text as entered
  heightCm: { type: Number, required: true, min: 0 },
  weightKg: { type: Number, required: true, min: 0 },
  activity: { type: String, default: '' }, // one of the 5 activity labels, or '' if none selected

  // Frozen outputs, computed server-side at save time — never recomputed
  // when this record is later displayed in history.
  bmr:                { type: Number, required: true },
  calorieRequirement: { type: Number, required: true },

  // Client-generated, stable per save — lets a retried submission be
  // re-sent safely without creating a duplicate record.
  idempotencyKey: { type: String, required: true, trim: true, maxlength: 128 },

  createdAt: { type: Date, default: Date.now },
});

calorieCalculationSchema.index({ athlete: 1, idempotencyKey: 1 }, { unique: true });
calorieCalculationSchema.index({ athlete: 1, savedAt: -1 });

module.exports = mongoose.model('CalorieCalculation', calorieCalculationSchema);
