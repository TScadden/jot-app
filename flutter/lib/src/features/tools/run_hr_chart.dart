import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Runs tool (Nov 29, 2026) — heart-rate-over-time chart for one
/// imported run. A fork of the Heart screen's
/// `_HeartPatternPainter` (RECON §7): same visual language
/// (dashed grid + labels, 2.5dp primary polyline, peak marker
/// with value label, NotelColors tokens), but the x-domain is
/// ELAPSED time across the run (0:00 → duration) instead of a
/// calendar day, the y-domain is the run's own data range
/// padded, and there is no resting band (a single run has no
/// day context). Data display only — no zones, no
/// interpretation (Juno §F.4).
class RunHrChart extends StatelessWidget {
  final List<HrSample> samples;
  final int startMs;
  final int endMs;

  const RunHrChart({
    super.key,
    required this.samples,
    required this.startMs,
    required this.endMs,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 210,
      child: CustomPaint(
        size: Size.infinite,
        painter: RunHrChartPainter(
          samples: samples,
          startMs: startMs,
          endMs: endMs,
        ),
      ),
    );
  }
}

class RunHrChartPainter extends CustomPainter {
  final List<HrSample> samples;
  final int startMs;
  final int endMs;

  const RunHrChartPainter({
    required this.samples,
    required this.startMs,
    required this.endMs,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 36.0;
    const rightPad = 16.0;
    const topPad = 24.0;
    const bottomPad = 28.0;
    final graphW = size.width - leftPad - rightPad;
    final graphH = size.height - topPad - bottomPad;
    if (graphW <= 0 || graphH <= 0 || samples.isEmpty) return;

    // Y domain: the run's data range padded to 10 bpm steps,
    // at least a 40 bpm span (a flat line still reads as a line).
    var dataMin = samples.first.bpm;
    var dataMax = samples.first.bpm;
    for (final s in samples) {
      if (s.bpm < dataMin) dataMin = s.bpm;
      if (s.bpm > dataMax) dataMax = s.bpm;
    }
    var minY = ((dataMin - 10) / 10).floor() * 10.0;
    var maxY = ((dataMax + 10) / 10).ceil() * 10.0;
    if (maxY - minY < 40) {
      final mid = (minY + maxY) / 2;
      minY = mid - 20;
      maxY = mid + 20;
    }

    final spanMs = math.max(1, endMs - startMs);

    double yToPx(double bpm) {
      final clamped = bpm.clamp(minY, maxY);
      final ratio = (clamped - minY) / (maxY - minY);
      return topPad + graphH * (1 - ratio);
    }

    double xToPx(int tMs) {
      final ratio = ((tMs - startMs) / spanMs).clamp(0.0, 1.0);
      return leftPad + graphW * ratio;
    }

    void drawLabel(String text, Offset topLeft,
        {double fontSize = 10,
        FontWeight weight = FontWeight.normal,
        Color? color}) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
              color: color ?? NotelColors.textSecondary,
              fontSize: fontSize,
              fontWeight: weight),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, topLeft);
    }

    Size measureLabel(
      String text, {
      double fontSize = 10,
      FontWeight weight = FontWeight.normal,
    }) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: fontSize, fontWeight: weight),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      return painter.size;
    }

    void dashedHLine(double y, Color color, double dash, double gap) {
      final paint = Paint()
        ..color = color
        ..strokeWidth = 1;
      var x = leftPad;
      final endX = size.width - rightPad;
      while (x < endX) {
        final segEnd = math.min(x + dash, endX);
        canvas.drawLine(Offset(x, y), Offset(segEnd, y), paint);
        x += dash + gap;
      }
    }

    void dashedVLine(double x, Color color, double dash, double gap) {
      final paint = Paint()
        ..color = color
        ..strokeWidth = 1;
      var y = topPad;
      final endY = topPad + graphH;
      while (y < endY) {
        final segEnd = math.min(y + dash, endY);
        canvas.drawLine(Offset(x, y), Offset(x, segEnd), paint);
        y += dash + gap;
      }
    }

    // 1. Y grid + labels (4 ticks across the data domain).
    for (var i = 0; i <= 3; i++) {
      final tick = minY + (maxY - minY) * i / 3;
      final y = yToPx(tick);
      dashedHLine(y, NotelColors.heartChartGridY, 6, 6);
      final label = '${tick.round()}';
      final labelSize = measureLabel(label);
      drawLabel(
        label,
        Offset(leftPad - labelSize.width - 8, y - labelSize.height / 2),
      );
    }

    // 2. X grid + elapsed labels at start / middle / end.
    String elapsedLabel(int ms) {
      final totalSec = (ms / 1000).round();
      final h = totalSec ~/ 3600;
      final m = (totalSec % 3600) ~/ 60;
      final s = totalSec % 60;
      if (h > 0) {
        return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
      }
      return '$m:${s.toString().padLeft(2, '0')}';
    }

    for (final frac in [0.0, 0.5, 1.0]) {
      final tickMs = startMs + (spanMs * frac).round();
      final x = xToPx(tickMs);
      dashedVLine(x, NotelColors.heartChartGridX, 4, 4);
      final label = elapsedLabel((spanMs * frac).round());
      final labelSize = measureLabel(label, weight: FontWeight.w500);
      final clampedX = (x - labelSize.width / 2).clamp(
        leftPad,
        size.width - rightPad - labelSize.width,
      );
      drawLabel(
        label,
        Offset(clampedX.toDouble(), size.height - bottomPad + 6),
        weight: FontWeight.w500,
      );
    }

    // 3. HR polyline (≥ 2 samples). Samples are already
    // valid-filtered (bpm > 0) and downsampled by the store path.
    if (samples.length >= 2) {
      final path = Path();
      for (var i = 0; i < samples.length; i++) {
        final x = xToPx(samples[i].timeMs);
        final y = yToPx(samples[i].bpm.toDouble());
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = NotelColors.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // 4. Peak marker + value (drawn for a single sample too).
    HrSample? peak;
    for (final s in samples) {
      if (peak == null || s.bpm > peak.bpm) peak = s;
    }
    if (peak != null && peak.bpm > 0) {
      final px = xToPx(peak.timeMs);
      final py = yToPx(peak.bpm.toDouble());
      canvas.drawCircle(Offset(px, py), 5, Paint()..color = NotelColors.error);
      canvas.drawCircle(Offset(px, py), 2, Paint()..color = Colors.white);
      final label = '${peak.bpm}';
      final labelSize = measureLabel(
        label,
        fontSize: 12,
        weight: FontWeight.bold,
      );
      final clampedX = (px - labelSize.width / 2).clamp(
        leftPad,
        size.width - rightPad - labelSize.width,
      );
      drawLabel(
        label,
        Offset(clampedX.toDouble(), py - labelSize.height - 6),
        fontSize: 12,
        weight: FontWeight.bold,
        color: NotelColors.error,
      );
    }
  }

  @override
  bool shouldRepaint(covariant RunHrChartPainter oldDelegate) =>
      oldDelegate.samples != samples ||
      oldDelegate.startMs != startMs ||
      oldDelegate.endMs != endMs;
}
