part of 'home_screen.dart';

/// Cosmetics, gems, badges and Tabs Wrapped data.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update].
extension _HomeRewards on _HomeScreenState {
  /// The cosmetics service this Home refreshes (the injected one
  /// in tests, the app singleton otherwise).
  CosmeticsService get _cosmetics =>
      widget.cosmeticsService ?? CosmeticsService.instance;

  /// Gem Store cosmetics app-open refresh (Bandit cosmetics
  /// cold-start fix, Nov 29, 2026): fired from initState in
  /// parallel with everything else Home loads — NEVER sequenced
  /// behind the gems settle chain. The equipped look the Bandit
  /// slot renders comes from the profile payload (the shared TTL
  /// pull — no extra fetch). Fail-soft with its OWN try/catch:
  /// a failure here touches nothing else, and nothing else's
  /// failure can skip this refresh.
  Future<void> _refreshCosmeticsOnOpen() async {
    try {
      await _cosmetics.refreshFromProfile();
    } catch (e, st) {
      CrashReporting.captureError(
        e,
        stackTrace: st,
        staticMessage: 'cosmetics app-open refresh failed',
      );
    }
  }

  /// Gems app-open sync (see the settle call site): pull balance
  /// in, queued grants retried, perfect week settle-checked. The
  /// GemService listener mirrors any new balance into the pill.
  Future<void> _syncGemsOnOpen(StreakState engineState) async {
    try {
      // Bound discipline (Vera server review): retried grants are
      // validated against the pushed blob, so the settled record
      // is pushed (awaited) BEFORE the retry flush runs.
      try {
        await _healthRepo.pushStreakRecord(
          streakCurrent(engineState, tabsDayAnchor(DateTime.now())),
          streakBest(engineState),
          jsonEncode(engineState.toJson()),
        );
      } catch (_) {
        // The flush below still runs; refusals stay queued.
      }
      final pulled = await _healthRepo.loadGemBalance();
      GemService.instance.adoptServerBalance(pulled);
      await GemService.instance.onAppOpen(
        state: engineState,
        now: DateTime.now(),
      );
      // Chests app-open sync: refresh the pill badge + inventory.
      // R2 (Dec 3, 2026): the synced UNOPENED inventory is handed
      // to the chest presenter — this is the re-presentation
      // trigger for a chest backed out of unengaged in an earlier
      // run (the Gem Store "Your Chests" inbox it used to wait in
      // is removed). Presentation is deferred-start: showing the
      // chest never fires the open call (the engagement gate is
      // unchanged) and never consumes it. Within this run the
      // presenter's presented-set still blocks a second showing.
      final chestInventory = await ChestService.instance.syncInventory();
      if (chestInventory != null) {
        ChestDropService.instance.holdInventory(chestInventory);
      }
      // NOTE (Nov 29, 2026): the Gem Store cosmetics app-open
      // refresh no longer runs here — it fires independently at
      // Home init (see _refreshCosmeticsOnOpen) so this settle
      // chain can never block or skip it.
    } catch (e, st) {
      // The last server balance stands; the next open retries.
      // The failure is recorded in the service's diagnostics
      // state and reported — never swallowed silently (the
      // Nov 20, 2026 grants fix: this catch-all class hid the
      // dead grant path).
      GemService.instance.recordSyncError(e);
      CrashReporting.captureError(
        e,
        stackTrace: st,
        staticMessage: 'gems app-open sync failed',
      );
    }
  }

  /// Badges — settlement sync (BADGES package): the badge
  /// evaluation runs at the SAME app-open settlement point as the
  /// streak engine (this settle), never on a timer. The full
  /// inputs load (log pull + HC history scan) is day-gated inside
  /// the service hook below, so it costs once a day; queued gem
  /// grants retry at every settle. Newly granted rungs surface as
  /// ONE unlock dialog (Juno §8). Fail-soft throughout: a badge
  /// failure never touches the streak/gems flows.
  Future<void> _syncBadgesOnOpen(StreakState engineState) async {
    try {
      final svc = BadgeService.instance;
      if (!await svc.needsEvaluation(DateTime.now())) {
        await svc.retryPending();
        return;
      }
      final loaded = await loadBadgeInputs(
        backend: _backend,
        hc: _healthRepo.hc,
        streakState: engineState,
      );
      final batch = await svc.evaluate(
        inputs: loaded.inputs,
        blockedMetrics: loaded.blockedMetrics,
        now: DateTime.now(),
      );
      if (batch != null && mounted) {
        await showDialog<void>(
          context: context,
          builder: (_) => BadgeUnlockDialog(batch: batch),
        );
      }
    } catch (e, st) {
      // The next settle retries; nothing is fabricated. The
      // failure is recorded in the service's diagnostics state
      // and reported — never swallowed silently (Nov 20, 2026
      // grants fix).
      BadgeService.instance.recordSyncError(e);
      CrashReporting.captureError(
        e,
        stackTrace: st,
        staticMessage: 'badges app-open sync failed',
      );
    }
  }

  /// Badges screen refresh (its onRefresh): a forced evaluation
  /// against the store's current settled state. Grants made here
  /// render on the screen itself — no dialog from this path.
  Future<void> _refreshBadges() async {
    try {
      final loaded = await loadBadgeInputs(
        backend: _backend,
        hc: _healthRepo.hc,
        streakState: StreakStore.instance.state,
      );
      await BadgeService.instance.evaluate(
        inputs: loaded.inputs,
        blockedMetrics: loaded.blockedMetrics,
        now: DateTime.now(),
        force: true,
      );
    } catch (e) {
      // Recorded, never silent (Nov 20, 2026 grants fix).
      BadgeService.instance.recordSyncError(e);
    }
  }

  WrappedService get _wrappedService =>
      widget.wrappedService ?? WrappedService();

  /// Loads the year's Wrapped (if one exists) and its viewed
  /// state; the banner renders only for an existing, unviewed
  /// payload. Failure-silent: no Wrapped, no banner.
  Future<void> _loadWrapped() async {
    try {
      final payload = await _wrappedService.fetchAvailable();
      if (!mounted) return;
      if (payload == null) {
        _update(() => _wrappedPayload = null);
        return;
      }
      final email = widget.email ?? '';
      final viewed =
          email.isEmpty ? true : await _wrappedService.isViewed(email, payload);
      if (!mounted) return;
      _update(() {
        _wrappedPayload = payload;
        _wrappedViewed = viewed;
      });
    } catch (_) {}
  }
}
