/// Water / Liquid Intake — Quick Log → derived drinks (SPEC
/// water_derivation; ACCEPTANCE "Log route", D1, D11).
///
/// A view over the log: the log entry is NEVER modified. For each log
/// entry the outbox holds, the entry's text is parsed and the derived
/// drink is reconciled by log entry id:
/// - new or changed text (fingerprint differs) → re-parse, replace;
/// - unchanged text → nothing (a user's edit of the derived amount
///   survives; a drink the user deleted in the Water screen stays
///   deleted);
/// - a DELETED log entry → its derived drink is removed.
///
/// Deletion is NOT inferred from an entry vanishing from the outbox:
/// the outbox drops every entry once the server confirms it
/// (LogEntryOutbox._removeIfCurrent), so "vanished" usually means
/// "synced". Deletes arrive through [LogEntryOutbox.deletionListeners]
/// instead, which fire from the two delete funnels: the outbox's own
/// cancel (local-only delete) and TabsBackend.deleteLogEntry (server
/// delete). An Undo restores/re-stages the entry, which re-derives.
///
/// Intake-card entries (the "Salt & water" card, Hydration category,
/// `Intake` chip) carry a structured `v:1` payload instead of prose;
/// they derive from the payload — never from its JSON text.
library;

import 'dart:async';

import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_parse.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/features/home/intake_logging.dart'
    show IntakePayload, isIntakeEntry, intakeKindWater, intakeKindElectrolyte;
import 'package:tabs_lab/src/features/quicklog/history_screen.dart'
    show entryCombinedText;

/// Stable fingerprint of what a log entry says (text + time + category).
String logEntryFingerprint(QuickLogEntry e) {
  final s =
      '${e.categoryId}\u0001${e.timestamp}\u0001${e.chips}\u0001'
      '${e.body}\u0001${e.manualText}';
  // FNV-1a 64-bit, hex — short, deterministic, no dependency.
  var h = 0xcbf29ce484222325;
  for (final unit in s.codeUnits) {
    h ^= unit;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toUnsigned(64).toRadixString(16);
}

/// The drink a log entry stands for, or null.
WaterParseResult? deriveDrink(QuickLogEntry e, WaterServings servings) {
  if (isIntakeEntry(e)) {
    final p = IntakePayload.tryParse(e.manualText);
    if (p == null) return null;
    final type = switch (p.kind) {
      intakeKindWater => DrinkType.water,
      intakeKindElectrolyte => DrinkType.electrolyte,
      _ => null, // Salt is not a drink
    };
    if (type == null) return null;
    final ml = p.fluidMl;
    if (ml == null) {
      return WaterParseResult(
        amountMl: servings.glassMl,
        amountSource: AmountSource.assumed,
        drinkType: type,
      );
    }
    if (ml <= 0 || ml > kMaxDrinkMl) return null;
    return WaterParseResult(
      amountMl: ml,
      amountSource: AmountSource.stated,
      drinkType: type,
    );
  }
  return parseWaterText(entryCombinedText(e), servings);
}

class WaterDerivation {
  final WaterStore store;
  final LogEntryOutbox outbox;

  WaterDerivation({required this.store, required this.outbox});

  bool _attached = false;
  bool _scheduled = false;
  Future<void>? _running;
  bool _rerun = false;

  void attach() {
    if (_attached) return;
    _attached = true;
    outbox.addListener(_onOutboxChanged);
    LogEntryOutbox.deletionListeners.add(_onDeleted);
    _onOutboxChanged(); // on start
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    outbox.removeListener(_onOutboxChanged);
    LogEntryOutbox.deletionListeners.remove(_onDeleted);
  }

  /// Coalesces bursts of outbox notifications into one pass (a
  /// microtask, not a Timer: nothing is left pending when a widget
  /// test tears down).
  void _onOutboxChanged() {
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (_attached) unawaited(reconcileNow());
    });
  }

  void _onDeleted(String logEntryId) {
    if (!_attached) return;
    unawaited(store.removeDerived(logEntryId));
  }

  /// One reconcile pass over the outbox's current entries.
  /// Single-flight; a call during a pass schedules one more pass.
  Future<void> reconcileNow() {
    final running = _running;
    if (running != null) {
      _rerun = true;
      return running;
    }
    late final Future<void> f;
    f = _loop().whenComplete(() {
      if (identical(_running, f)) _running = null;
    });
    _running = f;
    return f;
  }

  Future<void> _loop() async {
    do {
      _rerun = false;
      await reconcile(outbox.entries);
    } while (_rerun);
  }

  /// Reconciles [entries] against the derived drinks (exposed for
  /// tests). Feature off → nothing is derived (D12).
  Future<void> reconcile(Iterable<QuickLogEntry> entries) async {
    if (!store.featureEnabled) return;
    for (final e in entries) {
      final fp = logEntryFingerprint(e);
      if (store.derivedFingerprint(e.id) == fp) continue;
      if (store.dismissedFingerprint(e.id) == fp) continue;
      final result = deriveDrink(e, store.servings);
      await store.replaceDerived(
        logEntryId: e.id,
        fingerprint: fp,
        loggedAt: DateTime.fromMillisecondsSinceEpoch(e.timestamp),
        result: result,
      );
    }
  }
}
