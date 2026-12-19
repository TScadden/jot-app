part of 'home_screen.dart';

/// The feeling / flare / good-day check-in, its outbox, migraine
/// details and the check-in section.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update].
extension _HomeCheckIn on _HomeScreenState {
  void _onMigraineChanged() {
    if (!mounted) return;
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _maybeShowMigraineDetails());
  }

  /// Presents the details form for a tap-ended attack, consuming
  /// the one-shot signal so it can never be presented twice. The
  /// signal is in-memory only: process death discards it, and the
  /// form is never re-presented on later opens (Juno §F).
  void _maybeShowMigraineDetails() {
    final controller = widget.migraineController;
    if (controller == null || !mounted || _migraineFormShowing) return;
    if (!controller.hasPendingDetails) return;
    final attack = controller.consumePendingDetails();
    if (attack == null) return;
    _migraineFormShowing = true;
    showMigraineDetailsForm(context, controller: controller, attack: attack)
        .whenComplete(() => _migraineFormShowing = false);
  }

  /// Merged check-in — resolves ALL of today's check-in state
  /// (ranking visibility, flare record, good record) from the REAL
  /// pulled entries overlaid with the outbox. Any failure leaves
  /// the number card hidden and no summary shown — the honest
  /// state, never a guess.
  Future<void> _loadCheckInState() async {
    try {
      // Kick the outbox disk load against the session account, so a
      // record staged by a killed session is part of the derivation
      // (and of the retry flush the derivation kicks).
      String? email;
      try {
        email = await _backend.readEmail();
      } catch (_) {
        email = null;
      }
      await _outbox.load(ownerEmail: email);
      final pull = await _backend.fetchSyncPull();
      if (pull == null && OfflineSyncSnapshot.instance.isEnabled) {
        // Offline-streak package: no connection — derive from the
        // last answered pull so the check-in (a Daily Summary leg)
        // still reads and can be completed offline.
        final snap = OfflineSyncSnapshot.instance;
        final cats = await snap.categories(owner: email);
        final saved = await snap.entries(owner: email);
        if (cats == null || saved == null || !mounted) return;
        _feelingCategoryId = resolveFeelingCategoryId(cats);
        _flareCategoryId = resolveFlareCategoryId(cats);
        _deriveCheckInState(saved);
        if (mounted) _update(() {});
        return;
      }
      if (pull == null) return;
      final nicknameRaw = pull['nickname'];
      if (nicknameRaw is String) _nickname = nicknameRaw;
      final entries = await _backend.fetchLogEntryDtos();
      final categories = await _backend.fetchLogCategories();
      if (!mounted) return;
      _feelingCategoryId = resolveFeelingCategoryId(categories);
      _flareCategoryId = resolveFlareCategoryId(categories);
      _deriveCheckInState(entries);
      // A plain setState so the number card / flare slot appear
      // even when the derivation itself changed no record (the
      // category resolving is itself a render change).
      if (mounted) _update(() {});
    } catch (_) {
      // Honest hidden state — nothing renders on a guess.
    }
  }

  /// Derives today's three records from [base] overlaid with the
  /// outbox's pending local entries (a pending record counts).
  void _deriveCheckInState(List<QuickLogEntry> base) {
    _mergedEntries = _outbox.merge(base);
    _deriveFromMerged();
  }

  /// Re-derives from the stored merged view and paints on change.
  /// When a derived record is still pending in the outbox — e.g.
  /// staged in a session the OS killed before its push — this also
  /// kicks the retry flush (the _deriveFlareState pattern, now for
  /// all three records): Home may be the first surface to see that
  /// record, and derivation is the one place every path passes
  /// through.
  void _deriveFromMerged() {
    final feelingId = _feelingCategoryId;
    final flareId = _flareCategoryId;
    // Midnight Grace: while a window is live, the band's check-in
    // derivation reads the CLOSING day (a moment inside it names
    // its window) with the evidence window extended to the grace
    // deadline — the strip then shows whether the CLOSING day has
    // its check-in, and a check-in tapped during grace (timestamped
    // after midnight, inside the extended window) hides it. Only
    // this band/check-in surface is grace-scoped; every other
    // derivation keeps the wall-clock day.
    final graceWindow = _grace?.activeWindow;
    final checkIn = feelingId == null
        ? null
        : graceWindow != null
            ? findFeelingCheckInEntry(
                _mergedEntries,
                moodCategoryId: feelingId,
                now: graceWindow.closingDayStart
                    .add(const Duration(hours: 2)),
                windowEnd: graceWindow.deadline,
              )
            : findFeelingCheckInEntry(_mergedEntries,
                moodCategoryId: feelingId);
    final flare = flareId == null
        ? null
        : findFlareRecord(_mergedEntries, symptomsCategoryId: flareId);
    final good = feelingId == null
        ? null
        : findGoodRecord(_mergedEntries, moodCategoryId: feelingId);
    for (final record in [checkIn, flare, good]) {
      if (record != null && _outbox.isPending(record.id)) {
        unawaited(_outbox.flush(_backend));
        break;
      }
    }
    if (!mounted) return;
    final visible = feelingId != null && checkIn == null;
    bool changed(QuickLogEntry? a, QuickLogEntry? b) =>
        a?.id != b?.id || a?.chips != b?.chips || a?.body != b?.body;
    if (changed(checkIn, _checkInToday) ||
        changed(flare, _flareToday) ||
        changed(good, _goodToday) ||
        visible != _feelingVisible) {
      _update(() {
        // Round 5 (workstream f): the in-session log transition —
        // the strip was up and a ranking just landed — arms the
        // band counters' fade-in. A cold open that derives
        // scored on its first pass never passes through here with
        // _feelingVisible true, so those counters render plainly.
        _checkInToday = checkIn;
        _flareToday = flare;
        _goodToday = good;
        _feelingVisible = visible;
      });
    } else {
      // Keep the fields current even when no paint is needed (the
      // category ids may have resolved on this pass).
      _checkInToday = checkIn;
      _flareToday = flare;
      _goodToday = good;
      _feelingVisible = visible;
    }
  }

  /// The outbox changed: re-derive from the local merged view.
  void _onCheckInOutboxChanged() {
    if (!mounted) return;
    _deriveCheckInState(_mergedEntries);
    // Any log-entry commit is a D11 completion trigger (the
    // check-in commit rides this same listener).
    _queueSummaryCompletionEvaluation();
  }

  /// Fresh-pull context for a commit: invalidates the pull,
  /// re-reads entries + categories when the pull succeeds, and
  /// returns the merged view commits must re-check against (the
  /// check-in's re-check precedent, mirrored from _commitFlare).
  /// A failed pull falls back to the local merged view — the
  /// outbox allocation + stage still guard the write, exactly as
  /// the shipped flare commit behaved on a null pull.
  Future<({List<QuickLogEntry> fresh, List<QuickLogEntry> merged, bool pullOk})>
      _freshCommitContext() async {
    _backend.invalidateSyncPull();
    final pull = await _backend.fetchSyncPull();
    if (pull == null) {
      return (fresh: _mergedEntries, merged: _mergedEntries, pullOk: false);
    }
    final entries = await _backend.fetchLogEntryDtos();
    final categories = await _backend.fetchLogCategories();
    final feelingId = resolveFeelingCategoryId(categories);
    if (feelingId != null) _feelingCategoryId = feelingId;
    final flareId = resolveFlareCategoryId(categories);
    if (flareId != null) _flareCategoryId = flareId;
    return (fresh: entries, merged: _outbox.merge(entries), pullOk: true);
  }

  /// Whether [entry]'s id is server-known for staging: the outbox
  /// already classifies it so, or a FRESH pull carried it (a merged
  /// local view alone proves nothing).
  bool _serverKnownFor(
    QuickLogEntry entry,
    ({List<QuickLogEntry> fresh, List<QuickLogEntry> merged, bool pullOk}) ctx,
  ) =>
      _outbox.isServerKnown(entry.id) ||
      (ctx.pullOk && ctx.fresh.any((e) => e.id == entry.id));

  /// Stages [entry] through the outbox and, only on a successful
  /// LOCAL stage, applies it instantly on screen and kicks the
  /// background flush (Juno Item 11 per-record gate). Returns the
  /// stage result.
  Future<bool> _stageAndApply(
    QuickLogEntry entry, {
    required bool serverKnown,
    required List<QuickLogEntry> fresh,
  }) async {
    final staged = await _outbox.stageForBackend(
      entry,
      backend: _backend,
      serverKnown: serverKnown,
    );
    if (!staged) return false;
    if (!mounted) return true;
    _mergedEntries = _outbox.merge([...fresh, entry]);
    _deriveFromMerged();
    unawaited(_outbox.flush(_backend));
    unawaited(_loadHealthData());
    return true;
  }

  // GAP-18: ids for new entries are client-generated random
  // v4 UUIDs from the outbox allocator — the merged entry list
  // no longer feeds an allocation computation at all.
  Future<String> _allocateId() async {
    return _outbox.allocateEntryIdForBackend(backend: _backend);
  }

  /// VC 100138 — re-projects the check-in reminder after a
  /// check-in save, mirroring the habits completion re-sync
  /// (VC 100137): today's pending 20:00 one-shot must drop once
  /// today is checked in, without waiting for the next Settings
  /// load or first-run resync. Deliberately NOT awaited by the
  /// commit: the sync is a device-state side effect whose window
  /// sweep is dozens of plugin calls, and holding the tap flow
  /// open for it would delay the UI for bookkeeping the user
  /// never sees. Execution is serialized through
  /// [_checkInNotifSyncChain].
  ///
  /// Community Added Scope #2 — the same chain is the evening
  /// re-projection for the streak countdown: it also runs from
  /// the two settlement points (summary completion in
  /// [_presentCompletion], app-open settlement in
  /// [_settleStreakWithEngine]) with the freshly settled state,
  /// so a resolved day's countdown — pending or already
  /// posted — is cancelled at settlement, not at the next
  /// Settings visit.
  ///
  /// The checked-in labels derive from the LOCAL merged entry
  /// view ([_mergedEntries] — pulled entries overlaid with the
  /// outbox), NOT a fresh pull: a just-staged check-in counts
  /// here even before its server push lands, which is exactly
  /// the day that must drop. The derivation is the Daily
  /// Ranking identity (mood category + the reserved tag + a
  /// parseable ranking), attributed by [energyDayLabel] — the
  /// same labels [deriveFeelingByDay] would produce over this
  /// entry set for the resolved mood category.
  ///
  /// Failure handling (the habits rule): a
  /// [NotificationServiceException] is logged with its visible
  /// code and swallowed — never a reason to fail a save the
  /// outbox already accepted. A transient failure self-heals at
  /// the next sync.
  void _syncCheckInReminderAfterSave({StreakState? streakState}) {
    _checkInNotifSyncChain = _checkInNotifSyncChain.then((_) async {
      try {
        final enabled = await _settingsStore.getCheckInReminderEnabled();
        final moodId = _feelingCategoryId;
        final labels = <String>{
          if (moodId != null)
            for (final e in _mergedEntries)
              if (e.categoryId == moodId &&
                  chipsContainFeelingTag(e.chips) &&
                  feelingRankingOf(e) != null)
                energyDayLabel(e.timestamp),
        };
        await ReminderSync(_checkInNotifs).syncCheckInOnly(
          checkInEnabled: enabled,
          checkedInDayLabels: labels,
          // The evening projection also carries the streak
          // countdown (Community Added Scope #2): the settled
          // state comes from the caller when it just landed
          // (summary completion, app-open settlement), else
          // from the streak store's current settled state.
          streakState: streakState ?? StreakStore.instance.state,
        );
      } on NotificationServiceException catch (e) {
        debugPrint('CheckInReminderSync failed: $e');
      } catch (e) {
        debugPrint('CheckInReminderSync unexpected failure: $e');
      }
    });
  }

  // ── Ranking commit (the check-in write, on the outbox) ────────

  /// One tap logs the ranking through the shipped outbox —
  /// mirroring _commitFlare exactly: invalidate, fresh-pull
  /// re-check (hasFeelingCheckIn on merged entries), allocate,
  /// stage, instant apply, unawaited flush. The old await-first
  /// postLogEntries path is gone. Returns today's check-in entry
  /// (newly staged or pre-existing), or null when the local stage
  /// failed — in which case nothing about the logged state changes
  /// and no follow-up sheet opens.
  Future<({QuickLogEntry entry, bool created})?> _commitRanking(
      int level) async {
    final categoryId = _feelingCategoryId;
    if (categoryId == null) return null;
    final ctx = await _freshCommitContext();
    final resolvedId = _feelingCategoryId ?? categoryId;
    if (hasFeelingCheckIn(ctx.merged, moodCategoryId: resolvedId)) {
      _deriveCheckInState(ctx.fresh);
      final existing = findFeelingCheckInEntry(ctx.merged,
          moodCategoryId: resolvedId);
      return existing == null ? null : (entry: existing, created: false);
    }
    final id = await _allocateId();
    final entry = buildFeelingEntry(
      level: level,
      categoryId: resolvedId,
      id: id,
    );
    final ok = await _stageAndApply(entry,
        serverKnown: false, fresh: ctx.fresh);
    if (!ok) return null;
    // VC 100138 — the check-in just saved: re-project the 8 PM
    // reminder so today's one-shot drops (the merged view the
    // sync derives from already includes this entry — see
    // _stageAndApply).
    _syncCheckInReminderAfterSave();
    return (entry: entry, created: true);
  }

  /// The number tap: the single entry point of the merged flow.
  /// The ranking stages first; only after ITS local stage succeeds
  /// do the number's follow-ups run (1–2 flare, 4–5 good sheet, 3
  /// nothing further).
  Future<void> _onFeelingSelect(int level) async {
    if (level < 1 || level > 5 || _feelingTapInFlight) return;
    _feelingTapInFlight = true;
    try {
      final result = await _commitRanking(level);
      if (result == null || !mounted) return;
      // A pre-existing check-in (double-tap / logged elsewhere)
      // opens no follow-ups — its own flow already ran.
      if (!result.created) return;
      if (level <= 2) {
        await _runLowFollowUp(level);
      } else if (level >= 4) {
        await showCheckInGoodSheet(
          context: context,
          onCommit: _commitGood,
        );
        if (mounted) _deriveCheckInState(_mergedEntries);
      }
    } catch (_) {
      // The card/summary keep their derived state; a failed stage
      // changed no logged state.
    } finally {
      _feelingTapInFlight = false;
    }
  }

  /// The 1–2 follow-up: stage the severity-only flare record
  /// IMMEDIATELY (only when no flare record exists for the day — an
  /// existing one is left untouched), then open the kind sheet.
  /// A kind tap upserts the flare; `Just log this` and dismissal
  /// leave the severity-only record (dismissal = commit path,
  /// Juno Item 4). When the immediate stage failed, the summary
  /// keeps showing the ranking alone and a kind pick retries the
  /// creation as an upsert.
  ///
  /// Vera F5(a): the initial severity-only stage runs from the
  /// LOCAL merged view (outbox-overlaid) via
  /// `_commitFlare(localStage: true)` — it does NOT wait on a fresh
  /// network pull, so the kill window between the ranking stage and
  /// the flare stage is allocation + local stage only. The
  /// pull-based re-check stays for the kind amend that follows.
  ///
  /// Vera F1: when that pre-stage failed, the kind sheet opens
  /// already showing the generic failure copy, and DISMISSAL is no
  /// longer a silent loss: closing the sheet without a successful
  /// kind/`Just log this` commit retries the severity-only stage
  /// once here. If the retry also fails, the summary stays
  /// ranking-alone (the honest Item 11 state) and no announcement
  /// fires — `_commitFlare` only announces on a successful stage.
  Future<void> _runLowFollowUp(int level) async {
    final severity = severityForRanking(level);
    if (severity == null) return;
    final preExisting = _flareToday;
    var stagedOk = preExisting != null;
    if (preExisting == null) {
      stagedOk = await _commitFlare(
        severity: severity,
        type: null,
        localStage: true,
      );
    }
    if (!mounted) return;
    final effectiveSeverity =
        preExisting != null ? (flareSeverityOf(preExisting) ?? severity) : severity;
    var committedViaSheet = false;
    await showCheckInKindSheet(
      context: context,
      initialCommitFailed: preExisting == null && !stagedOk,
      onKind: (kind) async {
        final ok = await _commitFlare(
          severity: effectiveSeverity,
          type: kind,
        );
        if (ok) committedViaSheet = true;
        return ok;
      },
      onJustLog: () async {
        // The severity-only record is the commit: already staged
        // (nothing to do), a pre-existing record stays untouched,
        // and a failed immediate stage retries here.
        if (preExisting != null || stagedOk) {
          committedViaSheet = true;
          return true;
        }
        final ok = await _commitFlare(
          severity: severity,
          type: null,
          localStage: true,
        );
        if (ok) committedViaSheet = true;
        return ok;
      },
    );
    // F1 dismissal retry: the sheet closed without a successful
    // commit and the pre-stage had failed — dismissal is a commit
    // path (Item 4), so the declared severity-only flare gets one
    // more stage attempt now.
    if (!committedViaSheet && preExisting == null && !stagedOk) {
      await _commitFlare(severity: severity, type: null, localStage: true);
    }
    if (mounted) _deriveCheckInState(_mergedEntries);
  }

  // ── Flare commit (outbox upsert) ────────────────────────────────

  /// One flare record per energy day, amended in place. Returns
  /// true only when the LOCAL stage succeeded (Juno Item 11).
  ///
  /// [localStage] (Vera F5(a)) is ONLY for the initial severity-only
  /// stage of the 1–2 follow-up and its retries: the record is
  /// created from the local merged view (pulled entries overlaid
  /// with the outbox — the same view derivation renders from),
  /// without waiting on a fresh network pull. The per-record gate
  /// is identical: the announcement and the on-screen state change
  /// only on a successful local stage, the id comes from the
  /// outbox's post-load allocation, and the stage is a creation
  /// (serverKnown false). Every other commit — the kind upsert
  /// that follows the pre-stage — keeps the pull-based re-check
  /// below. (Round 5 removed the amend sheet's commits entirely;
  /// the only flare writes left are the at-logging follow-ups.)
  Future<bool> _commitFlare({
    required String severity,
    String? type,
    bool localStage = false,
  }) async {
    if (_flareCommitInFlight) return false;
    final categoryId = _flareCategoryId;
    if (categoryId == null) return false;
    _flareCommitInFlight = true;
    try {
      if (localStage) {
        final existing =
            findFlareRecord(_mergedEntries, symptomsCategoryId: categoryId);
        if (existing != null) {
          // A flare record for today already exists in the local
          // view: the severity-only stage's purpose is satisfied
          // and the existing record is left untouched.
          return true;
        }
        final id = await _allocateId();
        final entry = buildFlareEntry(
          id: id,
          categoryId: categoryId,
          severity: severity,
          type: type,
        );
        final ok = await _stageAndApply(entry,
            serverKnown: false, fresh: _mergedEntries);
        if (ok && mounted) {
          _update(() => _checkInAnnouncement =
              flareLoggedAnnouncement(severity, type: type));
        }
        return ok;
      }
      final ctx = await _freshCommitContext();
      final resolvedId = _flareCategoryId ?? categoryId;
      final existing =
          findFlareRecord(ctx.merged, symptomsCategoryId: resolvedId);
      final QuickLogEntry entry;
      final bool serverKnown;
      if (existing != null) {
        entry = amendFlareEntry(existing, severity: severity, type: type);
        serverKnown = _serverKnownFor(existing, ctx);
      } else {
        final id = await _allocateId();
        entry = buildFlareEntry(
          id: id,
          categoryId: resolvedId,
          severity: severity,
          type: type,
        );
        serverKnown = false;
      }
      final ok = await _stageAndApply(entry,
          serverKnown: serverKnown, fresh: ctx.fresh);
      if (ok && mounted) {
        _update(() => _checkInAnnouncement =
            flareLoggedAnnouncement(severity, type: type));
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      _flareCommitInFlight = false;
    }
  }

  // ── Good-day commit (outbox upsert) ─────────────────────────────

  /// One good-day record per energy day, amended in place, in the
  /// check-in's Mood & Energy category. Returns true only when the
  /// LOCAL stage succeeded (Juno Item 11).
  Future<bool> _commitGood(List<String> options) async {
    if (_goodCommitInFlight) return false;
    if (options.isEmpty) return false;
    final categoryId = _feelingCategoryId;
    if (categoryId == null) return false;
    _goodCommitInFlight = true;
    try {
      final ctx = await _freshCommitContext();
      final resolvedId = _feelingCategoryId ?? categoryId;
      final existing =
          findGoodRecord(ctx.merged, moodCategoryId: resolvedId);
      final ordered = goodOptionsInSheetOrder(options);
      final QuickLogEntry entry;
      final bool serverKnown;
      if (existing != null) {
        entry = amendGoodEntry(existing, options: ordered);
        serverKnown = _serverKnownFor(existing, ctx);
      } else {
        final id = await _allocateId();
        entry = buildGoodEntry(
          id: id,
          categoryId: resolvedId,
          options: ordered,
        );
        serverKnown = false;
      }
      final ok = await _stageAndApply(entry,
          serverKnown: serverKnown, fresh: ctx.fresh);
      if (ok && mounted) {
        _update(() => _checkInAnnouncement = goodBody(ordered));
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      _goodCommitInFlight = false;
    }
  }


  // ── Summary ─────────────────────────────────────────────

  int? get _todayRanking =>
      _checkInToday == null ? null : feelingRankingOf(_checkInToday!);

  /// Item 7 origin rule: ranking 1–2 + flare ⇒ number-origin;
  /// ranking 3–5 + flare ⇒ late-added.
  SummaryFlareOrigin get _summaryFlareOrigin {
    final ranking = _todayRanking;
    if (_flareToday == null || ranking == null) {
      return SummaryFlareOrigin.none;
    }
    return ranking <= 2
        ? SummaryFlareOrigin.numberOrigin
        : SummaryFlareOrigin.lateAdded;
  }

  /// Home redesign — the check-in section the Today Summary sheet
  /// hosts. ALL state and commits stay here in _HomeScreenState; the
  /// builder re-reads them on every outbox change (the commit path's
  /// notify), so the sheet section reflects a ranking the moment it
  /// lands.
  ///
  /// Home polish round 4 (Part C) — the sheet no longer hosts the
  /// 1–5 INPUT (it lives in the Home top strip now, see
  /// [HomeCheckInStrip]). This section is DISPLAY-ONLY: the summary
  /// card once a ranking exists, or — while unscored — a flat
  /// prompt-only row carrying no input at all. There is exactly
  /// one 1–5 input in the app: the top strip.
  ///
  /// Round 5 (founder ruling, Nov 10, 2026): the summary card's
  /// former tap (the amend sheet) is removed — once the ranking
  /// is logged, the score is just shown on both scored surfaces.
  Widget _buildCheckInSection(BuildContext context) {
    return AnimatedBuilder(
      animation: _outbox,
      builder: (context, _) {
        if (_checkInToday != null && _todayRanking != null) {
          return CheckInSummaryCard(
            label: homeCheckInScoredLine(
              ranking: _todayRanking!,
              flareSeverity: _flareToday == null
                  ? null
                  : flareSeverityOf(_flareToday!),
              flareKind: _flareToday == null
                  ? null
                  : flareTypesOf(_flareToday!).firstOrNull,
              flareOrigin: _summaryFlareOrigin,
              goodOptions:
                  _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
            ),
            semanticsLabel: checkInSummarySemantics(
              ranking: _todayRanking!,
              flareSeverity: _flareToday == null
                  ? null
                  : flareSeverityOf(_flareToday!),
              flareKind: _flareToday == null
                  ? null
                  : flareTypesOf(_flareToday!).firstOrNull,
              flareOrigin: _summaryFlareOrigin,
              goodOptions:
                  _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
            ),
            announcement: _checkInAnnouncement,
            // Round 5: no onTap — the summary card is display-only
            // (founder ruling, Nov 10, 2026; see
            // checkin_summary_card.dart).
          );
        }
        if (_feelingVisible) {
          // Display-only unscored state (Juno Nov 10, 2026, §5 —
          // verbatim): label + supporting text saying where the
          // one input lives. No numerals, no checkbox, no tap
          // target — the input is the top strip on Home behind
          // this sheet.
          return Padding(
            key: const ValueKey('todaySheetCheckInDisplayOnly'),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Semantics(
              label: kSheetCheckInUnscoredSemantics,
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      kSheetCheckInLabel,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      kSheetCheckInUnscoredText,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return const SizedBox.shrink();
      },
    );
  }

  /// Round 4 (Part C) — the scored line for the Today Summary CARD
  /// FACE: Juno's reconciled Q2 form (Nov 10, 2026) — the
  /// `Morning Score: ` name prefix applied HERE, at the face only,
  /// over the same Item 7.1 composition the sheet's summary card
  /// shows bare (the single swap point, [homeCheckInScoredLine]).
  /// The prefix never enters the shared composition: the sheet
  /// card and every other Item 7 consumer keep the bare label.
  /// Null while the day is unscored.
  String? get _checkInScoredLine {
    if (_checkInToday == null || _todayRanking == null) return null;
    return 'Morning Score: ${homeCheckInScoredLine(
      ranking: _todayRanking!,
      flareSeverity:
          _flareToday == null ? null : flareSeverityOf(_flareToday!),
      flareKind: _flareToday == null
          ? null
          : flareTypesOf(_flareToday!).firstOrNull,
      flareOrigin: _summaryFlareOrigin,
      goodOptions: _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
    )}';
  }

  /// The face line's Item 7.2 semantics sentence — the same
  /// composition the sheet's summary card carries.
  String? get _checkInScoredSemantics {
    if (_checkInToday == null || _todayRanking == null) return null;
    return checkInSummarySemantics(
      ranking: _todayRanking!,
      flareSeverity:
          _flareToday == null ? null : flareSeverityOf(_flareToday!),
      flareKind: _flareToday == null
          ? null
          : flareTypesOf(_flareToday!).firstOrNull,
      flareOrigin: _summaryFlareOrigin,
      goodOptions: _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
    );
  }
}
