// Verification for Step 19C.11, Phase 6 — ApiService.changePassword saves
// the fresh token the backend now returns (its own session's token was
// minted with the now-stale tokenVersion too, and would otherwise be
// rejected on the very next request after a successful change).

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/api_service.dart';
import 'package:fitness_app/services/secure_token_store.dart';

Future<T> withMockHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request) handler,
) {
  return http.runWithClient(body, () => MockClient(handler));
}

http.Response jsonResponse(Object body, int status) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SecureTokenStore.store = FakeSecureStore();
    SharedPreferences.setMockInitialValues({'sc_token': 'old-token'});
  });

  test('a successful change saves the fresh token the backend returns', () async {
    await withMockHttp(
      () => ApiService.changePassword(currentPassword: 'old', newPassword: 'new-strong-password'),
      (req) async => jsonResponse({'message': 'Password updated', 'token': 'fresh-token-after-change'}, 200),
    );
    expect(await ApiService.getToken(), 'fresh-token-after-change');
  });

  test('a response with no token field leaves the existing session token untouched', () async {
    await withMockHttp(
      () => ApiService.changePassword(currentPassword: 'old', newPassword: 'new-strong-password'),
      (req) async => jsonResponse({'message': 'Password updated'}, 200),
    );
    expect(await ApiService.getToken(), 'old-token');
  });

  test('a failed change never touches the stored token', () async {
    await withMockHttp(
      () async {
        try {
          await ApiService.changePassword(currentPassword: 'wrong', newPassword: 'new-strong-password');
        } catch (_) {}
      },
      (req) async => jsonResponse({'error': 'Current password is incorrect'}, 401),
    );
    expect(await ApiService.getToken(), 'old-token');
  });
}
