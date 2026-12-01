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
/// 2026; revision round 4): while the Home slot plays the
/// reaction, this table drives the eye-band patch state and
/// indexes each layer's own per-variant reaction frames
/// (generated offline from the shipped stills by
/// tool/generate_bandit_reaction.py — see DESIGN-R4). The
/// [depth] column is a normalized warp-depth parameter
/// (depth = 1 − the rounds 1–3 squash values): step depth
/// scales each layer's authored vertical warp field. There
/// are NO transforms in the reaction path: the body settles
/// inside a torso/belly band below the head (head, seat rows
/// and the chair backrest sit in zero-displacement zones),
/// the chair dimples in its cushion, the book is warped by
/// the body's exact field, and the shades sit in the head's
/// zero-field zone. Steps 0 and 9 have depth 0 and render the
/// shipped stills themselves. Eyes open at rest, one full
/// blink (state 4) held across the two deepest steps, then a
/// rebound, a smaller second settle dip, and back to the
/// exact state-0 composite. Durations sum to exactly 1250 ms
/// == BanditReadingSlot.tapDuration — the slot's timer owns
/// the reaction's start/stop; this table only steps while
/// the slot holds the reaction open. Pinned by
/// bandit_tap_cosmetics_test.dart and
/// bandit_reaction_assets_test.dart.
abstract final class BanditTapReaction {
  static const List<({int durationMs, int eyeState, double depth})> steps = [
    (durationMs: 150, eyeState: 0, depth: 0.000),
    (durationMs: 80, eyeState: 1, depth: 0.006),
    (durationMs: 80, eyeState: 2, depth: 0.016),
    (durationMs: 85, eyeState: 3, depth: 0.027),
    (durationMs: 140, eyeState: 4, depth: 0.035),
    (durationMs: 110, eyeState: 4, depth: 0.031),
    (durationMs: 80, eyeState: 3, depth: 0.019),
    (durationMs: 80, eyeState: 2, depth: 0.007),
    (durationMs: 95, eyeState: 1, depth: 0.012),
    (durationMs: 350, eyeState: 0, depth: 0.000),
  ];

  static int get totalMs =>
      steps.fold(0, (sum, s) => sum + s.durationMs);
}

/// Storage rects (frame coordinates, 832×992) of the per-layer
/// reaction frames, mirroring [BanditBandRect]'s role for the
/// eye band. Body and chair frames are full-width bands whose
/// edges lie in zero-displacement rows; book and shades frames
/// are bounding-box crops whose edges lie in zero-alpha rows.
abstract final class BanditReactionRects {
  static const Rect banditBand = Rect.fromLTWH(0, 456, 832, 300);
  static const Rect chairBand = Rect.fromLTWH(0, 736, 832, 88);
  static const Rect bookCrop = Rect.fromLTWH(256, 480, 320, 216);
  static const Rect shadesCrop = Rect.fromLTWH(176, 264, 480, 140);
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
/// Tap reaction (Dec 1, 2026, revision round 4): the Home
/// slot may opt in via [LayeredBanditView.reactionPlaying] —
/// while it plays, the [BanditTapReaction] timeline steps each
/// layer's own per-variant reaction frames (chair, body, book
/// and shades are separate assets on the one shared stepper;
/// there is no group transform and no chair follow transform).
/// The eye patches remain a runtime layer, stepped by the
/// same table. At rest the shipped stills render exactly as
/// before. Store previews never opt in.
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
  /// each layer renders its own per-variant reaction frame for
  /// that step, all indexed by the one reaction stepper. The
  /// caller owns the duration — the Home slot passes its
  /// tap-playing state, driven by BanditReadingSlot.tapDuration.
  /// When this goes false the reaction state clears and the
  /// blink loop resumes.
  final bool reactionPlaying;

  /// Opt-in precache of the equipped selection's reaction frames
  /// (the Home slot passes true; Gem Store surfaces never do, so
  /// store cards pay nothing). When set, the view precaches the
  /// equipped selection's layers × steps 1–8 on first build and
  /// on selection change, so step 1 never waits on a decode.
  final bool precacheReaction;

  const LayeredBanditView({
    super.key,
    required this.selection,
    this.animate = true,
    this.semanticLabel,
    this.excludeSemantics = false,
    this.reactionPlaying = false,
    this.precacheReaction = false,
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
  static String chairReactionAsset(CosmeticItem chair, int step) =>
      'assets/bandit_store/reaction_chair_${chair.assetSuffix}_s$step.webp';
  static String banditReactionAsset(CosmeticItem bandit, int step) =>
      'assets/bandit_store/reaction_bandit_${bandit.assetSuffix}_s$step.webp';
  static String bookReactionAsset(CosmeticItem book, int step) =>
      'assets/bandit_store/reaction_book_${book.assetSuffix}_s$step.webp';
  static String shadesReactionAsset(CosmeticItem shades, int step) =>
      'assets/bandit_store/reaction_shades_${shades.assetSuffix}_s$step.webp';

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

  String? _precachedReactionKey;

  void _maybePrecacheReaction() {
    if (!widget.precacheReaction) return;
    final s = widget.selection;
    final key = '${s.bandit.assetSuffix}|${s.chair.assetSuffix}|'
        '${s.book.assetSuffix}|${s.shades?.assetSuffix}';
    if (_precachedReactionKey == key) return;
    _precachedReactionKey = key;
    for (var step = 1; step <= 8; step++) {
      final assets = <String>[
        LayeredBanditView.chairReactionAsset(s.chair, step),
        LayeredBanditView.banditReactionAsset(s.bandit, step),
        LayeredBanditView.bookReactionAsset(s.book, step),
        if (s.shades != null)
          LayeredBanditView.shadesReactionAsset(s.shades!, step),
      ];
      for (final asset in assets) {
        precacheImage(AssetImage(asset), context).catchError((_) {});
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybePrecacheReaction();
    _syncTimer();
  }

  @override
  void didUpdateWidget(LayeredBanditView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A selection change swaps layers in place; the timeline
    // keeps its step so a try-on never restarts the blink loop.
    _maybePrecacheReaction();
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
    // Reaction frames exist for steps 1–8 only; steps 0 and 9
    // (depth 0) render the shipped stills themselves.
    final frameStep =
        (reacting && _reactionStep >= 1 && _reactionStep <= 8)
            ? _reactionStep
            : null;
    final stack = AspectRatio(
      aspectRatio: LayeredBanditView.frameAspect,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          double fx(double x) => x / BanditBandRect.frameWidth * w;
          double fy(double y) => y / BanditBandRect.frameHeight * h;

          // The still, clipped to the frame rect [r] only: an
          // inner stack the size of [r] holding the full-frame
          // still offset by −r.topLeft (the stack clips it).
          Widget stillPieceInner(String asset, Rect r) => Stack(
                children: [
                  Positioned(
                    left: -fx(r.left),
                    top: -fy(r.top),
                    width: w,
                    height: h,
                    child: Image.asset(
                      asset,
                      fit: BoxFit.fill,
                      semanticLabel: kCoachName,
                      errorBuilder: (_, _, _) => const SizedBox.expand(),
                    ),
                  ),
                ],
              );
          Widget stillPiece(String asset, Rect r) => Positioned(
                left: fx(r.left),
                top: fy(r.top),
                width: fx(r.width),
                height: fy(r.height),
                child: stillPieceInner(asset, r),
              );
          // A reaction frame inside its storage rect; a failed
          // frame degrades that layer to its still form for the
          // step (stillness, never a hole).
          Widget framePiece(
            String frameAsset,
            String stillAsset,
            Rect r,
            Key key,
          ) =>
              Positioned(
                left: fx(r.left),
                top: fy(r.top),
                width: fx(r.width),
                height: fy(r.height),
                child: Image.asset(
                  frameAsset,
                  key: key,
                  fit: BoxFit.fill,
                  semanticLabel: kCoachName,
                  errorBuilder: (_, _, _) => stillPieceInner(stillAsset, r),
                ),
              );
          // A band layer while reacting: the still clipped to
          // OUTSIDE its band + the warped band frame inside it,
          // so pixels the warp vacates show nothing underneath.
          Widget bandLayer({
            required String stillAsset,
            required String frameAsset,
            required Rect band,
            required Key layerKey,
            required Key frameKey,
          }) =>
              Stack(
                key: layerKey,
                fit: StackFit.expand,
                children: [
                  stillPiece(
                    stillAsset,
                    Rect.fromLTWH(0, 0, BanditBandRect.frameWidth, band.top),
                  ),
                  stillPiece(
                    stillAsset,
                    Rect.fromLTWH(
                      0,
                      band.bottom,
                      BanditBandRect.frameWidth,
                      BanditBandRect.frameHeight - band.bottom,
                    ),
                  ),
                  framePiece(frameAsset, stillAsset, band, frameKey),
                ],
              );
          Widget cropLayer({
            required String frameAsset,
            required String stillAsset,
            required Rect crop,
            required Key layerKey,
            required Key frameKey,
          }) =>
              Stack(
                key: layerKey,
                fit: StackFit.expand,
                children: [
                  framePiece(frameAsset, stillAsset, crop, frameKey),
                ],
              );

          final step = frameStep;
          return Stack(
            fit: StackFit.expand,
            children: [
              // Chair: at rest the shipped still; while reacting
              // its own band frame (cushion dimple only — the
              // backrest rows are the still, bit-identical).
              if (step == null)
                _layer(
                  LayeredBanditView.chairAsset(selection.chair),
                  const ValueKey('layered_chair'),
                )
              else
                bandLayer(
                  stillAsset: LayeredBanditView.chairAsset(selection.chair),
                  frameAsset: LayeredBanditView.chairReactionAsset(
                    selection.chair,
                    step,
                  ),
                  band: BanditReactionRects.chairBand,
                  layerKey: const ValueKey('layered_chair'),
                  frameKey: const ValueKey('layered_reaction_chair'),
                ),
              // Bandit base: at rest the shipped still; while
              // reacting its own torso-band frame over the still
              // clipped outside the band (head and seat rows are
              // the still itself, in the field's zero zones).
              if (step == null)
                _layer(
                  LayeredBanditView.banditAsset(selection.bandit),
                  const ValueKey('layered_bandit_base'),
                )
              else
                bandLayer(
                  stillAsset:
                      LayeredBanditView.banditAsset(selection.bandit),
                  frameAsset: LayeredBanditView.banditReactionAsset(
                    selection.bandit,
                    step,
                  ),
                  band: BanditReactionRects.banditBand,
                  layerKey: const ValueKey('layered_bandit_base'),
                  frameKey: const ValueKey('layered_reaction_bandit'),
                ),
              if (eyeState > 0)
                Positioned(
                  left: BanditBandRect.left / BanditBandRect.frameWidth * w,
                  top: BanditBandRect.top / BanditBandRect.frameHeight * h,
                  width: BanditBandRect.width / BanditBandRect.frameWidth * w,
                  height:
                      BanditBandRect.height / BanditBandRect.frameHeight * h,
                  child: _layer(
                    LayeredBanditView.eyesAsset(selection.bandit, eyeState),
                    ValueKey('layered_bandit_eyes_$eyeState'),
                  ),
                ),
              // Book: while reacting, its own crop frame (warped
              // by the body's exact field, so it follows the paws).
              if (step == null)
                _layer(
                  LayeredBanditView.bookAsset(selection.book),
                  const ValueKey('layered_book'),
                )
              else
                cropLayer(
                  frameAsset: LayeredBanditView.bookReactionAsset(
                    selection.book,
                    step,
                  ),
                  stillAsset: LayeredBanditView.bookAsset(selection.book),
                  crop: BanditReactionRects.bookCrop,
                  layerKey: const ValueKey('layered_book'),
                  frameKey: const ValueKey('layered_reaction_book'),
                ),
              // Shades: while reacting, their own crop frame
              // (identical to the still crop — the shades sit in
              // the head's zero-field zone).
              if (selection.shades != null)
                if (step == null)
                  _layer(
                    LayeredBanditView.shadesAsset(selection.shades!),
                    const ValueKey('layered_shades'),
                  )
                else
                  cropLayer(
                    frameAsset: LayeredBanditView.shadesReactionAsset(
                      selection.shades!,
                      step,
                    ),
                    stillAsset:
                        LayeredBanditView.shadesAsset(selection.shades!),
                    crop: BanditReactionRects.shadesCrop,
                    layerKey: const ValueKey('layered_shades'),
                    frameKey: const ValueKey('layered_reaction_shades'),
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
