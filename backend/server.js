require('dotenv').config();
const express = require('express');
const mongoose = require('mongoose');
const cors = require('cors');
const helmet = require('helmet');
const path = require('path');

const app = express();

// Trusts exactly ONE hop in front of this server — Render's own edge proxy,
// which is the only thing between this process and the internet (see
// render.yaml). This is what makes req.ip (and the rate limiters in
// middleware/rateLimit.js, which key on it) reflect the real client address
// Render observed, rather than Render's own proxy IP for every request.
// Deliberately a bounded number, not `true` (which would trust the ENTIRE
// X-Forwarded-For chain, letting a client forge its own apparent IP by
// sending its own X-Forwarded-For header — exactly what "do not blindly
// enable broad trust proxy settings" warns against).
app.set('trust proxy', 1);

// ── Middleware ─────────────────────────────────────────────────────────────────
app.use(helmet({ contentSecurityPolicy: false }));
app.use(cors({
  // Trim whitespace and drop empties/trailing slashes so a stray space or "/"
  // in CORS_ORIGINS doesn't silently break cross-origin requests.
  origin: (process.env.CORS_ORIGINS || 'http://localhost:3000')
    .split(',')
    .map((o) => o.replace(/\s+/g, '').replace(/\/$/, '')) // strip ALL whitespace (incl. pasted newlines) + trailing slash
    .filter(Boolean),
  credentials: true,
}));
app.use(express.json());

// Lightweight API request log — helps confirm device connectivity / sync.
app.use('/api', (req, res, next) => {
  const ip = req.headers['x-forwarded-for'] || req.socket.remoteAddress;
  res.on('finish', () => {
    console.log(`[api] ${new Date().toLocaleTimeString()} ${req.method} ${req.originalUrl} → ${res.statusCode} (${ip})`);
  });
  next();
});

app.use(express.static(path.join(__dirname, 'public')));

// ── Routes ─────────────────────────────────────────────────────────────────────
app.use('/api/auth', require('./routes/auth'));
app.use('/api/sessions', require('./routes/sessions'));
app.use('/api/body-composition', require('./routes/bodyComposition'));
app.use('/api/calorie-calculator', require('./routes/calorieCalculator'));
app.use('/api/preparation-calendar', require('./routes/preparationCalendar'));
app.use('/api/subscription', require('./routes/subscription'));
app.use('/api/admin', require('./routes/admin'));
app.use('/api/app-version', require('./routes/appVersion'));
// Motion Lab (Step 19C.2/19C.3) — implemented and tested, including
// server-side release-holdback, subscription and 14-day cooldown
// enforcement, but still deliberately NOT wired into the live server by
// default. Reason: every athlete's MotionLabCooldown state starts empty on
// this collection, so turning this on today would silently grant a fresh
// cooldown to anyone who already has local (on-device) Motion Lab history —
// see Step 19C.3's report for the required migration step before this may
// ever be set in the real deployment.
if (process.env.ENABLE_MOTION_LAB_API === 'true') {
  app.use('/api/motion-lab', require('./routes/motionLab'));
}

// Public legal pages (hosted URLs for the app stores) — before the SPA catch-all
app.use('/', require('./routes/legal'));

// SPA catch-all — serve React's index.html for any non-API route
app.get('*', (_, res) => res.sendFile(path.join(__dirname, 'public', 'index.html')));

// ── Global error handler ───────────────────────────────────────────────────────
app.use((err, req, res, _next) => {
  console.error(err);
  res.status(err.status || 500).json({ error: err.message || 'Internal server error' });
});

// ── Start ──────────────────────────────────────────────────────────────────────
const PORT = process.env.PORT || 3000;

// Step 19C.14 Phase 3 — staging and production are separated purely by
// configuration (no separate code path exists, or should exist — see
// STAGING.md), so the only way to actually VERIFY at a glance that a
// running process is pointed where it's supposed to be is to make the
// active database and feature flags impossible to miss in its own logs.
// Never logs MONGODB_URI itself (it carries credentials) — only the
// database name parsed out of it, which is exactly what distinguishes a
// staging run from production.
function logActiveEnvironment() {
  const uri = process.env.MONGODB_URI || '';
  const dbNameMatch = uri.match(/\/([^/?]+)(\?|$)/);
  const dbName = dbNameMatch ? dbNameMatch[1] : '(unknown — check MONGODB_URI)';
  console.log(`✓ Database: ${dbName}`);
  console.log(`✓ Motion Lab API: ${process.env.ENABLE_MOTION_LAB_API === 'true' ? 'ENABLED' : 'disabled'}`);
  console.log(`✓ Motion Lab migration endpoint: ${process.env.ENABLE_MOTION_LAB_MIGRATION === 'true' ? 'ENABLED' : 'disabled'}`);
}

mongoose.connect(process.env.MONGODB_URI)
  .then(async () => {
    console.log('✓ MongoDB connected');
    logActiveEnvironment();
    await require('./utils/seedAdmin').seedAdmin();
    await require('./utils/entitlements').seedBilling();

    const server = app.listen(PORT, '::', () => console.log(`✓ Server running → port ${PORT} (dual-stack IPv4 + IPv6, reachable on your LAN)`));

    // Friendly message instead of an unhandled 'error' crash when the port is taken.
    server.on('error', (err) => {
      if (err.code === 'EADDRINUSE') {
        console.error(`✗ Port ${PORT} is already in use — another instance is still running. Free it with: lsof -ti:${PORT} | xargs kill`);
        process.exit(1);
      }
      throw err;
    });

    // Release the port on shutdown/restart so stale instances don't pile up.
    // SIGUSR2 is what nodemon sends on restart; SIGINT/SIGTERM cover Ctrl+C and kill.
    const shutdown = (signal) => () => {
      console.log(`\n${signal} received — shutting down gracefully`);
      server.close(() => {
        mongoose.connection.close(false).finally(() => process.exit(0));
      });
    };
    process.once('SIGINT', shutdown('SIGINT'));
    process.once('SIGTERM', shutdown('SIGTERM'));
    process.once('SIGUSR2', () => {
      server.close(() => {
        mongoose.connection.close(false).finally(() => process.kill(process.pid, 'SIGUSR2'));
      });
    });
  })
  .catch(err => {
    console.error('✗ MongoDB connection failed:', err.message);
    process.exit(1);
  });
