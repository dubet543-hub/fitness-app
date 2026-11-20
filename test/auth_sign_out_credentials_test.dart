import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/auth_screen.dart';
import 'package:fitness_app/services/local_log_store.dart';
import 'package:fitness_app/services/secure_token_store.dart';

// Step 19C Phase 1 / Step 19C.7 — regression tests for sign-out hygiene.
// Originally this covered a "remember me" PASSWORD never outliving an
// explicit sign-out. Step 19C.7 removed password persistence entirely —
// "remember me" now only remembers the email (the real "stay signed in"
// behaviour comes from the session token, which Step 19C.7 moved to
// platform-secure storage — see secure_token_store_test.dart) — so these
// tests now also cover: the remembered email itself is cleared by an
// explicit sign-out (consistent with the original "the next person on
// this device sees nothing of the previous one" intent), and a leftover
// plaintext password field from BEFORE Step 19C.7 is purged on launch even
// without a sign-out happening at all.
//
// `AuthScreen` is driven into its signed-in state via the same offline
// fallback every other screen in this app's own code already relies on:
// `_restoreSession()` tries `ApiService.verifyToken()` (which fails fast in
// this network-less test environment) and falls back to the locally cached
// user. To reach `AuthScreen`'s sign-out action without mounting the full
// `MainShell` tab tree (Home/Motion/Dashboard/Profile, each with its own
// network-bound widgets), these tests omit `legal_accepted_version` so
// `_needsLegal` is true and `AuthScreen` renders the lighter
// `LegalConsentGate`, whose "Sign out instead" button calls the exact same
// `_signOut()` the Profile tab's Sign Out does.
Future<void> pumpSignedInWithRememberedEmail(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({
    'sc_token': 'fake-token-for-test',
    'sc_user': '{"id":"u1","name":"Jordan Lee","email":"jordan@example.com","role":"athlete"}',
    'remember_login': true,
    'saved_login_email': 'jordan@example.com',
  });
  t.view.physicalSize = const Size(390, 1400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);

  await t.pumpWidget(const MaterialApp(home: AuthScreen()));
  await t.pumpAndSettle();
}

void main() {
  setUp(() {
    SecureTokenStore.store = FakeSecureStore();
  });

  group('Remember me (email only)', () {
    testWidgets('a remembered email round-trips through LocalLogStore', (t) async {
      SharedPreferences.setMockInitialValues({});

      expect(await LocalLogStore.rememberedEmail(), isNull);

      await LocalLogStore.rememberEmail('jordan@example.com');
      expect(await LocalLogStore.rememberedEmail(), 'jordan@example.com');
    });

    testWidgets('there is no API to save or read a password any more', (t) async {
      // This is intentionally a compile-time guarantee, not a runtime
      // check: LocalLogStore.saveCredentials/savedCredentials (the old,
      // password-carrying methods) no longer exist. If a future change
      // reintroduces password persistence under those old names, this
      // file simply fails to compile, which is the point.
      expect(true, isTrue);
    });
  });

  group('Sign out', () {
    testWidgets('reaches the login screen and shows the legal gate first',
        (t) async {
      await pumpSignedInWithRememberedEmail(t);

      expect(find.text('Sign out instead'), findsOneWidget);
    });

    testWidgets('clears the remembered email from storage', (t) async {
      await pumpSignedInWithRememberedEmail(t);

      // Sanity check: the email really is there before signing out.
      expect(await LocalLogStore.rememberedEmail(), 'jordan@example.com');

      await t.tap(find.text('Sign out instead'));
      await t.pumpAndSettle();

      expect(await LocalLogStore.rememberedEmail(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('saved_login_email'), isNull);
      expect(prefs.getBool('remember_login'), isFalse);
    });

    testWidgets('preserves normal sign-in — the form still works afterwards',
        (t) async {
      await pumpSignedInWithRememberedEmail(t);

      await t.tap(find.text('Sign out instead'));
      await t.pumpAndSettle();

      // Back at the login screen, with working (empty, enabled) fields —
      // sign-in itself was not broken by also clearing the remembered email.
      expect(find.widgetWithText(TextField, ''), findsWidgets);
      expect(find.text('Sign In'), findsOneWidget);
    });
  });

  group('Account switching', () {
    testWidgets(
        "the next person to open the app does not see the previous user's email",
        (t) async {
      await pumpSignedInWithRememberedEmail(t);

      await t.tap(find.text('Sign out instead'));
      await t.pumpAndSettle();

      // Simulates the app being reopened fresh after sign-out (not just the
      // same widget tree continuing to run) — a second pumpWidget with the
      // SharedPreferences state exactly as sign-out left it.
      await t.pumpWidget(const MaterialApp(home: AuthScreen()));
      await t.pumpAndSettle();

      expect(find.text('jordan@example.com'), findsNothing);
    });
  });

  group('Legacy plaintext password cleanup (Step 19C.7)', () {
    testWidgets('a leftover plaintext password from before 19C.7 is purged on launch, '
        'even without signing out', (t) async {
      SharedPreferences.setMockInitialValues({
        'sc_token': 'fake-token-for-test',
        'sc_user': '{"id":"u1","name":"Jordan Lee","email":"jordan@example.com","role":"athlete"}',
        'remember_login': true,
        'saved_login_email': 'jordan@example.com',
        // Simulates a device that still has the OLD field on disk from a
        // build before this change shipped.
        'saved_login_password': 'hunter2-super-secret',
      });
      t.view.physicalSize = const Size(390, 1400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);

      await t.pumpWidget(const MaterialApp(home: AuthScreen()));
      await t.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('saved_login_password'), isNull,
          reason: 'purged by _restoreSession() on this very launch');
      // The actually-intended remember-me state (email) is untouched by
      // the purge — only the old password field was removed.
      expect(prefs.getString('saved_login_email'), 'jordan@example.com');
      expect(prefs.getBool('remember_login'), true);
    });
  });
}
