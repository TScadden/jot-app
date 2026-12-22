import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/badge_engine.dart';
import 'package:tabs_lab/src/data/badge_store.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';
import 'package:tabs_lab/src/features/home/gem_store_screen.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';

import 'test_helpers.dart';

/// Wave D — D2 (SCORECARD-11 §4 item 2): bounded haptics, closed
/// list. `HapticFeedback.lightImpact()` fires ONLY as confirmation
/// of a deliberate, successful user action at the five signed
/// list items (the quick-log item has two call sites: _saveEntry
/// and the _logFromRecent one-tap re-log — Vera's Wave D
/// condition). These tests count 'HapticFeedback.vibrate' calls on the
/// platform channel (the streak_bugs_fix_test pattern): each site
/// must fire exactly once on success and never on failure, on
/// render, or on open. The Daily Summary completion site lives in
/// wave_d_haptics_home_test.dart (full HomeScreen harness).

class _Haptics {
  int count = 0;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') count++;
      return null;
    });
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Haptics haptics;
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    haptics = _Haptics()..install();
  });
  tearDown(() => haptics.uninstall());

  group('D2a feeling-level tap (check-in)', () {
    testWidgets('tap fires exactly one haptic and reports the level; '
        'rendering alone fires none', (tester) async {
      int? selected;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FeelingCheckInCard(onSelect: (v) => selected = v),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 500));
      expect(haptics.count, 0, reason: 'no haptic on render/open');

      await tester.tap(find.text('4'));
      await tester.pump();
      expect(selected, 4);
      expect(haptics.count, 1);
    });
  });

  group('D2b quick-log submit', () {
    const categories = <Map<String, dynamic>>[
      {
        'id': 6,
        'name': 'Mood & Energy',
        'icon': 'circle',
        'colorHex': '#FFD93D',
        'isDefault': true,
        'sortOrder': 5,
      },
      {
        'id': 3,
        'name': 'Symptoms',
        'icon': 'circle',
        'colorHex': '#4ECDC4',
        'isDefault': true,
        'sortOrder': 1,
      },
      {
        'id': 7,
        'name': 'General',
        'icon': 'circle',
        'colorHex': '#CCCCCC',
        'isDefault': true,
        'sortOrder': 0,
      },
    ];

    TabsBackend backend({
      List<Map<String, dynamic>> pullEntries = const [],
    }) {
      final store = FakeSessionStore()
        ..token = 'test-token'
        ..email = 'founder@example.com';
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': pullEntries,
              'categories': categories,
              'profile': <String, dynamic>{},
              'isUnlimited': true,
              'isAdmin': false,
            }),
            200,
          );
        }
        if (request.url.path == '/api/sync/entries' &&
            request.method == 'POST') {
          return http.Response('{"ok":true}', 200);
        }
        return http.Response('not found', 404);
      });
      return TabsBackend(client: client, sessionStore: store);
    }

    LogEntryOutbox outbox({required bool failing}) {
      final disk = <String, String>{};
      final box = LogEntryOutbox.instance;
      box.debugReset();
      box.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async {
          if (failing) throw StateError('disk write failed');
          disk[key] = value;
        },
        delete: (key) async => disk.remove(key),
      );
      return box;
    }

    Future<void> pumpQuickLog(
        WidgetTester tester, LogEntryOutbox box) async {
      await tester.pumpWidget(MaterialApp(
        home: QuickLogScreen(backend: backend(), outbox: box),
      ));
      for (var i = 0; i < 300; i++) {
        if (find.text('Symptoms').evaluate().isNotEmpty) break;
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Symptoms'), findsOneWidget);
    }

    // One pulled entry in the Symptoms category becomes the sole
    // recent suggestion; tapping its chip runs _logFromRecent.
    Future<void> pumpQuickLogWithRecent(
        WidgetTester tester, LogEntryOutbox box) async {
      await tester.pumpWidget(MaterialApp(
        home: QuickLogScreen(
          backend: backend(pullEntries: [
            {
              'id': 42,
              'categoryId': 3,
              'body': 'Headache',
              'chips': '',
              'manualText': '',
              'timestamp':
                  DateTime(2026, 11, 12, 9, 30).millisecondsSinceEpoch,
            },
          ]),
          outbox: box,
        ),
      ));
      for (var i = 0; i < 300; i++) {
        if (find.text('Headache').evaluate().isNotEmpty) break;
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Headache'), findsOneWidget);
      expect(find.text('Recent'), findsOneWidget);
    }

    testWidgets('successful submit fires exactly one haptic',
        (tester) async {
      await pumpQuickLog(tester, outbox(failing: false));
      expect(haptics.count, 0, reason: 'no haptic on open');
      await tester.enterText(find.byType(TextField).first, 'Headache');
      await tester.pump();
      await tester.tap(find.byTooltip('Log typed note'));
      for (var i = 0; i < 300; i++) {
        if (find.textContaining('Entry logged').evaluate().isNotEmpty) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('Entry logged'), findsOneWidget);
      expect(haptics.count, 1);
      // Drain the snackbar timers.
      await tester.pump(const Duration(seconds: 25));
      await tester.pump();
    });

    testWidgets('failed submit (outbox write fails) fires NO haptic '
        'and surfaces the error', (tester) async {
      await pumpQuickLog(tester, outbox(failing: true));
      await tester.enterText(find.byType(TextField).first, 'Headache');
      await tester.pump();
      await tester.tap(find.byTooltip('Log typed note'));
      for (var i = 0; i < 300; i++) {
        if (find
            .textContaining("Couldn't save that entry")
            .evaluate()
            .isNotEmpty) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.textContaining("Couldn't save that entry"),
        findsOneWidget,
      );
      expect(find.textContaining('Entry logged'), findsNothing);
      expect(haptics.count, 0);
      await tester.pump(const Duration(seconds: 25));
      await tester.pump();
    });

    // Vera's Wave D condition: _logFromRecent is the second half
    // of the "quick-log submit" list item (Juno's list is
    // action-defined) — same staged-success discipline as
    // _saveEntry above.
    testWidgets('successful re-log from recent fires exactly one '
        'haptic', (tester) async {
      await pumpQuickLogWithRecent(tester, outbox(failing: false));
      expect(haptics.count, 0, reason: 'no haptic on open');
      await tester.ensureVisible(find.text('Headache'));
      await tester.pump();
      await tester.tap(find.text('Headache'));
      for (var i = 0; i < 300; i++) {
        if (find.textContaining('Entry logged').evaluate().isNotEmpty) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('Entry logged'), findsOneWidget);
      expect(haptics.count, 1);
      // Drain the snackbar timers.
      await tester.pump(const Duration(seconds: 25));
      await tester.pump();
    });

    testWidgets('failed re-log from recent (outbox write fails) '
        'fires NO haptic and surfaces the error', (tester) async {
      await pumpQuickLogWithRecent(tester, outbox(failing: true));
      await tester.ensureVisible(find.text('Headache'));
      await tester.pump();
      await tester.tap(find.text('Headache'));
      for (var i = 0; i < 300; i++) {
        if (find
            .textContaining("Couldn't log that entry")
            .evaluate()
            .isNotEmpty) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.textContaining("Couldn't log that entry"),
        findsOneWidget,
      );
      expect(find.textContaining('Entry logged'), findsNothing);
      expect(haptics.count, 0);
      await tester.pump(const Duration(seconds: 25));
      await tester.pump();
    });
  });

  group('D2d Gem Store purchase confirm', () {
    // Cosmetics fakes (gem_store_test pattern).
    CosmeticsService cosmetics({
      int purchaseStatus = 200,
      Map<String, dynamic>? purchaseBody,
    }) {
      var keyCounter = 0;
      return CosmeticsService(
        purchase: (itemId, key) async =>
            (statusCode: purchaseStatus, body: purchaseBody),
        equip: (slot, itemId) async => (
          statusCode: 200,
          body: {
            'cosmetics': {
              'owned': ['bandit_rose'],
              'equipped': {'bandit': 'bandit_rose'},
            },
          },
        ),
        pullProfile: () async => {
          'profile': {
            'cosmetics': {'owned': <String>[], 'equipped': <String, String>{}},
          },
        },
        keyGen: () => 'key-${keyCounter++}',
      );
    }

    GemService gems({
      required int balance,
      Future<({int? statusCode, Map<String, dynamic>? body})> Function(
              String)?
          spend,
    }) {
      final disk = <String, String>{};
      final s = GemService(
        grant: (_) async => (statusCode: null, body: null),
        spend: spend ?? (_) async => (statusCode: null, body: null),
        pullBalance: () async => balance,
      );
      s.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      return s;
    }

    ChestService chests() {
      final disk = <String, String>{};
      return ChestService(
        fetchInventory: () async => const [],
        openCall: (_) async => null,
        readValue: (k) async => disk[k],
        writeValue: (k, v) async => disk[k] = v,
      );
    }

    Future<void> pumpStore(
      WidgetTester tester, {
      required CosmeticsService cosmeticsService,
      required GemService gemService,
    }) async {
      await tester.pumpWidget(MaterialApp(
        home: GemStoreScreen(
          showLegacyListingsForTest: true,
          gemService: gemService,
          cosmeticsService: cosmeticsService,
          chestService: chests(),
          streakState: const StreakState(seeded: true),
          streakPush: (c, b, j, {int? purchasedFreezes}) async => true,
        ),
      ));
      await tester.pump();
      await tester.pump();
    }

    Future<void> reveal(WidgetTester tester, Finder finder) async {
      await tester.dragUntilVisible(
        finder,
        find.byType(ListView),
        const Offset(0, -300),
      );
      await tester.ensureVisible(finder);
      await tester.pump();
    }

    testWidgets('cosmetic purchase success fires exactly one haptic',
        (tester) async {
      await pumpStore(
        tester,
        cosmeticsService: cosmetics(purchaseBody: {
          'balance': 45,
          'cosmetics': {
            'owned': ['bandit_rose'],
            'equipped': {'bandit': 'bandit_rose'},
          },
        }),
        gemService: gems(balance: 445),
      );
      expect(haptics.count, 0, reason: 'no haptic on store open');
      await reveal(tester, find.byKey(const Key('storeCard-bandit_rose')));
      await tester.tap(find.byKey(const Key('storeCard-bandit_rose')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('detailBuyButton')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('detailBuyButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('detailSuccessTitle')), findsOneWidget);
      expect(haptics.count, 1);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('cosmetic purchase failure fires NO haptic',
        (tester) async {
      await pumpStore(
        tester,
        cosmeticsService: cosmetics(purchaseStatus: 500),
        gemService: gems(balance: 445),
      );
      await reveal(tester, find.byKey(const Key('storeCard-bandit_rose')));
      await tester.tap(find.byKey(const Key('storeCard-bandit_rose')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('detailBuyButton')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('detailBuyButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('detailPurchaseFailure')), findsOneWidget);
      expect(haptics.count, 0);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('freeze purchase success fires exactly one haptic; '
        'insufficient fires none', (tester) async {
      // Success: verified 200 spend (the freeze costs 600 since
      // Dec 22, 2026, so the balance must clear it).
      await pumpStore(
        tester,
        cosmeticsService: cosmetics(),
        gemService: gems(
          balance: 745,
          spend: (_) async => (
            statusCode: 200,
            body: {'gemBalance': 145, 'purchasedFreezes': 1},
          ),
        ),
      );
      await reveal(tester, find.byKey(const Key('gemStoreFreezeBuy')));
      await tester.tap(find.byKey(const Key('gemStoreFreezeBuy')));
      await tester.pumpAndSettle();
      expect(haptics.count, 1);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));

      // Insufficient: 409 insufficient_gems — no haptic.
      haptics.count = 0;
      await pumpStore(
        tester,
        cosmeticsService: cosmetics(),
        gemService: gems(
          balance: 445,
          spend: (_) async => (
            statusCode: 409,
            body: {'error': 'insufficient_gems', 'gemBalance': 100},
          ),
        ),
      );
      await reveal(tester, find.byKey(const Key('gemStoreFreezeBuy')));
      await tester.tap(find.byKey(const Key('gemStoreFreezeBuy')));
      await tester.pumpAndSettle();
      expect(haptics.count, 0);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });
  });

  group('D2e badge-earned moment', () {
    testWidgets('the unlock dialog presentation fires exactly one '
        'haptic', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: BadgeUnlockDialog(
            batch: BadgeUnlockBatch(
              isBackfill: false,
              grants: [
                BadgeGrant(
                  metric: BadgeMetrics.byId('total_logs'),
                  rungIndex: 0,
                  paid: true,
                  paidFresh: true,
                ),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('badge_unlock_dialog')),
          findsOneWidget);
      expect(haptics.count, 1);
    });
  });
}
