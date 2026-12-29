import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

import 'wrapped_models.dart';
import 'wrapped_service.dart';
import 'wrapped_video_player.dart';
import 'wrapped_video_store.dart';
import 'wrapped_viewer.dart';

/// The quiet permanent entry point for Wrapped (DESIGN §2): the
/// Home drawer row and the Tools tile land here. It fetches the
/// year's payload and opens the viewer when one exists; before
/// NYE (or for an account with no Wrapped) it shows a plain
/// not-ready state. Opening the deck from here also stamps it
/// viewed, exactly like the presented moment does.
///
/// When no payload is available (offline, or the server's viewing
/// window has closed) but the signed-in account saved its Wrapped
/// video on this device, the screen offers to replay that file. The
/// replay is local only: no deck, no viewed stamp, no server call.
class WrappedEntryScreen extends StatefulWidget {
  final WrappedService? wrappedService;
  final SessionStore? sessionStore;
  final WrappedVideoStore? videoStore; // [WrappedVideoStore.instance]

  /// Set only on the push-tap route: the presentation service this
  /// screen claimed in [routeForPushTap]. The screen releases the
  /// claim when its viewer closes (or it leaves without one).
  final WrappedPresentationService? pushTapClaim;

  const WrappedEntryScreen({
    super.key,
    this.wrappedService,
    this.sessionStore,
    this.videoStore,
    this.pushTapClaim,
  });

  /// The wrapped_ready push-tap destination (J-13: "Tap to see
  /// your year, card by card"): the same entry screen the drawer
  /// and Tools tile open — it fetches the year's payload, opens
  /// the viewer and stamps it viewed (or shows the not-ready
  /// state). Returns null — open nothing — when the app-root
  /// [WrappedPresenter] already holds or is showing the deck, so
  /// a tap that lands while the presented moment is up never
  /// stacks a second viewer. Otherwise the route claims the
  /// service ([WrappedPresentationService.claimForPushTap]) so a
  /// hold that lands while this screen fetches or shows its deck
  /// is declined by the presenter (C-1: never two viewers, in
  /// either fetch order).
  static Route<void>? routeForPushTap({
    WrappedPresentationService? presentation,
    WrappedService? wrappedService,
    SessionStore? sessionStore,
    WrappedVideoStore? videoStore,
    bool reducedMotion = false,
  }) {
    final held = presentation ?? WrappedPresentationService.instance;
    if (held.isShowing || held.pending != null) return null;
    if (!held.claimForPushTap()) return null;
    return SlidePageRoute<void>(
      reducedMotion: reducedMotion,
      builder: (_) => WrappedEntryScreen(
        wrappedService: wrappedService,
        sessionStore: sessionStore,
        videoStore: videoStore,
        pushTapClaim: held,
      ),
    );
  }

  @override
  State<WrappedEntryScreen> createState() => _WrappedEntryScreenState();
}

typedef _Owner = ({int generation, String id, String email});
typedef _Replay = ({_Owner owner, int year, WrappedVideoPlaybackSource source});

class _WrappedEntryScreenState extends State<WrappedEntryScreen> {
  bool _loading = true;
  bool _opened = false;
  bool _claimReleased = false;
  bool _openingReplay = false;

  _Replay? _replay;

  WrappedService get _wrapped => widget.wrappedService ?? WrappedService();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _releaseClaim();
    super.dispose();
  }

  /// Ends the push-tap claim once; no-op off the push-tap route.
  void _releaseClaim({WrappedPayload? shown, String? email}) {
    if (_claimReleased) return;
    _claimReleased = true;
    widget.pushTapClaim?.releasePushTapClaim(shown: shown, email: email);
  }

  // Read one consistent snapshot under the session lock. Never hold the
  // lock across file I/O, which could otherwise delay logout.
  Future<_Owner?> _currentOwner() async {
    final session = widget.sessionStore ?? SessionStore();
    try {
      return await session.withCredentials<_Owner?>((generation) async {
        if (generation == null || (await session.readToken() ?? '').isEmpty) {
          return null;
        }
        final id = (await session.readUserId() ?? '').trim();
        final email = (await session.readEmail() ?? '').trim();
        if (id.isEmpty && email.isEmpty) return null;
        return (generation: generation, id: id, email: email);
      });
    } catch (_) {
      return null;
    }
  }

  Future<_Replay?> _findSavedVideo({_Replay? offered}) async {
    final owner = await _currentOwner();
    if (!mounted ||
        owner == null ||
        (offered != null && offered.owner != owner)) {
      return null;
    }
    final store = widget.videoStore ?? WrappedVideoStore.instance;
    final years = offered == null
        ? _wrapped.localReplayYears()
        : [offered.year];
    for (final year in years) {
      final file = await store.localFile(
        year: year,
        owner: owner.id.isEmpty ? owner.email : owner.id,
      );
      if (!mounted) return null;
      if (file != null) {
        return (
          owner: owner,
          year: year,
          source: WrappedVideoPlaybackSource.local(file),
        );
      }
      // A hit is checked by the caller immediately before display or playback.
      if (await _currentOwner() != owner || !mounted) return null;
    }
    return null;
  }

  Future<void> _playSavedVideo() async {
    final offered = _replay;
    if (_openingReplay || offered == null) return;
    _openingReplay = true;
    try {
      final saved = await _findSavedVideo(offered: offered);
      if (!mounted) return;
      if (saved == null || await _currentOwner() != saved.owner) {
        if (mounted) setState(() => _replay = null);
        return;
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        InPlacePageRoute<void>(
          builder: (_) =>
              WrappedVideoPlayerScreen(source: saved.source, year: saved.year),
        ),
      );
      if (!mounted) return;
      if (await _currentOwner() != saved.owner && mounted) {
        setState(() => _replay = null);
      }
    } finally {
      _openingReplay = false;
    }
  }

  Widget _buildReplay(int year) {
    return Column(
      key: const ValueKey('wrappedLocalReplay'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Your $year Wrapped video is saved on this device.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 15,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          key: const ValueKey('wrappedLocalReplayButton'),
          style: FilledButton.styleFrom(
            backgroundColor: NotelColors.primary,
            foregroundColor: Colors.white,
          ),
          onPressed: () => unawaited(_playSavedVideo()),
          icon: const Icon(Icons.play_circle_outline),
          label: const Text('Watch video'),
        ),
      ],
    );
  }

  Future<void> _load() async {
    final payload = await _wrapped.fetchAvailable();
    if (!mounted) return;
    if (payload == null) {
      _releaseClaim();
      final saved = await _findSavedVideo();
      final valid = saved != null && await _currentOwner() == saved.owner;
      if (!mounted) return;
      setState(() {
        _loading = false;
        _replay = valid ? saved : null;
      });
      return;
    }
    String? email;
    try {
      email = await (widget.sessionStore ?? SessionStore()).readEmail();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _loading = false;
      _opened = true;
    });
    await WrappedViewerScreen.show(
      context,
      payload: payload,
      onViewed: () {
        if (email != null && email.trim().isNotEmpty) {
          unawaited(_wrapped.markViewed(email, payload));
        }
      },
    );
    _releaseClaim(shown: payload, email: email);
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          'Wrapped',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: Center(
        child: _loading || _opened
            ? const CircularProgressIndicator(color: NotelColors.primary)
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: _replay != null
                    ? _buildReplay(_replay!.year)
                    : Text(
                        "Your Wrapped isn't ready yet. "
                        'It arrives at the end of the year.',
                        key: const ValueKey('wrappedNotReady'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 15,
                          height: 1.5,
                        ),
                      ),
              ),
      ),
    );
  }
}
