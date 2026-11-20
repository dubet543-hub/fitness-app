const router = require('express').Router();
const jwt    = require('jsonwebtoken');
const crypto = require('crypto');
const bcrypt = require('bcryptjs');
const User    = require('../models/User');
const OtpCode = require('../models/OtpCode');
const { authenticate } = require('../middleware/auth');
const { verifyIdentityToken, SocialAuthConfigError } = require('../utils/socialAuth');
const { sendOtpEmail, MailerConfigError } = require('../utils/mailer');
const { startTrial } = require('../utils/entitlements');
const {
  loginLimiter, registerLimiter, otpRequestLimiter, otpVerifyLimiter,
  changePasswordLimiter, federatedLimiter,
} = require('../middleware/rateLimit');

// Step 19C.11: embeds the user's CURRENT tokenVersion at mint time, so
// middleware/auth.js's authenticate can tell a token minted before a
// later password change from one minted after it.
const sign = (user) =>
  jwt.sign({ id: user._id, tokenVersion: user.tokenVersion ?? 0 }, process.env.JWT_SECRET, {
    expiresIn: process.env.JWT_EXPIRES_IN || '7d',
  });

// POST /api/auth/register  — public self-signup (creates an athlete account)
router.post('/register', registerLimiter, async (req, res) => {
  try {
    const { name, email, password, sport } = req.body;
    if (!name || !email || !password)
      return res.status(400).json({ error: 'Name, email and password are required' });
    if (String(password).length < 6)
      return res.status(400).json({ error: 'Password must be at least 6 characters' });

    const normEmail = String(email).toLowerCase().trim();
    const exists = await User.findOne({ email: normEmail });
    if (exists) return res.status(409).json({ error: 'Email already registered' });

    // Public signups are always athletes; admin role is only seeded/assigned server-side.
    const user = await User.create({
      name: String(name).trim(),
      email: normEmail,
      password,          // hashed by the User model pre-save hook
      sport: sport ? String(sport).trim() : undefined,
      role: 'athlete',
    });
    await startTrial(user._id); // every new user gets the free month

    res.status(201).json({
      token: sign(user),
      user:  { id: user._id, name: user.name, email: user.email, role: user.role, photoUrl: user.photoUrl },
    });
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// POST /api/auth/login  — web email + password
router.post('/login', loginLimiter, async (req, res) => {
  try {
    const { email, password } = req.body;
    if (!email || !password)
      return res.status(400).json({ error: 'Email and password required' });

    const user = await User.findOne({ email });
    if (!user || !(await user.comparePassword(password)))
      return res.status(401).json({ error: 'Invalid credentials' });

    if (!user.active)
      return res.status(403).json({ error: 'Account deactivated. Contact admin.' });

    res.json({
      token: sign(user),
      user:  { id: user._id, name: user.name, email: user.email, role: user.role, photoUrl: user.photoUrl },
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// ── Federated sign-in (Google / Apple) ──────────────────────────────────────
//
// The app sends the provider's signed identity token; the signature, issuer,
// audience, and expiry are all checked in utils/socialAuth before any claim is
// trusted. Accounts are created on first sign-in, matching the public
// self-signup at /register.

/// Links a verified provider identity to a user, creating one if this is their
/// first sign-in.
///
/// Matched *only* on the provider subject — never on the email. Registration is
/// public and addresses are never verified, so adopting an existing account
/// because the addresses happen to match would let anyone take over an account
/// by registering under someone else's address first (or vice versa). An email
/// already in use therefore fails rather than silently merging.
async function upsertFederatedUser({ provider, subject, email, name, photoUrl }) {
  const idField = provider === 'apple' ? 'appleId' : 'googleId';

  let user = await User.findOne({ [idField]: subject });

  if (!user) {
    if (email && await User.exists({ email: email.toLowerCase() })) {
      const err = new Error('EMAIL_IN_USE');
      err.emailInUse = true;
      throw err;
    }
    // Apple only returns the display name on the very first authorisation, and
    // omits it entirely for Hide My Email users who edited it away.
    user = new User({
      name:  name || email?.split('@')[0] || 'Athlete',
      email: email?.toLowerCase(),
      [idField]: subject,
      photoUrl,
    });
  } else if (!user.photoUrl && photoUrl) {
    user.photoUrl = photoUrl;
  }
  const isNew = user.isNew;
  await user.save();
  if (isNew) await startTrial(user._id); // first social sign-in gets the free month too
  return user;
}

function federatedRoute(provider) {
  return async (req, res) => {
    try {
      const token = req.body.idToken || req.body.identityToken;
      const payload = await verifyIdentityToken(provider, token);

      // Apple sends no email once the user has authorised before, so fall back
      // to whatever is already stored against this Apple ID.
      const user = await upsertFederatedUser({
        provider,
        subject:  payload.sub,
        email:    payload.email,
        name:     req.body.name || payload.name,
        photoUrl: payload.picture,
      });

      if (!user.active)
        return res.status(403).json({ error: 'Account deactivated. Contact admin.' });
      if (!user.email)
        return res.status(400).json({ error: 'No email address available for this account.' });

      res.json({
        token: sign(user),
        user:  { id: user._id, name: user.name, email: user.email, role: user.role, photoUrl: user.photoUrl },
      });
    } catch (err) {
      // A missing client-ID list is our problem, not the caller's. Log which
      // variable is unset; tell the client only that it is unavailable.
      if (err instanceof SocialAuthConfigError) {
        console.error(`[auth] ${err.message}`);
        return res.status(503).json({
          error: `${provider === 'apple' ? 'Apple' : 'Google'} sign-in is not available right now.`,
        });
      }
      // A token that fails verification is a rejected sign-in, not a server
      // fault — never leak the reason back to the caller.
      if (/token|key|audience|issuer|jwt|verified|subject/i.test(err.message)) {
        console.warn(`[auth] rejected ${provider} sign-in: ${err.message}`);
        return res.status(401).json({ error: 'Sign-in could not be verified. Please try again.' });
      }
      // Deliberately not merged into the existing account — see
      // upsertFederatedUser. The user signs in with their password instead.
      if (err.emailInUse || err.code === 11000) {
        const label = provider === 'apple' ? 'Apple' : 'Google';
        return res.status(409).json({
          error: `An account already exists with this email address. `
               + `Sign in with your email and password, or use a different ${label} account.`,
        });
      }
      res.status(500).json({ error: err.message });
    }
  };
}

// POST /api/auth/google  — body: { idToken }
router.post('/google', federatedLimiter, federatedRoute('google'));

// POST /api/auth/apple   — body: { identityToken, name? }
router.post('/apple', federatedLimiter, federatedRoute('apple'));

// ── Email OTP sign-in / sign-up ─────────────────────────────────────────────
//
// One flow for both: requesting a code never reveals whether the address
// already has an account, and verifying it logs in if the account exists or
// creates one otherwise — the same create-on-first-sign-in behaviour as the
// federated routes above.

const OTP_TTL_MS      = 10 * 60 * 1000;
const OTP_RESEND_MS   = 60 * 1000;
const OTP_MAX_ATTEMPTS = 5;

// POST /api/auth/otp/request  — body: { email }
router.post('/otp/request', otpRequestLimiter, async (req, res) => {
  try {
    const email = String(req.body.email || '').toLowerCase().trim();
    if (!email || !email.includes('@'))
      return res.status(400).json({ error: 'A valid email address is required' });

    const existing = await OtpCode.findOne({ email });
    if (existing && Date.now() - existing.lastSentAt.getTime() < OTP_RESEND_MS)
      return res.status(429).json({ error: 'Please wait a moment before requesting another code' });

    const code = String(crypto.randomInt(0, 1_000_000)).padStart(6, '0');
    const codeHash = await bcrypt.hash(code, 10);

    await OtpCode.findOneAndUpdate(
      { email },
      { codeHash, expiresAt: new Date(Date.now() + OTP_TTL_MS), attempts: 0, lastSentAt: new Date() },
      { upsert: true }
    );

    await sendOtpEmail(email, code);
    res.json({ message: 'Code sent' });
  } catch (err) {
    if (err instanceof MailerConfigError) {
      console.error(`[auth] ${err.message}`);
      return res.status(503).json({ error: 'Email sign-in is not available right now.' });
    }
    res.status(500).json({ error: err.message });
  }
});

// POST /api/auth/otp/verify  — body: { email, code }
router.post('/otp/verify', otpVerifyLimiter, async (req, res) => {
  try {
    const email = String(req.body.email || '').toLowerCase().trim();
    const code  = String(req.body.code || '').trim();
    if (!email || !code) return res.status(400).json({ error: 'Email and code are required' });

    const otp = await OtpCode.findOne({ email });
    if (!otp || otp.expiresAt < new Date())
      return res.status(401).json({ error: 'Code is invalid or has expired. Request a new one.' });

    if (otp.attempts >= OTP_MAX_ATTEMPTS) {
      await OtpCode.deleteOne({ _id: otp._id });
      return res.status(401).json({ error: 'Too many incorrect attempts. Request a new code.' });
    }

    const matches = await bcrypt.compare(code, otp.codeHash);
    if (!matches) {
      otp.attempts += 1;
      await otp.save();
      return res.status(401).json({ error: 'Incorrect code' });
    }

    await OtpCode.deleteOne({ _id: otp._id });

    let user = await User.findOne({ email });
    if (!user) {
      user = await User.create({ name: email.split('@')[0], email, role: 'athlete' });
      await startTrial(user._id); // first sign-in gets the free month too
    }

    if (!user.active)
      return res.status(403).json({ error: 'Account deactivated. Contact admin.' });

    res.json({
      token: sign(user),
      user:  { id: user._id, name: user.name, email: user.email, role: user.role, photoUrl: user.photoUrl },
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// GET /api/auth/me  — return current user
router.get('/me', authenticate, (req, res) => {
  res.json(req.user);
});

// PATCH /api/auth/me  — update own profile (name, sport)
router.patch('/me', authenticate, async (req, res) => {
  try {
    const { name, sport } = req.body;
    const user = await User.findById(req.user._id);
    if (!user) return res.status(404).json({ error: 'User not found' });
    if (name !== undefined)  user.name  = String(name).trim();
    if (sport !== undefined) user.sport = String(sport).trim();
    await user.save();
    res.json({ id: user._id, name: user.name, email: user.email, role: user.role, sport: user.sport, photoUrl: user.photoUrl });
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// POST /api/auth/change-password
router.post('/change-password', authenticate, changePasswordLimiter, async (req, res) => {
  try {
    const { currentPassword, newPassword } = req.body;
    if (!currentPassword || !newPassword)
      return res.status(400).json({ error: 'Current and new password are required' });
    if (String(newPassword).length < 6)
      return res.status(400).json({ error: 'New password must be at least 6 characters' });

    const user = await User.findById(req.user._id); // includes password hash
    if (!user || !(await user.comparePassword(currentPassword)))
      return res.status(401).json({ error: 'Current password is incorrect' });

    user.password = newPassword; // re-hashed by the pre-save hook
    await user.save();

    // Step 19C.12: tokenVersion is incremented via an atomic $inc, as its
    // own, separate update — not a read-then-write (user.tokenVersion++;
    // save()). A plain read-modify-write has a real race under truly
    // concurrent requests (two password-change calls both reading the
    // same starting value and writing the same incremented result loses
    // one of the two increments). $inc is applied atomically by MongoDB
    // itself regardless of ordering, so N concurrent requests always
    // produce exactly N increments. passwordChangedAt is the exact,
    // un-backdated instant of this change — see middleware/auth.js for
    // why no backdating margin is needed (or safe) any more.
    const updated = await User.findByIdAndUpdate(
      user._id,
      { $inc: { tokenVersion: 1 }, $set: { passwordChangedAt: new Date() } },
      { new: true },
    );

    // The CURRENT request's own token was minted with the now-stale
    // tokenVersion too — without a fresh one, this device would be
    // unexpectedly signed out on its very next request, right after the
    // user successfully changed their own password. Mint and return a new
    // one, carrying the just-incremented version, so this session keeps
    // working; every OTHER device/session is correctly signed out and
    // must re-authenticate.
    res.json({ message: 'Password updated', token: sign(updated) });
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// DELETE /api/auth/me/data — erase recorded training data, keep the account.
router.delete('/me/data', authenticate, async (req, res) => {
  try {
    const id = req.user._id;
    const TrainingSession = require('../models/TrainingSession');
    const BodyComposition = require('../models/BodyComposition');
    await Promise.all([
      TrainingSession.deleteMany({ athlete: id }),
      BodyComposition.deleteMany({ athlete: id }),
    ]);
    res.json({ message: 'Data deleted' });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// DELETE /api/auth/me  — permanently delete own account + data
router.delete('/me', authenticate, async (req, res) => {
  try {
    const id = req.user._id;
    const TrainingSession = require('../models/TrainingSession');
    const BodyComposition = require('../models/BodyComposition');
    await Promise.all([
      TrainingSession.deleteMany({ athlete: id }),
      BodyComposition.deleteMany({ athlete: id }),
      User.findByIdAndDelete(id),
    ]);
    res.json({ message: 'Account deleted' });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
