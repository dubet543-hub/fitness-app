// Compares two dot-separated version strings (e.g. "1.0.1" vs "1.0.0") —
// not full semver, just numeric-parts comparison, which is all pubspec.yaml
// marketing versions ever use in this app. Missing/shorter parts count as 0
// (so "1.0" == "1.0.0"). Returns -1/0/1 like Array.sort's comparator.
function compareVersions(a, b) {
  const pa = String(a || '0').split('.').map((n) => parseInt(n, 10) || 0);
  const pb = String(b || '0').split('.').map((n) => parseInt(n, 10) || 0);
  const len = Math.max(pa.length, pb.length);
  for (let i = 0; i < len; i++) {
    const x = pa[i] || 0, y = pb[i] || 0;
    if (x !== y) return x < y ? -1 : 1;
  }
  return 0;
}

/// Given the running app's version and the admin-configured settings,
/// returns { updateAvailable, updateRequired } — never throws on a blank
/// config (empty latest/minimum just means "nothing configured yet", not
/// an error).
function checkVersion(currentVersion, { appVersionLatest, appVersionMinimum }) {
  const updateAvailable = !!appVersionLatest && compareVersions(currentVersion, appVersionLatest) < 0;
  const updateRequired = !!appVersionMinimum && compareVersions(currentVersion, appVersionMinimum) < 0;
  return { updateAvailable, updateRequired };
}

module.exports = { compareVersions, checkVersion };
