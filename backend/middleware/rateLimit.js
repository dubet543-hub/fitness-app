// Rate limiting for authentication endpoints — Step 19C.9.
//
// Keying: login and OTP verification are keyed by (IP, email) rather than
// IP alone. Many real users share a carrier-grade NAT IP on mobile
// networks — a pure-IP limit would let one person's failed login attempts
// lock out everyone else behind the same IP, which is exactly the
// "permanently locking out legitimate athletes" outcome this is supposed
// to avoid. Keying by the pair still fully stops brute-forcing any single
// account from any single IP, which is the actual threat. Registration and
// OTP request are kept IP-only: a real user registers once, so there's no
// "many different legitimate users, one shared account" case to protect
// there, and IP-only is what stops a burst of fake-account creation or
// email-bombing across many different addresses from one source.
//
// This backend's existing OTP mechanism already has its own, independent,
// per-email throttling (OTP_RESEND_MS, 60s between sends) and brute-force
// cap (OTP_MAX_ATTEMPTS, 5 wrong guesses deletes the code) in routes/auth.js
// — these limiters are a second, IP-aware layer on top, not a replacement.
//
// Store: in-memory (express-rate-limit's default). This backend's Render
// plan (render.yaml: `plan: free`) runs a single instance, so an in-memory
// counter is fully effective today — there is no second instance for state
// to be inconsistent across. If this is ever scaled to multiple instances,
// an in-memory store would silently stop being globally effective (each
// instance would count independently, multiplying the real limit by the
// instance count) — at that point a shared store (e.g. Redis, via
// rate-limit-redis) becomes a hard requirement, not an optimisation. This
// is flagged here deliberately rather than assumed away.

const rateLimit = require('express-rate-limit');

// Never reveals which specific check failed, or whether a given account
// exists — the same generic message and status for every limiter below.
// express-rate-limit's standardHeaders:true already sets RateLimit-* and
// Retry-After response headers automatically.
function tooManyRequests(req, res) {
  res.status(429).json({ error: 'Too many requests. Please wait and try again.' });
}

function emailKey(req) {
  const email = String(req.body?.email || '').trim().toLowerCase();
  // req.ip reflects the real client address only because server.js sets
  // `trust proxy` to exactly 1 (Render's single edge hop) — see that
  // file's comment. Falling back to req.ip alone (no email in the body
  // yet, e.g. a malformed request) still rate-limits something sane.
  return email ? `${req.ip}:${email}` : req.ip;
}

const commonOptions = { standardHeaders: true, legacyHeaders: false, handler: tooManyRequests };

// Classic brute-force target. 10 attempts per 15 minutes per (IP, email) —
// generous enough that a real user fumbling their password a few times in
// a row is never affected, tight enough that online credential-guessing
// against any one account is impractical. (bcrypt's cost factor already
// makes OFFLINE brute-forcing of a stolen hash slow; this stops the
// ONLINE guessing vector specifically.)
const loginLimiter = rateLimit({
  windowMs: 15 * 60 * 1000, limit: 10, keyGenerator: emailKey, ...commonOptions,
});

// One real signup per person is the expected volume — a much tighter,
// IP-only limit stops automated mass account creation without ever
// affecting a genuine user signing up once.
const registerLimiter = rateLimit({
  windowMs: 60 * 60 * 1000, limit: 5, ...commonOptions,
});

// This endpoint sends an email — the IP limit exists to stop someone from
// email-bombing many different addresses from one source, on top of the
// existing per-email 60s resend throttle already in routes/auth.js.
const otpRequestLimiter = rateLimit({
  windowMs: 15 * 60 * 1000, limit: 8, ...commonOptions,
});

// A 6-digit OTP has only 1,000,000 possibilities; routes/auth.js already
// caps guesses per-code at 5 before deleting it, but that cap resets with
// every fresh code — this IP+email layer bounds the overall guessing rate
// across repeated fresh codes too.
const otpVerifyLimiter = rateLimit({
  windowMs: 15 * 60 * 1000, limit: 10, keyGenerator: emailKey, ...commonOptions,
});

// Authenticated (a valid JWT is already required), but still
// password-sensitive — bounds how fast a compromised-but-valid session
// could be used to brute-force the account's CURRENT password via this
// endpoint. Keyed by the authenticated user id (set by this point in the
// middleware chain — see routes/auth.js), not email or IP, since the
// caller's identity is already verified here.
const changePasswordLimiter = rateLimit({
  windowMs: 15 * 60 * 1000, limit: 10,
  keyGenerator: (req) => String(req.user?._id || req.ip),
  ...commonOptions,
});

// Federated sign-in (Google/Apple) requires a cryptographically valid,
// provider-signed token, so brute-forcing isn't a realistic concern here —
// this is a lighter, IP-only limiter purely for volume/DoS defense-in-depth.
const federatedLimiter = rateLimit({
  windowMs: 15 * 60 * 1000, limit: 20, ...commonOptions,
});

module.exports = {
  loginLimiter,
  registerLimiter,
  otpRequestLimiter,
  otpVerifyLimiter,
  changePasswordLimiter,
  federatedLimiter,
};
