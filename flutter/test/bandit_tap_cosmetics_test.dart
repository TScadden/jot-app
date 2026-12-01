import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/features/home/bandit_reading_slot.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';

/// Bandit tap reaction with cosmetics equipped (Dec 1, 2026) —
/// acceptance coverage for the layered reaction that replaced
/// the Nov 27 Otto deferral (taps with any cosmetic equipped did
/// nothing). Revision round: the v1 rigid upward hop was
/// rejected by the founder ("He quite literally detaches from
/// the chair") and replaced with a SEATED anchored
/// squash-and-stretch — Bandit never leaves the chair:
///
/// * the BanditTapReaction table sums to exactly
///   BanditReadingSlot.tapDuration (1250 ms);
/// * a tap plays the reaction for a fully mixed look (incl.
///   shades) and for looks where ONLY bandit / chair / book /
///   shades is non-default;
/// * during the reaction the chair layer is outside the group
///   under its own anchored follow transform (scaleX exactly
///   1.0, scaleY at half the group's depth, its seat anchor
///   mapping to itself — it never translates), while Bandit
///   base + eye patch + book + shades share ONE anchored
///   squash: scaleY in [0.965, 1.0] at every step (never > 1.0
///   — nothing stretches or lifts), the seat contact anchor
///   (frame (416, 742)) maps to itself under the group matrix,
///   so the seat contact never breaks, and the group's retreat
///   relative to the chair at backrest height stays bounded;
/// * a mid-reaction re-tap does not restart the reaction — it
///   ends 1250 ms after the FIRST tap;
/// * after 1250 ms the slot is back to the plain layered view
///   (scaleY 1.0, zero translation, no eye patch at rest);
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
  const chairKey = ValueKey('layered_chair_squash');

  Matrix4 groupMatrix(WidgetTester tester) =>
      tester.widget<Transform>(find.byKey(groupKey)).transform;

  Matrix4 chairMatrix(WidgetTester tester) =>
      tester.widget<Transform>(find.byKey(chairKey)).transform;

  /// The group's vertical scale (matrix storage[5]).
  double groupScaleY(WidgetTester tester) =>
      groupMatrix(tester).storage[5];

  bool reactionPlaying(WidgetTester tester) => tester
      .widget<LayeredBanditView>(find.byType(LayeredBanditView))
      .reactionPlaying;

  /// The seat contact anchor in rendered px: the frame point
  /// (416, 742) scaled to the slot's rendered size.
  final anchorXpx = BanditTapReaction.anchorFrameX /
      BanditBandRect.frameWidth *
      BanditReadingSlot.slotWidth;
  final anchorYpx = BanditTapReaction.anchorFrameY /
      BanditBandRect.frameHeight *
      BanditReadingSlot.slotHeight;

  /// Seat-contact assertion: under the group matrix the anchor
  /// point maps to itself — scaleY * anchorY + ty == anchorY and
  /// scaleX * anchorX + tx == anchorX — i.e. the seat contact
  /// point does not move, however deep the squash.
  void expectSeatAnchorHolds(WidgetTester tester) {
    final m = groupMatrix(tester);
    expect(
      m.storage[5] * anchorYpx + m.storage[13],
      moreOrLessEquals(anchorYpx, epsilon: 0.05),
      reason: 'the seat anchor must map to itself vertically',
    );
    expect(
      m.storage[0] * anchorXpx + m.storage[12],
      moreOrLessEquals(anchorXpx, epsilon: 0.05),
      reason: 'the seat anchor must map to itself horizontally',
    );
  }

  /// Chair-anchor assertion: the same invariance pattern as the
  /// group's seat anchor, applied to the chair's own follow
  /// matrix — its seat anchor maps to itself under the chair
  /// matrix at every step.
  void expectChairAnchorHolds(WidgetTester tester) {
    final m = chairMatrix(tester);
    expect(
      m.storage[5] * anchorYpx + m.storage[13],
      moreOrLessEquals(anchorYpx, epsilon: 0.05),
      reason: 'the chair seat anchor must map to itself vertically',
    );
    expect(
      m.storage[0] * anchorXpx + m.storage[12],
      moreOrLessEquals(anchorXpx, epsilon: 0.05),
      reason: 'the chair seat anchor must map to itself horizontally',
    );
  }

  /// Exact identity assertion for the chair transform at rest.
  void expectChairIdentity(WidgetTester tester) {
    final m = chairMatrix(tester);
    expect(m.storage[0], 1.0);
    expect(m.storage[5], 1.0);
    expect(m.storage[10], 1.0);
    expect(m.storage[15], 1.0);
    expect(m.storage[12], 0);
    expect(m.storage[13], 0);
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

    test('shape: 10 steps, state-0 ends, seated squash peak 0.965', () {
      final steps = BanditTapReaction.steps;
      expect(steps, hasLength(10));
      expect(steps.first.eyeState, 0);
      expect(steps.first.squash, 1.0);
      expect(steps.last.eyeState, 0);
      expect(steps.last.squash, 1.0);
      // Nothing ever stretches or lifts off the seat: every
      // step's squash stays in [0.965, 1.0].
      for (final s in steps) {
        expect(s.squash, inInclusiveRange(0.965, 1.0));
      }
      final minSquash =
          steps.map((s) => s.squash).reduce((a, b) => a < b ? a : b);
      expect(minSquash, 0.965);
      // The peak squash (step 5) and the second-deepest step
      // (step 6) are exactly the two state-4 steps — the full
      // blink is held across the deepest squash.
      final state4 = steps.where((s) => s.eyeState == 4).toList();
      expect(state4, hasLength(2));
      expect(steps[4].eyeState, 4);
      expect(steps[4].squash, 0.965);
      expect(steps[5].eyeState, 4);
      expect(steps[5].squash, 0.969);
      expect(state4.map((s) => s.squash), contains(0.965));
      // A smaller second settle dip at step 9.
      expect(steps[8].squash, 0.988);
      // Round 2 constants: the widen and the chair's half-depth
      // follow are pinned with the table.
      expect(BanditTapReaction.widenFactor, 0.9);
      expect(BanditTapReaction.chairFollowFactor, 0.5);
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
      expect(groupScaleY(tester), 1.0);
      expect(groupMatrix(tester).storage[13], 0);
      await tapBandit(tester);
      expect(reactionPlaying(tester), isTrue);
      // Still reacting mid-window, at the squash peak (step 5,
      // 500 ms in): full blink patch shown, group squashed to
      // 0.965 about the seat anchor — the anchor holds while the
      // group origin shifts DOWN (the anchored-squash signature,
      // opposite of the v1 hop's upward lift).
      await tester.pump(const Duration(milliseconds: 500));
      expect(reactionPlaying(tester), isTrue);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_4')),
          findsOneWidget);
      expect(groupScaleY(tester), moreOrLessEquals(0.965, epsilon: 0.001));
      // Group scaleX at the peak: 1 + 0.035 × 0.9 = 1.0315.
      expect(
        groupMatrix(tester).storage[0],
        moreOrLessEquals(1.0315, epsilon: 0.001),
      );
      expectSeatAnchorHolds(tester);
      expect(groupMatrix(tester).storage[13], greaterThan(0));
      // After 1250 ms total: back to the plain layered view —
      // identity transform and no eye patch at rest.
      await tester.pump(const Duration(milliseconds: 750));
      expect(reactionPlaying(tester), isFalse);
      expect(groupScaleY(tester), 1.0);
      expect(groupMatrix(tester).storage[13], 0);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_4')),
          findsNothing);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('chair follows outside group; group squashes at peak',
        (tester) async {
      await pumpSlot(tester, mixed);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(groupScaleY(tester), moreOrLessEquals(0.965, epsilon: 0.001),
          reason: 'the reaction must be at the squash peak here');
      expectSeatAnchorHolds(tester);
      // The chair is NOT inside the squashing group…
      expect(
        find.descendant(
          of: find.byKey(groupKey),
          matching: find.byKey(const ValueKey('layered_chair')),
        ),
        findsNothing,
      );
      // …while Bandit base, the eye patch, the book and the
      // shades all live inside the ONE group transform, so they
      // share its single anchored squash by construction.
      for (final key in const [
        ValueKey('layered_bandit_base'),
        ValueKey('layered_bandit_eyes_4'),
        ValueKey('layered_book'),
        ValueKey('layered_shades'),
      ]) {
        expect(
          find.descendant(of: find.byKey(groupKey), matching: find.byKey(key)),
          findsOneWidget,
          reason: '$key must squash with the group',
        );
      }
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('back registration: chair follows at half depth at peak',
        (tester) async {
      await pumpSlot(tester, mixed);
      // At rest the chair transform is exactly the identity.
      expectChairIdentity(tester);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(groupScaleY(tester), moreOrLessEquals(0.965, epsilon: 0.001),
          reason: 'the reaction must be at the squash peak here');
      final group = groupMatrix(tester);
      final chair = chairMatrix(tester);
      // (i) Chair scaleY at the peak: 1 − 0.5 × (1 − 0.965).
      expect(chair.storage[5], moreOrLessEquals(0.9825, epsilon: 0.001));
      // (ii) The chair never widens: scaleX exactly 1.0.
      expect(chair.storage[0], 1.0);
      // (iii) The chair's seat anchor maps to itself under the
      // chair matrix.
      expectChairAnchorHolds(tester);
      // (iv) The chair layer is NOT a descendant of the group
      // transform, and the group layers are NOT descendants of
      // the chair transform.
      expect(
        find.descendant(
          of: find.byKey(groupKey),
          matching: find.byKey(chairKey),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(groupKey),
          matching: find.byKey(const ValueKey('layered_chair')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(chairKey),
          matching: find.byKey(groupKey),
        ),
        findsNothing,
      );
      for (final key in const [
        ValueKey('layered_bandit_base'),
        ValueKey('layered_bandit_eyes_4'),
        ValueKey('layered_book'),
        ValueKey('layered_shades'),
      ]) {
        expect(
          find.descendant(of: find.byKey(chairKey), matching: find.byKey(key)),
          findsNothing,
          reason: '$key must not sit under the chair transform',
        );
      }
      // The chair layer DOES live under its own follow transform.
      expect(
        find.descendant(
          of: find.byKey(chairKey),
          matching: find.byKey(const ValueKey('layered_chair')),
        ),
        findsOneWidget,
      );
      // (v) Relative-retreat bound in frame px at backrest
      // height (frame y 450): the group's retreat past the
      // chair's is at most 6.5 frame px (by construction
      // 0.5 × 0.035 × 292 ≈ 5.1). Both matrices live in the same
      // rendered space, so the rendered scale cancels and the
      // frame-px factor applies directly to the storages.
      final retreatPx =
          ((1 - group.storage[5]) - (1 - chair.storage[5])) *
              (BanditTapReaction.anchorFrameY - 450);
      expect(retreatPx, lessThanOrEqualTo(6.5));
      // After the reaction the chair transform is exactly the
      // identity again.
      await tester.pump(const Duration(milliseconds: 750));
      expect(reactionPlaying(tester), isFalse);
      expectChairIdentity(tester);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('mid-reaction re-tap does not restart the reaction',
        (tester) async {
      await pumpSlot(tester, mixed);
      await tapBandit(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(reactionPlaying(tester), isTrue);
      expect(groupScaleY(tester), lessThan(1.0));
      // Second tap mid-reaction: ignored on the layered path too.
      await tapBandit(tester);
      // 1250 ms after the FIRST tap the reaction is over; had
      // the re-tap restarted it, it would run until 1850 ms.
      await tester.pump(const Duration(milliseconds: 660));
      expect(reactionPlaying(tester), isFalse);
      expect(groupScaleY(tester), 1.0);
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
        expect(
          groupScaleY(tester),
          moreOrLessEquals(0.965, epsilon: 0.001),
        );
        await tester.pump(const Duration(milliseconds: 750));
        expect(reactionPlaying(tester), isFalse);
        expect(groupScaleY(tester), 1.0);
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
      expect(groupScaleY(tester), 1.0);
      expect(groupMatrix(tester).storage[13], 0);
      expect(groupMatrix(tester).storage[12], 0);
      expect(find.byKey(const ValueKey('layered_bandit_eyes_1')),
          findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });
  });
}
