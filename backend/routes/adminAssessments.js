const router = require('express').Router();
const CalorieCalculation = require('../models/CalorieCalculation');
const PreparationCalendarEntry = require('../models/PreparationCalendarEntry');
const { FORMATS } = require('../utils/preparationCalendar');

// Mounted inside routes/admin.js, so authenticate + requireAdmin already ran.
//
// Read-only mirrors of the athlete-facing GET /api/calorie-calculator and
// GET /api/preparation-calendar (routes/calorieCalculator.js,
// routes/preparationCalendar.js), scoped to an admin-specified athlete
// instead of req.user — admins can view any athlete's history, never write
// or delete this data through these routes. Every stored record is an
// immutable, server-computed snapshot (bmr/calorieRequirement, or
// weeksForPreparation/protocol/row) frozen at save time — these routes
// return it verbatim, never recomputed.

// GET /api/admin/athletes/:id/calorie-calculator?limit=50&skip=0
router.get('/athletes/:id/calorie-calculator', async (req, res) => {
  try {
    const { limit = 50, skip = 0 } = req.query;
    const limitNum = Math.min(Math.max(Number(limit) || 50, 1), 200);
    const skipNum = Math.max(Number(skip) || 0, 0);

    const history = await CalorieCalculation.find({ athlete: req.params.id })
      .sort({ savedAt: -1 })
      .skip(skipNum)
      .limit(limitNum)
      .select('-__v');
    res.json(history);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// GET /api/admin/athletes/:id/preparation-calendar?format=days&limit=50&skip=0
router.get('/athletes/:id/preparation-calendar', async (req, res) => {
  try {
    const { format, limit = 50, skip = 0 } = req.query;
    if (format !== undefined && !FORMATS.includes(format)) {
      return res.status(400).json({ error: 'Unsupported format filter' });
    }
    const limitNum = Math.min(Math.max(Number(limit) || 50, 1), 200);
    const skipNum = Math.max(Number(skip) || 0, 0);

    const query = { athlete: req.params.id };
    if (format) query.format = format;

    const history = await PreparationCalendarEntry.find(query)
      .sort({ savedAt: -1 })
      .skip(skipNum)
      .limit(limitNum)
      .select('-__v');
    res.json(history);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
