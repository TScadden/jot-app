import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_open_flow.dart';
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_presenter.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/settings/report_generation_presenter.dart';

/// Chest auto-present (CHESTS package, Nov 26, 2026; auto-present
/// package, Dec 3, 2026 — founder direction: a fresh chest "will
/// show up immediately after the other screens and the user
/// doesn't have to go in and click open themselves").
///
/// Presentation is decoupled from Home's lifecycle exactly like
/// the streak celebration (Nov 21, 2026 precedent): Home's
/// settlement path hands every fresh drop to [ChestDropService],
/// and the app-root [ChestDropPresenter] pushes the chest open
/// flow DIRECTLY on the root navigator once no celebration is
/// pending or showing — there is no "Open now / Later" dialog in
/// the production path anymore. The flow is pushed in deferred
/// mode: presenting it makes no open call; the call fires on the
/// user's first chance tap, and closing the flow before that tap
/// files the chest to the inbox unopened (the old "Later"). A
/// drop held while the app is backgrounded is presented on the
/// next foreground.
///
/// Drops present one at a time, in the order they were handed
/// over (payload order): the service holds a FIFO queue, and when
/// a flow closes — opened, revealed-and-continued, or backed out
/// unengaged — the next queued chest presents. A backed-out chest
/// never re-enters the queue in the same run.
class ChestDropService {
  ChestDropService._();

  static final ChestDropService instance = ChestDropService._();

  final List<ChestDrop> _queue = [];

  /// Ids already presented this run: a drop presents exactly
  /// once, however often it is re-handed (re-syncs, resume
  /// events, presenter re-registration).
  final Set<String> _presentedIds = {};

  ChestDrop? _current;
  bool _showing = false;
  void Function()? _presenter;

  /// The next drop to present (the queue head), or null.
  ChestDrop? get next => _queue.isEmpty ? null : _queue.first;
  int get queueLength => _queue.length;
  bool get isShowing => _showing;

  /// The drop whose flow is currently on stage, or null.
  ChestDrop? get current => _current;

  void registerPresenter(void Function() present) {
    _presenter = present;
    if (_queue.isNotEmpty) present();
  }

  void unregisterPresenter(void Function() present) {
    if (_presenter == present) _presenter = null;
  }

  /// Hand a fresh drop to the presenter: it joins the FIFO queue
  /// (duplicates — already queued, showing, or presented this
  /// run — are no-ops; the chest is in the inbox either way).
  void hold(ChestDrop drop) {
    if (_presentedIds.contains(drop.id)) return;
    if (_current?.id == drop.id) return;
    if (_queue.any((d) => d.id == drop.id)) return;
    _queue.add(drop);
    _presenter?.call();
  }

  /// Hand a whole settlement sync's fresh drops over, in order.
  void holdAll(Iterable<ChestDrop> drops) {
    for (final drop in drops) {
      hold(drop);
    }
  }

  /// R2 re-presentation (Dec 3, 2026): hand the UNOPENED
  /// inventory over for presentation — the app-open trigger for
  /// a chest the user backed out of unengaged in an earlier run.
  /// Before R2 this trigger did NOT exist: the app-open sync was
  /// a plain inventory refresh whose backlog explicitly never
  /// prompted, and a backed-out chest was reachable only through
  /// the Gem Store's "Your Chests" inbox — the section R2
  /// removes. The [_presentedIds] guard still applies within a
  /// run (a backed-out chest never re-presents in the SAME run);
  /// a new run starts with an empty presented set, so the chest
  /// presents again. Presentation is deferred-start exactly like
  /// a fresh drop: it NEVER fires the open call — the engagement
  /// gate is unchanged, and an unopened chest is never consumed
  /// by being shown.
  void holdInventory(Iterable<ChestItem> items) {
    for (final item in items) {
      hold(ChestDrop(id: item.id, tier: item.tier));
    }
  }

  void handleResumed() {
    if (_queue.isNotEmpty) _presenter?.call();
  }

  /// Consume the queue head and run [show] for it. The head is
  /// dequeued BEFORE the show so the drop presents exactly once;
  /// when the flow closes, the next queued drop is attempted.
  Future<void> presentNext(
    Future<void> Function(ChestDrop drop) show,
  ) async {
    if (_showing || _queue.isEmpty) return;
    final drop = _queue.removeAt(0);
    _presentedIds.add(drop.id);
    _current = drop;
    _showing = true;
    try {
      await show(drop);
    } finally {
      _showing = false;
      _current = null;
    }
    if (_queue.isNotEmpty) _presenter?.call();
  }

  @visibleForTesting
  void debugReset() {
    _queue.clear();
    _presentedIds.clear();
    _current = null;
    _showing = false;
    _presenter = null;
  }
}

/// App-root presenter for chest drops: mounted once above the
/// app's Navigator alongside [StreakCelebrationPresenter]. While
/// a drop is queued but the celebration still owns the stage, it
/// retries on a short timer until the stage clears.
class ChestDropPresenter extends StatefulWidget {
  final Widget child;
  final GlobalKey<NavigatorState>? navigatorKey;
  final ChestDropService? service;
  final ChestService? chestService;

  const ChestDropPresenter({
    super.key,
    required this.child,
    this.navigatorKey,
    this.service,
    this.chestService,
  });

  @override
  State<ChestDropPresenter> createState() => _ChestDropPresenterState();
}

class _ChestDropPresenterState extends State<ChestDropPresenter>
    with WidgetsBindingObserver {
  ChestDropService get _service => widget.service ?? ChestDropService.instance;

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

  /// Stage order (D2): celebration -> goes-up -> chest. The
  /// chest waits while goes-up is DECIDING (within its deadline),
  /// PENDING, or SHOWING; an expired DECIDING no longer holds it.
  bool get _celebrationOwnsStage =>
      StreakCelebrationService.instance.pending != null ||
      StreakCelebrationService.instance.isShowing ||
      FriendStreakGoesUpService.instance.pending != null ||
      FriendStreakGoesUpService.instance.isShowing ||
      (FriendStreakGoesUpService.instance.isDeciding &&
          !FriendStreakGoesUpService.instance.decidingExpired);

  void _tryPresent() {
    if (!mounted) return;
    if (_service.isShowing) return;
    if (_service.next == null) {
      _retryTimer?.cancel();
      _retryTimer = null;
      return;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return;
    }
    if (_celebrationOwnsStage) {
      // The chest belongs AFTER the celebration: poll until the
      // celebration route has been dismissed.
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
      _service.presentNext((drop) async {
        await showChestOpenFlow(
          navContext,
          chest: ChestItem(id: drop.id, tier: drop.tier, kind: drop.kind),
          service: widget.chestService,
          deferredStart: true,
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
