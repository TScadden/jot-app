/// Workout sync (Nov 27, 2026) — the session→entry link store
/// and delete tombstone for workouts synced from Health Connect
/// (DESIGN §1.4).
///
/// Why a dedicated store: the link must outlive the outbox
/// (records there are deleted on server confirmation), it is not
/// render cache (QuickLogCache is overwritten by loads), and it
/// is not per-day aggregates (HealthHistoryStore). One encrypted
/// JSON blob, owner-bound exactly like the sibling stores:
/// retained for the same account across logout, dropped when a
/// different account signs in (wired into the same main.dart
/// hooks as [LogEntryOutbox]).
///
/// The blob is keyed by the session's dedup key (DECISIONS
/// decision 3: `hc:<id>` → `hc:cr:<pkg>:<clientRecordId>` →
/// `hc:fp:<sha256>`). A LIVE link keeps its entryId/state/origin
/// plus the raw hcId (for re-keying). A TOMBSTONED link is
/// stripped to `{state: "tombstoned"}` ONLY (DECISIONS decision
/// 4, Juno privacy condition i): after deletion the store keeps
/// nothing but the session key itself + the tombstone flag.
library;

import 'dart:convert';

import 'package:tabs_lab/src/data/workout_deletion_barrier.dart';

import 'package:flutter/foundation.dart' show compute, visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart'
    show WorkoutDistanceStatus, WorkoutSession;

/// A link record's lifecycle state. All three states mean "never
/// create an entry for this session again."
enum WorkoutLinkState { linked, adopted, tombstoned }

/// Where the linked entry came from: created by workout sync, or
/// a manual entry the merge rule adopted.
enum WorkoutLinkOrigin { synced, manual }

/// One session→entry link. A tombstoned link carries ONLY its
/// [state] (the strip — see the library doc): [entryId], [hcId]
/// and [origin] are null.
class WorkoutLink {
  final WorkoutLinkState state;
  final String? entryId;
  final WorkoutLinkOrigin? origin;

  /// The raw HC record id, kept while the link is live so a
  /// session first seen under a weaker dedup tier can be
  /// re-keyed if a stronger identifier appears later. Dropped by
  /// the tombstone strip.
  final String? hcId;

  const WorkoutLink({
    required this.state,
    this.entryId,
    this.origin,
    this.hcId,
  });

  bool get isTombstoned => state == WorkoutLinkState.tombstoned;

  Map<String, dynamic> toJson() {
    // DECISIONS decision 4 — the strip is structural, not a
    // serialization choice: a tombstoned record has no other
    // fields to write.
    if (isTombstoned) return {'state': 'tombstoned'};
    return {
      'state': state.name,
      if (entryId != null) 'entryId': entryId,
      if (origin != null) 'origin': origin!.name,
      if (hcId != null && hcId!.isNotEmpty) 'hcId': hcId,
    };
  }

  static WorkoutLink? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final stateName = '${raw['state'] ?? ''}';
    final state = WorkoutLinkState.values
        .where((s) => s.name == stateName)
        .firstOrNull;
    if (state == null) return null;
    if (state == WorkoutLinkState.tombstoned) {
      // The strip governs reads too: even a legacy/foreign blob
      // row that kept fields under a tombstone surfaces stripped.
      return const WorkoutLink(state: WorkoutLinkState.tombstoned);
    }
    final entryIdRaw = raw['entryId'];
    final originName = '${raw['origin'] ?? ''}';
    final hcIdRaw = raw['hcId'];
    return WorkoutLink(
      state: state,
      // GAP-18: entry ids are Strings end to end. Blobs written
      // by pre-GAP-18 builds carry the legacy int form — adopt it
      // as its decimal string, the same dual-scheme rule as the
      // sync pull (idStringFromJson).
      entryId: entryIdRaw is num
          ? '${entryIdRaw.toInt()}'
          : (entryIdRaw is String && entryIdRaw.isNotEmpty
              ? entryIdRaw
              : null),
      origin: WorkoutLinkOrigin.values
          .where((o) => o.name == originName)
          .firstOrNull,
      hcId: hcIdRaw is String && hcIdRaw.isNotEmpty ? hcIdRaw : null,
    );
  }
}

/// Persisted session-level summary alongside a live [WorkoutLink]
/// (Runs Auto): preserves the synced session's exercise type,
/// window, enrichment metrics, and entry link metadata so features
/// can read session-level metrics without re-querying Health
/// Connect. Follows the same privacy and tombstone-strip posture as
/// [WorkoutLink]: tombstoned links never expose or persist a
/// summary.
class WorkoutSessionSummary {
  final int exerciseType;
  final int startMs;
  final int endMs;
  final String? title;
  final int? kcalActive;
  final int? kcalTotal;
  final int? hrAvg;
  final int? hrMax;
  final double? distanceMeters;
  final WorkoutDistanceStatus? distanceStatus;
  final double? elevationGainM;

  /// Elapsed pace (includes stops); Health Connect's session window is
  /// wall-clock and must not be labelled as moving pace.
  double? get paceSecPerMile {
    final distance = distanceMeters;
    if (distance == null || distance <= 0 || endMs <= startMs) return null;
    return (endMs - startMs) * 1.609344 / distance;
  }
  final String entryId;
  final WorkoutLinkOrigin origin;

  const WorkoutSessionSummary({
    required this.exerciseType,
    required this.startMs,
    required this.endMs,
    this.title,
    this.kcalActive,
    this.kcalTotal,
    this.hrAvg,
    this.hrMax,
    this.distanceMeters,
    this.distanceStatus,
    this.elevationGainM,
    required this.entryId,
    required this.origin,
  });

  static double? _metric(dynamic raw, {bool allowZero = false}) {
    if (raw is! num || !raw.isFinite ||
        raw < 0 || (!allowZero && raw == 0)) {
      return null;
    }
    return raw.toDouble();
  }

  static int? _positiveInt(int? value) =>
      value != null && value > 0 ? value : null;

  static int? _parsePositiveInt(dynamic raw) {
    if (raw is! num) return null;
    final value = raw.toInt();
    return value > 0 ? value : null;
  }

  static String? _cleanTitle(String? raw) {
    final trimmed = raw?.trim();
    return trimmed != null && trimmed.isNotEmpty ? trimmed : null;
  }

  /// Builds a summary from a [WorkoutSession], normalizing the
  /// title (trimmed, empty → null) and applying the biometric zero
  /// rule (enrichment values <= 0 → null, mirroring
  /// [WorkoutSession.tryParse]).
  factory WorkoutSessionSummary.fromSession(
    WorkoutSession session, {
    required String entryId,
    required WorkoutLinkOrigin origin,
  }) =>
      WorkoutSessionSummary(
        exerciseType: session.exerciseType,
        startMs: session.startMs,
        endMs: session.endMs,
        title: _cleanTitle(session.title),
        kcalActive: _positiveInt(session.kcalActive),
        kcalTotal: _positiveInt(session.kcalTotal),
        hrAvg: _positiveInt(session.hrAvg),
        hrMax: _positiveInt(session.hrMax),
        distanceMeters: _metric(session.distanceMeters),
        distanceStatus: _metric(session.distanceMeters) == null ? session.distanceStatus : null,
        elevationGainM: _metric(session.elevationGainM, allowZero: true),
        entryId: entryId,
        origin: origin,
      );

  /// Returns a copy keeping [exerciseType], [startMs], [endMs],
  /// [entryId], and [origin] from this summary while refreshing
  /// title and enrichment metrics from [session] under the same
  /// zero rule as [fromSession].
  WorkoutSessionSummary withSessionEnrichment(WorkoutSession session) =>
      WorkoutSessionSummary(
        exerciseType: exerciseType,
        startMs: startMs,
        endMs: endMs,
        title: _cleanTitle(session.title) ?? title,
        kcalActive: _positiveInt(session.kcalActive) ?? kcalActive,
        kcalTotal: _positiveInt(session.kcalTotal) ?? kcalTotal,
        hrAvg: _positiveInt(session.hrAvg) ?? hrAvg,
        hrMax: _positiveInt(session.hrMax) ?? hrMax,
        distanceMeters: _metric(session.distanceMeters) ?? distanceMeters,
        distanceStatus: _metric(session.distanceMeters) != null || distanceMeters != null
            ? null : session.distanceStatus ?? distanceStatus,
        elevationGainM:
            _metric(session.elevationGainM, allowZero: true) ?? elevationGainM,
        entryId: entryId,
        origin: origin,
      );

  Map<String, dynamic> toJson() => {
        'exerciseType': exerciseType,
        'startMs': startMs,
        'endMs': endMs,
        if (title != null) 'title': title,
        if (kcalActive != null) 'kcalActive': kcalActive,
        if (kcalTotal != null) 'kcalTotal': kcalTotal,
        if (hrAvg != null) 'hrAvg': hrAvg,
        if (hrMax != null) 'hrMax': hrMax,
        if (distanceMeters != null) 'distanceMeters': distanceMeters,
        'distanceStatus': ?distanceStatus?.name,
        if (elevationGainM != null) 'elevationGainM': elevationGainM,
        'entryId': entryId,
        'origin': origin.name,
      };

  /// Lenient parse: returns null unless [raw] is a Map with
  /// numeric exerciseType/startMs/endMs and a non-empty String (or
  /// legacy numeric) entryId.
  static WorkoutSessionSummary? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final exerciseTypeRaw = raw['exerciseType'];
    final startMsRaw = raw['startMs'];
    final endMsRaw = raw['endMs'];
    if (exerciseTypeRaw is! num || startMsRaw is! num || endMsRaw is! num) {
      return null;
    }
    final entryIdRaw = raw['entryId'];
    final entryId = entryIdRaw is num
        ? '${entryIdRaw.toInt()}'
        : (entryIdRaw is String && entryIdRaw.isNotEmpty ? entryIdRaw : null);
    if (entryId == null) return null;
    final originName = '${raw['origin'] ?? ''}';
    final origin = WorkoutLinkOrigin.values
            .where((o) => o.name == originName)
            .firstOrNull ??
        WorkoutLinkOrigin.synced;
    final titleRaw = raw['title'];
    return WorkoutSessionSummary(
      exerciseType: exerciseTypeRaw.toInt(),
      startMs: startMsRaw.toInt(),
      endMs: endMsRaw.toInt(),
      title: titleRaw is String && titleRaw.isNotEmpty ? titleRaw : null,
      kcalActive: _parsePositiveInt(raw['kcalActive']),
      kcalTotal: _parsePositiveInt(raw['kcalTotal']),
      hrAvg: _parsePositiveInt(raw['hrAvg']),
      hrMax: _parsePositiveInt(raw['hrMax']),
      distanceMeters: _metric(raw['distanceMeters']),
      distanceStatus: WorkoutDistanceStatus.parse(raw['distanceStatus']),
      elevationGainM: _metric(raw['elevationGainM'], allowZero: true),
      entryId: entryId,
      origin: origin,
    );
  }
}

/// Diagnostics for ONE sync run (ROUND 3, FM-1/FM-4/FM-5): the
/// stage the run reached, the gate verdict, and the counts —
/// written on every exit path of `WorkoutSyncService._run` so a
/// silent fail-closed abort is distinguishable from an empty
/// read on-device. COUNTS AND CODES ONLY: no health values, no
/// session content, no exception messages (an exception
/// contributes its runtimeType string only) — the same privacy
/// posture as the rest of this blob.
class WorkoutSyncRunRecord {
  final int startedAtMs;
  final int finishedAtMs;

  /// One of warm/probe/gate/read/pull/loop/done — the furthest
  /// stage the run reached.
  final String stage;

  /// One of granted/denied/unknown/notChecked.
  final String grantVerdict;

  /// Sessions the rich read returned; null when the run never
  /// got a successful read.
  final int? sessionsRead;
  final int entriesCreated;
  final int entriesAdopted;

  /// Entries whose metrics line a ROUND 4 repair pass restored
  /// in place (staged over the existing row, never a creation).
  /// Additive + lenient-parsed: records written before ROUND 4
  /// carry no such key and read back as 0.
  final int entriesRepaired;
  final int entriesMerged;
  final int sessionsSkipped;

  /// The read succeeded but enrichment was partial.
  final bool readPartial;
  final bool? historyAccess;
  final bool recentFallback;

  /// The abort/skip code: a bridge errorCode, a fixed service
  /// code (CATEGORIES_UNAVAILABLE / STAGE_FAILED / READ_FAILED),
  /// or an exception's runtimeType string. Null on a clean run.
  final String? abortCode;

  const WorkoutSyncRunRecord({
    required this.startedAtMs,
    required this.finishedAtMs,
    required this.stage,
    required this.grantVerdict,
    required this.sessionsRead,
    required this.entriesCreated,
    required this.entriesAdopted,
    this.entriesRepaired = 0,
    this.entriesMerged = 0,
    required this.sessionsSkipped,
    required this.readPartial,
    this.historyAccess,
    this.recentFallback = false,
    required this.abortCode,
  });

  Map<String, dynamic> toJson() => {
        'startedAtMs': startedAtMs,
        'finishedAtMs': finishedAtMs,
        'stage': stage,
        'grantVerdict': grantVerdict,
        if (sessionsRead != null) 'sessionsRead': sessionsRead,
        'entriesCreated': entriesCreated,
        'entriesAdopted': entriesAdopted,
        'entriesRepaired': entriesRepaired,
        if (entriesMerged > 0) 'entriesMerged': entriesMerged,
        'sessionsSkipped': sessionsSkipped,
        'readPartial': readPartial,
        'historyAccess': ?historyAccess,
        if (recentFallback) 'recentFallback': true,
        if (abortCode != null) 'abortCode': abortCode,
      };

  /// Lenient parse: a bad shape yields NO record (null), never a
  /// throw and never a half-record.
  static WorkoutSyncRunRecord? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final started = raw['startedAtMs'];
    final finished = raw['finishedAtMs'];
    final stage = raw['stage'];
    final verdict = raw['grantVerdict'];
    if (started is! num ||
        finished is! num ||
        stage is! String ||
        verdict is! String) {
      return null;
    }
    int count(String key) {
      final v = raw[key];
      return v is num ? v.toInt() : 0;
    }

    final sessionsReadRaw = raw['sessionsRead'];
    final abortRaw = raw['abortCode'];
    return WorkoutSyncRunRecord(
      startedAtMs: started.toInt(),
      finishedAtMs: finished.toInt(),
      stage: stage,
      grantVerdict: verdict,
      sessionsRead: sessionsReadRaw is num ? sessionsReadRaw.toInt() : null,
      entriesCreated: count('entriesCreated'),
      entriesAdopted: count('entriesAdopted'),
      entriesRepaired: count('entriesRepaired'),
      entriesMerged: count('entriesMerged'),
      sessionsSkipped: count('sessionsSkipped'),
      readPartial: raw['readPartial'] == true,
      historyAccess: raw['historyAccess'] is bool ? raw['historyAccess'] as bool : null,
      recentFallback: raw['recentFallback'] == true,
      abortCode: abortRaw is String && abortRaw.isNotEmpty ? abortRaw : null,
    );
  }
}

class WorkoutSyncStore {
  static const String storageKey = 'workout_sync_v1';

  static final WorkoutSyncStore instance = WorkoutSyncStore._internal();
  WorkoutSyncStore._internal();

  /// A fresh, non-singleton instance (the HealthHistoryStore
  /// .testInstance pattern): tests inject one so seeded links
  /// never leak across cases through the shared singleton.
  factory WorkoutSyncStore.testInstance() => WorkoutSyncStore._internal();

  final _deletion = WorkoutDeletionBarrier();

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write = (key, value) =>
      const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
  }

  @visibleForTesting
  void debugReset() => _resetMemory();

  void _resetMemory() {
    _ownerEpoch++;
    _mutationEpoch++;
    _failedWrite = false;
    _links.clear();
    _summaries.clear();
    _reverse.clear();
    _ownerEmail = null;
    _lastSyncMs = null;
    _lastFullBackfillMs = null;
    _lastBroadAttemptMs = null;
    _lastRun = null;
    _warmed = false;
    _warmLoadedUnownedData = false;
  }

  final Map<String, WorkoutLink> _links = {};
  int _mutationEpoch = 0;
  int get snapshotRevision => _mutationEpoch;
  int _ownerEpoch = 0;
  int _pendingWrites = 0;
  bool _failedWrite = false;

  /// Session summaries keyed by dedup key. Exposed and persisted
  /// only for keys whose link in [_links] is live (not tombstoned).
  final Map<String, WorkoutSessionSummary> _summaries = {};

  /// In-memory reverse index entryId → session key, rebuilt on
  /// load and maintained on every mutation. The History delete
  /// hook looks links up by entry.
  final Map<String, String> _reverse = {};

  String? _ownerEmail;
  String? get ownerEmail => _ownerEmail;

  int? _lastSyncMs;
  int? _lastFullBackfillMs;
  int? _lastBroadAttemptMs;
  int? get lastBroadAttemptMs => _lastBroadAttemptMs;
  int? get lastFullBackfillMs => _lastFullBackfillMs;
  Future<void>? _writeTail;

  /// Epoch ms of the last completed sync run (a successful rich
  /// read, including a genuinely-empty one). Never stamped on a
  /// failed read or a failed gate (DESIGN §3.3).
  int? get lastSyncMs => _lastSyncMs;

  WorkoutSyncRunRecord? _lastRun;

  /// The most recent sync run's diagnostics record (ROUND 3),
  /// or null when no run has recorded one yet.
  WorkoutSyncRunRecord? get lastRun => _lastRun;

  bool _warmed = false;
  bool get isWarmed => _warmed;

  bool _warmLoadedUnownedData = false;

  /// True when the disk warm adopted populated data with no
  /// verified owner (the H1-04 state): callers that cannot prove
  /// the owner must treat the store as read-only — a persist from
  /// this state would re-stamp `ownerEmail: null` over the blob
  /// and the next account-bound warm would drop it as foreign.
  bool get warmLoadedUnownedData =>
      _warmLoadedUnownedData &&
      _ownerEmail == null &&
      (_links.isNotEmpty || _summaries.isNotEmpty);

  /// All links, keyed by dedup key (unmodifiable).
  Map<String, WorkoutLink> get links => Map.unmodifiable(_links);

  WorkoutLink? linkForKey(String key) => _links[key];

  bool _hasLiveLink(String key) {
    final link = _links[key];
    return link != null && !link.isTombstoned;
  }

  /// Live-filtered session summaries, keyed by dedup key
  /// (unmodifiable). Entries whose link is missing or tombstoned
  /// are excluded.
  Map<String, WorkoutSessionSummary> get summaries => Map.unmodifiable({
        for (final e in _summaries.entries)
          if (_hasLiveLink(e.key)) e.key: e.value,
      });

  /// Live-filtered summary lookup for [key] (null when the link is
  /// missing or tombstoned).
  WorkoutSessionSummary? summaryForKey(String key) {
    if (!_hasLiveLink(key)) return null;
    return _summaries[key];
  }

  /// The link for an entry id (reverse lookup — the delete
  /// hook's entry point), or null when the entry is not linked.
  WorkoutLink? linkForEntry(String entryId) {
    final key = _reverse[entryId];
    return key == null ? null : _links[key];
  }

  /// Multiple Health Connect sessions may be split records of the
  /// same explicitly saved Push-Up workout. summaries are filtered
  /// against the current live link, not stale tombstoned data.
  List<WorkoutSessionSummary> summariesForEntry(String entryId) {
    if (!_warmed || warmLoadedUnownedData) return const [];
    return [
      for (final e in _summaries.entries)
        if (_links[e.key]?.isTombstoned == false &&
            _links[e.key]?.entryId == entryId)
          e.value,
    ];
  }

  /// The dedup key an entry id is linked under, or null.
  String? keyForEntry(String entryId) => _reverse[entryId];

  /// ROUND 4 (F1) display identity: true when [entryId] holds a
  /// LIVE link whose origin is synced — the entry was created by
  /// workout sync (a `linked` link, or an `adopted` link over a
  /// synced-marked entry). Tombstoned links and manual-origin
  /// links are NOT synced workouts for display. Synchronous and
  /// memory-only: an unwarmed store knows no links and answers
  /// false (History falls back to the entry's chips alone, the
  /// same isWarmed discipline as its delete hook).
  bool isSyncedWorkoutEntryId(String entryId) {
    if (!_warmed) return false;
    final link = linkForEntry(entryId);
    if (link == null || link.isTombstoned) return false;
    return link.origin == WorkoutLinkOrigin.synced;
  }

  /// Snapshot of every entry id that [isSyncedWorkoutEntryId]
  /// holds for (empty when unwarmed).
  Set<String> syncedWorkoutEntryIds() {
    if (!_warmed) return const {};
    return {
      for (final link in _links.values)
        if (!link.isTombstoned &&
            link.origin == WorkoutLinkOrigin.synced &&
            link.entryId != null)
          link.entryId!,
    };
  }

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  // ── Warm / owner binding (HealthHistoryStore contract) ───────

  /// Cold-start warm from the disk blob. Never throws — a missing
  /// or corrupt blob starts empty. When [currentEmail] is known,
  /// a blob owned by a different account (or by no recorded
  /// account while carrying links) is dropped, exactly as the
  /// sibling stores do it; an unowned blob warmed WITHOUT a known
  /// account is readable but flagged [warmLoadedUnownedData] —
  /// never adopted as ownerless-owned data.
  ///
  /// A storage READ failure is neither missing nor corrupt
  /// (H1-04 part B / C-01): the warm does not complete, the store
  /// stays unwarmed, and [persist] stays gated off, so a
  /// transient failure can never be mistaken for an empty blob
  /// and overwritten. The next warm retries the read.
  Future<void> warmFromDisk({String? currentEmail}) async {
    if (_deletion.blocked && !await _deletion.ready()) return;
    final generation = _mutationEpoch;
    final expected = _normalizeEmail(currentEmail);
    if (_warmed) {
      if (currentEmail != null) await clearIfOwnerMismatch(currentEmail);
      return;
    }
    String? raw;
    try {
      raw = await _read(storageKey);
    } catch (_) {
      return; // stay unwarmed; persist stays gated (see doc)
    }
    if (_deletion.blocked || generation != _mutationEpoch) return;
    if (raw == null || raw.isEmpty) {
      // No blob exists to adopt: bind to the known session
      // account (the R70 fix D reasoning — otherwise the first
      // persist would stamp ownerEmail: null and the next
      // account-bound warm would drop the populated blob).
      if (expected != null) _ownerEmail = expected;
      _warmed = true;
      return;
    }
    Map<String, dynamic>? map;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) map = decoded;
    } catch (_) {
      map = null;
    }
    if (map == null) {
      // Corrupt blob: provably unusable — same as missing.
      if (expected != null) _ownerEmail = expected;
      _warmed = true;
      return;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    final linksRaw = map['links'];
    final summariesRaw = map['summaries'];
    final hasData = (linksRaw is Map && linksRaw.isNotEmpty) ||
        (summariesRaw is Map && summariesRaw.isNotEmpty);
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || hasData)) {
      // Foreign-owned (or unowned-but-populated under a known
      // account): drop rather than leak one account's links
      // into another's session.
      _resetMemory();
      _warmed = true;
      _ownerEmail = expected;
      try {
        await _writeTail;
        await _delete(storageKey);
      } catch (_) {}
      return;
    }
    if (linksRaw is Map) {
      for (final entry in linksRaw.entries) {
        final link = WorkoutLink.fromJson(entry.value);
        if (link == null) continue;
        final key = entry.key.toString();
        _links[key] = link;
        final entryId = link.entryId;
        if (entryId != null) _reverse[entryId] = key;
      }
    }
    if (summariesRaw is Map) {
      for (final entry in summariesRaw.entries) {
        final summary = WorkoutSessionSummary.fromJson(entry.value);
        if (summary == null) continue;
        _summaries[entry.key.toString()] = summary;
      }
    }
    final ls = map['lastSyncMs'];
    if (ls is num) _lastSyncMs = ls.toInt();
    final full = map['lastFullBackfillMs'];
    _lastFullBackfillMs = full is int ? full : null;
    final broad = map['lastBroadAttemptMs'];
    _lastBroadAttemptMs = broad is int ? broad : null;
    _lastRun = WorkoutSyncRunRecord.fromJson(map['lastRun']);
    _ownerEmail = blobOwner;
    if (expected != null) _ownerEmail = expected;
    _warmLoadedUnownedData =
        (_links.isNotEmpty || _summaries.isNotEmpty) && _ownerEmail == null;
    _warmed = true;
  }

  /// Reload the latest same-owner blob after a different Flutter engine
  /// may have committed. No delete, no writes, and no stale adoption over
  /// a local mutation during the storage read.
  Future<bool> reloadBoundSnapshot(String owner) async {
    if (_ownerEmail != owner || !_warmed || _pendingWrites != 0 || _failedWrite) {
      return false;
    }
    final epoch = _mutationEpoch;
    try {
      final raw = await _read(storageKey);
      if (_ownerEmail != owner || epoch != _mutationEpoch ||
          _pendingWrites != 0) {
        return false;
      }
      if (raw == null || raw.isEmpty) return _links.isEmpty;
      final map = jsonDecode(raw);
      if (map is! Map || _normalizeEmail(map['ownerEmail']?.toString()) != owner) {
        return false;
      }
      final linked = <String, WorkoutLink>{};
      final reverse = <String, String>{};
      final rawLinks = map['links'];
      if (rawLinks is! Map) return false;
      for (final item in rawLinks.entries) {
        final key = item.key.toString();
        final link = WorkoutLink.fromJson(item.value);
        if (link == null) continue;
        linked[key] = link;
        final id = link.entryId;
        if (id != null) reverse[id] = key;
      }
      final summaries = <String, WorkoutSessionSummary>{};
      final rawSummaries = map['summaries'];
      if (rawSummaries is Map) {
        for (final item in rawSummaries.entries) {
          final key = item.key.toString();
          final link = linked[key];
          if (link == null || link.isTombstoned) continue;
          final summary = WorkoutSessionSummary.fromJson(item.value);
          if (summary != null && summary.entryId == link.entryId) {
            final prior = _summaries[key];
            summaries[key] = prior != null &&
                    jsonEncode(prior.toJson()) == jsonEncode(summary.toJson())
                ? prior
                : summary;
          }
        }
      }
      _links
        ..clear()
        ..addAll(linked);
      _reverse
        ..clear()
        ..addAll(reverse);
      _summaries
        ..clear()
        ..addAll(summaries);
      final lastSync = map['lastSyncMs'];
      _lastSyncMs = lastSync is int ? lastSync : null;
      final full = map['lastFullBackfillMs'];
      _lastFullBackfillMs = full is int ? full : null;
      final broad = map['lastBroadAttemptMs'];
      _lastBroadAttemptMs = broad is int ? broad : null;
      _lastRun = WorkoutSyncRunRecord.fromJson(map['lastRun']);
      _mutationEpoch++;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _ensureWarmed() async {
    if (!_warmed) await warmFromDisk();
  }

  /// Ownership enforcement — the sibling-store contract: a store
  /// owned by a different account (or carrying data with no
  /// recorded owner) is wiped as soon as a differing current
  /// account is known; a matching owner keeps everything; no
  /// known account → no drop. Never throws. Returns true when a
  /// populated foreign/unowned store was dropped.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    if (_deletion.blocked && !await _deletion.ready()) return false;
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    await _ensureWarmed();
    final hasData = _links.isNotEmpty || _summaries.isNotEmpty;
    if (_ownerEmail == expected) return false;
    if (_ownerEmail == null && !hasData) {
      _ownerEmail = expected;
      return false;
    }
    await clear();
    _ownerEmail = expected;
    return true;
  }

  /// Deletes only the departing account's locally retained workouts.
  Future<bool> eraseDeletedAccount(String email) {
    final owner = _normalizeEmail(email);
    if (owner == null) return Future.value(false);
    return _deletion.erase(
      owner: owner,
      currentOwner: _ownerEmail,
      resetMemory: _resetMemory,
      read: () => _read(storageKey),
      delete: () => _delete(storageKey),
      writeEmpty: () => _write(storageKey, ''),
    );
  }

  /// Wipes memory + disk (owner-mismatch drop). Never throws.
  Future<void> clear() async {
    if (_deletion.blocked && !await _deletion.ready()) return;
    _resetMemory();
    _warmed = true; // memory is authoritative-empty until next write
    try {
      await _writeTail;
      await _delete(storageKey);
    } catch (_) {}
  }

  /// Persists the current memory state. Never throws.
  ///
  /// Gated on a completed warm (H1-04 part B / C-01): after a
  /// transient storage read failure the in-memory image may be
  /// an incomplete picture of the disk blob, and writing it
  /// would erase links the failed read never loaded. [clear]
  /// re-arms writes explicitly over an authoritative-empty
  /// memory.
  Future<void> persist() async {
    if (!_warmed || _deletion.blocked) return;
    final generation = _ownerEpoch;
    _mutationEpoch++;
    _pendingWrites++;
    try {
      final snapshot = (
        ownerEmail: _ownerEmail, lastSyncMs: _lastSyncMs,
        lastFullBackfillMs: _lastFullBackfillMs, lastBroadAttemptMs: _lastBroadAttemptMs,
        lastRun: _lastRun,
        links: Map<String, WorkoutLink>.of(_links),
        summaries: Map<String, WorkoutSessionSummary>.of(_summaries),
      );
      final previous = _writeTail;
      Future<void> writeSnapshot() async {
        // Only chain genuinely pending work: completed futures can belong to
        // a previous scheduler/zone and need not retain its lifecycle.
        if (previous != null) await previous;
        if (generation != _ownerEpoch || _deletion.blocked) return;
        final encoded = snapshot.links.length + snapshot.summaries.length >= 64
            ? await compute(_encodeWorkoutSnapshot, snapshot)
            : _encodeWorkoutSnapshot(snapshot);
        if (generation != _ownerEpoch || _deletion.blocked) return;
        await _write(storageKey, encoded);
      }
      final pending = _deletion.trackWrite(writeSnapshot);
      late final Future<void> tail;
      tail = pending.then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
        if (identical(_writeTail, tail)) _writeTail = null;
      });
      _writeTail = tail;
      // Await the queue cleanup before returning, while preserving failures.
      try {
        await pending;
      } finally {
        await tail;
      }
      if (generation == _ownerEpoch) _failedWrite = false;
    } catch (_) {
      // Memory stays; a reload must not undo a failed-write tombstone.
      if (generation == _ownerEpoch) _failedWrite = true;
    } finally {
      _pendingWrites--;
    }
  }

  // ── Mutations ────────────────────────────────────────────────

  /// Records (or replaces) the link for [key] and persists.
  /// Writing a live link over a tombstone is possible only via
  /// [restoreLink]-style restores of a captured prior record —
  /// the sync service never calls this for a key that already
  /// has any link.
  Future<void> recordLink({
    required String key,
    required String entryId,
    required WorkoutLinkState state,
    required WorkoutLinkOrigin origin,
    String? hcId,
  }) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return;
    final prior = _links[key];
    if (prior?.entryId != null && prior!.entryId != entryId) {
      _reverse.remove(prior.entryId);
    }
    _links[key] = WorkoutLink(
      state: state,
      entryId: entryId,
      origin: origin,
      hcId: hcId,
    );
    _reverse[entryId] = key;
    await persist();
  }

  /// Records the durable outbox/adoption link and its summary in one blob
  /// write. A concurrent deletion or account switch always wins.
  Future<bool> recordNewSession(
    WorkoutSession session, {required String entryId,
      required WorkoutLinkState state, required WorkoutLinkOrigin origin,
      bool allowAdoptedSibling = false}
  ) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    final key = session.dedupKey;
    final sibling = linkForEntry(entryId);
    final canShare = allowAdoptedSibling &&
        state == WorkoutLinkState.adopted && origin == WorkoutLinkOrigin.manual &&
        sibling?.state == WorkoutLinkState.adopted &&
        sibling?.origin == WorkoutLinkOrigin.manual;
    if (_deletion.blocked || generation != _ownerEpoch ||
        _links.containsKey(key) || (_reverse.containsKey(entryId) && !canShare)) {
      return false;
    }
    _links[key] = WorkoutLink(state: state, entryId: entryId, origin: origin,
        hcId: session.hcId.isEmpty ? null : session.hcId);
    _reverse[entryId] = key;
    _summaries[key] = WorkoutSessionSummary.fromSession(
        session, entryId: entryId, origin: origin);
    await persist();
    return generation == _ownerEpoch && !_deletion.blocked;
  }

  /// Atomic link/summary update after a verified HC-created duplicate
  /// is deleted. An owner switch or a tombstoned link never revives.
  Future<bool> replaceSyncedWithPushUp(
    WorkoutSession session, {required String oldEntryId, required String newEntryId}
  ) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    final key = session.dedupKey;
    final current = _links[key];
    final sibling = linkForEntry(newEntryId);
    if (_deletion.blocked || generation != _ownerEpoch ||
        current?.entryId != oldEntryId ||
        current?.state != WorkoutLinkState.linked ||
        current?.origin != WorkoutLinkOrigin.synced ||
        (sibling != null && (sibling.state != WorkoutLinkState.adopted ||
            sibling.origin != WorkoutLinkOrigin.manual))) {
      return false;
    }
    _reverse.remove(oldEntryId);
    _links[key] = WorkoutLink(state: WorkoutLinkState.adopted,
        entryId: newEntryId, origin: WorkoutLinkOrigin.manual,
        hcId: session.hcId.isEmpty ? null : session.hcId);
    _reverse[newEntryId] = key;
    _summaries[key] = WorkoutSessionSummary.fromSession(
        session, entryId: newEntryId, origin: WorkoutLinkOrigin.manual);
    await persist();
    return generation == _ownerEpoch && !_deletion.blocked;
  }

  /// Tombstones every session link to the entry in one write. The
  /// captured live records allow History Undo/failure to restore all
  /// split links rather than leaving one orphaned workout.
  Future<List<({String key, WorkoutLink link})>> tombstoneAllForEntry(
      String entryId) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return const [];
    final prior = [
      for (final e in _links.entries)
        if (!e.value.isTombstoned && e.value.entryId == entryId)
          (key: e.key, link: e.value),
    ];
    if (prior.isEmpty) return const [];
    for (final record in prior) {
      _links[record.key] = const WorkoutLink(state: WorkoutLinkState.tombstoned);
    }
    _reverse.remove(entryId);
    await persist();
    return prior;
  }

  /// Compatibility for existing single-link users and tests.
  Future<({String key, WorkoutLink link})?> tombstoneForEntry(String entryId) async {
    final prior = await tombstoneAllForEntry(entryId);
    return prior.isEmpty ? null : prior.first;
  }

  Future<void> restoreLinks(List<({String key, WorkoutLink link})> prior) async {
    if (prior.isEmpty) return;
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return;
    for (final record in prior) {
      if (_links[record.key]?.isTombstoned != true) continue;
      _links[record.key] = record.link;
      final entryId = record.link.entryId;
      if (entryId != null) _reverse[entryId] = record.key;
    }
    await persist();
  }

  /// Restores a link captured by [tombstoneForEntry] (a delete
  /// that itself failed and restored the entry restores the link
  /// with it — DESIGN §1.4 failure symmetry).
  Future<void> restoreLink(String key, WorkoutLink prior) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return;
    _links[key] = prior;
    final entryId = prior.entryId;
    if (entryId != null) _reverse[entryId] = key;
    await persist();
  }

  /// Records (or replaces) the session summary for [key] and
  /// persists. Never throws.
  Future<void> recordSummary(String key, WorkoutSessionSummary summary) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return;
    _summaries[key] = summary;
    await persist();
  }

  /// Refreshes title and enrichment metrics on an existing summary
  /// for [key] from [session] and persists; no-op when absent.
  /// Never throws.
  Future<void> updateSummaryFromSession(
      String key, WorkoutSession session) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return;
    final existing = _summaries[key];
    if (existing == null) return;
    _summaries[key] = existing.withSessionEnrichment(session);
    await persist();
  }

  /// Refresh metric caches for already-linked sessions in one disk write.
  /// A missing metric in this read does not erase a previously recorded value.
  Future<void> refreshSessionSummaries(Iterable<WorkoutSession> sessions) async {
    if (!_warmed || warmLoadedUnownedData) return;
    var changed = false;
    for (final session in sessions) {
      final key = session.dedupKey;
      final link = _links[key];
      final entryId = link?.entryId;
      final origin = link?.origin;
      if (link == null || link.isTombstoned ||
          entryId == null || origin == null) {
        continue;
      }
      final existing = _summaries[key];
      final next = existing?.withSessionEnrichment(session) ??
          WorkoutSessionSummary.fromSession(
            session, entryId: entryId, origin: origin,
          );
      if (existing != null &&
          existing.title == next.title &&
          existing.kcalActive == next.kcalActive &&
          existing.kcalTotal == next.kcalTotal &&
          existing.hrAvg == next.hrAvg &&
          existing.hrMax == next.hrMax &&
          existing.distanceMeters == next.distanceMeters &&
          existing.distanceStatus == next.distanceStatus &&
          existing.elevationGainM == next.elevationGainM) {
        continue;
      }
      _summaries[key] = next;
      changed = true;
    }
    if (changed) await persist();
  }

  /// Records the diagnostics for a finished sync run and
  /// persists (ROUND 3). Counts/codes only — see
  /// [WorkoutSyncRunRecord].
  Future<void> recordRun(WorkoutSyncRunRecord record) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return;
    _lastRun = record;
    await persist();
  }

  /// Stamps the last completed sync run and persists.
  Future<void> markSynced(int nowMs, {bool completedFullBackfill = false,
    bool attemptedBroadRead = false,
  }) async {
    final generation = _ownerEpoch;
    await _ensureWarmed();
    if (_deletion.blocked || generation != _ownerEpoch) return;
    _lastSyncMs = nowMs;
    if (completedFullBackfill) _lastFullBackfillMs = nowMs;
    if (attemptedBroadRead) _lastBroadAttemptMs = nowMs;
    await persist();
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

typedef _WorkoutDiskSnapshot = ({
  String? ownerEmail,
  int? lastSyncMs,
  int? lastFullBackfillMs,
  int? lastBroadAttemptMs,
  WorkoutSyncRunRecord? lastRun,
  Map<String, WorkoutLink> links,
  Map<String, WorkoutSessionSummary> summaries,
});

String _encodeWorkoutSnapshot(_WorkoutDiskSnapshot s) {
  final liveSummaries = <String, dynamic>{
    for (final e in s.summaries.entries)
      if (s.links[e.key]?.isTombstoned == false) e.key: e.value.toJson(),
  };
  return jsonEncode({
    'ownerEmail': s.ownerEmail,
    if (s.lastSyncMs != null) 'lastSyncMs': s.lastSyncMs,
    'lastFullBackfillMs': ?s.lastFullBackfillMs,
    'lastBroadAttemptMs': ?s.lastBroadAttemptMs,
    if (s.lastRun != null) 'lastRun': s.lastRun!.toJson(),
    'links': {for (final e in s.links.entries) e.key: e.value.toJson()},
    if (liveSummaries.isNotEmpty) 'summaries': liveSummaries,
  });
}
