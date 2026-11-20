const jwt = require('jsonwebtoken');
const User = require('../models/User');

async function authenticate(req, res, next) {
  const header = req.headers.authorization;
  if (!header?.startsWith('Bearer ')) {
    return res.status(401).json({ error: 'Missing token' });
  }
  const token = header.slice(7);
  try {
    const decoded = jwt.verify(token, process.env.JWT_SECRET);
    const user = await User.findById(decoded.id).select('-password');
    if (!user || !user.active) {
      return res.status(401).json({ error: 'User not found or deactivated' });
    }
    if (decoded.tokenVersion !== undefined) {
      // The token carries a tokenVersion claim (minted by this codebase's
      // sign() since Step 19C.11) — this alone is the authoritative,
      // exact check for it: a plain integer comparison, with no timing
      // precision of any kind to worry about. routes/auth.js's
      // /change-password atomically increments the stored tokenVersion on
      // every password change, so a token minted before that change
      // simply no longer matches.
      if (decoded.tokenVersion !== user.tokenVersion) {
        return res.status(401).json({ error: 'Session expired. Please sign in again.' });
      }
    } else if (user.passwordChangedAt) {
      // Step 19C.12 fix: this ELSE branch is what makes the legacy-token
      // gap safe to close WITHOUT a timing-precision bug. A token that
      // predates tokenVersion entirely has no claim to compare, so the
      // only way to invalidate it on a password change is by comparing
      // its `iat` (issued-at, every JWT carries this) against
      // passwordChangedAt. The previous version of this check applied
      // that comparison to EVERY token, including ones that already had a
      // valid tokenVersion — which is what forced passwordChangedAt to be
      // artificially backdated by 1 second (to stop a fresh, same-second
      // token from rejecting itself), and that backdating margin was
      // itself exploitable: any token actually issued within that ~1s
      // window before a real password change would incorrectly survive
      // it. Scoping this branch to ONLY claim-less tokens removes the
      // need for any margin at all — passwordChangedAt is now recorded as
      // the exact, un-backdated instant of the change (see
      // routes/auth.js), because a token WITH a tokenVersion claim never
      // reaches this branch and so can never be compared against it.
      if (decoded.iat * 1000 < user.passwordChangedAt.getTime()) {
        return res.status(401).json({ error: 'Session expired. Please sign in again.' });
      }
    }
    req.user = user;
    next();
  } catch {
    res.status(401).json({ error: 'Invalid or expired token' });
  }
}

function requireAdmin(req, res, next) {
  if (req.user?.role !== 'admin') {
    return res.status(403).json({ error: 'Admin access required' });
  }
  next();
}

module.exports = { authenticate, requireAdmin };
