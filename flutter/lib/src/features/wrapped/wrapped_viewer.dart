import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:tabs_lab/src/data/tabs_environment.dart';

import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

import 'wrapped_card_view.dart';
import 'wrapped_models.dart';
import 'wrapped_share.dart';
import 'wrapped_video_player.dart';
import 'wrapped_video_store.dart';

/// The Wrapped viewer: a full-screen vertical card deck in the
/// carousel design (DESIGN §2 delivery, Dec 12 founder rulings).
/// Presented via [InPlacePageRoute] (the takeover must not travel)
/// from the app-root presenter chain, the Home banner, or the
/// quiet drawer/Tools entries.
///
/// Per-slide share (D-5/D-6/D-9): every shareable slide carries a
/// share button with `Icons.ios_share` EXACTLY — the streak glyph
/// (streak_screen.dart:946, Key('streakShareButton')) — in the
/// streak placement language (a plain icon button on the card's
/// header row). Tapping it renders THAT slide via
/// [WrappedShareService] using the payload's share variant.
///
/// Video export (DESIGN §1): renders every card to a story-size
/// PNG, uploads the ordered sequence, downloads the stitched mp4
/// and saves it even when the viewer has been dismissed. Any failure
/// surfaces a plain error — never a silent no-op.
class WrappedViewerScreen extends StatefulWidget {
  final WrappedPayload payload;

  /// Fired exactly once, when the deck first renders — the caller
  /// persists the viewed stamp (DESIGN §2).
  final VoidCallback? onViewed;

  /// Test seams (production defaults in brackets).
  final TabsBackend? backend; // [TabsBackend()]
  final Future<String?> Function(List<File> frames)? videoUploader;
  final Future<File?> Function(String url)? videoDownloader;
  final WrappedVideoStore? videoStore; // [WrappedVideoStore.instance]
  final Future<void> Function(
    BuildContext context,
    WrappedVideoPlaybackSource source,
  )? videoPlayerLauncher;
  /// Answers true only when the user COMPLETED the share (not on
  /// an opened-then-cancelled sheet).
  final Future<bool> Function(GlobalKey key, WrappedCard card)?
      shareExecutor; // [WrappedShareService.shareFromBoundary]

  const WrappedViewerScreen({
    super.key,
    required this.payload,
    this.onViewed,
    this.backend,
    this.videoUploader,
    this.videoDownloader,
    this.videoStore,
    this.videoPlayerLauncher,
    this.shareExecutor,
  });

  TabsBackend get _backendOrDefault => backend ?? TabsBackend();

  /// Pushes the viewer on [context]'s navigator as an in-place
  /// takeover (the presenter passes the ROOT navigator's context).
  static Future<void> show(
    BuildContext context, {
    required WrappedPayload payload,
    VoidCallback? onViewed,
    TabsBackend? backend,
  }) {
    return Navigator.of(context).push(
      InPlacePageRoute<void>(
        builder: (_) => WrappedViewerScreen(
          payload: payload,
          onViewed: onViewed,
          backend: backend,
        ),
      ),
    );
  }

  @override
  State<WrappedViewerScreen> createState() => _WrappedViewerScreenState();
}

class _WrappedViewerScreenState extends State<WrappedViewerScreen> {
  final PageController _pageController = PageController();
  late final List<GlobalKey> _boundaryKeys;
  int _index = 0;
  bool _viewedFired = false;
  bool _sharing = false;
  // One in-flight export per owner/year, shared across viewer instances.
  static final _activeExports = ValueNotifier<Set<(String, int)>>({});
  (String, int) get _exportKey => (_payload.userId, _payload.year);
  bool get _exporting => _activeExports.value.contains(_exportKey);
  late final TabsBackend _exportBackend;
  late final Future<int?> _presentedGeneration;
  bool _openingVideo = false;
  File? _localVideoFile;
  String? _videoError;

  WrappedPayload get _payload => widget.payload;
  WrappedVideoStore get _videoStore =>
      widget.videoStore ?? WrappedVideoStore.instance;

  bool get _hasWatchableVideo =>
      _localVideoFile != null ||
      (_payload.videoUrl != null && _payload.videoUrl!.isNotEmpty);

  @override
  void initState() {
    super.initState();
    _boundaryKeys = [
      for (var i = 0; i < _payload.cards.length; i++) GlobalKey(),
    ];
    _exportBackend = widget._backendOrDefault;
    _presentedGeneration = widget.videoUploader != null
        ? Future<int?>.value(null)
        : _exportBackend.captureWrappedExportSession(_payload.userId);
    _activeExports.addListener(_exportStateChanged);
    unawaited(_loadLocalVideo());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_viewedFired) return;
      _viewedFired = true;
      widget.onViewed?.call();
    });
  }

  Future<void> _loadLocalVideo() async {
    final local = await _videoStore.localFile(
      year: _payload.year,
      owner: _payload.userId,
    );
    if (mounted && local != null) {
      setState(() => _localVideoFile = local);
    }
  }

  void _exportStateChanged() {
    if (!mounted) return;
    setState(() {});
    if (!_exporting) unawaited(_loadLocalVideo());
  }

  @override
  void dispose() {
    _activeExports.removeListener(_exportStateChanged);
    _pageController.dispose();
    super.dispose();
  }

  void _goTo(int index) {
    final target = index.clamp(0, _payload.cards.length - 1);
    if (target == _index) return;
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  Future<void> _shareCurrent() async {
    if (_sharing) return;
    final index = _index;
    final card = _payload.cards[index];
    if (!card.isShareable) return;
    setState(() => _sharing = true);
    try {
      final executor = widget.shareExecutor ??
          ((key, c) => WrappedShareService.shareFromBoundary(
                key,
                card: c,
                year: _payload.year,
              ));
      final completed = await executor(_boundaryKeys[index], card);
      // Share reward (jot-server PR #138): exactly one report per
      // COMPLETED share of the deck's final (closing) card. None
      // on a cancelled sheet, none for any other card.
      if (completed && index == _payload.cards.length - 1) {
        unawaited(_reportFinalCardShare());
      }
    } catch (_) {
      // A share failure keeps the deck up (the streak rule).
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  /// One fire-and-forget attempt, no retry. Any failure is
  /// swallowed: the reward is a bonus, so it never blocks the
  /// share flow or shows the user an error.
  Future<void> _reportFinalCardShare() async {
    try {
      await widget._backendOrDefault.postWrappedShare(_payload.year);
    } catch (_) {
      // Failure-silent by design.
    }
  }

  static Future<File?> _defaultDownload(String url, Directory dir, int year) async {
    try {
      final client = TabsEnvironment.apiClient(null);
      final http.Response response;
      try {
        response = await client.get(Uri.parse(url))
            .timeout(const Duration(seconds: 120));
      } finally {
        client.close();
      }
      if (response.statusCode != 200) return null;
      final file = File(
        '${dir.path}${Platform.pathSeparator}tabs-wrapped-$year.mp4',
      );
      await file.writeAsBytes(response.bodyBytes, flush: true);
      return file;
    } catch (_) {
      return null;
    }
  }

  Future<void> _exportVideo() async {
    if (_exporting) return;
    // Capture all route-owned values synchronously. Neither rendering nor
    // saving depends on a viewer State remaining mounted after this point.
    final payload = _payload;
    final key = _exportKey;
    final store = _videoStore;
    final storeGeneration = store.exportGeneration;
    final backend = _exportBackend;
    final generationFuture = _presentedGeneration;
    final uploaderOverride = widget.videoUploader;
    final downloaderOverride = widget.videoDownloader;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final route = ModalRoute.of(context);
    final overlay = Overlay.of(context, rootOverlay: true);
    int? generation;
    OverlayEntry? exportHost;
    Directory? workDir;
    var failureText = "Couldn't prepare your Wrapped video. Please try again.";

    Future<bool> stillCurrent() async =>
        store.exportGeneration == storeGeneration &&
        (uploaderOverride != null ||
            (generation != null &&
                await backend.isMembershipSessionCurrent(generation))) &&
        store.exportGeneration == storeGeneration;

    void notify(String message) {
      if (messenger != null && messenger.mounted) {
        try {
          messenger.showSnackBar(SnackBar(content: Text(message)));
        } catch (_) {
          // A root navigation transition can temporarily have no Scaffold.
          // The saved video remains available in Wrapped.
        }
      }
    }

    _activeExports.value = {..._activeExports.value, key};
    setState(() => _videoError = null);
    notify('Making your Wrapped video. You can leave this page.');
    try {
      // Never export a private in-app face when a required share
      // variant is absent. The same guard as the original viewer.
      for (final card in payload.cards) {
        if (card.requiresShareVariant && !card.hasCompleteShareVariant) {
          failureText = 'Some cards are not ready to share. Open Wrapped again and retry.';
          throw StateError('share variant unavailable');
        }
      }
      // Root overlay, not a page subtree. The 1x1 clipped hosts are
      // noninteractive; they keep the render boundaries alive if the
      // user immediately closes Wrapped while frames are being made.
      if (payload.cards.isEmpty) throw StateError('empty deck');
      final keys = [for (final _ in payload.cards) GlobalKey()];
      final closingRows = payload.closingSummaryRows;
      var exportIndex = 0;
      exportHost = OverlayEntry(
        maintainState: true,
        builder: (_) => Positioned(
          top: 0,
          left: 0,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: WrappedShareCardHost(
                boundaryKey: keys[exportIndex],
                card: payload.cards[exportIndex],
                year: payload.year,
                closingRows: closingRows,
              ),
            ),
          ),
        ),
      );
      overlay.insert(exportHost);
      generation = await generationFuture;
      if (!await stillCurrent()) {
        if (mounted) {
          setState(() => _videoError = 'Your session changed. Open Wrapped again.');
        }
        return;
      }
      workDir = await WrappedShareService.createVideoWorkDirectory();
      await WidgetsBinding.instance.endOfFrame;
      failureText = "Couldn't render your Wrapped cards. Please try again.";
      final frames = <File>[];
      for (var i = 0; i < payload.cards.length; i++) {
        if (!await stillCurrent()) return;
        if (i != exportIndex) {
          // Only one extra full-resolution render host at a time; a large
          // deck must not double the viewer's retained artwork memory.
          exportIndex = i;
          exportHost.markNeedsBuild();
          await WidgetsBinding.instance.endOfFrame;
        }
        final file = await WrappedShareService.renderCardPng(
          keys[i],
          card: payload.cards[i],
          year: payload.year,
          outputDirectory: workDir,
        );
        if (file == null) throw StateError('frame render failed');
        frames.add(file);
      }
      // The frame host is no longer needed during the long encode.
      exportHost.remove();
      exportHost.dispose();
      exportHost = null;
      if (!await stillCurrent()) return;
      failureText = "Couldn't generate your Wrapped video on the server. Please try again.";
      final String? url;
      if (uploaderOverride != null) {
        url = await uploaderOverride(frames);
      } else {
        final result = await TabsBackend.forSession(generation!,
            () => backend.postWrappedVideo(payload.year, frames));
        url = result.url;
        if (url == null && result.diagnostic != null) {
          failureText = '$failureText\n${result.diagnostic}';
        }
      }
      if (!await stillCurrent()) return;
      if (url == null) throw StateError('video upload failed');
      failureText = "Couldn't download your Wrapped video. Please try again.";
      final mp4 = downloaderOverride != null
          ? await downloaderOverride(url)
          : await _defaultDownload(url, workDir, payload.year);
      if (!await stillCurrent()) return;
      if (mp4 == null) throw StateError('video download failed');
      failureText = "Couldn't save your Wrapped video on this device. Please try again.";
      final persisted = await store.saveFromFile(
        year: payload.year,
        source: mp4,
        owner: payload.userId,
        expectedClearGeneration: storeGeneration,
      );
      if (!await stillCurrent()) return;
      if (persisted != null) {
        if (mounted) setState(() => _localVideoFile = persisted);
        if (!mounted || route?.isCurrent != true) {
          notify('Your Wrapped video is ready. Open Wrapped to watch it.');
        }
      }
      // Preserve the existing share gesture while the original page is
      // still visible. Never surprise the user with a share sheet on
      // another screen, after navigation, or while the app is paused.
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (mounted && route?.isCurrent == true &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed)) {
        await WrappedShareService.shareFile(mp4);
      } else if (persisted == null) {
        throw StateError('video could not be saved');
      }
    } catch (_) {
      if (await stillCurrent()) {
        if (mounted) setState(() => _videoError = failureText);
        if (!mounted || route?.isCurrent != true) notify(failureText);
      }
    } finally {
      if (exportHost != null) {
        try {
          exportHost.remove();
          exportHost.dispose();
        } catch (_) {}
      }
      if (workDir != null) {
        try {
          await workDir.delete(recursive: true);
        } catch (_) {}
      }
      _activeExports.value = {..._activeExports.value}..remove(key);
    }
  }

  Future<void> _shareSavedVideo() async {
    final file = _localVideoFile;
    if (file == null || _sharing || _exporting) return;
    final generation = await _presentedGeneration;
    if (!mounted) return;
    if (widget.videoUploader == null &&
        (generation == null ||
            !await _exportBackend.isMembershipSessionCurrent(generation))) {
      return;
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => _sharing = true);
    try {
      await WrappedShareService.shareFile(file);
    } catch (_) {
      if (mounted) {
        setState(() => _videoError =
            "Couldn't share your Wrapped video. Please try again.");
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _defaultLaunchVideoPlayer(
    BuildContext context,
    WrappedVideoPlaybackSource source,
  ) {
    return Navigator.of(context).push(
      InPlacePageRoute<void>(
        builder: (_) => WrappedVideoPlayerScreen(
          source: source,
          year: _payload.year,
        ),
      ),
    );
  }

  Future<void> _playVideo() async {
    if (_openingVideo) return;
    setState(() {
      _openingVideo = true;
      _videoError = null;
    });
    try {
      Future<List<int>?> Function(String url)? fetcher;
      if (widget.videoDownloader != null) {
        fetcher = (url) async {
          final file = await widget.videoDownloader!(url);
          if (file == null) return null;
          return file.readAsBytes();
        };
      }
      final source = await _videoStore.resolvePlaybackSource(
        year: _payload.year,
        owner: _payload.userId,
        remoteUrl: _payload.videoUrl,
        remoteExpiresAt: _payload.videoExpiresAt,
        fetcher: fetcher,
      );
      if (source == null) {
        throw StateError('video unavailable');
      }
      if (mounted && source.isLocal && source.file != null) {
        setState(() => _localVideoFile = source.file);
      }
      if (!mounted) return;
      final launcher = widget.videoPlayerLauncher ?? _defaultLaunchVideoPlayer;
      await launcher(context, source);
    } catch (_) {
      if (mounted) {
        setState(() => _videoError =
            "Couldn't play your Wrapped video. Please try again.");
      }
    } finally {
      if (mounted) setState(() => _openingVideo = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Ship-marker reference: the marker string rides this build
    // path so the binary gate can grep it in libapp.so (DESIGN §11).
    final marker = kTabsWrappedMarker;
    final size = MediaQuery.sizeOf(context);
    final closingRows = _payload.closingSummaryRows;
    return Scaffold(
      key: ValueKey('wrappedViewer_$marker'),
      backgroundColor: kWrappedNavy,
      body: Stack(
        children: [
          // Offscreen share/video hosts — one per card, always in
          // the tree so any slide can render on demand.
          for (var i = 0; i < _payload.cards.length; i++)
            WrappedShareCardHost(
              boundaryKey: _boundaryKeys[i],
              card: _payload.cards[i],
              year: _payload.year,
              closingRows: closingRows,
            ),
          PageView.builder(
            controller: _pageController,
            scrollDirection: Axis.vertical,
            itemCount: _payload.cards.length,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (context, i) {
              final card = _payload.cards[i];
              return WrappedCardView(
                card: card,
                year: _payload.year,
                width: size.width,
                height: size.height,
                closingRows: closingRows,
              );
            },
          ),
          // Tap zones (prototype: left third back, rest forward).
          Positioned.fill(
            child: Row(
              children: [
                Expanded(
                  flex: 32,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => _goTo(_index - 1),
                  ),
                ),
                Expanded(
                  flex: 68,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => _goTo(_index + 1),
                  ),
                ),
              ],
            ),
          ),
          // Progress segments (prototype `.progress`).
          Positioned(
            top: MediaQuery.paddingOf(context).top + 10,
            left: 10,
            right: 10,
            child: Row(
              children: [
                for (var i = 0; i < _payload.cards.length; i++)
                  Expanded(
                    child: Container(
                      height: 3,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(
                        color: i <= _index
                            ? Colors.white
                            : Colors.white.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Header controls: close + video export.
          Positioned(
            top: MediaQuery.paddingOf(context).top + 24,
            left: 8,
            child: IconButton(
              key: const ValueKey('wrappedCloseButton'),
              tooltip: 'Close',
              icon: const Icon(Icons.close, size: 24, color: Colors.white),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
          // Per-slide share for the CURRENT slide (streak
          // placement language: a plain header-row icon button).
          // Rendered in the outer stack, above the tap zones, so
          // the tap always lands on the button.
          if (_payload.cards[_index].isShareable)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 24,
              right: 16,
              child: IconButton(
                key: ValueKey(
                    'wrappedShareButton_${_payload.cards[_index].cardId}'),
                tooltip: 'Share',
                icon: const Icon(
                  Icons.ios_share,
                  size: 22,
                  color: Colors.white,
                ),
                onPressed: _sharing ? null : () => unawaited(_shareCurrent()),
              ),
            ),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 24,
            right: 64,
            child: IconButton(
              key: const ValueKey('wrappedExportVideoButton'),
              tooltip: _exporting ? 'Generating video' :
                  _localVideoFile == null ? 'Export video' : 'Share video',
              icon: _exporting
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(
                      Icons.movie_outlined,
                      size: 22,
                      color: Colors.white,
                    ),
              onPressed: _exporting || _sharing ? null : () => unawaited(
                  _localVideoFile == null ? _exportVideo() : _shareSavedVideo()),
            ),
          ),
          if (_hasWatchableVideo)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 24,
              right: 112,
              child: IconButton(
                key: const ValueKey('wrappedPlayVideoButton'),
                tooltip: 'Watch video',
                icon: _openingVideo
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.play_circle_outline,
                        size: 24,
                        color: Colors.white,
                      ),
                onPressed:
                    _openingVideo ? null : () => unawaited(_playVideo()),
              ),
            ),
          if (_videoError != null)
            Positioned(
              left: 24,
              right: 24,
              bottom: 40,
              child: Text(
                _videoError!,
                key: const ValueKey('wrappedVideoError'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
        ],
      ),
    );
  }
}
