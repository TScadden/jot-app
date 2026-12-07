import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/billing_models.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HabitDto;
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/billing/revenuecat_plans_panel.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';

import 'test_helpers.dart';

/// Train 2 (Video Lessons package) — Part 1: the Settings
/// "Get Help" group (Juno, JUNO-HELP-COPY.md §1/§4, signed
/// 2026-11-28); Part 2: Wave E1 manage/cancel visibility
/// (SCORECARD-12 item 8).
///
/// URL assertions ride the SettingsScreen.urlLauncher injection
/// (the footer-link test pattern, settings_r29_test.dart /
/// oss_licenses_test.dart): every tap's attempted URI is
/// captured and compared byte-exact.

class _FakeBackend extends TabsBackend {
  _FakeBackend({super.sessionStore});

  Map<String, dynamic>? pullBody;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pullBody;

  @override
  Future<List<HabitDto>?> fetchHabitsOrNull() async => const [];
}

Map<String, dynamic> _pull({bool isUnlimited = false}) => {
      'isUnlimited': isUnlimited,
      'isAdmin': false,
      'nickname': 'Tyson',
      'tag': '1234',
      'profile': const <String, dynamic>{},
      'insights': const [],
    };

SettingsStore _fakeStore(Map<String, String> map) =>
    SettingsStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

Future<void> _pumpSettings(
  WidgetTester tester, {
  required bool isUnlimited,
  required List<Uri> launched,
  RevenueCatService? revenueCatService,
}) async {
  tester.view.physicalSize = const Size(1080, 3400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final backend = _FakeBackend(sessionStore: FakeSessionStore())
    ..pullBody = _pull(isUnlimited: isUnlimited);
  await tester.pumpWidget(MaterialApp(
    home: SettingsScreen(
      backend: backend,
      settingsStore: _fakeStore(<String, String>{}),
      notificationService: FakeReminderNotificationService(),
      revenueCatService: revenueCatService,
      urlLauncher: (uri) async {
        launched.add(uri);
        return true;
      },
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _openMembership(WidgetTester tester) async {
  await tester.tap(find.text('Membership').last);
  await tester.pumpAndSettle();
}

void main() {
  group('Settings Get Help group (Juno §1/§4)', () {
    testWidgets('renders the header and the three signed rows',
        (tester) async {
      final launched = <Uri>[];
      await _pumpSettings(tester, isUnlimited: false, launched: launched);

      expect(find.text('Get Help'), findsOneWidget);
      expect(find.byKey(const ValueKey('help_center_row')), findsOneWidget);
      expect(find.text('Help Center'), findsOneWidget);
      expect(
          find.text('Guides and answers for Tabs features.'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('contact_support_row')), findsOneWidget);
      expect(find.text('Contact Support'), findsOneWidget);
      expect(
          find.text('support@jottracker.com — we aim to reply '
              'within 2 business days.'),
          findsOneWidget);
      expect(find.byKey(const ValueKey('whats_new_row')), findsOneWidget);
      expect(find.text("What's New"), findsOneWidget);
      expect(find.text('What changed in recent updates.'), findsOneWidget);
      // Juno ruling: no What's Upcoming row, ever.
      expect(find.textContaining('Upcoming'), findsNothing);
      // The footer legal rows are not part of the group and are
      // undisturbed.
      expect(find.text('Terms of Use'), findsOneWidget);
      expect(find.text('Privacy Policy'), findsOneWidget);
      expect(find.text('Open Source Licenses'), findsOneWidget);
    });

    testWidgets('Help Center tap attempts the exact help URL',
        (tester) async {
      final launched = <Uri>[];
      await _pumpSettings(tester, isUnlimited: false, launched: launched);

      await tester.tap(find.byKey(const ValueKey('help_center_row')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()),
          ['https://jottracker.com/help']);
    });

    testWidgets('Contact Support tap attempts the exact mailto',
        (tester) async {
      final launched = <Uri>[];
      await _pumpSettings(tester, isUnlimited: false, launched: launched);

      await tester.tap(find.byKey(const ValueKey('contact_support_row')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()),
          ['mailto:support@jottracker.com']);
      expect(launched.single.scheme, 'mailto');
      expect(launched.single.path, 'support@jottracker.com');
    });

    testWidgets("What's New tap attempts the exact whats-new URL",
        (tester) async {
      final launched = <Uri>[];
      await _pumpSettings(tester, isUnlimited: false, launched: launched);

      await tester.tap(find.byKey(const ValueKey('whats_new_row')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()),
          ['https://jottracker.com/help/whats-new']);
    });
  });

  group('Wave E1 — Settings manage/cancel row, both branches', () {
    testWidgets('non-subscriber branch keeps the Play manage row',
        (tester) async {
      final launched = <Uri>[];
      await _pumpSettings(tester, isUnlimited: false, launched: launched);
      await _openMembership(tester);

      expect(
          find.text(
              'Manage or cancel anytime in Google Play Subscriptions'),
          findsOneWidget);
      await tester.tap(find.byKey(
          const ValueKey('manage_subscription_play')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()),
          [BillingProducts.subscriptionManagementUrl]);
    });

    testWidgets(
        'SUBSCRIBED state shows the card Manage subscription row',
        (tester) async {
      final launched = <Uri>[];
      await _pumpSettings(tester, isUnlimited: true, launched: launched);
      await _openMembership(tester);

      // Membership rebuild (Dec 6, 2026): the thank-you line and
      // the old manage/cancel text link are gone from the
      // subscribed state — subscription management is the card's
      // own row now, and it opens the same Play URL.
      expect(
          find.text('Thank you for being a member! Your support '
              'keeps Tabs improving.'),
          findsNothing);
      expect(
          find.text(
              'Manage or cancel anytime in Google Play Subscriptions'),
          findsNothing);
      expect(find.text('Manage subscription'), findsOneWidget);
      expect(find.text('Google Play'), findsOneWidget);
      await tester.tap(find.byKey(
          const ValueKey('manage_subscription_play')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()), [
        'https://play.google.com/store/account/subscriptions'
            '?sku=jot_membership_monthly&package=com.notel.notel',
      ]);
    });
  });

  group('Wave E1 — iOS manage-subscriptions action', () {
    testWidgets(
        'iOS subscribed branch shows the App Store manage row and '
        'tapping it attempts the subscriptions URL', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final launched = <Uri>[];
        await _pumpSettings(tester, isUnlimited: true, launched: launched);
        await _openMembership(tester);

        // Membership rebuild (Dec 6, 2026): the subscribed iOS
        // state manages from the card row — 'Manage subscription'
        // with the 'App Store' destination label (Juno M-07);
        // the old cancel line no longer renders here.
        expect(find.text('Manage subscription'), findsOneWidget);
        expect(find.text('App Store'), findsOneWidget);
        expect(find.text('Cancel anytime in the App Store'),
            findsNothing);
        expect(
            find.text(
                'Manage or cancel anytime in Google Play Subscriptions'),
            findsNothing);
        await tester.tap(
            find.byKey(const ValueKey('manage_subscription_ios')));
        await tester.pumpAndSettle();
        expect(launched.map((u) => u.toString()),
            ['https://apps.apple.com/account/subscriptions']);
        expect(appStoreSubscriptionManagementUrl,
            'https://apps.apple.com/account/subscriptions');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets(
        'RevenueCat panel cancel line is a tappable manage action',
        (tester) async {
      final launched = <Uri>[];
      final service = RevenueCatService(
        store: _FakeRcStore(),
        cache: _FakeRcCache(),
        apiKeyOverride: 'appl_test_key',
      );
      addTearDown(service.dispose);
      await service.initialize(accountUserId: 'user-1');

      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RevenueCatPlansPanel(
            service: service,
            urlLauncher: (uri) async {
              launched.add(uri);
              return true;
            },
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const ValueKey('rc_manage_subscriptions')),
          findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey('rc_manage_subscriptions')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()),
          ['https://apps.apple.com/account/subscriptions']);
    });

    // Wave D closing item C1 (Vera, Train 2 review follow-up):
    // the iOS unavailable-plans fallback also carries the manage
    // row, for Android parity.
    testWidgets(
        'iOS unavailable-plans fallback shows the App Store manage '
        'row below the plans and tapping it attempts the '
        'subscriptions URL', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final launched = <Uri>[];
        // Not unlimited and NO RevenueCat service threaded: the
        // defensive fallback branch.
        await _pumpSettings(tester, isUnlimited: false, launched: launched);
        await _openMembership(tester);

        expect(
            find.text('Subscriptions are purchased through the App '
                'Store in the Tabs app. This build cannot start a '
                'subscription yet.'),
            findsOneWidget);
        expect(find.text('Cancel anytime in the App Store'),
            findsOneWidget);
        expect(
            find.byKey(const ValueKey('manage_subscription_ios')),
            findsOneWidget);
        // The row renders BELOW the unavailable plans block.
        final plansY = tester
            .getTopLeft(find.text('Subscriptions are purchased '
                'through the App Store in the Tabs app. This build '
                'cannot start a subscription yet.'))
            .dy;
        final rowY = tester
            .getTopLeft(
                find.byKey(const ValueKey('manage_subscription_ios')))
            .dy;
        expect(rowY, greaterThan(plansY));

        await tester
            .tap(find.byKey(const ValueKey('manage_subscription_ios')));
        await tester.pumpAndSettle();
        expect(launched.map((u) => u.toString()),
            ['https://apps.apple.com/account/subscriptions']);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}

/// Minimal RevenueCatStore fake (the revenuecat_service_test.dart
/// pattern): one monthly package, no premium.
class _FakeRcStore implements RevenueCatStore {
  final StreamController<RevenueCatCustomerInfo> _updates =
      StreamController<RevenueCatCustomerInfo>.broadcast();

  @override
  Future<void> configure(
      {required String apiKey, String? appUserId}) async {}

  @override
  Future<RevenueCatCustomerInfo> logIn(String appUserId) async =>
      RevenueCatCustomerInfo.inactive;

  @override
  Future<RevenueCatCustomerInfo> logOut() async =>
      RevenueCatCustomerInfo.inactive;

  @override
  Future<RevenueCatCustomerInfo> getCustomerInfo() async =>
      RevenueCatCustomerInfo.inactive;

  @override
  Future<List<RevenueCatPackage>> getOfferingPackages() async => const [
        RevenueCatPackage(
          identifier: '\$rc_monthly',
          isYearly: false,
          priceString: '\$5.99',
          trialLabel: '7-day free trial',
        ),
      ];

  @override
  Future<RevenueCatCustomerInfo> purchasePackage(
          String packageIdentifier) async =>
      RevenueCatCustomerInfo.inactive;

  @override
  Future<RevenueCatCustomerInfo> restorePurchases() async =>
      RevenueCatCustomerInfo.inactive;

  @override
  Stream<RevenueCatCustomerInfo> get customerInfoUpdates =>
      _updates.stream;
}

class _FakeRcCache implements RevenueCatCache {
  @override
  Future<bool?> readPremium() async => null;

  @override
  Future<void> writePremium(bool value) async {}

  @override
  Future<void> clearPremium() async {}
}
