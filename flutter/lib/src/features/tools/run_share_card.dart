import 'dart:ui' as ui;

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
  bool _busy = false;

  Future<void> _share() async {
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
      await SharePlus.instance.share(ShareParams(
        files: [XFile.fromData(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes), mimeType: 'image/png', name: 'tabs-run.png')],
        fileNameOverrides: const ['tabs-run.png'],
      ));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not share this card. Please try again.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stats = widget.stats.where((s) => _heart || !s.$1.contains('HR')).toList();
    final hasHeart = widget.stats.any((s) => s.$1.contains('HR'));
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(title: const Text('Share activity')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          RepaintBoundary(
            key: _boundary,
            child: RunShareCard(stats: stats, route: _route ? widget.route : const []),
          ),
          const SizedBox(height: 12),
          if (widget.route.any((segment) => segment.length > 1))
            SwitchListTile(
              title: const Text('Include GPS route'),
              subtitle: const Text('The shape may reveal where you ran, even without street names.'),
              value: _route,
              onChanged: _busy ? null : (value) => setState(() => _route = value),
            ),
          if (hasHeart)
            SwitchListTile(
              title: const Text('Include heart rate'),
              value: _heart,
              onChanged: _busy ? null : (value) => setState(() => _heart = value),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _share,
            label: Text(_busy ? 'Preparing…' : 'Share image'),
            icon: const Icon(Icons.share),
          ),
        ],
      ),
    );
  }
}

class RunShareCard extends StatelessWidget {
  final List<(String, String)> stats;
  final List<List<RunRoutePoint>> route;
  const RunShareCard({super.key, required this.stats, this.route = const []});

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    decoration: const BoxDecoration(
      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xFF292051), Color(0xFF101326), Color(0xFF151129)]),
    ),
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('tabs', style: TextStyle(color: Color(0xFFA89DFF), fontSize: 23, fontWeight: FontWeight.w900)),
        const SizedBox(height: 30),
        const Text('ACTIVITY SUMMARY', style: TextStyle(fontSize: 13, letterSpacing: 2,
          fontWeight: FontWeight.bold, color: Color(0xFFC5BBFF))),
        const SizedBox(height: 18),
        if (route.isNotEmpty) ...[
          SizedBox(height: 180, width: double.infinity, child: RunRouteTrace(segments: route, share: true)),
          const SizedBox(height: 20),
        ],
        for (var i = 0; i < stats.length; i += 2) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _stat(stats[i])),
              const SizedBox(width: 12),
              Expanded(child: i + 1 < stats.length ? _stat(stats[i + 1]) : const SizedBox.shrink()),
            ],
          ),
          const SizedBox(height: 16),
        ],
        const Text('TRACKED WITH TABS', style: TextStyle(
          letterSpacing: 1.2, fontWeight: FontWeight.bold, color: Color(0xFFA89DFF), fontSize: 11)),
      ],
    ),
  );

  Widget _stat((String, String) stat) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(stat.$2, style: const TextStyle(color: Colors.white,
        fontWeight: FontWeight.w800, fontSize: 22)),
      Text(stat.$1, style: const TextStyle(color: Color(0xFFC6C3D5), fontSize: 12)),
    ],
  );
}
