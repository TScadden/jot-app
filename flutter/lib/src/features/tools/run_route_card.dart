import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

import 'run_offline_map_dialog.dart';
import 'run_vector_basemap.dart';

/// A private, local route: an installed offline map is optional.
class RunRouteCard extends StatefulWidget {
  final List<List<RunRoutePoint>> segments;
  final Future<bool> Function()? verifyOwner;
  final RunBasemapProvider? provider;

  const RunRouteCard({
    super.key,
    required this.segments,
    this.verifyOwner,
    this.provider,
  });

  @override
  State<RunRouteCard> createState() => _RunRouteCardState();
}

class _RunRouteCardState extends State<RunRouteCard>
    with WidgetsBindingObserver {
  bool _visible = false;
  int _request = 0;
  double? _aspect;
  RunVectorBasemap? _map;
  RunMapViewport? _viewport;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant RunRouteCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segments != widget.segments ||
        oldWidget.provider != widget.provider) {
      _request++;
      _map = null;
      _visible = false;
      _scheduleLoad();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _scheduleLoad();
    if (state == AppLifecycleState.paused) {
      _request++;
      setState(() => _visible = false);
    }
  }

  void _scheduleLoad() {
    final request = ++_request;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && request == _request) _load(request);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<bool> _allowed() async {
    try {
      return await widget.verifyOwner?.call() ?? true;
    } catch (_) {
      return false;
    }
  }

  Iterable<RunMapCoordinate> get _coordinates =>
      widget.segments.expand((segment) => segment).map(
          (p) => (latitude: p.latitude, longitude: p.longitude));

  Future<void> _load(int request) async {
    final aspect = _aspect;
    if (aspect == null) return;
    if (!await _allowed()) {
      if (mounted && request == _request) {
        setState(() { _visible = false; _map = null; });
      }
      return;
    }
    if (!mounted || request != _request) return;
    setState(() => _visible = true);
    final viewport = RunMapViewport.fit(_coordinates, aspectRatio: aspect);
    final provider = widget.provider ?? LocalRunBasemapProvider.instance;
    RunVectorBasemap? map;
    try {
      map = await provider.load(viewport);
    } catch (_) {
      // An absent or unreadable pack must not hide the GPS outline.
    }
    if (!mounted || request != _request) return;
    final allowed = await _allowed();
    if (!mounted || request != _request) return;
    setState(() {
      _visible = allowed;
      _viewport = viewport;
      _map = allowed ? map : null;
    });
  }

  Future<void> _open() async {
    final allowed = await _allowed();
    if (!mounted) return;
    if (!allowed) {
      setState(() { _visible = false; _map = null; });
      return;
    }
    await showDialog<bool>(
      context: context,
      builder: (context) => _RouteMapDialog(
        segments: widget.segments,
        aspect: _aspect ?? 1.8,
        map: _map,
        viewport: _viewport,
        verifyOwner: _allowed,
        manage: widget.provider == null,
      ),
    );
    if (mounted) _scheduleLoad();
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: NotelColors.surface,
          border: Border.all(color: NotelColors.cardBorder),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.route, color: NotelColors.primary),
                const SizedBox(width: 8),
                Text('GPS route', style: TextStyle(
                  fontSize: 17, fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary,
                )),
                const Spacer(),
                Icon(Icons.lock_outline, size: 16, color: NotelColors.textSecondary),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 190,
              width: double.infinity,
              child: LayoutBuilder(builder: (context, constraints) {
                final aspect = constraints.maxWidth / 190;
                if (aspect > 0 && aspect.isFinite && _aspect != aspect) {
                  _aspect = aspect;
                  _scheduleLoad();
                }
                if (!_visible) return const SizedBox.expand();
                return Semantics(
                  button: true,
                  container: true,
                  label: 'Expand GPS route',
                  child: InkWell(
                    key: const ValueKey('expand-gps-route'),
                    onTap: _open,
                    child: _RoutePlot(
                      segments: widget.segments,
                      map: _map, viewport: _viewport,
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 8),
            Text('Recorded path · private on this device',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
            Text(_map?.attribution ?? 'Route outline, not a street map.',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
          ],
        ),
      );
}

class _RouteMapDialog extends StatefulWidget {
  const _RouteMapDialog({
    required this.segments, required this.aspect, required this.map,
    required this.viewport, required this.verifyOwner, required this.manage,
  });

  final List<List<RunRoutePoint>> segments;
  final double aspect;
  final RunVectorBasemap? map;
  final RunMapViewport? viewport;
  final Future<bool> Function() verifyOwner;
  final bool manage;

  @override
  State<_RouteMapDialog> createState() => _RouteMapDialogState();
}

class _RouteMapDialogState extends State<_RouteMapDialog>
    with WidgetsBindingObserver {
  final _transform = TransformationController();
  late RunVectorBasemap? _map = widget.map;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _recheck();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _transform.dispose();
    super.dispose();
  }

  Future<void> _recheck() async {
    final allowed = await widget.verifyOwner();
    if (mounted) setState(() => _visible = allowed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _recheck();
    if (state == AppLifecycleState.paused) setState(() => _visible = false);
  }

  Future<void> _manage() async {
    if (!await widget.verifyOwner() || !mounted) {
      if (mounted) setState(() => _visible = false);
      return;
    }
    final viewport = widget.viewport;
    final changed = await manageOfflineRunMap(context);
    if (!mounted) return;
    if (changed) {
      final map = viewport == null
          ? null
          : await LocalRunBasemapProvider.instance.load(viewport);
      final allowed = mounted && await widget.verifyOwner();
      if (mounted) setState(() { _visible = allowed; _map = map; });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('GPS route'),
    content: SizedBox(
      width: 520,
      child: !_visible
          ? const Text('Route unavailable.')
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: widget.aspect,
                  child: InteractiveViewer(
                    transformationController: _transform,
                    minScale: 1, maxScale: 6,
                    child: _RoutePlot(segments: widget.segments,
                      map: _map, viewport: widget.viewport),
                  ),
                ),
                const SizedBox(height: 8),
                if (_map case final map?) ...[
                  Text(map.attribution),
                  SelectableText(map.attributionUrl),
                ] else
                  const Text('Route outline, not a street map.'),
                if (widget.manage)
                  TextButton(onPressed: _manage,
                    child: const Text('Manage offline map')),
              ],
            ),
    ),
    actions: [
      if (_visible)
        TextButton(
          onPressed: () => _transform.value = Matrix4.identity(),
          child: const Text('Reset view'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Done'),
      ),
    ],
  );
}

class _RoutePlot extends StatelessWidget {
  const _RoutePlot({required this.segments, this.map, this.viewport});
  final List<List<RunRoutePoint>> segments;
  final RunVectorBasemap? map;
  final RunMapViewport? viewport;

  @override
  Widget build(BuildContext context) {
    final base = map;
    final bounds = viewport;
    if (base == null || bounds == null) return RunRouteTrace(segments: segments);
    return Semantics(
      label: 'Recorded GPS route on an offline street map',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: RepaintBoundary(
          child: CustomPaint(
            painter: RunOfflineRoutePainter(base, bounds, segments),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

class RunOfflineRoutePainter extends CustomPainter {
  RunOfflineRoutePainter(this.map, this.bounds, this.segments);
  final RunVectorBasemap map;
  final RunMapViewport bounds;
  final List<List<RunRoutePoint>> segments;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRect(rect);
    canvas.drawRect(rect, Paint()..color = const Color(0xfff7f8fa));
    Offset project(RunMapCoordinate point) {
      final p = bounds.project(point);
      return Offset(p.x * size.width, p.y * size.height);
    }
    final paint = Paint()..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    void ring(Path path, Iterable<RunMapCoordinate> items, {required bool closed}) {
      var first = true;
      for (final item in items) {
        final p = project(item);
        if (first) {
          path.moveTo(p.dx, p.dy);
          first = false;
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      if (closed && !first) path.close();
    }
    const layers = [
      RunVectorKind.park, RunVectorKind.water, RunVectorKind.building,
      RunVectorKind.path, RunVectorKind.street, RunVectorKind.mainRoad,
    ];
    for (final kind in layers) {
      for (final feature in map.features.where((f) => f.kind == kind)) {
        final path = Path()..fillType = PathFillType.evenOdd;
        ring(path, feature.points, closed: feature.closed);
        for (final hole in feature.holes) {
          ring(path, hole, closed: true);
        }
        if (kind == RunVectorKind.water || kind == RunVectorKind.park ||
            kind == RunVectorKind.building) {
          if (!feature.closed) continue;
          paint.style = PaintingStyle.fill;
          paint.color = switch (kind) {
            RunVectorKind.water => const Color(0xffd8e8f4),
            RunVectorKind.park => const Color(0xffe0eee4),
            _ => const Color(0xffe4e8ef),
          };
          canvas.drawPath(path, paint);
          continue;
        }
        final width = switch (kind) {
          RunVectorKind.mainRoad => 4.5,
          RunVectorKind.street => 2.7,
          _ => 1.4,
        };
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = width + 1.2
          ..color = const Color(0xffd5dae3);
        canvas.drawPath(path, paint);
        paint
          ..strokeWidth = width
          ..color = Colors.white;
        canvas.drawPath(path, paint);
      }
    }
    Offset? first;
    Offset? last;
    const purple = Color(0xff7750ed);
    for (final segment in segments) {
      final points = segment
          .where((p) => p.latitude.isFinite && p.longitude.isFinite &&
              p.latitude.abs() <= 90 && p.longitude.abs() <= 180)
          .map((p) => project((latitude: p.latitude, longitude: p.longitude)))
          .toList(growable: false);
      if (points.length < 2) continue;
      first ??= points.first;
      last = points.last;
      final path = _roundedPath(points);
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.5
        ..color = Colors.white;
      canvas.drawPath(path, paint);
      paint
        ..strokeWidth = 4
        ..color = purple;
      canvas.drawPath(path, paint);
    }
    if (first != null && last != null) {
      paint..style = PaintingStyle.fill..color = Colors.white;
      canvas.drawCircle(first, 5, paint);
      canvas.drawCircle(last, 5, paint);
      paint.color = const Color(0xff16a47a);
      canvas.drawCircle(first, 3.4, paint);
      paint.color = purple;
      canvas.drawCircle(last, 3.4, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant RunOfflineRoutePainter old) =>
      old.map != map || old.bounds != bounds || old.segments != segments;
}

class RunRouteTrace extends StatelessWidget {
  final List<List<RunRoutePoint>> segments;
  final bool share;
  const RunRouteTrace({super.key, required this.segments, this.share = false});

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Recorded GPS route outline',
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _RunRoutePainter(
              segments,
              share ? const Color(0xFFADA1FF) : NotelColors.primary,
              share ? const Color(0xFF35334D) : NotelColors.cardBorder,
              showEndpoints: !share,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      );
}

class _RunRoutePainter extends CustomPainter {
  final List<List<RunRoutePoint>> segments;
  final Color tint;
  final Color grid;
  final bool showEndpoints;
  _RunRoutePainter(this.segments, this.tint, this.grid, {required this.showEndpoints});

  @override
  void paint(Canvas canvas, Size size) {
    final clean = segments.map((segment) => segment.where((p) =>
        p.latitude.isFinite && p.longitude.isFinite &&
        p.latitude.abs() <= 90 && p.longitude.abs() <= 180).toList())
        .where((segment) => segment.length > 1).toList();
    if (clean.isEmpty || size.width < 32 || size.height < 32) return;
    final anchor = clean.first.first;
    final lonScale = math.max(0.0001, math.cos(anchor.latitude * math.pi / 180));
    // Relative projection including routes across the antimeridian.
    final paths = clean.map((segment) => segment.map((point) {
      final lon = ((point.longitude - anchor.longitude + 540) % 360) - 180;
      return Offset(lon * lonScale, -(point.latitude - anchor.latitude));
    }).toList()).toList();
    final all = paths.expand((segment) => segment).toList();
    final minX = all.map((p) => p.dx).reduce(math.min);
    final maxX = all.map((p) => p.dx).reduce(math.max);
    final minY = all.map((p) => p.dy).reduce(math.min);
    final maxY = all.map((p) => p.dy).reduce(math.max);
    final w = math.max(maxX - minX, 0.0000001);
    final h = math.max(maxY - minY, 0.0000001);
    final scale = math.min((size.width - 30) / w, (size.height - 30) / h);
    Offset project(Offset p) => Offset(
      size.width / 2 + (p.dx - (minX + maxX) / 2) * scale,
      size.height / 2 + (p.dy - (minY + maxY) / 2) * scale);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (showEndpoints) {
      final gridPaint = Paint()..color = grid.withValues(alpha: 0.4)..strokeWidth = 1;
      for (double x = 0; x <= size.width; x += 30) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
      }
      for (double y = 0; y <= size.height; y += 30) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
      }
    }
    final line = Paint()
      ..color = tint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final segment in paths) {
      final projected = segment.map(project).toList();
      final path = _roundedPath(projected);
      if (!showEndpoints) {
        canvas.drawPath(path, Paint()
          ..color = Colors.black38
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
      }
      canvas.drawPath(path, line);
    }
    if (showEndpoints) {
      canvas.drawCircle(project(paths.first.first), 5, Paint()..color = const Color(0xFF52D49A));
      canvas.drawCircle(project(paths.last.last), 5, Paint()..color = tint);
      canvas.drawCircle(project(paths.last.last), 3, Paint()..color = Colors.white);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RunRoutePainter oldDelegate) =>
      oldDelegate.segments != segments || oldDelegate.tint != tint ||
      oldDelegate.grid != grid || oldDelegate.showEndpoints != showEndpoints;
}

// Round only the joins in display-space. The original coordinates are
// never modified; each curve stays between the neighboring samples with
// a bounded corner radius, preserving turns and segment gaps.
Path _roundedPath(List<Offset> points) {
  final path = Path();
  if (points.length < 2) return path;
  final closed = points.length > 3 && points.first == points.last;
  final vertices = closed ? points.sublist(0, points.length - 1) : points;
  if (!closed) path.moveTo(vertices.first.dx, vertices.first.dy);
  final start = closed ? 0 : 1;
  final end = closed ? vertices.length : vertices.length - 1;
  for (var i = start; i < end; i++) {
    final previous = vertices[(i - 1 + vertices.length) % vertices.length];
    final corner = vertices[i];
    final next = vertices[(i + 1) % vertices.length];
    final incoming = previous - corner;
    final outgoing = next - corner;
    final a = incoming.distance;
    final b = outgoing.distance;
    if (a < 0.1 || b < 0.1) {
      if (closed && i == 0) {
        path.moveTo(corner.dx, corner.dy);
      } else {
        path.lineTo(corner.dx, corner.dy);
      }
      continue;
    }
    final radius = math.min(7.0, math.min(a, b) * 0.30);
    final before = corner + incoming * (radius / a);
    final after = corner + outgoing * (radius / b);
    if (closed && i == 0) {
      path.moveTo(before.dx, before.dy);
    } else {
      path.lineTo(before.dx, before.dy);
    }
    path.quadraticBezierTo(corner.dx, corner.dy, after.dx, after.dy);
  }
  if (closed) {
    path.close();
  } else {
    path.lineTo(points.last.dx, points.last.dy);
  }
  return path;
}
