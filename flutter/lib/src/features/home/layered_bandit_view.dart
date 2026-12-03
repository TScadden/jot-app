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

/// The tap reaction's timeline — Variant B (blink + ear
/// flick), founder-approved Dec 2, 2026 (SHIP-STAGE): 30
/// slots at 24 fps stepped by the slot's existing tap timer.
/// Each slot names a UNIQUE FRAME of the equipped colorway's
/// B segment; unique 0 IS the colorway's master still, so the
/// first and last slots render the still itself and the
/// reaction starts and ends on the exact rest composite.
///
/// The slot→unique maps were MEASURED on the approved
/// segments (spike/seg_ship_B_`<suffix>`): the Original's blink
/// plateau frames are per-frame AI transplants, so it has 23
/// uniques (22 stored frames); the four batch colorways'
/// blink is a pure function of the eye state, so their plateau
/// collapses to one frame — 16 uniques (15 stored frames) on
/// one shared table. What reproduces exactly across colorways
/// is the TIMING: 30 slots, step durations 42/42/41 ms
/// repeating, summing to exactly 1250 ms ==
/// BanditReadingSlot.tapDuration — the slot's timer owns the
/// reaction's start/stop; this table only steps while the
/// slot holds the reaction open.
///
/// The frames carry the blink and the ear flick baked in, so
/// while the reaction plays the eye-band patch layer is
/// suppressed and the chair / book / shades layers render
/// their stills; the hands layer renders above the book
/// exactly as at rest. Pinned by bandit_tap_cosmetics_test.dart
/// and bandit_reaction_assets_test.dart.
abstract final class BanditTapReaction {
  static const int stepCount = 30;

  /// Step durations: 42/42/41 ms repeating ×10 = 1250 ms.
  static const List<int> stepDurationsMs = [
    42, 42, 41, 42, 42, 41, 42, 42, 41, 42, //
    42, 41, 42, 42, 41, 42, 42, 41, 42, 42, //
    41, 42, 42, 41, 42, 42, 41, 42, 42, 41,
  ];

  /// Slot→unique map for the Original colorway (23 uniques;
  /// uniques 1–22 are stored reaction frames).
  static const List<int> originalSlotToUnique = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, //
    10, 11, 12, 13, 14, 15, 14, 13, 16, 17, //
    18, 19, 20, 21, 22, 0, 0, 0, 0, 0,
  ];

  /// Slot→unique map shared by the batch colorways (mint,
  /// rose, sky, sunset): 16 uniques; uniques 1–15 are stored
  /// reaction frames.
  static const List<int> batchSlotToUnique = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, //
    10, 11, 12, 13, 13, 13, 13, 13, 13, 13, //
    13, 13, 13, 14, 15, 0, 0, 0, 0, 0,
  ];

  static List<int> slotToUniqueFor(String assetSuffix) =>
      assetSuffix == 'original' ? originalSlotToUnique : batchSlotToUnique;

  /// The unique-frame index [step] renders for the colorway
  /// named by [assetSuffix].
  static int uniqueAt(String assetSuffix, int step) =>
      slotToUniqueFor(assetSuffix)[step];

  /// How many reaction frames are stored for the colorway
  /// (every unique except 0, which is the master still):
  /// 22 for the Original, 15 per batch colorway.
  static int storedFrameCount(String assetSuffix) =>
      slotToUniqueFor(assetSuffix).toSet().length - 1;

  static int get totalMs =>
      stepDurationsMs.fold(0, (sum, d) => sum + d);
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
/// state → book → hands → shades (when selected), all full-frame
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
/// Tap reaction (Variant B, Dec 2, 2026 — SHIP-STAGE): the Home
/// slot may opt in via [LayeredBanditView.reactionPlaying] —
/// while it plays, the [BanditTapReaction] table steps the BODY
/// layer through the equipped colorway's B-segment frames
/// (blink + ear flick baked in); the chair / book / shades
/// layers render their stills, the eye-band patch is suppressed
/// (the frames carry the blink), and the hands layer renders
/// above the book exactly as at rest. At rest the shipped stills
/// render exactly as before. Store previews never opt in.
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
  /// While true, the [BanditTapReaction] table supersedes the
  /// blink loop: the body renders the reaction step's B-segment
  /// frame for the equipped colorway and the eye-band patch is
  /// suppressed. The caller owns the duration — the Home slot
  /// passes its tap-playing state, driven by
  /// BanditReadingSlot.tapDuration. When this goes false the
  /// reaction state clears and the blink loop resumes.
  final bool reactionPlaying;

  /// Opt-in precache of the equipped colorway's stored reaction
  /// frames (the Home slot passes true; Gem Store surfaces never
  /// do, so store cards pay nothing). When set, the view
  /// precaches the equipped colorway's stored frames only (22
  /// for the Original, 15 per batch colorway) on first build and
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
  static String handsAsset(CosmeticItem bandit) =>
      'assets/bandit_store/bandit_hands_${bandit.assetSuffix}.webp';

  /// The stored B-segment frame for unique-frame index [unique]
  /// (>= 1) of [bandit]'s colorway. Unique 0 is the master still
  /// itself — see [banditAsset].
  static String banditReactionAsset(CosmeticItem bandit, int unique) =>
      'assets/bandit_store/reaction_bandit_${bandit.assetSuffix}'
      '_u${unique.toString().padLeft(2, '0')}.webp';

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
    final key = s.bandit.assetSuffix;
    if (_precachedReactionKey == key) return;
    _precachedReactionKey = key;
    // Only the equipped colorway's stored frames (uniques >= 1;
    // unique 0 is the master still, already on screen at rest).
    final stored = BanditTapReaction.slotToUniqueFor(key).toSet();
    for (final unique in stored) {
      if (unique == 0) continue;
      precacheImage(
        AssetImage(LayeredBanditView.banditReactionAsset(s.bandit, unique)),
        context,
      ).catchError((_) {});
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
        milliseconds: BanditTapReaction.stepDurationsMs[_reactionStep],
      ),
      _advanceReaction,
    );
  }

  void _advanceReaction() {
    _reactionTimer = null;
    if (!mounted) return;
    final next = _reactionStep + 1;
    if (next >= BanditTapReaction.stepCount) {
      // The table is exhausted; the final slots render the
      // master still (unique 0), so hold there until the owner
      // (the slot's tapDuration timer) clears reactionPlaying.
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
    // The eye-band patch belongs to the rest/idle blink loop
    // only: while the reaction plays it is suppressed — the
    // B-segment frames carry the blink.
    final eyeState =
        reacting ? 0 : BanditTimeline.steps[_step].eyeState;
    // The body asset while reacting: the slot's unique frame —
    // the master still for unique 0, the stored reaction frame
    // otherwise.
    final reactionUnique = reacting
        ? BanditTapReaction.uniqueAt(
            selection.bandit.assetSuffix,
            _reactionStep,
          )
        : 0;
    final stack = AspectRatio(
      aspectRatio: LayeredBanditView.frameAspect,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          return Stack(
            fit: StackFit.expand,
            children: [
              // Chair: the completed still, at rest and during
              // the reaction alike.
              _layer(
                LayeredBanditView.chairAsset(selection.chair),
                const ValueKey('layered_chair'),
              ),
              // Bandit body: at rest the master still; while
              // reacting the slot's B-segment frame (the master
              // still asset itself when the slot's unique is 0).
              if (!reacting)
                _layer(
                  LayeredBanditView.banditAsset(selection.bandit),
                  const ValueKey('layered_bandit_base'),
                )
              else
                _layer(
                  reactionUnique == 0
                      ? LayeredBanditView.banditAsset(selection.bandit)
                      : LayeredBanditView.banditReactionAsset(
                          selection.bandit,
                          reactionUnique,
                        ),
                  const ValueKey('layered_reaction_bandit'),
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
              // Book: the completed still, at rest and during
              // the reaction alike.
              _layer(
                LayeredBanditView.bookAsset(selection.book),
                const ValueKey('layered_book'),
              ),
              // Hands: the equipped colorway's paw still, above
              // the book — identical at rest and during the
              // reaction.
              _layer(
                LayeredBanditView.handsAsset(selection.bandit),
                const ValueKey('layered_bandit_hands'),
              ),
              // Shades: the shipped still when selected.
              if (selection.shades != null)
                _layer(
                  LayeredBanditView.shadesAsset(selection.shades!),
                  const ValueKey('layered_shades'),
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
