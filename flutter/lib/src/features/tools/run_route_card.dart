import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// An on-device GPS trace. There are intentionally no map tile requests,
/// geocoding calls, coordinates in labels, or external map SDKs.
class RunRouteCard extends StatelessWidget {
  final List<List<RunRoutePoint>> segments;

  const RunRouteCard({super.key, required this.segments});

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
              child: RunRouteTrace(segments: segments),
            ),
            const SizedBox(height: 8),
            Text('Recorded path · private on this device',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
            Text('Route outline, not a street map.',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
          ],
        ),
      );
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

  @override
  bool shouldRepaint(covariant _RunRoutePainter oldDelegate) =>
      oldDelegate.segments != segments || oldDelegate.tint != tint ||
      oldDelegate.grid != grid || oldDelegate.showEndpoints != showEndpoints;
}
