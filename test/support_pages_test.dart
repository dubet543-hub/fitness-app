import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/screens/support_pages.dart';

// Focused test over Step 17B's "Open source licenses" fix: it previously
// claimed to work (a SnackBar saying "Opening licenses…") while opening
// nothing at all. It now opens Flutter's own built-in license browser.
void main() {
  testWidgets("'Open source licenses' opens Flutter's built-in license page",
      (t) async {
    await t.pumpWidget(const MaterialApp(home: AboutPage()));
    await t.pumpAndSettle();

    await t.tap(find.text('Open source licenses'));
    await t.pumpAndSettle();

    expect(find.text('Opening licenses…'), findsNothing);
    // LicensePage renders the app name/version it was given, and its own
    // standard "Powered by Flutter" credit.
    expect(find.text('SolidCore'), findsWidgets);
    expect(find.textContaining('Powered by Flutter'), findsOneWidget);
  });
}
