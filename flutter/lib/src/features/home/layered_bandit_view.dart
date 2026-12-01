import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/theme/animations.dart';

/// Test seam for the layered view's motion gate (the
/// debugBanditSlotMotionOverride precedent in
/// bandit_reading_slot.dart). Widget tests run under FLUTTER_TEST,
/// where motion is hard-off, so a test may set this to true to
/// step the timeline. Reduced motion still wins, and production
/// code never sets it.
@visibleForTesting
bool? debugLayeredBanditMotionOverride;

/// The reading loop's timeline, baked into Dart.
///
/// Source: the art package's timeline.json (assets_final — the
/// only timing authority for the layered build; verified
/// identical to the table decoded from
/// bandit_reading_loop_v9.webp: 33 stored frames; the encoder
/// merged each blink's two lid-1.0 holds into one 83–84 ms
/// frame, which is why this table has 33 steps, not the 37
/// entries of the un-merged frame list). Eye states: 0 = eyes
/// open (the base layer alone), 1–4 = lid 0.25 / 0.55 / 0.85 /
/// 1.0 (the eye-band patch for that state). Durations sum to
/// 13,999 ms ≈ the loop's 14 s. Pinned by
/// gem_store_test.dart (33 steps, exact sum, state sequence).
abstract final class BanditTimeline {
  static const List<({int durationMs, int eyeState})> steps = [
    (durationMs: 2291, eyeState: 0),
    (durationMs: 42, eyeState: 1),
    (durationMs: 42, eyeState: 2),
    (durationMs: 41, eyeState: 3),
    (durationMs: 84, eyeState: 4),
    (durationMs: 41, eyeState: 3),
    (durationMs: 42, eyeState: 2),
    (durationMs: 42, eyeState: 1),
    (durationMs: 2583, eyeState: 0),
    (durationMs: 42, eyeState: 1),
    (durationMs: 41, eyeState: 2),
    (durationMs: 42, eyeState: 3),
    (durationMs: 83, eyeState: 4),
    (durationMs: 42, eyeState: 3),
    (durationMs: 42, eyeState: 2),
    (durationMs: 41, eyeState: 1),
    (durationMs: 4042, eyeState: 0),
    (durationMs: 42, eyeState: 1),
    (durationMs: 41, eyeState: 2),
    (durationMs: 42, eyeState: 3),
    (durationMs: 83, eyeState: 4),
    (durationMs: 42, eyeState: 3),
    (durationMs: 42, eyeState: 2),
    (durationMs: 41, eyeState: 1),
    (durationMs: 2584, eyeState: 0),
    (durationMs: 41, eyeState: 1),
    (durationMs: 42, eyeState: 2),
    (durationMs: 42, eyeState: 3),
    (durationMs: 83, eyeState: 4),
    (durationMs: 42, eyeState: 3),
    (durationMs: 41, eyeState: 2),
    (durationMs: 42, eyeState: 1),
    (durationMs: 1166, eyeState: 0),
  ];

  static int get totalMs =>
      steps.fold(0, (sum, s) => sum + s.durationMs);
}

/// The tap reaction's timeline (Bandit tap cosmetics, Dec 1,
/// 2026): while the Home slot plays the reaction, this table
/// drives the eye-band patch state and the moving group's
/// seated squash (a vertical scale about the seat contact
/// anchor — see [anchorFrameX] / [anchorFrameY]). Bandit never
/// leaves the chair: the scale never exceeds 1.0, so nothing
/// ever stretches or lifts off the seat. Eyes open at rest,
/// lids close as the squash deepens, one full blink (state 4)
/// held across the two deepest steps (peak squash 0.965), then
/// a rebound, a smaller second settle dip, and back to the
/// exact state-0 composite. The squash is deliberately shallow
/// (revision round 2): a deeper squash pulls his silhouette
/// away from the chair back and leaves empty space behind him,
/// so the chair also follows the squash at half depth about
/// the same anchor (see [chairFollowFactor]). Durations sum
/// to exactly 1250 ms == BanditReadingSlot.tapDuration — the
/// slot's timer owns the reaction's start/stop; this table
/// only steps while the slot holds the reaction open. Pinned
/// by bandit_tap_cosmetics_test.dart.
abstract final class BanditTapReaction {
  static const List<({int durationMs, int eyeState, double squash})> steps = [
    (durationMs: 150, eyeState: 0, squash: 1.000),
    (durationMs: 80, eyeState: 1, squash: 0.994),
    (durationMs: 80, eyeState: 2, squash: 0.984),
    (durationMs: 85, eyeState: 3, squash: 0.973),
    (durationMs: 140, eyeState: 4, squash: 0.965),
    (durationMs: 110, eyeState: 4, squash: 0.969),
    (durationMs: 80, eyeState: 3, squash: 0.981),
    (durationMs: 80, eyeState: 2, squash: 0.993),
    (durationMs: 95, eyeState: 1, squash: 0.988),
    (durationMs: 350, eyeState: 0, squash: 1.000),
  ];

  /// The seat contact point in the 832×992 frame: Bandit's
  /// base bottom rests at y 741 on the cushion top at y 742
  /// (measured from the shipped layers). The squash transform
  /// is anchored here, so this point maps to itself at every
  /// step and the seat contact never breaks.
  static const double anchorFrameX = 416.0;
  static const double anchorFrameY = 742.0;

  /// Horizontal compensation for the squash: scaleX =
  /// 1 + (1 − squash) × widenFactor, a widen as the group
  /// squashes down so his sides press outward toward the chair.
  static const double widenFactor = 0.9;

  /// How much of the group's squash the chair follows: the
  /// chair's own anchored scaleY is
  /// 1 − chairFollowFactor × (1 − squash), so at the peak the
  /// chair settles at half the group's depth about the same
  /// seat anchor (its scaleX stays exactly 1.0 and it never
  /// translates), keeping his back registered against the
  /// backrest through the motion. At rest the chair transform
  /// is exactly the identity, like the group's.
  static const double chairFollowFactor = 0.5;

  static int get totalMs =>
      steps.fold(0, (sum, s) => sum + s.durationMs);
}

/// The eye-band rectangle in the 832×992 frame, from the art
/// package's assets_manifest.json (bandRect x 277, y 271, w 278,
/// h 101) — independently confirmed against the v9 loop itself
/// (the union of every blink frame's diff against the base frame:
/// x 277–554, y 271–371). The eye patches are opaque rectangles
/// at this rect (the band is fully opaque in the source art).
abstract final class BanditBandRect {
  static const double frameWidth = 832;
  static const double frameHeight = 992;
  static const double left = 277;
  static const double top = 271;
  static const double width = 278;
  static const double height = 101;
}

/// Layered Bandit (Gem Store, Nov 27, 2026): ONE widget serving
/// Home and the store for ANY selection mix. The frame stack is
/// chair → Bandit base → eye-band patch for the current blink
/// state → book → shades (when selected), all full-frame
/// 832×992 layers except the eye patches, which are positioned
/// over [BanditBandRect]. A single timeline stepper drives the
/// 33-step blink loop ([BanditTimeline]) so every layer stays in
/// lockstep for every combination — there are no per-combo
/// assets.
///
/// Motion off (reduced motion, widget tests, or [animate] false)
/// renders the state-0 still composite. The head never moves in
/// the reading loop (blink only — the v9 audit), so the shades
/// layer is a static overlay and blinks happen under the lenses.
///
/// Tap reaction (Dec 1, 2026): the Home slot may opt in via
/// [LayeredBanditView.reactionPlaying] — while it plays, the
/// [BanditTapReaction] timeline drives the eye patches and one
/// shallow seated anchored squash-and-stretch of the Bandit +
/// eyes + book + shades group (a vertical scale about the seat
/// contact point, with a compensating widen; Bandit never
/// leaves the chair); the chair follows the squash at half
/// depth about the same anchor, never translating, so his back
/// stays registered against the backrest. Both transforms are
/// exactly the identity at rest. Store previews never opt in.
class LayeredBanditView extends StatefulWidget {
  final BanditSelection selection;

  /// Whether the timeline should run (the caller still loses to
  /// reduced motion / the test environment — see the motion gate
  /// in bandit_reading_slot.dart, whose discipline this mirrors).
  final bool animate;

  /// Semantics label for the composite (Juno §10 #49 on the hero
  /// / Home). Null falls back to the §10 hero label for
  /// [selection]; card previews pass [excludeSemantics] instead
  /// and label the card itself.
  final String? semanticLabel;
  final bool excludeSemantics;

  /// Opt-in tap reaction (the Home slot only — Gem Store hero /
  /// card / detail previews leave this false and are unaffected).
  /// While true, the [BanditTapReaction] timeline supersedes the
  /// blink loop: the eye-band patch follows the reaction step and
  /// Bandit base + eye patch + book + shades squash together as
  /// ONE group, anchored at the seat contact point so Bandit
  /// stays seated (the chair follows at half depth about the
  /// same anchor and never translates). The caller owns
  /// the duration — the Home slot passes its tap-playing state,
  /// driven by BanditReadingSlot.tapDuration. When this goes
  /// false the reaction state clears and the blink loop resumes.
  final bool reactionPlaying;

  const LayeredBanditView({
    super.key,
    required this.selection,
    this.animate = true,
    this.semanticLabel,
    this.excludeSemantics = false,
    this.reactionPlaying = false,
  });

  static const double frameAspect = 832 / 992;

  static String chairAsset(CosmeticItem chair) =>
      'assets/bandit_store/chair_${chair.assetSuffix}.webp';
  static String banditAsset(CosmeticItem bandit) =>
      'assets/bandit_store/bandit_${bandit.assetSuffix}.webp';
  static String eyesAsset(CosmeticItem bandit, int state) =>
      'assets/bandit_store/bandit_eyes_${bandit.assetSuffix}_$state.webp';
  static String bookAsset(CosmeticItem book) =>
      'assets/bandit_store/book_${book.assetSuffix}.webp';
  static String shadesAsset(CosmeticItem shades) =>
      'assets/bandit_store/shades_${shades.assetSuffix}.webp';

  @override
  State<LayeredBanditView> createState() => _LayeredBanditViewState();
}

class _LayeredBanditViewState extends State<LayeredBanditView> {
  int _step = 0;
  Timer? _timer;

  /// Current [BanditTapReaction] step while the tap reaction
  /// plays; −1 when not reacting.
  int _reactionStep = -1;
  Timer? _reactionTimer;

  bool get _motionOn {
    if (!widget.animate) return false;
    final override = debugLayeredBanditMotionOverride;
    if (override != null) return override && !animationsDisabled(context);
    if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
    return !animationsDisabled(context);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTimer();
  }

  @override
  void didUpdateWidget(LayeredBanditView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A selection change swaps layers in place; the timeline
    // keeps its step so a try-on never restarts the blink loop.
    _syncTimer();
  }

  void _syncTimer() {
    // The tap reaction supersedes the blink loop while it plays
    // (motion gating mirrors the blink's: reduced motion wins,
    // so a reaction requested with motion off never steps and
    // the state-0 still composite renders).
    if (widget.reactionPlaying && _motionOn) {
      _timer?.cancel();
      _timer = null;
      if (_reactionStep < 0) {
        _reactionStep = 0;
        _scheduleReactionTimer();
      }
      return;
    }
    // Not reacting: clear any reaction state and run the blink
    // loop as before. The blink loop restarts from step 0 after
    // a reaction — its first and last frames are the same
    // state-0 composite, so the hand-off has no visible seam.
    _reactionTimer?.cancel();
    _reactionTimer = null;
    if (_reactionStep >= 0) {
      _reactionStep = -1;
      _step = 0;
    }
    if (_motionOn) {
      _timer ??= Timer(
        Duration(milliseconds: BanditTimeline.steps[_step].durationMs),
        _advance,
      );
    } else {
      _timer?.cancel();
      _timer = null;
      if (_step != 0) setState(() => _step = 0);
    }
  }

  void _scheduleReactionTimer() {
    _reactionTimer?.cancel();
    _reactionTimer = Timer(
      Duration(
        milliseconds: BanditTapReaction.steps[_reactionStep].durationMs,
      ),
      _advanceReaction,
    );
  }

  void _advanceReaction() {
    _reactionTimer = null;
    if (!mounted) return;
    final next = _reactionStep + 1;
    if (next >= BanditTapReaction.steps.length) {
      // The table is exhausted; the final step IS the state-0
      // composite, so hold it until the owner (the slot's
      // tapDuration timer) clears reactionPlaying.
      return;
    }
    setState(() => _reactionStep = next);
    if (widget.reactionPlaying && _motionOn) _scheduleReactionTimer();
  }

  void _advance() {
    _timer = null;
    if (!mounted) return;
    setState(() => _step = (_step + 1) % BanditTimeline.steps.length);
    _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _reactionTimer?.cancel();
    super.dispose();
  }

  Widget _layer(String asset, Key key) => Image.asset(
    asset,
    key: key,
    fit: BoxFit.fill,
    semanticLabel: kCoachName,
    errorBuilder: (_, _, _) => const SizedBox.expand(),
  );

  @override
  Widget build(BuildContext context) {
    final selection = widget.selection;
    final reacting = _reactionStep >= 0;
    final eyeState = reacting
        ? BanditTapReaction.steps[_reactionStep].eyeState
        : BanditTimeline.steps[_step].eyeState;
    final squash = reacting
        ? BanditTapReaction.steps[_reactionStep].squash
        : 1.0;
    final scaleX = 1 + (1 - squash) * BanditTapReaction.widenFactor;
    // The chair settles at half the group's depth: exactly 1.0
    // (identity) whenever the group is not squashing.
    final chairSquash =
        1 - BanditTapReaction.chairFollowFactor * (1 - squash);
    final stack = AspectRatio(
      aspectRatio: LayeredBanditView.frameAspect,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          // The seat contact anchor in rendered px (frame point
          // (416, 742) — see BanditTapReaction.anchorFrameX/Y).
          final anchorX =
              BanditTapReaction.anchorFrameX / BanditBandRect.frameWidth * w;
          final anchorY =
              BanditTapReaction.anchorFrameY / BanditBandRect.frameHeight * h;
          return Stack(
            fit: StackFit.expand,
            children: [
              // The chair layer sits OUTSIDE the group transform
              // under its OWN anchored follow transform: it
              // settles at half the group's squash depth about
              // the same seat contact point (scaleX exactly 1.0,
              // no translation — its anchor maps to itself too),
              // so the backrest stays registered against his back
              // as he squashes instead of leaving empty space
              // behind him. At rest (squash 1.0) this transform is
              // exactly the identity.
              Transform(
                key: const ValueKey('layered_chair_squash'),
                transform: Matrix4.identity()
                  ..translateByDouble(anchorX, anchorY, 0, 1)
                  ..scaleByDouble(1.0, chairSquash, 1, 1)
                  ..translateByDouble(-anchorX, -anchorY, 0, 1),
                child: _layer(
                  LayeredBanditView.chairAsset(selection.chair),
                  const ValueKey('layered_chair'),
                ),
              ),
              // Bandit base + eye patch + book + shades squash as
              // ONE group during the tap reaction: a vertical
              // scale (with a compensating widen) anchored at the
              // seat contact point, so the anchor maps to itself
              // and Bandit stays seated — he never leaves the
              // chair. At rest (squash 1.0) the transform is
              // exactly the identity, so the resting composite is
              // exactly the layered composite as before. No
              // rotation, no per-layer drift — the layers stay in
              // lockstep.
              Transform(
                key: const ValueKey('layered_reaction_group'),
                transform: Matrix4.identity()
                  ..translateByDouble(anchorX, anchorY, 0, 1)
                  ..scaleByDouble(scaleX, squash, 1, 1)
                  ..translateByDouble(-anchorX, -anchorY, 0, 1),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _layer(
                      LayeredBanditView.banditAsset(selection.bandit),
                      const ValueKey('layered_bandit_base'),
                    ),
                    if (eyeState > 0)
                      Positioned(
                        left:
                            BanditBandRect.left / BanditBandRect.frameWidth * w,
                        top:
                            BanditBandRect.top / BanditBandRect.frameHeight * h,
                        width:
                            BanditBandRect.width / BanditBandRect.frameWidth * w,
                        height: BanditBandRect.height /
                            BanditBandRect.frameHeight *
                            h,
                        child: _layer(
                          LayeredBanditView.eyesAsset(
                            selection.bandit,
                            eyeState,
                          ),
                          ValueKey('layered_bandit_eyes_$eyeState'),
                        ),
                      ),
                    _layer(
                      LayeredBanditView.bookAsset(selection.book),
                      const ValueKey('layered_book'),
                    ),
                    if (selection.shades != null)
                      _layer(
                        LayeredBanditView.shadesAsset(selection.shades!),
                        const ValueKey('layered_shades'),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
    if (widget.excludeSemantics) return ExcludeSemantics(child: stack);
    return Semantics(
      label: widget.semanticLabel ?? StoreCopy.heroLabel(selection),
      child: stack,
    );
  }
}
