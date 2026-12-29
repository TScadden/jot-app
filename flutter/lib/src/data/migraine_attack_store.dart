import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'coach_memory_store.dart';
import 'owner_slot.dart';

/// One migraine attack record — the Lab `MigraineAttack` fields,
/// ported to production's local-store shape.
///
/// LOCAL-ONLY (Juno condition 4): attack records are stored on device
/// and are NEVER synced. There is deliberately no sync flag and no
/// sync path for attack records in this port — carrying one over
/// would void Juno §G(1) and require a new review. The companion
/// Trends entry (see `migraine_trends.dart`) is the only synced
/// artifact, and it rides the existing entries sync.
class MigraineAttack {
  /// Local id: the attack's start timestamp in epoch ms, assigned at
  /// start. Unique because only one attack can be active at a time
  /// and starts are strictly ordered.
  final int id;
  final int startTimestamp;

  /// Null while the attack is running.
  final int? endTimestamp;

  /// Uppercase Lab values: NONE / VISUAL / SENSORY / SPEECH / MOTOR.
  final String auraPhase;
  final String medsTaken;

  /// 0 = unset (never a real rating — the founder's zero-value rule;
  /// Juno §E renders unset as "Peak pain not logged.").
  final int painPeak;

  /// 0 = unset (Juno §E renders unset as "Relief not rated.").
  final int reliefRating;

  final int? guidedInitialPain;
  final int? guidedEndTimestamp;
  final int? guidedReliefScore;
  final bool guidedAutoTimer;
  /// Only attacks started with the new auto-end option have a deadline.
  final int? guidedAutoEndAtMs;
  final bool guidedMedsReported;
  bool get isGuided => guidedInitialPain != null;

  /// 0.0 = not captured (never a real reading).
  final double pressureAtStartHpa;
  final int updatedAt;

  /// The Trends (Quick Log) entry id for this attack, generated ONCE
  /// when the attack first ends and reused for the details-form
  /// update — exactly one Trends entry per attack (Juno condition 3).
  /// GAP-18: a string sync id — legacy stored attacks carry an int,
  /// which [MigraineAttack.fromJson] converts to its numeric-string
  /// form; new attacks carry a random v4 UUID.
  final String? trendsEntryId;

  /// True when the end-time Trends entry write has not yet landed
  /// (e.g. the end happened offline). Retried on app start and on
  /// details-form save; the entry must land exactly once (the write
  /// upserts on the persisted [trendsEntryId]).
  final bool trendsEntryPending;

  const MigraineAttack({
    required this.id,
    required this.startTimestamp,
    this.endTimestamp,
    this.auraPhase = 'NONE',
    this.medsTaken = '',
    this.painPeak = 0,
    this.reliefRating = 0,
    this.guidedInitialPain,
    this.guidedEndTimestamp,
    this.guidedReliefScore,
    this.guidedAutoTimer = true,
    this.guidedAutoEndAtMs,
    this.guidedMedsReported = false,
    this.pressureAtStartHpa = 0.0,
    required this.updatedAt,
    this.trendsEntryId,
    this.trendsEntryPending = false,
  });

  bool get isActive => endTimestamp == null;

  /// Elapsed whole minutes at [nowMs] (or at the end, when ended).
  /// Always derived from timestamps — never accumulated ticks.
  int elapsedMinutes(int nowMs) {
    final deadline = guidedAutoEndAtMs;
    final liveEnd = deadline != null && deadline < nowMs ? deadline : nowMs;
    final end = endTimestamp ?? guidedEndTimestamp ?? liveEnd;
    final mins = (end - startTimestamp) ~/ 60000;
    return mins < 0 ? 0 : mins;
  }

  MigraineAttack copyWith({
    int? startTimestamp,
    int? endTimestamp,
    int? guidedEndTimestamp,
    int? guidedReliefScore,
    bool? guidedMedsReported,
    bool clearEndTimestamp = false,
    String? auraPhase,
    String? medsTaken,
    int? painPeak,
    int? reliefRating,
    double? pressureAtStartHpa,
    int? updatedAt,
    String? trendsEntryId,
    bool? trendsEntryPending,
  }) {
    return MigraineAttack(
      id: id,
      startTimestamp: startTimestamp ?? this.startTimestamp,
      endTimestamp:
          clearEndTimestamp ? null : (endTimestamp ?? this.endTimestamp),
      auraPhase: auraPhase ?? this.auraPhase,
      medsTaken: medsTaken ?? this.medsTaken,
      painPeak: painPeak ?? this.painPeak,
      reliefRating: reliefRating ?? this.reliefRating,
      guidedInitialPain: guidedInitialPain,
      guidedAutoTimer: guidedAutoTimer,
      guidedAutoEndAtMs: guidedAutoEndAtMs,
      guidedMedsReported: guidedMedsReported ?? this.guidedMedsReported,
      guidedEndTimestamp: guidedEndTimestamp ?? this.guidedEndTimestamp,
      guidedReliefScore: guidedReliefScore ?? this.guidedReliefScore,
      pressureAtStartHpa: pressureAtStartHpa ?? this.pressureAtStartHpa,
      updatedAt: updatedAt ?? this.updatedAt,
      trendsEntryId: trendsEntryId ?? this.trendsEntryId,
      trendsEntryPending: trendsEntryPending ?? this.trendsEntryPending,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'startTimestamp': startTimestamp,
        'endTimestamp': endTimestamp,
        'auraPhase': auraPhase,
        'medsTaken': medsTaken,
        'painPeak': painPeak,
        'reliefRating': reliefRating,
        if (isGuided) ...{
          'guidedInitialPain': guidedInitialPain,
          'guidedAutoTimer': guidedAutoTimer,
          if (guidedAutoEndAtMs != null) 'guidedAutoEndAtMs': guidedAutoEndAtMs,
          'guidedMedsReported': guidedMedsReported,
          'guidedEndTimestamp': guidedEndTimestamp,
          'guidedReliefScore': guidedReliefScore,
        },
        'pressureAtStartHpa': pressureAtStartHpa,
        'updatedAt': updatedAt,
        'trendsEntryId': trendsEntryId,
        'trendsEntryPending': trendsEntryPending,
      };

  static MigraineAttack? fromJson(Map<String, dynamic> j) {
    try {
      int asInt(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
      int? asIntOrNull(dynamic v) =>
          v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));
      // GAP-18: stored trends entry ids are ints in pre-GAP-18
      // blobs and UUID strings after; both read as the canonical
      // string sync id.
      String? asIdOrNull(dynamic v) =>
          v == null ? null : (v is num ? '${v.toInt()}' : '$v');
      final id = asInt(j['id']);
      final start = asInt(j['startTimestamp']);
      if (id == 0 || start == 0) return null;
      final deadline = asIntOrNull(j['guidedAutoEndAtMs']);
      return MigraineAttack(
        id: id,
        startTimestamp: start,
        endTimestamp: asIntOrNull(j['endTimestamp']),
        auraPhase: '${j['auraPhase'] ?? 'NONE'}',
        medsTaken: '${j['medsTaken'] ?? ''}',
        painPeak: asInt(j['painPeak']),
        reliefRating: asInt(j['reliefRating']),
        guidedInitialPain: asIntOrNull(j['guidedInitialPain']),
        guidedAutoTimer: j['guidedAutoTimer'] != false,
        guidedAutoEndAtMs: deadline != null && deadline > start ? deadline : null,
        guidedMedsReported: j['guidedMedsReported'] == true,
        guidedEndTimestamp: asIntOrNull(j['guidedEndTimestamp']),
        guidedReliefScore: asIntOrNull(j['guidedReliefScore']),
        pressureAtStartHpa: (j['pressureAtStartHpa'] as num?)?.toDouble() ??
            double.tryParse('${j['pressureAtStartHpa'] ?? ''}') ??
            0.0,
        updatedAt: asInt(j['updatedAt']),
        trendsEntryId: asIdOrNull(j['trendsEntryId']),
        trendsEntryPending: j['trendsEntryPending'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Local-only store for migraine attack records, following the
/// production store pattern (one JSON blob in flutter_secure_storage
/// — Android Keystore-backed EncryptedSharedPreferences, the same
/// store as [TodayPlanStore] / [OnboardingStore] — with injectable
/// read/write/delete for tests).
///
/// Blob shape: `{ownerEmail: String|null, attacks: [...],
/// activeAttackId: int|null}`. The active attack survives app
/// restart; elapsed is always recomputed from the stored start
/// timestamp.
///
/// Audit 4e (Oct 27, 2026): the blob is account-bound, mirroring
/// [CoachMemoryStore] — it carries its owner's normalized email,
/// logout / account deletion / session expiry clear it. A login by
/// a different owner never serves the previous account's records:
/// their blob, an in-progress attack included, is parked under that
/// account's own key and comes back with them (see [OwnerSlot]).
///
/// Never throws on reads / clears: storage failures degrade to
/// "no attacks" on reads, and writes surface as a thrown
/// [StateError] only from [save] so the controller can show
/// Juno's start-failure line (§F).
///
/// C-06a (pass-2 audit): a storage READ throw is NOT "no attacks."
/// [save] loads through the strict loader, which distinguishes a
/// read throw from an empty / corrupt / owner-mismatched blob, and
/// aborts with a [StateError] without writing — the store is
/// local-only, so upserting into a falsely-empty list and writing
/// the whole blob would erase the entire attack history with no
/// server copy to recover it from.
///
/// C-10: every read-modify-write ([save], [clear],
/// [clearIfOwnerMismatch]) runs through one serialized queue, so
/// concurrent operations execute load→write atomically in call
/// order and an earlier snapshot can never land after — and
/// revert — a later one.
class MigraineAttackStore {
  static const String storageKey = 'migraine_attacks_v1';

  /// The one shared instance lifecycle code and the controller act
  /// on (coach-style): [MigraineAttackStore.new] returns this, so
  /// the controller's default store and the wipe paths in
  /// `AccountActions` / `main.dart` share the same bound owner and
  /// the same storage IO (including test-injected IO).
  static final MigraineAttackStore instance =
      MigraineAttackStore._internal();

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) =>
          const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

  /// The account this instance is bound to (normalized), set by
  /// [clearIfOwnerMismatch]. Writes stamp it; a load whose blob
  /// carries a different stamp parks it instead of serving it. Null
  /// while unbound (no login has bound this instance yet).
  String? _boundOwner;

  /// An unstamped blob is discarded, never adopted: nothing says
  /// whose attacks it holds.
  late final OwnerSlot _slot = OwnerSlot(
    storageKey,
    () => (
      read: _read,
      write: _write,
      delete: _delete,
      snapshotFor: null,
      writeFenced: null,
      deleteFenced: null,
    ),
    adoptUnowned: false,
  );

  /// C-10 serialization: each read-modify-write operation is
  /// queued, so operations run one at a time, in call order, each
  /// completing its load→write before the next operation's load
  /// begins. An operation's error is delivered to its own caller
  /// and the queue continues with the next operation.
  ///
  /// The queue state is plain data (a list + a flag), NOT a stored
  /// tail future: a future's callbacks are scheduled in the zone
  /// that created the future, so a chain head created when this
  /// (singleton) store happened to be constructed inside a
  /// `testWidgets` FakeAsync zone (TodaySummaryCard's initState
  /// builds the production controller) could never complete once
  /// that zone was discarded — every later save/clear then hung
  /// behind it forever (the R35 logout-wipe timeouts).
  ///
  /// The drain must not be zone-capturable either (R70). The
  /// first queue version ran one long-lived async drain loop
  /// whose continuations belonged to whichever zone happened to
  /// START it: when that was a `testWidgets` FakeAsync zone (the
  /// unawaited login / session-expiry wipe calls in `main.dart`),
  /// the in-flight op's platform-channel storage IO could never
  /// complete in that zone — channel replies are delivered on the
  /// real event loop — so the loop parked on its first `await`
  /// with the draining flag stuck on and every later serialized
  /// op, including a real-zone account-clear wipe, queued forever
  /// (the r70 wiring test's 10-minute timeout). There is now NO
  /// loop at all: the queue advances one link at a time,
  /// completion-driven, and the queue advances from each link's
  /// own `finally`, synchronously within the execution's
  /// microtask chain — never from the completer's completion,
  /// whose propagation belongs to the completer's creation zone
  /// and would park in a caller's FakeAsync zone until pumped.
  ///
  /// Each link's EXECUTION zone is chosen by the storage it will
  /// hit, because the two kinds complete on different clocks:
  ///
  ///  * the default platform-channel storage (production, and
  ///    any test that does not inject storage) can only complete
  ///    on the real event loop, so the link executes in
  ///    [Zone.root] no matter which zone enqueued it — a
  ///    FakeAsync-started link then progresses as soon as the
  ///    real loop turns (e.g. a later `tester.runAsync`), instead
  ///    of wedging the queue;
  ///  * test-injected in-memory storage ([withStorage] /
  ///    [debugSetStore]) completes in whatever zone calls it, and
  ///    widget tests that await a wipe under pure FakeAsync
  ///    pumping (`pumpAndSettle`, no `runAsync`) can only observe
  ///    completion if the link executes in the enqueueing zone —
  ///    root-zone microtasks never drain while a FakeAsync test
  ///    pumps (verified empirically) — so injected links execute
  ///    in the zone that enqueued them, exactly as the original
  ///    queue did.
  ///
  /// In production storage is never injected and every caller
  /// already shares the root zone, so production links always
  /// execute in Zone.root — the app's only zone — either way.
  ///
  /// Each link's completer is deliberately created in the
  /// CALLER's zone (and completed from the execution):
  /// a root-created completer's error is reported as an
  /// unhandled Zone.root exception even when a caller in a child
  /// zone handles it (verified empirically against this test
  /// suite — it kills the flutter_test subprocess and every test
  /// in the file reports "did not complete"), while a
  /// caller-created completer delivers its error to the caller's
  /// own handlers exactly as a direct call would. Callers'
  /// `await`s and listeners thus run in their own zones with
  /// identical semantics, and an op's error is delivered only to
  /// its own caller. In production every caller already shares
  /// the root zone, so none of this changes production behavior.
  final List<void Function()> _opQueue = [];
  bool _opDraining = false;

  /// True once storage has been replaced through [withStorage]
  /// or [debugSetStore] (tests only): the injected functions are
  /// plain in-memory closures. False while the store runs on its
  /// default platform-channel storage. Selects each queue link's
  /// execution zone — see the queue comment above.
  bool _storageInjected = false;

  Future<T> _serialized<T>(Future<T> Function() op) {
    final completer = Completer<T>();
    final enqueueZone = Zone.current;
    // Execution zone (see the queue comment above): device
    // storage runs in Zone.root; injected storage runs in the
    // zone that enqueued the op.
    final execZone = _storageInjected ? enqueueZone : Zone.root;
    _opQueue.add(() {
      // One queue link. The returned future is error-guarded:
      // the body cannot throw (op errors are caught and
      // re-delivered through [completer]), and the guard makes
      // sure no error can ever surface as unhandled in the
      // execution zone.
      execZone.run<Future<void>>(() async {
        try {
          completer.complete(await op());
        } catch (e, st) {
          if (!completer.isCompleted) completer.completeError(e, st);
        } finally {
          // Advance synchronously within the execution's own
          // microtask chain: clear the flag and start the next
          // link, if any. No `await` intervenes, so no enqueue
          // can slip between "queue seen empty" and "flag
          // cleared" — and a caller whose `await` resumes and
          // immediately enqueues the next op (the controller's
          // sequential saves) always finds the flag already
          // cleared or the queue already advanced.
          _opDraining = false;
          _kickOps();
        }
      }).ignore();
    });
    _kickOps();
    return completer.future;
  }

  /// Starts the head link if the queue is idle. The link closure
  /// itself performs the execution in its chosen zone (see
  /// [_serialized]).
  void _kickOps() {
    if (_opDraining || _opQueue.isEmpty) return;
    _opDraining = true;
    final link = _opQueue.removeAt(0);
    link();
  }

  /// The shared instance (see [instance]).
  factory MigraineAttackStore() => instance;

  MigraineAttackStore._internal();

  MigraineAttackStore._(this._read, this._write, this._delete);

  static String? _normalizeEmail(String? email) =>
      CoachMemoryStore.normalizeEmail(email);

  @visibleForTesting
  factory MigraineAttackStore.withStorage({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) =>
      MigraineAttackStore._(
        read,
        write,
        delete ??
            (key) async {
              await write(key, '');
            },
      ).._storageInjected = true;

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
    _slot.debugStorageReplaced();
    _storageInjected = true;
  }

  /// Read-path loader: never throws (class doc) — any failure,
  /// including a storage read throw, degrades to "no attacks" for
  /// READERS. Mutations must NOT use this loader (C-06a): see
  /// [_loadBlobStrict].
  Future<({List<MigraineAttack> attacks, int? activeId})> _loadBlob() async {
    try {
      return await _loadBlobStrict();
    } catch (_) {
      return (attacks: <MigraineAttack>[], activeId: null);
    }
  }

  /// Strict loader for read-modify-write mutations: a storage READ
  /// throw propagates to the caller, while an empty blob and a
  /// corrupt blob still resolve to the empty record exactly as the
  /// read path has always treated them (C-06a). Another account's
  /// blob is parked and the bound account's own is loaded; if it
  /// cannot be parked this throws, so a save never overwrites it.
  Future<({List<MigraineAttack> attacks, int? activeId})>
      _loadBlobStrict() async {
    final raw = await _read(storageKey);
    if (raw == null || raw.isEmpty) {
      return (attacks: <MigraineAttack>[], activeId: null);
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return (attacks: <MigraineAttack>[], activeId: null);
    }
    if (decoded is! Map<String, dynamic>) {
      return (attacks: <MigraineAttack>[], activeId: null);
    }
    Map<String, dynamic> blob = decoded;
    {
      // Load enforcement (audit 4e): a stamped blob served to a
      // differently-bound instance is another account's data —
      // park it and serve the bound account's own. When unbound,
      // serve: the stamp's owner is the only account whose session
      // could have written it, and every path into a different
      // account binds first (login/register owner-mismatch, or a
      // wipe).
      final stamp = _normalizeEmail(blob['ownerEmail']?.toString());
      final bound = _boundOwner;
      if (stamp != null && bound != null && stamp != bound) {
        final record = await _slot.claim(bound);
        if (record == null) {
          throw StateError("Another account's attacks could not be parked");
        }
        final own = OwnerSlot.decode(record.value);
        if (own == null || bound != _boundOwner) {
          return (attacks: <MigraineAttack>[], activeId: null);
        }
        blob = own;
      }
      final attacks = <MigraineAttack>[];
      final rawList = blob['attacks'];
      if (rawList is List) {
        for (final row in rawList) {
          if (row is Map<String, dynamic>) {
            final a = MigraineAttack.fromJson(row);
            if (a != null) attacks.add(a);
          }
        }
      }
      final activeRaw = blob['activeAttackId'];
      final activeId =
          activeRaw is num ? activeRaw.toInt() : int.tryParse('$activeRaw');
      return (attacks: attacks, activeId: activeId);
    }
  }

  Future<void> _writeBlob(List<MigraineAttack> attacks, int? activeId) async {
    // Owner stamp (audit 4e): the bound owner when known; when
    // unbound, preserve any existing stamp — a write must never
    // erase the stamp that binds the blob to its account.
    var stamp = _boundOwner;
    if (stamp == null) {
      // C-06a: a throw from this stamp-preservation re-read must
      // abort the write (the caller, save, surfaces it as a
      // StateError) — proceeding would write the blob back with a
      // null stamp, and the next login would wipe it as unstamped
      // legacy data. A corrupt existing blob still decodes to a
      // null stamp and the write proceeds, as before.
      final raw = await _read(storageKey);
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            stamp = _normalizeEmail(decoded['ownerEmail']?.toString());
          }
        } catch (_) {}
      }
    }
    final blob = jsonEncode({
      'ownerEmail': stamp,
      'attacks': attacks.map((a) => a.toJson()).toList(),
      'activeAttackId': activeId,
    });
    await _write(storageKey, blob);
  }

  /// All attacks, newest first.
  Future<List<MigraineAttack>> loadAll() async {
    final blob = await _loadBlob();
    final list = blob.attacks.toList()
      ..sort((a, b) => b.startTimestamp.compareTo(a.startTimestamp));
    return list;
  }

  /// The running attack, if any: the blob's active id when it still
  /// names a running attack, otherwise the newest running row (Lab
  /// `getActiveAttack` fallback semantics).
  Future<MigraineAttack?> loadActive() async {
    final blob = await _loadBlob();
    if (blob.activeId != null) {
      for (final a in blob.attacks) {
        if (a.id == blob.activeId && a.isActive) return a;
      }
    }
    MigraineAttack? latest;
    for (final a in blob.attacks) {
      if (a.isActive &&
          (latest == null || a.startTimestamp > latest.startTimestamp)) {
        latest = a;
      }
    }
    return latest;
  }

  Future<MigraineAttack?> loadById(int id) async {
    final blob = await _loadBlob();
    for (final a in blob.attacks) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// Upserts [attack] and moves the active pointer: a running attack
  /// becomes the active one; an ended attack clears the pointer when
  /// it names this attack.
  ///
  /// C-06a: when the load read THROWS, the save aborts — nothing is
  /// written — and the failure surfaces as a [StateError] (the
  /// error path the class doc promises), instead of upserting into
  /// a falsely-empty list and overwriting the whole local-only
  /// history. C-10: the whole load→write runs inside the
  /// serialization queue, atomically with respect to other saves.
  int _ownerRevision = 0;
  int get ownerRevision => _ownerRevision;

  Future<void> save(MigraineAttack attack, {int? ownerRevision}) => _serialized(() async {
        try {
          if (ownerRevision != null && ownerRevision != _ownerRevision) {
            throw StateError('Migraine owner changed');
          }
          final blob = await _loadBlobStrict();
          final attacks = blob.attacks.toList();
          final idx = attacks.indexWhere((a) => a.id == attack.id);
          if (idx >= 0) {
            attacks[idx] = attack;
          } else {
            attacks.add(attack);
          }
          var activeId = blob.activeId;
          if (attack.isActive) {
            activeId = attack.id;
          } else if (activeId == attack.id) {
            activeId = null;
          }
          if (ownerRevision != null && ownerRevision != _ownerRevision) {
            throw StateError('Migraine owner changed');
          }
          await _writeBlob(attacks, activeId);
        } on StateError {
          rethrow;
        } catch (e) {
          throw StateError(
              'MigraineAttackStore.save aborted: storage failure ($e)');
        }
      });

  /// Drops the active account's blob and unbinds the owner; other
  /// accounts' parked blobs stay. Called on
  /// logout / account deletion (via `AccountActions`) and on
  /// session expiry (via `main.dart`), exactly like the other
  /// account-bound stores. Never throws.
  Future<void> clear() {
    _ownerRevision++;
    return _serialized(_clearInternal);
  }

  Future<void> _clearInternal() async {
    final departing = _boundOwner;
    _boundOwner = null;
    await _slot.release(departing);
  }

  /// Login/register ownership enforcement, mirroring
  /// [CoachMemoryStore.clearIfOwnerMismatch]: binds this instance
  /// to [email] and brings back that account's parked blob. A blob
  /// stamped for a different account is parked for it; one with no
  /// stamp at all is wiped (coach semantics: no recorded account →
  /// wipe; unstamped legacy blobs predate audit 4e). Returns true
  /// when a blob left the active key.
  /// A null/blank [email] binds nothing and wipes nothing.
  /// Never throws.
  Future<bool> clearIfOwnerMismatch(String? email) {
    final expected = _normalizeEmail(email);
    if (expected == null) return Future.value(false);
    if (_boundOwner != expected) _ownerRevision++;
    // Serialized with saves (C-10): a login-time claim must not
    // interleave with an in-flight save's load→write.
    return _serialized(() async {
      try {
        final raw = await _read(storageKey);
        final SlotRecord known = (value: raw, fence: null);
        if (raw == null || raw.isEmpty) {
          _boundOwner = expected;
          await _slot.claim(expected, known: known);
          return false;
        }
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          _boundOwner = expected;
          await _slot.claim(expected, known: known);
          return true;
        }
        final owner = _normalizeEmail(decoded['ownerEmail']?.toString());
        if (owner == expected) {
          _boundOwner = expected;
          return false;
        }
        _boundOwner = expected;
        await _slot.claim(expected, known: known);
        return true;
      } catch (_) {
        return false;
      }
    });
  }
}
