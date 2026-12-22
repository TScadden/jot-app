import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'quick_log_models.dart';
import 'tabs_backend.dart';
import 'uuid_v4.dart';

/// Local sync state for one not-yet-confirmed log-entry upsert.
enum LogEntrySyncStatus { pending, failed }

/// One durable pending upsert.
///
/// [serverKnown] distinguishes an edit of a row the server already
/// has from a brand-new row created locally. It matters when the row
/// is deleted before its first push lands: a server-known row still
/// needs the server DELETE, while a local-only row only needs its
/// pending upsert cancelled.
class LogEntryOutboxRecord {
  final QuickLogEntry entry;
  final bool serverKnown;
  final LogEntrySyncStatus status;

  const LogEntryOutboxRecord({
    required this.entry,
    required this.serverKnown,
    this.status = LogEntrySyncStatus.pending,
  });

  LogEntryOutboxRecord copyWith({
    QuickLogEntry? entry,
    bool? serverKnown,
    LogEntrySyncStatus? status,
  }) {
    return LogEntryOutboxRecord(
      entry: entry ?? this.entry,
      serverKnown: serverKnown ?? this.serverKnown,
      status: status ?? this.status,
    );
  }

  Map<String, dynamic> toJson() => {
        'entry': LogEntryOutbox.entryJson(entry),
        'serverKnown': serverKnown,
        'failed': status == LogEntrySyncStatus.failed,
      };

  static LogEntryOutboxRecord? fromJson(Map<String, dynamic> json) {
    final rawEntry = json['entry'];
    if (rawEntry is! Map<String, dynamic>) return null;
    try {
      return LogEntryOutboxRecord(
        entry: QuickLogEntry.fromJson(rawEntry),
        serverKnown: json['serverKnown'] == true,
        status: json['failed'] == true
            ? LogEntrySyncStatus.failed
            : LogEntrySyncStatus.pending,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Durable local-first outbox for Quick Log entry upserts.
///
/// The write order is the integrity contract:
///
/// 1. [stage] replaces the in-memory record and writes the encrypted
///    on-device blob.
/// 2. Only a successful stage may start [flush].
/// 3. [flush] posts through the existing `/api/sync/entries` upsert
///    and removes the record only when the server confirms the exact
///    staged version. If the entry was edited again while the POST
///    was in flight, the newer staged version stays pending.
/// 4. A failed POST leaves the exact entry on disk, marked failed,
///    so an app kill cannot lose it and the next normal sync trigger
///    (Quick Log refresh, History load/revalidation, app resume) can
///    retry the same id.
///
/// Pulls are reconciled with [merge]: a stale server body can never
/// erase or roll back a pending local version merely because the
/// background push has not landed yet.
///
/// Account binding follows the app's cache pattern: the blob carries
/// its owner's normalized email; a known different owner drops the
/// whole outbox rather than rendering or pushing another account's
/// health entries. The data stays in FlutterSecureStorage, the same
/// encrypted-at-rest store used by the session and Quick Log cache.
///
/// The lock's storage rule: mutations are serialized, and inside
/// the lock only result-BEARING persists are awaited (stage, cancel,
/// restore, and the flush bookkeeping must know whether the blob is
/// durable before reporting an outcome). Result-free storage work
/// never parks the queue: the disk READ runs outside the lock (see
/// [_doLoad]) and blob deletes are sent detached and merely tracked
/// (see [_deleteBlobTracked]), because a storage-channel future
/// that cannot complete in the caller's async zone would otherwise
/// deadlock every later mutation behind it. Listeners are notified
/// only after a mutation's persist resolves, so a screen never
/// renders a change that is not yet durable.
class LogEntryOutbox extends ChangeNotifier {
  static const String storageKey = 'log_entry_outbox_v1';

  static final LogEntryOutbox instance = LogEntryOutbox._internal();

  /// Water intake (Dec 5, 2026): listeners told when the user
  /// DELETES a log entry. Derived views over the log (the water
  /// derivation) cannot infer a delete from an entry leaving this
  /// queue — confirmed pushes leave it too — so the two delete
  /// funnels report here: [cancel] (a local-only delete, or the
  /// first half of a server delete) and `TabsBackend.deleteLogEntry`
  /// (the server delete). A failed delete's restore re-stages the
  /// entry, which notifies normally. Listener errors are contained.
  static final Set<void Function(String id)> deletionListeners = {};

  /// Fans [id] out to [deletionListeners].
  static void reportDeleted(String id) {
    for (final listener in List.of(deletionListeners)) {
      try {
        listener(id);
      } catch (_) {}
    }
  }
  LogEntryOutbox._internal();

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
  void debugReset() {
    _records.clear();
    _serverConfirmedIds.clear();
    _watchNoteReceipts.clear();
    _inFlightIds.clear();
    _deletingIds.clear();
    _ownerEmail = null;
    _idHighWater = 0;
    _quarantinedRecords = const [];
    _loaded = false;
    _loadFuture = null;
    _flushFuture = null;
    _flushCreatesOnly = false;
    _signOutGeneration = 0;
  }

  final Map<String, LogEntryOutboxRecord> _records = {};
  final Set<String> _inFlightIds = {};
  final Set<String> _deletingIds = {};
  final Set<String> _serverConfirmedIds = {};
  final Set<String> _watchNoteReceipts = {};
  Future<void>? _deleteInFlight;
  String? _ownerEmail;
  int _epoch = 0;
  bool _loaded = false;
  Future<void>? _loadFuture;
  Future<bool>? _flushFuture;
  bool _flushCreatesOnly = false;

  /// Sign-out generation (logout-sync fix, Nov 24, 2026 — H1).
  /// Bumped by [beginSignOut] when a sign-out abandons a flush at
  /// its timeout and proceeds to revoke + retain: a flush run that
  /// captured the previous generation stops at its next iteration
  /// boundary — it posts nothing further and applies no queue
  /// mutation for a POST that lands after the bump — so the F2
  /// retain decision is made against a queue the abandoned run can
  /// no longer mutate. A flush that STARTS after the bump captures
  /// the new generation and runs normally (the same account's
  /// next sign-in flush is exactly that case).
  int _signOutGeneration = 0;

  /// Marks the start of sign-out's revoke/retain phase: any flush
  /// run already in flight is abandoned (see [_signOutGeneration]).
  /// Synchronous and never throws — it only bumps the generation;
  /// the abandoned run observes it at its next check.
  void beginSignOut() {
    _signOutGeneration++;
  }

  /// Highest entry id this blob has ever allocated or staged
  /// (F1). Persisted in the blob and only ever rises: a fresh id
  /// must clear not just the records currently in memory, but every
  /// id a previous session handed out — including one whose record
  /// a kill left on disk while this session's load is still in
  /// flight. See [allocateEntryId].
  int _idHighWater = 0;

  /// Raw record maps that a load could not adopt — records from an
  /// UNOWNED blob (their owner stamp was lost, e.g. `readEmail()`
  /// threw at stage time) and records whose JSON no longer parses
  /// (F3). Quarantined records are never adopted, rendered, or
  /// pushed, but they are NOT deleted as a side effect of loading:
  /// they stay in memory here and are re-embedded in the blob on
  /// every persist (see [_toJson]), so the data survives until a
  /// human or a future repair path decides its fate. The count is
  /// the visible signal; a blob owned by a DIFFERENT known account
  /// is the one deliberate exception — it keeps the owner-drop in
  /// [_applyLoadedBlobLocked], like every other account-bound
  /// store in the app.
  List<Map<String, dynamic>> _quarantinedRecords = const [];

  String? get ownerEmail => _ownerEmail;

  /// F3 signal: how many records the last load quarantined instead
  /// of adopting (see [_quarantinedRecords]). Zero in the healthy
  /// case; a debug surface or a future UI can read this to make a
  /// damaged or unstamped blob visible instead of silent.
  int get quarantinedRecordCount => _quarantinedRecords.length;

  bool get hasQuarantinedRecords => _quarantinedRecords.isNotEmpty;

  /// The quarantined raw record maps themselves (unmodifiable).
  List<Map<String, dynamic>> get quarantinedRecords =>
      List.unmodifiable(_quarantinedRecords);

  List<LogEntryOutboxRecord> get records {
    final out = _records.values.toList();
    out.sort((a, b) => b.entry.timestamp.compareTo(a.entry.timestamp));
    return List.unmodifiable(out);
  }

  List<QuickLogEntry> get entries => [for (final r in records) r.entry];

  Set<String> get pendingIds => {
        for (final r in _records.values)
          if (r.status == LogEntrySyncStatus.pending) r.entry.id,
      };

  Set<String> get failedIds => {
        for (final r in _records.values)
          if (r.status == LogEntrySyncStatus.failed) r.entry.id,
      };

  bool get hasPending => _records.isNotEmpty;

  LogEntryOutboxRecord? recordFor(String id) => _records[id];

  LogEntrySyncStatus? statusFor(String id) => _records[id]?.status;

  /// Whether the disk blob has been loaded in this process. Until
  /// it has, [statusFor] cannot see records staged by a previous
  /// session, so callers must treat a null status as UNKNOWN, never
  /// as confirmed (the History badge does exactly this).
  bool get isLoaded => _loaded;

  /// Ids whose upsert POST is on the wire right now.
  Set<String> get inFlightIds => Set.unmodifiable(_inFlightIds);

  /// Whether the server is known to hold this entry: either a
  /// queued record says so, or a push this session confirmed it
  /// (the record left the queue, but the fact must not be forgotten
  /// before the next pull lands — a delete in that window still
  /// owes the server a DELETE).
  bool isServerKnown(String id) =>
      _records[id]?.serverKnown == true ||
      _serverConfirmedIds.contains(id);

  /// Marks a row as being deleted: flush runs skip marked ids, so
  /// a push that starts while a delete is being resolved cannot
  /// carry the row. Callers (History's delete) mark before joining
  /// the in-flight push and unmark when the delete resolves.
  void markDeleting(String id) => _deletingIds.add(id);

  void unmarkDeleting(String id) => _deletingIds.remove(id);

  /// Joins the currently running push, if any. A delete that may
  /// race a push carrying the same row awaits this first: once the
  /// push settles, the row's server-side existence is known (the
  /// record was either confirmed and removed, or is back in the
  /// queue as failed), and the delete can classify it correctly.
  Future<void> settleInFlightPush() async {
    final inFlight = _flushFuture;
    if (inFlight == null) return;
    try {
      await inFlight;
    } catch (_) {}
  }

  bool isPending(String id) => _records.containsKey(id);

  static String? normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  static Map<String, dynamic> entryJson(QuickLogEntry e) => {
        'id': e.id,
        'categoryId': e.categoryId,
        'body': e.body,
        'chips': e.chips,
        'manualText': e.manualText,
        'timestamp': e.timestamp,
      };

  /// Serializes mutations through a completer queue — deliberately
  /// NOT a chained tail future. A `.then` chained onto a future born
  /// in another async zone is scheduled in THAT zone's microtask
  /// queue; when the singleton is first touched from test setUp (or
  /// any fire-and-forget call site) and later awaited from a
  /// different zone (a widget-test body, a runAsync block), the
  /// chained callback can starve indefinitely. A completer's
  /// listeners, by contrast, always run in the zone that registered
  /// them, so this lock advances in whichever zone is actually
  /// executing. Fairness is one-deep wake-up; the store's operations
  /// are individually version-checked (flush removals, load's epoch
  /// guard), so a woken waiter racing a new arrival cannot corrupt
  /// state.
  bool _lockBusy = false;
  final List<Completer<void>> _lockWaiters = [];

  Future<T> _runLocked<T>(Future<T> Function() operation,
      {bool mutation = true}) async {
    while (_lockBusy) {
      final waiter = Completer<void>();
      _lockWaiters.add(waiter);
      await waiter.future;
    }
    _lockBusy = true;
    try {
      return await operation();
    } finally {
      _lockBusy = false;
      // Every completed mutation advances the epoch; the disk
      // load's apply step uses it to spot a read that raced a
      // mutation (see _doLoad).
      if (mutation) _epoch++;
      if (_lockWaiters.isNotEmpty) {
        _lockWaiters.removeAt(0).complete();
      }
    }
  }

  /// Loads the disk blob if this process has not done so yet.
  Future<void> load({String? ownerEmail}) async {
    if (_loaded) {
      await _enforceLoadedOwner(ownerEmail);
      return;
    }
    final existing = _loadFuture;
    if (existing != null) return existing;
    late final Future<void> future;
    future = _doLoad(ownerEmail).whenComplete(() {
      if (identical(_loadFuture, future)) _loadFuture = null;
    });
    _loadFuture = future;
    return future;
  }

  /// The disk read runs OUTSIDE the serialization lock: a storage
  /// future that never answers (a wedged platform channel — or, in
  /// widget tests, an unmocked one, whose futures cannot complete
  /// in the fake-async zone) must not park the queue and deadlock
  /// every later stage, flush, and clear behind it. The apply step
  /// is a short locked section, epoch-guarded: if a mutation landed
  /// while the read was in flight, the blob may predate that
  /// mutation's persist, so it is re-read rather than applied over
  /// newer in-memory state.
  Future<void> _doLoad(String? ownerEmail) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final epochAtRead = _epoch;
      String? raw;
      try {
        raw = await _read(storageKey);
      } catch (_) {
        // C-01 — a storage READ failure is neither an empty disk
        // nor a corrupt blob (the conflation PR #44 fixed in
        // HealthHistoryStore and PR #49 in the medication-event
        // outbox): the on-disk blob may be perfectly valid. Leave
        // in-memory state untouched, leave [_loaded] false so the
        // next [load] retries the read, and keep [_persistLocked]
        // gated off — treating this like an empty queue would let
        // the next stage/allocate overwrite the blob from empty
        // memory, permanently destroying every staged entry and
        // freeing their ids for reuse.
        return;
      }
      Map<String, dynamic>? map;
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) map = decoded;
        } catch (_) {
          // Corrupt blob: provably unusable, so — per PR #44/#49
          // semantics — it is the one read outcome besides a
          // genuinely missing/empty blob that may be treated as
          // empty (map stays null, the load completes).
          map = null;
        }
      }
      var settled = false;
      var needsDelete = false;
      await _runLocked(() async {
        if (_loaded) {
          settled = true;
          return;
        }
        if (attempt < 2 && _epoch != epochAtRead) {
          return; // stale read — loop and re-read
        }
        needsDelete = _applyLoadedBlobLocked(map, currentEmail: ownerEmail);
        settled = true;
      });
      if (!settled) continue;
      if (needsDelete) {
        await _deleteBlobTracked();
      }
      return;
    }
  }

  /// Applies a parsed disk blob to the in-memory state (called
  /// inside the serialization lock). Records fill only IDs not
  /// already held — a row staged this session is always at least as
  /// new as the blob's copy.
  ///
  /// Owner handling (F3): a blob owned by a DIFFERENT known account
  /// than [currentEmail] is dropped instead of leaking into this
  /// account: its records are not adopted, and the caller deletes
  /// the blob (the house owner-bound rule, shared with every other
  /// account-bound store). An UNOWNED blob carrying rows is a
  /// different case — the reachable path is this same account's
  /// blob losing its stamp when `readEmail()` threw at stage time —
  /// so its records are QUARANTINED, not dropped: nothing is
  /// adopted, nothing is deleted, the raw records stay readable via
  /// [quarantinedRecords] and ride the next persist. Records that
  /// fail `fromJson` are quarantined the same way, in every owner
  /// case where the blob itself is kept. Returns true when the
  /// blob must be deleted.
  bool _applyLoadedBlobLocked(
    Map<String, dynamic>? map, {
    String? currentEmail,
  }) {
    final expected = normalizeEmail(currentEmail);
    String? blobOwner;
    final blobRecords = <LogEntryOutboxRecord>[];
    final blobRawRecords = <Map<String, dynamic>>[];
    final corruptRawRecords = <Map<String, dynamic>>[];
    final priorQuarantined = <Map<String, dynamic>>[];
    var blobHighWater = 0;
    if (map != null) {
      blobOwner = normalizeEmail(map['ownerEmail']?.toString());
      final rawHighWater = map['nextIdHighWater'];
      if (rawHighWater is int && rawHighWater > blobHighWater) {
        blobHighWater = rawHighWater;
      }
      final rawRecords = map['records'];
      if (rawRecords is List) {
        for (final raw in rawRecords) {
          if (raw is Map<String, dynamic>) {
            final record = LogEntryOutboxRecord.fromJson(raw);
            if (record != null) {
              blobRecords.add(record);
              blobRawRecords.add(raw);
            } else {
              corruptRawRecords.add(raw);
            }
          }
        }
      }
      final rawQuarantined = map['quarantinedRecords'];
      if (rawQuarantined is List) {
        for (final raw in rawQuarantined) {
          if (raw is Map<String, dynamic>) priorQuarantined.add(raw);
        }
      }
    }
    var needsDelete = false;
    if (expected != null &&
        blobOwner != null &&
        blobOwner != expected &&
        blobRecords.isNotEmpty) {
      // Foreign rows on disk: never adopt them into this account.
      // Session-staged rows, if any, stay; the blob is deleted and
      // the next persist rewrites it from memory.
      _ownerEmail = expected;
      needsDelete = true;
    } else if (expected != null &&
        blobOwner == null &&
        blobRecords.isNotEmpty) {
      // Unowned rows (F3): quarantine the raw records — the valid
      // ones and the corrupt ones alike — instead of dropping the
      // blob wholesale. Nothing is adopted into this account, the
      // blob is NOT deleted, and the next persist re-embeds the
      // quarantined maps under the now-known owner (see [_toJson]).
      _ownerEmail = expected;
      _quarantinedRecords = List.unmodifiable([
        ...blobRawRecords,
        ...corruptRawRecords,
        ...priorQuarantined,
      ]);
      if (blobHighWater > _idHighWater) _idHighWater = blobHighWater;
    } else {
      for (final record in blobRecords) {
        _records.putIfAbsent(record.entry.id, () => record);
      }
      if (blobHighWater > _idHighWater) _idHighWater = blobHighWater;
      _quarantinedRecords = List.unmodifiable([
        ...corruptRawRecords,
        ...priorQuarantined,
      ]);
      _ownerEmail ??= blobOwner;
      if (expected != null && _ownerEmail != expected) {
        if (_ownerEmail == null && _records.isEmpty) {
          _ownerEmail = expected;
        } else if (blobOwner == null || _ownerEmail == blobOwner) {
          // Rows just filled came from an unowned or foreign blob
          // that slipped the guard above (empty-blob edge): drop
          // them rather than leak.
          _records.clear();
          _serverConfirmedIds.clear();
          _watchNoteReceipts.clear();
          _quarantinedRecords = const [];
          _ownerEmail = expected;
          needsDelete = true;
        }
      }
    }
    final receiptIds = map?['watchNoteReceipts'];
    if (blobOwner != null && blobOwner == _ownerEmail && receiptIds is List) {
      _watchNoteReceipts.addAll(receiptIds.whereType<String>());
    }
    _loaded = true;
    notifyListeners();
    return needsDelete;
  }

  Future<void> warmFromDisk({String? currentEmail}) =>
      load(ownerEmail: currentEmail);

  /// Enforces [ownerEmail] against an already-loaded queue.
  /// Returns true when a populated FOREIGN queue was dropped.
  Future<bool> _enforceLoadedOwner(String? ownerEmail) async {
    final expected = normalizeEmail(ownerEmail);
    if (expected == null) return false;
    // C-01 — enforcement can DELETE the disk blob, so it must
    // never run off an unloaded queue: after a failed load the
    // blob's owner is unknown, and a blind delete could destroy
    // staged entries the read never saw.
    if (!_loaded) return false;
    var dropped = false;
    await _runLocked(() async {
      if (_ownerEmail == expected) return;
      _watchNoteReceipts.clear();
      if (_ownerEmail == null && _records.isEmpty) {
        _ownerEmail = expected;
        return;
      }
      if (_ownerEmail == null) {
        // C-01/F3 — a populated queue whose owner stamp was lost
        // is the F3 case (see [_applyLoadedBlobLocked]), not a
        // foreign queue: QUARANTINE the records instead of
        // clearing them and deleting the blob. Nothing is adopted,
        // rendered, or pushed under the new account; the raw
        // records ride the next persist under the now-known owner,
        // and if no persist happens first, the blob still on disk
        // re-quarantines on any later owner-bound load.
        _quarantinedRecords = List.unmodifiable([
          ..._quarantinedRecords,
          for (final record in _records.values) record.toJson(),
        ]);
        _records.clear();
        _serverConfirmedIds.clear();
        _ownerEmail = expected;
        _loaded = true;
        notifyListeners();
        return;
      }
      // A known account must never inherit a differently owned
      // health-entry queue.
      dropped = true;
      _records.clear();
      _serverConfirmedIds.clear();
      _quarantinedRecords = const [];
      _ownerEmail = expected;
      _loaded = true;
      notifyListeners();
      // Result-free blob delete, outside the lock (see clear()):
      // scheduled, not awaited, so this operation stays storage-free.
      _deleteBlobTracked();
    });
    return dropped;
  }

  Future<bool> _persistLocked() async {
    // C-01 — persist gate, mirroring PR #44's
    // HealthHistoryStore.persist and PR #49's _persistQueue:
    // a no-op (reporting failure) until a load has SUCCEEDED in
    // this process. After a transient read failure the in-memory
    // queue is an incomplete image of the disk blob, and writing
    // it would erase the entries the failed read never loaded.
    // [clear] and the owner-enforcement paths re-arm writes
    // explicitly: they set [_loaded] themselves over an
    // authoritative-empty memory and delete the blob rather than
    // persisting over it.
    if (!_loaded) return false;
    try {
      // A blob delete sent earlier (account clear / owner drop)
      // must land before this write, or the delete could erase the
      // blob this write is about to create. Deletes are enqueued on
      // the same channel in send order; awaiting the in-flight one
      // here makes that ordering structural rather than assumed.
      final pendingDelete = _deleteInFlight;
      if (pendingDelete != null) await pendingDelete;
      await _write(storageKey, jsonEncode(_toJson()));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Sends the blob delete WITHOUT parking the serialization lock
  /// on it (deletes are result-free), and tracks it so the next
  /// persist can order itself after it (see [_persistLocked]).
  Future<void> _deleteBlobTracked() {
    final future = _delete(storageKey).catchError((_) {});
    _deleteInFlight = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_deleteInFlight, future)) _deleteInFlight = null;
      }),
    );
    return future;
  }

  Map<String, dynamic> _toJson() => {
        'ownerEmail': _ownerEmail,
        'nextIdHighWater': _idHighWater,
        if (_watchNoteReceipts.isNotEmpty)
          'watchNoteReceipts': _watchNoteReceipts.toList(),
        'records': records.map((r) => r.toJson()).toList(),
        // F3: quarantined raw records ride every persist, so a load
        // that quarantined them can never lose them on the next
        // write. Omitted when empty — the healthy blob is unchanged
        // apart from the F1 high-water field.
        if (_quarantinedRecords.isNotEmpty)
          'quarantinedRecords': _quarantinedRecords,
      };

  /// Allocates the id for a BRAND-NEW entry (F1 + GAP-18).
  ///
  /// GAP-18 (Nov 27, 2026): the id is a client-generated random
  /// v4 UUID ([generateUuidV4]) — never a per-device integer.
  /// The old scheme took max(server ids, local ids, persisted
  /// high-water) + 1, which is only unique PER DEVICE: two
  /// phones that pulled the same state and then logged offline
  /// allocated the SAME id, and the second sync upserted over
  /// the first phone's different entry — silent loss. A random
  /// v4 needs no coordination and no shared state, so the
  /// collision is impossible by construction, and the int
  /// high-water mark is retired for new entries (it still rides
  /// the blob so pre-GAP-18 blobs parse unchanged, and [stage]
  /// still raises it for legacy numeric ids).
  ///
  /// The C-01 load gate stays: allocation still awaits the disk
  /// load and fails loudly when it cannot complete. The gate no
  /// longer protects the id itself (a UUID cannot collide with
  /// a staged record the read never loaded) — it protects the
  /// OWNER binding: allocating under the wrong account's queue
  /// would stage the new entry into a foreign outbox.
  Future<String> allocateEntryId({
    String? ownerEmail,
    bool requireOwnerMatch = false,
  }) async {
    if (!requireOwnerMatch) await load(ownerEmail: ownerEmail);
    if (!_loaded || (requireOwnerMatch && !_matchesLoadedOwner(ownerEmail))) {
      // C-01 — no id may be allocated from an unloaded queue:
      // the queue's owner is unestablished, so an entry created
      // now could be staged under the wrong account. Fail loudly
      // instead; creation call sites surface this as a save
      // failure and the user can retry once storage recovers
      // (the next [load] retries the read).
      throw StateError(
        'LogEntryOutbox: cannot allocate an entry id before a '
        'successful disk load',
      );
    }
    return generateUuidV4();
  }

  /// Convenience wrapper for screens, mirroring [stageForBackend]:
  /// resolves the session owner from [backend] first.
  Future<String> allocateEntryIdForBackend({
    required TabsBackend backend,
  }) async {
    String? email;
    try {
      email = await backend.readEmail();
    } catch (_) {
      email = null;
    }
    return allocateEntryId(ownerEmail: email);
  }

  bool _matchesLoadedOwner(String? ownerEmail) {
    final owner = normalizeEmail(ownerEmail);
    return owner != null && owner == _ownerEmail;
  }

  /// Durably stages [entry] locally. Returns false when the local
  /// write itself failed; in that case the previous in-memory queue
  /// is restored and callers must not pretend the change was saved.
  Future<bool> stage(
    QuickLogEntry entry, {
    required bool serverKnown,
    String? ownerEmail,
    bool fromWatch = false,
    bool requireOwnerMatch = false,
  }) async {
    // A confirmed UI action cannot rebind an outbox that switched owners
    // while the preview was open. It can only write to the current owner.
    if (!requireOwnerMatch) await load(ownerEmail: ownerEmail);
    // C-01 — a stage that could not load the disk blob must not
    // persist from empty memory over the staged-on-disk entries
    // (the gated [_persistLocked] would refuse the write anyway;
    // fail here before mutating anything or notifying).
    if (!_loaded) return false;
    final ok = await _runLocked(() async {
      if ((fromWatch || requireOwnerMatch) &&
          !_matchesLoadedOwner(ownerEmail)) {
        return false;
      }
      if (fromWatch) {
        // The receipt and entry commit together. A crash before clearing the
        // native inbox must not recreate an entry that already synced.
        if (_watchNoteReceipts.contains(entry.id)) return true;
        _watchNoteReceipts.add(entry.id);
      }
      final previous = Map<String, LogEntryOutboxRecord>.from(_records);
      // A staged LEGACY numeric id still joins the F1 high-water
      // mark (pre-GAP-18 blobs and rows keep their semantics);
      // UUID ids are not integers and never interact with it.
      final numericId = int.tryParse(entry.id);
      if (numericId != null && numericId > _idHighWater) {
        _idHighWater = numericId;
      }
      final existing = _records[entry.id];
      _records[entry.id] = LogEntryOutboxRecord(
        entry: entry,
        // A queued row's nature can only ever upgrade, never revoke:
        // once any push confirms the row server-side — including a
        // superseded version's push (see _removeIfCurrent) — it
        // stays server-known, even if the caller, working from a
        // not-yet-revalidated pull, says otherwise. A local-only
        // creation stays a creation until such a confirmation.
        serverKnown: (existing?.serverKnown ?? false) ||
            serverKnown ||
            _serverConfirmedIds.contains(entry.id),
        status: LogEntrySyncStatus.pending,
      );
      if (await _persistLocked()) return true;
      if (fromWatch) _watchNoteReceipts.remove(entry.id);
      _records
        ..clear()
        ..addAll(previous);
      return false;
    });
    // Notify AFTER the persist resolves, never before: listeners
    // (the Quick Log and History screens) merge on notify, and a
    // screen must never display a change that is not yet durable —
    // a kill in that window would lose a change the UI had already
    // presented as saved. The caller's own post-stage setState is
    // separately gated on this return value.
    notifyListeners();
    return ok;
  }

  /// Convenience wrapper for screens, which already hold the backend
  /// that owns the current session store.
  Future<bool> stageForBackend(
    QuickLogEntry entry, {
    required TabsBackend backend,
    required bool serverKnown,
  }) async {
    String? email;
    try {
      email = await backend.readEmail();
    } catch (_) {
      email = null;
    }
    return stage(entry, serverKnown: serverKnown, ownerEmail: email);
  }

  /// Removes a pending upsert and persists the removal. Returns the
  /// removed record, or null when it was absent or the local write
  /// failed (in which case the record is restored).
  Future<LogEntryOutboxRecord?> cancel(String id, {String? ownerEmail}) async {
    // C-01 — the load must be owner-bound so an unowned blob hits
    // the F3 quarantine instead of being adopted and then
    // persisted over. With no owner available AND nothing loaded
    // yet, fail (null) rather than adopt ownerless: callers with
    // a backend use [cancelForBackend].
    if (!_loaded && ownerEmail == null) return null;
    await load(ownerEmail: ownerEmail);
    if (!_loaded) return null;
    final result = await _runLocked(() async {
      final removed = _records.remove(id);
      if (removed == null) return null;
      if (await _persistLocked()) return removed;
      _records[id] = removed;
      return null;
    });
    // Notify after the persist resolves (see stage).
    notifyListeners();
    if (result != null) reportDeleted(id);
    return result;
  }

  /// Convenience wrapper for screens, mirroring [stageForBackend]:
  /// resolves the session owner from [backend] first.
  Future<LogEntryOutboxRecord?> cancelForBackend(
    String id, {
    required TabsBackend backend,
  }) async {
    String? email;
    try {
      email = await backend.readEmail();
    } catch (_) {
      email = null;
    }
    return cancel(id, ownerEmail: email);
  }

  /// Restores a previously cancelled record exactly (used when a
  /// delete that cancelled a pending edit itself fails).
  Future<bool> restore(
    LogEntryOutboxRecord record, {
    String? ownerEmail,
  }) async {
    // C-01 — same owner-binding rule as [cancel]: no ownerless
    // first load, and no persist from an unloaded queue.
    if (!_loaded && ownerEmail == null) return false;
    await load(ownerEmail: ownerEmail);
    if (!_loaded) return false;
    final ok = await _runLocked(() async {
      final previous = _records[record.entry.id];
      _records[record.entry.id] = record;
      if (await _persistLocked()) return true;
      if (previous == null) {
        _records.remove(record.entry.id);
      } else {
        _records[record.entry.id] = previous;
      }
      return false;
    });
    // Notify after the persist resolves (see stage).
    notifyListeners();
    return ok;
  }

  /// Convenience wrapper for screens, mirroring [stageForBackend]:
  /// resolves the session owner from [backend] first.
  Future<bool> restoreForBackend(
    LogEntryOutboxRecord record, {
    required TabsBackend backend,
  }) async {
    String? email;
    try {
      email = await backend.readEmail();
    } catch (_) {
      email = null;
    }
    return restore(record, ownerEmail: email);
  }

  /// Pushes every pending/failed record through the existing entry
  /// upsert. Single-flight: concurrent sync triggers join the same
  /// run. A record is removed only when the POST confirms the exact
  /// version that was sent; a newer edit staged mid-flight stays
  /// queued. Failures are persisted as failed and remain visible.
  /// An unattended foreground retry may carry newly created entries only.
  /// Legacy numeric entries and known server-row edits retain their existing
  /// explicit refresh/resume retry path until the backend has a
  /// conflict-aware edit receipt.
  bool get hasPendingCreates => _records.values.any(_safeUnattendedCreate);

  static bool _safeUnattendedCreate(LogEntryOutboxRecord record) =>
      !record.serverKnown && isUuidV4(record.entry.id);

  Future<bool> flush(TabsBackend backend, {
    bool createsOnly = false,
    bool Function()? mayContinue,
  }) {
    final existing = _flushFuture;
    if (existing != null) {
      // A user-triggered/full retry that joins a create-only pass must
      // still get its original full retry after that pass, for the
      // same owner and login only. Normally every caller just joins.
      if (createsOnly || !_flushCreatesOnly) return existing;
      final generation = _signOutGeneration;
      final owner = _ownerEmail;
      return existing.then((_) async {
        try {
          final currentOwner = normalizeEmail(await backend.readEmail());
          if (generation != _signOutGeneration || owner == null ||
              owner != _ownerEmail || owner != currentOwner) {
            return false;
          }
          return await flush(backend);
        } catch (_) {
          return false;
        }
      });
    }
    _flushCreatesOnly = createsOnly;
    late final Future<bool> future;
    future = _flushInternal(backend, createsOnly: createsOnly,
        mayContinue: mayContinue).whenComplete(() {
      if (identical(_flushFuture, future)) {
        _flushFuture = null;
        _flushCreatesOnly = false;
      }
    });
    _flushFuture = future;
    return future;
  }

  Future<bool> _flushInternal(TabsBackend backend, {
    required bool createsOnly,
    bool Function()? mayContinue,
  }) async {
    final signOutGenerationAtStart = _signOutGeneration;
    bool signOutBegan() => _signOutGeneration != signOutGenerationAtStart;
    String? email;
    try {
      email = await backend.readEmail();
    } catch (_) {
      email = null;
    }
    if (createsOnly && !_matchesLoadedOwner(email)) return false;
    if (!createsOnly) await load(ownerEmail: email);
    // C-01 — an unloaded queue cannot be pronounced flushed: the
    // disk may still hold staged entries this process never read.
    // Report false so the entries stay queued for the next sync
    // trigger, when the load retries.
    if (!_loaded) return false;
    final attemptedVersions = <String>{};

    while (true) {
      // H1: a sign-out that abandoned this run (its caller-side
      // timeout fired and the revoke/retain phase began) stops it
      // here, before any further post or persist.
      if (signOutBegan() || (mayContinue != null && !mayContinue())) {
        return false;
      }
      LogEntryOutboxRecord? next;
      for (final record in _records.values) {
        // A row whose delete is being resolved is never carried by
        // a push that starts now (see markDeleting).
        if (_deletingIds.contains(record.entry.id)) continue;
        if (createsOnly && !_safeUnattendedCreate(record)) continue;
        final version = _versionKey(record);
        if (!attemptedVersions.contains(version)) {
          next = record;
          break;
        }
      }
      if (next == null) break;
      attemptedVersions.add(_versionKey(next));

      // A retry visibly returns the row to pending while the attempt
      // is in flight; it is only marked failed if this exact version
      // is still current when the result lands.
      if (next.status == LogEntrySyncStatus.failed) {
        await _setStatusIfCurrent(next, LogEntrySyncStatus.pending);
      }
      // H1 dispatch-window re-check (the onboarding outbox's
      // E-condition 1 shape): sign-out may have begun during the
      // persist await above — do not dispatch a post into the
      // revoke/retain phase.
      if (signOutBegan() || (mayContinue != null && !mayContinue())) {
        return false;
      }
      // On the unattended create-only path never dispatch a row if the
      // queue owner changed or a concurrent operation has upgraded it
      // to a known server row while the status persist was in flight.
      final current = _records[next.entry.id];
      if (createsOnly && (!_matchesLoadedOwner(email) || current == null ||
          !_safeUnattendedCreate(current) ||
          _deletingIds.contains(next.entry.id))) {
        continue;
      }

      var ok = false;
      _inFlightIds.add(next.entry.id);
      try {
        ok = await backend.postLogEntries([next.entry]);
      } catch (_) {
        ok = false;
      } finally {
        _inFlightIds.remove(next.entry.id);
      }
      // H1: the POST above may have landed after sign-out began
      // (this run was abandoned at the caller's timeout while the
      // POST was on the wire). The retain decision is being made
      // against this queue RIGHT NOW, so the abandoned run must
      // not mutate it: skip both the removal and the failed-mark
      // persist. The record keeps its pre-post persisted state
      // (pending), so retention holds it and the same account's
      // next flush re-posts it — the entry upsert is idempotent,
      // so a POST that did land server-side is harmless to replay.
      if (signOutBegan() || (createsOnly && !_matchesLoadedOwner(email))) {
        return false;
      }
      if (ok) {
        // The cached sync pull predates this upsert; the next pull
        // must not resurrect the pre-push snapshot.
        backend.invalidateSyncPull();
      }
      if (ok) {
        await _removeIfCurrent(next);
      } else {
        await _setStatusIfCurrent(next, LogEntrySyncStatus.failed);
      }
    }
    return createsOnly ? !hasPendingCreates : _records.isEmpty;
  }

  String _versionKey(LogEntryOutboxRecord record) =>
      '${record.entry.id}:${jsonEncode(entryJson(record.entry))}:${record.serverKnown}';

  Future<void> _setStatusIfCurrent(
    LogEntryOutboxRecord attempted,
    LogEntrySyncStatus status,
  ) async {
    await _runLocked(() async {
      final current = _records[attempted.entry.id];
      if (current == null || _versionKey(current) != _versionKey(attempted)) {
        return;
      }
      final previous = current;
      _records[current.entry.id] = current.copyWith(status: status);
      if (!await _persistLocked()) {
        _records[current.entry.id] = previous;
        // Converge the disk to the restored in-memory state, so a
        // reload cannot resurrect the intermediate status.
        await _persistLocked();
      }
    });
    // Listeners are notified only after the persist resolves (see
    // stage): a screen must never render a state that is not yet
    // durable.
    notifyListeners();
  }

  Future<void> _removeIfCurrent(LogEntryOutboxRecord attempted) async {
    await _runLocked(() async {
      // The POST for [attempted] succeeded, so the server now holds
      // this row NO MATTER what the queue holds: record the
      // confirmation BEFORE the version check, never after it. A
      // newer version staged while the POST was in flight keeps its
      // queue slot (it still needs its own push), but its
      // classification upgrades below — the row exists server-side,
      // so a later delete must issue the server DELETE and a later
      // edit is an edit, not a create (Vera round-2 closure).
      _serverConfirmedIds.add(attempted.entry.id);
      final current = _records[attempted.entry.id];
      if (current == null) return;
      if (_versionKey(current) != _versionKey(attempted)) {
        if (!current.serverKnown) {
          _records[attempted.entry.id] =
              current.copyWith(serverKnown: true);
          // Best effort: the session set above already carries the
          // fact even if this persist fails.
          await _persistLocked();
        }
        return;
      }
      _records.remove(attempted.entry.id);
      if (!await _persistLocked()) {
        // The queue removal did not persist, but the push DID land:
        // the restored record carries the upgraded classification
        // so a reload cannot re-classify the row as local-only.
        _records[attempted.entry.id] =
            attempted.copyWith(serverKnown: true);
        // Converge the disk to the restored in-memory state.
        await _persistLocked();
      }
    });
    notifyListeners();
  }

  /// Snapshot only committed outbox state. A caller rebuilding a plan
  /// can run concurrently with a stage; the temporary in-memory map
  /// during a failing secure-store write is not proof a tap was saved.
  Future<List<QuickLogEntry>> durableEntriesForOwner(String? owner) =>
      _runLocked(() async =>
          _matchesLoadedOwner(owner) ? entries : const <QuickLogEntry>[],
          mutation: false);

  Future<List<QuickLogEntry>> mergeDurablyForOwner(
          List<QuickLogEntry> serverEntries, String? owner) =>
      _runLocked(() async =>
          _matchesLoadedOwner(owner) ? merge(serverEntries) : serverEntries,
          mutation: false);

  /// Overlays pending local versions over a server pull. The result
  /// is timestamp-descending, matching the History/Quick Log lists.
  List<QuickLogEntry> merge(List<QuickLogEntry> serverEntries) {
    if (_records.isEmpty) {
      final out = serverEntries.toList();
      out.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      return out;
    }
    final byId = <String, QuickLogEntry>{};
    for (final entry in serverEntries) {
      byId[entry.id] = entry;
    }
    for (final record in _records.values) {
      byId[record.entry.id] = record.entry;
    }
    final out = byId.values.toList();
    out.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return out;
  }

  /// Retains unconfirmed entries across a logout or a session
  /// expiry (F2), instead of wiping them.
  ///
  /// The blob is owner-bound: kept on disk untouched, its records
  /// restore and flush when the SAME account signs back in, and a
  /// DIFFERENT account's sign-in drops them via
  /// [clearIfOwnerMismatch] before they can render or push (the
  /// login wiring in main.dart) — the migraine store's owner-bound
  /// retention pattern. Returns true when entries were retained.
  /// When the queue is empty there is nothing to lose, so this
  /// falls through to the ordinary [clear] and returns false.
  Future<bool> retainUnconfirmed({String? ownerEmail}) async {
    // C-01 — the production call sites (logout, session expiry)
    // genuinely have no email: the session is already gone. With
    // nothing loaded in this process and no owner to bind, an
    // ownerless first load here could adopt an unowned blob and
    // the clear below would then wipe it. Leave memory and disk
    // exactly as they are and report not-retained: the blob
    // stays on disk, and the next owner-bound load or login
    // [clearIfOwnerMismatch] decides its fate under F3/foreign
    // semantics.
    if (!_loaded && ownerEmail == null) return false;
    await load(ownerEmail: ownerEmail);
    if (!_loaded) return false;
    if (_records.isEmpty) {
      await clear();
      return false;
    }
    return true;
  }

  Future<void> clear() async {
    await _runLocked(() async {
      _records.clear();
      _serverConfirmedIds.clear();
      _watchNoteReceipts.clear();
      _quarantinedRecords = const [];
      _idHighWater = 0;
      _ownerEmail = null;
      _loaded = true;
      notifyListeners();
    });
    // The blob delete runs OUTSIDE the lock. The lock's storage
    // rule (see the class doc): result-free operations — disk
    // reads and blob deletes — never park the queue, because a
    // channel future that cannot complete in the caller's async
    // zone would deadlock every later mutation behind them.
    // Result-BEARING persists are the deliberate exception: stage
    // and friends await their write inside the lock because the
    // caller must not be told "saved" before the blob is durable.
    // The delete is tracked so the next persist orders after it.
    _deleteBlobTracked();
  }

  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = normalizeEmail(email);
    if (expected == null) return false;
    if (!_loaded) {
      // C-01 — load BOUND to the expected owner, so an unowned
      // blob hits the F3 quarantine in [_applyLoadedBlobLocked]
      // (records preserved, blob kept) and a foreign blob is
      // dropped inside the load itself — never adopted ownerless
      // and then wiped by the enforcement below.
      await load(ownerEmail: expected);
      // A failed load (storage read threw) leaves the queue
      // unloaded: no owner action may be taken from that state.
      if (!_loaded) return false;
      // The bound load has already settled ownership (matching
      // owner, F3-quarantined unowned blob, or foreign blob
      // dropped and deleted by the load): its outcome stands.
      if (_ownerEmail == expected) return false;
    }
    // Already loaded (possibly by an earlier UNBOUND warm, e.g.
    // main.dart's session-read-failure path): enforcement routes
    // a populated unowned queue into the F3 quarantine and drops
    // only a genuinely foreign queue (see [_enforceLoadedOwner]).
    return _enforceLoadedOwner(expected);
  }
}
