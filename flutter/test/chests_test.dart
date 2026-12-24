import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/features/home/chest_open_flow.dart';
import 'package:tabs_lab/src/features/home/chests_sheet.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';

/// A legacy-shaped chest row: the server's old `tier` wire name maps
/// onto one of the nine chests (streak -> Daily, mega -> Milestone).
ChestItem chest(String id, ChestTier tier) => ChestItem(
      id: id,
      tier: tier,
      kind: ChestKind.fromWire(tier.wireName),
      createdAt: DateTime.utc(2026, 11, 26),
    );

ChestOpenResult script(
  List<bool> outcomes,
  ChestTier finalTier, {
  int gems = 25,
  int balance = 445,
  ChestKind? kind,
  ChestRarity? rarity,
  List<ChestRarity> revealSteps = const [],
}) => ChestOpenResult(
  tapOutcomes: outcomes,
  finalTier: finalTier,
  finalKind: kind ?? ChestKind.fromWire(finalTier.wireName),
  rarity: rarity,
  revealSteps: revealSteps,
  gemsGranted: gems,
  newBalance: balance,
);

/// A roll under the CHEST SET model (Dec 22, 2026): the server
/// decided the chest and its rarity when it dropped, and sends the
/// three reveal steps the reel climbs through.
ChestOpenResult roll(
  List<ChestRarity> steps, {
  ChestKind kind = ChestKind.daily,
  int gems = 10,
  int balance = 445,
}) => ChestOpenResult(
  tapOutcomes: const [false, false, false],
  finalTier: kind.legacyTier,
  finalKind: kind,
  rarity: steps.last,
  revealSteps: steps,
  gemsGranted: gems,
  newBalance: balance,
);

/// A ChestService wired to in-memory fakes.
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

void main() {
  group('ChestTier — lowercase wire contract (Mason PR #75)', () {
    test('parses lowercase tiers, rejects anything else', () {
      expect(ChestTier.tryParse('daily'), ChestTier.daily);
      expect(ChestTier.tryParse('streak'), ChestTier.streak);
      expect(ChestTier.tryParse('mega'), ChestTier.mega);
      expect(ChestTier.tryParse('gold'), isNull);
      expect(ChestTier.tryParse(7), isNull);
      expect(ChestTier.tryParse(null), isNull);
    });

    test('payouts and labels', () {
      expect(ChestTier.daily.payout, 10);
      expect(ChestTier.streak.payout, 25);
      expect(ChestTier.mega.payout, 100);
      expect(ChestTier.daily.stageLabel, 'DAILY');
      expect(ChestTier.streak.stageLabel, 'STREAK');
      expect(ChestTier.mega.stageLabel, 'MEGA');
      expect(ChestTier.daily.rowName, 'Daily Chest');
      expect(ChestTier.streak.rowName, 'Streak Chest');
      expect(ChestTier.mega.rowName, 'MEGA Chest');
      expect(ChestTier.daily.upgraded, ChestTier.streak);
      expect(ChestTier.streak.upgraded, ChestTier.mega);
      expect(ChestTier.mega.upgraded, isNull);
    });
  });

  group('API response parsing', () {
    test('inventory body {chests:[...], counts:{...}} parses', () {
      final items = ChestService.parseInventory({
        'chests': [
          {'id': 'c1', 'tier': 'streak', 'createdAt': '2026-11-26T10:00:00Z'},
          {'id': 'c2', 'tier': 'mega', 'createdAt': '2026-11-26T09:00:00Z'},
          {'id': 'c3', 'tier': 'water', 'createdAt': '2026-12-22T09:00:00Z'},
          {'id': 'odd', 'tier': 'gold'},
          {'id': 'bad'},
        ],
        'counts': {'daily': 0, 'streak': 1, 'mega': 1, 'total': 2},
      });
      // Since the CHEST SET package (Dec 22, 2026) the wire name is
      // the chest, not a tier: the nine names parse, a name we don't
      // know still parses as a chest (Daily art) rather than being
      // dropped, and only a row missing its name is skipped.
      expect(items, hasLength(4));
      expect(items![0].id, 'c1');
      expect(items[0].kind, ChestKind.daily);
      expect(items[1].kind, ChestKind.milestone);
      expect(items[2].kind, ChestKind.water);
      expect(items[3].kind, ChestKind.daily);
      expect(items[0].tier, ChestTier.streak);
      expect(items[1].tier, ChestTier.mega);
    });

    test('inventory body malformed -> null, never invented', () {
      expect(ChestService.parseInventory(null), isNull);
      expect(ChestService.parseInventory({'nope': []}), isNull);
      expect(ChestService.parseInventory({'chests': 'x'}), isNull);
    });

    test('open result parses the exact server shape', () {
      final r = ChestOpenResult.fromJson({
        'tapOutcomes': [true, false, true],
        'finalTier': 'mega',
        'gemsGranted': 100,
        'newBalance': 520,
      });
      expect(r, isNotNull);
      expect(r!.tapOutcomes, [true, false, true]);
      expect(r.finalTier, ChestTier.mega);
      expect(r.gemsGranted, 100);
      expect(r.newBalance, 520);
    });

    test('open result rejects malformed scripts', () {
      expect(
        ChestOpenResult.fromJson({
          'tapOutcomes': [true, false],
          'finalTier': 'mega',
          'gemsGranted': 100,
          'newBalance': 520,
        }),
        isNull,
      );
      expect(
        ChestOpenResult.fromJson({
          'tapOutcomes': [true, 'yes', false],
          'finalTier': 'mega',
          'gemsGranted': 100,
          'newBalance': 520,
        }),
        isNull,
      );
      // A chest name we don't know is NOT malformed: the roll still
      // pays, the art falls back to Daily.
      final unknown = ChestOpenResult.fromJson({
        'tapOutcomes': [true, false, false],
        'finalTier': 'gold',
        'gemsGranted': 100,
        'newBalance': 520,
      });
      expect(unknown, isNotNull);
      expect(unknown!.finalKind, ChestKind.daily);
    });

    test('chestDropped settlement payload parses lowercase', () {
      final drop = ChestDrop.parseChestDropped({
        'chestDropped': {'id': 'c9', 'tier': 'daily'},
      });
      expect(drop, isNotNull);
      expect(drop!.id, 'c9');
      expect(drop.tier, ChestTier.daily);
      expect(drop.kind, ChestKind.daily);
      // One of the nine, named on the wire where the tier used to be.
      final labs = ChestDrop.parseChestDropped({
        'chestDropped': {'id': 'c10', 'tier': 'labs'},
      });
      expect(labs!.kind, ChestKind.labs);
      expect(ChestDrop.parseChestDropped({'chestDropped': null}), isNull);
      expect(ChestDrop.parseChestDropped(null), isNull);
      expect(
        ChestDrop.parseChestDropped({
          'chestDropped': {'id': 'c9'},
        }),
        isNull,
      );
    });
  });

  group('ChestService state', () {
    test('sync populates inventory, counts and badge total', () async {
      final fake = FakeChests()
        ..inventoryResult = [
          chest('a', ChestTier.streak),
          chest('b', ChestTier.streak),
          chest('c', ChestTier.mega),
        ];
      final got = await fake.service.syncInventory();
      expect(got, hasLength(3));
      expect(fake.service.totalCount, 3);
      expect(fake.service.countsByTier[ChestTier.streak], 2);
      expect(fake.service.countsByTier[ChestTier.mega], 1);
      expect(fake.service.groupedByTier[ChestTier.streak], hasLength(2));
    });

    test('failed sync keeps the previous inventory', () async {
      final fake = FakeChests()
        ..inventoryResult = [chest('a', ChestTier.daily)];
      await fake.service.syncInventory();
      fake.inventoryResult = null;
      expect(await fake.service.syncInventory(), isNull);
      expect(fake.service.totalCount, 1);
    });

    test('settlement sync reports only a never-seen chest, once', () async {
      final fake = FakeChests()
        ..inventoryResult = [chest('a', ChestTier.daily)];
      await fake.service.syncInventory(); // seeds known ids
      fake.inventoryResult = [
        chest('b', ChestTier.mega),
        chest('a', ChestTier.daily),
      ];
      final drops = await fake.service.syncAfterSettlement();
      expect(drops, hasLength(1));
      expect(drops.single.id, 'b');
      expect(drops.single.tier, ChestTier.mega);
      // Same inventory again: nothing new, no second report.
      expect(await fake.service.syncAfterSettlement(), isEmpty);
    });

    test('settlement sync returns ALL fresh drops in payload order', () async {
      final fake = FakeChests()
        ..inventoryResult = [chest('a', ChestTier.daily)];
      await fake.service.syncInventory(); // seeds known ids
      fake.inventoryResult = [
        chest('c', ChestTier.streak),
        chest('a', ChestTier.daily),
        chest('b', ChestTier.mega),
      ];
      final drops = await fake.service.syncAfterSettlement();
      expect(drops.map((d) => d.id), ['c', 'b']);
      expect(drops.map((d) => d.tier), [ChestTier.streak, ChestTier.mega]);
      // Every fetched id was recorded known either way.
      expect(await fake.service.syncAfterSettlement(), isEmpty);
    });

    test(
      'settlement sync failure reports no drops, inventory stands',
      () async {
        final fake = FakeChests()
          ..inventoryResult = [chest('a', ChestTier.daily)];
        await fake.service.syncInventory();
        fake.inventoryResult = null;
        expect(await fake.service.syncAfterSettlement(), isEmpty);
        expect(fake.service.totalCount, 1);
      },
    );

    test('open removes the chest and returns the script', () async {
      final fake = FakeChests()
        ..inventoryResult = [chest('a', ChestTier.daily)]
        ..openResult = script(
          [false, false, false],
          ChestTier.daily,
          gems: 10,
          balance: 430,
        );
      await fake.service.syncInventory();
      final r = await fake.service.openChest('a');
      expect(r, isNotNull);
      expect(r!.gemsGranted, 10);
      expect(fake.service.totalCount, 0);
      expect(fake.lastOpenedId, 'a');
    });

    test('failed open keeps the chest in the inbox', () async {
      final fake = FakeChests()
        ..inventoryResult = [chest('a', ChestTier.daily)]
        ..openResult = null;
      await fake.service.syncInventory();
      expect(await fake.service.openChest('a'), isNull);
      expect(fake.service.totalCount, 1);
    });
  });

  group('ChestOpenController — scripted outcomes', () {
    Future<ChestOpenController> started(
      ChestTier start,
      ChestOpenResult result,
    ) async {
      final c = ChestOpenController(
        chest: chest('x', start),
        opener: (_) async => result,
      );
      await c.start();
      return c;
    }

    test('no climb: a common roll stays COMMON across all three taps',
        () async {
      final c = await started(
        ChestTier.daily,
        roll(const [
          ChestRarity.common,
          ChestRarity.common,
          ChestRarity.common,
        ]),
      );
      expect(c.phase, ChestOpenPhase.chances);
      for (var i = 0; i < 3; i++) {
        expect(c.tapChance(), isTrue);
        expect(c.displayRarity, ChestRarity.common);
      }
      expect(c.tapChance(), isFalse, reason: 'a 4th tap spends nothing');
    });

    test('the reel climbs through the steps the server sent', () async {
      final c = await started(
        ChestTier.daily,
        roll(
          const [
            ChestRarity.common,
            ChestRarity.uncommon,
            ChestRarity.rare,
          ],
          kind: ChestKind.labs,
        ),
      );
      // Before the first tap the reel sits on common: nothing is
      // revealed yet.
      expect(c.displayRarity, ChestRarity.common);
      c.tapChance();
      expect(c.displayRarity, ChestRarity.common);
      c.tapChance();
      expect(c.displayRarity, ChestRarity.uncommon);
      c.tapChance();
      expect(c.displayRarity, ChestRarity.rare);
      expect(c.displayRarity, c.result!.rarity);
      expect(c.displayKind, ChestKind.labs);
    });

    test('a legacy chest with no steps holds its start rarity', () async {
      final c = await started(
        ChestTier.mega,
        script([false, false, false], ChestTier.mega, gems: 100),
      );
      c.tapChance();
      c.tapChance();
      c.tapChance();
      expect(c.displayRarity, ChestRarity.common);
      expect(c.displayKind, ChestKind.milestone,
          reason: 'the legacy MEGA chest reads as the Milestone chest');
    });

    test('phase gating: open only after chances complete', () async {
      final c = await started(
        ChestTier.streak,
        script([false, false, false], ChestTier.streak),
      );
      expect(c.beginOpen(), isFalse);
      c.tapChance();
      c.tapChance();
      c.tapChance();
      expect(
        c.beginOpen(),
        isFalse,
        reason: 'the fade/beat must complete first',
      );
      c.completeChances();
      expect(c.phase, ChestOpenPhase.readyToOpen);
      expect(c.beginOpen(), isTrue);
      expect(c.phase, ChestOpenPhase.opening);
      c.showReveal();
      expect(c.phase, ChestOpenPhase.reveal);
    });

    test('failed open -> loadFailed -> retry replays the call', () async {
      var attempts = 0;
      final c = ChestOpenController(
        chest: chest('x', ChestTier.daily),
        opener: (_) async {
          attempts++;
          return attempts == 1
              ? null
              : script([false, false, false], ChestTier.daily);
        },
      );
      await c.start();
      expect(c.phase, ChestOpenPhase.loadFailed);
      await c.retry();
      expect(attempts, 2);
      expect(c.phase, ChestOpenPhase.chances);
    });

    test('balance adoption: onBalance fires with newBalance', () async {
      int? adopted;
      final c = ChestOpenController(
        chest: chest('x', ChestTier.daily),
        opener: (_) async => script(
          [false, false, false],
          ChestTier.daily,
          gems: 10,
          balance: 99,
        ),
        onBalance: (b) => adopted = b,
      );
      await c.start();
      expect(adopted, 99);
      expect(c.balanceBefore, 89);
    });
  });

  group('ChestOpenController — deferred start (auto-present, D2)', () {
    test('no open call until engagement; start() never fires it', () async {
      var calls = 0;
      final c = ChestOpenController(
        chest: chest('x', ChestTier.daily),
        opener: (_) async {
          calls++;
          return script([false, false, false], ChestTier.daily);
        },
        deferredStart: true,
      );
      expect(c.phase, ChestOpenPhase.preEngagement);
      await c.start(); // entry must NOT consume in deferred mode
      expect(calls, 0);
      expect(c.phase, ChestOpenPhase.preEngagement);
      expect(c.tapChance(), isFalse, reason: 'no script yet, no spend');
      expect(c.tapsUsed, 0);
    });

    test('engagement fires exactly one call and spends chance #1', () async {
      var calls = 0;
      String? openedId;
      final c = ChestOpenController(
        chest: chest('x', ChestTier.daily),
        opener: (id) async {
          calls++;
          openedId = id;
          return roll(const [
          ChestRarity.common,
          ChestRarity.common,
          ChestRarity.uncommon,
        ], kind: ChestKind.water);
        },
        deferredStart: true,
      );
      expect(await c.engage(), isTrue);
      expect(calls, 1);
      expect(openedId, 'x');
      expect(c.phase, ChestOpenPhase.chances);
      expect(c.tapsUsed, 1, reason: 'the engagement tap spends chance #1');
      expect(
        c.displayRarity,
        ChestRarity.common,
        reason: 'the engagement tap reveals step 1, which is common',
      );
      // A second engage is not a thing: phase has moved on.
      expect(await c.engage(), isFalse);
      expect(calls, 1);
      // The remaining two taps play under the normal rules.
      expect(c.tapChance(), isTrue);
      expect(c.tapChance(), isTrue);
      expect(c.tapChance(), isFalse);
      expect(c.displayRarity, c.result!.rarity);
    });

    test('engagement failure -> loadFailed, no spend; retry engages', () async {
      var attempts = 0;
      final c = ChestOpenController(
        chest: chest('x', ChestTier.daily),
        opener: (_) async {
          attempts++;
          return attempts == 1
              ? null
              : script([false, false, false], ChestTier.daily);
        },
        deferredStart: true,
      );
      expect(await c.engage(), isFalse);
      expect(c.phase, ChestOpenPhase.loadFailed);
      expect(c.tapsUsed, 0, reason: 'a failed engagement spends nothing');
      await c.retry();
      expect(attempts, 2);
      expect(c.phase, ChestOpenPhase.chances);
      expect(c.tapsUsed, 1, reason: 'the retry IS the engagement');
    });
  });

  group('Freeze price (founder raise, Dec 22, 2026)', () {
    test('client freeze price is 600 gems, and the server charges it', () {
      expect(GemCopy.freezePrice, 600);
      expect(GemCopy.buyButtonLabel, 'GET ONE MORE FREEZE · 600 GEMS');
    });
  });

  group('Juno ruled copy (byte-exact spot checks)', () {
    test('ruling strings', () {
      expect(ChestCopy.sheetTitle, 'Chests');
      expect(
        ChestCopy.emptyState,
        'No chests yet. Finish your day for a chance at a chest.',
      );
      expect(ChestCopy.loadError, "Couldn't load your chests.");
      expect(ChestCopy.loadRetry, 'Try again');
      expect(ChestCopy.openError, "Couldn't open that chest.");
      expect(ChestCopy.openRetry, 'Try again');
      expect(ChestCopy.openLater, 'Later');
      expect(ChestCopy.tapTap, 'Tap to spin');
      expect(ChestCopy.oneChanceLeft, '1 spin left');
      expect(ChestCopy.tapToOpen, 'Tap to open');
      expect(ChestCopy.plusGems(25), '+25');
      expect(ChestCopy.gemsLabel, 'gems');
      expect(
        ChestCopy.rewardCaption,
        'You earned a reward for finishing your day!',
      );
      expect(ChestCopy.continueLabel, 'CONTINUE');
    });
  });

  group('Widgets', () {
    testWidgets('gem pill badge: hidden at 0, count + a11y at n>=1', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: HomeGemPill(gemBalance: 42))),
      );
      expect(find.byKey(const Key('homeGemPillChestBadge')), findsNothing);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: HomeGemPill(gemBalance: 42, chestCount: 3)),
        ),
      );
      expect(find.byKey(const Key('homeGemPillChestBadge')), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.bySemanticsLabel('3 unopened chests'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: HomeGemPill(gemBalance: 42, chestCount: 1)),
        ),
      );
      expect(find.bySemanticsLabel('1 unopened chest'), findsOneWidget);
    });

    testWidgets('inbox sheet: empty state (ruling #2)', (tester) async {
      final fake = FakeChests()..inventoryResult = [];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ChestsSheet(chestService: fake.service)),
        ),
      );
      await tester.pump();
      expect(find.text('Chests'), findsOneWidget);
      expect(
        find.text('No chests yet. Finish your day for a chance at a chest.'),
        findsOneWidget,
      );
    });

    testWidgets('inbox sheet: stacked inventory groups rows by chest', (
      tester,
    ) async {
      final fake = FakeChests()
        ..inventoryResult = [
          chest('a', ChestTier.streak),
          chest('b', ChestTier.streak),
          chest('c', ChestTier.mega),
        ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ChestsSheet(chestService: fake.service)),
        ),
      );
      await tester.pump();
      // Legacy rows: streak reads as the Daily chest, mega as the
      // Milestone chest (CHEST SET package, Dec 22, 2026).
      expect(find.text('Daily Chest'), findsWidgets);
      expect(find.text('Milestone Chest'), findsWidgets);
      expect(find.byKey(const Key('chestOpen-a')), findsOneWidget);
      expect(find.byKey(const Key('chestOpen-b')), findsOneWidget);
      expect(find.byKey(const Key('chestOpen-c')), findsOneWidget);
    });

    testWidgets('inbox sheet: load failure shows ruling #7/#8, not empty', (
      tester,
    ) async {
      final fake = FakeChests()..inventoryResult = null;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ChestsSheet(chestService: fake.service)),
        ),
      );
      await tester.pump();
      expect(find.text("Couldn't load your chests."), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.byKey(const Key('chestsEmptyState')), findsNothing);
    });

    testWidgets('open flow: a scripted roll reaches the reward card', (
      tester,
    ) async {
      final fake = FakeChests()
        ..inventoryResult = [chest('a', ChestTier.daily)]
        ..openResult = roll(
          const [
            ChestRarity.common,
            ChestRarity.uncommon,
            ChestRarity.uncommon,
          ],
          kind: ChestKind.water,
          gems: 25,
          balance: 445,
        );
      await tester.pumpWidget(
        MaterialApp(
          home: ChestOpenScreen(
            chest: chest('a', ChestTier.daily),
            service: fake.service,
          ),
        ),
      );
      await tester.pump();
      // Entry fired the open call; chances phase is live. The
      // manual path never carries the auto-present marker.
      expect(fake.openCalls, 1);
      expect(find.byKey(const ValueKey('chest_auto_present')), findsNothing);
      expect(find.byKey(const Key('chestTierLabel')), findsOneWidget);
      expect(
        (tester.widget<Text>(find.byKey(const Key('chestTierLabel')))).data,
        'COMMON',
      );
      expect(find.text('Tap to spin'), findsOneWidget);

      // Tap 1 reveals step 1, which is common: the reel holds.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      expect(
        (tester.widget<Text>(find.byKey(const Key('chestTierLabel')))).data,
        'COMMON',
      );
      expect(
        find.text('Tap to spin'),
        findsOneWidget,
        reason: '2 chances remain',
      );

      // Tap 2: exactly one chance left (ruling wiring condition).
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      expect(find.text('1 spin left'), findsOneWidget);

      // Tap 3 spends the last chance; after orbit + fade + beat,
      // "Tap to open!" shows. (Stepped pumps: a ticker that starts
      // mid-pump only advances on subsequent frames.)
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(find.text('Tap to open'), findsOneWidget);

      // Open tap -> sequence -> reward card.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(find.text('+25'), findsOneWidget);
      expect(
        find.text('You earned a reward for finishing your day!'),
        findsOneWidget,
      );
      expect(find.text('CONTINUE'), findsOneWidget);
      expect(find.text('445'), findsOneWidget);
    });

    testWidgets('reel: the chest follows the reel (Worth changes on '
        'landing), quick taps are never swallowed, and no stale prompt '
        'shows after the last spin', (tester) async {
      final fake = FakeChests()
        ..inventoryResult = [chest('a', ChestTier.daily)]
        ..openResult = roll(
          const [
            ChestRarity.uncommon,
            ChestRarity.uncommon,
            ChestRarity.uncommon,
          ],
          kind: ChestKind.water,
          gems: 25,
          balance: 445,
        );
      await tester.pumpWidget(
        MaterialApp(
          home: ChestOpenScreen(
            chest: chest('a', ChestTier.daily),
            service: fake.service,
          ),
        ),
      );
      await tester.pump();
      String worth() =>
          tester.widget<Text>(find.byKey(const Key('chestWorth'))).data!;
      expect(worth(), 'Worth 10 gems');
      // Tap 1 reveals an uncommon: the reel is headed there at once,
      // but the chest and its worth change when the spin lands.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(worth(), 'Worth 10 gems', reason: 'still spinning');
      await tester.pump(const Duration(milliseconds: 600));
      expect(worth(), 'Worth 25 gems');
      expect(
        (tester.widget<Text>(find.byKey(const Key('chestTierLabel')))).data,
        'UNCOMMON',
      );
      // Taps 2 and 3 land mid-spin: both count.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Tap to spin'), findsNothing);
      expect(find.text('1 spin left'), findsNothing);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(find.text('Tap to open'), findsOneWidget);
      expect(worth(), 'Worth 25 gems',
          reason: 'the landed roll still names what the chest is worth');
    });

    // The reel paints a long translated strip inside a clipped viewport.
    // A keyed word can exist without being visible, so verify that the
    // landed word is centered in the actual viewport after every spin.
    void expectLandedWord(WidgetTester tester, ChestRarity rarity) {
      final label = find.byKey(const Key('chestTierLabel'));
      expect(label, findsOneWidget);
      expect(tester.widget<Text>(label).data, rarity.stageLabel);
      final reel = find.ancestor(
        of: label,
        matching: find.byType(ClipRRect),
      ).first;
      final viewport = tester.getRect(reel);
      final word = tester.getRect(label);
      expect(word.width, greaterThan(0));
      expect(word.height, greaterThan(0));
      expect(viewport.contains(word.center), isTrue);
      expect(word.center.dx, closeTo(viewport.center.dx, 0.1));
      expect(word.center.dy, closeTo(viewport.center.dy, 2));
    }

    testWidgets('reel labels stay visible after every settled spin', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const steps = [
        ChestRarity.common,
        ChestRarity.uncommon,
        ChestRarity.uncommon,
      ];
      final fake = FakeChests()
        ..openResult = roll(steps, kind: ChestKind.water, gems: 25);
      await tester.pumpWidget(
        MaterialApp(
          home: ChestOpenScreen(
            chest: chest('a', ChestTier.daily),
            service: fake.service,
            onBalance: (_) {},
            onRewardLanded: (_) {},
          ),
        ),
      );
      await tester.pump();
      expectLandedWord(tester, ChestRarity.common);
      for (final rarity in steps) {
        await tester.tap(find.byKey(const Key('chestOpenStage')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        await tester.pump();
        expectLandedWord(tester, rarity);
        expect(
          tester.widget<Text>(find.byKey(const Key('chestWorth'))).data,
          ChestCopy.worth(rarity.payout),
        );
      }
      expect(find.text('Tap to open'), findsOneWidget);
      expect(fake.openCalls, 1);
    });

    testWidgets('reel label stays visible on final legendary rapid spin', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const steps = [
        ChestRarity.epic,
        ChestRarity.mythic,
        ChestRarity.legendary,
      ];
      final fake = FakeChests()
        ..openResult = const ChestOpenResult(
          tapOutcomes: [false, false, false],
          finalTier: ChestTier.mega,
          finalKind: ChestKind.milestone,
          rarity: ChestRarity.legendary,
          revealSteps: steps,
          reward: ChestReward.freeLevel,
          gemsGranted: 0,
          newBalance: 445,
        );
      await tester.pumpWidget(
        MaterialApp(
          home: ChestOpenScreen(
            chest: chest('a', ChestTier.daily),
            service: fake.service,
            onBalance: (_) {},
            onRewardLanded: (_) {},
          ),
        ),
      );
      await tester.pump();
      expectLandedWord(tester, ChestRarity.common);
      for (final _ in steps) {
        await tester.tap(find.byKey(const Key('chestOpenStage')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expectLandedWord(tester, ChestRarity.legendary);
      expect(find.text('A free level'), findsOneWidget);
      expect(find.text('Tap to open'), findsOneWidget);
      expect(fake.openCalls, 1);
    });

    /// Push a deferred (auto-present) flow over a host page via
    /// the production push helper, with a counting opener seam.
    Future<void> pushDeferred(
      WidgetTester tester, {
      required Future<ChestOpenResult?> Function(String) opener,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showChestOpenFlow(
                  ctx,
                  chest: chest('a', ChestTier.daily),
                  opener: opener,
                  deferredStart: true,
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('deferred flow: entry makes NO open call; closing unengaged '
        'keeps it that way (never auto-consumed)', (tester) async {
      var calls = 0;
      await pushDeferred(
        tester,
        opener: (_) async {
          calls++;
          return script([false, false, false], ChestTier.daily);
        },
      );
      expect(find.byType(ChestOpenScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chest_auto_present')),
        findsOneWidget,
        reason: 'the deferred screen carries the ship marker',
      );
      expect(calls, 0, reason: 'presentation alone never opens');
      // The stage renders exactly as the chances phase does.
      expect(
        (tester.widget<Text>(find.byKey(const Key('chestTierLabel')))).data,
        'COMMON',
      );
      expect(find.text('Tap to spin'), findsOneWidget);
      // Back out unengaged: still no call, flow gone.
      await tester.tap(find.byKey(const Key('chestOpenClose')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ChestOpenScreen), findsNothing);
      expect(calls, 0);
    });

    testWidgets('deferred flow: engagement failure -> loadFailed -> retry '
        'replays the call and spends chance #1', (tester) async {
      var calls = 0;
      await pushDeferred(
        tester,
        opener: (_) async {
          calls++;
          return calls == 1
              ? null
              : script([false, false, false], ChestTier.daily, gems: 10);
        },
      );
      // First tap engages: exactly one call, which fails.
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, 1);
      expect(find.byKey(const Key('chestOpenFailed')), findsOneWidget);
      expect(find.byKey(const Key('chestOpenRetry')), findsOneWidget);
      expect(find.byKey(const Key('chestOpenLater')), findsOneWidget);
      // Retry replays the same call; the script lands and the
      // engagement spends chance #1 (2 chances remain).
      await tester.tap(find.byKey(const Key('chestOpenRetry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(calls, 2);
      expect(find.byKey(const Key('chestOpenFailed')), findsNothing);
      expect(find.text('Tap to spin'), findsOneWidget);
    });
  });
}
