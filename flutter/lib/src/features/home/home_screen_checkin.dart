part of 'home_screen.dart';

/// The feeling / flare / good-day check-in, its outbox, migraine
/// details and the check-in section.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update]. Methods used as tear-offs (listeners,
/// callbacks) stay on the State class: extension tear-offs are not
/// equal to each other, so removeListener would miss them.
extension _HomeCheckIn on _HomeScreenState {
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
    final presentation = attack.isGuided
        ? openGuidedMigraineFlow(context, controller: controller,
            onOpenLoggedEntry: (id) {
              if (!mounted) return;
              Navigator.of(context).push<void>(SlidePageRoute<void>(
                  reducedMotion: animationsDisabled(context),
                  builder: (_) => HistoryScreen(focusEntryId: id, backend: _backend)));
            })
        : showMigraineDetailsForm(context, controller: controller, attack: attack);
    presentation.whenComplete(() => _migraineFormShowing = false);
  }

  /// Merged check-in — resolves ALL of today's check-in state
  /// (ranking visibility, flare record, good record) from the REAL
  /// pulled entries overlaid with the outbox. Any failure leaves
  /// the number card hidden and no summary shown — the honest
  /// state, never a guess.
  Future<void> _loadCheckInState() async {
    final generation = ++_checkInLoadGeneration;
    final owner = _checkInOwner;
    bool current() => mounted && generation == _checkInLoadGeneration &&
        _checkInOwner == owner;
    try {
      final session = await _backend.captureCoachActionSession();
      final email = await _backend.readEmail();
      if (!current() || (owner != null && owner.isNotEmpty &&
          (session?.owner != owner || email?.trim().toLowerCase() != owner))) {
        return;
      }
      await _outbox.load(ownerEmail: email);
      if (!current() || await _backend.captureCoachActionSession() != session) return;
      final livePull = _backend.fetchSyncPull();
      final snap = OfflineSyncSnapshot.instance;
      if (snap.isEnabled && email != null && session != null) {
        final cats = await snap.categories(owner: email);
        final saved = await snap.entries(owner: email);
        final active = await _backend.captureCoachActionSession();
        if (current() && active == session && cats != null && saved != null) {
          _feelingCategoryId = resolveFeelingCategoryId(cats);
          _flareCategoryId = resolveFlareCategoryId(cats);
          final cacheDate = snap.savedAt;
          final today = dateStrOf(DateTime.now());
          _knownEntryBase = (cacheDate != null && dateStrOf(cacheDate) == today) ||
              saved.any((e) => dateStrOf(DateTime.fromMillisecondsSinceEpoch(e.timestamp)) == today);
          _checkInEvidenceDay = _knownEntryBase ? _operativeCheckInDay : null;
          _headsUpCheckInSession = session;
          _deriveCheckInState(saved);
          _update(() {});
        }
      }
      final pull = await livePull;
      if (pull == null || pull['entries'] is! List || pull['categories'] is! List ||
          await _backend.captureCoachActionSession() != session || !current()) {
        return;
      }
      final nicknameRaw = pull['nickname'];
      if (nicknameRaw is String) _nickname = nicknameRaw;
      final sources = OfflineSyncSnapshot.decodeMorningScoreSources(
          pull['entries'] as List, pull['categories'] as List);
      _feelingCategoryId = resolveFeelingCategoryId(sources.categories);
      _flareCategoryId = resolveFlareCategoryId(sources.categories);
      _knownEntryBase = true;
      _checkInEvidenceDay = _operativeCheckInDay;
      _headsUpCheckInSession = session;
      _deriveCheckInState(sources.entries);
      _update(() {});
    } catch (_) {
      // A failed refresh never removes the last confirmed entries.
    }
  }

  /// Derives today's three records from [base] overlaid with the
  /// outbox's pending local entries (a pending record counts).
  void _deriveCheckInState(List<QuickLogEntry> base) {
    final owner = _checkInOwner;
    _mergedEntries = owner != null && _outbox.ownerEmail != owner
        ? List<QuickLogEntry>.of(base) : _outbox.merge(base);
    if (_knownEntryBase && mounted) {
      final today = dateStrOf(DateTime.now());
      final count = _mergedEntries.where((e) =>
          dateStrOf(DateTime.fromMillisecondsSinceEpoch(e.timestamp)) == today).length;
      final cache = HomeDataCache.instance;
      if (cache.applyLogCountToday(count)) {
        _update(() => _vitals = cache.snapshot.vitals);
        unawaited(cache.persist());
      }
    }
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

  /// Fresh-pull context for a commit: invalidates the pull,
  /// re-reads entries + categories when the pull succeeds, and
  /// returns the merged view commits must re-check against (the
  /// check-in's re-check precedent, mirrored from _commitFlare).
  /// A failed pull falls back to the local merged view — the
  /// outbox allocation + stage still guard the write, exactly as
  /// the shipped flare commit behaved on a null pull.
  Future<({List<QuickLogEntry> fresh, List<QuickLogEntry> merged, bool pullOk})>
      _freshCommitContext({({String owner, int generation})? session}) async {
    _backend.invalidateSyncPull();
    final pull = session == null ? await _backend.fetchSyncPull()
        : await TabsBackend.forSession(session.generation, _backend.fetchSyncPull);
    if (pull == null || !await _checkInSessionStillCurrent(session)) {
      return (fresh: _mergedEntries, merged: _mergedEntries, pullOk: false);
    }
    final entries = session == null ? await _backend.fetchLogEntryDtos()
        : await TabsBackend.forSession(session.generation, _backend.fetchLogEntryDtos);
    final categories = session == null ? await _backend.fetchLogCategories()
        : await TabsBackend.forSession(session.generation, _backend.fetchLogCategories);
    if (!await _checkInSessionStillCurrent(session)) {
      return (fresh: const <QuickLogEntry>[], merged: const <QuickLogEntry>[], pullOk: false);
    }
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
    ({String owner, int generation})? session,
  }) async {
    if (session != null && (!mounted || _checkInOwner != session.owner ||
        await _backend.captureCoachActionSession() != session)) {
      return false;
    }
    final staged = session == null
        ? await _outbox.stageForBackend(
            entry, backend: _backend, serverKnown: serverKnown)
        : await _outbox.stage(entry, serverKnown: serverKnown,
            ownerEmail: session.owner, requireOwnerMatch: true);
    if (!staged) return false;
    if (!mounted) return true;
    if (session != null && (_checkInOwner != session.owner ||
        await _backend.captureCoachActionSession() != session)) {
      return false;
    }
    _mergedEntries = _outbox.merge([...fresh, entry]);
    _deriveFromMerged();
    unawaited(_outbox.flush(_backend));
    unawaited(_loadHealthData());
    return true;
  }

  Future<bool> _checkInSessionStillCurrent(
      ({String owner, int generation})? session) async =>
      mounted && (session == null || (_checkInOwner == session.owner &&
          await _backend.captureCoachActionSession() == session));

  Future<String> _allocateCheckInId(
      ({String owner, int generation})? session) => session == null
      ? _allocateId()
      : _outbox.allocateEntryId(ownerEmail: session.owner, requireOwnerMatch: true);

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
      int level, {({String owner, int generation})? session}) async {
    final categoryId = _feelingCategoryId;
    if (categoryId == null) return null;
    final day = _operativeCheckInDay;
    Future<bool> current() async => mounted &&
        _operativeCheckInDay == day && (session == null ||
        (_checkInOwner == session.owner &&
         await _backend.captureCoachActionSession() == session));
    // A signed-in ranking re-reads the actual category and entries in
    // the captured session. Never stage against a removed category or
    // rebind the outbox after an intervening account switch.
    ({List<QuickLogEntry> fresh, List<QuickLogEntry> merged, bool pullOk}) ctx;
    if (session == null) {
      ctx = await _freshCommitContext();
    } else {
      _backend.invalidateSyncPull();
      final pull = await _backend.fetchSyncPull();
      if (!await current()) return null;
      if (pull != null && pull['entries'] is List && pull['categories'] is List) {
        final sources = OfflineSyncSnapshot.decodeMorningScoreSources(
            pull['entries'] as List, pull['categories'] as List);
        final resolved = resolveFeelingCategoryId(sources.categories);
        _feelingCategoryId = resolved;
        _flareCategoryId = resolveFlareCategoryId(sources.categories);
        _knownEntryBase = true;
        _checkInEvidenceDay = day;
        if (resolved == null) {
          _deriveCheckInState(sources.entries);
          return null;
        }
        ctx = (fresh: sources.entries, merged: _outbox.merge(sources.entries),
            pullOk: true);
      } else {
        // The existing durable offline path may use today's known
        // owner-bound base. A failed first lookup never becomes one.
        if (!_knownEntryBase || _checkInEvidenceDay != day ||
            _headsUpCheckInSession != session) {
          return null;
        }
        ctx = (fresh: _mergedEntries, merged: _mergedEntries, pullOk: false);
      }
    }
    if (!await current()) return null;
    final resolvedId = _feelingCategoryId ?? categoryId;
    final graceWindow = _grace?.activeWindow;
    final existing = findFeelingCheckInEntry(ctx.merged,
        moodCategoryId: resolvedId,
        now: graceWindow?.closingDayStart.add(const Duration(hours: 2)),
        windowEnd: graceWindow?.deadline);
    if (existing != null) {
      _deriveCheckInState(ctx.fresh);
      return (entry: existing, created: false);
    }
    final id = session == null
        ? await _allocateId()
        : await _outbox.allocateEntryId(
            ownerEmail: session.owner, requireOwnerMatch: true);
    if (!await current()) return null;
    final entry = buildFeelingEntry(
      level: level,
      categoryId: resolvedId,
      id: id,
    );
    final ok = await _stageAndApply(entry,
        serverKnown: false, fresh: ctx.fresh, session: session);
    if (!ok || !await current()) return null;
    // VC 100138 — the check-in just saved: re-project the 8 PM
    // reminder so today's one-shot drops (the merged view the
    // sync derives from already includes this entry — see
    // _stageAndApply).
    _syncCheckInReminderAfterSave();
    return (entry: entry, created: true);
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
  Future<void> _runLowFollowUp(int level, {
    ({String owner, int generation})? session,
  }) async {
    if (!await _checkInSessionStillCurrent(session)) return;
    final severity = severityForRanking(level);
    if (severity == null) return;
    final preExisting = _flareToday;
    var stagedOk = preExisting != null;
    if (preExisting == null) {
      stagedOk = await _commitFlare(
        severity: severity,
        type: null,
        localStage: true,
        session: session,
      );
    }
    if (!await _checkInSessionStillCurrent(session)) return;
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
          session: session,
        );
        if (ok) committedViaSheet = true;
        return ok;
      },
      onJustLog: () async {
        if (!await _checkInSessionStillCurrent(session)) return false;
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
          session: session,
        );
        if (ok) committedViaSheet = true;
        return ok;
      },
    );
    // F1 dismissal retry: the sheet closed without a successful
    // commit and the pre-stage had failed — dismissal is a commit
    // path (Item 4), so the declared severity-only flare gets one
    // more stage attempt now.
    if (!await _checkInSessionStillCurrent(session)) return;
    if (!committedViaSheet && preExisting == null && !stagedOk) {
      await _commitFlare(severity: severity, type: null, localStage: true, session: session);
    }
    if (await _checkInSessionStillCurrent(session)) _deriveCheckInState(_mergedEntries);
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
    ({String owner, int generation})? session,
  }) async {
    if (_flareCommitInFlight || !await _checkInSessionStillCurrent(session)) {
      return false;
    }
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
        final id = await _allocateCheckInId(session);
        final entry = buildFlareEntry(
          id: id,
          categoryId: categoryId,
          severity: severity,
          type: type,
        );
        final ok = await _stageAndApply(entry,
            serverKnown: false, fresh: _mergedEntries, session: session);
        if (ok && await _checkInSessionStillCurrent(session)) {
          _update(() => _checkInAnnouncement =
              flareLoggedAnnouncement(severity, type: type));
        }
        return ok;
      }
      final ctx = await _freshCommitContext(session: session);
      if (!await _checkInSessionStillCurrent(session)) return false;
      final resolvedId = _flareCategoryId ?? categoryId;
      final existing =
          findFlareRecord(ctx.merged, symptomsCategoryId: resolvedId);
      final QuickLogEntry entry;
      final bool serverKnown;
      if (existing != null) {
        entry = amendFlareEntry(existing, severity: severity, type: type);
        serverKnown = _serverKnownFor(existing, ctx);
      } else {
        final id = await _allocateCheckInId(session);
        entry = buildFlareEntry(
          id: id,
          categoryId: resolvedId,
          severity: severity,
          type: type,
        );
        serverKnown = false;
      }
      final ok = await _stageAndApply(entry,
          serverKnown: serverKnown, fresh: ctx.fresh, session: session);
      if (ok && await _checkInSessionStillCurrent(session)) {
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
