import 'dart:async';

import 'package:fitness_app/services/secure_token_store.dart';

/// Runs once before every test file in this directory (a `flutter_test`
/// convention — no import needed in individual test files). Without this,
/// any test that exercises sign-in/session-restore (ApiService.getToken/
/// saveToken/clearSession) would hit the real flutter_secure_storage
/// platform channel, which has no handler in the test sandbox and hangs
/// `pumpAndSettle` instead of failing fast. A test that cares about exact
/// secure-storage content should still assign its own fresh
/// `FakeSecureStore()` in its own `setUp` for isolation from other tests —
/// this shared instance is only a safe default for every OTHER test that
/// merely needs sign-in flows to not hang.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  SecureTokenStore.store = FakeSecureStore();
  await testMain();
}
