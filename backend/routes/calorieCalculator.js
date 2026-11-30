const router = require('express').Router();
const CalorieCalculation = require('../models/CalorieCalculation');
const { authenticate } = require('../middleware/auth');
const { requireCricketProfileComplete } = require('../middleware/cricketOnboarding');
const { computeCalories } = require('../utils/calorieCalculator');

router.use(authenticate);
router.use(requireCricketProfileComplete);

function validate({ age, heightCm, weightKg, gender }) {
  if (typeof age !== 'number' || age <= 0) return 'Age must be a number greater than 0';
  if (typeof heightCm !== 'number' || heightCm <= 0) return 'Height must be a number greater than 0';
  if (typeof weightKg !== 'number' || weightKg <= 0) return 'Weight must be a number greater than 0';
  if (typeof gender !== 'string' || !gender.trim()) return 'Gender is required';
  return null;
}

// Midnight-to-midnight UTC, computed from SERVER time only — same convention
// as the motion lab cooldown (backend/routes/motionLab.js), which never
// trusts a client-supplied timestamp to decide eligibility.
function utcDayWindow(now) {
  const start = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));
  const end = new Date(start.getTime() + 24 * 60 * 60 * 1000);
  return { start, end };
}

// POST /api/calorie-calculator — saves ONE immutable history record for an
// explicit "Save" action. Idempotent per idempotencyKey, same convention as
// POST /api/motion-lab/assessments: a retried submission (same key) returns
// the already-saved record rather than creating a duplicate.
router.post('/', async (req, res) => {
  try {
    const { name, age, gender, heightCm, weightKg, activity, savedAt, idempotencyKey } = req.body;
    const error = validate({ age, heightCm, weightKg, gender });
    if (error) return res.status(400).json({ error });

    if (typeof idempotencyKey !== 'string' || !idempotencyKey.trim() || idempotencyKey.length > 128) {
      return res.status(400).json({ error: 'Invalid or missing idempotencyKey' });
    }
    const key = idempotencyKey.trim();

    const parsedDate = savedAt ? new Date(savedAt) : new Date();
    if (isNaN(parsedDate.getTime())) {
      return res.status(400).json({ error: 'Invalid savedAt timestamp' });
    }

    const existing = await CalorieCalculation.findOne({ athlete: req.user._id, idempotencyKey: key });
    if (existing) return res.status(200).json(existing);

    // One save per calendar day per athlete. A retried submission of the
    // SAME save attempt (same idempotencyKey) is already handled above and
    // never reaches this — this only blocks a genuinely new save once one
    // has already gone through today. Gated on createdAt (always the real,
    // server-assigned insert time) rather than savedAt, since savedAt can be
    // backdated by the client and must not be usable to dodge the limit.
    const now = new Date();
    const { start: todayStart, end: todayEnd } = utcDayWindow(now);
    const todaysEntry = await CalorieCalculation.findOne({
      athlete: req.user._id,
      createdAt: { $gte: todayStart, $lt: todayEnd },
    });
    if (todaysEntry) {
      return res.status(409).json({
        error: 'You can only save the Calorie Calculator once per day. Come back tomorrow.',
        reasonCode: 'ALREADY_SAVED_TODAY',
        nextAvailableAt: todayEnd,
      });
    }

    // Server always recomputes bmr/calorieRequirement from the submitted
    // inputs — never trusts a client-submitted value for either — so the
    // frozen, stored result can never drift from utils/calorieCalculator.js's
    // formula.
    const { bmr, calorieRequirement } = computeCalories({ age, gender, heightCm, weightKg, activity });

    try {
      const entry = await CalorieCalculation.create({
        athlete: req.user._id,
        savedAt: parsedDate,
        name: typeof name === 'string' ? name : '',
        age, gender, heightCm, weightKg,
        activity: typeof activity === 'string' ? activity : '',
        bmr, calorieRequirement,
        idempotencyKey: key,
      });
      return res.status(201).json(entry);
    } catch (err) {
      if (err.code === 11000) {
        const raced = await CalorieCalculation.findOne({ athlete: req.user._id, idempotencyKey: key });
        if (raced) return res.status(200).json(raced);
      }
      throw err;
    }
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// GET /api/calorie-calculator — this athlete's saved history, newest first.
router.get('/', async (req, res) => {
  try {
    const { limit = 50, skip = 0 } = req.query;
    const limitNum = Math.min(Math.max(Number(limit) || 50, 1), 200);
    const skipNum = Math.max(Number(skip) || 0, 0);
    const history = await CalorieCalculation.find({ athlete: req.user._id })
      .sort({ savedAt: -1 })
      .skip(skipNum)
      .limit(limitNum);
    res.json(history);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
