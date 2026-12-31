part of 'home_screen.dart';

/// Daily Score, energy battery and the vitals rings.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update]. Methods used as tear-offs (listeners,
/// callbacks) stay on the State class: extension tear-offs are not
/// equal to each other, so removeListener would miss them.
extension _HomeDailyScore on _HomeScreenState {
  Future<void> _loadRingMetrics() async {
    final keys = await _settingsStore.getHomeRingMetricKeys();
    if (!mounted || keys == null) return;
    _update(() => _ringMetrics = parseHomeRingMetrics(keys));
  }

  /// The Total cal ring's reference: the cached value paints first
  /// (it is the same user and the same body), then the live profile
  /// refreshes and re-stores it. A profile that cannot answer —
  /// offline, or missing age/weight/height — leaves the cached value
  /// alone, and with no cache the ring gauges against the average
  /// adult's day.
  Future<void> _loadEnergyReference() async {
    final cached = await _settingsStore.getDailyEnergyReference();
    if (!mounted) return;
    if (cached != null) _update(() => _energyReference = cached);
    Map<String, dynamic>? profile;
    try {
      profile = await _backend.fetchProfile();
    } catch (_) {
      profile = null;
    }
    if (!mounted || profile == null) return;
    final rawAge = profile['age'];
    final age = rawAge is num
        ? rawAge.toInt()
        : int.tryParse('${rawAge ?? ''}'.trim());
    double? asDouble(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.trim());
    String nameOf(Map<String, dynamic> row) => '${row['name'] ?? ''}';
    final sex = resolveBodyFigure(
      profileGender: profile['gender']?.toString(),
      conditions: [
        for (final row in TabsBackend.decodeProfileList(profile['conditions']))
          nameOf(row),
      ],
      medications: [
        for (final row in TabsBackend.decodeProfileList(profile['medications']))
          nameOf(row),
      ],
    );
    final personal = personalDailyTotalEnergyKcal(
      age: age,
      weightKg: asDouble(profile['weightKg']),
      heightCm: asDouble(profile['heightCm']),
      sex: sex,
    );
    if (personal == null) return;
    _update(() => _energyReference = personal);
    unawaited(_settingsStore.setDailyEnergyReference(personal));
  }

  Future<void> _refreshEnergyBattery({
    Map<String, DailyBiometrics>? historyRows,
    EnergyBatteryStoreStamp? expectedBatteryStamp,
    bool isRebind = false,
    bool recoverSavedHeart = true,
  }) async {
    final batteryStore =
        widget.energyBatteryStore ?? EnergyBatteryStore.instance;
    final historyStore = widget.healthHistoryStore ?? HealthHistoryStore.instance;
    final today = historyDateStr(DateTime.now());
    final expectedOwner =
        (widget.email ?? historyStore.ownerEmail)?.trim().toLowerCase();
    if (expectedOwner == null || expectedOwner.isEmpty) {
      if (_batteryToday != null && mounted) {
        _update(() => _batteryToday = null);
      }
      return;
    }

    // If the battery store's owner stamp changed while the caller was awaiting
    // history rows, discard those rows so they can never be paired with a
    // different owner's battery store.
    var rows = historyRows;
    if (expectedBatteryStamp != null &&
        !batteryStore.stampIsCurrent(expectedBatteryStamp)) {
      rows = null;
      if (_batteryToday != null && mounted) {
        _update(() => _batteryToday = null);
      }
    }

    // Bind (or rebind) the battery store to the current owner before reading
    // any calibration, summaries, or starts.
    if (!batteryStore.isLoaded || batteryStore.ownerEmail != expectedOwner) {
      if (_batteryToday != null && mounted) {
        _update(() => _batteryToday = null);
      }
      try {
        await batteryStore.warmFromDisk(currentEmail: expectedOwner);
      } catch (_) {
        // Fail soft when secure storage is unavailable (e.g., widget tests).
        return;
      }
      if (!mounted) return;
    }

    final boundStamp = batteryStore.ownerStamp;
    if (!batteryStore.isLoaded || boundStamp.email != expectedOwner) {
      return;
    }

    // Background capture commits Battery independently of Health History.
    // Reload that committed state rather than trusting a warmed in-memory blob.
    try {
      await batteryStore.adoptCommitted(boundStamp)
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
    if (!mounted || !batteryStore.stampIsCurrent(boundStamp)) return;
    if (recoverSavedHeart && widget.healthHistoryStore == null &&
        widget.energyBatteryStore == null) {
      final sync = HealthHistorySync.withDeps(
        store: historyStore, batteryStore: batteryStore,
      );
      final recovery = sync.recoverTodayBatteryFromSavedHeart();
      try {
        await recovery.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        // A timeout limits foreground waiting, not the actual recovery.
        // Repaint when it really finishes rather than leaving the open
        // Battery detail on a stale missing-HR message indefinitely.
        unawaited(recovery.then((_) async {
          if (!mounted || !batteryStore.stampIsCurrent(boundStamp) ||
              expectedOwner != (widget.email ?? historyStore.ownerEmail)
                  ?.trim().toLowerCase() ||
              today != historyDateStr(DateTime.now())) {
            return;
          }
          await _refreshEnergyBattery(recoverSavedHeart: false);
        }).catchError((Object _) {}));
      }
      if (!mounted || !batteryStore.stampIsCurrent(boundStamp)) return;
    }

    BatteryScoreInputs? scoreInputs;
    if (rows != null) {
      if (historyStore.ownerEmail != null &&
          historyStore.ownerEmail != expectedOwner) {
        return;
      }
      scoreInputs = EnergyBatteryStore.scoreInputsFromHistory(rows, today);
    } else {
      final historyStamp = historyStore.ownerStamp;
      try {
        final all = await historyStore.readAll();
        if (!mounted) return;
        if (!batteryStore.stampIsCurrent(boundStamp) ||
            (historyStamp.email != null &&
                !historyStore.stampIsCurrent(historyStamp))) {
          if (!isRebind) {
            unawaited(_refreshEnergyBattery(isRebind: true));
          }
          return;
        }
        if (historyStore.ownerEmail != null &&
            historyStore.ownerEmail != expectedOwner) {
          return;
        }
        scoreInputs = EnergyBatteryStore.scoreInputsFromHistory(all, today);
      } catch (_) {
        scoreInputs = null;
      }
    }

    if (!mounted) return;
    if (!batteryStore.isLoaded ||
        !batteryStore.stampIsCurrent(boundStamp) ||
        batteryStore.ownerEmail != expectedOwner) {
      if (!isRebind) {
        unawaited(_refreshEnergyBattery(isRebind: true));
      }
      return;
    }

    final resolved = resolveTodayBattery(
      store: batteryStore,
      today: today,
      expectedOwnerEmail: expectedOwner,
      scoreInputs: scoreInputs,
    );
    if (mounted && batteryStore.stampIsCurrent(boundStamp)) {
      _update(() => _batteryToday = resolved);
      _refreshOpenBatteryDetail?.call();
      _scheduleBatteryHistoryRetry();
    }
  }

  Future<void> _loadDailyScore() async {
    final store = widget.healthHistoryStore ?? HealthHistoryStore.instance;
    final batteryStore =
        widget.energyBatteryStore ?? EnergyBatteryStore.instance;
    final today = historyDateStr(DateTime.now());

    // Derives today's score + pending flag from a store read —
    // the exact expressions this load has always used — and
    // paints only when they actually changed (no flicker on
    // repeated calls). Display derivation only: writes nothing.
    void paintFrom(
      Map<String, DailyBiometrics> all, {
      EnergyBatteryStoreStamp? batteryStampBefore,
    }) {
      final row = all[today];
      final score = row?.hasMinimumScore == true ? row!.dailyScore : null;
      final provisional = score != null &&
          row!.scoreLegCount == dailyScoreMinimumLegs;
      final missing = provisional
          ? [
              if (row.scoreSleep == null) DailyScoreComponent.sleep,
              if (row.scoreHrv == null) DailyScoreComponent.hrv,
              if (row.scoreRestingHr == null) DailyScoreComponent.restingHr,
            ]
          : score == null
              ? missingScoreComponents(all, today)
              : const <DailyScoreComponent>[];
      final pending = provisional ||
          (score == null &&
              (missing.length < DailyScoreComponent.values.length ||
                  all.values.any((r) => r.hasMinimumScore)));
      var missingChanged = missing.length != _todayMissing.length;
      if (!missingChanged) {
        for (var i = 0; i < missing.length; i++) {
          if (missing[i] != _todayMissing[i]) {
            missingChanged = true;
            break;
          }
        }
      }
      if (score != _todayScore ||
          pending != _todayScorePending ||
          provisional != _todayScoreProvisional ||
          missingChanged) {
        _update(() {
          _todayScore = score;
          _todayScorePending = pending;
          _todayScoreProvisional = provisional;
          _todayMissing = missing;
        });
      }
      unawaited(
        _refreshEnergyBattery(
          historyRows: all,
          expectedBatteryStamp: batteryStampBefore,
        ),
      );
    }

    // BACKGROUND REFRESH: the existing snapshot → compute →
    // re-read chain, unchanged and in the same order, runs
    // behind the painted score and repaints on a change. Its
    // start is single-shot per load, kicked by whichever lands
    // first: the first paint completing (the normal case — the
    // chain then starts right after the paint), or the end of
    // the first frame. The frame kick exists so a first store
    // read that never lands cannot strand the chain behind it:
    // at base this load's first await WAS the snapshot, so the
    // capture (and its app-wide single-flight) always started
    // from this call even when the store read behind it wedged.
    Future<void>? chain;
    Future<void> startChain() => chain ??= _refreshDailyScoreChain(
        store: store, today: today, paintFrom: paintFrom);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(startChain());
    });

    // PAINT-FIRST (Oct 22, 2026): read the store and paint
    // today's stored score immediately, before the snapshot.
    // A due capture used to hold the header circle in its
    // no-number building state for the reads' full duration
    // even when today's score was already sitting in the store.
    // This paint performs NO computeMissingScores run and
    // persists nothing.
    final batteryStampBefore = batteryStore.ownerStamp;
    try {
      final all = await store.readAll();
      if (!mounted) return;
      paintFrom(all, batteryStampBefore: batteryStampBefore);
    } catch (_) {
      // The circle keeps its building state — never a fake number.
    }
    await startChain();
  }

  /// Repaints once the scalar phase lands. The full-capture continuation
  /// retains the snapshot-first ordering for write-once score computation.
  Future<void> _refreshDailyScoreChain({
    required HealthHistoryStore store,
    required String today,
    required void Function(
      Map<String, DailyBiometrics>, {
      EnergyBatteryStoreStamp? batteryStampBefore,
    }) paintFrom,
  }) async {
    Future<void> repaint() async {
      final batteryStore =
          widget.energyBatteryStore ?? EnergyBatteryStore.instance;
      final batteryStampBefore = batteryStore.ownerStamp;
      final all = await store.readAll();
      if (!mounted) return;
      final currentOwner = widget.email?.trim().toLowerCase();
      if (store.ownerEmail != null && store.ownerEmail != currentOwner) return;
      paintFrom(all, batteryStampBefore: batteryStampBefore);
      if (all.isNotEmpty) _update(() => _localHealthRevision++);
    }

    Future<void> finish(Future<bool> snapshot,
        {Future<void>? scalarPaint}) async {
      try {
        await snapshot;
        // Home backfills past days only. The capture's post-walk
        // engine run is the only automatic path that can score today.
        await DailyScoreEngine(store: store, scoreSync: _scoreSync)
            .computeMissingScores(beforeDate: today);
        await scalarPaint;
        await repaint();
      } catch (_) {
        // The circle keeps its last painted state.
      }
    }

    final injectedCapture = widget.dailyScoreSnapshotCapture;
    if (injectedCapture != null) {
      await finish(Future.sync(() => injectedCapture(force: false)));
      return;
    }

    final capture = HealthHistorySync.withDeps(
      store: store,
      scoreSync: _scoreSync,
      batteryStore: widget.energyBatteryStore ??
          (widget.healthHistoryStore == null
              ? EnergyBatteryStore.instance
              : null),
    ).captureForScoreRepaint();
    final scalarPaint = capture.scalarLegs.then((landed) async {
      if (!landed) return;
      try {
        await repaint();
      } catch (_) {
        // The full-capture continuation can still repaint.
      }
    });
    unawaited(finish(capture.complete, scalarPaint: scalarPaint));
    await scalarPaint;
  }

  Future<bool> _retryBatteryHistory() async {
    final injectedCapture = widget.dailyScoreSnapshotCapture;
    final Future<bool> capture;
    if (injectedCapture != null) {
      capture = Future.sync(() => injectedCapture(force: true));
    } else {
      final sync = HealthHistorySync.withDeps(
        store: widget.healthHistoryStore ?? HealthHistoryStore.instance,
        scoreSync: _scoreSync,
        batteryStore: widget.energyBatteryStore ??
            (widget.healthHistoryStore == null
                ? EnergyBatteryStore.instance
                : null),
      );
      // Uses the existing account-safe flight and reads only due history.
      final store = widget.energyBatteryStore ?? EnergyBatteryStore.instance;
      final owner = widget.email?.trim().toLowerCase();
      final ownerStamp = store.ownerStamp;
      final today = historyDateStr(DateTime.now());
      if (mounted && _batteryRetryForeground && sync.captureInFlight) {
        unawaited(sync.recoverTodayBatteryFromSavedHeart().then((_) async {
          if (!mounted || !store.stampIsCurrent(ownerStamp) ||
              owner != widget.email?.trim().toLowerCase() ||
              today != historyDateStr(DateTime.now())) {
            return;
          }
          await _refreshEnergyBattery(recoverSavedHeart: false);
        }).catchError((Object _) {}));
      }
      capture = sync.captureForBatteryHistory(
        canStart: () => mounted &&
            _batteryRetryForeground &&
            owner != null &&
            owner == widget.email?.trim().toLowerCase() &&
            owner == ownerStamp.email &&
            store.stampIsCurrent(ownerStamp) &&
            today == historyDateStr(DateTime.now()),
      );
    }
    final finished = await capture;
    if (mounted) await _refreshEnergyBattery();
    return finished;
  }

  Future<void> _openEnergyBattery() async {
    final batteryToday = _batteryToday;
    if (batteryToday == null) return;
    final owner = widget.email;
    var data = batteryToday.breakdownData;
    var retrying = false;
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => StatefulBuilder(
          builder: (routeContext, updateRoute) {
            _refreshOpenBatteryDetail = () {
              if (!routeContext.mounted || !mounted || widget.email != owner) return;
              final current = _batteryToday?.breakdownData;
              if (current != null) updateRoute(() => data = current);
            };
            return EnergyBatteryScreen(
            data: data,
            retryingHistory: retrying,
            onRetryHistory: () async {
              if (retrying || !mounted || widget.email != owner) return;
              updateRoute(() => retrying = true);
              String? message;
              try {
                final finished = await _retryBatteryHistory().timeout(
                  const Duration(seconds: 30),
                );
                if (!finished) {
                  message = 'Could not finish checking history. Try again later.';
                }
              } on TimeoutException {
                final sync = HealthHistorySync.withDeps(
                  store: widget.healthHistoryStore ?? HealthHistoryStore.instance,
                );
                message = sync.captureInFlight
                    ? 'History is still syncing. Battery updates as readings arrive.'
                    : 'History check timed out. Try again later.';
              } catch (_) {
                message = 'Could not sync history. Try again later.';
              }
              if (!routeContext.mounted || !mounted || widget.email != owner) {
                return;
              }
              updateRoute(() {
                retrying = false;
                data = _batteryToday?.breakdownData ?? data;
              });
              if (message != null) {
                ScaffoldMessenger.of(routeContext).showSnackBar(
                  SnackBar(content: Text(message)),
                );
              }
            },
          );
          },
        ),
      ),
    );
    _refreshOpenBatteryDetail = null;
    if (mounted) unawaited(_refreshEnergyBattery());
  }

  Future<void> _openDailyScore() async {
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => DailyScoreScreen(
          store: widget.healthHistoryStore,
          // Thread Home's snapshot capture through: in production
          // both default to the same real sync; in tests the
          // injected capture governs the pushed screen too, so a
          // screen pump never falls back to a real-channel capture
          // (whose reads legitimately pend — and, since the V-2
          // read bound, would leave the bound's timer pending at
          // teardown).
          snapshotCapture: widget.dailyScoreSnapshotCapture,
          // Thread the resolved server sync through too: the
          // pushed screen's flush/hydration on open and its
          // engine run act on the same sync Home uses.
          scoreSync: _scoreSync,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_loadDailyScore());
  }

  /// Seventh founder ruling (Nov 9, 2026) — the header weather
  /// ELEMENT, in its exact production construction, now built here
  /// and passed into TodaySummaryCard as its header trailing widget
  /// (the AppBar action is gone; all weather machinery above is
  /// production-identical). Home rebuilds when weather state lands,
  /// and the card face lives in this build tree, so the element
  /// refreshes with it.
  /// Home mock redesign (Dec 18, 2026): the Daily Score ring in the
  /// Today Summary card's top-right corner (it moved there from the
  /// old corner band). Same tap (Daily Score screen) and the same
  /// semantics sentences as the band's face.
  ///
  /// Founder ruling (Dec 18, 2026): the corner stays clean — no
  /// visible "Waiting on…" / "Provisional" lines under the ring. Both
  /// are carried in the ring's semantics label instead, including
  /// the missing components of a scored-but-incomplete day.
  Widget _buildDailyScoreCorner() {
    final String label;
    if (_todayScore != null) {
      label = 'Daily Score $_todayScore, '
          '${bandForScore(_todayScore!).label}'
          '${_todayScorePending && _todayMissing.isNotEmpty ? ', ${homeWaitingOnLine(_todayMissing)}' : ''}';
    } else if (_todayScorePending && _todayMissing.isNotEmpty) {
      label = 'Daily Score, ${homeWaitingOnLine(_todayMissing)}';
    } else if (_todayScorePending) {
      label = 'Daily Score, waiting for today\'s health data';
    } else {
      label = 'Daily Score, building baseline';
    }
    return Semantics(
      button: true,
      label: _todayScoreProvisional ? '$label, $provisionalMarker' : label,
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('home_daily_score_corner'),
        onTap: () => unawaited(_openDailyScore()),
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: DailyScoreFace(score: _todayScore, size: 42),
          ),
        ),
      ),
    );
  }
}
