import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/features/home/bandit_reading_slot.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';

/// Bandit tap reaction with cosmetics equipped (Dec 1, 2026) —
/// acceptance coverage for the layered reaction that replaced
/// the Nov 27 Otto deferral (taps with any cosmetic equipped did
/// nothing). Revision round 4: the reaction is per-layer
/// authored animation — each layer renders its OWN per-variant
/// reaction frames (tool/generate_bandit_reaction.py), stepped
/// by the one _reactionStep in LayeredBanditView; there is no
/// group transform and no chair follow transform anywhere in
/// the reaction path:
///
/// * the BanditTapReaction table sums to exactly
///   BanditReadingSlot.tapDuration (1250 ms), its depth column
///   peaks at 0.035 across the two state-4 steps;
/// * a tap plays the reaction for a fully mixed look (incl.
///   shades) and for looks where ONLY bandit / chair / book /
///   shades is non-default — at each step every layer's frame
///   is that layer's equipped variant's asset for that step
///   (asserted at an early step AND at the peak, V-R4-3);
/// * a mid-reaction re-tap does not restart the reaction — it
///   ends 1250 ms after the FIRST tap;
/// * after 1250 ms the slot is back to the plain layered view
///   (shipped stills, no reaction frames, no eye patch);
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

  void expectNoTransforms(WidgetTester tester) {
    expect(
      find.descendant(
        of: find.byType(LayeredBanditView),
        matching: find.byType(Transform),
      ),
      findsNothing,
      reason: 'no Transform may exist in the layered view',
    );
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

  tearDown(() {
    debugBanditSlotMotionOverride = null;
    debugLayeredBanditMotionOverride = null;
  });

  group('BanditTapReaction timeline', () {
    test('durations sum to exactly 1250 ms == tapDuration', () {
      expect(BanditTapReaction.totalMs, 1250);
      expect(
        BanditTapReaction.totalMs,
        BanditReadingSlot.tapDuration.inMilliseconds,
      );
    });

    test('shape: 10 steps, state-0 ends, depth peak 0.035', () {
      final steps = BanditTapReaction.steps;
      expect(steps, hasLength(10));
      expect(steps.first.eyeState, 0);
      expect(steps.first.depth, 0.0);
      expect(steps.last.eyeState, 0);
      expect(steps.last.depth, 0.0);
      for (final s in steps) {
        expect(s.depth, inInclusiveRange(0.0, 0.035));
      }
      final maxDepth =
          steps.map((s) => s.depth).reduce((a, b) => a > b ? a : b);
      expect(maxDepth, 0.035);
      // The peak depth (step 5, index 4) and the second-deepest
      // step (index 5) are exactly the two state-4 steps — the
      // full blink is held across the deepest warp.
      final state4 = steps.where((s) => s.eyeState == 4).toList();
      expect(state4, hasLength(2));
      expect(steps[4].eyeState, 4);
      expect(steps[4].depth, 0.035);
      expect(steps[5].eyeState, 4);
      expect(steps[5].depth, 0.031);
      // A smaller second settle dip at step 9 (index 8).
      expect(steps[8].depth, 0.012);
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
      expectNoTransforms(tester);
      expect(find.byKey(const ValueKey('layered_reaction_bandit')),
          findsNothing);
      await tapBandit(tester);
      expect(reactionPlaying(tester), isTrue);
      // Early step (step 1, ~160 ms in): the body layer renders
      // its OWN mint frame for step 1 (V-R4-3 step indexing).
      await tester.pump(const Duration(milliseconds: 160));
      expect(
        assetOf(const ValueKey('layered_reaction_bandit'), tester),
        'assets/bandit_store/reaction_bandit_mint_s1.webp',
      );
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsOneWidget);
      // Peak (step 5th entry, index 4; 500 ms in): every layer
      // renders its own equipped variant's s4 frame, the full
      // blink patch is shown, and no Transform exists.
      await tester.pump(const Duration(milliseconds: 340));
      expect(reactionPlaying(tester), isTrue);
      expect(
        assetOf(const ValueKey('layered_reaction_bandit'), tester),
        'assets/bandit_store/reaction_bandit_mint_s4.webp',
      );
      expect(
        assetOf(const ValueKey('layered_reaction_chair'), tester),
        'assets/bandit_store/reaction_chair_crimson_s4.webp',
      );
      expect(
        assetOf(const ValueKey('layered_reaction_book'), tester),
        'assets/bandit_store/reaction_book_gold_s4.webp',
      );
      expect(
        assetOf(const ValueKey('layered_reaction_shades'), tester),
        'assets/bandit_store/reaction_shades_rose_s4.webp',
      );
      expect(find.byKey(const ValueKey('layered_bandit_eyes_4')),
          findsOneWidget);
      expectNoTransforms(tester);
      // After 1250 ms total: back to the plain layered view —
      // no reaction frames and no eye patch at rest.
      await tester.pump(const Duration(milliseconds: 750));
      expect(reactionPlaying(tester), isFalse);
      for (final key in const [
        ValueKey('layered_reaction_bandit'),
        ValueKey('layered_reaction_chair'),
        ValueKey('layered_reaction_book'),
        ValueKey('layered_reaction_shades'),
      ]) {
        expect(find.byKey(key), findsNothing);
      }
      expect(find.byKey(const ValueKey('layered_bandit_eyes_4')),
          findsNothing);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsNothing);
      expectNoTransforms(tester);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('mid-reaction re-tap does not restart the reaction',
        (tester) async {
      await pumpSlot(tester, mixed);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(reactionPlaying(tester), isTrue);
      expect(
        assetOf(const ValueKey('layered_reaction_bandit'), tester),
        'assets/bandit_store/reaction_bandit_mint_s5.webp',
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
        await tester.pump(const Duration(milliseconds: 500));
        // At the peak every layer renders its equipped variant's
        // s4 frame — including the non-default slot's own asset.
        final sel = entry.value;
        expect(
          assetOf(const ValueKey('layered_reaction_bandit'), tester),
          'assets/bandit_store/reaction_bandit_${sel.bandit.assetSuffix}_s4.webp',
        );
        expect(
          assetOf(const ValueKey('layered_reaction_chair'), tester),
          'assets/bandit_store/reaction_chair_${sel.chair.assetSuffix}_s4.webp',
        );
        expect(
          assetOf(const ValueKey('layered_reaction_book'), tester),
          'assets/bandit_store/reaction_book_${sel.book.assetSuffix}_s4.webp',
        );
        if (sel.shades != null) {
          expect(
            assetOf(const ValueKey('layered_reaction_shades'), tester),
            'assets/bandit_store/reaction_shades_${sel.shades!.assetSuffix}_s4.webp',
          );
        }
        await tester.pump(const Duration(milliseconds: 750));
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
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsNothing);
      expectNoTransforms(tester);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });
  });
}
