import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/features/tools/run_heat_map_geometry.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

enum _HeatRange {
  month('30 days', 30),
  season('90 days', 90),
  all('All time', null);

  const _HeatRange(this.label, this.days);
  final String label;
  final int? days;
}

Future<RunHeatMapGeometry> _backgroundHeatMap(List<HeatRoute> routes) =>
    compute(buildRunHeatMap, routes);

/// An owner's private map of saved GPS routes. No network tile provider,
/// Health Connect route read, community feed, or persisted derived data.
class RunHeatMapScreen extends StatefulWidget {
  const RunHeatMapScreen({
    super.key,
    required this.store,
    required this.owner,
    required this.verifyOwner,
    this.now = DateTime.now,
    this.calculate = _backgroundHeatMap,
  });

  final RunStore store;
  final String owner;
  final Future<bool> Function() verifyOwner;
  final DateTime Function() now;
  final Future<RunHeatMapGeometry> Function(List<HeatRoute>) calculate;

  @override
  State<RunHeatMapScreen> createState() => _RunHeatMapScreenState();
}

class _RunHeatMapScreenState extends State<RunHeatMapScreen>
    with WidgetsBindingObserver {
  _HeatRange _range = _HeatRange.season;
  RunHeatMapGeometry? _geometry;
  int _requests = 0;
  int _count = 0;
  int _total = 0;
  bool _loading = true;
  bool _failed = false;
  bool _foreground = true;
  late final int _ownerGeneration;

  bool get _bound =>
      _foreground &&
      widget.store.canAccessRoutes &&
      widget.store.ownerEmail == widget.owner &&
      widget.store.ownerGeneration == _ownerGeneration;

  @override
  void initState() {
    super.initState();
    _ownerGeneration = widget.store.ownerGeneration;
    widget.store.routeChanges.addListener(_routesChanged);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _requests++;
    widget.store.routeChanges.removeListener(_routesChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _routesChanged();
  }

  void _routesChanged() {
    // Do not render a prior geometry while permissions or a deletion settle.
    if (!mounted) return;
    _requests++;
    setState(() {
      _geometry = null;
      _count = 0;
      _total = 0;
      _failed = false;
      _loading = _bound;
    });
    if (_bound) unawaited(_reload());
  }

  Future<void> _reload() async {
    final request = ++_requests;
    bool current() => mounted && request == _requests && _bound;
    try {
      if (!_bound || !await widget.verifyOwner()) {
        if (mounted && request == _requests) setState(() => _loading = false);
        return;
      }
      if (!current()) return;
      final now = widget.now().toLocal();
      final days = _range.days;
      final start = days == null ? null :
          DateTime(now.year, now.month, now.day - days + 1).millisecondsSinceEpoch;
      final end = now.millisecondsSinceEpoch;
      final routes = <HeatRoute>[];
      var total = 0;
      for (final run in widget.store.runs) {
        if (run.startMs > end || (start != null && run.startMs < start) ||
            run.routeSegments.isEmpty) {
          continue;
        }
        total++;
        if (routes.length == heatRouteLimit) continue;
        routes.add([
          for (final segment in run.routeSegments)
            [for (final point in segment)
              (latitude: point.latitude, longitude: point.longitude)],
        ]);
      }
      final geometry = routes.isEmpty ? null : await widget.calculate(routes);
      if (!current()) return;
      if (!await widget.verifyOwner()) {
        if (current()) setState(() => _loading = false);
        return;
      }
      if (!current()) return;
      setState(() {
        _geometry = (geometry?.cells.isNotEmpty ?? false) ? geometry : null;
        _count = routes.length;
        _total = total;
        _loading = false;
      });
    } catch (_) {
      if (current()) setState(() { _failed = true; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final heat = _bound ? _geometry : null;
    final scheme = NotelColors.palette;
    return Scaffold(
      backgroundColor: scheme.background,
      appBar: AppBar(
        backgroundColor: scheme.background,
        title: Text('Personal heat map',
          style: TextStyle(fontWeight: FontWeight.w700, color: NotelColors.textPrimary)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Text('YOUR RUNS  /  ONLY YOU', style: TextStyle(
            color: NotelColors.primary, letterSpacing: 2, fontSize: 10,
            fontWeight: FontWeight.w800)),
          const SizedBox(height: 9),
          Text('Where you run most', style: TextStyle(
            fontSize: 26, color: NotelColors.textPrimary, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('See which stretches you’ve covered again and again.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13)),
          const SizedBox(height: 16),
          Wrap(spacing: 8, children: [
            for (final range in _HeatRange.values)
              ChoiceChip(
                label: Text(range.label),
                selected: _range == range,
                onSelected: (selected) {
                  if (!selected || _range == range) return;
                  _range = range;
                  _routesChanged();
                },
              ),
          ]),
          const SizedBox(height: 14),
          if (_loading && _bound)
            const SizedBox(height: 280, child: Center(child: CircularProgressIndicator()))
          else if (heat != null) ...[
            _MapCard(heat: heat, count: _count),
            if (_total > heatRouteLimit)
              Padding(padding: const EdgeInsets.only(top: 8),
                child: Text('Showing the newest $_count of $_total saved routes.',
                  style: TextStyle(color: NotelColors.textSecondary))),
          ] else
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: NotelColors.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: NotelColors.primary.withValues(alpha: .18)),
              ),
              child: Column(children: [
                Icon(Icons.route_outlined, size: 36, color: NotelColors.primary),
                const SizedBox(height: 12),
                Text(_failed ? 'Couldn’t draw the map' :
                  !_bound ? 'Heat map unavailable' : 'No saved routes in this range',
                  style: TextStyle(color: NotelColors.textPrimary,
                      fontWeight: FontWeight.w700, fontSize: 17)),
                const SizedBox(height: 8),
                Text(_failed ? 'Try loading the map again.' :
                  !_bound ? 'Open Runs from your current account to try again.' :
                  'Try a longer range, or import a workout and choose to keep its GPS route.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: NotelColors.textSecondary)),
                if (_failed)
                  TextButton(onPressed: _routesChanged, child: const Text('Retry')),
              ]),
            ),
          const SizedBox(height: 14),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.lock_outline, size: 16, color: NotelColors.textSecondary),
            const SizedBox(width: 8),
            Expanded(child: Text(
              'Only routes you kept on this device. No sharing or online maps.',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
            )),
          ]),
        ],
      ),
    );
  }
}

const _heatColors = [
  Color(0xff456dff), Color(0xff39d7cb), Color(0xffffcc6a), Color(0xffff646e),
];

class _MapCard extends StatelessWidget {
  const _MapCard({required this.heat, required this.count});
  final RunHeatMapGeometry heat;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(children: [
          Semantics(
            image: true,
            label: 'Private route density for $count saved routes, with north at the top. Warmer colors show more repeated stretches.',
            child: AspectRatio(
              aspectRatio: 1.06,
              child: CustomPaint(
                key: const ValueKey('personal_heat_map_canvas'),
                painter: _HeatPainter(heat),
              ),
            ),
          ),
          const Positioned(top: 12, right: 14, child: Column(children: [
            Icon(Icons.navigation_outlined, size: 19, color: Color(0xffc9c5ee)),
            Text('N', style: TextStyle(color: Color(0xffc9c5ee), fontSize: 11)),
          ])),
          Positioned(top: 13, left: 15, child: Container(
            decoration: BoxDecoration(
              color: const Color(0xff171627),
              borderRadius: BorderRadius.circular(40),
              border: Border.all(color: const Color(0xff39324d)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Text('$count saved ${count == 1 ? 'route' : 'routes'}',
              style: const TextStyle(color: Color(0xffd7d2f7), fontSize: 11,
                fontWeight: FontWeight.w600)),
          )),
        ]),
      ),
      const SizedBox(height: 12),
      Row(children: [
        Text('Less repeated', style: TextStyle(color: NotelColors.textSecondary, fontSize: 11)),
        const SizedBox(width: 10),
        Expanded(child: Container(height: 5, decoration: BoxDecoration(
          gradient: const LinearGradient(colors: _heatColors),
          borderRadius: BorderRadius.circular(20),
        ))),
        const SizedBox(width: 10),
        Text('More repeated', style: TextStyle(color: NotelColors.textSecondary, fontSize: 11)),
      ]),
    ]);
  }
}

class _HeatPainter extends CustomPainter {
  const _HeatPainter(this.heat);
  final RunHeatMapGeometry heat;

  Color _color(double t) {
    final n = (t * (_heatColors.length - 1)).clamp(0.0, 3.0);
    final i = n.floor();
    return i == 3 ? _heatColors.last : Color.lerp(_heatColors[i], _heatColors[i + 1],
        n - i)!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(bounds, Paint()..shader = const RadialGradient(
      radius: .73, colors: [Color(0xff211b36), Color(0xff0e1121)],
    ).createShader(bounds));
    final grid = Paint()..color = const Color(0xff29283d)..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 28) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y < size.height; y += 28) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final side = math.min(size.width, size.height) * .77;
    final origin = Offset((size.width - side) / 2, (size.height - side) / 2 + 10);
    final outline = Paint()
      ..color = const Color(0xff6056a1).withValues(alpha: .42)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final line in heat.traces) {
      final shape = Path();
      for (var i = 0; i < line.length; i++) {
        final p = line[i];
        final x = origin.dx + p.x * side;
        final y = origin.dy + p.y * side;
        if (i == 0) { shape.moveTo(x, y); } else { shape.lineTo(x, y); }
      }
      canvas.drawPath(shape, outline);
    }
    final unit = side / heatGridSize;
    Offset point(int index) => origin + Offset(
      (index % heatGridSize + .5) * unit, (index ~/ heatGridSize + .5) * unit,
    );
    final glow = Paint()..strokeCap = StrokeCap.round;
    final core = Paint()..strokeCap = StrokeCap.round;
    double weight(int visits) =>
        heat.peak <= 1 ? 0 : math.log(visits) / math.log(heat.peak);
    // Draw soft, uninterrupted strokes rather than independent grid dots.
    for (final edge in heat.edges) {
      final t = weight(edge.visits);
      final color = _color(t);
      glow
        ..color = color.withValues(alpha: .13 + .12 * t)
        ..strokeWidth = unit * (2.45 + 1.35 * t);
      canvas.drawLine(point(edge.start), point(edge.end), glow);
    }
    for (final edge in heat.edges) {
      final t = weight(edge.visits);
      core
        ..color = _color(t).withValues(alpha: .82 + .16 * t)
        ..strokeWidth = unit * (.66 + .45 * t);
      canvas.drawLine(point(edge.start), point(edge.end), core);
    }
    if (heat.edges.isEmpty) {
      for (final cell in heat.cells) {
        final center = point(cell.row * heatGridSize + cell.column);
        canvas.drawCircle(center, unit * .6, core..color = _heatColors.first);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HeatPainter oldDelegate) => oldDelegate.heat != heat;
}
