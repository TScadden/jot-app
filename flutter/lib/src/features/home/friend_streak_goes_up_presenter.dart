import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_screen.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/settings/report_generation_presenter.dart';

/// Friend Streak goes-up presentation (Dec 3, 2026, ACCEPTANCE
/// D1/D2): a hold-service + app-root presenter mirroring the
/// celebration pair. Stage order is celebration -> goes-up ->
/// chest: this presenter waits for the celebration to clear
/// before pushing its route, and the chest guard waits on this
/// service in turn.
///
/// The service has FOUR states because the chest guard must
/// distinguish "nothing coming" from "answer in flight":
///
///   idle --beginDeciding(dayKey)--> DECIDING --hold--> PENDING
///     ^                                |                    |
///     |                                +--skip/deadline--> idle
///     +---- route dismissed ---- SHOWING <-- presentHeld ---+
///
/// DECIDING is entered synchronously in Home._presentCompletion
/// (never for Midnight-Grace completions); the fetch runs later,
/// from the claim chain after the awaited streak push, and
/// DECIDING always resolves (hold or skip) in a finally. The
/// DECIDING deadline (5s) bounds how long the chest waits on a
/// decision: a fetch result landing after the deadline is
/// dropped, never presented (presenting after the chest would
/// invert the stage order).
class PendingFriendStreakGoesUp {
  final FriendStreaksDto dto;
  final String dayKey;
  final String clientTabsDate;

  /// Test/production seams forwarded to the screen.
  final Future<FriendStreaksDto?> Function()? refetch;
  final NudgeSender? nudgeSender;
  final TabsBackend? backend;

  const PendingFriendStreakGoesUp({
    required this.dto,
    required this.dayKey,
    required this.clientTabsDate,
    this.refetch,
    this.nudgeSender,
    this.backend,
  });
}

class FriendStreakGoesUpService {
  FriendStreakGoesUpService._();

  static final FriendStreakGoesUpService instance =
      FriendStreakGoesUpService._();

  /// Ship marker (dual anchor, Vera-ruled): this static const is
  /// referenced from [hold]'s path below; the second anchor is
  /// the ValueKey on the goes-up screen's card.
  static const String marker = 'friendStreakGoesUp';

  /// How long DECIDING may hold the stage (fetch timeout is 4s
  /// at the claim-chain call site; 1s of slack, then the chest
  /// proceeds and a late result is dropped).
  static const Duration decidingDeadline = Duration(seconds: 5);

  String? _decidingDayKey;
  DateTime? _decidingSince;
  PendingFriendStreakGoesUp? _pending;
  String? _showingDayKey;
  final Set<String> _settledDayKeys = {};
  void Function()? _presenter;

  /// Injectable clock for tests.
  DateTime Function() nowFn = DateTime.now;

  bool get isDeciding => _decidingDayKey != null;
  String? get decidingDayKey => _decidingDayKey;
  PendingFriendStreakGoesUp? get pending => _pending;
  bool get isShowing => _showingDayKey != null;

  bool get decidingExpired {
    final since = _decidingSince;
    if (_decidingDayKey == null || since == null) return false;
    return nowFn().difference(since) > decidingDeadline;
  }

  void registerPresenter(void Function() present) {
    _presenter = present;
    if (_pending != null) present();
  }

  void unregisterPresenter(void Function() present) {
    if (_presenter == present) _presenter = null;
  }

  /// Enter DECIDING for [dayKey]. No-op when the day is already
  /// decided, pending, showing, or settled (exactly-once).
  void beginDeciding(String dayKey) {
    if (_settledDayKeys.contains(dayKey)) return;
    if (_decidingDayKey == dayKey) return;
    if (_pending?.dayKey == dayKey) return;
    if (_showingDayKey == dayKey) return;
    _decidingDayKey = dayKey;
    _decidingSince = nowFn();
  }

  /// Resolve DECIDING into a held presentation. A decision for
  /// an expired DECIDING (or a day never begun / already settled)
  /// is dropped.
  void hold(PendingFriendStreakGoesUp goesUp) {
    // Marker reference: keeps the ship marker on the hold path.
    if (marker.isEmpty) return;
    if (_settledDayKeys.contains(goesUp.dayKey)) return;
    if (_pending?.dayKey == goesUp.dayKey) return;
    if (_showingDayKey == goesUp.dayKey) return;
    if (_decidingDayKey == goesUp.dayKey && decidingExpired) {
      skip(goesUp.dayKey);
      return;
    }
    if (_decidingDayKey == goesUp.dayKey) {
      _decidingDayKey = null;
      _decidingSince = null;
    }
    _pending = goesUp;
    _presenter?.call();
  }

  /// Resolve DECIDING (or drop a pending hold) with no
  /// presentation. Terminal for [dayKey].
  void skip(String dayKey) {
    if (_decidingDayKey == dayKey) {
      _decidingDayKey = null;
      _decidingSince = null;
    }
    if (_pending?.dayKey == dayKey) _pending = null;
    _settledDayKeys.add(dayKey);
  }

  void handleResumed() {
    if (_pending != null) _presenter?.call();
  }

  /// Consume [goesUp] and run [show]; the showing key clears
  /// when the route is dismissed and the day settles — dismissal
  /// never re-presents.
  Future<void> presentHeld(
    PendingFriendStreakGoesUp goesUp,
    Future<void> Function() show,
  ) async {
    if (!identical(_pending, goesUp)) return;
    _pending = null;
    _showingDayKey = goesUp.dayKey;
    try {
      await show();
    } finally {
      if (_showingDayKey == goesUp.dayKey) _showingDayKey = null;
      _settledDayKeys.add(goesUp.dayKey);
    }
  }

  @visibleForTesting
  void debugReset() {
    _decidingDayKey = null;
    _decidingSince = null;
    _pending = null;
    _showingDayKey = null;
    _settledDayKeys.clear();
    _presenter = null;
    nowFn = DateTime.now;
  }
}

/// App-root presenter for the goes-up screen: mounted between
/// the celebration presenter and the chest presenter in main.dart
/// (the stage order). While a hold is pending but the celebration
/// still owns the stage, it retries on a short timer until the
/// stage clears (the chest presenter's own pattern).
class FriendStreakGoesUpPresenter extends StatefulWidget {
  final Widget child;
  final GlobalKey<NavigatorState>? navigatorKey;
  final FriendStreakGoesUpService? service;
  final StreakCelebrationService? celebrationService;

  const FriendStreakGoesUpPresenter({
    super.key,
    required this.child,
    this.navigatorKey,
    this.service,
    this.celebrationService,
  });

  @override
  State<FriendStreakGoesUpPresenter> createState() =>
      _FriendStreakGoesUpPresenterState();
}

class _FriendStreakGoesUpPresenterState
    extends State<FriendStreakGoesUpPresenter>
    with WidgetsBindingObserver {
  FriendStreakGoesUpService get _service =>
      widget.service ?? FriendStreakGoesUpService.instance;
  StreakCelebrationService get _celebration =>
      widget.celebrationService ?? StreakCelebrationService.instance;

  late final void Function() _presentCallback = _tryPresent;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.registerPresenter(_presentCallback);
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryPresent());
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
    }
  }

  bool get _celebrationOwnsStage =>
      _celebration.pending != null || _celebration.isShowing;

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
    if (_celebrationOwnsStage) {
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
    unawaited(
      _service.presentHeld(
        pending,
        () => FriendStreakGoesUpScreen.show(
          navContext,
          dto: pending.dto,
          dayKey: pending.dayKey,
          clientTabsDate: pending.clientTabsDate,
          refetch: pending.refetch,
          nudgeSender: pending.nudgeSender,
          backend: pending.backend,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
