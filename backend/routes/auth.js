const router = require('express').Router();
const jwt    = require('jsonwebtoken');
const crypto = require('crypto');
const bcrypt = require('bcryptjs');
const User    = require('../models/User');
const OtpCode = require('../models/OtpCode');
const AppSettings = require('../models/AppSettings');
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

// Step 22 — every sign-in/sign-up route returns the same shape, now
// including profileComplete (always recomputed from the document itself —
// see User.cricketProfileComplete) so the Flutter app can decide whether
// to show the mandatory Cricket Player Details gate immediately, without a
// second round-trip to /me. cricketProfile is included too so an existing,
// partially-filled profile can be prefilled right away (Phase 3.3).
//
// profileComplete is forced to `true` while the rollout gate
// (AppSettings 'cricketOnboarding'.cricketOnboardingGateEnabled) is off —
// the default — so shipping this feature changes nothing for any account
// until an operator deliberately turns it on. An athlete's real
// cricketProfile data is still saved/returned either way; only the
// "you must complete this before continuing" gate itself is switched off.
const userPayload = async (user) => {
  const settings = await AppSettings.cricketOnboarding();
  return {
    id: user._id, name: user.name, email: user.email, role: user.role, photoUrl: user.photoUrl,
    sport: user.sport,
    profileComplete: settings.cricketOnboardingGateEnabled ? user.cricketProfileComplete() : true,
    cricketProfile: user.cricketProfile || null,
  };
};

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

    res.status(201).json({ token: sign(user), user: await userPayload(user) });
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

    res.json({ token: sign(user), user: await userPayload(user) });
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

      res.json({ token: sign(user), user: await userPayload(user) });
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

    res.json({ token: sign(user), user: await userPayload(user) });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// Step 22 — PUT /api/auth/cricket-profile: saves the mandatory Cricket
// Player Details collected right after login/registration. Always
// authenticated against the CALLER's own account (req.user._id) — there is
// no athleteId in the body or URL, so one player can never write another's
// profile (same ownership pattern as every other athlete-facing route in
// this codebase, e.g. routes/motionLab.js).
//
// Validates the full set every time, rather than accepting partial
// updates: the mandatory-onboarding form always submits every required
// field at once, and requiring all of them on every call means there is
// no window where a half-written cricketProfile could be read back as
// "saved" by another request racing this one.
router.put('/cricket-profile', authenticate, async (req, res) => {
  try {
    const body = req.body || {};
    const errors = {};

    const fullName = typeof body.fullName === 'string' ? body.fullName.trim() : '';
    if (!fullName) errors.fullName = 'Full name is required';

    let dateOfBirth = null;
    if (!body.dateOfBirth) {
      errors.dateOfBirth = 'Date of birth is required';
    } else {
      dateOfBirth = new Date(body.dateOfBirth);
      const now = new Date();
      if (Number.isNaN(dateOfBirth.getTime())) {
        errors.dateOfBirth = 'Date of birth is not a valid date';
      } else if (dateOfBirth > now) {
        errors.dateOfBirth = 'Date of birth cannot be in the future';
      } else if (User.ageOn(dateOfBirth, now) > 100) {
        errors.dateOfBirth = 'Date of birth is not plausible';
      }
    }

    const mobileDigits = typeof body.mobileNumber === 'string' ? body.mobileNumber.replace(/[^0-9]/g, '') : '';
    if (!body.mobileNumber || mobileDigits.length < 7 || mobileDigits.length > 15) {
      errors.mobileNumber = 'A valid mobile number is required';
    }

    const city = typeof body.city === 'string' ? body.city.trim() : '';
    if (!city) errors.city = 'City is required';

    const state = typeof body.state === 'string' ? body.state.trim() : '';
    if (!state) errors.state = 'State is required';

    if (!User.CRICKET_ROLES.includes(body.primaryRole)) {
      errors.primaryRole = `Player role must be one of: ${User.CRICKET_ROLES.join(', ')}`;
    }
    if (!User.BATTING_STYLES.includes(body.battingStyle)) {
      errors.battingStyle = `Batting style must be one of: ${User.BATTING_STYLES.join(', ')}`;
    }
    if (!User.BOWLING_STYLES.includes(body.bowlingStyle)) {
      errors.bowlingStyle = `Bowling style must be one of: ${User.BOWLING_STYLES.join(', ')}`;
    }
    if (!User.PLAYING_LEVELS.includes(body.playingLevel)) {
      errors.playingLevel = `Playing level must be one of: ${User.PLAYING_LEVELS.join(', ')}`;
    }

    // Optional fields — validated only when actually provided.
    if (body.gender !== undefined && body.gender !== null && body.gender !== '' && !User.GENDERS.includes(body.gender)) {
      errors.gender = `Gender must be one of: ${User.GENDERS.join(', ')}`;
    }
    if (body.dominantHand !== undefined && body.dominantHand !== null && body.dominantHand !== '' && !User.DOMINANT_HANDS.includes(body.dominantHand)) {
      errors.dominantHand = `Dominant hand must be one of: ${User.DOMINANT_HANDS.join(', ')}`;
    }
    let yearsOfExperience;
    if (body.yearsOfExperience !== undefined && body.yearsOfExperience !== null && body.yearsOfExperience !== '') {
      yearsOfExperience = Number(body.yearsOfExperience);
      if (!Number.isFinite(yearsOfExperience) || yearsOfExperience < 0 || yearsOfExperience > 100) {
        errors.yearsOfExperience = 'Years of experience must be a number between 0 and 100';
      }
    }

    if (body.privacyAcknowledged !== true) {
      errors.privacyAcknowledged = 'You must accept the privacy policy to continue';
    }
    // Minor/guardian-consent check only runs once dateOfBirth itself is
    // valid — an invalid date already blocks saving via errors.dateOfBirth
    // above, so this never masks that error with a confusing second one.
    if (!errors.dateOfBirth && dateOfBirth && User.ageOn(dateOfBirth) < 18 && body.guardianConsentAcknowledged !== true) {
      errors.guardianConsentAcknowledged = 'Guardian consent is required for players under 18';
    }

    if (Object.keys(errors).length > 0) {
      return res.status(400).json({ error: 'Please correct the highlighted fields', fields: errors });
    }

    const user = await User.findById(req.user._id);
    if (!user) return res.status(404).json({ error: 'User not found' });

    user.cricketProfile = {
      fullName, dateOfBirth, mobileNumber: body.mobileNumber.trim(), city, state,
      gender: body.gender || undefined,
      primaryRole: body.primaryRole,
      battingStyle: body.battingStyle,
      bowlingStyle: body.bowlingStyle,
      dominantHand: body.dominantHand || undefined,
      playingLevel: body.playingLevel,
      yearsOfExperience,
      clubAcademyName: typeof body.clubAcademyName === 'string' ? body.clubAcademyName.trim() || undefined : undefined,
      privacyAcknowledged: true,
      guardianConsentAcknowledged: body.guardianConsentAcknowledged === true,
      updatedAt: new Date(),
    };
    await user.save();

    res.json({ user: await userPayload(user) });
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// GET /api/auth/me  — return current user
//
// Step 22 fix: this used to be `res.json(req.user)` — the raw Mongoose
// document, which serializes with Mongo's native `_id`, not `id`. Every
// other auth response in this file already used userPayload() (`id`, not
// `_id`), so ApiService.verifyToken()'s ApiUser.fromJson(json['id'] as
// String) was throwing on every call to this endpoint — silently caught
// by auth_screen.dart's _restoreSession(), which falls back to the
// locally cached user instead. That fallback happened to look like a
// working session restore, but it meant the "is this token still actually
// valid against the backend" check never really ran, and — critical for
// Step 22 — a fresh server-computed profileComplete could never reach the
// app this way either. Same shape as every other endpoint now.
router.get('/me', authenticate, async (req, res) => {
  res.json(await userPayload(req.user));
});

// PATCH /api/auth/me  — update own profile (name, sport)
//
// Step 22 fix: used to return a flat, hand-picked shape that omitted
// profileComplete/cricketProfile entirely. ApiService.updateProfile()
// feeds this response straight into ApiUser.fromJson() and then
// saveUser() — so editing just a name or sport was silently wiping the
// cached profileComplete/cricketProfile back to their defaults (false /
// null) on every save, which would have reopened the mandatory-onboarding
// gate for an already-completed profile. userPayload() keeps the same
// flat shape (not the {user:...} wrapper PUT /cricket-profile uses) since
// that's what the existing Flutter call site already expects.
router.patch('/me', authenticate, async (req, res) => {
  try {
    const { name, sport } = req.body;
    const user = await User.findById(req.user._id);
    if (!user) return res.status(404).json({ error: 'User not found' });
    if (name !== undefined)  user.name  = String(name).trim();
    if (sport !== undefined) user.sport = String(sport).trim();
    await user.save();
    res.json(await userPayload(user));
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
