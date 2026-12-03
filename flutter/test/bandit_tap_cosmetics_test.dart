import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/features/home/bandit_reading_slot.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';

/// Bandit tap reaction with cosmetics equipped — Variant B
/// (blink + ear flick), founder-approved Dec 2, 2026
/// (SHIP-STAGE). While the reaction plays, the
/// [BanditTapReaction] table steps the BODY layer through the
/// equipped colorway's B-segment frames (30 slots, 42/42/41 ms
/// repeating, exactly 1250 ms); the frames carry the blink, so
/// the eye-band patch is suppressed, and the chair / book /
/// shades layers render their stills while the hands layer
/// renders above the book exactly as at rest. Coverage:
///
/// * the table: 30 steps, durations 42/42/41 repeating summing
///   to exactly BanditReadingSlot.tapDuration; the slot→unique
///   maps pinned to the measured tables (Original AND the
///   shared batch table the other four colorways resolve to);
/// * the stepper walks all 30 slots in order for the Original
///   and for a batch colorway, asserting the body assetName at
///   every slot — including an ascent frame, the peak (slot
///   15), and the descent-only slot 19 (Original unique 17,
///   batch unique 13);
/// * hands layer present above the book in stack order at rest
///   AND during the reaction; eye patch suppressed while
///   reacting, present at rest;
/// * a tap plays the reaction for a fully mixed look (incl.
///   shades) and for looks where ONLY bandit / chair / book /
///   shades is non-default;
/// * a mid-reaction re-tap does not restart the reaction — it
///   ends 1250 ms after the FIRST tap;
/// * after 1250 ms the slot is back to the plain layered view;
/// * reduced motion: no reaction, taps do nothing.
void main() {
  CosmeticsService serviceWith(BanditSelection selection) {
    final service = CosmeticsService(
      purchase: (_, _) async => (statusCode: 200, body: null),
      equip: (_, _) async => (statusCode: 200, body: null),
      pullProfile: () async => null,
      keyGen: () => 'key-0',
    );
    service.adoptCosmetics({
      'owned': [
        selection.bandit.id,
        selection.chair.id,
        selection.book.id,
        if (selection.shades != null) selection.shades!.id,
      ],
      'equipped': {
        'bandit': selection.bandit.id,
        'chair': selection.chair.id,
        'book': selection.book.id,
        'shades': selection.shades?.id,
      },
    });
    return service;
  }

  bool reactionPlaying(WidgetTester tester) => tester
      .widget<LayeredBanditView>(find.byType(LayeredBanditView))
      .reactionPlaying;

  String assetOf(Key key, WidgetTester tester) {
    final image = tester.widget<Image>(find.byKey(key));
    return (image.image as AssetImage).assetName;
  }

  /// The body asset the B table predicts for [slot] of the
  /// colorway [suffix]: the master still for unique 0, the
  /// stored reaction frame otherwise.
  String bodyAssetFor(String suffix, int slot) {
    final unique = BanditTapReaction.uniqueAt(suffix, slot);
    return unique == 0
        ? 'assets/bandit_store/bandit_$suffix.webp'
        : 'assets/bandit_store/reaction_bandit_${suffix}_u'
            '${unique.toString().padLeft(2, '0')}.webp';
  }

  /// Keys of the layered stack's Image children, bottom to top.
  List<String> stackOrder(WidgetTester tester) {
    final stack = tester.widget<Stack>(
      find.descendant(
        of: find.byType(LayeredBanditView),
        matching: find.byType(Stack),
      ),
    );
    return [
      for (final child in stack.children)
        if (child is Image && child.key is ValueKey<String>)
          (child.key! as ValueKey<String>).value,
    ];
  }

  void expectHandsAboveBook(WidgetTester tester) {
    final order = stackOrder(tester);
    final book = order.indexOf('layered_book');
    final hands = order.indexOf('layered_bandit_hands');
    expect(book, greaterThanOrEqualTo(0), reason: 'book in stack: $order');
    expect(hands, greaterThan(book),
        reason: 'hands render above the book: $order');
  }

  void expectNoEyePatch(WidgetTester tester) {
    for (var state = 1; state <= 4; state++) {
      expect(
        find.byKey(ValueKey('layered_bandit_eyes_$state')),
        findsNothing,
        reason: 'eye patch state $state must be suppressed',
      );
    }
  }

  Future<void> pumpSlot(
    WidgetTester tester,
    BanditSelection selection, {
    bool reducedMotion = false,
  }) async {
    debugBanditSlotMotionOverride = true;
    debugLayeredBanditMotionOverride = true;
    final slot = BanditReadingSlot(cosmeticsService: serviceWith(selection));
    await tester.pumpWidget(
      MaterialApp(
        home: reducedMotion
            ? MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: Scaffold(body: slot),
              )
            : Scaffold(body: slot),
      ),
    );
  }

  Future<void> tapBandit(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('bandit_reading_tap_target')));
    await tester.pump();
  }

  /// Advances the fake clock from reaction slot [from] to slot
  /// [to] (the sum of the intervening step durations).
  Future<void> advanceSlots(WidgetTester tester, int from, int to) async {
    var ms = 0;
    for (var i = from; i < to; i++) {
      ms += BanditTapReaction.stepDurationsMs[i];
    }
    await tester.pump(Duration(milliseconds: ms));
  }

  tearDown(() {
    debugBanditSlotMotionOverride = null;
    debugLayeredBanditMotionOverride = null;
  });

  group('BanditTapReaction timeline (Variant B)', () {
    test('30 steps; durations 42/42/41 repeating sum to 1250 ms', () {
      expect(BanditTapReaction.stepCount, 30);
      expect(BanditTapReaction.stepDurationsMs, hasLength(30));
      for (var i = 0; i < 30; i++) {
        expect(
          BanditTapReaction.stepDurationsMs[i],
          [42, 42, 41][i % 3],
          reason: 'step $i duration',
        );
      }
      expect(BanditTapReaction.totalMs, 1250);
      expect(
        BanditTapReaction.totalMs,
        BanditReadingSlot.tapDuration.inMilliseconds,
      );
    });

    test('slot→unique maps pinned to the measured tables', () {
      expect(BanditTapReaction.originalSlotToUnique, [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, //
        10, 11, 12, 13, 14, 15, 14, 13, 16, 17, //
        18, 19, 20, 21, 22, 0, 0, 0, 0, 0,
      ]);
      expect(BanditTapReaction.batchSlotToUnique, [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, //
        10, 11, 12, 13, 13, 13, 13, 13, 13, 13, //
        13, 13, 13, 14, 15, 0, 0, 0, 0, 0,
      ]);
      // The Original resolves to its own table; every other
      // colorway resolves to the shared batch table.
      expect(BanditTapReaction.slotToUniqueFor('original'),
          BanditTapReaction.originalSlotToUnique);
      for (final suffix in ['mint', 'rose', 'sky', 'sunset']) {
        expect(BanditTapReaction.slotToUniqueFor(suffix),
            BanditTapReaction.batchSlotToUnique,
            reason: '$suffix uses the batch table');
      }
      expect(BanditTapReaction.storedFrameCount('original'), 22);
      for (final suffix in ['mint', 'rose', 'sky', 'sunset']) {
        expect(BanditTapReaction.storedFrameCount(suffix), 15,
            reason: '$suffix stores 15 frames');
      }
      // The named slots the widget tests assert below.
      expect(BanditTapReaction.uniqueAt('original', 15), 15);
      expect(BanditTapReaction.uniqueAt('original', 19), 17);
      expect(BanditTapReaction.uniqueAt('mint', 15), 13);
      expect(BanditTapReaction.uniqueAt('mint', 19), 13);
    });
  });

  group('stepper walk', () {
    // A non-default look whose bandit is the ORIGINAL colorway
    // (only the chair is non-default, so the layered path runs
    // with the Original's own table).
    final originalLook = BanditSelection.defaults
        .withItem(CosmeticCatalog.chairCrimson, CosmeticSlot.chair);
    final mintLook = BanditSelection.defaults
        .withItem(CosmeticCatalog.banditMint, CosmeticSlot.bandit);

    for (final (name, look, suffix) in [
      ('original', originalLook, 'original'),
      ('mint (batch table)', mintLook, 'mint'),
    ]) {
      testWidgets('walks all 30 slots in order — $name', (tester) async {
        await pumpSlot(tester, look);
        // At rest: master still body, hands above book.
        expect(
          assetOf(const ValueKey('layered_bandit_base'), tester),
          'assets/bandit_store/bandit_$suffix.webp',
        );
        expect(
          assetOf(const ValueKey('layered_bandit_hands'), tester),
          'assets/bandit_store/bandit_hands_$suffix.webp',
        );
        expectHandsAboveBook(tester);

        await tapBandit(tester);
        expect(reactionPlaying(tester), isTrue);
        // Every slot, in order: the body renders the slot's
        // predicted frame keyed layered_reaction_bandit, the eye
        // patch stays suppressed, and the hands layer stays
        // above the book.
        for (var slot = 0; slot < 30; slot++) {
          if (slot > 0) await advanceSlots(tester, slot - 1, slot);
          expect(
            assetOf(const ValueKey('layered_reaction_bandit'), tester),
            bodyAssetFor(suffix, slot),
            reason: '$name slot $slot',
          );
          expectNoEyePatch(tester);
          expectHandsAboveBook(tester);
          // Chair and book render their stills throughout.
          expect(
            assetOf(const ValueKey('layered_chair'), tester),
            'assets/bandit_store/chair_${look.chair.assetSuffix}.webp',
          );
          expect(
            assetOf(const ValueKey('layered_book'), tester),
            'assets/bandit_store/book_${look.book.assetSuffix}.webp',
          );
        }
        // Named slots, asserted explicitly: an ascent frame
        // (slot 3), the peak (slot 15), and the descent-only
        // slot 19 — Original unique 17, batch unique 13.
        expect(bodyAssetFor(suffix, 3),
            'assets/bandit_store/reaction_bandit_${suffix}_u03.webp');
        expect(
          bodyAssetFor(suffix, 15),
          suffix == 'original'
              ? 'assets/bandit_store/reaction_bandit_original_u15.webp'
              : 'assets/bandit_store/reaction_bandit_mint_u13.webp',
        );
        expect(
          bodyAssetFor(suffix, 19),
          suffix == 'original'
              ? 'assets/bandit_store/reaction_bandit_original_u17.webp'
              : 'assets/bandit_store/reaction_bandit_mint_u13.webp',
        );
        // Run out the clock: back to the rest composite.
        await tester.pump(const Duration(milliseconds: 100));
        expect(reactionPlaying(tester), isFalse);
        expect(find.byKey(const ValueKey('layered_reaction_bandit')),
            findsNothing);
        expect(
          assetOf(const ValueKey('layered_bandit_base'), tester),
          'assets/bandit_store/bandit_$suffix.webp',
        );
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      });
    }

    testWidgets('eye patch present at rest (blink loop)', (tester) async {
      await pumpSlot(tester, mintLook);
      expectNoEyePatch(tester);
      // The blink loop's first blink starts at 2291 ms
      // (BanditTimeline step 1, eye state 1).
      await tester.pump(const Duration(milliseconds: 2300));
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsOneWidget);
      expect(
        assetOf(const ValueKey('layered_bandit_eyes_1'), tester),
        'assets/bandit_store/bandit_eyes_mint_1.webp',
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });
  });

  group('tap reaction with cosmetics equipped', () {
    final mixed = BanditSelection.defaults
        .withItem(CosmeticCatalog.banditMint, CosmeticSlot.bandit)
        .withItem(CosmeticCatalog.chairCrimson, CosmeticSlot.chair)
        .withItem(CosmeticCatalog.bookGold, CosmeticSlot.book)
        .withItem(CosmeticCatalog.shadesRose, CosmeticSlot.shades);

    testWidgets('fully mixed look (incl. shades): reaction plays and rests',
        (tester) async {
      await pumpSlot(tester, mixed);
      expect(reactionPlaying(tester), isFalse);
      expect(find.byKey(const ValueKey('layered_reaction_bandit')),
          findsNothing);
      expect(
        assetOf(const ValueKey('layered_shades'), tester),
        'assets/bandit_store/shades_rose.webp',
      );
      await tapBandit(tester);
      expect(reactionPlaying(tester), isTrue);
      // Ascent (slot 3 at 125 ms): the body renders mint's u03;
      // chair / book / shades stills unchanged; no eye patch.
      await advanceSlots(tester, 0, 3);
      expect(
        assetOf(const ValueKey('layered_reaction_bandit'), tester),
        'assets/bandit_store/reaction_bandit_mint_u03.webp',
      );
      expectNoEyePatch(tester);
      // Peak (slot 15 at 625 ms): the batch plateau unique 13.
      await advanceSlots(tester, 3, 15);
      expect(reactionPlaying(tester), isTrue);
      expect(
        assetOf(const ValueKey('layered_reaction_bandit'), tester),
        'assets/bandit_store/reaction_bandit_mint_u13.webp',
      );
      expect(
        assetOf(const ValueKey('layered_chair'), tester),
        'assets/bandit_store/chair_crimson.webp',
      );
      expect(
        assetOf(const ValueKey('layered_book'), tester),
        'assets/bandit_store/book_gold.webp',
      );
      expect(
        assetOf(const ValueKey('layered_shades'), tester),
        'assets/bandit_store/shades_rose.webp',
      );
      expect(
        assetOf(const ValueKey('layered_bandit_hands'), tester),
        'assets/bandit_store/bandit_hands_mint.webp',
      );
      expectHandsAboveBook(tester);
      expectNoEyePatch(tester);
      // After 1250 ms total: back to the plain layered view.
      await tester.pump(const Duration(milliseconds: 700));
      expect(reactionPlaying(tester), isFalse);
      expect(find.byKey(const ValueKey('layered_reaction_bandit')),
          findsNothing);
      expect(
        assetOf(const ValueKey('layered_bandit_base'), tester),
        'assets/bandit_store/bandit_mint.webp',
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('mid-reaction re-tap does not restart the reaction',
        (tester) async {
      await pumpSlot(tester, mixed);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(reactionPlaying(tester), isTrue);
      // 600 ms in is slot 14 (583–625 ms): batch unique 13.
      expect(
        assetOf(const ValueKey('layered_reaction_bandit'), tester),
        'assets/bandit_store/reaction_bandit_mint_u13.webp',
      );
      // Second tap mid-reaction: ignored on the layered path too.
      await tapBandit(tester);
      // 1250 ms after the FIRST tap the reaction is over; had
      // the re-tap restarted it, it would run until 1850 ms.
      await tester.pump(const Duration(milliseconds: 660));
      expect(reactionPlaying(tester), isFalse);
      expect(find.byKey(const ValueKey('layered_reaction_bandit')),
          findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    // Every slot reacts: the reaction plays when the ONLY
    // non-default piece is the bandit color, the chair, the
    // book, or the shades respectively.
    final singles = <String, BanditSelection>{
      'only bandit non-default': BanditSelection.defaults
          .withItem(CosmeticCatalog.banditRose, CosmeticSlot.bandit),
      'only chair non-default': BanditSelection.defaults
          .withItem(CosmeticCatalog.chairOcean, CosmeticSlot.chair),
      'only book non-default': BanditSelection.defaults
          .withItem(CosmeticCatalog.bookTeal, CosmeticSlot.book),
      'only shades non-default': BanditSelection.defaults
          .withItem(CosmeticCatalog.shadesBlack, CosmeticSlot.shades),
    };
    for (final entry in singles.entries) {
      testWidgets('reaction plays when ${entry.key}', (tester) async {
        await pumpSlot(tester, entry.value);
        await tapBandit(tester);
        expect(reactionPlaying(tester), isTrue);
        // Advance to the peak slot (15).
        await advanceSlots(tester, 0, 15);
        final sel = entry.value;
        expect(
          assetOf(const ValueKey('layered_reaction_bandit'), tester),
          bodyAssetFor(sel.bandit.assetSuffix, 15),
          reason: 'peak body frame for ${sel.bandit.assetSuffix}',
        );
        expectNoEyePatch(tester);
        expectHandsAboveBook(tester);
        await tester.pump(const Duration(milliseconds: 700));
        expect(reactionPlaying(tester), isFalse);
        expect(find.byKey(const ValueKey('layered_reaction_bandit')),
            findsNothing);
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      });
    }

    testWidgets('reduced motion: no reaction, taps do nothing',
        (tester) async {
      await pumpSlot(tester, mixed, reducedMotion: true);
      final layered = tester.widget<LayeredBanditView>(
        find.byType(LayeredBanditView),
      );
      expect(layered.animate, isFalse);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(reactionPlaying(tester), isFalse);
      expect(find.byKey(const ValueKey('layered_reaction_bandit')),
          findsNothing);
      expectNoEyePatch(tester);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });
  });
}
