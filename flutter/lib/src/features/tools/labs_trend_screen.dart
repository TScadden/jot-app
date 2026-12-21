import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';

/// Labs (DRAFT) — one analyte across every draw on file
/// (DESIGN-SUMMARY 7, trend.html; ACCEPTANCE B7).
///
/// - Plots ONLY parsed draws returned by the server — no interpolated,
///   invented, or illustrative points. The "Previous Result and Date"
///   column is not a draw and is never plotted.
/// - Only numeric results in the latest draw's units are charted; any
///   other draw is listed below (and the chart says so) — never
///   converted, never dropped silently.
/// - The lab's printed reference interval is shaded when it is a simple
///   printed form ("30.0-100.0", ">30", "<5.0"); otherwise no band.
///   (LEGAL-CHECK §4: "Trend chart of reported values with dates and
///   the lab's ranges shaded" is display.)
/// - Points the LAB flagged are amber; nothing is computed against the
///   range to decide a point's color.
/// - The mock's "insight" card ("Rising across all 3 draws … still
///   below the 30 mark") is deliberately NOT built: it draws a
///   conclusion from a trend (LEGAL-CHECK §4 right column;
///   DRAFT-STATUS L1).
class LabsTrendScreen extends StatefulWidget {
  final String resultId;
  final LabsApi? api;
  const LabsTrendScreen({super.key, required this.resultId, this.api});

  @override
  State<LabsTrendScreen> createState() => _LabsTrendScreenState();
}

class _LabsTrendScreenState extends State<LabsTrendScreen> {
  late final LabsApi _api = widget.api ?? LabsApi();
  LabTrend? _trend;
  bool _failed = false;
  bool _savedView = false;
  bool _refreshing = false;
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    setState(() {
      _failed = false;
      _refreshing = true;
      _savedView = _trend != null;
    });
    final saved = await _api.lastKnownTrend(widget.resultId);
    if (!mounted || version != _loadVersion) return;
    setState(() {
      _trend = saved;
      _savedView = saved != null;
    });
    try {
      final value = await _api.fetchTrend(widget.resultId);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _trend = value;
        _savedView = false;
        _failed = false;
        _refreshing = false;
      });
    } catch (_) {
      // Re-read after failure: authorization loss, acknowledged deletion,
      // or account switch may have invalidated the saved copy during GET.
      final fallback = await _api.lastKnownTrend(widget.resultId);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _trend = fallback;
        _savedView = fallback != null;
        _failed = fallback == null;
        _refreshing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _trend;
    return Scaffold(
      backgroundColor: NotelColors.background,
      appBar: AppBar(
        backgroundColor: NotelColors.background,
        elevation: 0,
        title: Text(LabsCopy.trendTitle,
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: NotelColors.textPrimary)),
      ),
      body: SafeArea(
        child: Column(children: [
          if (_savedView)
            LabsSavedViewBanner(refreshing: _refreshing, onRetry: _load),
          Expanded(child: _failed
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(LabsCopy.trendLoadFailed,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: NotelColors.textSecondary)),
                  TextButton(
                      onPressed: _load, child: const Text(LabsCopy.retry)),
                ]),
              )
            : t == null
                ? SkeletonGroup(
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: const [
                        SkeletonBox(height: 90, radius: 12),
                        SizedBox(height: 16),
                        SkeletonBox(height: 220, radius: 18),
                      ],
                    ),
                  )
                : t.points.isEmpty
                    ? Center(
                        child: Text(LabsCopy.trendLoadFailed,
                            style:
                                TextStyle(color: NotelColors.textSecondary)))
                    : _body(t)),
        ]),
      ),
    );
  }

  Widget _body(LabTrend t) {
    final latest = t.points.last;
    final unitsKey = latest.units.trim().toLowerCase();
    final chartable = [
      for (final p in t.points)
        if (p.resultNumeric != null && p.units.trim().toLowerCase() == unitsKey)
          p,
    ];
    final otherUnits = t.points
        .where((p) =>
            p.resultNumeric != null && p.units.trim().toLowerCase() != unitsKey)
        .length;
    final band = parsePrintedBand(latest.referenceInterval);
    final years = chartable.map((p) => p.drawDate.substring(0, 4)).toSet().toList()
      ..sort();
    final span = years.isEmpty
        ? ''
        : (years.length == 1 ? years.single : '${years.first}–${years.last}');

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        Text(t.analyteName,
            style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: NotelColors.textSecondary)),
        const SizedBox(height: 5),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 8,
          children: [
            Text(latest.resultLiteral,
                style: TextStyle(
                    fontSize: 42,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                    color: NotelColors.textPrimary)),
            if (latest.units.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(latest.units,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textSecondary)),
              ),
            if (latest.flag != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: LabFlagChip(latest.flag!, fontSize: 10),
              ),
          ],
        ),
        const SizedBox(height: 5),
        Text(
          LabsCopy.latestDraw(
              formatLabDate(latest.drawDate),
              latest.referenceInterval.isEmpty
                  ? null
                  : '${latest.referenceInterval}'
                      '${latest.units.isNotEmpty && !latest.referenceInterval.contains(latest.units) ? ' ${latest.units}' : ''}'),
          style: TextStyle(fontSize: 12.5, color: NotelColors.textSecondary),
        ),
        const SizedBox(height: 16),
        LabCard(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
          child: chartable.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(LabsCopy.trendNotNumeric,
                      style: TextStyle(
                          fontSize: 13, color: NotelColors.textSecondary)),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(LabsCopy.allDraws(span),
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1,
                                    color: NotelColors.textSecondary)),
                          ),
                          if (band != null)
                            Text(LabsCopy.shadedLegend,
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: NotelColors.success)),
                        ],
                      ),
                    ),
                    SizedBox(
                      height: 196,
                      width: double.infinity,
                      child: CustomPaint(
                        painter: LabTrendPainter(
                          points: chartable,
                          band: band,
                          lineColor: NotelColors.primary,
                          flaggedColor: NotelColors.warning,
                          bandColor: NotelColors.success,
                          gridColor: Colors.white.withValues(alpha: 0.06),
                          labelColor: NotelColors.textSecondary,
                          valueColor: NotelColors.textPrimary,
                          pointStroke: NotelColors.background,
                        ),
                      ),
                    ),
                    if (otherUnits > 0)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
                        child: Text(LabsCopy.otherUnitsNote(otherUnits),
                            style: TextStyle(
                                fontSize: 11.5,
                                color: NotelColors.textSecondary)),
                      ),
                  ],
                ),
        ),
        const LabSectionLabel(LabsCopy.drawsSection),
        LabRowsCard(rows: [
          for (final p in t.points.reversed) _DrawRow(p),
        ]),
        const LabsDisclaimer(),
      ],
    );
  }
}

class _DrawRow extends StatelessWidget {
  final LabTrendPoint p;
  const _DrawRow(this.p);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(formatLabDate(p.drawDate),
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: NotelColors.textPrimary)),
                  const SizedBox(height: 1),
                  Text(labReportTitle(p.reportPanelNames),
                      style: TextStyle(
                          fontSize: 11.5, color: NotelColors.textSecondary)),
                ],
              ),
            ),
            Text.rich(TextSpan(children: [
              TextSpan(
                  text: p.resultLiteral,
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: NotelColors.textPrimary)),
              if (p.units.isNotEmpty)
                TextSpan(
                    text: ' ${p.units}',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textSecondary)),
            ])),
            if (p.flag != null) ...[
              const SizedBox(width: 10),
              LabFlagChip(p.flag!, fontSize: 10),
            ],
          ],
        ),
      );
}

/// The lab's printed reference interval as drawable bounds, ONLY for
/// the simple printed forms: "a-b", ">a" / ">=a", "<b" / "<=b".
/// Anything else (multi-line, age bands, text) → null: no band is
/// drawn rather than a guessed one.
({double? low, double? high})? parsePrintedBand(String printed) {
  final t = printed.trim();
  if (t.isEmpty || t.contains('\n')) return null;
  final range =
      RegExp(r'^(-?\d+(?:\.\d+)?)\s*[-–]\s*(-?\d+(?:\.\d+)?)$').firstMatch(t);
  if (range != null) {
    final lo = double.parse(range.group(1)!);
    final hi = double.parse(range.group(2)!);
    if (hi <= lo) return null;
    return (low: lo, high: hi);
  }
  final gt = RegExp(r'^>\s*=?\s*(\d+(?:\.\d+)?)$').firstMatch(t);
  if (gt != null) return (low: double.parse(gt.group(1)!), high: null);
  final lt = RegExp(r'^<\s*=?\s*(\d+(?:\.\d+)?)$').firstMatch(t);
  if (lt != null) return (low: null, high: double.parse(lt.group(1)!));
  return null;
}

/// Even x spacing by draw order (the mock's layout); no smoothing, no
/// interpolation, no fitted line — straight segments between the
/// parsed points only.
class LabTrendPainter extends CustomPainter {
  final List<LabTrendPoint> points;
  final ({double? low, double? high})? band;
  final Color lineColor;
  final Color flaggedColor;
  final Color bandColor;
  final Color gridColor;
  final Color labelColor;
  final Color valueColor;
  final Color pointStroke;

  LabTrendPainter({
    required this.points,
    required this.band,
    required this.lineColor,
    required this.flaggedColor,
    required this.bandColor,
    required this.gridColor,
    required this.labelColor,
    required this.valueColor,
    required this.pointStroke,
  });

  static double _niceStep(double raw) {
    if (raw <= 0) return 1;
    final exp = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final f = raw / exp;
    final double nice =
        f <= 1 ? 1.0 : (f <= 2 ? 2.0 : (f <= 2.5 ? 2.5 : (f <= 5 ? 5.0 : 10.0)));
    return nice * exp;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    const left = 34.0, right = 10.0, top = 14.0, bottom = 28.0;
    final plotW = size.width - left - right;
    final plotH = size.height - top - bottom;

    final values = points.map((p) => p.resultNumeric!).toList();
    var maxV = values.reduce(math.max);
    final minV = values.reduce(math.min);
    final b = band;
    if (b != null) {
      if (b.high != null) maxV = math.max(maxV, b.high!);
      if (b.low != null) maxV = math.max(maxV, b.low!);
    }
    final yMin = minV >= 0 ? 0.0 : minV * 1.1;
    final step = _niceStep((maxV * 1.2 - yMin) / 4);
    final yMax = yMin + step * 4;
    double y(double v) => top + plotH * (1 - (v - yMin) / (yMax - yMin));
    double x(int i) => points.length == 1
        ? left + plotW / 2
        : left + plotW * (0.13 + 0.74 * i / (points.length - 1));

    TextPainter label(String s, Color c, double size, {FontWeight? w}) =>
        TextPainter(
          text: TextSpan(
              text: s,
              style: TextStyle(fontSize: size, color: c, fontWeight: w)),
          textDirection: TextDirection.ltr,
        )..layout();

    // Reference band (the lab's printed interval, as printed).
    if (b != null) {
      final yTop = b.high != null ? y(b.high!) : top;
      final yBot = b.low != null ? y(b.low!) : top + plotH;
      canvas.drawRect(Rect.fromLTRB(left, yTop, left + plotW, yBot),
          Paint()..color = bandColor.withValues(alpha: 0.09));
    }

    // Grid + y labels.
    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final v = yMin + step * i;
      final yy = y(v);
      canvas.drawLine(Offset(left, yy), Offset(left + plotW, yy), grid);
      final txt = v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
      final tp = label(txt, labelColor, 9.5);
      tp.paint(canvas, Offset(left - 6 - tp.width, yy - tp.height / 2));
    }

    // Area + line through the parsed points only.
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final o = Offset(x(i), y(values[i]));
      if (i == 0) {
        path.moveTo(o.dx, o.dy);
      } else {
        path.lineTo(o.dx, o.dy);
      }
    }
    if (points.length > 1) {
      final area = Path.from(path)
        ..lineTo(x(points.length - 1), top + plotH)
        ..lineTo(x(0), top + plotH)
        ..close();
      canvas.drawPath(area, Paint()..color = lineColor.withValues(alpha: 0.10));
      canvas.drawPath(
          path,
          Paint()
            ..color = lineColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round);
    }

    // Points (amber = flagged BY THE LAB), value + date labels.
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      final o = Offset(x(i), y(values[i]));
      canvas.drawCircle(o, 6.5, Paint()..color = pointStroke);
      canvas.drawCircle(
          o, 4.5, Paint()..color = p.flag != null ? flaggedColor : lineColor);
      final vt = label(p.resultLiteral, valueColor, 11, w: FontWeight.w700);
      vt.paint(canvas, Offset(o.dx - vt.width / 2, o.dy - 15 - vt.height));
      final dt = label(formatLabDateShort(p.drawDate), labelColor, 10.5);
      dt.paint(canvas, Offset(o.dx - dt.width / 2, size.height - dt.height - 4));
    }
  }

  @override
  bool shouldRepaint(covariant LabTrendPainter old) =>
      old.points != points || old.band != band;
}
