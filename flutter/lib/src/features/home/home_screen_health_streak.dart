part of 'home_screen.dart';

/// Health data load and streak settlement.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update]. Methods used as tear-offs (listeners,
/// callbacks) stay on the State class: extension tear-offs are not
/// equal to each other, so removeListener would miss them.
extension _HomeHealthStreak on _HomeScreenState {
  /// Loads today's vitals + streaks once per mount. Everything is
  /// honest-empty on failure: the repository never throws, and any
  /// individual piece simply stays null/"--".
  ///
  /// Round 16 — stale-while-revalidate: the completed load is written
  /// into [HomeDataCache] (memory + disk) and the UI only rebuilds when
  /// the fresh data actually differs from what was seeded. A failed
  /// refresh keeps the old cache — the numbers never flash empty.
  /// Background updates never animate: the once-per-day count-up gate
  /// (round 15c) already fired for this view, so CountUp renders
  /// instantly.
  Future<void> _loadHealthData() async {
    // Round 60 — the streak load (a backend sync pull) is
    // INDEPENDENT of the Health Connect status/vitals chain, so its
    // future starts FIRST and runs concurrently with them. At base
    // it ran strictly after the vitals load completed — and because
    // this method set state only once at the end, the already-landed
    // vitals were held hostage behind the streak's second pull
    // (measured: fresh values at ~2× the pull latency; now ~1×).
    // The pull itself is single-flight app-wide (TabsBackend), so
    // this future, the counters load, the feeling load, and the
    // vitals log-count all share ONE network request.
    final streakFuture = _healthRepo.loadStreak();
    // Streak open-paint fix (Dec 6, 2026): the app-open settlement
    // starts off THIS pull's landing — not at this load's tail,
    // where it used to sit behind the Health Connect probe +
    // vitals awaits below. That sequencing starved the settled
    // write (the pill flame's lit flag is written on a plain open
    // ONLY by the settlement) for the whole length of any HC
    // stall: the founder's open showed the cached counters with
    // the flame grey until he navigated to the streak screen —
    // whose tap path starts this same settle directly — and back.
    // The settle runs its own gated record pull and is fail-soft
    // end to end; the terminal block below still reads the pull
    // for the provisional apply, and its _streakSettleLanded
    // guards arbitrate the two writers in either landing order.
    unawaited(streakFuture.then((_) {
      _streakSettle = _settleStreakWithEngine();
      unawaited(_streakSettle!);
    }));
    final hc = _healthRepo.hc;
    // Round 23 — track the full status enum, not just connected/not.
    // Phase 2 PR-2 — the status now comes from ONE
    // probeAvailability() snapshot (the snapshot never throws):
    // stale arrives as DATA ([HcAvailability.staleWedged]), and an
    // UNKNOWN grant layer (status null, bridge error) presents
    // exactly as the old generic catch did — the notConnected
    // fallback, no code anywhere. The bridge code goes to logs
    // only (Juno condition 1).
    final snapshot = await hc.probeAvailability();
    if (snapshot.bridgeErrorCode != null) {
      debugPrint(
          'Home HC status check failed [${snapshot.bridgeErrorCode}]');
    }
    // iOS surface truth (Juno Heart/Home addendum §3.0): the
    // banner's iOS state comes from the iOS probe ALONE — never
    // derived from the Android snapshot above (whose null-status →
    // notConnected fallback would paint State 3 as "isn't
    // connected"). The probe never throws by contract; the
    // catch-all keeps a platform surprise banner-silent.
    IosHealthAvailabilityState? iosHealthState;
    if (hc.isIOS) {
      try {
        iosHealthState = (await hc.probeIosAvailability()).state;
      } catch (_) {
        iosHealthState = null;
      }
    }
    final staleGrant = snapshot.staleWedged;
    final HealthConnectStatus status;
    if (staleGrant || snapshot.status == null) {
      // Stale and unknown both present through the notConnected
      // fallback status; the stale flag apart selects the ruled
      // stale copy for the wedged state.
      status = HealthConnectStatus.notConnected;
    } else {
      status = snapshot.status!;
    }
    // HC Grant Hardening §3.4 — the vitals load gates PER TYPE
    // off this same snapshot (no second probe, no global
    // verdict): a missing or wedged permission degrades only its
    // own type in the strip.
    // VERA-OWNERATOMIC V2 — the session account owner-qualifies
    // the repository's history-store sleep fallback.
    final vitals = await _healthRepo.loadTodayVitals(
        snapshot: snapshot, sessionEmail: widget.email);
    // §3.2 — Home's wedged state: the snapshot's stale-wedged
    // probe evidence, or this load's own core-read wedge
    // evidence.
    final wedged = staleGrant || vitals.coreReadWedged;
    // Home First-Paint package (Nov 24, 2026, F3) — the vitals
    // repaint is DECOUPLED from the streak pull: vitals (and the
    // status fields this load already knows) are applied in their
    // own setState as soon as loadTodayVitals lands, instead of
    // waiting for the single terminal setState that also awaits
    // streakFuture below (PROFILE.md §2.3(2)). PAINT TIMING ONLY:
    // the terminal block below is unchanged — the provisional
    // streak apply rule, the settled-writer exclusivity, the
    // unawaited settle start, and the Daily Score re-run all keep
    // their exact order and conditions. The terminal
    // cache.applyVitals re-apply is a no-op when this early apply
    // already landed (identical values report no change), so the
    // terminal setState still fires exactly when the streak
    // provisional apply or a not-yet-applied status change needs
    // it.
    if (mounted) {
      final vitalsChanged = HomeDataCache.instance.applyVitals(vitals);
      final statusChangedEarly = status != _hcStatus ||
          staleGrant != _hcStaleGrant ||
          wedged != _hcWedged ||
          iosHealthState != _iosHealthState;
      if (vitalsChanged || statusChangedEarly) {
        _update(() {
          _vitals = HomeDataCache.instance.snapshot.vitals ?? vitals;
          _iosHealthState = iosHealthState;
          _hcStatus = status;
          _hcStaleGrant = staleGrant;
          _hcWedged = wedged;
          if (!wedged) {
            _hcRepairSecondStep = false;
            _hcRepairError = null;
          }
        });
      }
    }
    final streak = await streakFuture;
    // Streak engine (Lab package Nov 4, 2026; authoritative
    // pipeline VC 100115) — the engine settles today against the
    // server profile record (including the monthly save for a
    // single missed day) OFF this load's critical path: the pulled
    // counters flow through exactly as before, and the engine's
    // settled values swap in silently when they land — the same
    // stale-while-revalidate idiom as the rest of this load. The
    // engine is NEVER awaited here: its store is a real platform
    // channel, and awaiting real I/O in this path stalls every
    // fake-async-driven flow (the harness deadlock lesson). The
    // settle itself was started off the streak pull's landing at
    // the top of this load (Dec 6, 2026 open-paint fix — it no
    // longer waits for the Health Connect chain above); its
    // future is kept in [_streakSettle] so the streak screen's
    // tap target can await the SAME settle instead of ever
    // evaluating on its own. See [_settleStreakWithEngine].
    final cache = HomeDataCache.instance;
    // C-02a — a FAILED streak pull (succeeded: false) is not data:
    // its nulls must not overwrite the cached streak (the cache's
    // own contract: a failed refresh keeps the old cache), in the
    // cache via applyStreak or on screen via the setState below.
    // Only a successful pull — including a confirmed-empty one —
    // applies. The engine settle may still swap in seeded values.
    final streakOk = streak.succeeded;
    // Streak-bugs fix (Bug 3): the pulled counters are
    // PROVISIONAL. They seed the pills only until this mount's
    // engine settlement lands; from then on the settled state is
    // the ONLY writer of the pills and the cache, so Home can
    // never sit on raw profile counters (27/68) that the streak
    // screen's settled evaluation disagrees with (0). One settled
    // state, read by Home, the streak screen, the celebration,
    // and the widget, refreshed at the same moments: app-open
    // settlement, summary completion, purchase grant, restore.
    final changed = cache.applyVitals(vitals) |
        (streakOk && !_streakSettleLanded
            ? cache.applyStreak(streak.current, streak.best)
            : false);
    // Persist in the background; never block the UI on storage.
    unawaited(cache.persist());
    // Round 60 — launch milestone: the background refresh has landed
    // (this fires on every Home load, but LaunchTrace keeps the
    // first mark only — the cold-start one).
    LaunchTrace.instance.mark(LaunchTrace.homeFreshData);
    if (!mounted) return;
    // Round 23 — a status-only change (e.g. the fresh load found the
    // same empty vitals the cache already held, but now we KNOW the
    // connection state) must also rebuild, or the banner never lands.
    final statusChanged = status != _hcStatus ||
        staleGrant != _hcStaleGrant ||
        wedged != _hcWedged ||
        iosHealthState != _iosHealthState;
    if (changed || statusChanged) {
      _update(() {
        _vitals = HomeDataCache.instance.snapshot.vitals ?? vitals;
        _iosHealthState = iosHealthState;
        // C-02a — on a failed streak pull the seeded pills stand.
        // Bug 3 — and once the settlement has landed, the settled
        // values stand: provisional counters never overwrite them.
        if (streakOk && !_streakSettleLanded) {
          _currentStreak = streak.current;
          _bestStreak = streak.best;
        }
        _hcStatus = status;
        _hcStaleGrant = staleGrant;
        _hcWedged = wedged;
        // The repair card's second step belongs to its incident:
        // a cleared wedge takes the second step with it.
        if (!wedged) {
          _hcRepairSecondStep = false;
          // A failed attempt's error line belongs to the same
          // incident: reads flowing again takes it too.
          _hcRepairError = null;
        }
      });
    }
    // R70 fix pass (Vera F2) — a completed health-data load re-runs
    // the Daily Score read: the load's fire-and-forget history
    // capture (HealthRepository._triggerHistoryCapture) lands
    // during/after this load, and its post-capture engine run is
    // what scores today — the circle must pick that score up
    // instead of staying frozen at whatever the initState race
    // read. Every refresh path that calls _loadHealthData (the
    // feeling check-in, the connections return) inherits this.
    unawaited(_loadDailyScore());
  }

  /// The streak-record pull for [_settleStreakWithEngine], taken
  /// under the Midnight Grace gate (Vera C1): returns the pulled
  /// record only when settlement is not deferred at the moment
  /// the pull LANDS, and null when a live grace window defers the
  /// settle (the grace-end handler re-runs it). When the only
  /// deferral is an unresolved crossing evaluation, this waits
  /// for the evaluation and loops — re-checking, then re-pulling
  /// fresh — so the settle proceeds in this same call when the
  /// crossing resolves with no window, and defers (null) when a
  /// window opened. The loop is bounded by the crossing itself:
  /// evaluations resolve in seconds and happen once per boundary.
  Future<
      ({
        bool succeeded,
        int? current,
        int? best,
        String? stateJson,
        int? purchasedFreezes
      })?> _pullStreakRecordGated() async {
    while (true) {
      final grace = _grace;
      if (grace?.settlementDeferred ?? false) {
        if (grace!.isActive) return null;
        await grace.waitForCrossingEvaluation();
        continue;
      }
      final pulled = await _healthRepo.loadStreakRecord();
      // TOCTOU re-check: the boundary may have been crossed while
      // this pull was in flight (a window opened, or a crossing
      // evaluation started). Never hand a record to recordOpen
      // while the gate has since closed.
      final graceAfter = _grace;
      if (graceAfter?.settlementDeferred ?? false) {
        if (graceAfter!.isActive) return null;
        await graceAfter.waitForCrossingEvaluation();
        continue;
      }
      return pulled;
    }
  }

  /// The bounded re-settlement hook for [_settleStreakWithEngine]
  /// (Nov 25, 2026): resolves each candidate past day's inputs
  /// through the SAME resolution path as a live completeness
  /// evaluation ([_resolveCompletionInputs], per-day), and heals
  /// through [SummaryResettlement]. NO celebration is presented
  /// for a healed day — the resettlement calls the store directly,
  /// never the watcher, so [_presentCompletion] cannot run for it.
  /// The healed day's gem claim goes through the existing claim
  /// chain ([_runCompletionClaimChain]: awaited record push, then
  /// the single [GemService.processCompletion] call site) — that
  /// chain is day-agnostic (its keys are built from the counted
  /// day string and validated server-side against the pushed
  /// blob's summaryCompletedDays, which the heal just extended),
  /// so a past day's daily grant claims exactly like today's.
  /// Fail-soft: any failure leaves settlement to proceed exactly
  /// as shipped, and the version marker (advanced only on a
  /// definitive scan) lets a later start retry.
  Future<void> _maybeResettleSkippedDays(
    ({
      bool succeeded,
      int? current,
      int? best,
      String? stateJson,
      int? purchasedFreezes
    }) rec,
  ) async {
    try {
      final store = StreakStore.instance;
      await store.ensureLoaded();
      StreakState? recordState;
      final blob = rec.stateJson;
      if (blob != null && blob.isNotEmpty) {
        try {
          final decoded = jsonDecode(blob);
          if (decoded is Map<String, dynamic>) {
            recordState = StreakState.fromJson(decoded);
          }
        } catch (_) {
          recordState = null;
        }
      }
      // The merged-entries refresh is LAZY — paid only when the
      // resettlement actually resolves a candidate day (its cheap
      // gate returns first on gap-free launches, so the settle
      // path's pull discipline and first-paint latency are
      // untouched). A cold-start settle can race the check-in
      // load that fills [_mergedEntries]; the first candidate
      // resolution refreshes it (the same refresh the plan-action
      // completion trigger uses) before reading it.
      var refreshed = false;
      await _resettler.maybeResettle(
        recordState: recordState,
        now: DateTime.now(),
        resolveContext: (dayStart) async {
          if (!refreshed) {
            refreshed = true;
            await _refreshMergedEntriesForEvaluation();
          }
          final inputs = await _resolveCompletionInputs(dayStart: dayStart);
          return inputs.context;
        },
        pullSucceeded: rec.succeeded,
        seedCurrent: rec.current,
        seedBest: rec.best,
        seedStateJson: rec.stateJson,
        seedPurchasedFreezes: rec.purchasedFreezes,
        push: _healthRepo.pushStreakRecord,
        onResettled: (healed) async {
          await _runCompletionClaimChain(
            result: healed.result,
            state: healed.state,
            summaryTabsDay: healed.day,
            now: DateTime.now(),
          );
        },
      );
    } catch (_) {
      // Fail-soft: the rollover settlement proceeds as shipped.
    }
  }

  /// Offline-streak package (founder ask, Dec 19, 2026): delivers
  /// habit check-ins made offline, then counts every journaled Daily
  /// Summary completion the streak record does not show yet
  /// ([StreakStore.recordLateCompletions]: only a completion whose
  /// moment fell before its day's reset counts, and a freeze spent
  /// covering that day comes back). A day is marked reconciled only
  /// against a server-answered record, so a completion another
  /// device's settlement raced is re-checked once online.
  /// Fail-soft.
  Future<void> _reconcileLateCompletions(
    ({
      bool succeeded,
      int? current,
      int? best,
      String? stateJson,
      int? purchasedFreezes
    }) rec,
  ) async {
    try {
      final journal = SummaryCompletionJournal.instance;
      if (!journal.isEnabled) return;
      final email = await _backend.readEmail();
      if (rec.succeeded && HabitLogOutbox.instance.hasPending) {
        unawaited(TodaySummaryLoader(backend: _backend)
            .flushOfflineHabitLogs());
      }
      final pending = await journal.unreconciled(owner: email);
      if (pending.isEmpty) return;
      final now = DateTime.now();
      final outcome = await StreakStore.instance.recordLateCompletions(
        completions: pending,
        pullSucceeded: rec.succeeded,
        seedCurrent: rec.current,
        seedBest: rec.best,
        seedStateJson: rec.stateJson,
        seedPurchasedFreezes: rec.purchasedFreezes,
        now: now,
        push: _healthRepo.pushStreakRecord,
      );
      if (!rec.succeeded || !outcome.state.seeded) return;
      final today = tabsDayStr(now);
      await journal.markReconciled(
        [
          for (final c in pending)
            if (c.day.compareTo(today) < 0 &&
                outcome.state.summaryCompletedDays.contains(c.day))
              c.day,
        ],
        owner: email,
        now: now,
      );
    } catch (_) {
      // Fail-soft: the journal keeps the completions for next open.
    }
  }

  /// Settle the streak engine for this app open against the
  /// authoritative server record, off the load's critical path.
  /// The engine records today (consuming the monthly save for a
  /// single missed day), pushes the settled record back to the
  /// profile, and — when its values differ from what Home already
  /// shows — swaps them in silently (and through the home cache,
  /// so the Android widget follows). Honest-states guard: engine
  /// numbers apply ONLY when the state is seeded (adopted from a
  /// successful pull or an existing local record); an unseeded
  /// result (pull failed, no record anywhere) leaves the pulled
  /// values (nulls → "--") untouched. Any failure degrades to
  /// silence. Returns the settled state (or the store's current
  /// state on failure) for the streak screen's tap path.
  Future<StreakState?> _settleStreakWithEngine() async {
    try {
      // Midnight Grace gate: while a grace window is live, the
      // closing day's settlement is DEFERRED — a recordOpen here
      // (Home load / resume) would settle the closing day as
      // missed mid-window. Return the store's current state; the
      // grace-end handler re-runs this settle the moment the
      // window resolves, and the normal rollover then proceeds
      // exactly as if grace never existed.
      //
      // Vera C1 (binding): the gate is NOT check-once. The streak
      // pull below is awaited, and the world can cross the
      // boundary while it is in flight — race A: a settle starting
      // at 23:59:59.x passes an early check, its pull lands after
      // midnight, and an unrechecked recordOpen freeze-bridges the
      // closing day mid-grace; race C: a settle arriving while the
      // controller's crossing evaluation is still unresolved (no
      // window exists yet) settles ungated in the same way. So the
      // gate is re-checked IMMEDIATELY before recordOpen, after
      // the awaited pull; a settle deferred only by an unresolved
      // crossing WAITS for the evaluation and loops (the crossing
      // resolving with no window lets this settle proceed — it is
      // never silently stranded — and a window opening defers it
      // to the grace-end re-run). Invariant: no recordOpen for the
      // closing day at any moment in [boundary, deadline) while
      // the crossing is unresolved OR a window is active.
      final rec = await _pullStreakRecordGated();
      if (rec == null) {
        // Deferred by a live grace window: the grace-end handler
        // re-runs this settle when the window resolves.
        return StreakStore.instance.state;
      }
      // Bounded re-settlement (Nov 25, 2026): heal a settled-but-
      // uncounted skip-completed day (in practice the founder's
      // Nov 25) under the new resolved predicate BEFORE the
      // rollover below settles the gap since the last counted
      // day — otherwise recordOpen's settlement would bridge that
      // day with a freeze (or break the run) instead of counting
      // the summary the user actually completed. One-shot via the
      // predicate-version marker; fail-soft like everything here.
      await _maybeResettleSkippedDays(rec);
      // Offline-streak package: count Daily Summaries completed in
      // time whose completion has not reached the record yet, and
      // give back any freeze spent covering them — BEFORE the
      // rollover below would settle those days as missed.
      if (SummaryCompletionJournal.instance.isEnabled) {
        await _reconcileLateCompletions(rec);
      }
      final engineState = await StreakStore.instance.recordOpen(
        pullSucceeded: rec.succeeded,
        seedCurrent: rec.current,
        seedBest: rec.best,
        seedStateJson: rec.stateJson,
        seedPurchasedFreezes: rec.purchasedFreezes,
        now: DateTime.now(),
        push: _healthRepo.pushStreakRecord,
      );
      if (!engineState.seeded || !mounted) return engineState;
      _streakSettleLanded = true;
      // App-open settlement hook (Community Added Scope #2):
      // recordOpen IS the settlement point — freeze bridges for
      // missed days land here — so re-project the evening
      // nudges from the freshly settled state on every app
      // open (a day that gained freeze cover, completed, or
      // broke its streak re-projects accordingly).
      _syncCheckInReminderAfterSave(streakState: engineState);
      // Gems — app-open sync: adopt the pull's server balance
      // (the pill's and buy surface's one source), retry any
      // queued grants, and settle-check the perfect week. Runs
      // off the critical path; failures keep the last value.
      unawaited(_syncGemsOnOpen(engineState));
      unawaited(_syncBadgesOnOpen(engineState));
      // A7: Home display reads anchor on the Tabs day, never raw
      // wall-clock now.
      final engineCurrent =
          streakCurrent(engineState, tabsDayAnchor(DateTime.now()));
      final engineBest = streakBest(engineState);
      // D14: the widget's streak banner follows the settled state.
      unawaited(WidgetSync.pushStreak(
        engineState,
        signedIn: true,
        nickname: _nickname,
        now: DateTime.now(),
      ));
      // Home load is a D11 completion trigger.
      _queueSummaryCompletionEvaluation();
      // Added scope (Nov 19, 2026) — the pill flame's lit state
      // comes from THIS settled state (today counted in its
      // countedDays — the streak screen's todayDone rule), the
      // same source as the pill counts below.
      final engineTodayComplete =
          engineState.countedDays.contains(tabsDayStr(DateTime.now()));
      if (engineCurrent == _currentStreak && engineBest == _bestStreak) {
        if (engineTodayComplete != _streakTodayComplete) {
          _update(() => _streakTodayComplete = engineTodayComplete);
        }
        return engineState;
      }
      final cache = HomeDataCache.instance;
      if (cache.applyStreak(engineCurrent, engineBest)) {
        unawaited(cache.persist());
      }
      _update(() {
        _currentStreak = engineCurrent;
        _bestStreak = engineBest;
        _streakTodayComplete = engineTodayComplete;
      });
      return engineState;
    } catch (_) {
      // The pulled counters stand; the engine retries next load.
      return StreakStore.instance.state;
    }
  }
}
