import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/units_language_page.dart';

// Focused tests over Step 17B's Language-page fix: since no localization
// system exists anywhere in the app, users must not be left thinking they
// can switch languages. Only English is selectable; every other language
// is shown but inert and labelled "Coming soon"; a previously-saved
// non-English preference is preserved (never deleted) and surfaced
// honestly as "saved but not yet applied," not silently reset to English.
Future<void> pumpLanguage(WidgetTester t, {Map<String, Object>? prefs}) async {
  SharedPreferences.setMockInitialValues(prefs ?? {});
  t.view.physicalSize = const Size(390, 3000);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);

  await t.pumpWidget(const MaterialApp(home: UnitsLanguagePage()));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('with no saved preference, only English is applied and selectable',
      (t) async {
    await pumpLanguage(t);

    expect(find.text('SOLIDCORE is currently available in English only. '
        'More languages are coming soon.'), findsOneWidget);
    expect(find.text('Currently applied'), findsOneWidget);
    expect(find.text('Coming soon'), findsNWidgets(35)); // every non-English row

    final englishRow = find.ancestor(
      of: find.text('English'),
      matching: find.byType(InkWell),
    );
    expect(t.widget<InkWell>(englishRow).onTap, isNotNull);

    final spanishRow = find.ancestor(
      of: find.text('Español'),
      matching: find.byType(InkWell),
    );
    expect(t.widget<InkWell>(spanishRow).onTap, isNull);
  });

  testWidgets('a previously-saved non-English preference is preserved, not deleted',
      (t) async {
    await pumpLanguage(t, prefs: {'setting_language': 'es'});

    // The saved choice is still visible and explained, not silently reset.
    expect(find.textContaining('Your saved preference (Español)'), findsWidgets);
    expect(find.text('Saved — not yet applied'), findsOneWidget);
    // English remains what's actually applied.
    expect(find.text('Currently applied'), findsOneWidget);

    // Confirm the stored value itself was left untouched.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('setting_language'), 'es');
  });

  testWidgets('tapping English updates the saved preference', (t) async {
    await pumpLanguage(t, prefs: {'setting_language': 'es'});

    await t.tap(find.text('English'));
    await t.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('setting_language'), 'en');
    expect(find.text('Saved — not yet applied'), findsNothing);
  });

  testWidgets('tapping a non-English language has no effect', (t) async {
    await pumpLanguage(t);

    await t.tap(find.text('Français'), warnIfMissed: false);
    await t.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('setting_language'), isNull);
  });
}
