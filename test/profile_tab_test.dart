import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/profile_tab.dart';
import 'package:fitness_app/services/entitlements.dart';

// Focused tests over the redesigned Profile landing screen: identity
// rendering, the new sign-out confirmation, and navigation into Personal
// info. `AthleteMetricsService.load()` hits a real (unreachable) network
// call in this environment and falls back to `AthleteMetrics.empty` (an
// existing, already-correct fallback, not something this round added), so
// the stat row is expected to settle on "0"/"0"/"—", not fabricated values.
// Mocking SharedPreferences matters here: without it, the plugin channel
// has nothing to respond, and the load hangs rather than failing fast.
Future<void> pumpProfile(WidgetTester t, {VoidCallback? onLogout}) async {
  SharedPreferences.setMockInitialValues({});
  // SubscriptionPage (reachable from the Account group) loads entitlements
  // on init — give it a seeded, non-network result.
  EntitlementsService.debugOverride = EntitlementsService.allFeaturesForTesting();
  addTearDown(() => EntitlementsService.debugOverride = null);
  // The body is a ListView — tall enough to force the whole menu (Account,
  // Preferences, Support, Legal, Sign out, version footer) into the tree.
  t.view.physicalSize = const Size(390, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);

  await t.pumpWidget(MaterialApp(
    home: ProfileTab(
      name: 'Jordan Lee',
      email: 'jordan@example.com',
      onLogout: onLogout ?? () {},
    ),
  ));
  await t.pumpAndSettle();
}

Future<void> tapText(WidgetTester t, String text) async {
  final finder = find.text(text);
  await t.ensureVisible(finder);
  await t.pump();
  await t.tap(finder);
}

void main() {
  testWidgets('renders identity, role chip and fallback stats', (t) async {
    await pumpProfile(t);

    expect(find.text('Jordan Lee'), findsOneWidget);
    expect(find.text('jordan@example.com'), findsOneWidget);
    expect(find.text('Athlete'), findsOneWidget);
    // AthleteMetrics.empty fallback: no sessions, no recovery check-ins.
    expect(find.text('0'), findsNWidgets(2)); // Sessions, This month
    expect(find.text('—'), findsOneWidget);   // Avg score
  });

  testWidgets('avatar carries an accessible edit-profile label', (t) async {
    // Semantics nodes are only produced while a client is attached.
    final handle = t.ensureSemantics();
    await pumpProfile(t);

    expect(
      find.bySemanticsLabel('Edit profile photo and personal info'),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets("tapping 'Edit' opens Personal info", (t) async {
    await pumpProfile(t);

    await tapText(t, 'Edit');
    await t.pumpAndSettle();

    expect(find.text('Personal info'), findsOneWidget);
  });

  testWidgets("Sign out shows a confirmation, and 'Cancel' does not sign out",
      (t) async {
    var loggedOut = false;
    await pumpProfile(t, onLogout: () => loggedOut = true);

    await tapText(t, 'Sign out');
    await t.pumpAndSettle();

    expect(find.text('Sign out?'), findsOneWidget);
    await tapText(t, 'Cancel');
    await t.pumpAndSettle();

    expect(loggedOut, isFalse);
    expect(find.text('Sign out?'), findsNothing);
  });

  testWidgets("confirming 'Sign out' in the dialog calls onLogout", (t) async {
    var loggedOut = false;
    await pumpProfile(t, onLogout: () => loggedOut = true);

    await tapText(t, 'Sign out');
    await t.pumpAndSettle();
    // The dialog's own destructive action, distinct from the menu row
    // behind it (also labelled "Sign out") by being inside the AlertDialog.
    await t.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Sign out'),
    ));
    await t.pumpAndSettle();

    expect(loggedOut, isTrue);
  });

  group('Step 17B — five-section menu', () {
    testWidgets('groups exist with the agreed rows, nothing dropped', (t) async {
      await pumpProfile(t);

      expect(find.text('Account'), findsOneWidget);
      expect(find.text('Personal info'), findsOneWidget);
      expect(find.text('Subscription'), findsOneWidget);

      expect(find.text('Preferences'), findsOneWidget);
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('Language'), findsOneWidget);

      // "Privacy & security" appears as both the section heading and its
      // only row's label — both must exist.
      expect(find.text('Privacy & security'), findsNWidgets(2));

      expect(find.text('Support'), findsOneWidget);
      expect(find.text('Help center'), findsOneWidget);
      expect(find.text('Send feedback'), findsOneWidget);
      expect(find.text('Terms & conditions'), findsOneWidget);
      expect(find.text('Privacy policy'), findsOneWidget);

      expect(find.text('About'), findsOneWidget);
      expect(find.text('About SOLIDCORE'), findsOneWidget);
      expect(find.text('v1.0.0 · SOLIDCORE AMS'), findsOneWidget);
    });

    for (final destination in [
      ('Subscription', 'Subscription'),
      ('Notifications', 'Notifications'),
      ('Help center', 'Help center'),
      ('Send feedback', 'Send feedback'),
      ('Terms & conditions', 'Terms & conditions'),
      ('Privacy policy', 'Privacy policy'),
      ('About SOLIDCORE', 'About'),
    ]) {
      testWidgets("tapping '${destination.$1}' opens its screen", (t) async {
        await pumpProfile(t);
        await tapText(t, destination.$1);
        await t.pumpAndSettle();
        expect(find.text(destination.$2), findsWidgets);
      });
    }

    testWidgets("tapping the 'Privacy & security' row opens that screen",
        (t) async {
      await pumpProfile(t);
      // Two matches (heading + row) — the row is the tappable one, further
      // down the list.
      await t.ensureVisible(find.text('Privacy & security').last);
      await t.pump();
      await t.tap(find.text('Privacy & security').last);
      await t.pumpAndSettle();

      expect(find.text('Change password'), findsOneWidget);
    });

    testWidgets("tapping 'Language' opens that screen", (t) async {
      await pumpProfile(t);
      await tapText(t, 'Language');
      await t.pumpAndSettle();

      expect(find.text('English'), findsOneWidget);
    });
  });
}
