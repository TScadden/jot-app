import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_open_flow.dart';

/// The chest takeover shares the streak celebration's back guard.
/// Exercise the production push helper rather than mounting the screen
/// as a root route (which cannot be popped in the first place).
void main() {
  Future<void> pushFlow(
    WidgetTester tester, {
    required Future<ChestOpenResult?> Function(String) opener,
    bool deferredStart = false,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showChestOpenFlow(
                  context,
                  chest: ChestItem(
                    id: 'synthetic-chest',
                    tier: ChestTier.daily,
                    kind: ChestKind.daily,
                    createdAt: DateTime.utc(2026, 12, 31),
                  ),
                  opener: opener,
                  onBalance: (_) {},
                  onRewardLanded: (_) {},
                  deferredStart: deferredStart,
                ),
                child: const Text('Open test chest'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open test chest'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ChestOpenScreen), findsOneWidget);
  }

  ChestOpenResult reward() => const ChestOpenResult(
    tapOutcomes: [false, false, false],
    finalTier: ChestTier.daily,
    finalKind: ChestKind.daily,
    rarity: ChestRarity.common,
    revealSteps: [ChestRarity.common, ChestRarity.common, ChestRarity.common],
    gemsGranted: 10,
    newBalance: 30,
  );

  Future<void> assertBackBlocked(WidgetTester tester) async {
    final route = ModalRoute.of(
      tester.element(find.byType(ChestOpenScreen)),
    );
    expect(route?.popDisposition, RoutePopDisposition.doNotPop);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(ChestOpenScreen), findsOneWidget);
  }

  testWidgets('unengaged auto chest ignores system back and edge swipe; '
      'explicit Close leaves it unopened', (tester) async {
    var openCalls = 0;
    await pushFlow(
      tester,
      opener: (_) async {
        openCalls++;
        return reward();
      },
      deferredStart: true,
    );
    await assertBackBlocked(tester);
    await tester.dragFrom(const Offset(2, 250), const Offset(300, 0));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ChestOpenScreen), findsOneWidget);
    expect(openCalls, 0);

    await tester.tap(find.byKey(const Key('chestOpenClose')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ChestOpenScreen), findsNothing);
    expect(find.text('Open test chest'), findsOneWidget);
    expect(openCalls, 0);
  });

  testWidgets('manual chest stays through spins and reward; '
      'explicit Continue returns to host', (tester) async {
    var openCalls = 0;
    await pushFlow(
      tester,
      opener: (_) async {
        openCalls++;
        return reward();
      },
    );
    expect(openCalls, 1);
    expect(find.text('Tap to spin'), findsOneWidget);
    await assertBackBlocked(tester);

    // Spend the three chances and let the final reel spin land.
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const Key('chestOpenStage')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
    }
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('Tap to open'), findsOneWidget);
    await tester.tap(find.byKey(const Key('chestOpenStage')));
    await tester.pump();
    await assertBackBlocked(tester);

    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.byKey(const Key('chestContinue')), findsOneWidget);
    await assertBackBlocked(tester);
    await tester.tap(find.byKey(const Key('chestContinue')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ChestOpenScreen), findsNothing);
    expect(find.text('Open test chest'), findsOneWidget);
    expect(openCalls, 1);
  });

  testWidgets('failed chest still blocks back; explicit Later works', (
    tester,
  ) async {
    await pushFlow(tester, opener: (_) async => null);
    expect(find.byKey(const Key('chestOpenFailed')), findsOneWidget);
    await assertBackBlocked(tester);
    await tester.tap(find.byKey(const Key('chestOpenLater')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ChestOpenScreen), findsNothing);
    expect(find.text('Open test chest'), findsOneWidget);
  });
}
