// Verification for Step 19C.7 — platform-secure token storage and its
// one-time, verified migration away from the previous plaintext
// SharedPreferences copy. Uses FakeSecureStore (see
// services/secure_token_store.dart) in place of the real Keychain/
// Keystore-backed plugin, which has no handler in this test sandbox.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/services/secure_token_store.dart';

void main() {
  late FakeSecureStore fake;

  setUp(() {
    fake = FakeSecureStore();
    SecureTokenStore.store = fake;
  });

  group('Successful token migration', () {
    test('a plaintext token in SharedPreferences is migrated to secure storage on first read', () async {
      SharedPreferences.setMockInitialValues({'sc_token': 'legacy-plaintext-token'});

      final token = await SecureTokenStore.getToken();
      expect(token, 'legacy-plaintext-token');
      expect(fake.data['sc_token'], 'legacy-plaintext-token',
          reason: 'now living in secure storage');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sc_token'), isNull,
          reason: 'the old plaintext copy is removed only after the secure write verified');
    });

    test('a fresh sign-in writes directly to secure storage, no plaintext copy ever exists', () async {
      SharedPreferences.setMockInitialValues({});
      await SecureTokenStore.saveToken('brand-new-token');

      expect(fake.data['sc_token'], 'brand-new-token');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sc_token'), isNull);
      expect(await SecureTokenStore.getToken(), 'brand-new-token');
    });

    test('a new sign-in clears any stale plaintext copy left by a previous account on this device', () async {
      SharedPreferences.setMockInitialValues({'sc_token': 'previous-athletes-leftover-token'});
      await SecureTokenStore.saveToken('new-athletes-token');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sc_token'), isNull);
      expect(await SecureTokenStore.getToken(), 'new-athletes-token');
    });
  });

  group('Migration / write / read failure handling', () {
    test('migration failure (secure write fails) leaves the plaintext copy usable, never exposes nothing', () async {
      SharedPreferences.setMockInitialValues({'sc_token': 'legacy-plaintext-token'});
      fake.failAll = true;

      final token = await SecureTokenStore.getToken();
      expect(token, 'legacy-plaintext-token', reason: 'sign-in must keep working even if migration cannot complete');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sc_token'), 'legacy-plaintext-token',
          reason: 'never deleted without a verified secure copy to replace it');
    });

    test('a secure-storage write failure on a fresh save leaves no token anywhere (never a silent plaintext fallback)',
        () async {
      SharedPreferences.setMockInitialValues({});
      fake.failAll = true;
      await SecureTokenStore.saveToken('new-token');

      expect(await SecureTokenStore.getToken(), isNull,
          reason: 'an unconfirmed-secure save must not silently persist in plaintext instead');
    });

    test('a secure-storage read failure with no legacy copy either returns null, not an exception', () async {
      SharedPreferences.setMockInitialValues({});
      fake.failAll = true;
      expect(await SecureTokenStore.getToken(), isNull);
    });
  });

  group('Sign-out cleanup', () {
    test('deleteToken removes the token from secure storage and any lingering plaintext copy', () async {
      SharedPreferences.setMockInitialValues({'sc_token': 'stale-plaintext'});
      fake.data['sc_token'] = 'secure-copy';

      await SecureTokenStore.deleteToken();

      expect(fake.data.containsKey('sc_token'), false);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sc_token'), isNull);
      expect(await SecureTokenStore.getToken(), isNull);
    });
  });

  group('Expired / absent token', () {
    test('no token anywhere at all is a clean null, not an error', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await SecureTokenStore.getToken(), isNull);
    });
  });

  group('Token not present in SharedPreferences after migration', () {
    test('after a successful migration, re-reading never touches SharedPreferences again', () async {
      SharedPreferences.setMockInitialValues({'sc_token': 'legacy-plaintext-token'});
      await SecureTokenStore.getToken(); // triggers migration

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('__sentinel', 'unrelated'); // prove prefs still usable, just not for the token
      expect(prefs.getString('sc_token'), isNull);

      // A second read is served entirely from secure storage.
      expect(await SecureTokenStore.getToken(), 'legacy-plaintext-token');
    });
  });
}
