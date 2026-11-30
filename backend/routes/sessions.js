const router          = require('express').Router();
const TrainingSession = require('../models/TrainingSession');
const { authenticate } = require('../middleware/auth');
const { requireFeature } = require('../middleware/entitlements');
const { requireCricketProfileComplete } = require('../middleware/cricketOnboarding');

router.use(authenticate);
router.use(requireCricketProfileComplete);
// Sessions carry the workload, recovery, and load-modulation data — all part
// of the base plan, so holding any one of those features unlocks the API.
router.use(requireFeature('workload_monitoring', 'recovery', 'load_modulation'));

// POST /api/sessions  — log a new session
router.post('/', async (req, res) => {
  try {
    const session = await TrainingSession.create({
      ...req.body,
      athlete: req.user._id,
    });
    res.status(201).json(session);
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// GET /api/sessions  — own sessions (with optional date filters)
router.get('/', async (req, res) => {
  try {
    const { from, to, date, limit = 100, skip = 0 } = req.query;
    const query = { athlete: req.user._id };

    if (date) {
      const d    = new Date(date);
      const next = new Date(d);
      next.setDate(next.getDate() + 1);
      query.date = { $gte: d, $lt: next };
    } else {
      if (from || to) query.date = {};
      if (from) query.date.$gte = new Date(from);
      if (to)   query.date.$lte = new Date(to);
    }

    const sessions = await TrainingSession.find(query)
      .sort({ date: -1 })
      .skip(Number(skip))
      .limit(Number(limit));

    res.json(sessions);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// GET /api/sessions/bowling-stats?from=<ISO instant>&to=<ISO instant>
//
// Dashboard Bowling Statistics — total balls bowled, equivalent overs, and
// session count over an athlete-chosen date range. Mounted ahead of
// GET /:id so Express doesn't swallow "bowling-stats" as an :id param.
//
// `from`/`to` are taken as exact instants, not bare calendar dates — the
// client is expected to have already converted its own local "start of
// day"/"end of day" into these before calling (same division of
// responsibility as every session already being saved as
// `now.toUtc().toIso8601String()`, Date objects compared here are query-
// side only, no new timezone logic invented on this side).
//
// Server-side MongoDB aggregation (not fetch-everything-then-sum in Node)
// so this stays bounded for a long history. A session counts as a
// "bowling session" if the main OR sub skill component was bowling
// (skillTypes/skillSubTypes stored lowercase by the current app, but
// matched case-insensitively — see Step 23 report — since existing seed/
// historical data used "Bowling" capitalised); ballsBowled/subBallsBowled
// are summed independently of which component was bowling, so a legacy
// record's sub ball count is never silently dropped.
router.get('/bowling-stats', async (req, res) => {
  try {
    const { from, to } = req.query;
    if (!from || !to) {
      return res.status(400).json({ error: 'from and to are required' });
    }
    const fromDate = new Date(from);
    const toDate = new Date(to);
    if (Number.isNaN(fromDate.getTime()) || Number.isNaN(toDate.getTime())) {
      return res.status(400).json({ error: 'from and to must be valid dates' });
    }
    if (toDate < fromDate) {
      return res.status(400).json({ error: 'to cannot be before from' });
    }

    const bowlingRegex = /^bowling$/i;
    const [result] = await TrainingSession.aggregate([
      {
        $match: {
          athlete: req.user._id,
          date: { $gte: fromDate, $lte: toDate },
          hasSkill: true,
          $or: [
            { skillTypes: { $in: [bowlingRegex] } },
            { skillSubTypes: { $in: [bowlingRegex] } },
          ],
        },
      },
      {
        $group: {
          _id: null,
          totalBalls: { $sum: { $add: [{ $ifNull: ['$ballsBowled', 0] }, { $ifNull: ['$subBallsBowled', 0] }] } },
          sessionCount: { $sum: 1 },
        },
      },
    ]);

    const totalBalls = result?.totalBalls || 0;
    const sessionCount = result?.sessionCount || 0;
    // Cricket notation: the fractional part is REMAINDER BALLS (0-5), not a
    // decimal fraction of 6 — 25 balls is "4.1" overs (4 full overs, 1
    // ball), never "4.17". This is an EQUIVALENT for training-load
    // purposes only, not an official match-over count (practice
    // deliveries here are never distinguished from legal match balls).
    const wholeOvers = Math.floor(totalBalls / 6);
    const remainderBalls = totalBalls % 6;

    res.json({
      from: fromDate.toISOString(),
      to: toDate.toISOString(),
      totalBalls,
      oversWhole: wholeOvers,
      oversRemainderBalls: remainderBalls,
      oversDisplay: `${wholeOvers}.${remainderBalls}`,
      sessionCount,
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// GET /api/sessions/:id
router.get('/:id', async (req, res) => {
  try {
    const session = await TrainingSession.findOne({
      _id: req.params.id,
      athlete: req.user._id,
    });
    if (!session) return res.status(404).json({ error: 'Not found' });
    res.json(session);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// PUT /api/sessions/:id — edit an existing session
router.put('/:id', async (req, res) => {
  try {
    const session = await TrainingSession.findOne({
      _id: req.params.id, athlete: req.user._id,
    });
    if (!session) return res.status(404).json({ error: 'Not found' });
    // findOneAndUpdate would skip the pre('save') hook entirely, leaving
    // totalLoad/primaryLoad/scaledGrade/readinessPercent (and sleep metrics)
    // stuck at their pre-edit values — exactly what the home ring and every
    // other dashboard view actually reads. Going through save() instead
    // guarantees they recompute from the edited fields, same as on create.
    Object.assign(session, req.body);
    await session.save();
    res.json(session);
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// DELETE /api/sessions/:id
router.delete('/:id', async (req, res) => {
  try {
    await TrainingSession.findOneAndDelete({
      _id: req.params.id,
      athlete: req.user._id,
    });
    res.json({ message: 'Deleted' });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
