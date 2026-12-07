/// Water / Liquid Intake — the log mirror (Dec 5, 2026).
///
/// Founder direction: "when you log water intake it logs it in our
/// normal logs as well." Every drink logged on the Water screen or
/// through the Daily Summary quick adds (entries with no source log
/// entry) gets ONE mirrored log entry in the normal log stream;
/// derived drinks are never mirrored — their source log entry is
/// already their log presence.
///
/// Contract: build-water-log-mirror ACCEPTANCE.md.
///
/// - Identity follows the intake precedent: a reserved chip tag
///   ([waterMirrorTag]) plus a structured payload in `manualText`
///   ([WaterMirrorPayload]: the water entry's id and the full drink
///   snapshot). The payload is data, never display copy.
/// - The water derivation checks mirror identity BEFORE the prose
///   parser, so a mirrored entry can never derive a second drink —
///   the water entry itself is the one count, even if the water
///   entry is deleted first.
/// - This service is a store-diff reconcile (the WaterSync /
///   WaterDerivation shape): it listens to the WaterStore, the
///   outbox, and the outbox deletion listeners, so the shipped
///   creation / edit / delete call sites need no changes.
/// - Deletes are symmetric — one record, two views. A water-side
///   delete deletes the mirror through History's own classification
///   (cancel a queued upsert; server DELETE when server-known),
///   with failed server deletes retried from the store's persisted
///   pending list. A log-side delete deletes the water entry (the
///   total drops with the log entry — never a silent orphan), and
///   History's Undo restores the log entry, from whose payload
///   this service recreates the water entry exactly — but only for
///   log ids this service itself unlinked via that log-side
///   delete, so a repeat copy can never resurrect a drink.
library;

import 'dart:async';
import 'dart:convert';

import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_strings.dart';

/// Ship marker for the log mirror. It rides a runtime object on
/// the shipped path ([WaterMirrorDecision], the WaterFeatureGate
/// pattern): an instance getter + toString() interpolation + a
/// stored static — never a bare const reference, which AOT
/// const-folds away (the `labs_feature_v1` zero-hit lesson).
const String waterLogMirrorMarker = 'water_log_mirror_v1';

/// The outcome of one mirror-activity read. Created on every
/// reconcile pass, so [marker] is runtime code.
///
/// Founder amendment (Dec 6, 2026): [trackingOn] is the goal
/// rule — tracking is on exactly when a goal is in effect
/// (see [WaterStore.featureEnabled]); there is no toggle.
class WaterMirrorDecision {
  final bool trackingOn;

  const WaterMirrorDecision({required this.trackingOn});

  String get marker => waterLogMirrorMarker;

  bool get on => marker.isNotEmpty && trackingOn;

  @override
  String toString() =>
      'WaterMirrorDecision($marker trackingOn=$trackingOn on=$on)';
}

/// Records the latest [WaterMirrorDecision] so the marker path
/// stays reachable from shipped code.
abstract final class WaterMirrorGate {
  static WaterMirrorDecision? lastDecision;
}

/// The reserved chip tag on every mirrored log entry (Juno 1
/// FINAL — the ruled string lives in [WaterStrings.mirrorTag]).
const String waterMirrorTag = WaterStrings.mirrorTag;

/// Parses an entry's chips in either stored form (JSON list, or
/// the Quick Log screen's comma-joined string). Tolerant, never
/// throws.
List<String> waterMirrorChipsOf(String chips) {
  final raw = chips.trim();
  if (raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return [
        for (final c in decoded)
          if ('$c'.trim().isNotEmpty) '$c'.trim(),
      ];
    }
  } catch (_) {
    // Fall through to the comma-joined shape.
  }
  var body = raw;
  if (body.startsWith('[') && body.endsWith(']')) {
    body = body.substring(1, body.length - 1);
  }
  return [
    for (final part in body.split(','))
      if (part.trim().replaceAll('"', '').trim().isNotEmpty)
        part.trim().replaceAll('"', '').trim(),
  ];
}

/// True when [entry] carries the reserved mirror tag. This alone
/// routes the UI guards (body-only display, chip preservation);
/// the derivation's stronger identity check is [isWaterMirrorEntry].
bool hasWaterMirrorTag(QuickLogEntry entry) =>
    waterMirrorChipsOf(entry.chips).contains(waterMirrorTag);

/// The mirror identity: reserved tag AND a parseable payload.
/// The derivation never derives from such an entry, and this
/// service manages it.
bool isWaterMirrorEntry(QuickLogEntry entry) =>
    hasWaterMirrorTag(entry) &&
    WaterMirrorPayload.tryParse(entry.manualText) != null;

/// The structured payload carried in a mirrored entry's
/// `manualText`: `{v:1, wid, ml, type, src, route, ts, day}` —
/// the water entry's identity plus the full drink snapshot, so a
/// log-side Undo can recreate the drink exactly. Strict parse
/// (the intake discipline): a present-but-invalid field corrupts
/// the payload; nothing is coerced.
class WaterMirrorPayload {
  final String waterEntryId;
  final int amountMl;
  final DrinkType drinkType;
  final AmountSource amountSource;
  final RouteSource route;
  final int timestampMs;
  final String tabsDay;

  const WaterMirrorPayload({
    required this.waterEntryId,
    required this.amountMl,
    required this.drinkType,
    required this.amountSource,
    required this.route,
    required this.timestampMs,
    required this.tabsDay,
  });

  factory WaterMirrorPayload.of(WaterEntry e) => WaterMirrorPayload(
    waterEntryId: e.id,
    amountMl: e.amountMl,
    drinkType: e.drinkType,
    amountSource: e.amountSource,
    route: e.sourceRoute,
    timestampMs: e.timestampMs,
    tabsDay: e.tabsDay,
  );

  Map<String, dynamic> toJson() => {
    'v': 1,
    'wid': waterEntryId,
    'ml': amountMl,
    'type': drinkType.name,
    'src': amountSource.name,
    'route': route.name,
    'ts': timestampMs,
    'day': tabsDay,
  };

  String encode() => jsonEncode(toJson());

  static WaterMirrorPayload? tryParse(String manualText) {
    final raw = manualText.trim();
    if (raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['v'] != 1) return null;
      final wid = decoded['wid'];
      if (wid is! String || wid.isEmpty) return null;
      final ml = decoded['ml'];
      if (ml is! int || ml <= 0 || ml > kMaxDrinkMl) return null;
      final ts = decoded['ts'];
      if (ts is! int || ts <= 0) return null;
      final day = decoded['day'];
      if (day is! String || day.length != 10) return null;
      final type = DrinkType.values.asNameMap()[decoded['type']];
      final src = AmountSource.values.asNameMap()[decoded['src']];
      final route = RouteSource.values.asNameMap()[decoded['route']];
      if (type == null || src == null || route == null) return null;
      if (route == RouteSource.logParse) return null;
      return WaterMirrorPayload(
        waterEntryId: wid,
        amountMl: ml,
        drinkType: type,
        amountSource: src,
        route: route,
        timestampMs: ts,
        tabsDay: day,
      );
    } catch (_) {
      return null;
    }
  }

  /// The water entry this payload recreates, linked to the log
  /// entry it rode in on.
  WaterEntry toWaterEntry({
    required String logEntryId,
    required String fingerprint,
    required int updatedAt,
  }) => WaterEntry(
    id: waterEntryId,
    timestampMs: timestampMs,
    tabsDay: tabsDay,
    amountMl: amountMl,
    amountSource: amountSource,
    drinkType: drinkType,
    sourceRoute: route,
    mirrorLogEntryId: logEntryId,
    mirrorFingerprint: fingerprint,
    updatedAt: updatedAt,
  );
}

/// The mirrored entry's body — Juno's five ruled shapes and no
/// others (JUNO-STRING-PASS.md, standing condition). Amounts render
/// only through [formatVolume] in the user's display unit.
String waterMirrorBody(
  WaterEntry e, {
  required WaterServings servings,
  required WaterUnit unit,
}) {
  if (e.drinkType == DrinkType.ivFluids) {
    return WaterStrings.mirrorIvFluids(formatVolume(e.amountMl, unit));
  }
  if (e.drinkType == DrinkType.water) {
    if (e.amountSource == AmountSource.assumed) {
      return WaterStrings.mirrorAssumedWater;
    }
    if (e.amountSource == AmountSource.serving) {
      final word = switch (e.amountMl) {
        _ when e.amountMl == servings.sipMl => 'sip',
        _ when e.amountMl == servings.glassMl => 'glass',
        _ when e.amountMl == servings.bottleMl => 'bottle',
        _ => null,
      };
      if (word != null) return WaterStrings.mirrorServedWater(word);
    }
    return WaterStrings.mirrorDrank(
      formatVolume(e.amountMl, unit),
      WaterStrings.mirrorDrinkNoun(DrinkType.water),
    );
  }
  return WaterStrings.mirrorDrank(
    formatVolume(e.amountMl, unit),
    WaterStrings.mirrorDrinkNoun(e.drinkType),
  );
}

/// Builds the exact log entry a mirror writes for drink [water].
QuickLogEntry buildWaterMirrorEntry({
  required WaterEntry water,
  required String logId,
  required String categoryId,
  required WaterServings servings,
  required WaterUnit unit,
}) {
  return QuickLogEntry(
    id: logId,
    categoryId: categoryId,
    body: waterMirrorBody(water, servings: servings, unit: unit),
    chips: jsonEncode([
      waterMirrorTag,
      WaterStrings.drinkType(water.drinkType),
    ]),
    manualText: WaterMirrorPayload.of(water).encode(),
    timestamp: water.timestampMs,
  );
}

/// Stable fingerprint of a log entry's content (the derivation's
/// FNV-1a recipe, kept local so this file has no import cycle):
/// the mirror compares it against the fingerprint it last staged.
String waterMirrorContentFingerprint(QuickLogEntry e) {
  final s =
      '${e.categoryId}${e.timestamp}${e.chips}'
      '${e.body}${e.manualText}';
  var h = 0xcbf29ce484222325;
  for (final unit in s.codeUnits) {
    h ^= unit;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toUnsigned(64).toRadixString(16);
}

// ── Ports (production wiring lives in main.dart) ────────────────

typedef WaterMirrorAllocateId = Future<String> Function();
typedef WaterMirrorStage =
    Future<bool> Function(QuickLogEntry entry, {required bool serverKnown});
typedef WaterMirrorCancel =
    Future<LogEntryOutboxRecord?> Function(String id);
typedef WaterMirrorRestore =
    Future<bool> Function(LogEntryOutboxRecord record);
typedef WaterMirrorDeleteRemote = Future<bool> Function(String id);
typedef WaterMirrorResolveCategory = Future<String?> Function();

class WaterLogMirror {
  final WaterStore store;
  final LogEntryOutbox outbox;
  final WaterMirrorAllocateId allocateId;
  final WaterMirrorStage stage;
  final WaterMirrorCancel cancel;
  final WaterMirrorRestore restore;
  final WaterMirrorDeleteRemote deleteRemote;
  final WaterMirrorResolveCategory resolveCategoryId;

  WaterLogMirror({
    required this.store,
    required this.outbox,
    required this.allocateId,
    required this.stage,
    required this.cancel,
    required this.restore,
    required this.deleteRemote,
    required this.resolveCategoryId,
  });

  bool _attached = false;
  bool _scheduled = false;
  Future<void>? _running;
  bool _rerun = false;

  /// water entry id → log entry id, for every mirror this service
  /// knows. Seeded from the store at attach and refreshed each
  /// pass; a water entry that vanishes takes its link from here,
  /// which is how its mirror gets deleted.
  final Map<String, String> _links = {};

  /// Water entries deleted BECAUSE their log entry was deleted:
  /// the pass must not answer by deleting the log entry again.
  final Set<String> _logInitiatedDeletes = {};

  /// Log ids whose linked drink THIS service deleted in response
  /// to a log-side delete, this session. The recreate step adopts
  /// ONLY these ids: a staged mirror carrying a payload is not by
  /// itself proof of an Undo — a History "repeat last entry" copy
  /// carries the same tag + payload under a new log id, and
  /// adopting it would resurrect a drink the user deleted on the
  /// Water screen (Vera F1). History's Undo is a same-session
  /// affordance, so session scope is exact.
  final Set<String> _logDeletedMirrorIds = {};

  /// Log ids whose delete was already attempted in the current
  /// pass — the pending-retry step never re-attempts one in the
  /// same pass (a failing server must not spin the pass loop).
  final Set<String> _attemptedThisPass = {};

  /// True while a mirror delete attempt is running. Every notify
  /// the attempt causes (the cancel, the failure restore, the
  /// pending persists, the deletion-listener side effects) is a
  /// self-notify: passes scheduled ONLY by self-notifies skip the
  /// pending-retry step, so a failed delete is retried on the
  /// next externally-triggered pass (the next drink, the next log
  /// change, an explicit [reconcileNow], the next attach), never
  /// in a loop of its own notifies.
  bool _inMirrorWrite = false;
  bool _nextPassSelfOnly = true;

  String? _categoryId;

  /// The tracking state, read through the marker-carrying
  /// runtime decision (mirrors [WaterStore.featureEnabled] —
  /// the goal rule, founder amendment Dec 6, 2026).
  bool get _featureOn {
    final decision = WaterMirrorDecision(trackingOn: store.featureEnabled);
    WaterMirrorGate.lastDecision = decision;
    return decision.on;
  }

  void attach() {
    if (_attached) return;
    _attached = true;
    for (final e in store.allEntries) {
      final logId = e.mirrorLogEntryId;
      if (logId != null) _links[e.id] = logId;
    }
    store.addListener(_schedule);
    outbox.addListener(_schedule);
    LogEntryOutbox.deletionListeners.add(_onLogDeleted);
    _schedule(); // on start: pending-delete retries + first mirrors
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    store.removeListener(_schedule);
    outbox.removeListener(_schedule);
    LogEntryOutbox.deletionListeners.remove(_onLogDeleted);
  }

  void _schedule() {
    _nextPassSelfOnly = _nextPassSelfOnly && _inMirrorWrite;
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (_attached) unawaited(_runScheduled());
    });
  }

  Future<void> _runScheduled() {
    final selfOnly = _nextPassSelfOnly;
    _nextPassSelfOnly = true;
    return _startLoop(selfOnly: selfOnly);
  }

  /// A log entry was deleted through one of the funnels. A mirror's
  /// drink goes with it (one record, two views); any other entry
  /// is ignored. Successful deletes also clear the retry list.
  void _onLogDeleted(String logEntryId) {
    if (!_attached) return;
    unawaited(store.removePendingMirrorDelete(logEntryId));
    final entry = store.entryByMirrorLogId(logEntryId);
    if (entry == null) return;
    _logInitiatedDeletes.add(entry.id);
    _logDeletedMirrorIds.add(logEntryId);
    unawaited(store.deleteEntry(entry.id));
  }

  /// One reconcile pass. Single-flight; a call during a pass
  /// schedules one more pass. An explicit call is an external
  /// trigger: pending deletes retry on it.
  Future<void> reconcileNow() {
    _nextPassSelfOnly = false;
    return _startLoop(selfOnly: false);
  }

  Future<void> _startLoop({required bool selfOnly}) {
    final running = _running;
    if (running != null) {
      _rerun = true;
      if (!selfOnly) _rerunExternal = true;
      return running;
    }
    late final Future<void> f;
    f = _loop(selfOnly).whenComplete(() {
      if (identical(_running, f)) _running = null;
    });
    _running = f;
    return f;
  }

  bool _rerunExternal = false;

  Future<void> _loop(bool selfOnly) async {
    var self = selfOnly;
    do {
      _rerun = false;
      _rerunExternal = false;
      await _pass(selfOnly: self);
      self = !_rerunExternal;
    } while (_rerun);
  }

  Future<void> _pass({required bool selfOnly}) async {
    if (!store.isWarmed) return;
    _attemptedThisPass.clear();
    // Owner guard (the derivation B2 pattern): a pass that starts
    // under one account never writes under another.
    final ownerAtStart = store.ownerEmail;
    bool ownerOk() => store.ownerEmail == ownerAtStart;

    // 1. Water-side deletions: a mirrored drink that vanished
    //    takes its log entry with it — unless the deletion came
    //    FROM the log side (flagged in _onLogDeleted).
    final currentLinks = <String, String>{
      for (final e in store.allEntries)
        if (e.mirrorLogEntryId != null) e.id: e.mirrorLogEntryId!,
    };
    for (final wid in _links.keys.toList()) {
      if (currentLinks.containsKey(wid)) continue;
      if (store.entryById(wid) != null) continue;
      final logId = _links.remove(wid);
      if (_logInitiatedDeletes.remove(wid)) continue;
      if (logId == null) continue;
      if (!ownerOk()) return;
      await _deleteLogEntry(logId);
    }
    _links
      ..removeWhere((wid, _) => store.entryById(wid) == null)
      ..addAll(currentLinks);

    // 2. Recreations: a staged mirror whose drink is gone comes
    //    back whole (History's Undo of a log-side delete restores
    //    the record, and the drink follows from the payload) —
    //    but ONLY for log ids this service itself unlinked via a
    //    log-side delete this session (Vera F1: a repeat copy
    //    carries the same payload and must never resurrect a
    //    drink). Mirrors under a live delete order (the pending
    //    list) are NOT recreated — their delete is still being
    //    executed.
    final pending = store.pendingMirrorDeletes.toSet();
    for (final e in outbox.entries) {
      if (!ownerOk()) return;
      if (!isWaterMirrorEntry(e)) continue;
      if (pending.contains(e.id)) continue;
      if (!_logDeletedMirrorIds.contains(e.id)) continue;
      final payload = WaterMirrorPayload.tryParse(e.manualText)!;
      if (store.entryById(payload.waterEntryId) != null) continue;
      if (store.entryByMirrorLogId(e.id) != null) continue;
      _logDeletedMirrorIds.remove(e.id);
      await store.restoreEntry(
        payload.toWaterEntry(
          logEntryId: e.id,
          fingerprint: waterMirrorContentFingerprint(e),
          updatedAt: store.now().millisecondsSinceEpoch,
        ),
      );
      _links[payload.waterEntryId] = e.id;
    }

    // 3. Pending mirror deletes retry until they land — unless
    //    the mirror is live again (a restore cycle completed:
    //    the link is back, so the delete order is spent).
    if (!selfOnly) {
      for (final logId in store.pendingMirrorDeletes) {
        if (!ownerOk()) return;
        if (_attemptedThisPass.contains(logId)) continue;
        if (store.entryByMirrorLogId(logId) != null) {
          await store.removePendingMirrorDelete(logId);
          continue;
        }
        await _deleteLogEntry(logId);
      }
    }

    // 4. Creates + edit propagation. Feature off (D12) creates
    //    nothing and propagates nothing; deletions above still
    //    run, so a removed total can never resurrect on re-enable.
    if (!_featureOn) return;
    final categoryId = await _resolveCategory();
    if (categoryId == null) return;
    for (final w in store.allEntries) {
      if (!ownerOk()) return;
      if (w.logEntryId != null) continue; // derived: never mirrored
      final logId = w.mirrorLogEntryId;
      if (logId == null) {
        final newLogId = await allocateId();
        // Vera F2: write-time owner rechecks (the derivation's
        // expectedOwner discipline) — an account switch during the
        // awaits must not land this account's mirror anywhere.
        if (!ownerOk()) return;
        final entry = buildWaterMirrorEntry(
          water: w,
          logId: newLogId,
          categoryId: categoryId,
          servings: store.servings,
          unit: store.displayUnit,
        );
        if (await stage(entry, serverKnown: false)) {
          if (!ownerOk()) return;
          await store.setMirrorLink(
            w.id,
            logEntryId: newLogId,
            fingerprint: waterMirrorContentFingerprint(entry),
          );
          _links[w.id] = newLogId;
        }
      } else {
        final expected = buildWaterMirrorEntry(
          water: w,
          logId: logId,
          categoryId: categoryId,
          servings: store.servings,
          unit: store.displayUnit,
        );
        final fp = waterMirrorContentFingerprint(expected);
        if (fp == w.mirrorFingerprint) continue;
        if (await stage(expected, serverKnown: outbox.isServerKnown(logId))) {
          if (!ownerOk()) return;
          await store.setMirrorLink(
            w.id,
            logEntryId: logId,
            fingerprint: fp,
          );
        }
      }
    }
  }

  Future<String?> _resolveCategory() async {
    final cached = _categoryId;
    if (cached != null) return cached;
    final resolved = await resolveCategoryId();
    if (resolved != null) _categoryId = resolved;
    return resolved;
  }

  /// Deletes a mirrored log entry through History's classification:
  /// cancel a queued upsert first; a server-known row still owes
  /// the server DELETE. A failure lands the id on the store's
  /// persisted pending list for the next pass — and, exactly like
  /// History's own failed delete, a cancelled record is restored
  /// so the retry still knows the row was server-known (the
  /// recreate step skips pending ids, so the restore can never
  /// resurrect the drink).
  Future<void> _deleteLogEntry(String logId) async {
    _attemptedThisPass.add(logId);
    outbox.markDeleting(logId);
    // The whole attempt is a self-write: every notify it causes
    // (the cancel, the failure restore, the pending persists, the
    // deletion-listener side effects) schedules only self passes,
    // which never retry — a failed delete retries on the next
    // externally-triggered pass, never in a loop of its own
    // notifies (see _inMirrorWrite).
    _inMirrorWrite = true;
    try {
      await outbox.settleInFlightPush();
      final record = outbox.recordFor(logId);
      LogEntryOutboxRecord? cancelled;
      if (record != null) {
        cancelled = await cancel(logId);
        if (cancelled == null) {
          await store.addPendingMirrorDelete(logId);
          return;
        }
        if (!record.serverKnown) {
          await store.removePendingMirrorDelete(logId);
          return;
        }
      } else if (!outbox.isServerKnown(logId)) {
        // Not staged and never confirmed: nothing exists to delete.
        await store.removePendingMirrorDelete(logId);
        return;
      }
      final ok = await deleteRemote(logId);
      if (ok) {
        await store.removePendingMirrorDelete(logId);
      } else {
        if (cancelled != null) await restore(cancelled);
        await store.addPendingMirrorDelete(logId);
      }
    } finally {
      _inMirrorWrite = false;
      outbox.unmarkDeleting(logId);
    }
  }
}
