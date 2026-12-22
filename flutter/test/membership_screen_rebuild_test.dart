import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/billing_models.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HabitDto;
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';

import 'test_helpers.dart';

/// Membership screen rebuild (Dec 6, 2026) — the approved v2
/// mock as the locked spec (package:
/// ~/workspace/build-membership-screen/). Pins the tier matrix
/// (founder taxonomy, corrected Dec 7, 2026 by
/// ~/workspace/build-membership-tier-correction/: Dev /
/// Premium / Free — "The early access is just a premium
/// account."), the card composition, the entitlement truth of
/// the access grid (unlocked only where the account truly
/// holds the six verified Premium gates, keyed on the
/// effectiveUnlimited flag), the manage-row destinations, and
/// the Refresh status repaint against the live reload path.
/// Copy of record: the founder-approved mock + JUNO-RULING.md
/// (M-01..M-07, kills K-MEM-1..5) as amended by the tier
/// correction's JUNO-RULING.md (M-08..M-14, kill K-MEM-6).
///
/// Amended Dec 9, 2026 (founder direction): the six-tile access
/// grid is replaced by the shared Free vs Premium checkmark
/// table (TierCompareTable, key `membership_compare_table`).
/// The six labels survive as the table's Premium rows; the
/// per-account lock marks do not — the table is a static tier
/// comparison and the Free column's dashes carry the tier
/// truth. The caption above it still keys on the
/// effectiveUnlimited flag exactly as before.

class _FakeBackend extends TabsBackend {
  Map<String, dynamic>? pullBody;
  int invalidateCount = 0;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pullBody;

  @override
  Future<List<HabitDto>?> fetchHabitsOrNull() async => const [];

  @override
  void invalidateSyncPull() {
    invalidateCount++;
  }
}

Map<String, dynamic> _pull({
  bool isUnlimited = false,
  bool isAdmin = false,
  bool devAccess = false,
}) =>
    {
      'isUnlimited': isUnlimited,
      'isAdmin': isAdmin,
      'nickname': 'Tyson',
      'tag': '1234',
      'profile': {
        if (devAccess) 'dev_access': true,
      },
      'insights': const [],
    };

SettingsStore _fakeStore(Map<String, String> map) =>
    SettingsStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

Future<void> _pumpMembership(
  WidgetTester tester, {
  required _FakeBackend backend,
  List<Uri>? launched,
}) async {
  tester.view.physicalSize = const Size(1080, 3400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: SettingsScreen(
      backend: backend,
      settingsStore: _fakeStore(<String, String>{}),
      notificationService: FakeReminderNotificationService(),
      urlLauncher: (uri) async {
        launched?.add(uri);
        return true;
      },
    ),
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Membership').last);
  await tester.pumpAndSettle();
}

/// The tier card's name (34sp) — scoped because the checkmark
/// table's column headers also read "Free" / "Premium" (Dec 9,
/// 2026); the tier assertions were always about the card.
Finder _tierName(String name) => find.byWidgetPredicate(
      (w) => w is Text && w.data == name && w.style?.fontSize == 34,
    );

const _tileLabels = [
  'AI Coach',
  'AI suggestions',
  'AI connections',
  'Patterns',
  'Medication timeline',
];

void main() {
  group('Membership rebuild — tier matrix', () {
    testWidgets('Premium: card, checkmark table, Play manage row',
        (tester) async {
      final launched = <Uri>[];
      final backend = _FakeBackend()..pullBody = _pull(isUnlimited: true);
      await _pumpMembership(tester, backend: backend, launched: launched);

      expect(_tierName('Premium'), findsOneWidget);
      expect(find.text('ACTIVE'), findsOneWidget);
      expect(find.text('All features unlocked, including every AI tool.'),
          findsOneWidget);
      expect(find.text('WHAT YOU HAVE ACCESS TO'), findsOneWidget);
      for (final label in _tileLabels) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      // The checkmark table replaced the grid (Dec 9, 2026):
      // it is present, and no lock marks survive anywhere.
      expect(find.byKey(const ValueKey('membership_compare_table')),
          findsOneWidget);
      expect(find.byIcon(Icons.lock), findsNothing);
      // The old text load is gone.
      expect(find.text('MEMBERSHIP LEVEL'), findsNothing);
      expect(find.text('Refresh Subscription Status'), findsNothing);
      expect(
          find.text(
              'Thank you for being a member! Your support keeps Tabs improving.'),
          findsNothing);
      // Manage row: names the store it opens, opens it.
      expect(find.text('Manage subscription'), findsOneWidget);
      expect(find.text('Google Play'), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey('manage_subscription_play')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()),
          [BillingProducts.subscriptionManagementUrl]);
    });

    testWidgets(
        'Premium (admin-granted): the tier the Dec 6 taxonomy '
        'called Early access is a premium account (founder '
        'correction, Dec 7, 2026; Juno M-08/M-13)', (tester) async {
      final backend = _FakeBackend()..pullBody = _pull(isAdmin: true);
      await _pumpMembership(tester, backend: backend);

      expect(_tierName('Premium'), findsOneWidget);
      expect(find.text('ACTIVE'), findsOneWidget);
      expect(find.text('All features unlocked, including every AI tool.'),
          findsOneWidget);
      // M-13: the granted shape's row names the tier in the
      // parallel construction of "Dev account".
      expect(find.text('Premium account'), findsOneWidget);
      // K-MEM-6: no "Early access" wording survives anywhere on
      // this screen, in any slot.
      expect(find.text('Early access'), findsNothing);
      expect(find.text('Early access account'), findsNothing);
      expect(find.textContaining('Early access'), findsNothing);
      // The tier is renamed everywhere this screen speaks: no
      // Admin copy survives.
      expect(find.text('Admin Account'), findsNothing);
      expect(find.textContaining('Developer Access'), findsNothing);
      expect(find.text('ADMIN'), findsNothing);
      // Nothing to manage: no manage row, no manage key.
      expect(find.text('Manage subscription'), findsNothing);
      expect(find.byKey(const ValueKey('manage_subscription_play')),
          findsNothing);
      // Admin-granted unlimited: the grid is truly unlocked.
      expect(find.text('WHAT YOU HAVE ACCESS TO'), findsOneWidget);
      expect(find.byIcon(Icons.lock), findsNothing);
    });

    testWidgets(
        'Dev + Premium (the founder shape): Dev on top, M-09 '
        'combined line, Dev account row, grid unlocked on the '
        'flag', (tester) async {
      final backend = _FakeBackend()
        ..pullBody = _pull(isAdmin: true, devAccess: true);
      await _pumpMembership(tester, backend: backend);

      // Founder check for the shipping batch: his card reads Dev.
      expect(_tierName('Dev'), findsOneWidget);
      expect(_tierName('Premium'), findsNothing);
      expect(find.text('ACTIVE'), findsOneWidget);
      // M-09: the combined line names the six AND Labs and the
      // developer area; neither candidate line renders here.
      expect(
          find.text('All features unlocked, including every AI '
              'tool, Labs, and the developer area.'),
          findsOneWidget);
      expect(find.text('All features unlocked, including every AI tool.'),
          findsNothing);
      expect(
          find.text(
              'Labs and the developer area are unlocked on this account.'),
          findsNothing);
      // M-12: the row is "Dev account" — this shape holds no
      // subscription of its own to manage.
      expect(find.text('Dev account'), findsOneWidget);
      expect(find.text('Manage subscription'), findsNothing);
      expect(find.byKey(const ValueKey('manage_subscription_play')),
          findsNothing);
      // M-10: the header keys on the effectiveUnlimited flag —
      // the unlocked header, never M-04's. (The grid it once
      // described is the checkmark table since Dec 9, 2026.)
      expect(find.text('WHAT YOU HAVE ACCESS TO'), findsOneWidget);
      expect(find.text('WHAT PREMIUM UNLOCKS'), findsNothing);
      for (final label in _tileLabels) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.byIcon(Icons.lock), findsNothing);
      // K-MEM-6 holds on this card too.
      expect(find.textContaining('Early access'), findsNothing);
    });

    testWidgets(
        'Dev-only: truthful line (Juno M-05), checkmark table '
        'under the M-04 header', (tester) async {
      final backend = _FakeBackend()..pullBody = _pull(devAccess: true);
      await _pumpMembership(tester, backend: backend);

      expect(_tierName('Dev'), findsOneWidget);
      expect(find.text('ACTIVE'), findsOneWidget);
      expect(
          find.text(
              'Labs and the developer area are unlocked on this account.'),
          findsOneWidget);
      expect(find.text('Dev account'), findsOneWidget);
      // K-MEM-2: the all-features claim never renders here.
      expect(find.text('All features unlocked, including every AI tool.'),
          findsNothing);
      // A dev-only account holds none of the six Premium gates:
      // the header still says so (K-MEM-3 / M-04). The grid's
      // lock marks are gone with the grid (Dec 9, 2026): the
      // checkmark table's Free column carries the tier truth.
      expect(find.text('WHAT PREMIUM UNLOCKS'), findsOneWidget);
      expect(find.text('WHAT YOU HAVE ACCESS TO'), findsNothing);
      for (final label in _tileLabels) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.byKey(const ValueKey('membership_compare_table')),
          findsOneWidget);
      expect(find.byIcon(Icons.lock), findsNothing);
      expect(find.text('Manage subscription'), findsNothing);
    });

    testWidgets(
        'Free: no pill (M-02), M-03 line, checkmark table, '
        'subscribe section unchanged below', (tester) async {
      final backend = _FakeBackend()..pullBody = _pull();
      await _pumpMembership(tester, backend: backend);

      expect(_tierName('Free'), findsOneWidget);
      expect(find.text('ACTIVE'), findsNothing);
      expect(
          find.text('Premium unlocks every AI tool, Patterns, '
              'and Medication timeline.'),
          findsOneWidget);
      expect(find.text('WHAT PREMIUM UNLOCKS'), findsOneWidget);
      // The tiles and their lock marks are replaced by the
      // checkmark table (founder, Dec 9, 2026).
      expect(find.byKey(const ValueKey('membership_compare_table')),
          findsOneWidget);
      expect(find.byIcon(Icons.lock), findsNothing);
      // No account row inside the Free card (Juno F-MEM-3) and no
      // card manage row; the subscribe path is today's, below.
      expect(find.text('Manage subscription'), findsNothing);
      expect(find.text('Monthly Plan'), findsOneWidget);
      expect(find.text('Yearly Plan'), findsOneWidget);
      final comparison = find.byKey(const ValueKey('membership_compare_table'));
      expect(tester.getTopLeft(find.text('Monthly Plan')).dy,
          lessThan(tester.getTopLeft(comparison).dy));
      expect(tester.getTopLeft(find.text('Yearly Plan')).dy,
          lessThan(tester.getTopLeft(comparison).dy));
      expect(find.text('Subscribe with Google Play'), findsOneWidget);
      expect(
          find.text(
              'Manage or cancel anytime in Google Play Subscriptions'),
          findsOneWidget);
      // The disclaimer closes the page, verbatim.
      expect(
          find.text(
              'Tabs Premium is for education and personal self tracking only. It does not provide medical advice, diagnosis, or treatment. Talk to a qualified health professional about any health decisions.'),
          findsOneWidget);
    });
  });

  group('Membership rebuild — Refresh status', () {
    testWidgets(
        'tap runs the real reload and repaints with the fresh '
        'entitlement', (tester) async {
      final backend = _FakeBackend()..pullBody = _pull();
      await _pumpMembership(tester, backend: backend);
      expect(_tierName('Free'), findsOneWidget);
      final invalidationsBefore = backend.invalidateCount;

      // The account subscribes elsewhere; the pull now says so.
      backend.pullBody = _pull(isUnlimited: true);
      await tester.tap(find.byKey(const ValueKey('refresh_membership')));
      await tester.pumpAndSettle();

      // The reload really ran (cache invalidated + pull re-read)…
      expect(backend.invalidateCount, greaterThan(invalidationsBefore));
      // …and the screen repainted with the fresh state.
      expect(_tierName('Premium'), findsOneWidget);
      expect(_tierName('Free'), findsNothing);
      expect(find.text('All features unlocked, including every AI tool.'),
          findsOneWidget);
      expect(find.text('Manage subscription'), findsOneWidget);
    });
  });
}
