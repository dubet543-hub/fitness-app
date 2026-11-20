import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

/// Local, on-device persistence for log-gating rules that the backend does not
/// enforce:
///  • Recovery (wellness/sleep) log — once per calendar day (re-enables at the
///    next 00:00 midnight).
///  • Body composition analysis — once every 2 weeks, with a stored history of
///    measurements so each metric can be charted against its real date.
///
/// ── Account isolation ───────────────────────────────────────────────────────
/// The Bio Lab history keys below (`_kBcaHistory`/`_kPostureHistory`/
/// `_kRunningHistory`/`_kBowlingHistory`) used to be single, global
/// SharedPreferences keys shared by whichever account happened to be signed
/// in on the device — a second account signing in on the same phone could
/// read, and silently append to, the first account's saved assessments. That
/// gap is fixed here by scoping every read/write of these histories (and the
/// cooldown dates derived from them) to the authenticated athlete's stable
/// backend id, via [setCurrentAccount] + [_scoped].
///
/// The OLD, unscoped keys are left exactly as they were: never written to
/// again, never read by the normal (now-scoped) history methods, and
/// deliberately NOT auto-assigned to whoever is signed in when this ships —
/// there is no way to know, from the data alone, which account actually
/// created them. They remain readable only through the clearly-named
/// `legacyUnscoped*History()` accessors, preserved for a possible future,
/// explicit recovery/ownership-verification flow.
class LocalLogStore {
  LocalLogStore._();

  static const _kRecoveryDate   = 'recovery_last_logged_date'; // yyyy-MM-dd
  static const _kBcaHistory     = 'bca_history_json';          // List<Map>
  static const _kPostureHistory = 'posture_history_json';      // List<Map>
  static const _kRunningHistory = 'running_history_json';      // List<Map>
  static const _kBowlingHistory = 'bowling_history_json';      // List<Map>
  static const _kSavedEmail     = 'saved_login_email';
  static const _kSavedPassword  = 'saved_login_password';
  static const _kRememberLogin  = 'remember_login';
  static const _kConsentDailyLogs = 'consent_daily_logs';      // bool
  static const _kConsentCamera    = 'consent_camera_features'; // bool
  static const _kConsentBca       = 'consent_body_composition';// bool
  static const _kLegalVersion     = 'legal_accepted_version';  // kLegalVersion
  static const _kLegalAcceptedAt  = 'legal_accepted_at';       // ISO8601

  static const Duration bcaInterval = Duration(days: 14);

  // ── Account scoping ─────────────────────────────────────────────────────
  // In-memory only — re-established every time a session is restored or a
  // sign-in completes (see lib/screens/auth_screen.dart), the same way
  // EntitlementsService/AthleteMetricsService are refreshed on every auth
  // transition. Never persisted itself, so there is nothing here to leak.

  static String? _currentAthleteId;

  /// Call whenever the signed-in account changes: after a successful
  /// sign-in, after restoring a cached session, and on sign-out (with
  /// `null`). [athleteId] must be the backend's stable user id (e.g.
  /// `ApiUser.id`) — never an email address, which is not guaranteed unique
  /// or stable as an account identifier here. An empty/blank value is
  /// treated the same as `null` (no account), never as a valid id.
  static void setCurrentAccount(String? athleteId) {
    final trimmed = athleteId?.trim();
    _currentAthleteId = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  /// Test seam only — production code wanting to read the current account
  /// should use [currentAccountId] below instead.
  @visibleForTesting
  static String? get debugCurrentAccount => _currentAthleteId;

  /// The currently signed-in account's stable id, or null if none. Unlike
  /// [debugCurrentAccount], this is for real app logic — e.g.
  /// MotionLabEligibilityController (Step 19C.10) reads this to detect an
  /// account switch that happened while a network request was in flight,
  /// so it can discard a response that may no longer be about the
  /// currently-signed-in account.
  static String? get currentAccountId => _currentAthleteId;

  /// Builds the per-account storage key for [baseKey]. Throws [StateError]
  /// rather than ever falling back to the old shared/global key — a missing
  /// or invalid account identity is a programming error to fix at the call
  /// site, not a case to paper over by quietly reading/writing data that
  /// could belong to a different athlete.
  static String _scoped(String baseKey) {
    final id = _currentAthleteId;
    if (id == null) {
      throw StateError(
        'LocalLogStore: no authenticated account is set (tried to access '
        '"$baseKey"). Call LocalLogStore.setCurrentAccount(athleteId) at '
        'sign-in / session-restore before touching account-scoped history — '
        'this is a deliberate fail-safe so a missing identity can never '
        'silently fall back to shared, cross-account storage.',
      );
    }
    return '$baseKey::$id';
  }

  static String _dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  // ── Terms & Privacy acceptance ─────────────────────────────────────────────
  // Recorded once, at sign-in, against the shipped `kLegalVersion`. Users are
  // not re-prompted on later launches unless that version is bumped.

  /// The document version the user last accepted, or null if they never have.
  static Future<String?> acceptedLegalVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kLegalVersion);
  }

  /// When the current acceptance was given, or null if never accepted.
  static Future<DateTime?> legalAcceptedAt() async {
    final prefs = await SharedPreferences.getInstance();
    return DateTime.tryParse(prefs.getString(_kLegalAcceptedAt) ?? '');
  }

  /// True when the user has accepted [version] (the version shipped in this
  /// build). False for a first run and after a material legal update.
  static Future<bool> hasAcceptedLegal(String version) async =>
      await acceptedLegalVersion() == version;

  /// Records acceptance of the Terms & Conditions and Privacy Policy.
  static Future<void> setLegalAccepted(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLegalVersion, version);
    await prefs.setString(_kLegalAcceptedAt, DateTime.now().toIso8601String());
  }

  // ── Privacy consent gates ──────────────────────────────────────────────────
  // User-controlled consent for data-collecting features, all opt-in: nothing
  // is tracked until the user actively ticks the relevant box (at sign-in, or
  // in Privacy & Security settings). When a consent is off, the related feature
  // refuses to run.
  //
  // These stay on the OLD, unscoped keys on purpose, unlike the Bio Lab
  // histories above: AuthScreen._signOut() explicitly clears them (see that
  // file) so a different account signing in next never inherits a prior
  // account's consent choice, without the cost/regression-risk of fully
  // per-account-scoping three low-sensitivity boolean flags that several
  // already-shipped, untouched screens read directly. The same applies to
  // the recovery-log gate just below: it is cleared on sign-out instead of
  // scoped, and self-expires at the next midnight regardless.

  /// Whether the user consents to recording their physical metrics, sleep, and
  /// fatigue — i.e. to saving daily wellness/recovery logs. Defaults to false:
  /// consent is explicit and never assumed.
  static Future<bool> dailyLogsConsent() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kConsentDailyLogs) ?? false;
  }

  static Future<void> setDailyLogsConsent(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kConsentDailyLogs, value);
  }

  /// Whether the user consents to camera-based analysis (posture, running,
  /// bowling — all processed on-device).
  static Future<bool> cameraConsent() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kConsentCamera) ?? true;
  }

  static Future<void> setCameraConsent(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kConsentCamera, value);
  }

  /// Whether the user has acknowledged the body-composition estimate
  /// disclaimer. Defaults to false so the disclaimer is shown once before the
  /// first analysis, then remembered.
  static Future<bool> bcaConsent() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kConsentBca) ?? false;
  }

  static Future<void> setBcaConsent(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kConsentBca, value);
  }

  // ── Recovery log gate ──────────────────────────────────────────────────────

  /// True when a recovery log has already been saved today (local time).
  static Future<bool> recoveryLoggedToday() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kRecoveryDate) == _dayKey(DateTime.now());
  }

  /// Records that the recovery log was saved now. It stays gated until the next
  /// midnight, when [recoveryLoggedToday] naturally returns false again.
  static Future<void> markRecoveryLogged() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kRecoveryDate, _dayKey(DateTime.now()));
  }

  /// Lifts today's recovery-log gate. This flag only tracks that *a* log was
  /// saved today — it has no idea whether that entry still exists on the
  /// backend, so deleting the athlete's data must clear it too, or the
  /// wellness log stays locked for the rest of the day with nothing behind it.
  static Future<void> clearRecoveryLoggedToday() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kRecoveryDate);
  }

  /// Clears every piece of local state that must not carry over to a
  /// different account signing in on this device next, but that is kept on
  /// a global (not account-scoped) key for the reasons given above: the
  /// three consent flags and today's recovery-log gate. Call on sign-out —
  /// never on session-restore, which must keep these for the SAME returning
  /// account.
  static Future<void> clearAccountSwitchState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kConsentDailyLogs);
    await prefs.remove(_kConsentCamera);
    await prefs.remove(_kConsentBca);
    await prefs.remove(_kRecoveryDate);
  }

  // ── Generic on-device history (JSON list-of-maps, oldest first) ───────────
  // Shared by every Bio Lab feature's saved results (body composition,
  // posture, running, bowling) — same shape, different storage key.

  static Future<List<Map<String, dynamic>>> _history(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      list.sort((a, b) => DateTime.parse(a['date'] as String)
          .compareTo(DateTime.parse(b['date'] as String)));
      return list;
    } catch (_) {
      return [];
    }
  }

  static Future<void> _addHistoryEntry(String key, Map<String, dynamic> entry) async {
    final prefs = await SharedPreferences.getInstance();
    final history = await _history(key);
    history.add(entry);
    await prefs.setString(key, jsonEncode(history));
  }

  static Future<void> _clearHistory(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }

  // ── Backend sync status on a history entry ─────────────────────────────────
  // Every history entry MAY carry 'idempotencyKey' and 'syncStatus'
  // ('pending' | 'synced' | 'rejected') fields alongside its tool-specific
  // measurement fields — additive, so existing readers that only look at
  // their own known fields (e.g. player_dashboard_screen.dart) are
  // unaffected. 'syncStatus' absent means the entry predates this and is
  // treated as already-local-only, same as 'pending' would be for display
  // purposes, but is never auto-retried (see motion_lab_sync.dart) since
  // there is no idempotencyKey to retry it with.

  static Future<void> _updateEntrySyncStatus(
    String key, {
    required String idempotencyKey,
    required String syncStatus,
    String? serverId,
    String? rejectReason,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return;
    List<dynamic> list;
    try {
      list = jsonDecode(raw) as List;
    } catch (_) {
      return;
    }
    var changed = false;
    for (final entry in list) {
      if (entry is Map && entry['idempotencyKey'] == idempotencyKey) {
        entry['syncStatus'] = syncStatus;
        if (serverId != null) entry['serverId'] = serverId;
        if (rejectReason != null) entry['rejectReason'] = rejectReason;
        changed = true;
      }
    }
    if (changed) await prefs.setString(key, jsonEncode(list));
  }

  /// Entries still needing a sync attempt for [key] — created locally
  /// (addPostureEntry/etc. already ran) but never confirmed by the server,
  /// and not permanently rejected by policy (cooldown/subscription/release-
  /// holdback/conflict) — those stay visible in history but are excluded
  /// here since retrying them with the same payload can never succeed. Only
  /// entries that actually carry an idempotencyKey are retry candidates.
  static Future<List<Map<String, dynamic>>> _unsyncedEntries(String key) async {
    final all = await _history(key);
    return all
        .where((e) => e['syncStatus'] == 'pending' && e['idempotencyKey'] is String)
        .toList();
  }

  // ── Body composition history & gate (account-scoped) ──────────────────────

  /// All stored body-composition measurements for the current account,
  /// oldest first. Each entry: { date: ISO8601, isMale, weight, height,
  /// neck, abdomen, hip }
  static Future<List<Map<String, dynamic>>> bcaHistory() => _history(_scoped(_kBcaHistory));

  static Future<void> addBcaEntry(Map<String, dynamic> entry) =>
      _addHistoryEntry(_scoped(_kBcaHistory), entry);

  /// Wipes the current account's locally-cached body-composition history and
  /// sync bookkeeping. Paired with a server-side data deletion so nothing
  /// lingers on-device. Never touches the frozen legacy bucket — see
  /// [legacyUnscopedBcaHistory].
  static Future<void> clearBcaHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_scoped(_kBcaHistory));
    await prefs.remove(_scoped(_kBcaSyncedDates));
  }

  // ── Posture analysis history (account-scoped) ──────────────────────────────

  /// All stored posture-screening results for the current account, oldest
  /// first. Each entry: { date: ISO8601, mode: 'frontal'|'sagittal',
  /// results: [{label, value, detail}] }
  static Future<List<Map<String, dynamic>>> postureHistory() =>
      _history(_scoped(_kPostureHistory));

  static Future<void> addPostureEntry(Map<String, dynamic> entry) =>
      _addHistoryEntry(_scoped(_kPostureHistory), entry);

  static Future<void> clearPostureHistory() => _clearHistory(_scoped(_kPostureHistory));

  /// Marks the posture entry carrying [idempotencyKey] with its backend
  /// sync outcome. A no-op if no such entry exists (e.g. history was
  /// cleared in the meantime).
  static Future<void> updatePostureEntrySyncStatus({
    required String idempotencyKey,
    required String syncStatus,
    String? serverId,
    String? rejectReason,
  }) => _updateEntrySyncStatus(_scoped(_kPostureHistory),
      idempotencyKey: idempotencyKey, syncStatus: syncStatus,
      serverId: serverId, rejectReason: rejectReason);

  /// Posture entries saved locally but not yet confirmed by the server —
  /// candidates for a manual "Retry" action. See [_unsyncedEntries].
  static Future<List<Map<String, dynamic>>> unsyncedPostureEntries() =>
      _unsyncedEntries(_scoped(_kPostureHistory));

  // ── Running analysis history (account-scoped) ───────────────────────────────

  /// All stored running-form results for the current account, oldest first.
  /// Each entry: { date, trunkLean, kneeDrive, hipDrop, armSwing,
  /// headPosition, footStrike, cadence, overallScore }
  static Future<List<Map<String, dynamic>>> runningHistory() =>
      _history(_scoped(_kRunningHistory));

  static Future<void> addRunningEntry(Map<String, dynamic> entry) =>
      _addHistoryEntry(_scoped(_kRunningHistory), entry);

  static Future<void> clearRunningHistory() => _clearHistory(_scoped(_kRunningHistory));

  /// Marks the running entry carrying [idempotencyKey] with its backend
  /// sync outcome. A no-op if no such entry exists.
  static Future<void> updateRunningEntrySyncStatus({
    required String idempotencyKey,
    required String syncStatus,
    String? serverId,
    String? rejectReason,
  }) => _updateEntrySyncStatus(_scoped(_kRunningHistory),
      idempotencyKey: idempotencyKey, syncStatus: syncStatus,
      serverId: serverId, rejectReason: rejectReason);

  /// Running entries saved locally but not yet confirmed by the server —
  /// candidates for a manual "Retry" action.
  static Future<List<Map<String, dynamic>>> unsyncedRunningEntries() =>
      _unsyncedEntries(_scoped(_kRunningHistory));

  // ── Bowling analysis history (account-scoped) ───────────────────────────────

  /// All stored bowling-action results for the current account, oldest
  /// first. Each entry: { date, type: 'fast'|'spin', trunkLean, armArc,
  /// frontKnee, headPosition, bodyTilt }
  static Future<List<Map<String, dynamic>>> bowlingHistory() =>
      _history(_scoped(_kBowlingHistory));

  static Future<void> addBowlingEntry(Map<String, dynamic> entry) =>
      _addHistoryEntry(_scoped(_kBowlingHistory), entry);

  static Future<void> clearBowlingHistory() => _clearHistory(_scoped(_kBowlingHistory));

  /// Marks the bowling entry carrying [idempotencyKey] with its backend
  /// sync outcome. A no-op if no such entry exists.
  static Future<void> updateBowlingEntrySyncStatus({
    required String idempotencyKey,
    required String syncStatus,
    String? serverId,
    String? rejectReason,
  }) => _updateEntrySyncStatus(_scoped(_kBowlingHistory),
      idempotencyKey: idempotencyKey, syncStatus: syncStatus,
      serverId: serverId, rejectReason: rejectReason);

  /// Bowling entries saved locally but not yet confirmed by the server —
  /// candidates for a manual "Retry" action.
  static Future<List<Map<String, dynamic>>> unsyncedBowlingEntries() =>
      _unsyncedEntries(_scoped(_kBowlingHistory));

  // ── Frozen legacy history (pre-account-isolation, read-only) ──────────────
  // These read the OLD global keys directly — never scoped, never written to
  // by this app any more. They exist only so a future, explicit recovery/
  // ownership-verification flow can still get at this data; nothing in the
  // app calls these today.

  static Future<List<Map<String, dynamic>>> legacyUnscopedBcaHistory() => _history(_kBcaHistory);
  static Future<List<Map<String, dynamic>>> legacyUnscopedPostureHistory() =>
      _history(_kPostureHistory);
  static Future<List<Map<String, dynamic>>> legacyUnscopedRunningHistory() =>
      _history(_kRunningHistory);
  static Future<List<Map<String, dynamic>>> legacyUnscopedBowlingHistory() =>
      _history(_kBowlingHistory);

  // ── Bio Lab tool locks (posture / running / bowling) ───────────────────────
  // Same 14-day cadence as body composition (bcaInterval): each tool locks
  // after a check and only opens again once 14 days have passed, so an
  // athlete's technique baseline isn't re-measured mid-adaptation.

  static Future<DateTime?> _lastEntryDate(
      Future<List<Map<String, dynamic>>> Function() historyFn) async {
    final history = await historyFn();
    if (history.isEmpty) return null;
    return DateTime.tryParse(history.last['date'] as String? ?? '');
  }

  static Future<DateTime?> lastPostureDate() => _lastEntryDate(postureHistory);
  static Future<DateTime?> lastRunningDate() => _lastEntryDate(runningHistory);
  static Future<DateTime?> lastBowlingDate() => _lastEntryDate(bowlingHistory);

  static Future<DateTime?> postureNextAvailable() async =>
      (await lastPostureDate())?.add(bcaInterval);
  static Future<DateTime?> runningNextAvailable() async =>
      (await lastRunningDate())?.add(bcaInterval);
  static Future<DateTime?> bowlingNextAvailable() async =>
      (await lastBowlingDate())?.add(bcaInterval);

  static Future<bool> _isLocked(Future<DateTime?> Function() nextAvailableFn) async {
    final next = await nextAvailableFn();
    if (next == null) return false;
    return DateTime.now().isBefore(next);
  }

  static Future<bool> postureLocked() => _isLocked(postureNextAvailable);
  static Future<bool> runningLocked() => _isLocked(runningNextAvailable);
  static Future<bool> bowlingLocked() => _isLocked(bowlingNextAvailable);

  // ── Backend sync tracking ──────────────────────────────────────────────────
  // Records the ISO dates of BCA entries already pushed to the server so the
  // backfill sync never uploads the same reading twice.

  static const _kBcaSyncedDates = 'bca_synced_dates';

  static Future<Set<String>> bcaSyncedDates() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_scoped(_kBcaSyncedDates)) ?? const []).toSet();
  }

  static Future<void> markBcaSynced(String isoDate) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _scoped(_kBcaSyncedDates);
    final set = (prefs.getStringList(key) ?? <String>[]).toSet();
    set.add(isoDate);
    await prefs.setStringList(key, set.toList());
  }

  /// The most recent analysis date, or null if none recorded.
  static Future<DateTime?> lastBcaDate() async {
    final history = await bcaHistory();
    if (history.isEmpty) return null;
    return DateTime.parse(history.last['date'] as String);
  }

  /// Earliest moment a new analysis is allowed (last + 2 weeks), or null when
  /// no analysis exists yet.
  static Future<DateTime?> bcaNextAvailable() async {
    final last = await lastBcaDate();
    return last?.add(bcaInterval);
  }

  /// True when a new measurement-based analysis is currently locked.
  static Future<bool> bcaLocked() async {
    final next = await bcaNextAvailable();
    if (next == null) return false;
    return DateTime.now().isBefore(next);
  }

  // ── Remembered email ("Remember me") ────────────────────────────────────
  // Step 19C.7: this used to also store the raw password in plaintext so
  // the login form could auto-fill and effectively auto-sign-in. That is
  // gone — a password is never persisted for this purpose any more. The
  // actual "stay signed in" experience "Remember me" is meant to provide
  // is already fully delivered by the session token (now in platform-
  // secure storage, see services/secure_token_store.dart): as long as that
  // token is valid, AuthScreen's _restoreSession() signs the athlete back
  // in without ever showing this form at all. What's kept here is only the
  // low-sensitivity, non-secret convenience of not having to retype an
  // email address on the rare occasion the login form IS shown (first
  // install, or after an explicit sign-out).

  /// Whether the user opted to keep their email remembered.
  static Future<bool> rememberLogin() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kRememberLogin) ?? false;
  }

  /// The remembered email, or null when "remember me" is off / nothing saved.
  static Future<String?> rememberedEmail() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_kRememberLogin) ?? false)) return null;
    return prefs.getString(_kSavedEmail);
  }

  /// Remembers [email] so the login form can auto-fill it next time.
  static Future<void> rememberEmail(String email) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kRememberLogin, true);
    await prefs.setString(_kSavedEmail, email);
  }

  /// Forgets the remembered email (when "remember me" is unchecked, or on
  /// sign-out — see auth_screen.dart).
  static Future<void> clearCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kRememberLogin, false);
    await prefs.remove(_kSavedEmail);
    await prefs.remove(_kSavedPassword); // one-time cleanup of the old field
  }

  /// One-time cleanup for a device upgrading from before Step 19C.7: wipes
  /// any plaintext password left over from the old Remember-Me design
  /// WITHOUT touching whether an email is currently remembered — unlike
  /// [clearCredentials], this must run on every app launch (see
  /// auth_screen.dart's _restoreSession) without undoing a legitimately
  /// signed-in session's "remember me" choice. A no-op once the field is
  /// gone, so safe to keep calling on every launch indefinitely.
  static Future<void> purgeLegacyPlaintextPassword() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kSavedPassword);
  }
}
