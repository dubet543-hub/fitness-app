import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/api_service.dart';

// Caught via real-device testing: a backend that predates the Cricket
// Onboarding feature (or a stale local cache written before it) sends no
// profileComplete field at all. ApiUser.fromJson must treat that absence
// as "not gated" (true) — the same zero-behavior-change-until-enabled
// default the gate itself uses server-side — never as "gated" (false),
// which would force every user into a dead-end onboarding screen the
// moment the app talks to any such backend.
void main() {
  group('ApiUser.fromJson — profileComplete absent-field default', () {
    Map<String, dynamic> baseJson() => {
          'id': 'u1', 'name': 'Test', 'email': 't@example.com', 'role': 'athlete',
        };

    test('field entirely absent (pre-Step-22 server or stale cache) defaults to true', () {
      final user = ApiUser.fromJson(baseJson());
      expect(user.profileComplete, isTrue);
    });

    test('an explicit false from a gate-aware server is respected', () {
      final user = ApiUser.fromJson({...baseJson(), 'profileComplete': false});
      expect(user.profileComplete, isFalse);
    });

    test('an explicit true from a gate-aware server is respected', () {
      final user = ApiUser.fromJson({...baseJson(), 'profileComplete': true});
      expect(user.profileComplete, isTrue);
    });
  });
}
