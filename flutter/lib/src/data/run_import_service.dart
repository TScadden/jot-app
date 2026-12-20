/// Runs tool (Nov 29, 2026) — the import pipeline (SPEC.md;
/// Juno JUNO-PRIVACY.md §B): parse result → dedupe tiers →
/// store record → History entry through the SAME outbox
/// allocate→stage→link→flush path as a manual save / workout
/// sync.
///
/// Dedupe, in check order:
/// 1. Same file again (fileSha256 in RunStore) → duplicate.
/// 2. Same run, different file/format (fingerprint) → duplicate.
/// 3. Same run already in History (HC sync or manual) → the
///    import adopts only an unambiguous start, running type,
///    and matching duration, not a nearby unrelated workout.
///
/// Entry construction is Juno §B exactly: body
/// `"<typeLabel> · <durationMinutes> min"` (wall-clock), chips
/// exactly `Workout, Run Import`, metrics line in the fixed
/// order with absent/zero parts omitted, category via the
/// shared [workoutCategoryId] chain. An imported-run entry does
/// NOT complete a day and does NOT move the streak — this
/// service never touches day completion; it only stages one
/// ordinary log entry (the signed synced-workout boundary).
///
/// Delete: deleting in Runs removes the record AND its linked
/// entry; Undo restores BOTH (Juno §D5). Deleting the entry in
/// History tombstones the link in RunStore instead (see
/// RunStore.tombstoneForEntry + the History hook).
library;

import 'dart:async';

import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart';

/// The plain chips form every imported-run entry writes.
const String kImportedRunChips = '$kWorkoutChip, $kImportedRunChip';

/// The metrics line for an imported run (Juno §B): the shared
/// [workoutMetricsLine] builder extended with distance/pace
/// parts — fixed order title, distance, pace, calories,
/// `avg HR n`, `max HR n`; absent/zero parts omitted. Calories
/// are file-only and ride the total-only label discipline
/// (`Total {n} kcal (incl. rest)`), never estimated.
String runMetricsLine(ParsedRun run) {
  final session = WorkoutSession(
    startMs: run.startMs,
    endMs: run.endMs,
    exerciseType: 56, // label unused; the line reads fields only
    title: run.title,
    kcalTotal: run.calories,
    hrAvg: run.avgHrBpm,
    hrMax: run.maxHrBpm,
  );
  final pace = run.paceSecPerMile;
  return workoutMetricsLine(
    session,
    distanceText: run.distanceMeters > 0
        ? formatRunDistance(run.distanceMeters)
        : null,
    paceText: pace != null ? formatRunPace(pace) : null,
  );
}

/// Builds the History entry for one parsed run (Juno §B),
/// mirroring [buildSyncedWorkoutEntry].
QuickLogEntry buildImportedRunEntry({
  required ParsedRun run,
  required String id,
  required String categoryId,
}) {
  return QuickLogEntry(
    id: id,
    categoryId: categoryId,
    body: '${run.typeLabel} · ${run.durationMinutes} min',
    chips: kImportedRunChips,
    manualText: runMetricsLine(run),
    timestamp: run.startMs,
  );
}

sealed class RunImportOutcome {
  const RunImportOutcome();
}

/// The run is stored and its History entry was created.
class RunImportCreated extends RunImportOutcome {
  final RunRecord record;
  const RunImportCreated(this.record);
}

/// The run is stored; an existing History entry was adopted
/// (dedupe tier 3) — no entry was created.
class RunImportAdopted extends RunImportOutcome {
  final RunRecord record;
  const RunImportAdopted(this.record);
}

/// Tier 1 or 2 fired: nothing was stored or created (Juno §D2).
class RunImportDuplicate extends RunImportOutcome {
  final RunRecord existing;
  const RunImportDuplicate(this.existing);
}

/// The import could not be completed honestly (store write or
/// entry stage failed). [code] is a fixed code, safe to log.
class RunImportFailure extends RunImportOutcome {
  final String code;

  /// Always null since the Vera-condition fix round: an import
  /// that fails after the record was stored (allocate, stage,
  /// or the link persist) rolls the record back, so a failure
  /// outcome never carries a stored-but-unlinked record and a
  /// retry of the same file is a genuine fresh attempt. The
  /// field is kept for shape compatibility.
  final RunRecord? record;
  const RunImportFailure(this.code, {this.record});
}

/// Everything needed to undo a Runs-side delete: the record and
/// the linked entry's outbox/server state (Juno §D5 — Undo
/// restores BOTH).
class RunDeleteSnapshot {
  final RunRecord record;
  final String? ownerEmail;
  final int? ownerGeneration;
  final QuickLogEntry? entry;
  final LogEntryOutboxRecord? cancelledRecord;
  const RunDeleteSnapshot({
    required this.record,
    this.ownerEmail,
    this.ownerGeneration,
    required this.entry,
    required this.cancelledRecord,
  });
}

class RunImportService {
  static final RunImportService instance = RunImportService._production();

  factory RunImportService._production() {
    final backend = TabsBackend();
    final outbox = LogEntryOutbox.instance;
    return RunImportService.withDeps(
      store: RunStore.instance,
      outbox: outbox,
      fetchEntries: backend.fetchLogEntryDtos,
      fetchCategories: backend.fetchLogCategoriesOrNull,
      allocateId: () => outbox.allocateEntryIdForBackend(backend: backend),
      stageEntry: (entry, {required bool serverKnown}) =>
          outbox.stageForBackend(entry,
              backend: backend, serverKnown: serverKnown),
      flushOutbox: () async {
        await outbox.flush(backend);
      },
      cancelPending: (id) => outbox.cancelForBackend(id, backend: backend),
      restorePending: (record) =>
          outbox.restoreForBackend(record, backend: backend),
      deleteOnServer: backend.deleteLogEntry,
      isEntryLinkedElsewhere: (entryId) =>
          WorkoutSyncStore.instance.linkForEntry(entryId) != null,
    );
  }

  RunImportService.withDeps({
    required this.store,
    required this.outbox,
    required this._fetchEntries,
    required this._fetchCategories,
    required this._allocateId,
    required this._stageEntry,
    required this._flushOutbox,
    required this._cancelPending,
    required this._restorePending,
    required this._deleteOnServer,
    bool Function(String entryId)? isEntryLinkedElsewhere,
    int Function()? nowMs,
  })  : _isEntryLinkedElsewhere = isEntryLinkedElsewhere ?? ((_) => false),
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final RunStore store;
  final LogEntryOutbox outbox;
  final Future<List<QuickLogEntry>> Function() _fetchEntries;
  final Future<List<QuickLogCategory>?> Function() _fetchCategories;
  final Future<String> Function() _allocateId;
  final Future<bool> Function(QuickLogEntry entry,
      {required bool serverKnown}) _stageEntry;
  final Future<void> Function() _flushOutbox;
  final Future<LogEntryOutboxRecord?> Function(String id) _cancelPending;
  final Future<bool> Function(LogEntryOutboxRecord record) _restorePending;
  final Future<bool> Function(String id) _deleteOnServer;
  final bool Function(String entryId) _isEntryLinkedElsewhere;
  final int Function() _nowMs;

  /// Dedupe tiers 1–2 only (the preview's duplicate check):
  /// the existing record when this file/run was already
  /// imported, else null.
  RunRecord? findDuplicate(ParsedRun run) =>
      store.findByFileSha(run.fileSha256) ??
      store.findByFingerprint(run.fingerprint);

  /// The full import, run AFTER the preview's confirm (the
  /// preview already checked tiers 1–2; they are re-checked
  /// here so a race can never double-store).
  Future<void> _importTail = Future.value();

  /// GPS retention is opt-in. No route is sent with the History entry.
  Future<RunImportOutcome> importParsed(ParsedRun run, {bool keepRoute = false}) {
    final expectedOwner = store.ownerEmail;
    final expectedGeneration = store.ownerGeneration;
    final task = _importTail.then((_) async {
      if (expectedOwner != store.ownerEmail ||
          expectedGeneration != store.ownerGeneration) {
        return const RunImportFailure('ACCOUNT_CHANGED');
      }
      return _importParsed(keepRoute ? run : run.withoutRoute());
    });
    _importTail = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  Future<RunImportOutcome> _importParsed(ParsedRun run) async {
    await store.warmFromDisk();
    final owner = store.ownerEmail;
    final generation = store.ownerGeneration;
    bool sameOwner() => owner == store.ownerEmail &&
        generation == store.ownerGeneration;
    if (run.routeSegments.isNotEmpty && !store.canAccessRoutes) {
      return const RunImportFailure('STORE_UNOWNED');
    }
    if (store.warmLoadedUnownedData) {
      return const RunImportFailure('STORE_UNOWNED');
    }
    final duplicate = findDuplicate(run);
    if (duplicate != null) return RunImportDuplicate(duplicate);

    // Run ids are a local-only namespace (records never sync):
    // a fresh UUID v4, like every other client-generated id.
    final runId = generateUuidV4();

    // Tier 3 — reverse-overlap adoption. A failed pull means no
    // honest adoption check; creation still proceeds (the entry
    // it creates is itself adoptable by a later HC sync).
    List<QuickLogEntry> merged = const [];
    try {
      final pulled = await _fetchEntries();
      merged = outbox.merge(pulled);
    } catch (_) {
      merged = const [];
    }
    final categories = await _fetchCategories()
        .catchError((_) => null);
    if (!sameOwner()) return const RunImportFailure('ACCOUNT_CHANGED');
    final match = _overlapMatch(run, merged);
    if (match != null) {
      final record = RunRecord.fromParsed(
        run,
        id: runId,
        importedAtMs: _nowMs(),
        entryId: match.id,
        entryLinkState: RunEntryLinkState.adopted,
      );
      if (!await store.addRun(record)) {
        return const RunImportFailure('STORE_WRITE_FAILED');
      }
      return sameOwner()
          ? RunImportAdopted(record)
          : const RunImportFailure('ACCOUNT_CHANGED');
    }

    if (categories == null) {
      return const RunImportFailure('CATEGORIES_UNAVAILABLE');
    }
    final categoryId = workoutCategoryId(categories);

    // SPEC order: store record → allocate → stage → link → flush.
    final unlinked = RunRecord.fromParsed(
      run,
      id: runId,
      importedAtMs: _nowMs(),
    );
    if (!await store.addRun(unlinked)) {
      return const RunImportFailure('STORE_WRITE_FAILED');
    }
    if (!sameOwner()) return const RunImportFailure('ACCOUNT_CHANGED');
    final String entryId;
    try {
      entryId = await _allocateId();
    } catch (_) {
      // Vera condition 1: roll the just-stored unlinked record
      // back, so the failure leaves nothing and a retry is a
      // genuine fresh attempt (the workout-sync retry-correctness
      // precedent: a failed stage leaves nothing behind).
      if (sameOwner()) await store.removeRun(unlinked.id);
      return const RunImportFailure('ALLOCATE_FAILED');
    }
    if (!sameOwner()) return const RunImportFailure('ACCOUNT_CHANGED');
    final entry = buildImportedRunEntry(
      run: run,
      id: entryId,
      categoryId: categoryId,
    );
    final bool staged;
    try {
      staged = await _stageEntry(entry, serverKnown: false);
    } catch (_) {
      if (sameOwner()) await store.removeRun(unlinked.id);
      return const RunImportFailure('STAGE_FAILED');
    }
    if (!staged) {
      if (sameOwner()) await store.removeRun(unlinked.id);
      return const RunImportFailure('STAGE_FAILED');
    }
    if (!sameOwner()) return const RunImportFailure('ACCOUNT_CHANGED');
    final linked = unlinked.copyWith(
      entryId: entryId,
      entryLinkState: RunEntryLinkState.linked,
    );
    // Vera condition 2: the link persist's bool is the outcome.
    // A failed persist must not produce a success claiming a
    // link the durable blob lacks — roll the record back like
    // the stage failures above and report the honest failure.
    // The staged entry stays in the outbox; a retry finds it
    // through tier-3 adoption and links to it then.
    if (!await store.restoreRun(linked)) {
      if (sameOwner()) await store.removeRun(unlinked.id);
      return const RunImportFailure('STORE_WRITE_FAILED');
    }
    if (!sameOwner()) return const RunImportFailure('ACCOUNT_CHANGED');
    unawaited(_flushOutbox());
    return RunImportCreated(linked);
  }

  /// Adopt conservatively: a single compatible candidate with a start no
  /// more than two minutes away and a matching reported duration. A broad
  /// overlap window can merge separate workouts (especially brick sessions).
  QuickLogEntry? _overlapMatch(ParsedRun run, List<QuickLogEntry> merged) {
    final sport = _sportKey(run.typeLabel);
    QuickLogEntry? match;
    for (final entry in merged) {
      if ((entry.timestamp - run.startMs).abs() > 120000 ||
          (!isWorkoutEntry(entry) && !isSyncedWorkoutEntry(entry)) ||
          store.recordForEntry(entry.id) != null ||
          (_isEntryLinkedElsewhere(entry.id) && !isSyncedWorkoutEntry(entry))) {
        continue;
      }
      final label = RegExp(r'^(.+?)\s*·\s*(\d+)\s*min$', caseSensitive: false)
          .firstMatch(entry.body.trim());
      if (label == null || _sportKey(label.group(1)!) != sport) continue;
      final minutes = int.tryParse(label.group(2)!);
      if (minutes == null || (minutes - run.durationMinutes).abs() > 2) {
        continue;
      }
      if (match != null) return null;
      match = entry;
    }
    return match;
  }

  String _sportKey(String text) {
    final normalized = text.trim().toLowerCase();
    if (normalized == 'run' ||
        normalized == 'running' ||
        normalized == 'treadmill' ||
        normalized == 'treadmill running' ||
        normalized == 'trail running') {
      return 'run';
    }
    if (normalized == 'walk' || normalized == 'walking') return 'walk';
    return normalized;
  }

  /// Deletes a run in Runs (Juno §D5 cascade): removes the
  /// record and its linked entry (pending outbox cancel, else
  /// server DELETE — the History flow's two paths). Returns the
  /// Undo snapshot, or null when the delete did not happen
  /// (record kept).
  Future<RunDeleteSnapshot?> deleteRun(String runId) async {
    await store.warmFromDisk();
    final record = store.runById(runId);
    if (record == null) return null;
    final owner = store.ownerEmail;
    final generation = store.ownerGeneration;
    bool sameOwner() => owner == store.ownerEmail &&
        generation == store.ownerGeneration;
    final entryId = record.entryId;
    QuickLogEntry? entry;
    LogEntryOutboxRecord? cancelled;
    // A file can enrich a connected workout without owning its History
    // entry. Removing the file's private details must not delete that workout.
    final ownsHistoryEntry = entryId != null && !_isEntryLinkedElsewhere(entryId);
    if (entryId != null && !record.isTombstoned && ownsHistoryEntry) {
      // Snapshot the entry for Undo before anything is removed.
      var fetchFailed = false;
      try {
        final pulled = await _fetchEntries();
        entry = outbox
            .merge(pulled)
            .where((e) => e.id == entryId)
            .firstOrNull;
      } catch (_) {
        entry = null;
        fetchFailed = true;
      }
      if (!sameOwner()) return null;
      entry ??= outbox.recordFor(entryId)?.entry;
      final pending = outbox.recordFor(entryId);
      // Vera condition 4: the entry is server-known (not pending
      // in the outbox) and no snapshot could be obtained because
      // the pull failed. Proceeding would let the server DELETE
      // succeed while Undo holds no entry to restore — Juno §D5
      // counts failure to restore either surface as a gate
      // failure. Abort before any destructive step, record kept
      // (the honest-abort shape). A pull that SUCCEEDED with the
      // entry absent is different: the merged view proves no
      // entry exists to strand, so the delete proceeds.
      if (fetchFailed && entry == null && pending == null) {
        return null;
      }
      if (pending != null) {
        cancelled = await _cancelPending(entryId);
        if (cancelled == null) return null; // delete did not happen
        if (pending.serverKnown) {
          // A server-known row still needs the server DELETE.
          if (!await _deleteOnServer(entryId)) {
            await _restorePending(cancelled);
            return null;
          }
        }
      } else {
        if (!await _deleteOnServer(entryId)) return null;
      }
    }
    if (!sameOwner()) return null;
    final removed = await store.removeRun(runId);
    if (removed == null) return null;
    return RunDeleteSnapshot(
      record: removed,
      ownerEmail: owner,
      ownerGeneration: generation,
      entry: entry,
      cancelledRecord: cancelled,
    );
  }

  /// Undoes a Runs-side delete (Juno §D5): restores BOTH the
  /// linked entry and the record. The entry is restored first
  /// (the History Undo discipline: a failed entry restore means
  /// the undo did not happen, and false is reported honestly).
  Future<bool> undoDelete(RunDeleteSnapshot snapshot) async {
    bool sameOwner() => snapshot.ownerEmail == store.ownerEmail &&
        snapshot.ownerGeneration == store.ownerGeneration;
    if (!sameOwner()) return false;
    final entry = snapshot.entry;
    final cancelled = snapshot.cancelledRecord;
    if (cancelled != null) {
      if (!await _restorePending(cancelled)) return false;
    } else if (entry != null) {
      final staged = await _stageEntry(entry, serverKnown: true);
      if (!staged) return false;
      unawaited(_flushOutbox());
    }
    if (!sameOwner()) return false;
    return store.restoreRun(snapshot.record);
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
