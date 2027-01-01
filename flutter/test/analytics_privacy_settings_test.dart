import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/analytics_consent.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';

import 'settings_r29_test.dart' as settings;
import 'test_helpers.dart';

void main() {
  testWidgets('main Settings Privacy opt-in is optional, explicit and reversible',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 3400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(Analytics.resetForTesting);
    final disk = <String, String>{SettingsStore.usageAnalyticsKey: 'true'};
    final store = SettingsStore.withStorage(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    final backend = settings.FakeSettingsBackend()..pullBody = settings.pull();
    final consent = AnalyticsConsentController(
      settings: store, sessionGeneration: () async => 7,
    );
    final sent = <String>[];
    await Analytics.bootstrap(usageEnabled: false,
        sink: (event, _) => sent.add(event));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SettingsScreen(
        backend: backend,
        settingsStore: store,
        analyticsConsentController: consent,
        notificationService: FakeReminderNotificationService(enabled: true),
        urlLauncher: (_) async => true,
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Privacy settings'), findsOneWidget);
    expect(sent, isEmpty);
    await tester.tap(find.byKey(const ValueKey('menu_usage_analytics_privacy')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('usage_analytics_release_hold')), findsOneWidget);
    final toggle = find.descendant(
      of: find.byKey(const ValueKey('usage_analytics_toggle')),
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect(disk[SettingsStore.usageAnalyticsConsentKey], isNull);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 7), isTrue);
    // The consent choice itself never emits an event or updates the profile.
    expect(sent, isEmpty);
    expect(backend.profilePushes, isEmpty);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 7), isFalse);
    expect(Analytics.gateOpenForTesting, isFalse);
    expect(sent, isEmpty);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('Notifications'), findsOneWidget);
  });
}
