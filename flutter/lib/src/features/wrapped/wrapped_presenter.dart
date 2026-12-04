import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/features/home/chest_drop_presenter.dart';
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_presenter.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/settings/report_generation_presenter.dart';

import 'wrapped_device_aggregates.dart';
import 'wrapped_service.dart';
import 'wrapped_viewer.dart';

/// App-root presenter for Wrapped (DESIGN §2): on first app open
/// when a payload exists unviewed, the viewer presents once via
/// the presenter chain. Stage order: celebration → goes-up →
/// chest → Wrapped — this presenter waits for every earlier stage
/// to clear before pushing, retrying on the house 500 ms timer,
/// and holds across backgrounding (the pattern of
/// [FriendStreakGoesUpPresenter]).
///
/// The presenter also owns the opportunistic device-aggregate
/// upload trigger (DESIGN §6): its check runs on app open (and on
/// resume), throttled inside [WrappedDeviceAggregateSync] to at
/// most once per day, failure-silent, never blocking the moment.
class WrappedPresenter extends StatefulWidget {
  final Widget child;
  final GlobalKey<NavigatorState>? navigatorKey;
  final WrappedPresentationService? service;
  final WrappedService? wrappedService;
  final WrappedDeviceAggregateSync? aggregateSync;
  final SessionStore? sessionStore;
  final StreakCelebrationService? celebrationService;
  final FriendStreakGoesUpService? goesUpService;
  final ChestDropService? chestService;

  const WrappedPresenter({
    super.key,
    required this.child,
    this.navigatorKey,
    this.service,
    this.wrappedService,
    this.aggregateSync,
    this.sessionStore,
    this.celebrationService,
    this.goesUpService,
    this.chestService,
  });

  @override
  State<WrappedPresenter> createState() => _WrappedPresenterState();
}

class _WrappedPresenterState extends State<WrappedPresenter>
    with WidgetsBindingObserver {
  WrappedPresentationService get _service =>
      widget.service ?? WrappedPresentationService.instance;
  WrappedService get _wrapped =>
      widget.wrappedService ?? WrappedService();
  WrappedDeviceAggregateSync get _aggregateSync =>
      widget.aggregateSync ?? WrappedDeviceAggregateSync();
  SessionStore get _sessionStore => widget.sessionStore ?? SessionStore();
  StreakCelebrationService get _celebration =>
      widget.celebrationService ?? StreakCelebrationService.instance;
  FriendStreakGoesUpService get _goesUp =>
      widget.goesUpService ?? FriendStreakGoesUpService.instance;
  ChestDropService get _chest => widget.chestService ?? ChestDropService.instance;

  late final void Function() _presentCallback = _tryPresent;
  Timer? _retryTimer;
  bool _checkInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.registerPresenter(_presentCallback);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_check());
      _tryPresent();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.unregisterPresenter(_presentCallback);
    _retryTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _service.handleResumed();
      unawaited(_check());
    }
  }

  /// One availability check: session → payload → unviewed → hold.
  /// Also fires the throttled device-aggregate upload. Every step
  /// is failure-silent; a missing session or payload is a no-op.
  Future<void> _check() async {
    if (_checkInFlight) return;
    _checkInFlight = true;
    try {
      String? email;
      try {
        email = await _sessionStore.readEmail();
      } catch (_) {}
      if (email == null || email.trim().isEmpty) return;
      // Device aggregates (§6): opportunistic, once/day, silent.
      unawaited(_aggregateSync.maybeUpload(
        ownerEmail: email,
        year: DateTime.now().year,
      ));
      final payload = await _wrapped.fetchAvailable();
      if (payload == null) return;
      if (await _wrapped.isViewed(email, payload)) return;
      _service.hold(payload, email);
    } catch (_) {
      // Wrapped never blocks or breaks app open.
    } finally {
      _checkInFlight = false;
    }
  }

  bool get _earlierStageOwnsStage =>
      _celebration.pending != null ||
      _celebration.isShowing ||
      _goesUp.pending != null ||
      _goesUp.isShowing ||
      _goesUp.isDeciding ||
      _chest.next != null ||
      _chest.isShowing;

  void _tryPresent() {
    if (!mounted) return;
    if (_service.isShowing) return;
    final pending = _service.pending;
    if (pending == null) {
      _retryTimer?.cancel();
      _retryTimer = null;
      return;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return;
    }
    if (_earlierStageOwnsStage) {
      _retryTimer ??= Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => _tryPresent(),
      );
      return;
    }
    _retryTimer?.cancel();
    _retryTimer = null;
    final navContext =
        (widget.navigatorKey ?? reportPresentationNavigatorKey).currentContext;
    if (navContext == null) return;
    final email = _service.pendingEmail ?? '';
    unawaited(
      _service.presentHeld(
        pending,
        () => WrappedViewerScreen.show(
          navContext,
          payload: pending,
          onViewed: () =>
              unawaited(_wrapped.markViewed(email, pending)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
