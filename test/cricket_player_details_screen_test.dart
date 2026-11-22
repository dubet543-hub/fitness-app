// Verification for Step 22 — the mandatory Cricket Player Details form:
// required-field validation, prefilling from an existing (possibly
// partial) profile, the minor/guardian-consent conditional field, and a
// full successful submission driving ApiService.saveCricketProfile and
// the onSaved callback. Uses the same withMockHttp pattern as the rest of
// this suite's API-backed widget tests.

import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/api_service.dart';
import 'package:fitness_app/screens/cricket_player_details_screen.dart';
import 'package:fitness_app/widgets/legal_consent.dart';

Future<T> withMockHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request) handler,
) {
  return http.runWithClient(body, () => MockClient(handler));
}

http.Response jsonResponse(Object body, int status) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Widget wrap(Widget child) => MaterialApp(home: child);

/// Taps a widget after scrolling it into view — the form is long enough
/// that "Save & Continue" and the consent checkboxes sit well below a
/// default-size test surface otherwise.
Future<void> tapVisible(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  await t.tap(finder);
}

/// Taps the LegalAgreementCheckbox's own tick-box square specifically —
/// not the label text, which contains "Terms & Conditions"/"Privacy
/// Policy" TapGestureRecognizers of its own, and a tap landing on either
/// of THOSE opens that legal page instead of toggling the checkbox.
Future<void> tapPrivacyCheckbox(WidgetTester t) async {
  final box = find.descendant(
    of: find.byType(LegalAgreementCheckbox),
    matching: find.byType(AnimatedContainer),
  );
  await t.ensureVisible(box);
  await t.pumpAndSettle();
  await t.tap(box);
}

void main() {
  // ApiService.saveCricketProfile() reads/writes via SharedPreferences
  // (through SecureTokenStore's token lookup and ApiService.saveUser's
  // cache write) — without this, SharedPreferences.getInstance() hits an
  // unmocked platform channel and hangs indefinitely rather than failing
  // fast, same reason every other API-backed test in this suite sets it.
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Save & Continue is blocked when required fields are empty — no API call is ever made', (t) async {
    var called = false;
    await withMockHttp(() async {
      await t.pumpWidget(wrap(CricketPlayerDetailsScreen(
        email: 'player@test.com',
        onSaved: (_) => called = true,
        onSignOut: () {},
      )));
      await t.pumpAndSettle();
      await tapVisible(t, find.text('Save & Continue'));
      await t.pumpAndSettle();
    }, (req) async {
      called = true; // would mean the request fired despite missing fields
      return jsonResponse({'error': 'should not be called'}, 400);
    });

    expect(called, false, reason: 'the form must validate locally before ever calling the API');
    expect(find.text('Full name is required'), findsOneWidget);
  });

  testWidgets('prefills every field from an existing (complete) profile', (t) async {
    await withMockHttp(() async {
      await t.pumpWidget(wrap(CricketPlayerDetailsScreen(
        email: 'player@test.com',
        existing: const {
          'fullName': 'Vinay Manwatkar',
          'dateOfBirth': '2000-05-15T00:00:00.000Z',
          'mobileNumber': '+91 98765 43210',
          'city': 'Mumbai',
          'state': 'Maharashtra',
          'primaryRole': 'Batsman',
          'battingStyle': 'Right-Handed',
          'bowlingStyle': 'Does Not Bowl',
          'playingLevel': 'Academy/Club',
          'clubAcademyName': 'Mumbai Cricket Academy',
        },
        onSaved: (_) {},
        onSignOut: () {},
      )));
      await t.pumpAndSettle();
    }, (req) async => jsonResponse({}, 200));

    expect(find.text('Vinay Manwatkar'), findsOneWidget);
    expect(find.text('15/05/2000'), findsOneWidget);
    expect(find.text('+91 98765 43210'), findsOneWidget);
    expect(find.text('Mumbai'), findsOneWidget);
    expect(find.text('Maharashtra'), findsOneWidget);
    expect(find.text('Batsman'), findsOneWidget);
    expect(find.text('Mumbai Cricket Academy'), findsOneWidget);
  });

  testWidgets('a pre-filled adult profile shows no guardian-consent field', (t) async {
    await withMockHttp(() async {
      await t.pumpWidget(wrap(CricketPlayerDetailsScreen(
        email: 'player@test.com',
        existing: const { 'dateOfBirth': '2000-05-15T00:00:00.000Z' },
        onSaved: (_) {},
        onSignOut: () {},
      )));
      await t.pumpAndSettle();
    }, (req) async => jsonResponse({}, 200));

    expect(find.textContaining('Guardian'), findsNothing);
  });

  testWidgets('a pre-filled minor profile shows the guardian-consent field, and blocks submission without it', (t) async {
    final now = DateTime.now();
    final minorDob = DateTime(now.year - 15, now.month, now.day).toIso8601String();
    var apiCalled = false;

    await withMockHttp(() async {
      await t.pumpWidget(wrap(CricketPlayerDetailsScreen(
        email: 'player@test.com',
        existing: {
          'fullName': 'Young Player',
          'dateOfBirth': minorDob,
          'mobileNumber': '+91 98765 43210',
          'city': 'Pune',
          'state': 'Maharashtra',
          'primaryRole': 'Bowler',
          'battingStyle': 'Right-Handed',
          'bowlingStyle': 'Right-Arm Fast',
          'playingLevel': 'School',
        },
        onSaved: (_) {},
        onSignOut: () {},
      )));
      await t.pumpAndSettle();

      expect(find.textContaining('parent or guardian'), findsOneWidget);

      // Fill the privacy checkbox only, not guardian consent, then submit.
      await tapPrivacyCheckbox(t);
      await t.pumpAndSettle();
      await tapVisible(t, find.text('Save & Continue'));
      await t.pumpAndSettle();
    }, (req) async {
      apiCalled = true;
      return jsonResponse({}, 200);
    });

    expect(apiCalled, false, reason: 'a minor without guardian consent must never reach the API');
    expect(find.text('Guardian consent is required for players under 18.'), findsOneWidget);
  });

  testWidgets('a fully valid submission calls the API and invokes onSaved with the returned user', (t) async {
    ApiUser? saved;
    http.Request? captured;

    await withMockHttp(() async {
      await t.pumpWidget(wrap(CricketPlayerDetailsScreen(
        email: 'player@test.com',
        existing: const {
          'fullName': 'Vinay Manwatkar',
          'dateOfBirth': '2000-05-15T00:00:00.000Z',
          'mobileNumber': '+91 98765 43210',
          'city': 'Mumbai',
          'state': 'Maharashtra',
          'primaryRole': 'Batsman',
          'battingStyle': 'Right-Handed',
          'bowlingStyle': 'Does Not Bowl',
          'playingLevel': 'Academy/Club',
        },
        onSaved: (u) => saved = u,
        onSignOut: () {},
      )));
      await t.pumpAndSettle();

      await tapPrivacyCheckbox(t);
      await t.pumpAndSettle();
      await tapVisible(t, find.text('Save & Continue'));
      // Not pumpAndSettle(): the button shows an indeterminate
      // CircularProgressIndicator while _saving, which animates forever
      // and never lets pumpAndSettle converge. Pump a few times instead,
      // enough to process the tap's setState and the mocked request's
      // resolution (each pump drains one more level of microtasks).
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }, (req) async {
      captured = req;
      return jsonResponse({
        'user': {
          'id': 'u1', 'name': 'Vinay Manwatkar', 'email': 'player@test.com', 'role': 'athlete',
          'profileComplete': true,
          'cricketProfile': {'fullName': 'Vinay Manwatkar', 'primaryRole': 'Batsman'},
        },
      }, 200);
    });

    expect(captured, isNotNull);
    expect(captured!.method, 'PUT');
    expect(captured!.url.path, endsWith('/auth/cricket-profile'));
    final sent = jsonDecode(captured!.body) as Map<String, dynamic>;
    expect(sent['privacyAcknowledged'], true);
    expect(sent['fullName'], 'Vinay Manwatkar');

    expect(saved, isNotNull);
    expect(saved!.profileComplete, true);
  });
}
