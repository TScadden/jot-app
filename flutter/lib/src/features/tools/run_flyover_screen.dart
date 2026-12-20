import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_export.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_scene.dart';
import 'package:tabs_lab/src/features/tools/run_offline_map_dialog.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:video_player/video_player.dart';

const _paper = Color(0xFFF9F9FC);
const _ink = Color(0xFF221C2C);
const _muted = Color(0xFF625A70);
const _accent = Color(0xFF7546D6);
const _rule = Color(0xFFE4E2EE);

class RunFlyoverButton extends StatelessWidget {
  const RunFlyoverButton({super.key, required this.route, required this.title,
      required this.stats, required this.verifyOwner});
  final List<List<RunRoutePoint>> route;
  final String title;
  final List<RunFlyoverStat> stats;
  final FlyoverOwnerGuard? verifyOwner;

  @override
  Widget build(BuildContext context) {
    final guard = verifyOwner;
    if (guard == null || !route.any((s) => s.length > 1)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: OutlinedButton.icon(
        icon: const Icon(Icons.view_in_ar_outlined),
        label: const Text('3D route animation'),
        onPressed: () async {
          try {
            if (!await guard() || !context.mounted) return;
            await Navigator.of(context).push<void>(MaterialPageRoute(
              builder: (_) => RunFlyoverScreen(
                route: route, title: title, stats: stats, verifyOwner: guard,
              ),
            ));
          } catch (_) {
            // An owner change never opens another account's route.
          }
        },
      ),
    );
  }
}

/// Private, authenticated route replay. Basemap sources are offline-only.
/// Export is an anonymous local codec job containing pixels, never GPS data.
class RunFlyoverScreen extends StatefulWidget {
  const RunFlyoverScreen({super.key, required this.route,
      required this.title, required this.stats, required this.verifyOwner,
      this.initialProgress = 0, this.entitlementLoader, this.basemapProvider,
      this.platform = const FlyoverExportPlatform()});
  final List<List<RunRoutePoint>> route;
  final String title;
  final List<RunFlyoverStat> stats;
  final FlyoverOwnerGuard verifyOwner;

  // Test seams. The production entry point always uses authenticated checks
  // and the installed offline map provider.
  final double initialProgress;
  final Future<bool?> Function()? entitlementLoader;
  final RunBasemapProvider? basemapProvider;
  final FlyoverExportPlatform platform;

  @override
  State<RunFlyoverScreen> createState() => _RunFlyoverScreenState();
}

class _RunFlyoverScreenState extends State<RunFlyoverScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _time = AnimationController(
    vsync: this, duration: const Duration(seconds: runFlyoverVideoSeconds),
    value: widget.initialProgress.clamp(0.0, 1.0).toDouble(),
  );
  final TabsBackend _backend = TabsBackend();
  RunFlyoverScene? _scene;
  RunFlyoverExport? _job;
  VideoPlayerController? _video;
  bool? _premium;
  bool _pending = true;
  bool _foreground = true;
  bool _showMap = true;
  bool _rendering = false;
  bool _delivering = false;
  bool? _canEncode;
  bool _canSave = false;
  int _doneFrames = 0;
  Duration _renderElapsed = Duration.zero;
  String? _exportMessage;
  int _request = 0;
  Timer? _ownerFence;
  bool _checkingOwner = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_verify());
    unawaited(_capability());
    _ownerFence = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_scene != null && !_checkingOwner) unawaited(_checkVisibleOwner());
    });
  }

  Future<void> _capability() async {
    final capability = await widget.platform.capability();
    if (mounted) setState(() { _canEncode = capability.encode; _canSave = capability.save; });
  }

  Future<bool?> _resolve() async {
    if (!await widget.verifyOwner()) return null;
    if (widget.entitlementLoader != null) return widget.entitlementLoader!();
    final session = await _backend.captureCoachActionSession();
    if (session == null) return null;
    final membership = await TabsBackend.forSession(session.generation, _backend.fetchMembershipOrNull);
    if (await _backend.captureCoachActionSession() != session) return null;
    return membership?.isUnlimited;
  }

  bool _valid(int request) => mounted && _foreground && request == _request;

  Future<void> _verify() async {
    final request = ++_request;
    if (!_pending) setState(() { _pending = true; _scene = null; });
    bool? entitled;
    try {
      entitled = await _resolve().timeout(const Duration(seconds: 8));
      if (entitled == true && !await widget.verifyOwner()) entitled = null;
    } catch (_) {
      entitled = null;
    }
    if (!_valid(request)) return;
    final viewport = entitled == true ? RunFlyoverScene.viewport(widget.route) : null;
    setState(() {
      _pending = false;
      _premium = entitled;
      _scene = entitled == true ? RunFlyoverScene.prepare(widget.route, viewport: viewport) : null;
    });
    if (entitled != true || viewport == null) return;
    try {
      final provider = widget.basemapProvider ?? LocalRunBasemapProvider.instance;
      final map = await provider.load(viewport).timeout(const Duration(seconds: 6));
      if (!_valid(request) || map == null || !await widget.verifyOwner() || !_valid(request)) return;
      setState(() => _scene = RunFlyoverScene.prepare(widget.route, viewport: viewport, basemap: map));
    } catch (_) {
      // Missing, unreadable or out-of-area vector data stays route-only.
    }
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
      _discard();
      if (mounted) setState(() { _scene = null; _pending = true; });
    }
  }

  Future<bool> _owner() async {
    try {
      return mounted && _foreground && _premium == true &&
          await widget.verifyOwner() && mounted && _foreground && _premium == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _checkVisibleOwner() async {
    _checkingOwner = true;
    try {
      if (await _owner() || !mounted || !_foreground || _scene == null) return;
      _request++;
      _time.stop();
      _discard();
      setState(() { _scene = null; _premium = null; _pending = false; });
    } finally {
      _checkingOwner = false;
    }
  }

  Future<void> _toggle() async {
    if (_time.isAnimating) { _time.stop(); setState(() {}); return; }
    if (!await _owner() || _scene == null || _rendering || _video != null) return;
    if (_time.value == 1) _time.reset();
    unawaited(_time.forward().orCancel.catchError((Object _) {}));
    setState(() {});
  }

  void _discard() {
    final video = _video;
    _video = null;
    if (video != null) unawaited(video.dispose());
    final job = _job;
    _job = null;
    if (job != null) unawaited(job.cancel());
    _rendering = false;
    _delivering = false;
  }

  Future<void> _manageMap() async {
    if (_rendering || _video != null || !await _owner() || !mounted) return;
    final changed = await manageOfflineRunMap(context);
    if (changed && mounted && _foreground) unawaited(_verify());
  }

  Future<void> _createVideo() async {
    if (_job != null || _rendering || _canEncode != true || !await _owner()) return;
    final scene = _scene;
    if (scene == null || !mounted || _job != null) return;
    final useMap = _showMap && scene.hasVectorMap;
    final stats = _displayStats();
    _time.stop();
    final job = RunFlyoverExport(verifyOwner: _owner, platform: widget.platform);
    setState(() {
      _job = job; _rendering = true; _doneFrames = 0;
      _renderElapsed = Duration.zero; _exportMessage = null;
    });
    VideoPlayerController? video;
    try {
      final file = await job.render((progress) => renderRunFlyoverVideoFrame(
          scene: scene, showMap: useMap, stats: stats, progress: progress),
        (done, elapsed) {
          if (mounted && identical(_job, job) && (done % 3 == 0 || done == runFlyoverVideoFrames)) {
            setState(() { _doneFrames = done; _renderElapsed = elapsed; });
          }
        });
      await job.ensureCurrent();
      if (!mounted || !identical(_job, job)) throw const FlyoverExportCancelled();
      video = VideoPlayerController.file(File(file));
      await video.initialize().timeout(const Duration(seconds: 10));
      await job.ensureCurrent();
      if (!mounted || !identical(_job, job)) throw const FlyoverExportCancelled();
      final duration = video.value.duration.inMilliseconds;
      if (duration < 14900 || duration > 15100) throw StateError('Invalid video duration');
      setState(() { _video = video; _rendering = false; });
    } catch (error) {
      if (video != null) await video.dispose();
      await job.cancel();
      if (!mounted || !identical(_job, job)) return;
      setState(() {
        _job = null; _rendering = false;
        _exportMessage = error is FlyoverExportCancelled
            ? 'Video cancelled.' : 'Couldn’t create the video. Try again.';
      });
      if (!await _owner() && mounted && _foreground) unawaited(_verify());
    }
  }

  Future<void> _deliver({required bool save}) async {
    final job = _job;
    if (job == null || _video == null || _delivering || !await _owner()) return;
    if (!mounted || !identical(_job, job) || _delivering) return;
    setState(() { _delivering = true; _exportMessage = null; });
    try {
      final ok = save ? await job.save() : await job.share();
      if (mounted && identical(_job, job)) {
        setState(() {
          _exportMessage = ok ? (save ? 'Saved to Movies/Tabs.' : null)
              : (save ? 'Couldn’t save the video. Try again.' : 'Couldn’t open Share. Try again.');
        });
      }
    } catch (_) {
      if (mounted && identical(_job, job)) setState(() => _exportMessage = 'Video is unavailable. Try again.');
    } finally {
      if (mounted && identical(_job, job)) setState(() => _delivering = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ownerFence?.cancel();
    _discard();
    _time.dispose();
    super.dispose();
  }

  List<RunFlyoverStat> _displayStats() {
    const wanted = {'Distance', 'Duration', 'Estimated elapsed', 'Avg pace', 'Elapsed pace'};
    final preferred = widget.stats.where((s) => wanted.contains(s.$1)).toList();
    return [...preferred, ...widget.stats.where((s) => !preferred.contains(s))].take(3).toList();
  }

  @override
  Widget build(BuildContext context) {
    final scene = _scene;
    final light = ThemeData(colorScheme: ColorScheme.fromSeed(
      seedColor: _accent, brightness: Brightness.light),
      scaffoldBackgroundColor: _paper,
      textTheme: ThemeData.light().textTheme.apply(bodyColor: _ink, displayColor: _ink),
      useMaterial3: true);
    return Theme(data: light, child: Scaffold(
      backgroundColor: _paper,
      appBar: AppBar(title: const Text('Route animation', style: TextStyle(fontWeight: FontWeight.w800)),
        backgroundColor: _paper, foregroundColor: _ink),
      body: _pending
        ? const Center(child: CircularProgressIndicator())
        : _premium == null
          ? _notice('Couldn’t verify Premium', 'Check your connection and try again.',
              trailing: OutlinedButton(onPressed: _verify, child: const Text('Retry')))
          : _premium == false
            ? _notice('A Tabs Premium feature',
                'Your route outline and run stats are still available in Run details.')
            : scene == null
              ? _notice('No route to play', 'This workout doesn’t include a usable GPS path.')
              : ListView(padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
                  children: _body(scene)),
    ));
  }

  List<Widget> _body(RunFlyoverScene scene) {
    final video = _video;
    final map = _showMap && scene.hasVectorMap;
    return [
      const Row(children: [
        Icon(Icons.auto_awesome, size: 16, color: _accent), SizedBox(width: 7),
        Text('TABS PREMIUM', style: TextStyle(color: _accent, letterSpacing: 1.6,
          fontSize: 11, fontWeight: FontWeight.w800)),
      ]),
      const SizedBox(height: 10),
      Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: _ink, fontSize: 28, height: 1.15, fontWeight: FontWeight.w800)),
      const SizedBox(height: 6),
      Text(video == null ? 'On-device route replay' : 'Video preview · 15 seconds',
        style: const TextStyle(color: _muted, fontSize: 14)),
      const SizedBox(height: 16),
      if (video != null) ...[
        Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 270),
          child: ClipRRect(borderRadius: BorderRadius.circular(20),
            child: AspectRatio(aspectRatio: 9 / 16, child: VideoPlayer(video))))),
        ValueListenableBuilder<VideoPlayerValue>(valueListenable: video,
          builder: (_, state, _) => TextButton.icon(
            onPressed: () async {
              if (!await _owner() || !identical(video, _video)) return;
              if (state.isPlaying) {
                await video.pause();
              } else {
                if (state.position >= state.duration) await video.seekTo(Duration.zero);
                if (identical(_video, video)) await video.play();
              }
            },
            icon: Icon(state.isPlaying ? Icons.pause : Icons.play_arrow),
            label: Text(state.isPlaying ? 'Pause video' : 'Play video'))),
        const Text('The video contains the visible route and these workout stats. It adds no GPS metadata.',
          style: TextStyle(color: _muted, fontSize: 12)),
        const SizedBox(height: 10),
        FilledButton.icon(onPressed: _delivering ? null : () => unawaited(_deliver(save: false)),
          icon: const Icon(Icons.share_outlined), label: const Text('Share video')),
        if (_canSave) OutlinedButton.icon(
          onPressed: _delivering ? null : () => unawaited(_deliver(save: true)),
          icon: const Icon(Icons.save_alt), label: const Text('Save video')),
        TextButton(onPressed: _delivering ? null : () => setState(_discard),
          child: const Text('Discard preview')),
      ] else ...[
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (scene.hasVectorMap)
            FilterChip(label: const Text('Show offline map'), selected: _showMap,
              onSelected: _rendering ? null : (value) => setState(() => _showMap = value)),
          TextButton.icon(onPressed: _rendering ? null : () => unawaited(_manageMap()),
            icon: const Icon(Icons.map_outlined, size: 17),
            label: Text(scene.hasVectorMap ? 'Manage map' : 'Add offline map')),
        ]),
        ClipRRect(borderRadius: BorderRadius.circular(20), child: SizedBox(
          height: 325, child: Stack(fit: StackFit.expand, children: [
            AnimatedBuilder(animation: _time, builder: (_, _) => CustomPaint(
              painter: RunFlyoverScenePainter(scene, _time.value, showMap: _showMap))),
            Positioned(left: 13, top: 13,
              child: _SceneLabel(map ? 'OFFLINE VECTOR MAP' : 'ROUTE ONLY · NO MAP IMAGERY')),
          ]),
        )),
        if (map) Padding(padding: const EdgeInsets.only(top: 4),
          child: Text([scene.attribution, scene.attributionUrl]
            .whereType<String>().where((part) => part.isNotEmpty).join(' · '),
            style: const TextStyle(color: _muted, fontSize: 10))),
        AnimatedBuilder(animation: _time, builder: (_, _) => Row(children: [
          IconButton.filled(
            onPressed: _rendering ? null : () => unawaited(_toggle()),
            tooltip: _time.isAnimating ? 'Pause' : 'Play',
            icon: Icon(_time.isAnimating ? Icons.pause_rounded : Icons.play_arrow_rounded)),
          Expanded(child: Slider(value: _time.value, onChanged: _rendering ? null : (v) {
            _time.stop(); _time.value = v;
          }, semanticFormatterCallback: (v) => '${(v * runFlyoverVideoSeconds).round()} seconds')),
          Text('0:${(_time.value * runFlyoverVideoSeconds).round().toString().padLeft(2, '0')} / 0:15',
            style: const TextStyle(color: _muted, fontSize: 12)),
        ])),
        const SizedBox(height: 8),
        _stats(),
        const SizedBox(height: 15),
        if (_rendering) ...[
          LinearProgressIndicator(value: _doneFrames / runFlyoverVideoFrames),
          const SizedBox(height: 8),
          Text('${(_doneFrames / runFlyoverVideoFrames * 100).round()}% · ${_renderElapsed.inSeconds}s elapsed',
            style: const TextStyle(color: _muted, fontSize: 12)),
          OutlinedButton(onPressed: () => setState(() {
            _discard(); _exportMessage = 'Video cancelled.';
          }), child: const Text('Cancel video')),
        ] else if (_canEncode == true)
          FilledButton.icon(onPressed: () => unawaited(_createVideo()),
            icon: const Icon(Icons.movie_creation_outlined), label: const Text('Create video'))
        else if (_canEncode == false)
          const Text('Video export isn’t available on this device.',
            style: TextStyle(color: _muted, fontSize: 12)),
        const SizedBox(height: 8),
        const Row(children: [
          Icon(Icons.lock_outline, size: 15, color: _muted), SizedBox(width: 8),
          Expanded(child: Text('Rendered on this device. Nothing is shared automatically.',
            style: TextStyle(color: _muted, fontSize: 12))),
        ]),
      ],
      if (_exportMessage != null) Padding(padding: const EdgeInsets.only(top: 10),
        child: Text(_exportMessage!, style: const TextStyle(color: _muted))),
    ];
  }

  Widget _stats() => Container(
    padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
    decoration: BoxDecoration(color: Colors.white, border: Border.all(color: _rule),
      borderRadius: BorderRadius.circular(16)),
    child: Row(children: [
      for (final (label, value) in _displayStats())
        Expanded(child: Column(children: [
          Text(value, textAlign: TextAlign.center,
            style: const TextStyle(color: _ink, fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(label, textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 12)),
        ])),
    ]),
  );

  Widget _notice(String title, String subtitle, {Widget? trailing}) => Center(
    child: Padding(padding: const EdgeInsets.all(28),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.lock_outline, color: _accent, size: 32),
        const SizedBox(height: 12),
        Text(title, style: const TextStyle(color: _ink, fontWeight: FontWeight.w800, fontSize: 20)),
        const SizedBox(height: 8),
        Text(subtitle, textAlign: TextAlign.center, style: const TextStyle(color: _muted)),
        if (trailing != null) ...[const SizedBox(height: 12), trailing],
      ]),
    ),
  );
}

class _SceneLabel extends StatelessWidget {
  const _SceneLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
    decoration: BoxDecoration(color: Colors.white, border: Border.all(color: _rule),
      borderRadius: BorderRadius.circular(7)),
    child: Text(text, style: const TextStyle(color: _muted, fontSize: 9,
      letterSpacing: .6, fontWeight: FontWeight.w800)),
  );
}
