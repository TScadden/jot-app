import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_connections_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/connections/tracker_setup_button.dart';

import 'onboarding_fix_vera_test.dart' show RecordingHC;
import 'test_helpers.dart';

void main() {
  Widget app({
    bool isIOS = false,
    bool unavailable = false,
    bool connected = false,
    bool stagingHealthDisabled = false,
    bool stagingPreAccount = false,
    Future<void> Function(HealthPickerSource)? stagingPermissionTest,
    Future<void> Function()? request,
    VoidCallback? skip,
    HealthPickerVerifier? verifier,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: UniversalHealthPicker(
          isIOS: isIOS,
          canRequest: !unavailable && !connected,
          unavailable: unavailable,
          stagingHealthDisabled: stagingHealthDisabled,
          stagingPreAccount: stagingPreAccount,
          stagingPermissionTest: stagingPermissionTest,
          isConnected: connected,
          onContinue: request ?? () async {},
          onSkip: skip ?? () {},
          verifySource: verifier,
        ),
      ),
    );
  }

  Finder source(HealthPickerSource item) {
    return find.byKey(ValueKey('health_source_${item.name}'));
  }

  testWidgets('iPhone and Android have the same provider options and order',
      (tester) async {
    for (final ios in [false, true]) {
      await tester.pumpWidget(app(isIOS: ios));
      await tester.pumpAndSettle();
      final found = tester.widgetList<ListTile>(
        find.byType(ListTile, skipOffstage: false),
      );
      expect(
        found.map((tile) => tile.key).toList(),
        HealthPickerSource.values
            .map((s) => ValueKey('health_source_${s.name}'))
            .toList(),
      );
      expect(find.text('Skip for now'), findsOneWidget);
    }
  });

  testWidgets('all six provider options render the correct bundled app icon',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final ios in [false, true]) {
      await tester.pumpWidget(app(isIOS: ios));
      await tester.pumpAndSettle();
      final expected = [
        ios ? 'apple_health' : 'health_connect',
        'oura', 'google_health', 'garmin_connect', 'samsung_health', 'withings',
      ];
      for (var index = 0; index < HealthPickerSource.values.length; index++) {
        final row = source(HealthPickerSource.values[index]);
        await tester.scrollUntilVisible(row, 150);
        final logo = find.descendant(of: row, matching: find.byType(Image));
        expect(logo, findsOneWidget);
        final path = 'assets/health_providers/${expected[index]}.png';
        expect(imageAssetName(tester.widget<Image>(logo)), path);
        await tester.runAsync(() async {
          expect((await rootBundle.load(path)).lengthInBytes, greaterThan(0));
        });
      }
    }
  });

  testWidgets('themed pre-account picker keeps disclosure, grant-only reads and skip warning',
      (tester) async {
    final hc = RecordingHC(isIOS: false, granted: <String>{})
      ..grantedOnRequest = HealthConnectService.requiredPermissions.toSet();
    var advances = 0;
    await tester.pumpWidget(MaterialApp(
      theme: BanditOnboardingStyle.apply(notelDarkTheme()),
      home: OnboardingConnectionsScreen(
        onBack: () {},
        onNavigateNext: () => advances++,
        healthConnectService: hc,
        preAccount: true,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(UniversalHealthPicker), findsOneWidget);
    expect(hc.readProbeCalls, isEmpty);
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();
    expect(find.text('Skip Health Connect?'), findsOneWidget);
    expect(advances, 0);
    await tester.tap(find.text('Connect instead'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(source(HealthPickerSource.phone));
    await tester.tap(source(HealthPickerSource.phone));
    await tester.pumpAndSettle();
    expect(find.text('Check for data'), findsNothing);
    await tester.tap(find.text('Continue to Health Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Connect Health Connect?'), findsOneWidget);
    expect(hc.calls, isNot(contains('requestPermissionsGrantOnly')));
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(hc.calls, contains('requestPermissionsGrantOnly'));
    expect(hc.calls, isNot(contains('requestPermissions')));
    expect(hc.readProbeCalls, isEmpty);
    expect(find.text('Next'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(advances, 1);
  });

  testWidgets('tracker guides do not request permission without confirmation',
      (tester) async {
    var requests = 0;
    await tester.pumpWidget(app(request: () async { requests++; }));
    await tester.tap(source(HealthPickerSource.oura));
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.textContaining('No data from this source has been verified'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(requests, 0);
    await tester.tap(source(HealthPickerSource.oura));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue to Health Connect'));
    await tester.pumpAndSettle();
    expect(requests, 1);
  });

  testWidgets('iPhone explains both Fitbit support and Pixel Watch limitation',
      (tester) async {
    await tester.pumpWidget(app(isIOS: true));
    await tester.tap(source(HealthPickerSource.googleHealth));
    await tester.pumpAndSettle();
    expect(find.textContaining('Fitbit: in the Google Health app'), findsOneWidget);
    expect(find.textContaining('Pixel Watch does not pair with iPhone'), findsOneWidget);
    expect(find.text('Continue to Apple Health'), findsOneWidget);
  });

  testWidgets('iPhone Galaxy Watch does not request an unsupported connection',
      (tester) async {
    var skipped = false;
    await tester.pumpWidget(app(isIOS: true, skip: () { skipped = true; }));
    await tester.ensureVisible(source(HealthPickerSource.galaxy));
    await tester.tap(source(HealthPickerSource.galaxy));
    await tester.pumpAndSettle();
    expect(find.text('Not supported on this phone.'), findsOneWidget);
    expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip for now'));
    expect(skipped, isTrue);
  });

  testWidgets('hub ready does not mark a vendor as detected', (tester) async {
    HealthPickerSource? checked;
    await tester.pumpWidget(app(connected: true, verifier: (source) async {
      checked = source;
      return HealthPickerEvidence.noData;
    }));
    await tester.tap(source(HealthPickerSource.oura));
    await tester.pumpAndSettle();
    expect(find.textContaining('hasn’t been verified'), findsOneWidget);
    expect(find.textContaining('source detected'), findsNothing);
    await tester.tap(find.text('Check for data'));
    await tester.pumpAndSettle();
    expect(checked, HealthPickerSource.oura);
    expect(find.text('No recent data detected from this source.'), findsOneWidget);
  });

  testWidgets('Withings guide is explicit about export and source evidence',
      (tester) async {
    HealthPickerSource? checked;
    await tester.pumpWidget(app(connected: true, verifier: (source) async {
      checked = source;
      return HealthPickerEvidence.noData;
    }));
    await tester.scrollUntilVisible(source(HealthPickerSource.withings), 200);
    await tester.tap(source(HealthPickerSource.withings));
    await tester.pumpAndSettle();
    expect(find.textContaining('Export health data to Health Connect'), findsOneWidget);
    expect(find.textContaining('Withings+'), findsOneWidget);
    expect(find.textContaining('This does not link your vendor account'), findsOneWidget);
    await tester.tap(find.text('Check for data'));
    await tester.pumpAndSettle();
    expect(checked, HealthPickerSource.withings);
    expect(find.text('No recent data detected from this source.'), findsOneWidget);
  });

  testWidgets('staging explains disabled access, not a phone incompatibility',
      (tester) async {
    var requests = 0;
    var checks = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final item in HealthPickerSource.values) {
      await tester.pumpWidget(app(
        stagingHealthDisabled: true,
        unavailable: true,
        request: () async { requests++; },
        verifier: (_) async {
          checks++;
          return HealthPickerEvidence.detected;
        },
      ));
      await tester.scrollUntilVisible(source(item), 150);
      await tester.tap(source(item));
      await tester.pumpAndSettle();
      expect(
        find.text('Health data access is disabled in Tabs Staging. Use your separate test account and synthetic data.'),
        findsOneWidget,
      );
      expect(find.text('Health Connect is unavailable on this phone.'), findsNothing);
      expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
      expect(find.text('Check for data'), findsNothing);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
    }
    expect(requests, 0);
    expect(checks, 0);
  });

  testWidgets('staging guide cannot request access even with an available hub',
      (tester) async {
    var requests = 0;
    await tester.pumpWidget(app(
      stagingHealthDisabled: true,
      request: () async { requests++; },
    ));
    await tester.tap(source(HealthPickerSource.phone));
    await tester.pumpAndSettle();
    expect(find.textContaining('disabled in Tabs Staging'), findsOneWidget);
    expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
    await tester.tap(find.text('Done'));
    expect(requests, 0);
  });

  testWidgets('all Android staging provider guides use guarded Steps entry, never normal source read',
      (tester) async {
    final prompts = <HealthPickerSource>[];
    var normal = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(
      stagingHealthDisabled: true,
      unavailable: true,
      stagingPermissionTest: (source) async { prompts.add(source); },
      request: () async { normal++; },
    ));
    for (final item in HealthPickerSource.values) {
      await tester.scrollUntilVisible(source(item), 150);
      await tester.tap(source(item));
      await tester.pumpAndSettle();
      expect(find.textContaining('does not connect a tracker account'), findsOneWidget);
      expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
      expect(find.text('Check for data'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('staging_health_permission_test')));
      await tester.pumpAndSettle();
    }
    expect(prompts, HealthPickerSource.values);
    expect(normal, 0);
  });

  testWidgets('pre-account staging guide explains sign in and does not expose permission',
      (tester) async {
    var prompts = 0;
    await tester.pumpWidget(app(
      stagingHealthDisabled: true,
      stagingPreAccount: true,
      unavailable: true,
      stagingPermissionTest: (_) async { prompts++; },
    ));
    await tester.tap(source(HealthPickerSource.oura));
    await tester.pumpAndSettle();
    expect(find.textContaining('Sign in to your verified staging founder account'), findsOneWidget);
    expect(find.byKey(const ValueKey('staging_health_permission_test')), findsNothing);
    expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
    expect(prompts, 0);
  });

  testWidgets('an unavailable phone hub never starts a permission prompt',
      (tester) async {
    await tester.pumpWidget(app(isIOS: true, unavailable: true));
    await tester.tap(source(HealthPickerSource.phone));
    await tester.pumpAndSettle();
    expect(find.text('Apple Health is unavailable on this phone.'), findsOneWidget);
    expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
  });
}
