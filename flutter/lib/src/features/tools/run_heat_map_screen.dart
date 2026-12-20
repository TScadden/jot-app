import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/features/tools/run_heat_map_geometry.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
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
    this.basemapProvider,
    this.manageBasemap,
  });

  final RunStore store;
  final String owner;
  final Future<bool> Function() verifyOwner;
  final DateTime Function() now;
  final Future<RunHeatMapGeometry> Function(List<HeatRoute>) calculate;
  final RunBasemapProvider? basemapProvider;
  final Future<bool> Function(BuildContext)? manageBasemap;

  @override
  State<RunHeatMapScreen> createState() => _RunHeatMapScreenState();
}

class _RunHeatMapScreenState extends State<RunHeatMapScreen>
    with WidgetsBindingObserver {
  _HeatRange _range = _HeatRange.season;
  RunHeatMapGeometry? _geometry;
  RunVectorBasemap? _basemap;
  bool _loadingBasemap = false;
  bool _authorized = false;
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
      _basemap = null;
      _loadingBasemap = false;
      _authorized = false;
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
        if (mounted && request == _requests) {
          setState(() { _authorized = false; _loading = false; });
        }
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
        if (current()) setState(() { _authorized = false; _loading = false; });
        return;
      }
      if (!current()) return;
      final drawable = (geometry?.cells.isNotEmpty ?? false) ? geometry : null;
      final viewport = drawable?.viewport;
      final provider = widget.basemapProvider;
      setState(() {
        _geometry = drawable;
        _count = routes.length;
        _total = total;
        _authorized = true;
        _loading = false;
        _loadingBasemap = provider != null && viewport != null;
      });
      if (provider == null || viewport == null) return;
      // No network in the provider contract. Paint the route immediately
      // while the optional local region pack loads; a missing or broken
      // pack never blocks the screen or turns into imaginary streets.
      RunVectorBasemap? map;
      try {
        map = await provider.load(viewport).timeout(const Duration(seconds: 3));
      } catch (_) {
        map = null;
      }
      if (!current()) return;
      final allowed = await widget.verifyOwner();
      if (!current()) return;
      setState(() {
        _loadingBasemap = false;
        if (!allowed) {
          _authorized = false;
          _geometry = null;
          _count = 0;
          _total = 0;
          _basemap = null;
        } else {
          _basemap = map?.features.isNotEmpty == true ? map : null;
        }
      });
    } catch (_) {
      if (current()) {
        setState(() {
          _failed = true;
          _loading = false;
          _loadingBasemap = false;
          _geometry = null;
          _basemap = null;
        });
      }
    }
  }

  Future<void> _manageOfflineMaps() async {
    final manage = widget.manageBasemap;
    if (manage == null || !_bound || !await widget.verifyOwner() || !mounted) return;
    final changed = await manage(context);
    if (changed && mounted) _routesChanged();
  }

  @override
  Widget build(BuildContext context) {
    final heat = _bound && _authorized ? _geometry : null;
    final scheme = NotelColors.palette;
    return Scaffold(
      backgroundColor: scheme.background,
      appBar: AppBar(
        backgroundColor: scheme.background,
        title: Text('Personal heat map',
          style: TextStyle(fontWeight: FontWeight.w700, color: NotelColors.textPrimary)),
        actions: [
          if (widget.manageBasemap != null)
            IconButton(
              key: const ValueKey('heat_offline_maps'),
              tooltip: 'Offline maps',
              onPressed: _bound ? () => unawaited(_manageOfflineMaps()) : null,
              icon: const Icon(Icons.layers_outlined),
            ),
        ],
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
            _MapCard(heat: heat, count: _count, basemap: _basemap,
              loadingBasemap: _loadingBasemap),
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
                  (!_bound || !_authorized) ? 'Heat map unavailable' : 'No saved routes in this range',
                  style: TextStyle(color: NotelColors.textPrimary,
                      fontWeight: FontWeight.w700, fontSize: 17)),
                const SizedBox(height: 8),
                Text(_failed ? 'Try loading the map again.' :
                  (!_bound || !_authorized) ? 'Open Runs from your current account to try again.' :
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
  Color(0xff3767e9), Color(0xff00a8aa), Color(0xffe3981f), Color(0xffe34247),
];

class _MapCard extends StatelessWidget {
  const _MapCard({required this.heat, required this.count,
    required this.basemap, required this.loadingBasemap});
  final RunHeatMapGeometry heat;
  final int count;
  final RunVectorBasemap? basemap;
  final bool loadingBasemap;

  @override
  Widget build(BuildContext context) {
    final creditUrl = basemap?.attributionUrl;
    final credit = creditUrl == null || creditUrl.isEmpty
        ? null : Uri.tryParse(creditUrl);
    final creditAddress = credit == null || credit.host.isEmpty
        ? null : '${credit.host}${credit.path}';
    return Column(children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(children: [
          Semantics(
            image: true,
            label: 'Private route density for $count saved routes, with north at the top. Warmer colors show more repeated stretches.',
            child: AspectRatio(
              aspectRatio: heatMapAspectRatio,
              child: CustomPaint(
                key: const ValueKey('personal_heat_map_canvas'),
                painter: _HeatPainter(heat, basemap),
              ),
            ),
          ),
          const Positioned(top: 12, right: 14, child: Column(children: [
            Icon(Icons.navigation_outlined, size: 19, color: Color(0xff343b49)),
            Text('N', style: TextStyle(color: Color(0xff343b49), fontSize: 11)),
          ])),
          Positioned(top: 13, left: 15, child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: .95),
              borderRadius: BorderRadius.circular(40),
              border: Border.all(color: const Color(0xffd8dbe1)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Text('$count saved ${count == 1 ? 'route' : 'routes'}',
              style: const TextStyle(color: Color(0xff363d4a), fontSize: 11,
                fontWeight: FontWeight.w600)),
          )),
        ]),
      ),
      Align(alignment: Alignment.centerLeft, child: Padding(
        padding: const EdgeInsets.only(left: 2, top: 8),
        child: Text(basemap?.attribution ?? (loadingBasemap
          ? 'Loading offline map…' : 'Route only · no offline street map here'),
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 11)),
      )),
      if (creditAddress != null)
        Align(alignment: Alignment.centerLeft, child: Padding(
          padding: const EdgeInsets.only(left: 2, top: 2),
          child: Text(creditAddress,
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 10)),
        )),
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
  const _HeatPainter(this.heat, this.basemap);
  final RunHeatMapGeometry heat;
  final RunVectorBasemap? basemap;

  Color _color(double t) {
    final n = (t * (_heatColors.length - 1)).clamp(0.0, 3.0);
    final i = n.floor();
    return i == 3 ? _heatColors.last : Color.lerp(_heatColors[i], _heatColors[i + 1],
        n - i)!;
  }

  void _paintStreets(Canvas canvas, Size size) {
    final base = basemap;
    final viewport = heat.viewport;
    if (base == null || viewport == null) {
      final grid = Paint()..color = const Color(0xffe1e4e7)..strokeWidth = .75;
      for (var x = 0.0; x < size.width; x += 35) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
      }
      for (var y = 0.0; y < size.height; y += 35) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
      }
      return;
    }
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // Layer order is independent of the source pack ordering.
    const paintOrder = [RunVectorKind.park, RunVectorKind.water,
      RunVectorKind.building, RunVectorKind.path, RunVectorKind.street,
      RunVectorKind.mainRoad];
    Path shape(RunVectorFeature feature) {
      final path = Path()..fillType = PathFillType.evenOdd;
      for (final ring in [feature.points, ...feature.holes]) {
        for (var i = 0; i < ring.length; i++) {
          final p = viewport.project(ring[i]);
          final x = p.x * size.width;
          final y = p.y * size.height;
          if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
        }
        if (feature.closed) path.close();
      }
      return path;
    }
    for (final kind in paintOrder) {
      for (final feature in base.features) {
        if (feature.kind != kind || feature.points.length < 2) continue;
        final path = shape(feature);
        if (feature.closed && (kind == RunVectorKind.park || kind == RunVectorKind.water ||
            kind == RunVectorKind.building)) {
          paint
            ..style = PaintingStyle.fill
            ..color = switch (kind) {
              RunVectorKind.park => const Color(0xffe5ede0),
              RunVectorKind.water => const Color(0xffddebf4),
              _ => const Color(0xffe2e5e8),
            };
          canvas.drawPath(path, paint);
          continue;
        }
        if (kind != RunVectorKind.path && kind != RunVectorKind.street &&
            kind != RunVectorKind.mainRoad) {
          continue;
        }
        final major = kind == RunVectorKind.mainRoad;
        final foot = kind == RunVectorKind.path;
        paint
          ..style = PaintingStyle.stroke
          ..color = foot ? const Color(0xffcbd1c8) : const Color(0xffcfd3d8)
          ..strokeWidth = major ? 6 : (foot ? 1.5 : 3.6);
        canvas.drawPath(path, paint);
        if (!foot) {
          paint
            ..color = Colors.white
            ..strokeWidth = major ? 4.4 : 2.4;
          canvas.drawPath(path, paint);
        }
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(bounds, Paint()..color = const Color(0xfff2f3f4));
    canvas.save();
    canvas.clipRect(bounds);
    _paintStreets(canvas, size);
    final outline = Paint()
      ..color = const Color(0xff40486b).withValues(alpha: .20)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final line in heat.traces) {
      final shape = Path();
      for (var i = 0; i < line.length; i++) {
        final p = line[i];
        final x = p.x * size.width;
        final y = p.y * size.height;
        if (i == 0) { shape.moveTo(x, y); } else { shape.lineTo(x, y); }
      }
      canvas.drawPath(shape, outline);
    }
    final unit = math.min(size.width, size.height) / heatGridSize;
    Offset point(int index) => Offset(
      (index % heatGridSize + .5) * size.width / heatGridSize,
      (index ~/ heatGridSize + .5) * size.height / heatGridSize,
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
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HeatPainter oldDelegate) =>
      oldDelegate.heat != heat || oldDelegate.basemap != basemap;
}
