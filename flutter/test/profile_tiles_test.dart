import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/xp_service.dart';
import 'package:tabs_lab/src/features/home/chest_open_flow.dart';
import 'package:tabs_lab/src/features/profile/profile_screen.dart';

import 'settings_r29_test.dart' as r29;

/// Profile follow-ups (Tyson, Dec 23 2026, on build 100315):
///
/// 1. The Day streak tile read 0 beside a 61-day streak, because it
///    read `currentStreak` off the sync pull's profile, which does
///    not carry a live count. It reads the settled StreakState now,
///    the same source the Streak screen reads.
/// 2. "Chests waiting" is gone. Chests present themselves the
///    moment they drop, so the number was almost always 0. Best
///    streak took its place.
/// 3. "How you earn XP" moved behind the ? on the app bar.
/// 4. A chest's grant must survive the app being swiped away
///    mid-flow: the catch-up runs off the OPEN CALL, not off the
///    reward screen.

/// A streak with [days] consecutive counted days ending today, and
/// a best of [best].
String streakBlob({required int days, required int best}) {
  final today = DateTime.now();
  final counted = <String>[
    for (var i = 0; i < days; i++)
      streakDayStr(today.subtract(Duration(days: i))),
  ];
  return jsonEncode({
    'ownerEmail': null,
    'state': {
    'v': 2,
    'seeded': true,
    'seededCurrent': days,
    'seededBest': best,
    'countedDays': counted..sort(),
    'restoredDays': <String>[],
    'consumedSaveMonths': <String>[],
    'lastEvaluatedDay': streakDayStr(today),
    'earnedFreezes': 0,
    'purchasedFreezes': 0,
    'earnedPending': false,
    'accrualMonth': null,
    'spoiledMonths': <String>[],
    'freezeFreeMonthsCompleted': 0,
    'summaryCompletedDays': <String>[],
    'graceCompletedDays': <String>[],
    'invalidatedDays': <String>[],
    'freezeKinds': <String, dynamic>{},
    'refundedDays': <String>[],
    },
  });
}

Future<void> pumpProfile(
  WidgetTester tester, {
  required Map<String, String> streakDisk,
}) async {
  StreakStore.instance.debugReset();
  StreakStore.instance.debugSetStore(
    read: (k) async => streakDisk[k],
    write: (k, v) async => streakDisk[k] = v,
    delete: (k) async => streakDisk.remove(k),
  );
  addTearDown(StreakStore.instance.debugReset);
  tester.view.physicalSize = const Size(1080, 3400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final backend = r29.FakeSettingsBackend()..pullBody = r29.pull();
  await tester.pumpWidget(
    MaterialApp(
      home: ProfileScreen(
        backend: backend,
        settingsStore: r29.fakeStore(<String, String>{
          SettingsStore.userContextHiddenKey: 'false',
        }),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String tileValue(WidgetTester tester, String label) {
  final tile = find.ancestor(
    of: find.text(label),
    matching: find.byType(Column),
  );
  final texts = tester
      .widgetList<Text>(find.descendant(of: tile.first, matching: find.byType(Text)))
      .map((t) => t.data)
      .toList();
  return texts.first!;
}

void main() {
  group('Profile stat tiles', () {
    testWidgets('the Day streak tile reads the settled streak, not the '
        'pull (the 0-beside-61 bug)', (tester) async {
      await pumpProfile(
        tester,
        streakDisk: {
          StreakStore.storageKey: streakBlob(days: 61, best: 68),
        },
      );
      expect(tileValue(tester, 'Day streak'), '61');
    });

    testWidgets('Best streak replaced Chests waiting', (tester) async {
      await pumpProfile(
        tester,
        streakDisk: {
          StreakStore.storageKey: streakBlob(days: 61, best: 68),
        },
      );
      expect(find.text('Chests waiting'), findsNothing);
      expect(find.text('Best streak'), findsOneWidget);
      expect(tileValue(tester, 'Best streak'), '68');
    });

    testWidgets('no streak record at all leaves the tiles at zero, never '
        'an invented run', (tester) async {
      await pumpProfile(tester, streakDisk: {});
      expect(tileValue(tester, 'Day streak'), '0');
      expect(tileValue(tester, 'Best streak'), '0');
    });
  });

  group('How you earn XP', () {
    testWidgets('lives behind the ? on the app bar, not on the page',
        (tester) async {
      await pumpProfile(
        tester,
        streakDisk: {
          StreakStore.storageKey: streakBlob(days: 3, best: 3),
        },
      );
      expect(find.byKey(const ValueKey('profile_earn_card')), findsNothing);
      expect(find.text(XpCopy.earnHeading), findsNothing);
      await tester.tap(find.byKey(const ValueKey('profile_earn_help')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('profile_earn_card')), findsOneWidget);
      expect(find.text(XpCopy.earnHeading), findsOneWidget);
      for (final rule in XpCopy.earnRules) {
        expect(find.text(rule.label), findsOneWidget);
      }
    });
  });

  group('A chest pays out even if the app goes away mid-flow', () {
    testWidgets('the catch-up fires on the OPEN CALL, before any reward '
        'screen — closing the flow at once loses nothing', (tester) async {
      final landed = <ChestOpenResult>[];
      final result = ChestOpenResult(
        tapOutcomes: const [false, false, false],
        finalTier: ChestTier.mega,
        finalKind: ChestKind.mystery,
        rarity: ChestRarity.legendary,
        revealSteps: const [
          ChestRarity.rare,
          ChestRarity.mythic,
          ChestRarity.legendary,
        ],
        reward: ChestReward.freeLevel,
        gemsGranted: 0,
        newBalance: 500,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ChestOpenScreen(
            chest: const ChestItem(id: 'c1', tier: ChestTier.mega),
            deferredStart: true,
            opener: (_) async => result,
            onBalance: (_) {},
            onRewardLanded: landed.add,
          ),
        ),
      );
      await tester.pump();
      expect(landed, isEmpty, reason: 'nothing is granted on entry');

      // The engagement tap fires the open call: the server has
      // granted by the time it answers.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(landed, hasLength(1));
      expect(landed.single.reward, ChestReward.freeLevel);

      // Leave immediately — no further taps, no reward screen.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
      expect(landed, hasLength(1), reason: 'granted once, and only once');
    });

    testWidgets('a retry after a failed open does not double the catch-up',
        (tester) async {
      final landed = <ChestOpenResult>[];
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ChestOpenScreen(
            chest: const ChestItem(id: 'c1', tier: ChestTier.daily),
            deferredStart: true,
            opener: (_) async {
              attempts++;
              return attempts == 1
                  ? null
                  : ChestOpenResult(
                      tapOutcomes: const [false, false, false],
                      finalTier: ChestTier.daily,
                      rarity: ChestRarity.common,
                      revealSteps: const [
                        ChestRarity.common,
                        ChestRarity.common,
                        ChestRarity.common,
                      ],
                      gemsGranted: 10,
                      newBalance: 110,
                    );
            },
            onBalance: (_) {},
            onRewardLanded: landed.add,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(landed, isEmpty, reason: 'the failed call granted nothing');
      await tester.tap(find.text('Try again'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(landed, hasLength(1));
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
    });
  });
}
