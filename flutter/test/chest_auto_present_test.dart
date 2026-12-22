import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_drop_presenter.dart';
import 'package:tabs_lab/src/features/home/chest_art.dart';
import 'package:tabs_lab/src/features/home/chest_open_flow.dart';
import 'package:tabs_lab/src/features/home/chests_sheet.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_screen.dart';

/// Chest auto-present (Dec 3, 2026): ACCEPTANCE checks 1, 2, 4, 5.
/// A fresh drop auto-presents the open flow (deferred mode)
/// directly after the streak celebration — no dialog, no
/// click-to-open — queued FIFO, never auto-consumed.

/// A legacy-shaped chest row: the server's old `tier` wire name maps
/// onto one of the nine chests (streak -> Daily, mega -> Milestone).
ChestItem chestItem(String id, ChestTier tier) => ChestItem(
      id: id,
      tier: tier,
      kind: ChestKind.fromWire(tier.wireName),
      createdAt: DateTime.utc(2026, 12, 3),
    );

ChestOpenResult scriptFor(ChestTier finalTier) => ChestOpenResult(
  tapOutcomes: const [false, false, false],
  finalTier: finalTier,
  gemsGranted: finalTier.payout,
  newBalance: 500,
);

/// A ChestService wired to in-memory fakes (the chests_test idiom).
class FakeChests {
  List<ChestItem>? inventoryResult;
  ChestOpenResult? openResult;
  int openCalls = 0;
  String? lastOpenedId;

  final Map<String, String> disk = {};

  late final ChestService service = ChestService(
    fetchInventory: () async => inventoryResult,
    openCall: (id) async {
      openCalls++;
      lastOpenedId = id;
      return openResult;
    },
    readValue: (key) async => disk[key],
    writeValue: (key, value) async => disk[key] = value,
  );
}

const dropA = ChestDrop(id: 'a', tier: ChestTier.streak, kind: ChestKind.daily);
const dropB =
    ChestDrop(id: 'b', tier: ChestTier.mega, kind: ChestKind.milestone);

void main() {
  setUp(() {
    ChestDropService.instance.debugReset();
    StreakCelebrationService.instance.debugReset();
  });
  tearDown(() {
    ChestDropService.instance.debugReset();
    StreakCelebrationService.instance.debugReset();
  });

  Future<void> pumpPresenter(
    WidgetTester tester, {
    required ChestService chestService,
  }) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        builder: (context, child) => ChestDropPresenter(
          navigatorKey: navKey,
          chestService: chestService,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );
    await tester.pump();
  }

  /// The reel's word. Since the CHEST SET package (Dec 22, 2026)
  /// the reel spins through RARITIES and always starts on COMMON:
  /// the roll was decided when the chest dropped and the taps only
  /// reveal it, so the opening word no longer names the chest.
  String stageRarity(WidgetTester tester) =>
      (tester.widget<Text>(find.byKey(const Key('chestTierLabel')))).data!;

  /// Which of the nine chests is on stage, read off the art.
  String stageChest(WidgetTester tester) {
    final art = tester.widgetList<ChestArt>(find.byType(ChestArt)).first;
    return (art.key! as ValueKey<String>).value.split('_').last;
  }

  group('ChestDropService queue (unit)', () {
    test('FIFO: presentNext consumes in order, one at a time', () async {
      final service = ChestDropService.instance;
      final shown = <String>[];
      service.holdAll([dropA, dropB]);
      expect(service.queueLength, 2);
      expect(service.next, dropA);
      await service.presentNext((d) async => shown.add(d.id));
      expect(shown, ['a']);
      expect(service.isShowing, isFalse);
      expect(service.next, dropB);
      await service.presentNext((d) async => shown.add(d.id));
      expect(shown, ['a', 'b']);
      expect(service.next, isNull);
    });

    test('duplicate holds are no-ops; a presented drop never '
        're-enters the queue', () async {
      final service = ChestDropService.instance;
      service.hold(dropA);
      service.hold(dropA);
      service.holdAll([dropA, dropB, dropB]);
      expect(service.queueLength, 2);
      await service.presentNext((_) async {});
      service.hold(dropA); // already presented this run
      expect(service.queueLength, 1);
      expect(service.next, dropB);
    });
  });

  group('Auto-present (checks 1, 2, 4, 5)', () {
    testWidgets(
        'check 1: a held drop waits out the celebration, then the '
        'flow is pushed — no dialog ever appears', (tester) async {
      final fake = FakeChests()
        ..inventoryResult = [chestItem('a', ChestTier.streak)]
        ..openResult = scriptFor(ChestTier.streak);
      await pumpPresenter(tester, chestService: fake.service);
      // The streak celebration owns the stage (pending).
      StreakCelebrationService.instance.hold(
        PendingStreakCelebration(
          data: StreakCelebrationData(
            count: 5,
            week: [
              for (var i = 0; i < 7; i++)
                (
                  label: ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'][i],
                  counted: i == 0,
                  isToday: i == 0,
                  restored: false,
                ),
            ],
            isMilestoneDay: false,
          ),
          dayKey: '2026-12-03',
        ),
      );
      ChestDropService.instance.hold(dropA);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1200));
      expect(find.byType(ChestOpenScreen), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const Key('chestDropPrompt')), findsNothing);
      // The celebration clears: the flow is pushed directly.
      StreakCelebrationService.instance.debugReset();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        find.byKey(const ValueKey('chest_auto_present')),
        findsOneWidget,
      );
      expect(stageRarity(tester), 'COMMON', reason: 'the reel opens on common');
      expect(stageChest(tester), 'daily', reason: "the legacy streak chest's art");
      expect(fake.openCalls, 0, reason: 'deferred: no open on entry');
    });

    testWidgets(
        'check 2: closing the auto-presented flow unengaged makes '
        'zero opener calls; the chest stays in the inbox and never '
        're-presents this run', (tester) async {
      final fake = FakeChests()
        ..inventoryResult = [chestItem('a', ChestTier.streak)]
        ..openResult = scriptFor(ChestTier.streak);
      await fake.service.syncInventory();
      expect(fake.service.totalCount, 1);
      await pumpPresenter(tester, chestService: fake.service);
      ChestDropService.instance.hold(dropA);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      // Back out before any tap.
      await tester.tap(find.byKey(const Key('chestOpenClose')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ChestOpenScreen), findsNothing);
      expect(fake.openCalls, 0);
      expect(fake.service.totalCount, 1, reason: 'never consumed');
      // No re-present in the same run: resume + a re-hold (the
      // re-sync shape) are both no-ops.
      ChestDropService.instance.handleResumed();
      ChestDropService.instance.hold(dropA);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.byType(ChestOpenScreen), findsNothing);
      // The chest renders in the inbox sheet, Open button intact.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ChestsSheet(chestService: fake.service)),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('chestOpen-a')), findsOneWidget);
    });

    testWidgets(
        'check 4: two fresh drops present sequentially in payload '
        'order, each exactly once', (tester) async {
      final fake = FakeChests()
        ..inventoryResult = [
          chestItem('a', ChestTier.streak),
          chestItem('b', ChestTier.mega),
        ]
        ..openResult = scriptFor(ChestTier.mega);
      await pumpPresenter(tester, chestService: fake.service);
      ChestDropService.instance.holdAll([dropA, dropB]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // First drop on stage; the second waits — never stacked.
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(stageRarity(tester), 'COMMON', reason: 'the reel opens on common');
      expect(stageChest(tester), 'daily', reason: "the legacy streak chest's art");
      expect(ChestDropService.instance.queueLength, 1);
      // Engage the first: the opener fires for 'a' first.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(fake.openCalls, 1);
      expect(fake.lastOpenedId, 'a');
      // Close it: the second flow presents.
      await tester.tap(find.byKey(const Key('chestOpenClose')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(stageChest(tester), 'milestone',
          reason: "the legacy MEGA chest's art");
      // Engage the second: opener fires for 'b'.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(fake.openCalls, 2);
      expect(fake.lastOpenedId, 'b');
      await tester.tap(find.byKey(const Key('chestOpenClose')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ChestOpenScreen), findsNothing);
      // Exactly once across re-syncs and resume events.
      ChestDropService.instance.holdAll([dropA, dropB]);
      ChestDropService.instance.handleResumed();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.byType(ChestOpenScreen), findsNothing);
      expect(fake.openCalls, 2);
    });

    testWidgets(
        'check 4b: backing out of the first drop unengaged still '
        'presents the second', (tester) async {
      final fake = FakeChests()
        ..inventoryResult = [
          chestItem('a', ChestTier.streak),
          chestItem('b', ChestTier.mega),
        ]
        ..openResult = scriptFor(ChestTier.mega);
      await pumpPresenter(tester, chestService: fake.service);
      ChestDropService.instance.holdAll([dropA, dropB]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(stageRarity(tester), 'COMMON', reason: 'the reel opens on common');
      expect(stageChest(tester), 'daily', reason: "the legacy streak chest's art");
      await tester.tap(find.byKey(const Key('chestOpenClose')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(fake.openCalls, 0, reason: 'the first was never engaged');
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(stageChest(tester), 'milestone',
          reason: "the legacy MEGA chest's art");
    });

    testWidgets(
        'R2: a backed-out chest re-presents on the next app open '
        '(a new run), and presentation does not consume it',
        (tester) async {
      final fake = FakeChests()
        ..inventoryResult = [chestItem('a', ChestTier.streak)]
        ..openResult = scriptFor(ChestTier.streak);
      await fake.service.syncInventory();
      await pumpPresenter(tester, chestService: fake.service);
      // First run: the app-open trigger hands the unopened
      // inventory to the presenter.
      ChestDropService.instance.holdInventory(fake.service.inventory);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(fake.openCalls, 0,
          reason: 'presentation never fires the open call');
      // Back out unengaged: not consumed, no same-run re-present.
      await tester.tap(find.byKey(const Key('chestOpenClose')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ChestOpenScreen), findsNothing);
      expect(fake.openCalls, 0);
      expect(fake.service.totalCount, 1);
      ChestDropService.instance.holdInventory(fake.service.inventory);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ChestOpenScreen), findsNothing,
          reason: 'same run: the presented-set still blocks it');
      // Next app open = a new run (fresh presented set) with the
      // presenter remounted: the chest presents again. (Unmount
      // fully first — a same-type pumpWidget would reuse the
      // presenter State and never re-register.)
      ChestDropService.instance.debugReset();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      await pumpPresenter(tester, chestService: fake.service);
      ChestDropService.instance.holdInventory(fake.service.inventory);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(stageRarity(tester), 'COMMON', reason: 'the reel opens on common');
      expect(stageChest(tester), 'daily', reason: "the legacy streak chest's art");
      expect(fake.openCalls, 0,
          reason: 're-presentation still never fires the open call');
      expect(fake.service.totalCount, 1, reason: 'never consumed');
    });

    testWidgets(
        'check 5: a drop held while backgrounded presents on '
        'resume, not before', (tester) async {
      final fake = FakeChests()
        ..inventoryResult = [chestItem('a', ChestTier.streak)]
        ..openResult = scriptFor(ChestTier.streak);
      await pumpPresenter(tester, chestService: fake.service);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      ChestDropService.instance.hold(dropA);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.byType(ChestOpenScreen), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(fake.openCalls, 0);
    });
  });
}
