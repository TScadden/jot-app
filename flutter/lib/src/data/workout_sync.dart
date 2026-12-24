/// Workout sync from Health Connect (Nov 27, 2026) — turns HC
/// exercise sessions into ordinary Tabs log entries (DESIGN
/// §1.3/§3/§4, DECISIONS decisions 1–10).
///
/// Pipeline per run: badges-mirrored tri-state permission gate →
/// 400-day rich read → per session, oldest first: skip when any
/// link exists → link (don't create) on a manual-overlap match →
/// otherwise create the entry through the SAME outbox
/// allocate/stage/flush path as a manual save, then record the
/// link. Sync is CREATE-ONLY with ONE amendment (ROUND 4,
/// DIAGNOSIS-ROUND4 §F2): the link-exists branch attempts an
/// enrichment REPAIR — a linked, synced-origin entry whose
/// current manualText is a shape sync itself wrote when
/// enrichment was missing (the metrics-free line, or '' after
/// a body edit; the native aggregate() seam shipped nulls for
/// 64 of the founder's 65 windows) is staged in place with the
/// metrics line the session yields now. Nothing else about a
/// linked entry is ever modified, and a deleted synced entry
/// stays deleted (the store's tombstone is consulted before
/// every creation — there is no server tombstone, DESIGN §1.2).
///
/// Fail-closed throughout: any gate failure, read failure, or
/// pull failure means zero creations and zero stamps — the run
/// simply didn't happen and the next capture retries. INSIDE the
/// per-session loop the unit of failure is the SESSION (ROUND 3,
/// FM-1/FM-2): one poison session is skipped and counted, never
/// allowed to abort the run — it holds no link, so the next run
/// retries it. Every exit path (except the owner-unverified
/// early return, which must not write) records a
/// [WorkoutSyncRunRecord] — stage reached, gate verdict, counts,
/// abort code — so a silent abort is diagnosable on-device.
/// Triggered fire-and-forget from the capture tail
/// ([HealthHistorySync] beside DailyBiometricsSync); single-
/// flight like [DailyBiometricsSync.syncAfterCapture].
///
/// STREAK BOUNDARY (JUNO-GATE §3, SIGNED): a synced workout does
/// NOT complete a day and does NOT move the streak — Daily
/// Summary completion governs, and log-entry counts are not an
/// input to it (DESIGN §6). No copy in this feature may imply
/// otherwise.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/workout_merge.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart';

/// The optional, badges-scoped exercise permission (Juno
/// B-ruling, Nov 20, 2026): declared in the manifest, granted by
/// the user in Health Connect settings, NEVER in
/// [HealthConnectService.requiredPermissions]. The Runs screen can
/// request it explicitly without changing the core onboarding grant set.
const String kReadExercisePermission =
    'android.permission.health.READ_EXERCISE';

/// The plain chips form every synced entry writes (DESIGN §2.2 /
/// §1.5 R1): the existing Workout chip plus the synced marker.
const String kSyncedWorkoutChips = '$kWorkoutChip, $kSyncedWorkoutChip';

/// Grace on both sides of the manual-overlap window (DESIGN §4):
/// a manual Workout entry whose timestamp lies inside
/// `[startMs − 10min, endMs + 10min]` is the same workout.
const int kWorkoutOverlapGraceMs = 10 * 60 * 1000;

/// The metrics line a synced entry carries in `manualText`
/// (DECISIONS decision 6, JUNO-STRINGS.md §1.3 — formats ruled):
/// parts joined by ' · ' in the fixed order TITLE, CALORIES,
/// HEART RATE; absent parts omitted entirely; '' when nothing is
/// present. Calories: active wins as a bare `{n} kcal`; a
/// total-only figure is labelled `Total {n} kcal (incl. rest)` —
/// never a bare "burned" claim on a total (NATIVE.md §3). A 0
/// from any aggregate is missing data (the parse in
/// [WorkoutSession.tryParse] already nulled it; the guards here
/// keep directly-constructed sessions honest too).
String workoutMetricsLine(
  WorkoutSession session, {
  String? distanceText,
  String? paceText,
}) {
  final parts = <String>[];
  final title = session.title?.trim() ?? '';
  if (title.isNotEmpty) parts.add(title);
  // Runs tool (Nov 29, 2026): additive distance/pace parts for
  // imported-run entries (Juno §B fixed order: title, distance,
  // pace, calories, HR). HC sessions never pass them, so the
  // line for every existing synced entry is byte-identical.
  final distance = distanceText?.trim() ?? '';
  if (distance.isNotEmpty) parts.add(distance);
  final pace = paceText?.trim() ?? '';
  if (pace.isNotEmpty) parts.add(pace);
  final kcalActive = session.kcalActive;
  final kcalTotal = session.kcalTotal;
  if (kcalActive != null && kcalActive > 0) {
    parts.add('$kcalActive kcal');
  } else if (kcalTotal != null && kcalTotal > 0) {
    parts.add('Total $kcalTotal kcal (incl. rest)');
  }
  final hrAvg = session.hrAvg;
  final hrMax = session.hrMax;
  if (hrAvg != null && hrAvg > 0) parts.add('avg HR $hrAvg');
  if (hrMax != null && hrMax > 0) parts.add('max HR $hrMax');
  return parts.join(' · ');
}

/// [session] with every enrichment field nulled — the shape the
/// ROUND 4 repair guard compares against: [workoutMetricsLine]
/// of this copy is precisely the line sync itself wrote when
/// enrichment was missing ('' or the bare title).
WorkoutSession metricsFreeSession(WorkoutSession session) => WorkoutSession(
      startMs: session.startMs,
      endMs: session.endMs,
      exerciseType: session.exerciseType,
      title: session.title,
      notes: session.notes,
      hcId: session.hcId,
      clientRecordId: session.clientRecordId,
      clientRecordVersion: session.clientRecordVersion,
      dataOrigin: session.dataOrigin,
      lastModifiedMs: session.lastModifiedMs,
      recordingMethod: session.recordingMethod,
      startZoneOffsetSec: session.startZoneOffsetSec,
      endZoneOffsetSec: session.endZoneOffsetSec,
    );

/// Builds the log entry for one session (DESIGN §2.2 as amended
/// by DECISIONS decision 6): body is the type label + WALL-CLOCK
/// duration (decision 5 — never labelled "active"), timestamp is
/// the session start, metrics ride in `manualText` (History cards
/// never render it; the detail dialog shows it as a second
/// paragraph — exactly where HR/calories belong).
QuickLogEntry buildSyncedWorkoutEntry({
  required WorkoutSession session,
  required String id,
  required String categoryId,
}) {
  return QuickLogEntry(
    id: id,
    categoryId: categoryId,
    body: '${session.typeLabel} · ${session.durationMinutes} min',
    chips: kSyncedWorkoutChips,
    manualText: workoutMetricsLine(session),
    timestamp: session.startMs,
  );
}

enum WorkoutConnectionStatus { unavailable, unknown, permissionNeeded, connected }

typedef _WorkoutAccount = ({String owner, int generation});

class WorkoutSyncService {
  static final WorkoutSyncService instance = WorkoutSyncService._production();

  factory WorkoutSyncService._production() {
    final hc = HealthConnectService();
    final backend = TabsBackend();
    final outbox = LogEntryOutbox.instance;
    return WorkoutSyncService.withDeps(
      store: WorkoutSyncStore.instance,
      outbox: outbox,
      probe: hc.probeAvailability,
      available: hc.isAvailable,
      askWorkoutPermissions: hc.requestWorkoutPermissions,
      readRoute: hc.readExerciseRoute,
      captureAccount: backend.captureCoachActionSession,
      withWorkoutClaim: hc.withWorkoutRefreshClaim,
      incrementalReads: true,
      grantedPermissions: hc.getGrantedPermissions,
      readRich: hc.readExerciseSessionsRich,
      fetchEntries: backend.fetchLogEntryDtos,
      fetchCategories: backend.fetchLogCategoriesOrNull,
      allocateId: () async {
        final account = await backend.captureCoachActionSession();
        if (account == null) throw StateError('Workout account changed');
        return outbox.allocateEntryId(ownerEmail: account.owner);
      },
      stageEntry: (entry) async {
        final account = await backend.captureCoachActionSession();
        if (account == null) return false;
        var staged = false;
        final current = await PatternsCacheSession.runIfCurrent(account, () async {
          // Stage strictly to the starting owner, even after a sign-in race.
          staged = await outbox.stage(
            entry, serverKnown: false, ownerEmail: account.owner,
            requireOwnerMatch: true,
          );
        });
        return current && staged;
      },
      flushOutbox: () async {
        await outbox.flush(backend);
      },
      deleteEntry: (entry) async {
        final account = await backend.captureCoachActionSession();
        if (account == null) return false;
        outbox.markDeleting(entry.id);
        try {
          await outbox.settleInFlightPush();
          if (await backend.captureCoachActionSession() != account) return false;
          final record = outbox.recordFor(entry.id);
          if (record != null && !_sameEntry(record.entry, entry)) return false;
          LogEntryOutboxRecord? cancelled;
          if (record != null) {
            final current = await PatternsCacheSession.runIfCurrent(account, () async {
              cancelled = await outbox.cancel(entry.id, ownerEmail: account.owner);
            });
            if (!current || cancelled == null) return false;
            if (!record.serverKnown) return true;
          }
          if (await backend.captureCoachActionSession() != account) return false;
          var deleted = false;
          try {
            deleted = await TabsBackend.forSession(account.generation,
                () => backend.deleteLogEntry(entry.id));
          } catch (_) {}
          if (!deleted && cancelled != null) {
            await PatternsCacheSession.runIfCurrent(account, () async {
              await outbox.restore(cancelled!, ownerEmail: account.owner);
            });
          }
          return deleted;
        } finally {
          outbox.unmarkDeleting(entry.id);
        }
      },
      // Runs tool tombstone consult (SPEC decision 3): windows
      // of imported runs whose History entry was deleted. The
      // store is warmed at bootstrap beside this one; an
      // unwarmed store knows no windows and answers empty.
      runTombstoneWindows: () => RunStore.instance.isWarmed
          ? RunStore.instance.tombstonedWindows()
          : const [],
    );
  }

  /// Injectable for tests (the [DailyBiometricsSync.withDeps]
  /// pattern): every outside touch is a function; [store] and
  /// [outbox] are the real objects over whatever disk their own
  /// `debugSetStore` seams were given.
  WorkoutSyncService.withDeps({
    required this.store,
    required this.outbox,
    required this._probe,
    required this._grantedPermissions,
    required this._readRich,
    required this._fetchEntries,
    required this._fetchCategories,
    required this._allocateId,
    required this._stageEntry,
    required this._flushOutbox,
    Future<bool> Function(QuickLogEntry entry)? deleteEntry,
    this._available,
    this._askWorkoutPermissions,
    this._readRoute,
    this._captureAccount,
    this._withWorkoutClaim,
    List<({int startMs, int endMs})> Function()? runTombstoneWindows,
    int Function()? nowMs,
    this.incrementalReads = false,
  })  : _deleteEntry = deleteEntry ?? ((_) async => false),
        _runTombstoneWindows = runTombstoneWindows ?? (() => const []),
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Future<bool> Function()? _available;
  final Future<void> Function()? _askWorkoutPermissions;
  final Future<List<List<double>>?> Function(String recordId)? _readRoute;
  final Future<_WorkoutAccount?> Function()? _captureAccount;
  final Future<bool> Function(Future<bool> Function())? _withWorkoutClaim;

  final ValueNotifier<int> _changes = ValueNotifier(0);

  /// One notification per completed flight; listeners only reread cached rows.
  /// Separate Flutter engines share the secure blob, not this notifier.
  Listenable get changes => _changes;

  final WorkoutSyncStore store;
  final LogEntryOutbox outbox;
  final Future<HcAvailability> Function() _probe;
  final Future<Set<String>> Function() _grantedPermissions;
  final Future<HcReadOutcome<List<WorkoutSession>>> Function(int days)
      _readRich;
  final Future<List<QuickLogEntry>> Function() _fetchEntries;
  final Future<List<QuickLogCategory>?> Function() _fetchCategories;
  final Future<String> Function() _allocateId;
  final Future<bool> Function(QuickLogEntry entry) _stageEntry;
  final Future<void> Function() _flushOutbox;
  final Future<bool> Function(QuickLogEntry entry) _deleteEntry;

  /// Tombstoned imported-run windows (Runs tool, SPEC decision
  /// 3): a session whose window matches one was already imported
  /// as a run and its History entry deliberately deleted — sync
  /// must not resurrect it. Empty by default in tests.
  final List<({int startMs, int endMs})> Function() _runTombstoneWindows;
  final int Function() _nowMs;
  final bool incrementalReads;

  /// Full backfill is still performed initially, after a missing/failed
  /// checkpoint, or after a weekly interval. Ordinary refreshes overlap
  /// recent history even when the last successful refresh was yesterday.
  static const int readWindowDays = 400;
  static const int recentReadWindowDays = 21;

  int _readWindowFor(int nowMs, bool? historyAccess) {
    final changedAccess = store.lastRun?.historyAccess != historyAccess;
    final lastFull = changedAccess ? null : historyAccess == true
        ? store.lastFullBackfillMs
        : store.lastBroadAttemptMs;
    final lastSync = store.lastSyncMs;
    if (!incrementalReads || lastFull == null || lastSync == null ||
        nowMs < lastFull || nowMs < lastSync ||
        nowMs - lastFull >= const Duration(days: 7).inMilliseconds ||
        nowMs - lastSync >= const Duration(days: 14).inMilliseconds) {
      return readWindowDays;
    }
    return recentReadWindowDays;
  }

  Future<WorkoutConnectionStatus> connectionStatus() async {
    try {
      final available = _available;
      if (available != null) {
        if (!await available().timeout(const Duration(seconds: 8))) {
          return WorkoutConnectionStatus.unavailable;
        }
      } else {
        final snapshot = await _probe().timeout(const Duration(seconds: 8));
        if (!snapshot.serviceAvailable) return WorkoutConnectionStatus.unavailable;
        if (!snapshot.grantKnown) return WorkoutConnectionStatus.unknown;
      }
      final granted = await _grantedPermissions().timeout(
        const Duration(seconds: 8),
      );
      return granted.contains(kReadExercisePermission)
          ? WorkoutConnectionStatus.connected
          : WorkoutConnectionStatus.permissionNeeded;
    } catch (_) {
      return WorkoutConnectionStatus.unknown;
    }
  }

  Future<WorkoutConnectionStatus> requestWorkoutPermissions() async {
    try {
      await _askWorkoutPermissions?.call();
    } catch (_) {
      // The live read, not the permission-launcher receipt, is authoritative.
    }
    return connectionStatus();
  }

  Future<bool> refreshRuns() => syncAfterCapture();

  /// Resolve only a still-live link for the same owner and auth epoch.
  /// The caller must invoke from a deliberate tap on this run's detail.
  Future<List<List<double>>?> readRunRoute(WorkoutSessionSummary summary) async {
    final captureAccount = _captureAccount;
    final readRoute = _readRoute;
    if (captureAccount == null || readRoute == null) return null;
    try {
      final account = await captureAccount();
      if (account == null || store.ownerEmail != account.owner) return null;
      final key = store.keyForEntry(summary.entryId);
      if (key == null || !identical(store.summaryForKey(key), summary)) {
        return null;
      }
      final link = store.linkForKey(key);
      final id = link?.hcId;
      if (link == null || link.isTombstoned || id == null || id.isEmpty) {
        return null;
      }
      final points = await readRoute(id);
      return await captureAccount() == account &&
              store.ownerEmail == account.owner &&
              identical(store.linkForKey(key), link)
          ? points
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool>? _inFlight;

  /// One sync run. Concurrent calls join the in-flight run.
  /// Returns true when the run completed (gate passed, read
  /// succeeded, loop reached its end — including zero sessions
  /// and runs where individual sessions were skipped); false
  /// when it aborted fail-closed before the loop. Never throws.
  Future<bool> syncAfterCapture() {
    final existing = _inFlight;
    if (existing != null) return existing;
    late final Future<bool> future;
    future = _startRun().whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
      _changes.value++;
    });
    _inFlight = future;
    return future;
  }

  Future<bool> _startRun() async {
    final capture = _captureAccount;
    if (capture == null) return _run(null);
    try {
      final account = await capture();
      if (account == null) return false;
      Future<bool> runBound() => TabsBackend.forSession(
        account.generation, () async {
          // A claim can wait behind a different Flutter engine. Never
          // warm or mutate caches for an account that left while waiting.
          if (await capture() != account) return false;
          return _run(account);
        },
      );
      final claim = _withWorkoutClaim;
      return claim == null ? await runBound() : await claim(runBound);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _run(_WorkoutAccount? account) async {
    Future<bool> isCurrent() async =>
        account == null ||
        (store.ownerEmail == account.owner && await _captureAccount?.call() == account);


    // ── Run-record state (ROUND 3) ─────────────────────────────
    // Tracked as the run advances; EVERY exit path below records
    // it via [finish] — except the owner-unverified early return,
    // which records nothing (a persist there would re-stamp an
    // unowned blob). Counts and codes only.
    final startedAtMs = _nowMs();
    var stage = 'warm';
    var grantVerdict = 'notChecked';
    int? sessionsRead;
    var entriesCreated = 0;
    var entriesAdopted = 0;
    var entriesRepaired = 0;
    var entriesMerged = 0;
    var sessionsSkipped = 0;
    var readPartial = false;
    bool? historyAccess;
    var recentFallback = false;
    String? abortCode;

    Future<bool> finish(bool result) async {
      // Recording must never throw into the run (the store's
      // persist already never throws; this is belt and braces).
      try {
        if (!await isCurrent()) return false;
        await store.recordRun(WorkoutSyncRunRecord(
          startedAtMs: startedAtMs,
          finishedAtMs: _nowMs(),
          stage: stage,
          grantVerdict: grantVerdict,
          sessionsRead: sessionsRead,
          entriesCreated: entriesCreated,
          entriesAdopted: entriesAdopted,
          entriesRepaired: entriesRepaired,
          entriesMerged: entriesMerged,
          sessionsSkipped: sessionsSkipped,
          readPartial: readPartial,
          historyAccess: historyAccess,
          recentFallback: recentFallback,
          abortCode: abortCode,
        ));
      } catch (_) {}
      return result;
    }

    try {
      // The store must be loaded before any decision reads it;
      // the warm is owner-bound wherever main.dart / the
      // background runner already performed it — this unbound
      // warm only loads the blob as-is.
      if (account == null || !store.isWarmed) {
        await store.warmFromDisk(currentEmail: account?.owner);
      }
      if (!await isCurrent()) return false;
      if (account != null && !await store.reloadBoundSnapshot(account.owner)) {
        return false;
      }
      // Owner-unverified state is read-only (H1-04): never write
      // links derived from data we cannot prove is this
      // account's — and never write the run record either.
      if (store.warmLoadedUnownedData) return false;

      // ── Probe ────────────────────────────────────────────────
      stage = 'probe';
      final available = _available;
      if (available != null) {
        if (!await available().timeout(const Duration(seconds: 8))) {
          return await finish(false);
        }
      } else {
        final probe = await _probe();
        if (!probe.serviceAvailable) return await finish(false);
        if (!probe.grantKnown) {
          grantVerdict = 'unknown';
          return await finish(false);
        }
      }

      // ── Gate (badges pattern verbatim, DESIGN §3.2) ──────────
      stage = 'gate';
      bool? exerciseGranted;
      try {
        final grants = await _grantedPermissions().timeout(const Duration(seconds: 8));
        exerciseGranted = grants.contains(kReadExercisePermission);
        historyAccess = grants.contains('android.permission.health.READ_HEALTH_DATA_HISTORY');
      } catch (_) {
        exerciseGranted = null;
      }
      // true → read. false → VERIFIED denial: create nothing.
      // null → unknown: no read, no "blocked" claim, retry next
      // capture (§9 rule 1 — unknown is not denied).
      if (exerciseGranted == null) {
        grantVerdict = 'unknown';
        return await finish(false);
      }
      if (exerciseGranted != true) {
        grantVerdict = 'denied';
        return await finish(false);
      }
      grantVerdict = 'granted';

      // ── Rich read ────────────────────────────────────────────
      stage = 'read';
      final windowDays = _readWindowFor(_nowMs(), historyAccess);
      HcReadOutcome<List<WorkoutSession>> outcome;
      try {
        outcome = await _readRich(windowDays);
        // Some Health Connect providers return an error rather than trimming
        // unauthorized history. Try an independent bounded recent read;
        // never use rows from the failed query or stamp a full checkpoint.
        if (incrementalReads && outcome.failed && historyAccess == false &&
            windowDays > recentReadWindowDays) {
          if (!await isCurrent()) return false;
          outcome = await _readRich(recentReadWindowDays);
          recentFallback = !outcome.failed;
        }
      } catch (e) {
        // The read contract is total after ROUND 3 Build 3, but
        // any throw that still escapes becomes a failed read
        // here — never a silent whole-run abort.
        abortCode = e.runtimeType.toString();
        return await finish(false);
      }
      if (outcome.failed) {
        // Abort; stamp nothing (FM-5: fail-closed by design —
        // the record names the stage + the bridge errorCode).
        abortCode = outcome.errorCode ?? 'READ_FAILED';
        return await finish(false);
      }
      final sessions = outcome.value.toList()
        ..sort((a, b) => a.startMs.compareTo(b.startMs));
      sessionsRead = sessions.length;
      readPartial = outcome.partial;

      // ── Pull + categories ────────────────────────────────────
      // A failed pull aborts before creation (DESIGN §5): no
      // categories = no honest filing, and the merge candidates
      // would be fiction. Next capture retries.
      stage = 'pull';
      if (!await isCurrent()) return false;
      final categories = await _fetchCategories();
      if (categories == null) {
        abortCode = 'CATEGORIES_UNAVAILABLE';
        return await finish(false);
      }
      final pulled = await _fetchEntries();
      if (!await isCurrent()) return false;
      // Honor deletions and links committed during the device/backend reads.
      if (account != null && !await store.reloadBoundSnapshot(account.owner)) {
        return false;
      }
      final merged = outbox.merge(pulled);
      final byId = {for (final entry in merged) entry.id: entry};
      // Filter once per pull so matching never scans unrelated notes for
      // each HC session.
      final pushUpEntries = merged.where(isPushUpSessionEntry).toList();
      final categoryId = workoutCategoryId(categories);
      // GAP-18: no serverMaxId high-water is computed — entry ids
      // are random v4 UUIDs from the outbox allocator, so creation
      // needs no snapshot of the pulled ids.

      // ── Per session, oldest first (DESIGN §4) ────────────────
      // PER-SESSION ISOLATION (ROUND 3, FM-1/FM-2): each
      // session's processing runs in its own try/catch. A throw
      // (e.g. the outbox's by-design StateError from
      // allocateEntryId before its disk load settles) skips ONLY
      // that session — counted, first skip's code kept — and the
      // run continues. No link is written for a skipped session,
      // so the next run retries it.
      stage = 'loop';
      var createdAny = false;
      var repairedAny = false;
      for (var sessionIndex = 0; sessionIndex < sessions.length; sessionIndex++) {
        if (sessionIndex > 0 && sessionIndex % 32 == 0) {
          await Future<void>.delayed(Duration.zero);
          if (!await isCurrent()) return false;
        }
        final session = sessions[sessionIndex];
        final key = session.dedupKey;
        try {
          // 1. Any link state → never create. This alone makes
          //    re-syncs, 400-day windows, and re-installs
          //    idempotent, and makes deletes permanent. NOT a
          //    failure skip — the normal idempotent path; never
          //    counted as skipped.
          //
          //    ROUND 4 repair amendment (DIAGNOSIS-ROUND4 §F2):
          //    before continuing, a LINKED, SYNCED-origin link
          //    gets one repair attempt — eligible only when the
          //    linked entry is present in the merged pull, the
          //    session NOW yields a metrics line, and the
          //    entry's current manualText is one of the shapes
          //    sync itself wrote when the aggregate seam
          //    shipped nulls: the metrics-free line for the
          //    same session ('' or the bare title), or '' under
          //    a user BODY edit (editedEntryText clears
          //    manualText — the metrics line is provenance data
          //    for the workout, and restoring it under an
          //    edited body is the intended repair). Any other
          //    current value means a human hand touched the
          //    text — leave it alone. Adopted/manual-origin
          //    links are the user's own records — never
          //    repaired; tombstoned links carry no entryId and
          //    are skipped by construction (a deleted workout
          //    can never be staged, updated, or resurrected); a
          //    linked entry absent from the pull is never
          //    created. A repair stages through the SAME stage
          //    dep as creation (stage() only ever upgrades
          //    serverKnown) and counts as a repair, not a
          //    creation; a repair throw lands in this session's
          //    catch below as a counted skip, link unchanged.
          final existingLink = store.linkForKey(key);
          if (existingLink != null) {
            if (existingLink.state == WorkoutLinkState.linked &&
                existingLink.origin == WorkoutLinkOrigin.synced &&
                existingLink.entryId != null) {
              final linkedEntry = byId[existingLink.entryId];
              final pushUp = _pushUpMatch(session, pushUpEntries);
              if (linkedEntry != null && pushUp != null &&
                  _isUneditedSyncedWorkout(linkedEntry, session, categoryId)) {
                if (!await isCurrent()) return false;
                final deleted = await _deleteEntry(linkedEntry);
                if (!await isCurrent()) return false;
                if (!deleted) {
                  sessionsSkipped++;
                  abortCode ??= 'PUSH_UP_MERGE_DELETE_FAILED';
                  continue;
                }
                final linked = await store.replaceSyncedWithPushUp(session,
                    oldEntryId: linkedEntry.id, newEntryId: pushUp.id);
                if (!await isCurrent()) return false;
                if (linked) {
                  entriesAdopted++;
                  entriesMerged++;
                }
                continue;
              }
              if (linkedEntry != null) {
                final targetLine = workoutMetricsLine(session);
                final metricsFreeLine =
                    workoutMetricsLine(metricsFreeSession(session));
                if (targetLine != metricsFreeLine &&
                    (linkedEntry.manualText == metricsFreeLine ||
                        linkedEntry.manualText.isEmpty) &&
                    targetLine != linkedEntry.manualText) {
                  final staged = await _stageEntry(
                    linkedEntry.copyWith(manualText: targetLine),
                  );
                  if (!await isCurrent()) return false;
                  if (!staged) {
                    sessionsSkipped++;
                    abortCode ??= 'STAGE_FAILED';
                  } else {
                    entriesRepaired++;
                    repairedAny = true;
                  }
                }
              }
            }
            continue;
          }

          // 1b. Runs-tool tombstone consult (SPEC decision 3):
          //    this session was imported as a run file and its
          //    History entry was deleted (the run's link is
          //    tombstoned in RunStore). Never resurrect it —
          //    skip creation exactly like a tombstoned link
          //    above: not a failure, never counted as skipped.
          if (_matchesRunTombstone(session)) continue;

          // A source-typed Push-Up session wins before the generic
          // timestamp-only workout match. Compatible strict window
          // overlap only; split HC sessions may share one adopted log.
          final pushUp = _pushUpMatch(session, pushUpEntries);
          if (pushUp != null) {
            if (!await isCurrent()) return false;
            final linked = await store.recordNewSession(session,
              entryId: pushUp.id, state: WorkoutLinkState.adopted,
              origin: WorkoutLinkOrigin.manual, allowAdoptedSibling: true);
            if (!await isCurrent()) return false;
            if (linked) entriesAdopted++;
            continue;
          }

          // 2. Manual-overlap match → link, don't create.
          final match = _overlapMatch(session, merged);
          if (match != null) {
            if (!await isCurrent()) return false;
            final origin = isSyncedWorkoutEntry(match)
                ? WorkoutLinkOrigin.synced
                : WorkoutLinkOrigin.manual;
            final linked = await store.recordNewSession(session, entryId: match.id,
                state: WorkoutLinkState.adopted, origin: origin);
            if (!await isCurrent()) return false;
            if (linked) entriesAdopted++;
            continue;
          }

          // 3. Create through the manual path (DESIGN §1.3):
          //    allocate → stage durably → link → one flush per
          //    run. Stage-then-link is deliberate: if the link
          //    write fails, the next run's overlap rule adopts
          //    the unlinked entry instead of duplicating it.
          final id = await _allocateId();
          final entry = buildSyncedWorkoutEntry(
            session: session,
            id: id,
            categoryId: categoryId,
          );
          if (!await isCurrent()) return false;
          final staged = await _stageEntry(entry);
          if (!await isCurrent()) return false;
          if (!staged) {
            // FM-6: a quiet false is retry-correct (no link
            // written) but is now a counted skip with a reason.
            sessionsSkipped++;
            abortCode ??= 'STAGE_FAILED';
            continue;
          }
          final linked = await store.recordNewSession(session, entryId: id,
              state: WorkoutLinkState.linked, origin: WorkoutLinkOrigin.synced);
          if (!await isCurrent()) return false;
          if (linked) entriesCreated++;
          createdAny = true;
        } catch (e) {
          sessionsSkipped++;
          abortCode ??= e.runtimeType.toString();
          continue;
        }
      }
      if (!await isCurrent()) return false;
      await store.refreshSessionSummaries(sessions);
      if (!await isCurrent()) return false;
      if (createdAny || repairedAny) {
        // Exactly like a manual save (Quick Log's
        // _applyLocalEntry): fire-and-forget; failures stay
        // queued as failed and retry on the next trigger.
        unawaited(_flushOutbox());
      }
      // The loop reaching its end = the run completed: stamp the
      // sync (DESIGN §3.3 — lastSyncMs is informational only) and
      // report success EVEN when some sessions were skipped; the
      // record carries the counts + the first skip's code, and
      // skipped sessions retry next capture (they hold no link).
      // A successful read — even a genuinely empty one — stamps;
      // a partial enrichment stamps too: the read happened; its
      // missing fields stay missing.
      stage = 'done';
      await store.markSynced(_nowMs(),
        completedFullBackfill: windowDays == readWindowDays && historyAccess == true &&
            !recentFallback && !readPartial && sessionsSkipped == 0,
        attemptedBroadRead: windowDays == readWindowDays && historyAccess == false &&
            (recentFallback || (!readPartial && sessionsSkipped == 0)),
      );
      return await finish(true);
    } catch (e) {
      // Sync must never break a capture. Fail-closed: whatever
      // was staged/linked before the failure is durable and
      // consistent (stage-then-link), and the next run resumes.
      // The record names the stage reached + the exception type.
      abortCode ??= e.runtimeType.toString();
      return await finish(false);
    }
  }

  /// True when [session] genuinely corresponds to a tombstoned
  /// imported run: BOTH window edges within the ±10-minute
  /// grace of the tombstoned run's window (the fingerprint
  /// tier's start+elapsed evidence). Mere overlap is NOT enough
  /// — a distinct neighboring session that ends shortly before
  /// the run starts, or starts shortly after it ends, must sync
  /// normally (Vera condition 3: the earlier overlap match
  /// permanently and invisibly suppressed such sessions). A
  /// throwing consult answers false (fail-open toward the
  /// normal sync path — the consult is a suppression, never a
  /// creation gate).
  bool _matchesRunTombstone(WorkoutSession session) {
    final List<({int startMs, int endMs})> windows;
    try {
      windows = _runTombstoneWindows();
    } catch (_) {
      return false;
    }
    for (final w in windows) {
      if ((session.startMs - w.startMs).abs() > kWorkoutOverlapGraceMs) {
        continue;
      }
      if ((session.endMs - w.endMs).abs() > kWorkoutOverlapGraceMs) {
        continue;
      }
      return true;
    }
    return false;
  }

  QuickLogEntry? _pushUpMatch(WorkoutSession session, List<QuickLogEntry> entries) {
    if (!pushUpMergeTypeCompatible(session.exerciseType) || session.endMs <= session.startMs) return null;
    QuickLogEntry? best;
    var bestDistance = 1 << 62;
    var bestFree = false;
    for (final entry in entries) {
      final window = pushUpEntryWindow(entry);
      if (window == null || window.endMs <= window.startMs ||
          !pushUpWindowsOverlap(window.startMs, window.endMs, session.startMs, session.endMs)) {
        continue;
      }
      final link = store.linkForEntry(entry.id);
      final free = link == null;
      if (!free && (link.state != WorkoutLinkState.adopted ||
          link.origin != WorkoutLinkOrigin.manual)) {
        continue;
      }
      final distance = (session.startMs - entry.timestamp).abs();
      if (best == null || (free && !bestFree) ||
          (free == bestFree && distance < bestDistance)) {
        best = entry;
        bestFree = free;
        bestDistance = distance;
      }
    }
    return best;
  }

  static bool _sameEntry(QuickLogEntry a, QuickLogEntry b) =>
      a.id == b.id && a.categoryId == b.categoryId && a.body == b.body &&
      a.chips == b.chips && a.manualText == b.manualText && a.timestamp == b.timestamp;

  bool _isUneditedSyncedWorkout(QuickLogEntry entry, WorkoutSession session, String categoryId) {
    final expected = buildSyncedWorkoutEntry(session: session, id: entry.id,
        categoryId: categoryId);
    return entry.categoryId == categoryId && entry.timestamp == expected.timestamp && entry.body == expected.body &&
        entry.chips == expected.chips &&
        (entry.manualText == expected.manualText ||
         entry.manualText == workoutMetricsLine(metricsFreeSession(session)));
  }

  /// The §4 overlap candidate for [session] among [merged]
  /// entries, or null: an entry that (a) is a workout (the
  /// Workout chip, or the synced marker for the self-healing
  /// sub-case), (b) is not already linked to another session,
  /// and (c) whose point timestamp lies inside the session
  /// window expanded by the grace on both sides. Synced-marked
  /// unlinked candidates (a prior run staged one, then died
  /// before the link write) win over manual ones; within a class
  /// the nearest timestamp to the session start wins.
  QuickLogEntry? _overlapMatch(
    WorkoutSession session,
    List<QuickLogEntry> merged,
  ) {
    final windowStart = session.startMs - kWorkoutOverlapGraceMs;
    final windowEnd = session.endMs + kWorkoutOverlapGraceMs;
    QuickLogEntry? bestManual;
    QuickLogEntry? bestSynced;
    var bestManualDist = 1 << 62;
    var bestSyncedDist = 1 << 62;
    // merge() is timestamp-descending. Enter the eligible range by binary
    // search, then preserve the existing order/tie and live-link rules.
    var low = 0;
    var high = merged.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (merged[mid].timestamp > windowEnd) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    for (var i = low; i < merged.length; i++) {
      final entry = merged[i];
      if (entry.timestamp < windowStart) break;
      if (store.linkForEntry(entry.id) != null) continue;
      final dist = (entry.timestamp - session.startMs).abs();
      if (isSyncedWorkoutEntry(entry)) {
        if (dist < bestSyncedDist) {
          bestSynced = entry;
          bestSyncedDist = dist;
        }
      } else if (isWorkoutEntry(entry)) {
        if (dist < bestManualDist) {
          bestManual = entry;
          bestManualDist = dist;
        }
      }
    }
    return bestSynced ?? bestManual;
  }
}

