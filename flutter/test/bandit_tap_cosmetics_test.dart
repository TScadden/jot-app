import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/features/home/bandit_reading_slot.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';

/// Bandit tap reaction with cosmetics equipped (Dec 1, 2026) —
/// acceptance coverage for the layered reaction that replaced
/// the Nov 27 Otto deferral (taps with any cosmetic equipped did
/// nothing):
///
/// * the BanditTapReaction table sums to exactly
///   BanditReadingSlot.tapDuration (1250 ms);
/// * a tap plays the reaction for a fully mixed look (incl.
///   shades) and for looks where ONLY bandit / chair / book /
///   shades is non-default;
/// * during the reaction the chair layer is untransformed while
///   Bandit base + eye patch + book + shades share ONE identical
///   group offset (the peak −28 frame px);
/// * a mid-reaction re-tap does not restart the reaction — it
///   ends 1250 ms after the FIRST tap;
/// * after 1250 ms the slot is back to the plain layered view
///   (group offset 0, no eye patch at rest);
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

  const groupKey = ValueKey('layered_reaction_group');

  double groupOffsetY(WidgetTester tester) => tester
      .widget<Transform>(find.byKey(groupKey))
      .transform
      .getTranslation()
      .y;

  bool reactionPlaying(WidgetTester tester) => tester
      .widget<LayeredBanditView>(find.byType(LayeredBanditView))
      .reactionPlaying;

  /// The peak offset in rendered px: dy −28 of the 992-tall
  /// frame, scaled to the slot's rendered height.
  final peakOffsetY =
      -28 / BanditBandRect.frameHeight * BanditReadingSlot.slotHeight;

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

    test('shape: 10 steps, state-0 ends, one blink peak at dy -28', () {
      final steps = BanditTapReaction.steps;
      expect(steps, hasLength(10));
      expect(steps.first.eyeState, 0);
      expect(steps.first.dy, 0);
      expect(steps.last.eyeState, 0);
      expect(steps.last.dy, 0);
      final minDy = steps.map((s) => s.dy).reduce((a, b) => a < b ? a : b);
      expect(minDy, -28);
      // The full blink (eye state 4) is held across the peak.
      final peak = steps.where((s) => s.dy == -28).single;
      expect(peak.eyeState, 4);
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
      expect(groupOffsetY(tester), 0);
      await tapBandit(tester);
      expect(reactionPlaying(tester), isTrue);
      // Still reacting mid-window, at the hop peak: full blink
      // patch shown and the group at the peak offset.
      await tester.pump(const Duration(milliseconds: 620));
      expect(reactionPlaying(tester), isTrue);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_4')),
          findsOneWidget);
      expect(groupOffsetY(tester),
          moreOrLessEquals(peakOffsetY, epsilon: 0.05));
      // After 1250 ms: back to the plain layered view — offset 0
      // and no eye patch at rest.
      await tester.pump(const Duration(milliseconds: 700));
      expect(reactionPlaying(tester), isFalse);
      expect(groupOffsetY(tester), 0);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_4')),
          findsNothing);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('chair never moves; the group shares one offset at the peak',
        (tester) async {
      await pumpSlot(tester, mixed);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 620));
      expect(groupOffsetY(tester), lessThan(0),
          reason: 'the reaction must be at a nonzero offset here');
      // The chair is NOT inside the moving group…
      expect(
        find.descendant(
          of: find.byKey(groupKey),
          matching: find.byKey(const ValueKey('layered_chair')),
        ),
        findsNothing,
      );
      // …while Bandit base, the eye patch, the book and the
      // shades all live inside the ONE group transform, so they
      // share its single offset by construction.
      for (final key in const [
        ValueKey('layered_bandit_base'),
        ValueKey('layered_bandit_eyes_4'),
        ValueKey('layered_book'),
        ValueKey('layered_shades'),
      ]) {
        expect(
          find.descendant(of: find.byKey(groupKey), matching: find.byKey(key)),
          findsOneWidget,
          reason: '$key must move with the group',
        );
      }
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('mid-reaction re-tap does not restart the reaction',
        (tester) async {
      await pumpSlot(tester, mixed);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(reactionPlaying(tester), isTrue);
      expect(groupOffsetY(tester), lessThan(0));
      // Second tap mid-reaction: ignored on the layered path too.
      await tapBandit(tester);
      // 1250 ms after the FIRST tap the reaction is over; had
      // the re-tap restarted it, it would run until 1850 ms.
      await tester.pump(const Duration(milliseconds: 660));
      expect(reactionPlaying(tester), isFalse);
      expect(groupOffsetY(tester), 0);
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
        await tester.pump(const Duration(milliseconds: 620));
        expect(
          groupOffsetY(tester),
          moreOrLessEquals(peakOffsetY, epsilon: 0.05),
        );
        await tester.pump(const Duration(milliseconds: 700));
        expect(reactionPlaying(tester), isFalse);
        expect(groupOffsetY(tester), 0);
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
      expect(groupOffsetY(tester), 0);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });
  });
}
