import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

import 'wrapped_models.dart';
import 'wrapped_service.dart';
import 'wrapped_viewer.dart';

/// The quiet permanent entry point for Wrapped (DESIGN §2): the
/// Home drawer row and the Tools tile land here. It fetches the
/// year's payload and opens the viewer when one exists; before
/// NYE (or for an account with no Wrapped) it shows a plain
/// not-ready state. Opening the deck from here also stamps it
/// viewed, exactly like the presented moment does.
class WrappedEntryScreen extends StatefulWidget {
  final WrappedService? wrappedService;
  final SessionStore? sessionStore;

  /// Set only on the push-tap route: the presentation service this
  /// screen claimed in [routeForPushTap]. The screen releases the
  /// claim when its viewer closes (or it leaves without one).
  final WrappedPresentationService? pushTapClaim;

  const WrappedEntryScreen({
    super.key,
    this.wrappedService,
    this.sessionStore,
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
        pushTapClaim: held,
      ),
    );
  }

  @override
  State<WrappedEntryScreen> createState() => _WrappedEntryScreenState();
}

class _WrappedEntryScreenState extends State<WrappedEntryScreen> {
  bool _loading = true;
  bool _opened = false;
  bool _claimReleased = false;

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

  Future<void> _load() async {
    final payload = await _wrapped.fetchAvailable();
    if (!mounted) return;
    if (payload == null) {
      _releaseClaim();
      setState(() => _loading = false);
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
                child: Text(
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
