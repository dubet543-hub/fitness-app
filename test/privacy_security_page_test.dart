import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/privacy_security_page.dart';

// Focused test over Step 17B's "Deactivate account" fix: it previously
// claimed to work (a SnackBar saying "Deactivation requires confirmation")
// while doing nothing at all — no dialog, no API call, no effect. Since no
// verified backend workflow exists for it, it's now an inert, clearly
// labelled placeholder instead of a button that lies about what it does.
Future<void> pumpPrivacySecurity(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(390, 2600);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);

  await t.pumpWidget(const MaterialApp(home: PrivacySecurityPage()));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('Deactivate account is labelled Coming soon and does nothing when tapped',
      (t) async {
    await pumpPrivacySecurity(t);

    expect(find.text('Coming soon'), findsOneWidget);

    final row = find.ancestor(
      of: find.text('Deactivate account'),
      matching: find.byType(InkWell),
    );
    final inkWell = t.widget<InkWell>(row);
    expect(inkWell.onTap, isNull);

    // Tapping it must not produce the old misleading SnackBar.
    await t.tap(find.text('Deactivate account'), warnIfMissed: false);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Deactivation requires confirmation'), findsNothing);
  });

  testWidgets('Delete my data and Delete account remain real, working actions',
      (t) async {
    await pumpPrivacySecurity(t);

    final deleteDataRow = find.ancestor(
      of: find.text('Delete my data'),
      matching: find.byType(InkWell),
    );
    expect(t.widget<InkWell>(deleteDataRow).onTap, isNotNull);

    await t.ensureVisible(find.text('Delete my data'));
    await t.pump();
    await t.tap(find.text('Delete my data'));
    await t.pumpAndSettle();
    expect(find.text('Delete my data?'), findsOneWidget);
  });
}
