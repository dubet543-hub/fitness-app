const mongoose = require('mongoose');
const { FORMATS } = require('../utils/preparationCalendar');

// Each document is ONE saved snapshot for ONE format (Days or T20) — an
// athlete tapping "Save" on the Preparation Calendar, not a "current
// inputs" document. Days and T20 are entirely independent series: each
// save targets exactly one format, and "latest" is computed per-format
// (see routes/preparationCalendar.js). The looked-up table row + the
// weeksForPreparation/protocol result are frozen at save time, same
// reasoning as CalorieCalculation.
const preparationCalendarEntrySchema = new mongoose.Schema({
  athlete: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  format:  { type: String, required: true, enum: FORMATS },
  savedAt: { type: Date, required: true },

  // Inputs
  currentDate:     { type: Date, required: true },
  tournamentStart: { type: Date, required: true },
  tournamentEnd:   { type: Date }, // display/warning only — never used in any formula
  week:            { type: Number, required: true, min: 1, max: 12 },

  // Frozen outputs
  weeksForPreparation: { type: Number, required: true },
  protocol:            { type: String, required: true },
  row: {
    phase:        { type: String, required: true },
    volume:       { type: String, required: true },
    gymIntensity: { type: String, required: true },
    focus:        { type: String, required: true },
  },

  idempotencyKey: { type: String, required: true, trim: true, maxlength: 128 },
  createdAt: { type: Date, default: Date.now },
});

preparationCalendarEntrySchema.index({ athlete: 1, idempotencyKey: 1 }, { unique: true });
preparationCalendarEntrySchema.index({ athlete: 1, format: 1, savedAt: -1 });

module.exports = mongoose.model('PreparationCalendarEntry', preparationCalendarEntrySchema);
