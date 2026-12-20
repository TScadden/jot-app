import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

const _clipSeconds = 15;

class RunFlyoverButton extends StatelessWidget {
  const RunFlyoverButton({super.key, required this.route, required this.title,
      required this.stats, required this.verifyOwner});
  final List<List<RunRoutePoint>> route;
  final String title;
  final List<(String, String)> stats;
  final Future<bool> Function()? verifyOwner;

  @override
  Widget build(BuildContext context) {
    final guard = verifyOwner;
    if (guard == null || !route.any((s) => s.length > 1)) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: OutlinedButton.icon(
        icon: const Icon(Icons.view_in_ar_outlined),
        label: const Text('3D route animation'),
        onPressed: () async {
          if (!await guard() || !context.mounted) return;
          await Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => RunFlyoverScreen(
              route: route, title: title, stats: stats, verifyOwner: guard,
            ),
          ));
        },
      ),
    );
  }
}

/// No map imagery, made-up elevation, tile SDK, or network route access.
/// Only entitlement verification uses the existing account backend.
class RunFlyoverScreen extends StatefulWidget {
  const RunFlyoverScreen({super.key, required this.route,
      required this.title, required this.stats, required this.verifyOwner,
      this.initialProgress = 0, this.entitlementLoader});
  final List<List<RunRoutePoint>> route;
  final String title;
  final List<(String, String)> stats;
  final Future<bool> Function() verifyOwner;

  /// Test seams; the activity entry point always uses the authenticated read.
  final double initialProgress;
  final Future<bool?> Function()? entitlementLoader;

  @override
  State<RunFlyoverScreen> createState() => _RunFlyoverScreenState();
}

class _RunFlyoverScreenState extends State<RunFlyoverScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _time = AnimationController(
    vsync: this, duration: const Duration(seconds: _clipSeconds),
    value: widget.initialProgress.clamp(0.0, 1.0).toDouble(),
  );
  final TabsBackend _backend = TabsBackend();
  List<List<Offset>> _trace = const [];
  bool? _premium;
  bool _pending = true;
  bool _foreground = true;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_verify());
  }

  Future<bool?> _resolve() async {
    if (!await widget.verifyOwner()) return null;
    if (widget.entitlementLoader != null) return widget.entitlementLoader!();
    final session = await _backend.captureCoachActionSession();
    if (session == null) return null;
    final membership = await TabsBackend.forSession(
      session.generation, _backend.fetchMembershipOrNull,
    );
    if (await _backend.captureCoachActionSession() != session) return null;
    return membership?.isUnlimited;
  }

  Future<void> _verify() async {
    final request = ++_request;
    if (!_pending) setState(() { _pending = true; _trace = const []; });
    bool? entitled;
    try {
      entitled = await _resolve().timeout(const Duration(seconds: 8));
      if (entitled == true && !await widget.verifyOwner()) entitled = null;
    } catch (_) {
      entitled = null;
    }
    if (!mounted || !_foreground || request != _request) return;
    setState(() {
      _pending = false;
      _premium = entitled;
      _trace = entitled == true ? _normalizeRoute(widget.route) : const [];
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      unawaited(_verify());
    } else if (_foreground) {
      _foreground = false;
      _request++;
      _time.stop();
      if (mounted) setState(() { _trace = const []; _pending = true; });
    }
  }

  Future<void> _toggle() async {
    if (_time.isAnimating) { _time.stop(); setState(() {}); return; }
    try {
      if (!await widget.verifyOwner()) {
        if (mounted) unawaited(_verify());
        return;
      }
    } catch (_) {
      if (mounted) unawaited(_verify());
      return;
    }
    if (!mounted || !_foreground || _premium != true || _trace.isEmpty) return;
    if (_time.value == 1) _time.reset();
    unawaited(_time.forward().orCancel.catchError((Object _) {}));
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: NotelColors.palette.background,
    appBar: AppBar(
      title: const Text('Route animation', style: TextStyle(fontWeight: FontWeight.w800)),
      backgroundColor: NotelColors.palette.background,
    ),
    body: _pending
      ? const Center(child: CircularProgressIndicator())
      : _premium == null
        ? _notice('Couldn’t verify Premium', 'Check your connection and try again.',
            trailing: OutlinedButton(onPressed: _verify, child: const Text('Retry')))
        : _premium == false
          ? _notice('A Tabs Premium feature',
              'Your route outline and run stats are still available in Run details.')
          : _trace.isEmpty
            ? _notice('No route to play', 'This workout doesn’t include a usable GPS path.')
            : ListView(padding: const EdgeInsets.fromLTRB(16, 6, 16, 28), children: [
                Row(children: [
                  Icon(Icons.auto_awesome, size: 16, color: NotelColors.primaryText),
                  const SizedBox(width: 7), Text('TABS PREMIUM',
                    style: TextStyle(color: NotelColors.primaryText, letterSpacing: 1.6,
                      fontSize: 11, fontWeight: FontWeight.w800)),
                ]),
                const SizedBox(height: 10),
                Text(widget.title, style: TextStyle(color: NotelColors.textPrimary,
                  fontSize: 28, height: 1.15, fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Text('On-device route replay', style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 14)),
                const SizedBox(height: 18),
                AnimatedBuilder(animation: _time, builder: (_, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(22),
                      child: SizedBox(height: 325, child: Stack(fit: StackFit.expand, children: [
                        CustomPaint(painter: _PerspectiveRoute(_trace, _time.value)),
                        const Positioned(top: 16, left: 16, child: _ScenePill(Icons.view_in_ar, 'PERSPECTIVE')),
                        const Positioned(bottom: 16, right: 16, child: _ScenePill(Icons.location_off_outlined, 'NO MAP IMAGERY')),
                      ])),
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      IconButton.filled(
                        onPressed: () => unawaited(_toggle()),
                        tooltip: _time.isAnimating ? 'Pause' : 'Play',
                        icon: Icon(_time.isAnimating ? Icons.pause_rounded : Icons.play_arrow_rounded),
                      ),
                      Expanded(child: Slider(value: _time.value, onChanged: (v) {
                        _time.stop();
                        _time.value = v;
                      }, semanticFormatterCallback: (v) => '${(v * _clipSeconds).round()} seconds')),
                      Text('0:${(_time.value * _clipSeconds).round().toString().padLeft(2, '0')} / 0:15',
                        style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
                    ]),
                  ],
                )),
                const SizedBox(height: 13),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
                  decoration: BoxDecoration(color: NotelColors.surface,
                    border: Border.all(color: NotelColors.cardBorder),
                    borderRadius: BorderRadius.circular(17)),
                  child: Row(children: [
                    for (final (label, value) in _displayStats())
                      Expanded(child: Column(children: [
                        Text(value, textAlign: TextAlign.center, style: TextStyle(
                          color: NotelColors.textPrimary, fontSize: 15, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 4),
                        Text(label, textAlign: TextAlign.center, style: TextStyle(
                          color: NotelColors.textSecondary, fontSize: 11)),
                      ])),
                  ]),
                ),
                const SizedBox(height: 18),
                Row(children: [
                  Icon(Icons.lock_outline_rounded, size: 15, color: NotelColors.textSecondary),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Private preview · GPS stays on this device.',
                    style: TextStyle(color: NotelColors.textSecondary, fontSize: 12))),
                ]),
              ]),
  );

  List<(String, String)> _displayStats() {
    final primary = widget.stats.where((stat) =>
      const {'Distance', 'Duration', 'Estimated elapsed', 'Avg pace', 'Elapsed pace'}
        .contains(stat.$1)).toList();
    return [...primary, ...widget.stats.where((stat) => !primary.contains(stat))].take(3).toList();
  }

  Widget _notice(String title, String subtitle, {Widget? trailing}) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.lock_outline, color: NotelColors.primaryText, size: 32),
        const SizedBox(height: 12),
        Text(title, style: TextStyle(color: NotelColors.textPrimary,
          fontWeight: FontWeight.w800, fontSize: 20)),
        const SizedBox(height: 8),
        Text(subtitle, textAlign: TextAlign.center,
          style: TextStyle(color: NotelColors.textSecondary)),
        if (trailing != null) ...[const SizedBox(height: 12), trailing],
      ]),
    ),
  );
}

class _ScenePill extends StatelessWidget {
  const _ScenePill(this.icon, this.label);
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
    decoration: BoxDecoration(color: const Color(0xCC161328),
      border: Border.all(color: const Color(0xFF494168)),
      borderRadius: BorderRadius.circular(9)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: const Color(0xFFD6CAFF), size: 13),
      const SizedBox(width: 5),
      Text(label, style: const TextStyle(color: Color(0xFFD6CAFF),
        letterSpacing: .8, fontSize: 8, fontWeight: FontWeight.w800)),
    ]),
  );
}

List<List<Offset>> _normalizeRoute(List<List<RunRoutePoint>> route) {
  final clean = route.take(512).map((s) => s.take(512).where((p) =>
    p.latitude.isFinite && p.longitude.isFinite &&
    p.latitude.abs() <= 90 && p.longitude.abs() <= 180).toList())
    .where((s) => s.length > 1).toList();
  if (clean.isEmpty) return const [];
  final anchor = clean.first.first;
  final lonScale = math.max(.0001, math.cos(anchor.latitude * math.pi / 180));
  final paths = clean.map((s) => s.map((p) => Offset(
    (((p.longitude - anchor.longitude + 540) % 360) - 180) * lonScale,
    -(p.latitude - anchor.latitude),
  )).toList()).toList();
  final points = paths.expand((s) => s);
  final loX = points.map((p) => p.dx).reduce(math.min);
  final loY = points.map((p) => p.dy).reduce(math.min);
  final hiX = points.map((p) => p.dx).reduce(math.max);
  final hiY = points.map((p) => p.dy).reduce(math.max);
  final scale = math.max(hiX - loX, hiY - loY);
  if (scale <= 0) return const [];
  final center = Offset((hiX + loX) / 2, (hiY + loY) / 2);
  return paths.map((s) => s.map((p) => (p - center) / scale).toList()).toList();
}

class _PerspectiveRoute extends CustomPainter {
  const _PerspectiveRoute(this.paths, this.progress);
  final List<List<Offset>> paths;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..shader = const RadialGradient(
      center: Alignment(0, -.15), radius: .75,
      colors: [Color(0xFF2B1B56), Color(0xFF100C20), Color(0xFF090714)],
    ).createShader(rect));
    final yaw = -.62 + progress * .98;
    final c = math.cos(yaw), s = math.sin(yaw);
    Offset project(Offset v, [double lift = 0]) {
      final rx = c * v.dx - s * v.dy;
      final ry = s * v.dx + c * v.dy;
      final zoom = 1 / (1 + (ry * .39));
      return Offset(
        size.width * .5 + rx * size.width * .62 * zoom,
        size.height * .53 + (ry * size.height * .53 - lift) * zoom,
      );
    }

    // A visibly illustrative reference plane, never geographic information.
    final grid = Paint()..color = const Color(0xFF7864AC).withValues(alpha: .24)
      ..strokeWidth = .8;
    for (var i = -5; i <= 5; i++) {
      final v = i / 7;
      canvas.drawLine(project(Offset(v, -.72)), project(Offset(v, .72)), grid);
      canvas.drawLine(project(Offset(-.72, v)), project(Offset(.72, v)), grid);
    }
    final base = Paint()..color = const Color(0xFF7760BC)..strokeWidth = 3
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final glow = Paint()..color = const Color(0xFF9A6EFF)..strokeWidth = 10
      ..strokeCap = StrokeCap.round..style = PaintingStyle.stroke
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    final front = Paint()..color = const Color(0xFFC6ADFF)..strokeWidth = 4
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final lengths = <double>[];
    double total = 0;
    for (final path in paths) {
      double length = 0;
      for (var i = 1; i < path.length; i++) { length += (path[i] - path[i-1]).distance; }
      lengths.add(length);
      total += length;
    }
    final target = total * progress;
    double travelled = 0;
    Offset? runner;
    for (var index = 0; index < paths.length; index++) {
      final points = paths[index];
      final start = project(points.first, 12);
      final active = <Offset>[start];
      canvas.drawPath(_softened(points.map((p) => project(p, 12)).toList()), base);
      if (travelled <= target) {
        double soFar = travelled;
        runner = start;
        for (var i = 1; i < points.length; i++) {
          final leg = (points[i] - points[i-1]).distance;
          final fraction = leg == 0 ? 1.0 : ((target - soFar) / leg).clamp(0.0, 1.0).toDouble();
          final partial = project(Offset.lerp(points[i-1], points[i], fraction)!, 12);
          active.add(partial);
          runner = partial;
          soFar += leg;
          if (fraction < 1) break;
        }
        final trace = _softened(active);
        canvas.drawPath(trace, glow);
        canvas.drawPath(trace, front);
      }
      travelled += lengths[index];
    }
    canvas.drawCircle(project(paths.first.first, 12), 4,
      Paint()..color = const Color(0xFF5DE6B7));
    if (runner != null) {
      canvas.drawCircle(runner, 13, Paint()..color = const Color(0x669C6AFF)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7));
      canvas.drawCircle(runner, 6, Paint()..color = const Color(0xFFDDD0FF));
      canvas.drawCircle(runner, 3, Paint()..color = Colors.white);
    }
  }

  Path _softened(List<Offset> points) {
    final first = points.first;
    final path = Path()..moveTo(first.dx, first.dy);
    for (var i = 1; i < points.length - 1; i++) {
      final corner = points[i];
      final inward = points[i - 1] - corner;
      final outward = points[i + 1] - corner;
      final a = inward.distance;
      final b = outward.distance;
      if (a < .1 || b < .1) continue;
      final radius = math.min(9.0, math.min(a, b) * .30);
      final before = corner + inward * (radius / a);
      final after = corner + outward * (radius / b);
      path.lineTo(before.dx, before.dy);
      path.quadraticBezierTo(corner.dx, corner.dy, after.dx, after.dy);
    }
    final last = points.last;
    return path..lineTo(last.dx, last.dy);
  }

  @override
  bool shouldRepaint(_PerspectiveRoute oldDelegate) =>
      oldDelegate.progress != progress || !identical(oldDelegate.paths, paths);
}
