import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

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
/// and offers it through the system share sheet. Any failure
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
  bool _exporting = false;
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

  @override
  void dispose() {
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

  Future<File?> _defaultDownload(String url) async {
    try {
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) return null;
      final dir = await getTemporaryDirectory();
      // J-5 ruled filename form: tabs-wrapped-{year}.mp4 — the
      // local save keeps the hyphenated ruling form rather than
      // inventing its own (C-A1).
      final file = File(
        '${dir.path}${Platform.pathSeparator}'
        'tabs-wrapped-${_payload.year}.mp4',
      );
      await file.writeAsBytes(response.bodyBytes, flush: true);
      return file;
    } catch (_) {
      return null;
    }
  }

  Future<void> _exportVideo() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _videoError = null;
    });
    try {
      // J-1.2 / J-2.3: the video is an export, so every redacted
      // card in it renders from its share variant. A redacted
      // card whose variant is missing has NO safe export form —
      // fail the export plainly rather than let the in-app form
      // into a frame.
      for (final card in _payload.cards) {
        if (card.requiresShareVariant && !card.hasCompleteShareVariant) {
          throw StateError('share variant missing for ${card.cardId}');
        }
      }
      // Render every card to its story-size PNG, in deck order,
      // from the offscreen share hosts (the same boundaries the
      // per-slide share uses — the video matches the deck, D-2).
      final frames = <File>[];
      for (var i = 0; i < _payload.cards.length; i++) {
        final file = await WrappedShareService.renderCardPng(
          _boundaryKeys[i],
          card: _payload.cards[i],
          year: _payload.year,
        );
        if (file == null) {
          throw StateError('frame render failed');
        }
        frames.add(file);
      }
      final uploader = widget.videoUploader ??
          ((fs) => widget._backendOrDefault.postWrappedVideo(
                _payload.year,
                fs,
              ));
      final url = await uploader(frames);
      if (url == null) throw StateError('video upload failed');
      final downloader = widget.videoDownloader ?? _defaultDownload;
      final mp4 = await downloader(url);
      if (mp4 == null) throw StateError('video download failed');
      // Persist a local copy in app-private storage (fail-soft: if
      // persistence fails, sharing the downloaded copy still works).
      final persisted = await _videoStore.saveFromFile(
        year: _payload.year,
        source: mp4,
        owner: _payload.userId,
      );
      if (mounted && persisted != null) {
        setState(() => _localVideoFile = persisted);
      }
      await WrappedShareService.shareFile(mp4);
    } catch (_) {
      if (mounted) {
        setState(() => _videoError =
            "Couldn't make your Wrapped video. Please try again.");
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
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
              tooltip: 'Export video',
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
              onPressed: _exporting ? null : () => unawaited(_exportVideo()),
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
