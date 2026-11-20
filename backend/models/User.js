const mongoose = require('mongoose');
const bcrypt = require('bcryptjs');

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
});

userSchema.pre('save', async function (next) {
  if (this.isModified('password') && this.password) {
    this.password = await bcrypt.hash(this.password, 12);
  }
  next();
});

userSchema.methods.comparePassword = function (candidate) {
  return bcrypt.compare(candidate, this.password || '');
};

userSchema.set('toJSON', {
  transform(_, obj) {
    delete obj.password;
    return obj;
  },
});

module.exports = mongoose.model('User', userSchema);
