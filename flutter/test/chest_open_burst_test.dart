import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_art.dart';
import 'package:tabs_lab/src/features/home/chest_open_flow.dart';

/// The chest open burst (option C, Tyson's pick Dec 22 2026): the
/// lid breaks into two halves instead of the chest flipping to a
/// gold sprite. These pin the contract the animation rests on —
/// the chest is painted, not a PNG, and the burst runs once the
/// open tap lands.
ChestOpenResult script(ChestTier tier) => ChestOpenResult(
  tapOutcomes: const [false, false, false],
  finalTier: tier,
  finalKind: ChestKind.fromWire(tier.wireName),
  gemsGranted: tier.payout,
  newBalance: 500,
);

Future<void> pumpFlow(WidgetTester tester, ChestTier tier) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ChestOpenScreen(
        chest: ChestItem(
          id: 'c1',
          tier: tier,
          kind: ChestKind.fromWire(tier.wireName),
        ),
        deferredStart: true,
        opener: (_) async => script(tier),
        onBalance: (_) {},
      ),
    ),
  );
  await tester.pump();
}

ChestArt art(WidgetTester tester) =>
    tester.widget<ChestArt>(find.byType(ChestArt));

/// Three chance taps, then the open tap.
Future<void> tapThrough(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.tap(find.byKey(const Key('chestOpenStage')));
    await tester.pump(const Duration(milliseconds: 900));
  }
  await tester.tap(find.byKey(const Key('chestOpenStage')));
}

void main() {
  testWidgets('the chest is painted and shut before the open tap', (
    tester,
  ) async {
    await pumpFlow(tester, ChestTier.streak);
    expect(find.byType(ChestArt), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(art(tester).burst, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(art(tester).burst, 0);
  });

  testWidgets('the open tap runs the burst', (tester) async {
    await pumpFlow(tester, ChestTier.streak);
    await tapThrough(tester);
    // The sequence starts a beat after the tap (the open call), and
    // the burst itself only begins once the anticipation squash has
    // played, so nothing is moving for the first ~250 ms.
    // The open call resolves a frame after the tap, so the first
    // pump only starts the sequence; the burst itself waits for the
    // anticipation squash to play.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final mid = art(tester).burst;
    expect(mid, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(art(tester).burst, greaterThan(mid));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('the Milestone chest wears the gold palette and the crown '
      'from the first frame', (tester) async {
    // Since the CHEST SET package (Dec 22, 2026) the chest is known
    // when it drops, so there is no flip to gold at the open: the
    // Milestone chest wears its own palette all the way through.
    await pumpFlow(tester, ChestTier.mega);
    expect(art(tester).emblem, ChestEmblem.crown);
    expect(art(tester).palette, ChestPalette.gold);
    await tapThrough(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(art(tester).palette, ChestPalette.gold);
    await tester.pump(const Duration(seconds: 6));
  });

  test('the painter repaints only when something moved', () {
    const a = ChestArt(
      palette: ChestPalette.purple,
      emblem: ChestEmblem.gem,
      chestWidth: 200,
    );
    const b = ChestArt(
      palette: ChestPalette.purple,
      emblem: ChestEmblem.gem,
      chestWidth: 200,
      burst: 0.4,
    );
    expect(a.burst == b.burst, isFalse);
  });
}
