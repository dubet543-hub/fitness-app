import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/personal_info_page.dart';

// Focused tests over the redesigned Edit Profile (Personal info) form:
// required-field validation (preserved exactly), the disabled email field,
// unsaved-changes discard confirmation, and the save attempt's offline
// error path. `PersonalInfoPage` is a *pushed* screen reached via the
// Profile tab's avatar/Edit action, so tests push it from a one-button host
// screen rather than mounting it as `MaterialApp.home` directly, matching
// the pattern already used for the Training Load and Wellness log tests.
Future<void> pumpPersonalInfo(WidgetTester t) async {
  // Without a mocked prefs channel, the token lookup inside
  // ApiService.updateProfile has nothing to respond to it and hangs rather
  // than failing fast.
  SharedPreferences.setMockInitialValues({});
  // The body is a ListView — tall enough to force the whole form (avatar,
  // name fields, email field + caption, Cancel/Save row) into the tree.
  t.view.physicalSize = const Size(390, 1200);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);

  await t.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(builder: (ctx) => Center(
        child: ElevatedButton(
          onPressed: () => Navigator.push(ctx, MaterialPageRoute(
              builder: (_) => const PersonalInfoPage(
                  name: 'Jordan Lee', email: 'jordan@example.com'))),
          child: const Text('Open personal info'),
        ),
      )),
    ),
  ));
  await t.pumpAndSettle();
  await t.tap(find.text('Open personal info'));
  await t.pumpAndSettle();
}

Future<void> tapText(WidgetTester t, String text) async {
  final finder = find.text(text);
  await t.ensureVisible(finder);
  await t.pump();
  await t.tap(finder);
}

void main() {
  testWidgets('pre-fills first/last name from the combined name, and locks email',
      (t) async {
    await pumpPersonalInfo(t);

    expect(find.widgetWithText(TextFormField, 'Jordan'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Lee'), findsOneWidget);
    final emailField = findField(t, 'jordan@example.com');
    expect(emailField.enabled, isFalse);
  });

  testWidgets('clearing the first name and saving shows the existing Required error',
      (t) async {
    await pumpPersonalInfo(t);

    await t.enterText(find.widgetWithText(TextFormField, 'Jordan'), '');
    await tapText(t, 'Save changes');
    await t.pump();

    expect(find.text('Required'), findsOneWidget);
  });

  testWidgets('saving (offline) fails gracefully and re-enables the form', (t) async {
    await pumpPersonalInfo(t);

    await t.enterText(find.widgetWithText(TextFormField, 'Jordan'), 'Jordy');
    await tapText(t, 'Save changes');
    // The mocked HTTP layer in this test environment resolves (with an
    // error status) fast enough that the transient spinner isn't reliably
    // observable a frame later, so this only asserts the settled outcome:
    // the attempt fails without crashing, and the form is left usable.
    await t.pumpAndSettle();

    expect(find.text('Saving…'), findsNothing);
    expect(find.text('Save changes'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Jordy'), findsOneWidget);
  });

  testWidgets('cancelling an untouched form pops with no confirmation', (t) async {
    await pumpPersonalInfo(t);

    await tapText(t, 'Cancel');
    await t.pumpAndSettle();

    expect(find.text('Discard these changes?'), findsNothing);
    expect(find.text('Open personal info'), findsOneWidget);
  });

  testWidgets("cancelling a dirty form prompts, and 'Keep editing' preserves it",
      (t) async {
    await pumpPersonalInfo(t);

    await t.enterText(find.widgetWithText(TextFormField, 'Jordan'), 'Jordy');
    await tapText(t, 'Cancel');
    await t.pumpAndSettle();
    expect(find.text('Discard these changes?'), findsOneWidget);

    await tapText(t, 'Keep editing');
    await t.pumpAndSettle();

    expect(find.text('Discard these changes?'), findsNothing);
    expect(find.widgetWithText(TextFormField, 'Jordy'), findsOneWidget);
  });

  testWidgets("cancelling a dirty form and choosing 'Discard' pops the screen",
      (t) async {
    await pumpPersonalInfo(t);

    await t.enterText(find.widgetWithText(TextFormField, 'Jordan'), 'Jordy');
    await tapText(t, 'Cancel');
    await t.pumpAndSettle();
    await tapText(t, 'Discard');
    await t.pumpAndSettle();

    expect(find.text('Open personal info'), findsOneWidget);
  });
}

TextFormField findField(WidgetTester t, String text) =>
    t.widget<TextFormField>(find.widgetWithText(TextFormField, text));
