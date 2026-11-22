import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Thin interface over platform-secure storage (iOS Keychain / Android
/// Keystore-backed EncryptedSharedPreferences), so tests can substitute an
/// in-memory fake — `flutter_secure_storage` talks to real platform
/// channels that don't exist in the widget/unit-test sandbox, the same
/// reason ApiService's HTTP calls go through `http.runWithClient` in tests
/// rather than a real socket.
abstract class SecureStore {
  Future<void> write(String key, String value);
  Future<String?> read(String key);
  Future<void> delete(String key);
}

/// In-memory test double — `flutter_secure_storage`'s real platform
/// channel has no handler in the widget/unit-test sandbox and simply never
/// resolves (not even a quick thrown exception), which hangs
/// `pumpAndSettle`. Every test gets a fresh, empty instance from
/// `test/flutter_test_config.dart`; a test that needs to assert on exact
/// secure-storage content across multiple steps should assign its own
/// fresh `FakeSecureStore()` in its own `setUp` for isolation from any
/// other test.
@visibleForTesting
class FakeSecureStore implements SecureStore {
  final Map<String, String> data = {};
  /// Set true to simulate every call failing, as if the platform's secure
  /// storage were unavailable.
  bool failAll = false;

  @override
  Future<void> write(String key, String value) async {
    if (failAll) throw Exception('simulated secure storage failure');
    data[key] = value;
  }

  @override
  Future<String?> read(String key) async {
    if (failAll) throw Exception('simulated secure storage failure');
    return data[key];
  }

  @override
  Future<void> delete(String key) async {
    if (failAll) throw Exception('simulated secure storage failure');
    data.remove(key);
  }
}

class _FlutterSecureStore implements SecureStore {
  const _FlutterSecureStore();
  static const _storage = FlutterSecureStorage();

  // A platform secure-storage call that never gets a response (a stuck
  // Keychain/Keystore call, or simply no platform implementation present)
  // must never hang sign-in or session restore indefinitely — bounded the
  // same way ApiService bounds its own network calls.
  //
  // Real-device finding (Step 20C.2 QA, Vivo V2118, 2 GB RAM, Android 12):
  // 1 second was tuned assuming "single-digit milliseconds" Keystore
  // access, which held on faster hardware but not here — a cold app start
  // on this device has the Dart VM, Impeller/OpenGL and the Keystore's own
  // first unlock all contending for the CPU at once, and Android's
  // EncryptedSharedPreferences read took long enough under that load to
  // hit the old 1s timeout, which getToken() then silently treats as "no
  // token" (by design, so a transient read failure never blocks sign-in
  // entirely) — the practical effect was every app restart silently
  // signing the athlete out despite a valid, correctly-stored token
  // sitting right there on disk. 5s is still bounded (never hangs
  // indefinitely) but gives a slow device's Keystore enough room to
  // actually finish instead of being treated as a failure.
  static const _timeout = Duration(seconds: 5);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value).timeout(_timeout);
  @override
  Future<String?> read(String key) => _storage.read(key: key).timeout(_timeout);
  @override
  Future<void> delete(String key) => _storage.delete(key: key).timeout(_timeout);
}

/// Session-token storage, backed by platform-secure storage with a
/// one-time, verified migration away from the plaintext SharedPreferences
/// copy this app used before Step 19C.7.
///
/// Migration contract (Step 19C.7, "Migration from SharedPreferences"):
///   1. On first read after this ships, if secure storage has no token yet
///      but SharedPreferences still has the old one, write it to secure
///      storage.
///   2. Read it straight back from secure storage to verify the write
///      actually took (a Keychain/Keystore write can fail silently on some
///      devices/OS states).
///   3. Only once that verification succeeds does this remove the old
///      plaintext SharedPreferences copy — if verification fails, the
///      plaintext copy is left in place so sign-in keeps working, and the
///      migration is simply retried on the next read rather than risking
///      an exposed secret with nowhere safe to live.
/// A device that never had a token (a fresh install, or one that already
/// completed migration) just reads/writes secure storage directly — this
/// whole dance runs at most once per device.
class SecureTokenStore {
  SecureTokenStore._();

  static const _secureKey = 'sc_token'; // same logical key, new home
  static const _legacyPrefsKey = 'sc_token'; // where it used to live

  /// Test seam: swap in an in-memory fake, or one that simulates a
  /// read/write failure, instead of the real platform channel.
  @visibleForTesting
  static SecureStore store = const _FlutterSecureStore();

  static Future<String?> getToken() async {
    String? secure;
    try {
      secure = await store.read(_secureKey);
    } catch (_) {
      // Secure storage unreadable right now — fall through to the legacy
      // plaintext copy if one still exists, exactly like the migration
      // branch below does; otherwise this is a clean "not signed in", not
      // a crash.
      secure = null;
    }
    if (secure != null) return secure;

    // No token in secure storage yet — check for a pre-migration plaintext
    // copy. Absence here just means "signed out", not a migration case.
    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(_legacyPrefsKey);
    if (legacy == null) return null;

    try {
      await store.write(_secureKey, legacy);
      final verified = await store.read(_secureKey);
      if (verified != legacy) {
        // Write didn't actually take (or read back something else) —
        // leave the plaintext copy in place and keep using it rather than
        // lose a valid session or silently drop the secret with no
        // confirmed safe home for it. Retried on the next getToken() call.
        return legacy;
      }
      await prefs.remove(_legacyPrefsKey);
      return verified;
    } catch (_) {
      // Secure storage unavailable right now (e.g. device locked in a way
      // that blocks Keychain access) — fall back to the still-present
      // plaintext copy so sign-in keeps working; migration retries later.
      return legacy;
    }
  }

  static Future<void> saveToken(String token) async {
    try {
      await store.write(_secureKey, token);
      final verified = await store.read(_secureKey);
      if (verified != token) {
        // Could not confirm the write — do not also drop a plaintext copy
        // the caller might still be relying on; nothing else to do here,
        // since there was no legacy copy for a brand-new sign-in anyway.
        return;
      }
      // A fresh sign-in always writes secure storage directly, so there is
      // nothing to clear here except a stale legacy copy from a PREVIOUS
      // account on this device, which must never leak into this session.
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_legacyPrefsKey);
    } catch (_) {
      // Secure storage write failed outright — surface nothing further;
      // getToken() will simply return null until this is retried, which
      // correctly behaves as "not signed in" rather than exposing a
      // plaintext fallback for a session that was never confirmed secure.
    }
  }

  static Future<void> deleteToken() async {
    await store.delete(_secureKey).catchError((_) {});
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_legacyPrefsKey);
  }
}
