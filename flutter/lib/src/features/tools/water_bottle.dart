/// Water / Liquid Intake — the bottle (SPEC water_bottle; ACCEPTANCE
/// "Surfaces").
///
/// A CustomPainter bottle: silhouette outline, fill clipped to the
/// interior, fill fraction = min(total/goal, 1). With no goal the
/// bottle is an outline only and the text carries the total — no
/// percent. The numbers ALWAYS appear as text beside the bottle (the
/// fill is never the only carrier), and the widget's semantics label
/// is exactly that text. Goal reached: a quiet check mark on the
/// bottle + the "Goal reached" text (D12). The fill animates only
/// when animations are enabled (reduced-motion respected).
library;

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

class WaterBottle extends StatelessWidget {
  final WaterDayTotal day;
  final WaterUnit unit;
  final double bottleWidth;
  final double bottleHeight;

  /// Mock B summary card (Dec 6, 2026): render ONLY the bottle
  /// paint — the card composes its own total/progress texts
  /// beside it. The semantics label still carries the progress
  /// text, exactly as the full row does.
  final bool bare;

  const WaterBottle({
    super.key,
    required this.day,
    required this.unit,
    this.bottleWidth = 96,
    this.bottleHeight = 176,
    this.bare = false,
  });

  /// The fill the painter is driven to (exposed for tests).
  double get targetFill => day.fillFraction;

  @override
  Widget build(BuildContext context) {
    final progress = WaterStrings.screenProgress(day, unit);
    final reduced = animationsDisabled(context);
    final paint = SizedBox(
      width: bottleWidth,
      height: bottleHeight,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: targetFill),
        duration: reduced
            ? Duration.zero
            : const Duration(milliseconds: 600),
        curve: Curves.easeOutCubic,
        builder: (context, fill, _) => CustomPaint(
          key: const ValueKey('water-bottle-paint'),
          painter: WaterBottlePainter(
            fill: fill,
            outline: NotelColors.textSecondary,
            water: NotelColors.info,
            check: day.goalHit ? NotelColors.success : null,
          ),
        ),
      ),
    );
    if (bare) {
      return Semantics(
        container: true,
        label: progress,
        child: ExcludeSemantics(child: paint),
      );
    }
    return Semantics(
      container: true,
      label: progress,
      child: ExcludeSemantics(
        child: Row(
          children: [
            paint,
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    formatVolume(day.totalMl, unit),
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: NotelColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    progress,
                    key: const ValueKey('water-progress-text'),
                    style: TextStyle(
                      fontSize: 15,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class WaterBottlePainter extends CustomPainter {
  /// 0..1.
  final double fill;
  final Color outline;
  final Color water;

  /// Check-mark color when the goal is reached; null hides it.
  final Color? check;

  const WaterBottlePainter({
    required this.fill,
    required this.outline,
    required this.water,
    this.check,
  });

  /// The bottle silhouette in [size]: cap, neck, shoulders, body.
  static Path bottlePath(Size size) {
    final w = size.width;
    final h = size.height;
    final capW = w * 0.36;
    final neckW = w * 0.40;
    final capH = h * 0.07;
    final neckBottom = h * 0.20;
    final shoulder = h * 0.30;
    final r = w * 0.16;
    final cx = w / 2;
    final p = Path()
      ..moveTo(cx - capW / 2, 0)
      ..lineTo(cx + capW / 2, 0)
      ..lineTo(cx + capW / 2, capH)
      ..lineTo(cx + neckW / 2, capH)
      ..lineTo(cx + neckW / 2, neckBottom)
      ..quadraticBezierTo(w, neckBottom, w, shoulder)
      ..lineTo(w, h - r)
      ..quadraticBezierTo(w, h, w - r, h)
      ..lineTo(r, h)
      ..quadraticBezierTo(0, h, 0, h - r)
      ..lineTo(0, shoulder)
      ..quadraticBezierTo(0, neckBottom, cx - neckW / 2, neckBottom)
      ..lineTo(cx - neckW / 2, capH)
      ..lineTo(cx - capW / 2, capH)
      ..close();
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    // The outline scales with the bottle: 3.0 at the shipped
    // 96dp width, proportionally thinner at the Mock B summary
    // card's 37dp width (the mock's own stroke scales the same
    // way), never hairline-thin.
    final stroke = (size.width / 32).clamp(1.2, 3.0);
    final inner = Rect.fromLTWH(
      stroke,
      stroke,
      size.width - stroke * 2,
      size.height - stroke * 2,
    );
    final path = bottlePath(size);
    final f = fill.clamp(0.0, 1.0);
    if (f > 0) {
      canvas.save();
      canvas.clipPath(path);
      // The fillable interior runs from the body's bottom up to the
      // neck's bottom (the cap is never filled).
      final top = size.height * 0.20;
      final fillTop = inner.bottom - (inner.bottom - top) * f;
      canvas.drawRect(
        Rect.fromLTRB(0, fillTop, size.width, size.height),
        Paint()..color = water,
      );
      canvas.restore();
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = outline
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeJoin = StrokeJoin.round,
    );
    final c = check;
    if (c != null) {
      final center = Offset(size.width / 2, size.height * 0.62);
      final s = size.width * 0.18;
      canvas.drawPath(
        Path()
          ..moveTo(center.dx - s, center.dy)
          ..lineTo(center.dx - s * 0.3, center.dy + s * 0.7)
          ..lineTo(center.dx + s, center.dy - s * 0.6),
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke * 1.7
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  @override
  bool shouldRepaint(WaterBottlePainter old) =>
      old.fill != fill ||
      old.outline != outline ||
      old.water != water ||
      old.check != check;
}
