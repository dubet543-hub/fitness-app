import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models/calorie_calculation.dart';
import 'models/motion_lab_models.dart';
import 'models/preparation_calendar_entry.dart';
import 'services/preparation_calendar.dart' show PrepFormat;
import 'services/secure_token_store.dart';

// Change this to your backend host when deploying.
// For local dev with Android emulator use http://10.0.2.2:3000
// For iOS simulator use http://localhost:3000
// API base URL. It can be provided at build time with `--dart-define=API_BASE_URL=...`
// or at runtime by placing `assets/config.json` with { "API_BASE_URL": "http://host:port/api" }.
String _baseUrl =
    String.fromEnvironment('API_BASE_URL', defaultValue: 'http://localhost:3000/api');

/// Everything loaded from `.env` / `assets/config.json`, so settings that are
/// not the API host — the OAuth client IDs used by Google and Apple sign-in —
/// can be read the same way. See [AppConfig].
final Map<String, String> _config = {};

class _ConfigLoader {
  static Future<void> load() async {
    // Prefer runtime .env (flutter_dotenv) when available.
    try {
      // Empty values are dropped so a blank .env entry still falls through to
      // config.json rather than shadowing it.
      dotenv.env.forEach((k, v) { if (v.isNotEmpty) _config[k] = v; });
    } catch (_) {}

    // Fallback to assets/config.json for anything .env did not provide.
    try {
      final raw = await rootBundle.loadString('assets/config.json');
      final map = jsonDecode(raw) as Map<String, dynamic>;
      for (final e in map.entries) {
        final v = e.value?.toString();
        if (v != null && v.isNotEmpty) _config.putIfAbsent(e.key, () => v);
      }
    } catch (_) {
      // ignore: no-op — use defaults if asset missing or invalid
    }

    final url = _config['API_BASE_URL'];
    if (url != null && url.isNotEmpty) _baseUrl = url;
  }
}

class ApiUser {
  final String id;
  final String name;
  final String email;
  final String role;
  final String? sport;
  final String? photoUrl;
  // Step 22 — server-computed only (see User.cricketProfileComplete on the
  // backend); this value is never written back to the server as-is, and
  // nothing in this app ever sets it directly — it only ever arrives as
  // part of a server response (login/register/me/cricket-profile save).
  final bool profileComplete;
  final Map<String, dynamic>? cricketProfile;

  const ApiUser({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    this.sport,
    this.photoUrl,
    this.profileComplete = true,
    this.cricketProfile,
  });

  factory ApiUser.fromJson(Map<String, dynamic> j) => ApiUser(
        id:       j['id']       as String,
        name:     j['name']     as String,
        email:    j['email']    as String,
        role:     j['role']     as String,
        sport:    j['sport']    as String?,
        photoUrl: j['photoUrl'] as String?,
        // Absent whenever the responding server doesn't know this field at
        // all — either a backend that predates Step 22, or (same effect)
        // a stale local cache written before it. Defaults to TRUE (not
        // gated): the gate itself defaults off server-side too, so a
        // server not sending this field is never evidence someone should
        // be gated — only an explicit `false` from a Step-22-aware server
        // with the gate on ever should be. Defaulting false here instead
        // would force EVERY user into a dead-end onboarding screen the
        // moment the app talks to any backend that hasn't shipped this
        // feature yet, which is exactly backwards from "ship with zero
        // behavior change until explicitly enabled."
        profileComplete: j['profileComplete'] as bool? ?? true,
        cricketProfile:  j['cricketProfile'] as Map<String, dynamic>?,
      );
}

/// Thrown by [ApiService.saveCricketProfile] when the backend rejects the
/// submission with per-field errors (keyed exactly like the form's own
/// field names, e.g. 'primaryRole', 'dateOfBirth') — lets the Cricket
/// Player Details screen show each error next to its own field instead of
/// one generic banner.
class CricketProfileValidationException implements Exception {
  final Map<String, String> fields;
  const CricketProfileValidationException(this.fields);
  @override
  String toString() => 'CricketProfileValidationException($fields)';
}

/// Read-only view of the runtime configuration loaded at startup, for settings
/// that are not API calls — the OAuth client IDs behind Google/Apple sign-in.
class AppConfig {
  AppConfig._();

  /// The configured value for [key], or null when it was never provided. A null
  /// OAuth client ID is what hides the corresponding sign-in button.
  static String? get(String key) {
    final v = _config[key];
    return (v == null || v.isEmpty) ? null : v;
  }

  /// Google OAuth **web** client ID. Doubles as the `serverClientId` that makes
  /// Android return an ID token, and as the audience the backend checks.
  static String? get googleServerClientId => get('GOOGLE_SERVER_CLIENT_ID');

  /// Google OAuth iOS client ID — required on iOS, which has no
  /// GoogleService-Info.plist in this project.
  static String? get googleIosClientId => get('GOOGLE_IOS_CLIENT_ID');

  /// Apple Services ID, used only for the web-based flow on Android.
  static String? get appleServiceId => get('APPLE_SERVICE_ID');

  /// Where Apple posts back to during the Android web flow. Must match the
  /// Return URL registered against the Services ID.
  static String? get appleRedirectUri => get('APPLE_REDIRECT_URI');

  /// Step 19C.10's rollout switch: whether Motion Lab entry points
  /// (ExploreTab, PlayerDashboardScreen) should ALSO consult the backend's
  /// GET /eligibility before navigating, on top of their existing local
  /// cooldown check (which always runs regardless of this flag).
  ///
  /// Defaults to false — this is the production-safe default, and
  /// deliberately so: ENABLE_MOTION_LAB_API is unset in production today,
  /// so a server eligibility call would always 404 there. If this flag
  /// defaulted to on, every Motion Lab entry point would start failing
  /// closed for every current production user the moment this ships,
  /// which is exactly the "silently switch existing users to a new access
  /// policy" outcome Step 19C.10 was told to avoid. Set
  /// MOTION_LAB_SERVER_ELIGIBILITY=true in assets/config.json/.env only on
  /// a build pointed at a backend where ENABLE_MOTION_LAB_API is ALSO
  /// actually enabled (i.e. staging) — turning this on against a backend
  /// that doesn't have the route enabled would make every entry point fail
  /// closed there too, which is the correct, intended behaviour for that
  /// specific misconfiguration, not a bug.
  static bool get motionLabServerEligibilityEnabled => get('MOTION_LAB_SERVER_ELIGIBILITY') == 'true';

  /// Numeric App Store ID for the "update available" prompt's store link on
  /// iOS (see AppVersionCheck.storeUrl). Optional — unset until an admin
  /// records the real ID once the app has an actual App Store listing.
  static String? get iosAppStoreId => get('IOS_APP_STORE_ID');

  /// Test seam only — lets a test flip a config value (e.g. the rollout
  /// flag above) without needing a real assets/config.json. Never called
  /// from production code.
  @visibleForTesting
  static void debugSet(String key, String? value) {
    if (value == null) {
      _config.remove(key);
    } else {
      _config[key] = value;
    }
  }
}

class ApiService {
  /// Call at app startup to load runtime config from `assets/config.json`.
  static Future<void> loadConfig() => _ConfigLoader.load();

  /// Step 20A, Phase 4 — read-only view of the backend host this build is
  /// actually pointed at, resolved from `assets/config.json`/`.env` the same
  /// way every API call itself resolves it. Exists so a staging build can
  /// have this printed at startup (see main.dart) for the same reason
  /// server.js now logs its own active database name (Step 19C.14) — the
  /// only way to actually VERIFY which backend a build is talking to, since
  /// staging/production are separated purely by this bundled config value,
  /// not by any code path or distinct app identity.
  static String get baseUrl => _baseUrl;

  /// Step 19C.10's rollout switch — see [AppConfig.motionLabServerEligibilityEnabled]
  /// for the full rationale. Re-exposed here since every Motion Lab entry
  /// point already imports ApiService for everything else.
  static bool get motionLabServerEligibilityEnabled => AppConfig.motionLabServerEligibilityEnabled;
  static const _userKey  = 'sc_user';
  static const _requestTimeout = Duration(seconds: 15);
  // Bulk history fetches (e.g. "All time" export) can legitimately take
  // longer than the standard timeout, especially on a cold-started backend.
  static const _bulkRequestTimeout = Duration(seconds: 60);
  // Sign-in is usually the first request of the session, so it is the one that
  // pays for waking a backend that has spun down after being idle — on a free
  // Render instance that alone can take ~50s. Failing at 15s would reject a
  // perfectly good sign-in as "could not reach the server".
  static const _authTimeout = Duration(seconds: 75);

  /// Bounds every network call so a dead/unreachable backend fails fast with
  /// a clear message instead of hanging on the OS-level TCP timeout (which
  /// can be 60s+ and otherwise stalls the splash/login screen).
  static Future<http.Response> _send(Future<http.Response> request, {Duration? timeout}) {
    return request.timeout(
      timeout ?? _requestTimeout,
      onTimeout: () => throw Exception(
          'Could not reach the server. Check your connection and try again.'),
    );
  }

  // ── Subscription ───────────────────────────────────────────────────────

  /// GET /api/subscription/me — the athlete's effective entitlements plus the
  /// live plan catalogue (names, prices, features) for the subscription page.
  static Future<Map<String, dynamic>> fetchSubscription() async {
    final res = await _send(http.get(
      Uri.parse('$_baseUrl/subscription/me'),
      headers: await _authHeaders(),
    ));
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Could not load subscription');
    }
    return _body(res);
  }

  /// POST /api/subscription/order — Razorpay order for an annual plan.
  static Future<Map<String, dynamic>> createPlanOrder(String planKey) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/subscription/order'),
      headers: await _authHeaders(),
      body: jsonEncode({'plan': planKey}),
    ));
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Could not start the purchase');
    }
    return _body(res);
  }

  /// POST /api/subscription/verify — server-side signature check; the plan
  /// activates only when this succeeds.
  static Future<void> verifyPlanPayment({
    required String orderId,
    required String paymentId,
    required String signature,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/subscription/verify'),
      headers: await _authHeaders(),
      body: jsonEncode({
        'orderId': orderId, 'paymentId': paymentId, 'signature': signature,
      }),
    ));
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Payment verification failed');
    }
  }

  /// POST /api/subscription/verify-apple — hands the StoreKit receipt to the
  /// backend, which verifies it directly with Apple before activating a plan.
  static Future<void> verifyApplePayment({
    required String receipt,
    required String plan,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/subscription/verify-apple'),
      headers: await _authHeaders(),
      body: jsonEncode({'receipt': receipt, 'plan': plan}),
    ));
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Payment verification failed');
    }
  }

  // ── Token storage ──────────────────────────────────────────────────────
  // The session token lives in platform-secure storage (iOS Keychain /
  // Android Keystore-backed), not SharedPreferences — see
  // services/secure_token_store.dart, which also handles the one-time,
  // verified migration away from this app's previous plaintext copy (the
  // same 'sc_token' SharedPreferences key this class used to read/write
  // directly). _userKey below is unaffected: cached name/email/role/photo
  // are already shown throughout the UI on every screen and are not
  // secrets the way the token or a password is, so they stay in ordinary
  // SharedPreferences.

  static Future<void> saveToken(String token) => SecureTokenStore.saveToken(token);

  static Future<String?> getToken() => SecureTokenStore.getToken();

  static Future<void> saveUser(ApiUser user) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_userKey, jsonEncode({
      'id': user.id, 'name': user.name, 'email': user.email,
      'role': user.role, 'sport': user.sport, 'photoUrl': user.photoUrl,
      'profileComplete': user.profileComplete, 'cricketProfile': user.cricketProfile,
    }));
  }

  static Future<ApiUser?> getCachedUser() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_userKey);
    if (raw == null) return null;
    return ApiUser.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  static Future<void> clearSession() async {
    await SecureTokenStore.deleteToken();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_userKey);
  }

  // ── Shared request helpers ─────────────────────────────────────────────

  static Future<Map<String, String>> _authHeaders() async {
    final token = await getToken();
    return {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  /// Decodes a JSON response body. A backend that is down, misrouted, or behind
  /// a proxy replies with an HTML error page instead of JSON — surface that as
  /// something readable rather than a raw "Unexpected character" parse failure.
  static Map<String, dynamic> _body(http.Response r) {
    try {
      final decoded = jsonDecode(r.body);
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // fall through to the message below
    }
    // A 200 whose body is HTML is the backend's SPA catch-all answering for an
    // API route it doesn't have — i.e. the server predates this endpoint.
    final looksLikeHtml = r.body.trimLeft().startsWith('<');
    throw Exception(switch (r.statusCode) {
      404 => 'This feature is not available on the server yet (404). '
          'The backend may need updating.',
      200 when looksLikeHtml =>
        'This feature is not available on the server yet. The backend may need updating.',
      502 || 503 || 504 => 'The server is unavailable right now. Please try again.',
      _ => 'Unexpected response from the server (${r.statusCode}).',
    });
  }

  // ── Auth ───────────────────────────────────────────────────────────────

  /// Exchanges a Google ID token for an app session. The backend verifies the
  /// token's signature against Google's published keys, so nothing here is
  /// trusted client-side; an account is created on first sign-in.
  static Future<({ApiUser user, String token})> authenticateWithGoogle({
    required String idToken,
  }) => _federatedSignIn('google', {'idToken': idToken});

  /// Exchanges an Apple identity token for an app session. [name] is only ever
  /// available on the user's very first authorisation — Apple never sends it
  /// again — so it is passed through to be stored at account creation.
  static Future<({ApiUser user, String token})> authenticateWithApple({
    required String identityToken,
    String? name,
  }) => _federatedSignIn('apple', {
        'identityToken': identityToken,
        if (name != null && name.isNotEmpty) 'name': name,
      });

  static Future<({ApiUser user, String token})> _federatedSignIn(
      String provider, Map<String, dynamic> body) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/auth/$provider'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(body),
    ), timeout: _authTimeout);
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Sign-in failed');
    }
    final data  = _body(res);
    final user  = ApiUser.fromJson(data['user'] as Map<String, dynamic>);
    final token = data['token'] as String;
    await saveToken(token);
    await saveUser(user);
    return (user: user, token: token);
  }

  /// Public self-signup — creates an athlete account and signs in.
  static Future<({ApiUser user, String token})> register({
    required String name,
    required String email,
    required String password,
    String? sport,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/auth/register'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': name,
        'email': email,
        'password': password,
        if (sport != null && sport.isNotEmpty) 'sport': sport,
      }),
    ), timeout: _authTimeout);
    if (res.statusCode != 201)
      throw Exception(_body(res)['error'] ?? 'Sign up failed');
    final data = _body(res);
    final user  = ApiUser.fromJson(data['user'] as Map<String, dynamic>);
    final token = data['token'] as String;
    await saveToken(token);
    await saveUser(user);
    return (user: user, token: token);
  }

  /// Email/password login.
  static Future<({ApiUser user, String token})> login({
    required String email,
    required String password,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password}),
    ), timeout: _authTimeout);
    if (!res.statusCode.toString().startsWith('2'))
      throw Exception(_body(res)['error'] ?? 'Login failed');
    final data = _body(res);
    final user  = ApiUser.fromJson(data['user'] as Map<String, dynamic>);
    final token = data['token'] as String;
    await saveToken(token);
    await saveUser(user);
    return (user: user, token: token);
  }

  /// Requests a one-time sign-in code be emailed to [email]. Works whether or
  /// not an account already exists for that address — [verifyOtp] decides
  /// which on success — so the response never reveals that either way.
  static Future<void> requestOtp({required String email}) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/auth/otp/request'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email}),
    ), timeout: _authTimeout);
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Could not send the code');
  }

  /// Verifies the emailed code, logging in if the account exists or creating
  /// one otherwise.
  static Future<({ApiUser user, String token})> verifyOtp({
    required String email,
    required String code,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/auth/otp/verify'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'code': code}),
    ), timeout: _authTimeout);
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Could not verify the code');
    final data = _body(res);
    final user  = ApiUser.fromJson(data['user'] as Map<String, dynamic>);
    final token = data['token'] as String;
    await saveToken(token);
    await saveUser(user);
    return (user: user, token: token);
  }

  // ── Sessions ───────────────────────────────────────────────────────────

  /// POST /api/sessions — log a new training session.
  static Future<Map<String, dynamic>> submitSession(
      Map<String, dynamic> payload) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/sessions'),
      headers: await _authHeaders(),
      body: jsonEncode(payload),
    ));
    if (res.statusCode != 201)
      throw Exception(_body(res)['error'] ?? 'Failed to save session');
    return _body(res);
  }

  /// PUT /api/sessions/:id — edit an existing training/skill session.
  static Future<Map<String, dynamic>> updateSession(
      String id, Map<String, dynamic> payload) async {
    final res = await _send(http.put(
      Uri.parse('$_baseUrl/sessions/$id'),
      headers: await _authHeaders(),
      body: jsonEncode(payload),
    ));
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Failed to update session');
    return _body(res);
  }

  /// GET /api/sessions — fetch own sessions with optional date range.
  static Future<List<Map<String, dynamic>>> fetchSessions({
    DateTime? from,
    DateTime? to,
    String? date, // single day, yyyy-MM-dd
    int limit = 100,
    int skip = 0,
  }) async {
    final params = <String, String>{
      'limit': '$limit',
      'skip': '$skip',
      if (date != null) 'date': date,
      if (from != null) 'from': from.toIso8601String(),
      if (to != null)   'to':   to.toIso8601String(),
    };
    final uri = Uri.parse('$_baseUrl/sessions').replace(queryParameters: params);
    final res = await _send(http.get(uri, headers: await _authHeaders()), timeout: _bulkRequestTimeout);
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Failed to fetch sessions');

    final list = jsonDecode(res.body) as List<dynamic>;
    return list.cast<Map<String, dynamic>>();
  }

  /// GET /api/sessions/bowling-stats — Dashboard Bowling Statistics.
  /// [from]/[to] must already be local-day boundaries converted to UTC
  /// instants by the caller (start of [from]'s day, end of [to]'s day) —
  /// this call does no timezone math of its own, same division of
  /// responsibility as every other date sent to this API.
  static Future<Map<String, dynamic>> fetchBowlingStats({
    required DateTime from,
    required DateTime to,
  }) async {
    final uri = Uri.parse('$_baseUrl/sessions/bowling-stats').replace(queryParameters: {
      'from': from.toIso8601String(),
      'to': to.toIso8601String(),
    });
    final res = await _send(http.get(uri, headers: await _authHeaders()));
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Failed to fetch bowling statistics');
    }
    return _body(res);
  }

  // ── Body composition ────────────────────────────────────────────────────

  /// POST /api/body-composition — sync a computed estimate so coaches/admins
  /// can review it. Best-effort: returns null on failure (e.g. offline / not
  /// logged into the backend) so the on-device result is never blocked.
  static Future<Map<String, dynamic>?> submitBodyComposition(
      Map<String, dynamic> payload) async {
    try {
      final token = await getToken();
      if (token == null) return null; // not signed in to backend — skip sync
      final res = await _send(http.post(
        Uri.parse('$_baseUrl/body-composition'),
        headers: await _authHeaders(),
        body: jsonEncode(payload),
      ));
      if (res.statusCode != 201) return null;
      return _body(res);
    } catch (_) {
      return null;
    }
  }

  /// GET /api/body-composition — own body-composition history (newest first).
  static Future<List<Map<String, dynamic>>> fetchBodyComposition() async {
    final res = await _send(http.get(
      Uri.parse('$_baseUrl/body-composition'),
      headers: await _authHeaders(),
    ), timeout: _bulkRequestTimeout);
    if (res.statusCode != 200) return [];
    final list = jsonDecode(res.body) as List<dynamic>;
    return list.cast<Map<String, dynamic>>();
  }

  /// Same request as [fetchBodyComposition], but throws instead of
  /// returning `[]` on a non-200 response (expired/missing token, a
  /// transient server error, etc). [fetchBodyComposition] treats "no rows"
  /// and "the request failed" identically, which is fine for its existing
  /// callers but wrong for a caller that needs to fall back to a local
  /// cache specifically when the SERVER call failed — a legitimately empty
  /// history must still read as empty, not as "go use the cache".
  static Future<List<Map<String, dynamic>>> fetchBodyCompositionOrThrow() async {
    final res = await _send(http.get(
      Uri.parse('$_baseUrl/body-composition'),
      headers: await _authHeaders(),
    ), timeout: _bulkRequestTimeout);
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Could not load body composition history');
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list.cast<Map<String, dynamic>>();
  }

  // ── Calorie Calculator ───────────────────────────────────────────────────
  // Each save is ONE immutable history record (POST /api/calorie-calculator),
  // never an in-place update — see backend/routes/calorieCalculator.js.
  // [idempotencyKey] must be stable across retries of the SAME save attempt
  // and a NEW value for each distinct Save tap.

  static Future<CalorieCalculation> createCalorieCalculation({
    required String name,
    required num age,
    required String gender,
    required num heightCm,
    required num weightKg,
    required String activity,
    required DateTime savedAt,
    required String idempotencyKey,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/calorie-calculator'),
      headers: await _authHeaders(),
      body: jsonEncode({
        'name': name, 'age': age, 'gender': gender, 'heightCm': heightCm,
        'weightKg': weightKg, 'activity': activity,
        'savedAt': savedAt.toIso8601String(), 'idempotencyKey': idempotencyKey,
      }),
    ));
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw Exception(_body(res)['error'] ?? 'Could not save your calorie calculation');
    }
    return CalorieCalculation.fromJson(_body(res));
  }

  /// GET /api/calorie-calculator — this athlete's saved history, newest
  /// first.
  static Future<List<CalorieCalculation>> fetchCalorieCalculationHistory({
    int limit = 50,
    int skip = 0,
  }) async {
    final res = await _send(http.get(
      Uri.parse('$_baseUrl/calorie-calculator')
          .replace(queryParameters: {'limit': '$limit', 'skip': '$skip'}),
      headers: await _authHeaders(),
    ), timeout: _bulkRequestTimeout);
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Could not load your calorie calculator history');
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list.map((e) => CalorieCalculation.fromJson(e as Map<String, dynamic>)).toList();
  }

  // ── Preparation Calendar ─────────────────────────────────────────────────
  // Each save is ONE immutable history record for ONE format (Days or T20)
  // (POST /api/preparation-calendar) — see
  // backend/routes/preparationCalendar.js. Days and T20 history are always
  // fetched (and are always independent) by passing [format].

  static Future<PreparationCalendarEntry> createPreparationCalendarEntry({
    required PrepFormat format,
    required DateTime currentDate,
    required DateTime tournamentStart,
    DateTime? tournamentEnd,
    required int week,
    required DateTime savedAt,
    required String idempotencyKey,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/preparation-calendar'),
      headers: await _authHeaders(),
      body: jsonEncode({
        'format': format == PrepFormat.t20 ? 't20' : 'days',
        'currentDate': currentDate.toIso8601String(),
        'tournamentStart': tournamentStart.toIso8601String(),
        if (tournamentEnd != null) 'tournamentEnd': tournamentEnd.toIso8601String(),
        'week': week,
        'savedAt': savedAt.toIso8601String(),
        'idempotencyKey': idempotencyKey,
      }),
    ));
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw Exception(_body(res)['error'] ?? 'Could not save your preparation calendar entry');
    }
    return PreparationCalendarEntry.fromJson(_body(res));
  }

  /// GET /api/preparation-calendar — this athlete's saved history, newest
  /// first. [format] filters to one format; omitted, both are returned
  /// (still independent series — never merged into one "latest").
  static Future<List<PreparationCalendarEntry>> fetchPreparationCalendarHistory({
    PrepFormat? format,
    int limit = 50,
    int skip = 0,
  }) async {
    final params = <String, String>{
      'limit': '$limit', 'skip': '$skip',
      if (format != null) 'format': format == PrepFormat.t20 ? 't20' : 'days',
    };
    final res = await _send(http.get(
      Uri.parse('$_baseUrl/preparation-calendar').replace(queryParameters: params),
      headers: await _authHeaders(),
    ), timeout: _bulkRequestTimeout);
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Could not load your preparation calendar history');
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list.map((e) => PreparationCalendarEntry.fromJson(e as Map<String, dynamic>)).toList();
  }

  // ── Motion Lab (Step 19C.4A) ─────────────────────────────────────────────
  // Client for the server-side Motion Lab eligibility/cooldown API built in
  // Step 19C.3. That backend work is implemented and tested but NOT yet
  // enabled on the live server (ENABLE_MOTION_LAB_API is unset there), and
  // nothing below is called from any screen yet — this is the API client
  // only, per Step 19C.4A's scope. Every method throws [MotionLabApiException]
  // on anything other than success, including when the backend is
  // unreachable or the route doesn't exist yet (404): a failed or missing
  // response is never treated as permission to proceed, it is always
  // surfaced as an error for the caller to handle explicitly.

  /// GET /api/motion-lab/eligibility?tool=... — whether the signed-in
  /// athlete may submit a new assessment for [tool] right now.
  static Future<MotionLabEligibility> fetchMotionLabEligibility(MotionLabTool tool) {
    return _motionLab(
      () async => http.get(
        Uri.parse('$_baseUrl/motion-lab/eligibility')
            .replace(queryParameters: {'tool': tool.apiValue}),
        headers: await _authHeaders(),
      ),
      (res) => MotionLabEligibility.fromJson(_body(res)),
    );
  }

  /// POST /api/motion-lab/assessments — submit a completed assessment.
  /// [idempotencyKey] must be stable across retries of the SAME attempt (so
  /// an offline-queued or timed-out submission can be resent safely without
  /// risking a duplicate or losing the athlete's cooldown slot to an
  /// unrelated network error) and must be a NEW value for each distinct
  /// attempt. Returns 200 (existing record) on an exact idempotent retry, or
  /// 201 (new record) — both are returned the same way, since from the
  /// caller's point of view the assessment is saved either way.
  static Future<MotionLabAssessment> createMotionLabAssessment({
    required MotionLabTool tool,
    required DateTime assessedAt,
    required MotionLabResults results,
    required String idempotencyKey,
    // Scientific-accuracy upgrade metadata — which measurement algorithm and
    // interpretation-threshold set produced [results]/its findings, plus
    // capture-acceptance info. All optional/informational; the server never
    // consults these for eligibility/cooldown decisions. Omitted entirely,
    // an assessment is simply legacy (see MotionLabAssessment.isLegacy).
    String? algorithmVersion,
    String? thresholdVersion,
    Map<String, dynamic>? captureQuality,
  }) {
    return _motionLab(
      () async => http.post(
        Uri.parse('$_baseUrl/motion-lab/assessments'),
        headers: await _authHeaders(),
        body: jsonEncode({
          'tool': tool.apiValue,
          // The server never trusts this for eligibility/cooldown math (it
          // always uses its own clock) — sent only as the recorded capture
          // time.
          'assessedAt': assessedAt.toIso8601String(),
          'idempotencyKey': idempotencyKey,
          'results': results.toJson(),
          if (algorithmVersion != null) 'algorithmVersion': algorithmVersion,
          if (thresholdVersion != null) 'thresholdVersion': thresholdVersion,
          if (captureQuality != null) 'captureQuality': captureQuality,
        }),
      ),
      (res) => MotionLabAssessment.fromJson(_body(res)),
      successCodes: const {200, 201},
    );
  }

  /// GET /api/motion-lab/assessments — the athlete's own saved assessment
  /// history, newest first. [tool] filters to one tool; omitted, all tools
  /// are returned. The endpoint has no pagination envelope (no total
  /// count) — see [MotionLabHistoryPage.hasMore] for what that means here.
  static Future<MotionLabHistoryPage> fetchMotionLabHistory({
    MotionLabTool? tool,
    int limit = 50,
    int skip = 0,
  }) {
    final params = <String, String>{
      'limit': '$limit',
      'skip': '$skip',
      if (tool != null) 'tool': tool.apiValue,
    };
    return _motionLab(
      () async => http.get(
        Uri.parse('$_baseUrl/motion-lab/assessments').replace(queryParameters: params),
        headers: await _authHeaders(),
      ),
      (res) {
        final decoded = jsonDecode(res.body);
        if (decoded is! List) {
          throw const MotionLabParseException('Malformed history response: expected a list');
        }
        final items = decoded
            .map((e) => MotionLabAssessment.fromJson(e as Map<String, dynamic>))
            .toList(growable: false);
        return MotionLabHistoryPage(items: items, limit: limit, skip: skip);
      },
      timeout: _bulkRequestTimeout,
    );
  }

  /// Shared request/response handling for every Motion Lab call: runs
  /// [request], classifies anything other than a code in [successCodes] (or
  /// a network failure) into a typed [MotionLabApiException], and converts
  /// a malformed *successful* response (e.g. an unrecognised tool or
  /// reason code) into one too, rather than letting a raw parse exception
  /// escape to the caller.
  static Future<T> _motionLab<T>(
    Future<http.Response> Function() request,
    T Function(http.Response) onSuccess, {
    Set<int> successCodes = const {200},
    Duration? timeout,
  }) async {
    http.Response res;
    try {
      res = await _send(request(), timeout: timeout);
    } catch (e) {
      throw MotionLabApiException(
        kind: MotionLabErrorKind.network,
        message: 'Could not reach the server. Check your connection and try again.',
      );
    }
    if (!successCodes.contains(res.statusCode)) {
      throw _motionLabError(res);
    }
    try {
      return onSuccess(res);
    } catch (e) {
      if (e is MotionLabApiException) rethrow;
      throw MotionLabApiException(
        kind: MotionLabErrorKind.serverError,
        message: 'Received an unexpected response from the server.',
        statusCode: res.statusCode,
      );
    }
  }

  static MotionLabApiException _motionLabError(http.Response res) {
    Map<String, dynamic> body = const {};
    String? fallbackMessage;
    try {
      body = _body(res);
    } catch (e) {
      // _body() itself throws a friendly Exception for a 404/HTML/5xx
      // response (e.g. the route not being deployed yet) — reuse its
      // message rather than a generic one.
      fallbackMessage = e.toString().replaceFirst('Exception: ', '');
    }
    final reasonCode = body['reasonCode'] as String?;
    final message = (body['error'] as String?) ?? fallbackMessage ??
        'Unexpected response from the server (${res.statusCode}).';
    final nextAvailableAtRaw = body['nextAvailableAt'];
    final nextAvailableAt =
        nextAvailableAtRaw is String ? DateTime.tryParse(nextAvailableAtRaw) : null;
    final kind = switch (res.statusCode) {
      401 => MotionLabErrorKind.unauthenticated,
      403 => reasonCode == 'COOLDOWN_ACTIVE'
          ? MotionLabErrorKind.cooldownActive
          : MotionLabErrorKind.forbidden,
      400 || 413 => MotionLabErrorKind.invalidRequest,
      409 => MotionLabErrorKind.conflict,
      404 => MotionLabErrorKind.notFound,
      _ => MotionLabErrorKind.serverError,
    };
    return MotionLabApiException(
      kind: kind,
      message: message,
      reasonCode: reasonCode,
      statusCode: res.statusCode,
      nextAvailableAt: nextAvailableAt,
    );
  }

  // ── Account management ──────────────────────────────────────────────────

  /// PATCH /api/auth/me — update own profile; refreshes the cached user.
  static Future<ApiUser> updateProfile({String? name, String? sport}) async {
    final res = await _send(http.patch(
      Uri.parse('$_baseUrl/auth/me'),
      headers: await _authHeaders(),
      body: jsonEncode({
        if (name != null)  'name': name,
        if (sport != null) 'sport': sport,
      }),
    ));
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Failed to update profile');
    final user = ApiUser.fromJson(_body(res));
    await saveUser(user);
    return user;
  }

  /// PUT /api/auth/cricket-profile — saves the mandatory Cricket Player
  /// Details collected right after login/registration (Step 22). Submits
  /// the whole form every time (never a partial update — see the backend
  /// handler's own comment for why), and the returned profileComplete is
  /// the server's authoritative recomputation, not a value this method
  /// invents — the caller must branch on THAT, not assume success means
  /// complete.
  ///
  /// Throws [CricketProfileValidationException] on a 400 with per-field
  /// errors, so the form can show them inline instead of one generic
  /// error banner.
  static Future<ApiUser> saveCricketProfile(Map<String, dynamic> profile) async {
    final res = await _send(http.put(
      Uri.parse('$_baseUrl/auth/cricket-profile'),
      headers: await _authHeaders(),
      body: jsonEncode(profile),
    ));
    final body = _body(res);
    if (res.statusCode == 400 && body['fields'] is Map) {
      throw CricketProfileValidationException(
        Map<String, String>.from(body['fields'] as Map),
      );
    }
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'Failed to save cricket player details');
    }
    final user = ApiUser.fromJson(body['user'] as Map<String, dynamic>);
    await saveUser(user);
    return user;
  }

  /// POST /api/auth/change-password
  /// Step 19C.11: the backend now invalidates every OTHER already-issued
  /// token for this account on a password change (so a stolen/old token
  /// elsewhere stops working immediately), and returns a fresh token for
  /// THIS session so this device isn't also signed out right after a
  /// successful change. Saved here the same way sign-in already does.
  static Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final res = await _send(http.post(
      Uri.parse('$_baseUrl/auth/change-password'),
      headers: await _authHeaders(),
      body: jsonEncode({'currentPassword': currentPassword, 'newPassword': newPassword}),
    ));
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Failed to change password');
    final newToken = _body(res)['token'] as String?;
    if (newToken != null) await saveToken(newToken);
  }

  /// DELETE /api/auth/me/data — erase recorded training data, keep the account
  /// and session intact.
  static Future<void> deleteMyData() async {
    final res = await _send(http.delete(
      Uri.parse('$_baseUrl/auth/me/data'),
      headers: await _authHeaders(),
    ));
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Failed to delete your data');
  }

  /// DELETE /api/auth/me — permanently delete the account, then clear the session.
  static Future<void> deleteAccount() async {
    final res = await _send(http.delete(
      Uri.parse('$_baseUrl/auth/me'),
      headers: await _authHeaders(),
    ));
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Failed to delete account');
    await clearSession();
  }

  /// GET /api/auth/me — verify token is still valid.
  ///
  /// Returns null ONLY when the server explicitly rejects the token
  /// (401/403) — that's a real logout. Network failures (no connectivity,
  /// timeout, backend briefly down) throw instead, so callers restoring a
  /// session on launch can keep the cached user rather than wiping a
  /// perfectly valid session because of a transient connectivity blip.
  static Future<ApiUser?> verifyToken() async {
    final res = await _send(http.get(
      Uri.parse('$_baseUrl/auth/me'),
      headers: await _authHeaders(),
    ), timeout: _authTimeout);
    if (res.statusCode == 200) {
      return ApiUser.fromJson(_body(res));
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      return null;
    }
    throw Exception('Unexpected response verifying session (${res.statusCode}).');
  }

  /// DELETE /api/sessions/:id
  static Future<void> deleteSession(String id) async {
    final res = await _send(http.delete(
      Uri.parse('$_baseUrl/sessions/$id'),
      headers: await _authHeaders(),
    ));
    if (res.statusCode != 200)
      throw Exception(_body(res)['error'] ?? 'Failed to delete');
  }

  /// GET /api/app-version?current=... — public, unauthenticated, reachable
  /// before sign-in (same reasoning as [login]: no Authorization header).
  /// Drives the in-app "update available" prompt; see AppVersionCheck.
  static Future<Map<String, dynamic>> checkAppVersion(String currentVersion) async {
    final res = await _send(http.get(
      Uri.parse('$_baseUrl/app-version').replace(
        queryParameters: {'current': currentVersion},
      ),
      headers: {'Content-Type': 'application/json'},
    ));
    if (res.statusCode != 200) {
      throw Exception(_body(res)['error'] ?? 'Could not check for updates');
    }
    return _body(res);
  }
}
