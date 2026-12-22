import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/features/home/daily_score_vocabulary.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/lab_black_colors.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// R70 Daily Score — the score face and the Home header pairing,
/// built to the founder-approved concept (shown to him Oct 17,
/// 2026; see `daily_score_vocabulary.dart` for the wording status
/// of every string).
///
/// The face: a band-color progress ARC (sweep ∝ score) around a
/// purple LIQUID fill that rises with the score (fill height ∝
/// score, Tabs purple, gentle wave crest), the number centered,
/// and — at detail size — the "Daily Score" label inside the
/// circle under the number, as in the concept. The word is never
/// carried by color alone: the header pairing adds the "Daily
/// Score" label and a solid band-word chip beside the circle, and
/// the detail screen shows the same face large with its chip.
///
/// Scaling note (for Mira's pass): the concept pairs the circle
/// with a large weather CARD; the real Home weather element is the
/// small AppBar action, so the header face sits beside it at
/// concept language at the real layout's scale. R72 (founder:
/// "make the score icon and whatnot a little bit smaller"): the
/// header face shrank 44 → 38dp with the pairing's gap and chip
/// padding tightened proportionally (see [DailyScoreCircle]);
/// the detail and history faces are NOT this pairing and did
/// not change.
///
/// A null score renders the cold-start baseline-building state:
/// the empty ring/disc with a dash, NO liquid and NO number (a
/// number is never shown or persisted from nothing).

/// When the face plays its reveal (Dec 22, 2026 motion pass).
///
/// The reveal is a 900ms rise where the liquid, the arc sweep and
/// the counting number all land on the SAME frame, followed by a
/// short glow pulse and a small overshoot. The shared landing is
/// what makes it read as the score being earned rather than the
/// face simply appearing; staggered landings read as three
/// unrelated widgets animating.
enum ScoreReveal {
  /// No reveal: paint the resting state. The default, and what
  /// every list row and small repeated face uses.
  none,

  /// Play once when the face first appears with a score — the
  /// detail screen's hero face.
  onAppear,

  /// Play when the score arrives, i.e. when [DailyScoreFace.score]
  /// goes from null to a number, which is the moment today's score
  /// is actually earned. Does NOT replay on rebuilds or on
  /// navigating back, so the header face stays calm.
  onScoreArrives,
}

/// The circular score face (arc + liquid + number). [score] is the
/// day's persisted score; [reveal] opts into the arrival
/// animation and defaults to none.
class DailyScoreFace extends StatefulWidget {
  final int? score;
  final double size;

  /// Shows the "Daily Score" label inside the circle under the
  /// number (detail size, as in the concept). Too small to read at
  /// header size, where the label sits beside the circle instead.
  final bool showInnerLabel;

  /// Whether, and when, the face plays its reveal.
  final ScoreReveal reveal;

  const DailyScoreFace({
    super.key,
    required this.score,
    required this.size,
    this.showInnerLabel = false,
    this.reveal = ScoreReveal.none,
  });

  @override
  State<DailyScoreFace> createState() => _DailyScoreFaceState();
}

class _DailyScoreFaceState extends State<DailyScoreFace>
    with SingleTickerProviderStateMixin {
  /// 1200ms total: the rise owns the first 900ms (0 → 0.75 of the
  /// controller) and the glow pulse + overshoot own the tail.
  static const Duration _revealDuration = Duration(milliseconds: 1200);
  static const double _riseEnd = 0.75;

  AnimationController? _reveal;
  bool _played = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.reveal == ScoreReveal.onAppear) _maybePlay();
  }

  @override
  void didUpdateWidget(DailyScoreFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reveal == ScoreReveal.onScoreArrives &&
        oldWidget.score == null &&
        widget.score != null) {
      _maybePlay();
    }
  }

  /// Plays at most once per face. Reduced motion renders the
  /// resting state with no controller at all, as everywhere else
  /// in the app.
  void _maybePlay() {
    if (_played || widget.score == null) return;
    if (animationsDisabled(context)) {
      _played = true;
      return;
    }
    _played = true;
    _reveal = AnimationController(vsync: this, duration: _revealDuration)
      ..forward();
  }

  @override
  void dispose() {
    _reveal?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _reveal;
    if (c == null) return _face(1.0, 0.0);
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final t = c.value;
        // Rise: easeOutCubic over the first 900ms. One curve drives
        // the arc, the liquid AND the number, so they cannot drift
        // apart.
        final rise = Curves.easeOutCubic.transform(
          (t / _riseEnd).clamp(0.0, 1.0),
        );
        // Tail: a single sine bump shared by the glow and the
        // overshoot, peaking just after the rise lands.
        final tail = math.sin(
          math.pi * ((t - 0.62) / 0.38).clamp(0.0, 1.0),
        );
        return _face(rise, tail);
      },
    );
  }

  Widget _face(double progress, double tail) {
    final core = _faceCore(progress);
    if (tail <= 0) return core;
    // The tail is a single overshoot bump, peaking just after the
    // rise lands. Transform.scale does not affect layout, so the
    // header row beside the face never moves.
    //
    // An outward glow pulse was tried here first (the reel's
    // sparkle burst) and cut: on a 38-84dp face over the dark card
    // it reads as a flat purple disc around the ring, not as
    // light. The overshoot alone carries the landing.
    return Transform.scale(scale: 1 + 0.07 * tail, child: core);
  }

  Widget _faceCore(double progress) {
    final score = widget.score;
    final size = widget.size;
    final showInnerLabel = widget.showInnerLabel;
    final band = score == null ? null : bandForScore(score);
    // The number counts with the same curve as the liquid and the
    // arc, so all three land together.
    final shown = score == null ? null : (score * progress).round();
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(
            size: Size(size, size),
            painter: _ScoreFacePainter(
              score: score,
              bandColor: band?.color ?? NotelColors.surfaceHigh,
              progress: progress,
            ),
          ),
          // FittedBox: the number (+ inner label at detail size)
          // always fits the face, whatever the font metrics — a
          // three-digit score in a small face scales down instead
          // of wrapping or overflowing.
          //
          // R71 face centering (Mira's measured pass, superseding
          // the R70 fixed-10 inner label): the number+label group
          // is sized analytically — number line 0.36·S × height
          // 0.90 = 0.324·S, explicit gap 0.024·S, label line
          // 0.115·S × height 1.00 — a total group height of
          // 0.463·S — and the whole group is shifted up optically
          // by 0.018·S (Transform.translate below) so the glyph
          // union sits centered on the face instead of reading low.
          Transform.translate(
            offset: Offset(0, -size * 0.018),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    // §0.7: a missing number renders '--', as everywhere
                    // else in the app — never a one-off glyph.
                    shown?.toString() ?? '--',
                    style: TextStyle(
                      fontSize: size * 0.36,
                      height: 0.90,
                      fontWeight: FontWeight.w900,
                      // Wave A (SCORECARD-9 #16): tabular Daily
                      // Score digits.
                      fontFeatures: const [FontFeature.tabularFigures()],
                      // Ink over the liquid, measured (Mira pass,
                      // Oct 17, 2026): the number sits over the purple
                      // fill whenever the score is mid/high and over
                      // the dark disc when low, and pure white beats
                      // textPrimary on BOTH — 3.80:1 vs 3.32:1 on
                      // primary, 18.30:1 vs 16.01:1 on surface. White
                      // is also the concept's number ink.
                      color: score == null
                          ? NotelColors.textSecondary
                          : Colors.white,
                    ),
                  ),
                  if (showInnerLabel && score != null)
                    SizedBox(height: size * 0.024),
                  if (showInnerLabel && score != null)
                    Text(
                      'Daily Score',
                      style: TextStyle(
                        // R71: 0.115·S at height 1.00 (Mira's
                        // measured pass) — supersedes the R70
                        // fixed-10 label.
                        fontSize: size * 0.115,
                        height: 1.00,
                        fontWeight: FontWeight.w600,
                        // Solid white, no alpha: at detail size this
                        // label sits over the liquid (pixel-sampled at
                        // score 78), where textPrimary @ 85% composites
                        // to 2.84:1 — below the 3:1 floor. Solid white
                        // measures 3.80:1 on primary (Mira pass).
                        color: Colors.white,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScoreFacePainter extends CustomPainter {
  final int? score;
  final Color bandColor;

  /// Reveal progress, 0..1. The arc sweep and the liquid level are
  /// both scaled by it, so they land on the SAME frame — the whole
  /// point of the reveal (see [ScoreReveal]). 1.0 is the resting
  /// state every non-animating caller paints.
  final double progress;
  const _ScoreFacePainter({
    required this.score,
    required this.bandColor,
    this.progress = 1.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final ringWidth = size.width * 0.10;
    final ringRadius = size.width / 2 - ringWidth / 2;

    // Ring track + band arc (sweep ∝ score, from the top).
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = ringWidth
      ..color = NotelColors.surfaceHigh;
    canvas.drawCircle(center, ringRadius, track);
    final s = score;
    if (s != null && s > 0) {
      final arc = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = ringWidth
        ..strokeCap = StrokeCap.round
        ..color = bandColor;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: ringRadius),
        -math.pi / 2,
        2 * math.pi * (s / 100) * progress,
        false,
        arc,
      );
    }

    // Inner disc + liquid (fill height ∝ score).
    final innerRadius = ringRadius - ringWidth / 2 - size.width * 0.02;
    if (innerRadius <= 0) return;
    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: innerRadius)),
    );
    // BlackGlass v4 (Lab branch only, GLASS_STUDY.md): the disc's
    // fill is purple glass — a vertical gradient (primary blended
    // 42% → 16% over the card tone) with a soft sheen lens at the
    // top, painted inside the SAME clip oval. Paint only: the
    // disc's geometry, the liquid, and the number are untouched.
    canvas.drawCircle(
      center,
      innerRadius,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            LabBlackColors.scoreGlassTop,
            LabBlackColors.scoreGlassBottom,
          ],
        ).createShader(Rect.fromCircle(center: center, radius: innerRadius)),
    );
    canvas.drawOval(
      Rect.fromLTRB(
        center.dx - innerRadius,
        center.dy - innerRadius * 1.55,
        center.dx + innerRadius,
        center.dy + innerRadius * 0.45,
      ),
      Paint()..color = LabBlackColors.scoreGlassSheen,
    );
    if (s != null && s > 0) {
      final diameter = innerRadius * 2;
      final level = diameter * (s / 100) * progress;
      final crestY = center.dy + innerRadius - level;
      final amp = innerRadius * 0.10;
      final left = center.dx - innerRadius;
      final right = center.dx + innerRadius;
      final mid = center.dx;
      // The wave crest: two gentle humps, as in the concept.
      Path waveTop() => Path()
        ..moveTo(left, crestY)
        ..quadraticBezierTo(
            left + diameter * 0.25, crestY - amp, mid, crestY)
        ..quadraticBezierTo(
            mid + diameter * 0.25, crestY + amp, right, crestY);
      final liquid = waveTop()
        ..lineTo(right, center.dy + innerRadius)
        ..lineTo(left, center.dy + innerRadius)
        ..close();
      canvas.drawPath(liquid, Paint()..color = NotelColors.primary);
      // Crest highlight line (the liquid's lit surface).
      canvas.drawPath(
        waveTop(),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.5, size.width * 0.02)
          ..color = NotelColors.primaryText.withValues(alpha: 0.55),
      );
    }
    // Specular arc along the disc's top edge (glass study: the rim
    // is brightest at the top), still inside the clip.
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: innerRadius - 0.75),
      -math.pi * 0.85,
      math.pi * 0.7,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, size.width * 0.02)
        ..color = LabBlackColors.scoreGlassSpecular,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScoreFacePainter oldDelegate) =>
      oldDelegate.score != score ||
      oldDelegate.bandColor != bandColor ||
      oldDelegate.progress != progress;
}

/// The Home header pairing: the face beside the weather action,
/// with the "Daily Score" label and the band-word chip next to it
/// (concept language at the real header's scale). A null [score]
/// renders an honest no-number state — pulsing empty face, dash:
/// the baseline-building state ("Building" chip) by default, or,
/// when [pending] is set, the completeness-gate pending state
/// ("Waiting" chip): the baseline exists but today's score is
/// waiting for today's health data to arrive (founder amendment,
/// Oct 20, 2026).
class DailyScoreCircle extends StatefulWidget {
  /// Today's persisted score, or null while no score exists.
  final int? score;

  /// True when today is unscored because it is not yet complete
  /// (the gate's pending state), rather than because the baseline
  /// is still building. Only meaningful when [score] is null.
  final bool pending;
  final VoidCallback? onTap;

  const DailyScoreCircle({
    super.key,
    required this.score,
    this.pending = false,
    this.onTap,
  });

  @override
  State<DailyScoreCircle> createState() => _DailyScoreCircleState();
}

class _DailyScoreCircleState extends State<DailyScoreCircle>
    with SingleTickerProviderStateMixin {
  AnimationController? _pulse;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(DailyScoreCircle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.score != widget.score) _syncPulse();
  }

  /// Building-state pulse: the skeleton system's 1100ms easeInOut
  /// pulse (design-audit §8 allowed set). Reduced motion renders
  /// the static final state — no controller at all.
  void _syncPulse() {
    final shouldPulse = widget.score == null && !animationsDisabled(context);
    if (shouldPulse && _pulse == null) {
      _pulse = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1100),
      )..repeat(reverse: true);
    } else if (!shouldPulse && _pulse != null) {
      _pulse!.dispose();
      _pulse = null;
    }
  }

  @override
  void dispose() {
    _pulse?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final score = widget.score;
    final band = score == null ? null : bandForScore(score);
    // R72 size pass (Mira's measured constants, ~0.86× the R70
    // pairing): face 44 → 38dp (the number auto-scales with it,
    // 0.36·S ≈ 13.7sp, still clearly legible), face-to-label gap
    // 6 → 5dp, band chip padding h8/v3 → h7/v2. The label and
    // chip text stay 10sp — the legibility floor for secondary
    // text — and the 48dp tap target below absorbs the shrink,
    // so only the visuals get smaller, never the touch area.
    // The header face reveals when today's score ARRIVES (null →
    // a number), not on every rebuild, so navigating back to Home
    // never replays it.
    final face = DailyScoreFace(
      score: score,
      size: 38,
      reveal: ScoreReveal.onScoreArrives,
    );
    final pulsed = _pulse == null
        ? face
        : AnimatedBuilder(
            animation: _pulse!,
            builder: (_, child) => Opacity(
              opacity: 0.55 + 0.45 * _pulse!.value,
              child: child,
            ),
            child: face,
          );
    return Semantics(
      button: true,
      label: score == null
          ? (widget.pending
              ? 'Daily Score, waiting for today\'s health data'
              : 'Daily Score, building baseline')
          : 'Daily Score $score, ${band!.label}',
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                pulsed,
                const SizedBox(width: 5),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Daily Score',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: band?.color ?? NotelColors.surfaceHigh,
                        // Chip radius 12 (closed scale §6; native
                        // Radii.chip) — at this height it still
                        // renders as the concept's pill.
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        band?.label ?? (widget.pending ? 'Waiting' : 'Building'),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: band == null
                              ? NotelColors.textSecondary
                              : NotelColors.background,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
