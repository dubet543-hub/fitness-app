const router = require('express').Router();
const PreparationCalendarEntry = require('../models/PreparationCalendarEntry');
const { authenticate } = require('../middleware/auth');
const { requireCricketProfileComplete } = require('../middleware/cricketOnboarding');
const { FORMATS, weeksForPreparation, protocolFor, rowForWeek } = require('../utils/preparationCalendar');

router.use(authenticate);
router.use(requireCricketProfileComplete);

function parseDate(value, label, errors) {
  if (value === undefined || value === null) { errors.push(`${label} is required`); return null; }
  const d = new Date(value);
  if (isNaN(d.getTime())) { errors.push(`${label} is invalid`); return null; }
  return d;
}

// POST /api/preparation-calendar — saves ONE immutable history record for
// ONE format (Days or T20), for an explicit "Save" action. Idempotent per
// idempotencyKey, same convention as POST /api/motion-lab/assessments.
// weeksForPreparation/protocol/the looked-up table row are computed here,
// server-side, and frozen into the saved record — never recomputed later.
router.post('/', async (req, res) => {
  try {
    const { format, currentDate, tournamentStart, tournamentEnd, week, savedAt, idempotencyKey } = req.body;

    if (!FORMATS.includes(format)) {
      return res.status(400).json({ error: "format must be 'days' or 't20'" });
    }
    const weekNum = Number(week);
    if (!Number.isInteger(weekNum) || weekNum < 1 || weekNum > 12) {
      return res.status(400).json({ error: 'week must be an integer between 1 and 12' });
    }

    const errors = [];
    const current = parseDate(currentDate, 'currentDate', errors);
    const start = parseDate(tournamentStart, 'tournamentStart', errors);
    // End date is display/warning-only — optional, never used in any formula.
    let end = null;
    if (tournamentEnd !== undefined && tournamentEnd !== null) {
      end = parseDate(tournamentEnd, 'tournamentEnd', errors);
    }
    if (errors.length) return res.status(400).json({ error: errors.join('; ') });

    if (typeof idempotencyKey !== 'string' || !idempotencyKey.trim() || idempotencyKey.length > 128) {
      return res.status(400).json({ error: 'Invalid or missing idempotencyKey' });
    }
    const key = idempotencyKey.trim();

    const parsedSavedAt = savedAt ? new Date(savedAt) : new Date();
    if (isNaN(parsedSavedAt.getTime())) {
      return res.status(400).json({ error: 'Invalid savedAt timestamp' });
    }

    const existing = await PreparationCalendarEntry.findOne({ athlete: req.user._id, idempotencyKey: key });
    if (existing) return res.status(200).json(existing);

    const weeks = weeksForPreparation(current, start);
    const protocol = protocolFor(weeks);
    const row = rowForWeek(format, weekNum);
    if (!row) return res.status(400).json({ error: `No table row for week ${weekNum}` });

    try {
      const entry = await PreparationCalendarEntry.create({
        athlete: req.user._id,
        format,
        savedAt: parsedSavedAt,
        currentDate: current,
        tournamentStart: start,
        tournamentEnd: end,
        week: weekNum,
        weeksForPreparation: weeks,
        protocol,
        row: { phase: row.phase, volume: row.volume, gymIntensity: row.gymIntensity, focus: row.focus },
        idempotencyKey: key,
      });
      return res.status(201).json(entry);
    } catch (err) {
      if (err.code === 11000) {
        const raced = await PreparationCalendarEntry.findOne({ athlete: req.user._id, idempotencyKey: key });
        if (raced) return res.status(200).json(raced);
      }
      throw err;
    }
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// GET /api/preparation-calendar — this athlete's saved history, newest
// first. ?format=days|t20 filters to one format (Days/T20 history is
// always kept, queried and paginated independently).
router.get('/', async (req, res) => {
  try {
    const { format, limit = 50, skip = 0 } = req.query;
    if (format !== undefined && !FORMATS.includes(format)) {
      return res.status(400).json({ error: 'Unsupported format filter' });
    }
    const limitNum = Math.min(Math.max(Number(limit) || 50, 1), 200);
    const skipNum = Math.max(Number(skip) || 0, 0);

    const query = { athlete: req.user._id };
    if (format) query.format = format;

    const history = await PreparationCalendarEntry.find(query)
      .sort({ savedAt: -1 })
      .skip(skipNum)
      .limit(limitNum);
    res.json(history);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
