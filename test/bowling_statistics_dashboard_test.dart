// Verification for the Dashboard Bowling Statistics section
// (lib/screens/player_stats_screen.dart's Today tab) — renders with the
// default 7-day range, fetches from GET /sessions/bowling-stats (not
// /sessions), and displays the server's totals/overs/session-count
// verbatim. Backend-side date-range/aggregation correctness already has
// its own dedicated suite (backend/test-bowling-stats.js) — this covers
// only the widget's own rendering and request-shape, not re-deriving
// cricket-overs math client-side.

import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/player_stats_screen.dart';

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
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Bowling Statistics section fetches its own endpoint and renders the server totals', (t) async {
    http.Request? bowlingStatsRequest;

    await withMockHttp(() async {
      await t.pumpWidget(const MaterialApp(home: PlayerStatsScreen(initialTab: 2)));
      await t.pump(); // let initState's futures start
      await t.pump(const Duration(milliseconds: 50));
      await t.pump(const Duration(milliseconds: 50));
    }, (req) async {
      if (req.url.path.endsWith('/sessions/bowling-stats')) {
        bowlingStatsRequest = req;
        return jsonResponse({
          'from': '2026-11-01T00:00:00.000Z',
          'to': '2026-11-07T23:59:59.999Z',
          'totalBalls': 25,
          'oversWhole': 4,
          'oversRemainderBalls': 1,
          'oversDisplay': '4.1',
          'sessionCount': 3,
        }, 200);
      }
      if (req.url.path.endsWith('/sessions')) {
        return jsonResponse([], 200); // empty session history → AthleteMetrics.empty
      }
      return jsonResponse({'error': 'unexpected request'}, 404);
    });

    expect(bowlingStatsRequest, isNotNull, reason: 'the section must call its own dedicated endpoint');
    expect(bowlingStatsRequest!.url.path, endsWith('/sessions/bowling-stats'));
    expect(bowlingStatsRequest!.url.path, isNot(endsWith('//sessions')), reason: 'never the plain session-list endpoint');

    expect(find.text('Bowling Statistics'), findsOneWidget);
    expect(find.text('25'), findsOneWidget, reason: 'Total Balls Bowled');
    expect(find.text('4.1'), findsOneWidget, reason: 'Equivalent Overs');
    expect(find.text('3'), findsOneWidget, reason: 'Bowling Sessions');
  });

  testWidgets('a bowling-stats fetch failure shows an error, not a crash', (t) async {
    await withMockHttp(() async {
      await t.pumpWidget(const MaterialApp(home: PlayerStatsScreen(initialTab: 2)));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      await t.pump(const Duration(milliseconds: 50));
    }, (req) async {
      if (req.url.path.endsWith('/sessions/bowling-stats')) {
        return jsonResponse({'error': 'server error'}, 500);
      }
      return jsonResponse([], 200);
    });

    expect(find.text('Could not load bowling statistics'), findsOneWidget);
  });
}
