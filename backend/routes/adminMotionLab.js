const router = require('express').Router();
const MotionLabAssessment = require('../models/MotionLabAssessment');
const { TOOLS, isLegacyAssessment } = require('../utils/motionLab');

// Mounted inside routes/admin.js, so authenticate + requireAdmin already ran.
//
// Read-only mirror of the athlete-facing GET /api/motion-lab/assessments
// (routes/motionLab.js), scoped to an admin-specified athlete instead of
// req.user — admins can view any athlete's history, never write or delete
// assessment data through this route.

// GET /api/admin/athletes/:id/motion-lab?tool=posture&limit=50&skip=0
router.get('/athletes/:id/motion-lab', async (req, res) => {
  try {
    const { tool, limit = 50, skip = 0 } = req.query;
    if (tool !== undefined && !TOOLS.includes(tool)) {
      return res.status(400).json({ error: 'Unsupported tool filter' });
    }
    const limitNum = Math.min(Math.max(Number(limit) || 50, 1), 200);
    const skipNum = Math.max(Number(skip) || 0, 0);

    const query = { athlete: req.params.id };
    if (tool) query.tool = tool;

    const assessments = await MotionLabAssessment.find(query)
      .sort({ assessedAt: -1 })
      .skip(skipNum)
      .limit(limitNum)
      .select('-__v');

    // isLegacy is derived, not stored — compute it here so the admin
    // frontend never has to re-implement the "no algorithmVersion" rule.
    res.json(assessments.map((a) => ({ ...a.toObject(), isLegacy: isLegacyAssessment(a) })));
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
