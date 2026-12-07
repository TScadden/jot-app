import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Test seam for the slot motion gate (the debugMascotMotionOverride
/// precedent in coach_mascot.dart). Widget tests run under
/// FLUTTER_TEST, where motion is hard-off, so a test may set this to
/// true to exercise the tap interaction. Reduced motion still wins,
/// and production code never sets it.
@visibleForTesting
bool? debugBanditSlotMotionOverride;

/// Bandit slot motion runs only on a real device with animations
/// allowed: reduced motion and widget tests get the poster still.
bool _slotMotionEnabled(BuildContext context) {
  final override = debugBanditSlotMotionOverride;
  if (override != null) {
    return override && !animationsDisabled(context);
  }
  if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
  return !animationsDisabled(context);
}

/// Home redesign — the Bandit reading slot in the Home body column:
/// centered. Plays the reading animation when motion is allowed;
/// under reduced motion (and in widget tests) it shows the poster
/// still only. The still path reuses [CoachMascotFigure] — the
/// mascot widgets are reused, never forked.
///
/// Home polish round 4 (Part B) — the slot steps up from the
/// redesign's 240dp wide to [slotWidth] 282dp (×1.175, inside the
/// founder's 15–20% bigger band), and Home tucks the slot's bottom
/// edge BEHIND the Today Summary card (see home_screen.dart's
/// overlap stack). The root is an [Align] with heightFactor 1 so
/// the slot's height in that stack is exactly [slotHeight] — a
/// plain [Center] would expand to the stack's full height and
/// push Bandit down.
///
/// Bandit v9 (Nov 20, 2026) — the loop is REMADE as a genuine
/// animation of discrete drawn frames, replacing the v8 video.
/// The founder rejected v8 because its breathing was a chest-only
/// pixel warp (the belly band visibly morphs); v9's frames are the
/// transparent reading poster (PR #123) with drawn eyelid frames
/// composited over the eye band and NOTHING else moving — the
/// frame-diff audit proves zero pixel differences outside the eye
/// band across all 336 timeline frames, transparent corners in
/// every frame, and an exact loop seam. Breathing stays removed
/// (founder decision Nov 12, 2026): blink only.
///
/// The asset is an animated WebP with REAL alpha (the v8 H.264
/// mp4 could not carry transparency, which is why its background
/// was baked in). Encoded lossless with libwebp; the blink-only
/// frames store as small eye-band sub-rectangles, so the 14 s
/// loop is 451,744 bytes. Playback is a plain [Image] — no
/// video player, so
/// the VC 100137 audio-focus concern is gone structurally: there
/// is no player to take focus. (Size honesty: the shipped v8
/// video file was 241,518 bytes; the two WebPs together add
/// about 2.0 MB net — the cost of real alpha, which H.264
/// cannot carry, and of the second animation.)
///
/// Gem Store (Nov 27, 2026) — when the EQUIPPED look is not the
/// fully-default look, the slot renders [LayeredBanditView] with
/// the equipped selection instead (layered still composite under
/// reduced motion). The default look's paths are unchanged.
///
/// Tap reaction with cosmetics (Dec 1, 2026; Variant B since
/// Dec 2, 2026) — a tap on a non-default look plays the layered
/// reaction inside [LayeredBanditView]: the BanditTapReaction
/// table steps the body through the equipped colorway's
/// B-segment frames (blink + ear flick baked in; the eye-band
/// patch is suppressed while it plays) while the chair, book,
/// hands and shades layers render their stills. The reaction
/// plays for exactly [tapDuration], driven by the same tap
/// timer as the default path. Taps during playback are ignored
/// on both paths; under reduced motion taps still do nothing
/// everywhere.
///
/// Tap reaction (Nov 20, 2026) — tapping Bandit plays a short
/// one-shot drawn animation ("he notices you": gaze lifts off the
/// book in two steps, a drawn grin opens, one happy blink at the
/// peak with a small rigid hop, then he settles back). Its first
/// and last frames are the loop's base frame byte-for-byte, so
/// the swap loop → tap → loop has no seam, flash, or layout
/// shift. Taps during playback are ignored. The reaction is
/// built from drawn frames and whole-layer rigid translates
/// only — no warping anywhere (see the package audit).
/// Home finish package (Dec 3, 2026) — the ambient purple glow
/// behind Bandit, the finish's only new paint. Values are the
/// R8 mock's `.stage::before` verbatim: a radial ellipse (50% ×
/// 50% of the glow box) centered at 50% / 55%, Tabs purple at
/// 34% → 11% at the 55% stop → transparent at the edge. Home
/// mounts it as the bottom layer of the Bandit/Today overlap
/// stack, inset 15dp at the sides and extending 20dp below the
/// slot's bottom edge so its tail tucks behind the Today card.
///
/// The glow is static paint — it introduces no motion, so
/// reduced-motion needs no branch — and it is look-agnostic: the
/// same glow sits under the default WebP path, the layered
/// cosmetics composite, the tap reaction, and the poster still.
///
/// D-1 (Dark-only finish): in Light the glow is suppressed — a
/// 34% purple radial on the light page background reads as a
/// smudge, and no founder-approved Light glow exists.
class BanditStageGlow extends StatelessWidget {
  const BanditStageGlow({super.key});

  @override
  Widget build(BuildContext context) {
    if (NotelColors.isLight) return const SizedBox.shrink();
    return const IgnorePointer(
      child: CustomPaint(
        painter: _BanditStageGlowPainter(),
        size: Size.infinite,
      ),
    );
  }
}

class _BanditStageGlowPainter extends CustomPainter {
  const _BanditStageGlowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final center = Offset(size.width / 2, size.height * 0.55);
    // Ellipse with radii (width/2, height/2): draw the radial
    // gradient as a unit circle in a space scaled per-axis, so
    // the gradient's stops land on the ellipse exactly as the
    // CSS `ellipse 50% 50%` falloff does.
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          NotelColors.primary.withValues(alpha: 0.34),
          NotelColors.primary.withValues(alpha: 0.11),
          NotelColors.primary.withValues(alpha: 0),
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: 1));
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(size.width / 2, size.height / 2);
    canvas.drawCircle(Offset.zero, 1, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BanditStageGlowPainter oldDelegate) => false;
}

class BanditReadingSlot extends StatefulWidget {
  /// Gem Store cosmetics source. Tests may inject a fake-backed
  /// service; production leaves null and the slot reads the
  /// shared [CosmeticsService.instance] (the equipped look the
  /// profile payload carries).
  final CosmeticsService? cosmeticsService;

  const BanditReadingSlot({super.key, this.cosmeticsService});

  // Asset swap pattern (PR #82 precedent): code + pubspec move to
  // the new versioned filenames together; the previous version's
  // files are removed in the same change.
  static const String loopAsset = 'assets/images/bandit_reading_loop_v9.webp';
  static const String tapAsset = 'assets/images/bandit_reading_tap_v1.webp';
  static const String posterAsset =
      'assets/images/bandit_reading_poster_v8.png';

  /// The tap animation's full length: 30 drawn frames at 24 fps.
  /// A [Timer] of this length returns the slot to the loop, so the
  /// return does not depend on the image codec's loop-count
  /// handling; the asset's own total duration is pinned to this
  /// by bandit_animation_v9_test.dart.
  static const Duration tapDuration = Duration(milliseconds: 1250);

  /// Round 4 slot width: 240 × 1.175 = 282dp. At 360dp wide this
  /// still leaves 39dp of page margin on each side.
  static const double slotWidth = 282;

  /// The reading frame's aspect (width / height): the poster PNG
  /// and both WebP animations are 832×992, the same frame the
  /// v3–v8 assets were built to.
  static const double frameAspect = 832 / 992;

  /// The slot's exact rendered height at [slotWidth]:
  /// 282 × 992 / 832 ≈ 336.2dp. Home's overlap stack reserves
  /// against this number.
  static const double slotHeight = slotWidth * 992 / 832;

  @override
  State<BanditReadingSlot> createState() => _BanditReadingSlotState();
}

class _BanditReadingSlotState extends State<BanditReadingSlot> {
  bool _tapPlaying = false;
  int _loopEpoch = 0;
  int _tapEpoch = 0;
  Timer? _tapTimer;
  bool _precached = false;
  late final CosmeticsService _cosmetics;

  @override
  void initState() {
    super.initState();
    _cosmetics = widget.cosmeticsService ?? CosmeticsService.instance;
    _cosmetics.addListener(_onCosmeticsChanged);
  }

  void _onCosmeticsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_precached) return;
    _precached = true;
    if (!_slotMotionEnabled(context)) return;
    // Decode both animations up front so the loop's first frame
    // and the tap's first frame paint instantly — no flash on the
    // first tap. Display-time errorBuilders cover a failed asset.
    precacheImage(const AssetImage(BanditReadingSlot.loopAsset), context)
        .catchError((_) {});
    precacheImage(const AssetImage(BanditReadingSlot.tapAsset), context)
        .catchError((_) {});
  }

  void _onTap() {
    // Tap reaction (Dec 1, 2026): taps play a reaction on BOTH
    // looks when motion is enabled. The default look plays the
    // shipped bandit_reading_tap_v1 WebP below; a non-default
    // look plays the layered Variant B reaction in
    // LayeredBanditView (BanditTapReaction), driven by this
    // same tapDuration timer via _tapPlaying. Taps during
    // playback are ignored
    // on both paths; reduced motion / motion off: taps do
    // nothing everywhere. (This replaces the Nov 27, 2026 Otto
    // deferral, under which taps with any cosmetic equipped did
    // nothing.)
    if (_tapPlaying) return; // taps during playback are ignored
    if (!_slotMotionEnabled(context)) return;
    final isDefault = _cosmetics.equipped.isDefault;
    setState(() {
      _tapPlaying = true;
      if (isDefault) _tapEpoch++;
    });
    _tapTimer?.cancel();
    _tapTimer = Timer(BanditReadingSlot.tapDuration, () {
      if (!mounted) return;
      setState(() {
        _tapPlaying = false;
        // Default path only: restart the loop from its base
        // frame and re-arm the tap asset. The layered path has
        // no loop epoch or baked tap asset to re-arm.
        if (isDefault) _loopEpoch++;
      });
      if (isDefault) _rewarmTapAsset();
    });
  }

  /// Re-arms the tap reaction after a play (Nov 23, 2026 fix).
  ///
  /// A finished one-shot animation's image-stream completer
  /// disposes its codec and stays in the image cache holding only
  /// its final frame — which is the loop's base frame. The next
  /// tap's new Image widget resolves through the cache by provider
  /// key (the per-tap ValueKey does not change that), re-attaches
  /// to the dead completer, and is handed the static final frame:
  /// the tap visibly does nothing. It only recovered when memory
  /// pressure evicted the dead entry — the founder's "sometimes
  /// when I click on Bandit it doesn't actually do it."
  ///
  /// So on return to the loop: evict the spent completer and
  /// precache a fresh one. Precache parks the new completer on its
  /// first frame with the codec alive, so the next idle tap paints
  /// instantly (first frame == base frame — no flash on the swap)
  /// and replays in full, exactly once, every time.
  Future<void> _rewarmTapAsset() async {
    const provider = AssetImage(BanditReadingSlot.tapAsset);
    await provider.evict();
    if (!mounted) return;
    await precacheImage(provider, context).catchError((_) {});
  }

  @override
  void dispose() {
    _tapTimer?.cancel();
    _cosmetics.removeListener(_onCosmeticsChanged);
    super.dispose();
  }

  Widget _still() => Image.asset(
        BanditReadingSlot.posterAsset,
        fit: BoxFit.contain,
        semanticLabel: kCoachName,
        errorBuilder: (_, _, _) => const CoachMascotFigure(height: 210),
      );

  @override
  Widget build(BuildContext context) {
    final equipped = _cosmetics.equipped;
    // Gem Store: a non-default equipped look renders as the
    // layered composite (motion on: the blink timeline runs;
    // reduced motion: the state-0 still composite). The fully
    // default look keeps the shipped v9 WebP path below,
    // byte-for-byte (poster under reduced motion, loop + tap
    // reaction with motion).
    if (!equipped.isDefault) {
      return Align(
        key: const ValueKey('bandit_reading_slot'),
        alignment: Alignment.topCenter,
        heightFactor: 1,
        child: GestureDetector(
          key: const ValueKey('bandit_reading_tap_target'),
          behavior: HitTestBehavior.opaque,
          onTap: _onTap,
          child: SizedBox(
            width: BanditReadingSlot.slotWidth,
            height: BanditReadingSlot.slotHeight,
            child: LayeredBanditView(
              selection: equipped,
              animate: _slotMotionEnabled(context),
              reactionPlaying: _tapPlaying,
              precacheReaction: true,
            ),
          ),
        ),
      );
    }
    final stillOnly = !_slotMotionEnabled(context);
    final Widget figure;
    if (stillOnly) {
      figure = _still();
    } else if (_tapPlaying) {
      figure = Image.asset(
        BanditReadingSlot.tapAsset,
        key: ValueKey('bandit_tap_$_tapEpoch'),
        fit: BoxFit.contain,
        semanticLabel: kCoachName,
        errorBuilder: (_, _, _) => _still(),
      );
    } else {
      figure = Image.asset(
        BanditReadingSlot.loopAsset,
        key: ValueKey('bandit_loop_$_loopEpoch'),
        fit: BoxFit.contain,
        semanticLabel: kCoachName,
        errorBuilder: (_, _, _) => _still(),
      );
    }
    return Align(
      key: const ValueKey('bandit_reading_slot'),
      alignment: Alignment.topCenter,
      heightFactor: 1,
      child: GestureDetector(
        key: const ValueKey('bandit_reading_tap_target'),
        behavior: HitTestBehavior.opaque,
        onTap: _onTap,
        child: SizedBox(
          width: BanditReadingSlot.slotWidth,
          height: BanditReadingSlot.slotHeight,
          child: figure,
        ),
      ),
    );
  }
}
