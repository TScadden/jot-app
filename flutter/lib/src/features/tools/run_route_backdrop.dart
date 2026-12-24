import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_route_card.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';

/// The recorded route as a full-bleed backdrop behind the run detail screen.
///
/// Same privacy rules as [RunRouteCard]: nothing is drawn until the owner
/// check passes, and an absent offline pack falls back to the plain outline
/// rather than hiding the route.
class RunRouteBackdrop extends StatefulWidget {
  const RunRouteBackdrop({
    super.key,
    required this.segments,
    this.provider,
    this.verifyOwner,
  });

  final List<List<RunRoutePoint>> segments;
  final RunBasemapProvider? provider;
  final Future<bool> Function()? verifyOwner;

  @override
  State<RunRouteBackdrop> createState() => _RunRouteBackdropState();
}

class _RunRouteBackdropState extends State<RunRouteBackdrop> {
  bool _visible = false;
  int _request = 0;
  double? _aspect;
  RunVectorBasemap? _map;
  RunMapViewport? _viewport;

  @override
  void didUpdateWidget(covariant RunRouteBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segments != widget.segments ||
        oldWidget.provider != widget.provider) {
      _request++;
      _map = null;
      _visible = false;
      _scheduleLoad();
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

  Future<void> _load(int request) async {
    final aspect = _aspect;
    if (aspect == null) return;
    if (!await _allowed()) {
      if (mounted && request == _request) {
        setState(() {
          _visible = false;
          _map = null;
        });
      }
      return;
    }
    if (!mounted || request != _request) return;
    setState(() => _visible = true);
    final viewport = RunMapViewport.fit(
      widget.segments
          .expand((segment) => segment)
          .map((p) => (latitude: p.latitude, longitude: p.longitude)),
      aspectRatio: aspect,
    );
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

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final height = constraints.maxHeight;
          final aspect = height > 0 ? constraints.maxWidth / height : null;
          if (aspect != null && aspect.isFinite && aspect > 0 && _aspect != aspect) {
            _aspect = aspect;
            _scheduleLoad();
          }
          if (!_visible) return const SizedBox.expand();
          final map = _map;
          final viewport = _viewport;
          if (map == null || viewport == null) {
            return RunRouteTrace(segments: widget.segments);
          }
          return RepaintBoundary(
            child: CustomPaint(
              painter: RunOfflineRoutePainter(map, viewport, widget.segments),
              child: const SizedBox.expand(),
            ),
          );
        },
      );
}
