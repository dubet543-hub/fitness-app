const mongoose = require('mongoose');
const bcrypt = require('bcryptjs');

// Step 22 — Cricket Player Details. Controlled vocabularies, shared between
// this model's schema validation and routes/auth.js's PUT /cricket-profile
// handler, so the two can never silently drift apart.
const CRICKET_ROLES = ['Batsman', 'Bowler', 'All-Rounder', 'Wicketkeeper-Batsman'];
const BATTING_STYLES = ['Right-Handed', 'Left-Handed'];
const BOWLING_STYLES = [
  'Right-Arm Fast', 'Right-Arm Medium', 'Left-Arm Fast', 'Left-Arm Medium',
  'Right-Arm Off Spin', 'Right-Arm Leg Spin', 'Left-Arm Orthodox Spin', 'Left-Arm Wrist Spin',
  'Does Not Bowl',
];
const PLAYING_LEVELS = ['Beginner', 'School', 'Academy/Club', 'District', 'State', 'National', 'Professional'];
const GENDERS = ['Male', 'Female', 'Other', 'Prefer not to say'];
const DOMINANT_HANDS = ['Right', 'Left'];

// A player is legally a minor on the date they complete this profile only
// if they're under 18 as of *that* date — computed from dateOfBirth, never
// trusted from the client.
const MINOR_AGE_CUTOFF = 18;

function ageOn(dateOfBirth, now = new Date()) {
  const dob = new Date(dateOfBirth);
  let age = now.getFullYear() - dob.getFullYear();
  const beforeBirthdayThisYear =
    now.getMonth() < dob.getMonth() ||
    (now.getMonth() === dob.getMonth() && now.getDate() < dob.getDate());
  if (beforeBirthdayThisYear) age -= 1;
  return age;
}

const userSchema = new mongoose.Schema({
  name:      { type: String, required: true, trim: true },
  email:     { type: String, required: true, unique: true, lowercase: true, trim: true },
  password:  { type: String },
  role:      { type: String, enum: ['admin', 'athlete'], default: 'athlete' },
  sport:     { type: String, trim: true },
  photoUrl:  { type: String },

  // Federated identities. Keyed on the provider's stable subject rather than
  // the email: Apple's "Hide My Email" hands out a per-app relay address, and a
  // user can change the address on their Google account at any time.
  googleId:  { type: String, index: { unique: true, sparse: true } },
  appleId:   { type: String, index: { unique: true, sparse: true } },
  active:    { type: Boolean, default: true },
  createdBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
  createdAt: { type: Date, default: Date.now },

  // Step 19C.11: incremented on a password change (routes/auth.js's
  // /change-password) to invalidate every OTHER already-issued token for
  // this user immediately — they each carry the tokenVersion that was
  // current when THEY were minted, and middleware/auth.js's authenticate
  // rejects any token whose tokenVersion no longer matches. A token minted
  // before this field existed carries no tokenVersion claim at all and is
  // deliberately exempt from this check (see that middleware's own
  // comment) — this is what makes the change backward-compatible: no
  // currently-active session is invalidated by this field's addition
  // alone, only by a FUTURE password change.
  tokenVersion: { type: Number, default: 0 },

  // Step 19C.12, Phase D: closes a real gap in the tokenVersion check
  // above — a token minted BEFORE tokenVersion existed carries no claim at
  // all, so comparing tokenVersion can never invalidate it, even after a
  // password change. It would stay valid, unaffected, until it naturally
  // expired (up to JWT_EXPIRES_IN after it was minted). This field closes
  // that gap uniformly for BOTH old (claim-less) and new tokens: set to
  // "now" on every password change, and middleware/auth.js's authenticate
  // additionally rejects ANY token whose `iat` (issued-at, which every JWT
  // carries regardless of this field's existence) is older than this
  // timestamp. Starts unset for every existing user, so — same as
  // tokenVersion — no currently-active session is invalidated by this
  // field's addition alone, only by a FUTURE password change.
  passwordChangedAt: { type: Date },

  // Step 22 — mandatory Cricket Player Details, collected once right after
  // login/registration and gating access to the main app until complete
  // (see PlayerCricketProfileComplete / auth_screen.dart). Deliberately
  // NOT a separate collection: this is one profile per authenticated
  // player, always read/written alongside the account itself, so there is
  // nothing to join and no risk of the two drifting apart.
  cricketProfile: {
    fullName:    { type: String, trim: true },
    dateOfBirth: { type: Date },
    mobileNumber: { type: String, trim: true },
    gender:      { type: String, enum: GENDERS },
    city:        { type: String, trim: true },
    state:       { type: String, trim: true },

    primaryRole:  { type: String, enum: CRICKET_ROLES },
    battingStyle: { type: String, enum: BATTING_STYLES },
    bowlingStyle: { type: String, enum: BOWLING_STYLES },
    dominantHand: { type: String, enum: DOMINANT_HANDS },
    playingLevel: { type: String, enum: PLAYING_LEVELS },
    yearsOfExperience: { type: Number, min: 0, max: 100 },

    clubAcademyName: { type: String, trim: true },

    // Required before the profile can be marked complete; re-checked
    // server-side on every save, never trusted as a standalone flag.
    privacyAcknowledged: { type: Boolean, default: false },
    // Only actually required when ageOn(dateOfBirth) < MINOR_AGE_CUTOFF —
    // see isCricketProfileComplete. Harmless/ignored for an adult player.
    guardianConsentAcknowledged: { type: Boolean, default: false },

    updatedAt: { type: Date },
  },
});

// Required fields for PHASE 2's Section A/B — Section C (club/academy) and
// the optional fields (gender, dominantHand, yearsOfExperience) are
// deliberately excluded here; they can stay blank forever without ever
// blocking access. Exported so routes/auth.js's save handler validates
// against exactly this same list, never a second, hand-copied one.
const REQUIRED_CRICKET_FIELDS = [
  'fullName', 'dateOfBirth', 'mobileNumber', 'city', 'state',
  'primaryRole', 'battingStyle', 'bowlingStyle', 'playingLevel',
];

/**
 * Server-side, authoritative completion check — Step 22, Phase 3's
 * explicit requirement ("not a boolean supplied by Flutter"). Takes the
 * cricketProfile sub-object (or undefined/null for a brand-new account)
 * and returns a plain boolean; never trusts or reads any client-supplied
 * "complete" flag, because none is ever stored.
 */
function isCricketProfileComplete(cricketProfile) {
  if (!cricketProfile) return false;
  for (const field of REQUIRED_CRICKET_FIELDS) {
    const value = cricketProfile[field];
    if (value === undefined || value === null || value === '') return false;
  }
  if (cricketProfile.privacyAcknowledged !== true) return false;
  if (ageOn(cricketProfile.dateOfBirth) < MINOR_AGE_CUTOFF && cricketProfile.guardianConsentAcknowledged !== true) {
    return false;
  }
  return true;
}

userSchema.pre('save', async function (next) {
  if (this.isModified('password') && this.password) {
    this.password = await bcrypt.hash(this.password, 12);
  }
  next();
});

userSchema.methods.comparePassword = function (candidate) {
  return bcrypt.compare(candidate, this.password || '');
};

// Convenience wrapper so every call site (routes/auth.js, routes/admin.js)
// reads the SAME authoritative check off the document itself, rather than
// re-importing isCricketProfileComplete + reaching into .cricketProfile by
// hand each time.
userSchema.methods.cricketProfileComplete = function () {
  return isCricketProfileComplete(this.cricketProfile);
};

userSchema.set('toJSON', {
  transform(doc, obj) {
    delete obj.password;
    // Step 22 — computed fresh on every serialization, from the document's
    // own cricketProfile, never from a stored/cached flag (so this can
    // never go stale relative to the fields it depends on).
    obj.profileComplete = doc.cricketProfileComplete();
    return obj;
  },
});

module.exports = mongoose.model('User', userSchema);
module.exports.CRICKET_ROLES = CRICKET_ROLES;
module.exports.BATTING_STYLES = BATTING_STYLES;
module.exports.BOWLING_STYLES = BOWLING_STYLES;
module.exports.PLAYING_LEVELS = PLAYING_LEVELS;
module.exports.GENDERS = GENDERS;
module.exports.DOMINANT_HANDS = DOMINANT_HANDS;
module.exports.REQUIRED_CRICKET_FIELDS = REQUIRED_CRICKET_FIELDS;
module.exports.isCricketProfileComplete = isCricketProfileComplete;
module.exports.ageOn = ageOn;
