part of 'home_screen.dart';

/// Liquid intake state for the summary.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update].
extension _HomeIntake on _HomeScreenState {
  /// Derives the card state from [base] overlaid with the outbox's
  /// pending local entries. The merged result becomes the new local
  /// view (see [_intakeEntries]). When a derived entry is still
  /// pending — e.g. staged by a session the OS killed before its
  /// push — this also kicks the retry flush (the flare pattern).
  void _deriveIntakeState(List<QuickLogEntry> base) {
    _intakeEntries = _outbox.merge(base);
    final today = intakeEntriesForDay(_intakeEntries);
    final totals = intakeTotalsForDay(_intakeEntries);
    final targets = intakeTargetsInForce(
      _intakeTargetVersions,
      dayStart: totals.dayStart,
    );
    // Only a PENDING record kicks the retry flush here (a record
    // staged by a killed session loads as pending): a FAILED record
    // also sits in the outbox map, and re-kicking on every notify
    // would spin a retry loop — failed entries retry on the app's
    // normal sync triggers, per the outbox contract.
    var anyPending = false;
    for (final e in today) {
      if (_outbox.statusFor(e.id) == LogEntrySyncStatus.pending) {
        anyPending = true;
        break;
      }
    }
    if (anyPending) unawaited(_outbox.flush(_backend));
    if (!mounted) return;
    final changed =
        totals.fluidMl != _intakeTotals?.fluidMl ||
        totals.sodiumMg != _intakeTotals?.sodiumMg ||
        totals.eventCount != _intakeTotals?.eventCount ||
        today.map((e) => e.id).join(',') !=
            _intakeTodayEntries.map((e) => e.id).join(',') ||
        targets?.effectiveFromDayMs !=
            _intakeTargetsToday?.effectiveFromDayMs ||
        targets?.fluidTargetMl != _intakeTargetsToday?.fluidTargetMl ||
        targets?.sodiumTargetMg != _intakeTargetsToday?.sodiumTargetMg;
    _intakeTodayEntries = today;
    _intakeTotals = totals;
    _intakeTargetsToday = targets;
    if (changed) _update(() {});
  }

  /// The outbox changed (disk load landed, an entry was staged, a
  /// push settled): re-derive from the local merged view.
  void _onIntakeOutboxChanged() {
    if (!mounted || _intakeCategoryId == null) return;
    _deriveIntakeState(_intakeEntries);
  }

  /// Resolves the Hydration category + today's intake state from
  /// the REAL pulled data, and the targets/presets from the
  /// on-device settings store. Any failure leaves the card
  /// unrendered — the honest state, never a guess.
  Future<void> _loadIntakeState() async {
    try {
      String? email;
      try {
        email = await _backend.readEmail();
      } catch (_) {
        email = null;
      }
      await _outbox.load(ownerEmail: email);
      // Settings (targets + presets) are device-local; they load
      // independently of the pull.
      final versions = await _intakeSettings.loadTargets();
      if (!mounted) return;
      _intakeTargetVersions = versions;
      final pull = await _backend.fetchSyncPull();
      if (pull == null) return;
      final nicknameRaw = pull['nickname'];
      if (nicknameRaw is String) _nickname = nicknameRaw;
      final entries = await _backend.fetchLogEntryDtos();
      final categories = await _backend.fetchLogCategories();
      final categoryId = resolveIntakeCategoryId(categories);
      if (!mounted) return;
      _intakeCategoryId = categoryId;
      if (categoryId == null) {
        // Name miss: the whole surface hides (spec §4.1/Q4). The
        // R4 seed label is NOT consumed here (Vera C3): the card
        // never presented, so the stored flag stays pending for
        // the first load that actually presents it.
        if (_intakeTodayEntries.isNotEmpty) {
          _update(() => _intakeTodayEntries = const []);
        }
        return;
      }
      _deriveIntakeState(entries);
      // Home mock redesign (Dec 18, 2026): the intake card left
      // Home, so the one-time R4 seed label is no longer consumed
      // here — it stays pending for a surface that presents it.
      // A plain setState so the card appears even on a no-data day
      // (the derivation only fires on a totals change; the category
      // resolving is itself a render change).
      if (mounted) _update(() {});
    } catch (_) {
      // Honest unrendered state — the card never renders on a guess.
    }
  }
}
