part of 'home_screen.dart';

/// Summary completion, the claim chain (streak, gems, chests) and
/// Midnight Grace.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update].
extension _HomeCompletion on _HomeScreenState {
  void _onChestInventoryChanged() {
    final next = ChestService.instance.totalCount;
    if (!mounted || next == _chestCount) return;
    _update(() => _chestCount = next);
  }

  void _onGemBalanceChanged() {
    final next = GemService.instance.balance;
    if (!mounted || next == null || next == _gemBalance) return;
    _update(() => _gemBalance = next);
  }

  SummaryCompletionWatcher get _watcher => _completionWatcher ??=
      SummaryCompletionWatcher(
        onCompletion: (result, state) {
          if (!mounted) return;
          unawaited(_presentCompletion(result, state));
        },
      );

  SummaryResettlement get _resettler =>
      _resettlement ??= SummaryResettlement();

  /// One real Daily Summary completion (the post-PR-#115
  /// deterministic path — the ONLY earn entry point; the dev SIM
  /// and dev Restore paths never reach this): the pill/cache
  /// update and the celebration hold run from LOCAL state first
  /// (below), and the gem earn chain ([_runCompletionClaimChain])
  /// runs behind them — its grants are persisted before
  /// requesting, and a failure queues silently without breaking
  /// the flow.
  ///
  /// Celebration presentation fix (Nov 21, 2026): the pill/cache
  /// update below runs FIRST, synchronously, from the settled
  /// (result, state) the watcher handed over — no network await
  /// and no mounted guard can eat it (the founder's pill showed
  /// the new count with the flame unlit because this update used
  /// to sit behind the claim chain's `if (!mounted) return`).
  /// The claim chain then runs WITHOUT any mounted gate: a Home
  /// disposal mid-chain (tab switch) can no longer drop the
  /// celebration either — the built celebration is HELD by
  /// [StreakCelebrationService] and presented by the app-root
  /// presenter over whatever surface is current (see
  /// streak_celebration_presenter.dart).
  ///
  /// Celebration-delay fix (Nov 23, 2026): the hold itself no
  /// longer waits for the claim chain either — the celebration
  /// data is built from the settled state plus LOCALLY PROJECTED
  /// gem lines and held before any network await; the push →
  /// grant chain runs unawaited behind it (see the hold site).
  Future<void> _presentCompletion(
    StreakCompletionResult result,
    StreakState state,
  ) async {
    // Wave D (D2c): bounded haptic — the streak screen's exact
    // call, at the one real Daily Summary completion (the watcher
    // fires this exactly once per completed day, on the user's
    // own logged actions). Never on a timer or a reminder.
    HapticFeedback.lightImpact();
    // A completion IS a settlement: from here the settled
    // state owns the pills (Bug 3 unification).
    _streakSettleLanded = true;
    // Settlement hook (Community Added Scope #2): the day just
    // resolved, so re-project the evening nudges NOW — the
    // sync's cancel sweep takes down today's pending countdown
    // one-shot AND a countdown already posted at 20:00 (the
    // plugin cancels posted notifications by id), and the
    // completed day never re-arms.
    _syncCheckInReminderAfterSave(streakState: state);
    final now = DateTime.now();
    // Midnight Grace: a completion fired inside the grace window
    // counted the CLOSING day, not the wall-clock day — the firing
    // evaluation published it in _pendingCompletionDayStart. The
    // gem grants below validate against the counted day
    // server-side, so this attribution must name the closing day.
    final graceDayStart = _pendingCompletionDayStart;
    final isGraceCompletion = graceDayStart != null;
    final summaryTabsDay =
        graceDayStart != null ? dateStrOf(graceDayStart) : tabsDayStr(now);
    // The settled pill + cache update, FIRST (see the doc above):
    // the completion IS today's counted day in this settled
    // state — the pill flame lights from the same state, right
    // away, whatever surface the user is on.
    final cache = HomeDataCache.instance;
    if (cache.applyStreak(result.newCount, streakBest(state))) {
      unawaited(cache.persist());
    }
    if (mounted) {
      _update(() {
        _currentStreak = result.newCount;
        _bestStreak = streakBest(state);
        _streakTodayComplete = state.countedDays.contains(summaryTabsDay);
      });
    }
    unawaited(WidgetSync.pushStreak(
      state,
      signedIn: true,
      nickname: _nickname,
      now: DateTime.now(),
    ));
    // Celebration-delay fix (Nov 23, 2026): PRESENTATION FIRST.
    // The celebration data is built from LOCAL state — the
    // settled (result, state) plus the gem lines projected
    // locally for this completion's keys (deterministic amounts;
    // grace-completed days project NO lines) — and held with the
    // celebration service BEFORE any network await. The pre-fix
    // shape awaited the streak push and then the sequential gem
    // grant POSTs before this hold, so the founder's celebration
    // waited on 1 + up-to-3+ network round trips after the last
    // completing tap. The claim chain (below) now runs unawaited
    // BEHIND the held celebration with its order and discipline
    // unchanged. Juno §3a note: the projected lines carry the one
    // documented alreadyGranted-replay divergence — see
    // [GemService.projectedCompletionLines], flagged for
    // Vera/Juno ruling in the package stage log.
    final projectedLines =
        await GemService.instance.projectedCompletionLines(
      summaryTabsDay: summaryTabsDay,
      previousStreak: gemSettledStreakBefore(state, summaryTabsDay),
      newStreak: result.newCount,
      settledState: state,
    );
    final data = StreakCelebrationData.fromCompletion(
      result: result,
      state: state,
      // Under grace the celebration's week roll is anchored on the
      // counted (closing) day: a moment safely inside it.
      now: graceDayStart?.add(const Duration(hours: 2)) ?? now,
      gemLines: projectedLines,
    );
    StreakCelebrationService.instance.hold(PendingStreakCelebration(
      data: data,
      nickname: _nickname,
      dayKey: summaryTabsDay,
    ));
    // Goes-up DECIDING (D1): entered synchronously alongside the
    // celebration hold, keyed by the completion day - EXCEPT for
    // Midnight-Grace completions, which never present a goes-up.
    // The fetch itself runs later, in the claim chain after the
    // awaited push (see _runCompletionClaimChain).
    if (!isGraceCompletion) {
      FriendStreakGoesUpService.instance.beginDeciding(summaryTabsDay);
    }
    unawaited(_runCompletionClaimChain(
      result: result,
      state: state,
      summaryTabsDay: summaryTabsDay,
      now: now,
      presentGoesUp: !isGraceCompletion,
      isGraceCompletion: isGraceCompletion,
    ));
  }

  /// The gem claim chain for one completion, run BEHIND the held
  /// celebration (celebration-delay fix, Nov 23, 2026). Shape and
  /// discipline are exactly the pre-fix chain's: the settled
  /// record is pushed FIRST and awaited (Gems bound discipline,
  /// Vera server review, Nov 19, 2026 — the server validates
  /// grants against the PUSHED streak_state blob; the day must be
  /// in its summaryCompletedDays and milestone n must not exceed
  /// best_streak; recordSummaryComplete's own push is
  /// fire-and-forget, so the explicit push lives here), then the
  /// SINGLE [GemService.processCompletion] call site claims this
  /// completion's grants exactly once. A failed push does not
  /// block the claim: the grants then refuse retryably and land
  /// at the next app-open sync, after the record's re-push. The
  /// Home gem-pill mirror updates when the claim returns (the
  /// service's own listener also mirrors it; both are
  /// mounted-guarded Home-State writes). Nothing here is gated on
  /// the celebration: a dropped or delayed presentation can never
  /// eat a grant, and this chain's outcome never re-presents one.
  Future<void> _runCompletionClaimChain({
    required StreakCompletionResult result,
    required StreakState state,
    required String summaryTabsDay,
    required DateTime now,
    bool presentGoesUp = false,
    bool isGraceCompletion = false,
  }) async {
    var pushOk = true;
    try {
      await _healthRepo.pushStreakRecord(
        result.newCount,
        streakBest(state),
        jsonEncode(state.toJson()),
      );
    } catch (_) {
      pushOk = false;
      // Grants queue/retry; the celebration is unaffected.
    }
    // Goes-up fetch (D1): runs ONLY from _presentCompletion
    // (presentGoesUp) - the resettlement heal also runs this
    // chain and must never present. Grace is an explicit bool
    // (the _pendingCompletionDayStart field is already cleared
    // by chain time). Push + fetch are jointly bounded and
    // DECIDING always resolves in the finally.
    if (presentGoesUp && !isGraceCompletion) {
      final goesUpService = FriendStreakGoesUpService.instance;
      try {
        if (!pushOk) {
          goesUpService.skip(summaryTabsDay);
        } else {
          final dto = await _backend
              .fetchFriendStreaksOrNull(clientTabsDate: summaryTabsDay)
              .timeout(const Duration(seconds: 4));
          if (dto == null || dto.pairs.isEmpty) {
            goesUpService.skip(summaryTabsDay);
          } else {
            final active = dto.pairs
                .where((pair) => pair.status != 'ended')
                .toList();
            if (active.isEmpty ||
                active.every((pair) => !pair.viewerFinishedToday)) {
              goesUpService.skip(summaryTabsDay);
            } else {
              goesUpService.hold(PendingFriendStreakGoesUp(
                dto: dto,
                dayKey: summaryTabsDay,
                clientTabsDate: summaryTabsDay,
                backend: _backend,
              ));
            }
          }
        }
      } catch (_) {
        goesUpService.skip(summaryTabsDay);
      } finally {
        if (goesUpService.isDeciding &&
            goesUpService.decidingDayKey == summaryTabsDay &&
            goesUpService.pending == null) {
          goesUpService.skip(summaryTabsDay);
        }
      }
    }
    final gemResult = await GemService.instance.processCompletion(
      summaryTabsDay: summaryTabsDay,
      previousStreak: gemSettledStreakBefore(state, summaryTabsDay),
      newStreak: result.newCount,
      settledState: state,
      now: now,
    );
    if (mounted &&
        gemResult.balance != null &&
        gemResult.balance != _gemBalance) {
      _update(() => _gemBalance = gemResult.balance);
    }
    // Chests (Nov 26, 2026): the server rolls the chest drop at
    // THIS settlement (the pushed record above is what it
    // validates against) — sync the inventory with drop detection
    // armed and hand every fresh drop to the drop presenter,
    // which auto-presents the open flow (deferred mode) after the
    // celebration clears, one at a time in payload order. A grace
    // or freeze day never reaches this chain's completion path
    // with a counted day, and the server never rolls on one
    // anyway.
    try {
      final drops = await ChestService.instance.syncAfterSettlement();
      if (drops.isNotEmpty) {
        ChestDropService.instance.holdAll(drops);
      }
    } catch (_) {
      // A failed chest sync never touches the completion; the
      // chest (if any) surfaces at the next inventory sync.
    }
  }

  void _queueSummaryCompletionEvaluation() {
    _completionEvalChain =
        _completionEvalChain.then((_) => _evaluateSummaryCompletion());
  }

  /// Celebration-delay fix (Nov 23, 2026) — the Today Summary
  /// surface's direct completion trigger. The card reports every
  /// landed plan write (habit toggle, reminder toggle, med
  /// action); this handler chains a REFRESH + evaluation onto the
  /// same serialized chain as every other trigger, so the fire
  /// guards (chain serialization + the watcher's fired-day
  /// marker) govern it identically and it cannot double-fire.
  ///
  /// The refresh is load-bearing, not decorative: an evaluation
  /// resolves its plan evidence from [_mergedEntries], which a
  /// card write does NOT update (the card posts through its
  /// loader's direct backend writes, bypassing Home's outbox).
  /// The loader invalidated the sync pull around its post, so
  /// re-reading the entries here sees the landed write; deriving
  /// from them first is what lets the evaluation that follows
  /// actually observe the completion. The existing triggers
  /// (outbox commits, Home load settle, app resume) remain as
  /// backstops.
  void _onTodayPlanActionLanded() {
    _completionEvalChain = _completionEvalChain.then((_) async {
      await _refreshMergedEntriesForEvaluation();
      await _evaluateSummaryCompletion();
    });
  }

  /// Re-reads the pulled entries and re-derives Home's merged
  /// view (the [_loadCheckInState] derivation) so a completion
  /// evaluation reads post-write evidence. Fail-safe: on any
  /// failure the evaluation still runs against the last merged
  /// view and the backstop triggers retry later.
  Future<void> _refreshMergedEntriesForEvaluation() async {
    try {
      _backend.invalidateSyncPull();
      List<QuickLogEntry> entries;
      if (OfflineSyncSnapshot.instance.isEnabled &&
          await _backend.fetchSyncPull() == null) {
        // Offline-streak package: an empty failed read must not wipe
        // the merged view; fall back to the last answered pull.
        final saved = await OfflineSyncSnapshot.instance
            .entries(owner: await _backend.readEmail());
        if (saved == null) return;
        entries = saved;
      } else {
        entries = await _backend.fetchLogEntryDtos();
      }
      if (!mounted) return;
      _deriveCheckInState(entries);
    } catch (_) {
      // See the doc above: degrade to the last merged view.
    }
  }

  /// The resolved inputs of one completeness evaluation for the
  /// feeling day starting at [dayStart]: the watcher context (the
  /// day's attested plan + the merged entries + the mood category)
  /// and the streak-record seeds the watcher call mirrors. Shared
  /// by the D11 evaluation below and the Midnight Grace closing-day
  /// evaluator — one resolution path, so a grace evaluation reads
  /// exactly the evidence a normal evaluation would.
  /// [evidenceWindowEnd] is the grace override (the deadline);
  /// null keeps the day's own +24h evidence window.
  Future<
      ({
        SummaryCompletionContext context,
        bool pullSucceeded,
        int? seedCurrent,
        int? seedBest,
        String? seedStateJson,
        int? seedPurchasedFreezes,
      })> _resolveCompletionInputs({
    required DateTime dayStart,
    DateTime? evidenceWindowEnd,
  }) async {
    final rec = await _healthRepo.loadStreakRecord();
    var profile = await _backend.fetchProfile();
    var categories = await _backend.fetchLogCategories();
    // P0 fix (Defect A2): the NULLABLE habits fetch — a failed
    // fetch (null) must not read as "no habits planned" in the
    // attestation below (fetchHabits collapses failure to []).
    var habits = await _backend.fetchHabitsOrNull();
    String? email;
    try {
      email = await _backend.readEmail();
    } catch (_) {
      email = null;
    }
    // Offline-streak package (Dec 19, 2026): with no connection the
    // plan inputs come from the last answered pull + habits list.
    // Those are real loaded values (not defaults), so they attest
    // the plan exactly as a live answer would; a phone that never
    // had an answer still attests nothing.
    final snap = OfflineSyncSnapshot.instance;
    if (snap.isEnabled) {
      profile ??= await snap.profile(owner: email);
      habits ??= await snap.habits(owner: email);
      if (categories.isEmpty) {
        categories = await snap.categories(owner: email) ?? categories;
      }
    }
    // Check-ins still waiting to be delivered read as made.
    if (habits != null && HabitLogOutbox.instance.hasPending) {
      habits = await HabitLogOutbox.instance.overlay(habits, owner: email);
    }
    final localState = await TodayPlanStore.instance.load(
      email: email,
      todayStr: dateStrOf(dayStart),
    );
    AttestedPlan? attestedPlan;
    if (profile != null) {
        final meds = <SummaryMedication>[];
        for (final row
            in TabsBackend.decodeProfileList(profile['medications'])) {
          final med = SummaryMedication.fromBlobRow(row);
          if (med != null) meds.add(med);
        }
        final reminders = <SummaryReminder>[];
        final rows = TabsBackend.decodeProfileList(profile['reminders']);
        for (var i = 0; i < rows.length; i++) {
          final rem =
              SummaryReminder.fromBlobRow(rows[i], fallbackId: -(i + 1));
          if (rem != null) reminders.add(rem);
        }
        final plan = buildPlanForFeelingDay(
          feelingDayStart: dayStart,
          medications: meds,
          reminders: reminders,
          habits: habits ?? const [],
          localState: localState,
          entries: _mergedEntries,
          medicationCategoryId: resolveSummaryCategoryId(
            categories,
            name: 'Medication',
            fallbackId: 8,
          ),
          goalsCategoryId: resolveSummaryCategoryId(
            categories,
            name: 'Goals & Habits',
            fallbackId: 4,
          ),
          evidenceWindowEnd: evidenceWindowEnd,
        );
        // P0 fix (Defect A2): AUTHORITATIVE attestation — each
        // plan input attests ITSELF at the decode layer (field
        // present + decodable; habits fetch answered). The pre-fix
        // proxy `profile != null` let an absent/partial payload
        // read plannedCount == 0 and fire on the check-in alone.
        attestedPlan = AttestedPlan(
          plan: plan,
          attestation: PlanAttestation(
            medicationsResolved:
                profileListFieldResolved(profile, 'medications'),
            remindersResolved:
                profileListFieldResolved(profile, 'reminders'),
            habitsResolved: habits != null,
          ),
        );
      }
    return (
      context: SummaryCompletionContext(
        attestedPlan: attestedPlan,
        entries: _mergedEntries,
        moodCategoryId:
            resolveFeelingCategoryId(categories) ?? _feelingCategoryId,
      ),
      pullSucceeded: rec.succeeded,
      seedCurrent: rec.current,
      seedBest: rec.best,
      seedStateJson: rec.stateJson,
      seedPurchasedFreezes: rec.purchasedFreezes,
    );
  }

  /// One completeness re-evaluation for the currently open
  /// feeling day. Fail-safe: any failure leaves the day un-fired
  /// and a later trigger retries.
  ///
  /// Midnight Grace: while a grace window is live, the operative
  /// day is the CLOSING day — the evaluation resolves its context
  /// for the closing day and passes the watcher the fireable-day +
  /// evidence-window overrides, so a completion inside the window
  /// counts for the closing day exactly once (the watcher's own
  /// fired-day marker governs). When the fire lands, the window
  /// resolves as completed.
  Future<void> _evaluateSummaryCompletion() async {
    try {
      final now = DateTime.now();
      final graceWindow = _grace?.activeWindow;
      final dayStart = graceWindow?.closingDayStart ?? feelingDayStart(now);
      final inputs = await _resolveCompletionInputs(
        dayStart: dayStart,
        evidenceWindowEnd: graceWindow?.deadline,
      );
      // Vera C2 (binding): the resolution above is awaited, and
      // the grace window can END while it is in flight — expiry at
      // the deadline, a backgrounding, any end reason — after
      // which _onGraceEnded has already re-run settlement for the
      // closing day. A fire from THIS stale evaluation would
      // create a completion after the window, which founder spec
      // §3 forbids ("Grace never creates a completion after the
      // window"). So re-check the window's identity here: a grace
      // evaluation may only fire while the exact window it was
      // captured under is still the controller's active window.
      // Dropping the fire loses nothing: the grace-end settle
      // queues a fresh evaluation for the now-open day. (The
      // watcher re-checks once more at the fire point via
      // graceStillActive — the same invariant at the last moment.)
      if (graceWindow != null &&
          !identical(_grace?.activeWindow, graceWindow)) {
        return;
      }
      // The watcher's onCompletion runs synchronously inside the
      // call below: publish the firing day first so
      // _presentCompletion attributes the celebration + gem grants
      // to the day that actually counted.
      _pendingCompletionDayStart = graceWindow?.closingDayStart;
      try {
        final fired = await _watcher.maybeFireSummaryCompletion(
          context: inputs.context,
          pullSucceeded: inputs.pullSucceeded,
          seedCurrent: inputs.seedCurrent,
          seedBest: inputs.seedBest,
          seedStateJson: inputs.seedStateJson,
          seedPurchasedFreezes: inputs.seedPurchasedFreezes,
          push: _healthRepo.pushStreakRecord,
          now: now,
          fireableDayStartOverride: graceWindow?.closingDayStart,
          evidenceWindowEnd: graceWindow?.deadline,
          graceStillActive: graceWindow == null
              ? null
              : () => identical(_grace?.activeWindow, graceWindow),
          journalOwner: SummaryCompletionJournal.instance.isEnabled
              ? await _backend.readEmail()
              : null,
        );
        if (fired && graceWindow != null) {
          _grace?.resolveCompleted();
        }
      } finally {
        _pendingCompletionDayStart = null;
      }
    } catch (_) {
      // A failed evaluation fires nothing; the next trigger
      // (commit / load / resume) re-evaluates.
    }
  }

  /// The Midnight Grace evaluator the controller consults at the
  /// crossing (and Home re-consults when it mounts into a
  /// provisional window): is the closing day's Daily Summary
  /// INCOMPLETE? Only a POSITIVELY complete day answers false —
  /// an unattested/unresolvable plan cannot prove the day
  /// complete, so grace opens (it fabricates nothing: settlement
  /// stays gated by the store's own anti-fabrication rules, and
  /// an uncompletable window simply expires into the normal
  /// rollover).
  Future<bool> _evaluateClosingDayIncomplete(
    DateTime closingDayStart,
    DateTime deadline,
  ) async {
    try {
      final inputs = await _resolveCompletionInputs(
        dayStart: closingDayStart,
        evidenceWindowEnd: deadline,
      );
      final attested = inputs.context.attestedPlan;
      if (attested == null || !attested.resolved) return true;
      return !isSummaryComplete(
        feelingDayStart: closingDayStart,
        attestedPlan: attested,
        entries: inputs.context.entries,
        moodCategoryId: inputs.context.moodCategoryId,
        evidenceWindowEnd: deadline,
      );
    } catch (_) {
      return true;
    }
  }

  void _onGraceChanged() {
    if (!mounted) return;
    final active = _grace?.activeWindow;
    if (identical(active, _graceSeenWindow)) return;
    _graceSeenWindow = active;
    // The operative day flipped (window opened or closed): the
    // check-in derivation reads the closing day during grace and
    // the wall-clock day otherwise, so re-derive and repaint.
    _deriveFromMerged();
    if (mounted) _update(() {});
  }

  /// The controller reports a window end (after it has cleared):
  /// Home runs the normal post-window paths. Expiry / background /
  /// already-complete → the ordinary app-open settlement (the gate
  /// has lifted, so recordOpen settles the closing day exactly
  /// like a no-grace rollover) plus a check-in reload so the band
  /// and summary roll to the new day. Completion → the watcher
  /// already counted the day and celebrated; only the day display
  /// rolls.
  void _onGraceEnded(GraceEndReason reason, GraceWindow window) {
    if (!mounted) return;
    unawaited(_loadCheckInState());
    if (reason != GraceEndReason.completed) {
      _streakSettle = _settleStreakWithEngine();
      unawaited(_streakSettle!);
    }
  }
}
