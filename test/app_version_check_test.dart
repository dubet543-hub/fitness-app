// Verification for the in-app "update available" prompt: ApiService's
// checkAppVersion() call and AppVersionCheck's wrapper around it. Same
// http.runWithClient/MockClient convention as
// test/motion_lab_api_service_test.dart — no real network call is made.

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:fitness_app/api_service.dart';
import 'package:fitness_app/services/app_version_check.dart';

Future<T> withMockHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request) handler,
) {
  return http.runWithClient(body, () => MockClient(handler));
}

http.Response jsonResponse(Object body, int status) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'SolidCore AMS',
      packageName: 'com.solidcore.ams',
      version: '1.0.1',
      buildNumber: '12',
      buildSignature: '',
      installerStore: null,
    );
  });

  group('ApiService.checkAppVersion', () {
    test('GET /app-version carries the running version, no auth header', () async {
      Uri? capturedUri;
      Map<String, String>? capturedHeaders;
      await withMockHttp(() async {
        await ApiService.checkAppVersion('1.0.1');
      }, (req) async {
        capturedUri = req.url;
        capturedHeaders = req.headers;
        return jsonResponse({
          'current': '1.0.1', 'latest': '1.0.1', 'minimum': '',
          'message': '', 'updateAvailable': false, 'updateRequired': false,
        }, 200);
      });
      expect(capturedUri!.path, endsWith('/app-version'));
      expect(capturedUri!.queryParameters['current'], '1.0.1');
      expect(capturedHeaders!.containsKey('Authorization'), false);
    });

    test('a non-200 response throws', () async {
      await expectLater(
        withMockHttp(
          () => ApiService.checkAppVersion('1.0.0'),
          (req) async => jsonResponse({'error': 'boom'}, 500),
        ),
        throwsException,
      );
    });
  });

  group('AppVersionCheck.check', () {
    test('maps a soft-nudge response', () async {
      final result = await withMockHttp(
        () => AppVersionCheck.check(),
        (req) async => jsonResponse({
          'updateAvailable': true, 'updateRequired': false,
          'message': 'Please update to 1.0.2',
        }, 200),
      );
      expect(result, isNotNull);
      expect(result!.updateAvailable, true);
      expect(result.updateRequired, false);
      expect(result.message, 'Please update to 1.0.2');
    });

    test('maps a hard-block response and fills in a default message when blank', () async {
      final result = await withMockHttp(
        () => AppVersionCheck.check(),
        (req) async => jsonResponse({
          'updateAvailable': true, 'updateRequired': true, 'message': '',
        }, 200),
      );
      expect(result!.updateRequired, true);
      expect(result.message, isNotEmpty);
    });

    test('a blank server config reports nothing', () async {
      final result = await withMockHttp(
        () => AppVersionCheck.check(),
        (req) async => jsonResponse({
          'updateAvailable': false, 'updateRequired': false, 'message': '',
        }, 200),
      );
      expect(result!.updateAvailable, false);
      expect(result.updateRequired, false);
    });

    test('a network failure fails open — returns null, never throws', () async {
      final result = await withMockHttp(
        () => AppVersionCheck.check(),
        (req) async => throw Exception('offline'),
      );
      expect(result, isNull);
    });

    test('a server error response fails open — returns null, never throws', () async {
      final result = await withMockHttp(
        () => AppVersionCheck.check(),
        (req) async => jsonResponse({'error': 'boom'}, 500),
      );
      expect(result, isNull);
    });
  });

  group('AppVersionCheck.storeUrl', () {
    test('always returns a valid https store link', () {
      final url = AppVersionCheck.storeUrl();
      expect(url, startsWith('https://'));
      expect(
        url.contains('play.google.com') || url.contains('apps.apple.com'),
        true,
      );
    });
  });
}
