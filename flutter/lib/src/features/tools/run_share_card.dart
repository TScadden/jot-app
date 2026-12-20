import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:share_plus/share_plus.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_route_card.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Share only the preview shown. No filenames, account identifiers, raw
/// location data, dates/timestamps or health details unless chosen.
Future<void> showRunSharePreview(
  BuildContext context, {
  required List<(String, String)> stats,
  List<List<RunRoutePoint>> route = const [],
  Future<bool> Function()? verifyOwner,
}) async {
  await Navigator.of(context).push<void>(MaterialPageRoute(
    builder: (_) => RunSharePreview(stats: stats, route: route, verifyOwner: verifyOwner),
  ));
}

class RunSharePreview extends StatefulWidget {
  final List<(String, String)> stats;
  final List<List<RunRoutePoint>> route;
  final Future<bool> Function()? verifyOwner;
  const RunSharePreview({super.key, required this.stats, this.route = const [], this.verifyOwner});

  @override
  State<RunSharePreview> createState() => _RunSharePreviewState();
}

class _RunSharePreviewState extends State<RunSharePreview> {
  final _boundary = GlobalKey();
  bool _route = false;
  bool _heart = false;
  bool _extra = false;
  bool _darkText = false;
  bool _stacked = false;
  bool _canSave = false;

  @override
  void initState() {
    super.initState();
    unawaited(_checkSaveSupport());
  }

  Future<void> _checkSaveSupport() async {
    try {
      final supported = await const MethodChannel('tabs/run_share').invokeMethod<bool>('supportsSavePng');
      if (mounted) setState(() => _canSave = supported == true);
    } catch (_) {
      // System sharing remains available on unsupported platforms.
    }
  }
  bool _busy = false;

  Future<void> _share({bool save = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (widget.verifyOwner != null && !await widget.verifyOwner!()) {
        throw StateError('Session changed');
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final boundary = _boundary.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary) return;
      final image = await boundary.toImage(pixelRatio: 3);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png).whenComplete(image.dispose);
      if (!mounted || bytes == null) return;
      if (widget.verifyOwner != null && !await widget.verifyOwner!()) return;
      if (!mounted) return;
      final png = bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
      if (save) {
        final ok = await const MethodChannel('tabs/run_share').invokeMethod<bool>('savePng', {'bytes': png});
        if (!mounted) return;
        if (ok != true) throw StateError('Save failed');
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Transparent image saved to Photos.')));
      } else {
        await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(png, mimeType: 'image/png', name: 'tabs-run.png')],
          fileNameOverrides: const ['tabs-run.png'],
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(save ?
          'Could not save this image. Try Share instead.' : 'Could not share this card. Please try again.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final core = <(String, String)>[
      for (final stat in widget.stats)
        if (stat.$1 == 'Distance') stat,
      for (final stat in widget.stats)
        if (stat.$1 == 'Avg pace' || stat.$1 == 'Elapsed pace') stat,
      if (widget.stats.any((s) => s.$1 == 'Device timer'))
        widget.stats.firstWhere((s) => s.$1 == 'Device timer')
      else if (widget.stats.any((s) => s.$1 == 'Moving time'))
        widget.stats.firstWhere((s) => s.$1 == 'Moving time')
      else
        for (final stat in widget.stats)
          if (stat.$1 == 'Duration' || stat.$1 == 'Estimated elapsed')
            (stat.$1 == 'Duration' ? 'Elapsed time' : stat.$1, stat.$2),
    ];
    final optional = widget.stats.where((s) => s.$1 == 'Elevation gain' || s.$1 == 'Calories').toList();
    final heart = widget.stats.where((s) => s.$1.contains('HR')).toList();
    final stats = [...core, if (_extra) ...optional, if (_heart) ...heart];
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(title: const Text('Share activity')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Transparent PNG', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          CustomPaint(painter: _TransparencyGrid(light: _darkText), child: RepaintBoundary(
            key: _boundary,
            child: RunShareCard(stats: stats, route: _route ? widget.route : const [],
              darkText: _darkText, stacked: _stacked),
          )),
          const SizedBox(height: 12),
          SegmentedButton<bool>(segments: const [
            ButtonSegment(value: true, label: Text('Stacked')),
            ButtonSegment(value: false, label: Text('Compact')),
          ], selected: {_stacked}, onSelectionChanged: _busy ? null : (value) => setState(() => _stacked = value.first)),
          if (widget.route.any((segment) => segment.length > 1))
            SwitchListTile(
              title: const Text('Include GPS route'),
              subtitle: const Text('The shape may reveal where you ran, even without street names.'),
              value: _route,
              onChanged: _busy ? null : (value) => setState(() => _route = value),
            ),
          if (optional.isNotEmpty)
            SwitchListTile(title: const Text('Include elevation and calories'), value: _extra,
              onChanged: _busy ? null : (value) => setState(() => _extra = value)),
          if (heart.isNotEmpty)
            SwitchListTile(
              title: const Text('Include heart rate'),
              value: _heart,
              onChanged: _busy ? null : (value) => setState(() => _heart = value),
            ),
          SwitchListTile(title: const Text('Dark text'), value: _darkText,
            onChanged: _busy ? null : (value) => setState(() => _darkText = value)),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : () => _share(),
            label: Text(_busy ? 'Preparing…' : 'Share image'),
            icon: const Icon(Icons.share),
          ),
          if (_canSave)
            OutlinedButton.icon(onPressed: _busy ? null : () => _share(save: true),
              icon: const Icon(Icons.download), label: const Text('Save transparent PNG')),
        ],
      ),
    );
  }
}

/// The transparent export boundary: no Canvas/Container fill or image
/// background. Checkerboard exists outside this widget in the preview.
class RunShareCard extends StatelessWidget {
  final List<(String, String)> stats;
  final List<List<RunRoutePoint>> route;
  final bool darkText;
  final bool stacked;
  const RunShareCard({super.key, required this.stats, this.route = const [], this.darkText = false, this.stacked = false});

  Color get ink => darkText ? const Color(0xFF11111A) : Colors.white;
  List<Shadow> get shadows => [Shadow(color: darkText ? Colors.white54 : Colors.black54,
    blurRadius: 3, offset: const Offset(0, 1))];

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 20, 12, 16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!stacked && route.isNotEmpty) ...[
          _routeWidget(),
          const SizedBox(height: 8),
        ],
        if (stacked)
          for (final stat in stats) ...[
            _stat(stat),
            const SizedBox(height: 12),
          ]
        else for (var i = 0; i < stats.length; i += 3) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final stat in stats.skip(i).take(3))
                Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 2), child: _stat(stat))),
            ],
          ),
          const SizedBox(height: 14),
        ],
        if (stacked && route.isNotEmpty) ...[_routeWidget(), const SizedBox(height: 8)],
        Text('Tabs', style: TextStyle(color: ink, fontSize: 23, fontWeight: FontWeight.w900, shadows: shadows)),
      ],
    ),
  );

  Widget _routeWidget() => SizedBox(height: stacked ? 112 : 142,
    width: double.infinity, child: RunRouteTrace(segments: route, share: true));

  Widget _stat((String, String) stat) => Column(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Text(stat.$1, textAlign: TextAlign.center, style: TextStyle(color: ink,
        fontWeight: FontWeight.w500, fontSize: stacked ? 16 : 12, shadows: shadows)),
      const SizedBox(height: 3),
      FittedBox(fit: BoxFit.scaleDown, child: Text(stat.$2,
        textAlign: TextAlign.center, style: TextStyle(color: ink,
          fontWeight: FontWeight.w800, fontSize: stacked ? 30 : 21, shadows: shadows))),
    ],
  );
}

class _TransparencyGrid extends CustomPainter {
  final bool light;
  _TransparencyGrid({required this.light});
  @override
  void paint(Canvas canvas, Size size) {
    const cell = 16.0;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var x = 0; x < size.width / cell; x++) {
      for (var y = 0; y < size.height / cell; y++) {
        canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell),
          Paint()..color = light
            ? ((x + y).isEven ? const Color(0xFFD4D4DB) : const Color(0xFFEEEEF2))
            : ((x + y).isEven ? const Color(0xFF33333B) : const Color(0xFF24242C)));
      }
    }
    canvas.restore();
  }
  @override
  bool shouldRepaint(covariant _TransparencyGrid oldDelegate) => oldDelegate.light != light;
}
