import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_export.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';

typedef RunFlyoverStat = (String, String);

class RunFlyoverScene {
  const RunFlyoverScene._(this.trace, this._layers, this.attribution, this.attributionUrl);
  final List<List<Offset>> trace;
  final List<_Layer> _layers;
  final String? attribution;
  final String? attributionUrl;

  bool get hasVectorMap => _layers.isNotEmpty;
  String get mapLabel => hasVectorMap ? 'Offline vector map' : 'Route only · No map imagery';

  static RunMapViewport? viewport(List<List<RunRoutePoint>> route) =>
      RunMapViewport.fit(route.expand((segment) => segment).where(_valid)
          .map((p) => (latitude: p.latitude, longitude: p.longitude)), padding: .21);

  /// Prepare one local projection for both the GPS trace and the source's
  /// actual vector features. Export works with this projected scene only.
  static RunFlyoverScene? prepare(List<List<RunRoutePoint>> route, {
    RunMapViewport? viewport,
    RunVectorBasemap? basemap,
  }) {
    var remaining = 1024;
    final clean = <List<RunRoutePoint>>[];
    for (final segment in route.take(512)) {
      if (remaining <= 1) break;
      final points = segment.where(_valid).take(remaining).toList();
      remaining -= points.length;
      if (points.length > 1) clean.add(points);
    }
    if (clean.isEmpty) return null;
    final anchor = clean.first.first;
    final lonScale = math.max(.0001, math.cos(anchor.latitude * math.pi / 180));

    Offset flat(RunMapCoordinate p) {
      final lon = ((p.longitude - anchor.longitude + 540) % 360) - 180;
      return Offset(lon * lonScale, -(p.latitude - anchor.latitude));
    }
    final view = viewport;
    final all = clean.expand((s) => s)
        .map((p) => (latitude: p.latitude, longitude: p.longitude));
    late final Offset Function(RunMapCoordinate) project;
    if (view != null) {
      final extentX = (view.eastUnwrapped - view.westUnwrapped) * lonScale;
      final extentY = view.north - view.south;
      final extent = math.max(extentX, extentY);
      if (extent <= 0) return null;
      project = (coordinate) {
        final p = view.project(coordinate);
        return Offset((p.x - .5) * extentX / extent, (p.y - .5) * extentY / extent);
      };
    } else {
      final p = all.map(flat).toList();
      final minX = p.map((pt) => pt.dx).reduce(math.min);
      final maxX = p.map((pt) => pt.dx).reduce(math.max);
      final minY = p.map((pt) => pt.dy).reduce(math.min);
      final maxY = p.map((pt) => pt.dy).reduce(math.max);
      final extent = math.max(maxX - minX, maxY - minY);
      if (extent <= 0) return null;
      final center = Offset((minX + maxX) / 2, (minY + maxY) / 2);
      project = (coordinate) => (flat(coordinate) - center) / extent;
    }
    final path = clean.map((s) => s.map((p) =>
      project((latitude: p.latitude, longitude: p.longitude))).toList()).toList();
    if (!path.any((s) => s.any((p) => (p - s.first).distance > .00001))) return null;

    final layers = <_Layer>[];
    if (view != null && basemap != null) {
      const quota = <RunVectorKind, int>{
        RunVectorKind.park: 64, RunVectorKind.water: 64, RunVectorKind.street: 320,
        RunVectorKind.mainRoad: 96, RunVectorKind.path: 96, RunVectorKind.building: 260,
      };
      final rendered = <RunVectorKind, int>{};
      for (final f in basemap.features) {
        final count = rendered[f.kind] ?? 0;
        // Skip over-budget geometry rather than truncating a real polygon.
        if (count >= quota[f.kind]! || f.points.length > 256 || f.points.length < 2 ||
            f.holes.length > 12 || f.holes.any((h) => h.length > 256)) {
          continue;
        }
        final exterior = f.points.map(project).toList();
        if (exterior.any((p) => !p.isFinite)) continue;
        final holes = f.holes.map((h) => h.map(project).toList()).toList();
        if (holes.any((h) => h.any((p) => !p.isFinite))) continue;
        layers.add(_Layer(f.kind, exterior, holes, f.closed, f.heightMeters));
        rendered[f.kind] = count + 1;
      }
      layers.sort((a, b) => a.kind.index.compareTo(b.kind.index));
    }
    return RunFlyoverScene._(path, layers,
      layers.isNotEmpty ? basemap?.attribution : null,
      layers.isNotEmpty ? basemap?.attributionUrl : null);
  }

  static bool _valid(RunRoutePoint p) => p.latitude.isFinite && p.longitude.isFinite &&
      p.latitude.abs() <= 90 && p.longitude.abs() <= 180;
}

class _Layer {
  const _Layer(this.kind, this.points, this.holes, this.closed, this.heightMeters);
  final RunVectorKind kind;
  final List<Offset> points;
  final List<List<Offset>> holes;
  final bool closed;
  final double? heightMeters;
}

class RunFlyoverScenePainter extends CustomPainter {
  const RunFlyoverScenePainter(this.scene, this.progress, {required this.showMap});
  final RunFlyoverScene scene;
  final double progress;
  final bool showMap;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.save();
    canvas.clipRect(box);
    canvas.drawRect(box, Paint()..shader = const LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0xFFF7F8FB), Color(0xFFEAEDF2), Color(0xFFF8F8FC)],
    ).createShader(box));
    final yaw = -.60 + progress * 1.08;
    final c = math.cos(yaw), s = math.sin(yaw);
    Offset project(Offset v, [double lift = 0]) {
      final rx = c * v.dx - s * v.dy;
      final ry = s * v.dx + c * v.dy;
      final zoom = 1 / math.max(.32, 1 + ry * .37);
      return Offset(size.width * .5 + rx * size.width * .82 * zoom,
        size.height * .55 + (ry * size.height * .62 - lift) * zoom);
    }

    if (showMap && scene.hasVectorMap) {
      for (final feature in scene._layers) {
        final isBuilding = feature.kind == RunVectorKind.building;
        // Only source-measured/tagged building heights can lift the footprint.
        final lift = isBuilding && feature.heightMeters != null
            ? math.min(size.width * .065, feature.heightMeters! * size.width * .00065)
            : 0.0;
        final path = Path()..fillType = PathFillType.evenOdd;
        void ring(List<Offset> points) {
          final first = project(points.first, lift);
          path.moveTo(first.dx, first.dy);
          for (final point in points.skip(1)) {
            final p = project(point, lift);
            path.lineTo(p.dx, p.dy);
          }
          if (feature.closed) path.close();
        }
        ring(feature.points);
        for (final hole in feature.holes.where((h) => h.length >= 3)) { ring(hole); }
        switch (feature.kind) {
          case RunVectorKind.park:
            if (feature.closed) canvas.drawPath(path, Paint()..color = const Color(0xFFE0EBE3));
          case RunVectorKind.water:
            if (feature.closed) canvas.drawPath(path, Paint()..color = const Color(0xFFDCE8F1));
          case RunVectorKind.street:
          case RunVectorKind.mainRoad:
          case RunVectorKind.path:
            final width = switch (feature.kind) {
              RunVectorKind.mainRoad => size.width * .018,
              RunVectorKind.street => size.width * .009,
              _ => size.width * .004,
            };
            canvas.drawPath(path, _brush(const Color(0xFFDDE0E7), width + size.width * .005));
            canvas.drawPath(path, _brush(Colors.white, width));
          case RunVectorKind.building:
            if (!feature.closed) break;
            if (lift > 0) {
              for (var i = 0; i < feature.points.length; i++) {
                final a = feature.points[i], b = feature.points[(i + 1) % feature.points.length];
                final side = Path()
                  ..addPolygon([project(a), project(b), project(b, lift), project(a, lift)], true);
                canvas.drawPath(side, Paint()..color = const Color(0xFFD6D9E1));
              }
            }
            canvas.drawPath(path, Paint()..color = const Color(0xFFF8F9FB));
            canvas.drawPath(path, _brush(const Color(0xFFD9DCE4), size.width * .0025));
        }
      }
    } else {
      final grid = _brush(const Color(0xFFDCE0EA), size.width * .0025);
      for (var i = -5; i <= 5; i++) {
        final v = i / 7;
        canvas.drawLine(project(Offset(v, -.72)), project(Offset(v, .72)), grid);
        canvas.drawLine(project(Offset(-.72, v)), project(Offset(.72, v)), grid);
      }
    }

    final lengths = scene.trace.map((s) {
      var n = 0.0;
      for (var i = 1; i < s.length; i++) { n += (s[i] - s[i - 1]).distance; }
      return n;
    }).toList();
    final target = lengths.fold(0.0, (a, b) => a + b) * progress;
    var travelled = 0.0;
    final lift = size.width * .025;
    final routeWidth = size.width * .012;
    Offset? runner;
    for (var g = 0; g < scene.trace.length; g++) {
      final route = scene.trace[g];
      final first = project(route.first, lift);
      final outline = _softened(route.map((p) => project(p, lift)).toList(), size);
      canvas.drawPath(outline.shift(Offset(0, size.width * .009)), _brush(const Color(0x446946B6), routeWidth));
      canvas.drawPath(outline, _brush(const Color(0xFFBCACE6), routeWidth));
      if (travelled <= target) {
        final progressPath = <Offset>[first];
        var subtotal = travelled;
        runner = first;
        for (var i = 1; i < route.length; i++) {
          final length = (route[i] - route[i - 1]).distance;
          final fraction = length == 0 ? 1.0 : ((target - subtotal) / length).clamp(0.0, 1.0).toDouble();
          final current = project(Offset.lerp(route[i - 1], route[i], fraction)!, lift);
          progressPath.add(current);
          runner = current;
          subtotal += length;
          if (fraction < 1) break;
        }
        final trace = _softened(progressPath, size);
        canvas.drawPath(trace, _brush(Colors.white, routeWidth * 1.5));
        canvas.drawPath(trace, _brush(const Color(0xFF7445D5), routeWidth));
      }
      travelled += lengths[g];
    }
    final start = project(scene.trace.first.first, lift);
    canvas.drawCircle(start, size.width * .011, Paint()..color = const Color(0xFF459C81));
    if (runner != null) {
      canvas.drawCircle(runner, size.width * .030, Paint()..color = const Color(0x337B4EC9));
      canvas.drawCircle(runner, size.width * .017, Paint()..color = Colors.white);
      canvas.drawCircle(runner, size.width * .011, Paint()..color = const Color(0xFF7546D6));
    }
    canvas.restore();
  }

  Paint _brush(Color color, double width) => Paint()
    ..color = color..strokeWidth = width..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round..style = PaintingStyle.stroke;

  Path _softened(List<Offset> points, Size size) {
    final first = points.first;
    final path = Path()..moveTo(first.dx, first.dy);
    for (var i = 1; i < points.length - 1; i++) {
      final corner = points[i];
      final incoming = points[i - 1] - corner;
      final outgoing = points[i + 1] - corner;
      final a = incoming.distance, b = outgoing.distance;
      if (a < .1 || b < .1) continue;
      final radius = math.min(size.width * .028, math.min(a, b) * .27);
      final before = corner + incoming * (radius / a);
      final next = corner + outgoing * (radius / b);
      path.lineTo(before.dx, before.dy);
      path.quadraticBezierTo(corner.dx, corner.dy, next.dx, next.dy);
    }
    final last = points.last;
    return path..lineTo(last.dx, last.dy);
  }

  @override
  bool shouldRepaint(RunFlyoverScenePainter old) =>
      !identical(old.scene, scene) || old.progress != progress || old.showMap != showMap;
}

/// 9:16 export composition: no UI screenshot, path metadata, run title,
/// date or account details. Only the rendered view and the displayed stats.
Future<Uint8List> renderRunFlyoverVideoFrame({
  required RunFlyoverScene scene,
  required bool showMap,
  required List<RunFlyoverStat> stats,
  required double progress,
}) async {
  const width = runFlyoverVideoWidth;
  const height = runFlyoverVideoHeight;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 720, 1280), Paint()..color = const Color(0xFFF9F9FC));
  void text(String value, Offset at, double size, Color color, {
    FontWeight weight = FontWeight.w600, double max = 640,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: value, style: TextStyle(fontSize: size, fontWeight: weight, color: color)),
      maxLines: 1, ellipsis: '…', textDirection: TextDirection.ltr,
    )..layout(maxWidth: max);
    painter.paint(canvas, at);
    painter.dispose();
  }
  const ink = Color(0xFF221C2C), muted = Color(0xFF5E566D), purple = Color(0xFF7546D6);
  text('TABS', const Offset(42, 60), 28, purple, weight: FontWeight.w800);
  text('Route animation', const Offset(42, 106), 56, ink, weight: FontWeight.w800);
  final map = showMap && scene.hasVectorMap;
  text(map ? 'Offline vector map' : 'Route only · No map imagery', const Offset(44, 188), 24, muted);
  const mapBox = Rect.fromLTWH(34, 254, 652, 648);
  canvas.save();
  canvas.clipRRect(RRect.fromRectAndRadius(mapBox, const Radius.circular(30)));
  canvas.translate(mapBox.left, mapBox.top);
  RunFlyoverScenePainter(scene, progress, showMap: showMap).paint(canvas, mapBox.size);
  canvas.restore();

  final y = map ? 968.0 : 930.0;
  if (map) {
    text(scene.attribution ?? '', const Offset(44, 911), 19, muted);
    final url = scene.attributionUrl;
    if (url != null) text(url, const Offset(44, 936), 16, muted);
  }
  final time = (progress * runFlyoverVideoSeconds).round().toString().padLeft(2, '0');
  text('0:$time / 0:15', Offset(44, y), 23, purple);
  canvas.drawRRect(RRect.fromLTRBR(44, y + 44, 676, y + 51, const Radius.circular(5)),
    Paint()..color = const Color(0xFFE6E0F2));
  canvas.drawRRect(RRect.fromLTRBR(44, y + 44, 44 + 632 * progress, y + 51, const Radius.circular(5)),
    Paint()..color = purple);
  for (var i = 0; i < stats.length && i < 3; i++) {
    final left = 44.0 + i * 213;
    final (label, value) = stats[i];
    text(value, Offset(left, y + 82), 35, ink, max: 202, weight: FontWeight.w800);
    text(label, Offset(left, y + 132), 21, muted, max: 202);
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) throw StateError('Could not render video frame');
      return rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}
