import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/owner_slot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/widget_sync.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

typedef HomeRingReading = ({int? value, bool canonical});

/// Round 16 — stale-while-revalidate cache for the home screen's numbers
/// (vitals strip + streak pills).
///
/// Founder's complaint: after the initial count-up, switching tabs and
/// coming back flashed empty numbers for a second while the data
/// reloaded. Now the last-known numbers render instantly on every mount
/// and the refresh runs in the background, swapping in silently when it
/// differs.
///
/// Two layers:
/// - **Memory** (process lifetime): synchronous first-frame render on
///   tab switches. Outlives the `HomeScreen` widget, which is disposed
///   on every tab switch.
/// - **Disk** (encrypted file cache, one JSON blob): cold starts show
///   last-known numbers instead of "--" everywhere. Warmed before the
///   first frame in `main()` via [warmFromDisk].
///
/// Staleness policy (documented choice):
/// - Vitals are date-bound ("today's" metrics): the cached vitals apply
///   only when they were fetched on the device-local calendar day. A new
///   day drops them and the fresh load runs as usual.
/// - Streaks move slowly: cached streaks apply for up to
///   [streakMaxAge] (7 days), then drop. The background refresh corrects
///   them within seconds anyway. Streak freshness is judged on the
///   streak's OWN fetch stamp (`streakFetchedAt`, C-02c) — never on
///   the vitals stamp, which vitals/log-count applies re-stamp
///   without refreshing the streak.
///
/// The *absence* of data is cached too: a completed load that found no
/// data (e.g. Health Connect not connected) marks the section loaded, so
/// the UI shows "--" instantly instead of a loading shimmer.
///
/// Honest-states rule holds: the cache only ever holds real values from
/// the last completed load. A failed refresh keeps the old cache; it
/// never invents numbers.
///
/// Privacy (Juno-reviewed): cached health values live in the
/// encrypted file cache — AES-256-GCM encrypted records whose data
/// key sits in Android Keystore-backed secure storage, the same
/// encrypted-at-rest protection as the auth session (see
/// `session_store.dart` and `encrypted_file_cache.dart`). The values
/// are the user's own on-device data (already readable by any code
/// in this process) and this cache adds no new transmission path.
///
/// Account binding (Round 19c fix, Vera BLOCKING 1 — parity with
/// [QuickLogCache]): the snapshot is owned by exactly one account.
/// The owner's session email is stored in the disk blob
/// (`ownerEmail`) and in memory; whenever the cached owner differs
/// from the current session account, [warmFromDisk] and the
/// login-success hook ([clearIfOwnerMismatch], called from
/// `main.dart`) drop the snapshot from memory, park its blob on disk
/// for its owner and bring back the current account's (see
/// [OwnerSlot]). A blob an earlier build wrote without an owner is
/// adopted by the first known account; one this build wrote without
/// an owner is dropped as soon as a current account is known.
class HomeDataCache {
  /// Disk key for the JSON blob.
  static const String storageKey = 'home_data_cache_v1';

  /// Streak cache max age. Vitals additionally require "fetched today".
  static const Duration streakMaxAge = Duration(days: 7);

  static final HomeDataCache instance = HomeDataCache._internal();
  HomeDataCache._internal();

  // CountUpGate-style injectable storage: unit tests pass in-memory
  // fakes so no test touches platform channels.
  Future<String?> Function(String key) _read =
      (key) => EncryptedFileCache.instance.read(key);
  Future<void> Function(String key, String value) _write =
      (key, value) => EncryptedFileCache.instance.write(key, value);
  Future<void> Function(String key) _delete =
      (key) => EncryptedFileCache.instance.delete(key);

  /// Generation fencing over the disk blob, mirroring
  /// HealthHistoryStore (Dec 25, 2026 hotfix): warm takes the
  /// payload and its fence from ONE cache snapshot, persist
  /// commits through the fenced write with that fence, so a
  /// persist built from pre-wipe state in another engine (or
  /// this one) is refused after a logout/account-switch delete
  /// instead of resurrecting the wiped blob. Injected test
  /// stores have no fence concept: debugSetStore nulls the seams
  /// and persist uses the plain write exactly as before.
  Future<({String? value, CacheFence fence})?> Function(String key)?
      _snapshotFor =
      (key) => EncryptedFileCache.instance.readSnapshot(key);
  Future<CacheFence?> Function(String key, String value, CacheFence fence)?
      _writeFenced = (key, value, fence) =>
          EncryptedFileCache.instance.writeFenced(key, value, fence);
  Future<CacheFence?> Function(String key, CacheFence fence)? _deleteFenced =
      (key, fence) => EncryptedFileCache.instance.deleteFenced(key, fence);
  CacheFence _diskFence = const CacheFence.absent();

  /// Re-snapshots the disk fence after THIS cache's own delete,
  /// so its next persist carries the post-delete fence instead of
  /// being refused as a stranger's stale write. The fence is
  /// adopted ONLY when the snapshot shows the post-delete state
  /// (no value): if another engine committed after our delete,
  /// that commit's fence is NOT adopted — the stale fence stays,
  /// and the next persist is refused until a warm validates the
  /// new state.
  Future<void> _refreshFenceAfterDelete() async {
    final s = _snapshotFor;
    if (s == null) return;
    try {
      final snap = await s(storageKey);
      // An empty record is a deleted one (see OwnerSlot.release).
      if (snap != null && (snap.value ?? '').isEmpty) _diskFence = snap.fence;
    } catch (_) {}
  }

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
    Future<({String? value, CacheFence fence})?> Function(String key)?
        snapshotFor,
    Future<CacheFence?> Function(String key, String value, CacheFence fence)?
        writeFenced,
    Future<CacheFence?> Function(String key, CacheFence fence)? deleteFenced,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
    _snapshotFor = snapshotFor;
    _writeFenced = writeFenced;
    _deleteFenced = deleteFenced;
    _slot.debugStorageReplaced();
    _settling = null;
  }

  late final OwnerSlot _slot = OwnerSlot(
    storageKey,
    () => (
      read: _read,
      write: _write,
      delete: _delete,
      snapshotFor: _snapshotFor,
      writeFenced: _writeFenced,
      deleteFenced: _deleteFenced,
    ),
  );

  Future<void>? _settling;

  /// Whether memory holds an earlier build's blob that recorded no
  /// owner. The first known account adopts it.
  bool _unownedIsLegacy = false;

  /// Parks any other account's blob, makes [owner] the active account
  /// on disk and, with [load], fills the sections memory does not hold
  /// from [owner]'s own blob. [known] is the slot's content when the
  /// caller just read it.
  Future<void> _settle(String owner,
      {SlotRecord? known, bool load = true, DateTime? at}) {
    late final Future<void> run;
    run = _settleNow(owner, known, load, at).whenComplete(() {
      if (identical(_settling, run)) _settling = null;
    });
    return _settling = run;
  }

  Future<void> _settleNow(
      String owner, SlotRecord? known, bool load, DateTime? at) async {
    final generation = _ringGeneration;
    final record = await _slot.claim(owner, known: known);
    if (record == null ||
        generation != _ringGeneration ||
        _ownerEmail != owner) {
      return;
    }
    final fence = record.fence;
    // The fence we passed in, handed back, is no news: a refresh may
    // have replaced it meanwhile.
    if (fence != null && !identical(fence, known?.fence)) _diskFence = fence;
    final map = load ? OwnerSlot.decode(record.value) : null;
    if (map == null) return;
    try {
      _applyDiskMap(map, at ?? DateTime.now());
    } catch (_) {
      // Malformed blob (wrong types): start empty.
    }
  }

  /// The account change to wait for before saving, or null when the
  /// slot already belongs to the bound account.
  Future<void>? _pendingSettle() {
    final running = _settling;
    if (running != null) return running;
    final owner = _ownerEmail;
    if (!_warmed || owner == null) return null;
    if (_slot.unsettled) return _settle(owner);
    if (!_slot.disposable) return null;
    // Our own fence, not a fresh one: if another engine committed since
    // this cache last read the slot, its commit is not ours to replace.
    return _settle(owner,
        known: _snapshotFor == null
            ? null
            : (value: null, fence: _diskFence));
  }

  @visibleForTesting
  void debugReset() {
    _slot.debugReset();
    _resetMemory();
  }

  void _resetMemory() {
    _ringGeneration++;
    _settling = null;
    _unownedIsLegacy = false;
    _ringDate = null;
    _ringReadings.clear();
    _vitals = null;
    _vitalsLoaded = false;
    _currentStreak = null;
    _bestStreak = null;
    _streakLoaded = false;
    _fetchedAt = null;
    _streakFetchedAt = null;
    _counters = const [];
    _countersLoaded = false;
    _countersFetchedAt = null;
    _ownerEmail = null;
    _expectedOwnerEmail = null;
    _warmed = false;
    _diskFence = const CacheFence.absent();
  }

  /// The session account an owner-bound warm has been ATTEMPTED for
  /// (recorded by [warmFromDisk] before its storage read, so the
  /// expectation survives a read failure). [persist]'s ensure-warm
  /// retry reuses it: without it, the retry would be unbound and
  /// could adopt a FOREIGN account's blob in exactly the failed-warm
  /// window the C-02b gate exists for (Vera PR #65 D1). Cleared by
  /// [_resetMemory] alongside the owner binding itself.
  String? _expectedOwnerEmail;

  /// C-02b (PR #44 warm gate, ported from HealthHistoryStore) —
  /// whether a disk warm has SUCCEEDED in this process. A warm whose
  /// storage READ throws leaves this false, and [persist] no-ops
  /// while it is false: the in-memory image may be a partial apply
  /// over a perfectly valid on-disk blob it never loaded, and
  /// writing it would erase the unwarmed sections (counters, owner)
  /// from that blob. [clear] re-arms writes explicitly (it marks
  /// the cache warmed over an authoritative-empty memory).
  bool _warmed = false;

  /// The account this snapshot belongs to (normalized session email),
  /// or null when no load has ever been bound to an account.
  String? _ownerEmail;
  String? get ownerEmail => _ownerEmail;

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// Binds the (possibly empty) cache to [email] without dropping
  /// data. Used after [clearIfOwnerMismatch] has already enforced
  /// ownership, and by loads that carry the session email.
  void bindToAccount(String? email) {
    final normalized = _normalizeEmail(email);
    if (normalized != null) _ownerEmail = normalized;
  }

  /// Login-success / warm-time ownership enforcement (Vera BLOCKING
  /// 1, parity with QuickLogCache). If the cached snapshot belongs
  /// to a different account than [email] — or carries unowned data
  /// this build wrote — memory is wiped synchronously and true is
  /// returned; the other account's blob is parked on disk and
  /// [email]'s own comes back. The new account is bound either way,
  /// so the next load stamps its data with the new owner. A matching
  /// owner, an empty unowned cache, or an earlier build's unowned
  /// data (adopted) keeps everything and returns false. Never throws.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    if (_ownerEmail == expected) {
      final pending = _pendingSettle();
      if (pending != null) await pending;
      return false;
    }
    final adoptsLegacy = _unownedIsLegacy && _hasLoaded;
    if (_ownerEmail == null && (!_hasLoaded || adoptsLegacy)) {
      _ownerEmail = expected;
      _unownedIsLegacy = false;
      final settle = adoptsLegacy
          ? _settle(expected, load: false)
          : _pendingSettle();
      if (settle != null) await settle;
      return false;
    }
    _resetMemory();
    _ownerEmail = expected;
    _warmed = true;
    // The widget must never keep the previous account's numbers.
    unawaited(WidgetSync.clear());
    await _settle(expected);
    return true;
  }

  // Owner/date-qualified ring records, separate from legacy active calories.
  int _ringGeneration = 0;
  int get ringGeneration => _ringGeneration;
  String? _ringDate;
  final _ringReadings = <SnapshotMetric, HomeRingReading>{};

  HomeRingReading? peekRing(SnapshotMetric metric, String date, String? owner) {
    final email = _normalizeEmail(owner);
    if (email == null || email != _ownerEmail || date != _ringDate) return null;
    return _ringReadings[metric];
  }

  void applyRing(SnapshotMetric metric, String date, String? owner,
      int generation, HomeRingReading reading) {
    final email = _normalizeEmail(owner);
    if ((metric != SnapshotMetric.calories && metric != SnapshotMetric.hrSpikes) ||
        generation != _ringGeneration ||
        email == null ||
        email != (_ownerEmail ?? _expectedOwnerEmail) ||
        date != _dayString(DateTime.now())) {
      return;
    }
    final previous = peekRing(metric, date, owner);
    if (!reading.canonical &&
        (reading.value == null ||
            (previous?.canonical == true && previous?.value != null))) {
      return;
    }
    _ownerEmail = email;
    if (date != _ringDate) {
      _ringDate = date;
      _ringReadings.clear();
    }
    if (previous == reading) return;
    _ringReadings[metric] = reading;
    unawaited(persist(publishWidget: false));
  }

  TodayVitals? _vitals;
  bool _vitalsLoaded = false;
  int? _currentStreak;
  int? _bestStreak;
  bool _streakLoaded = false;
  DateTime? _fetchedAt;

  /// C-02c — when the STREAK section itself was last fetched.
  /// Split from [_fetchedAt] (now the vitals stamp only): before
  /// the split, every vitals/log-count apply re-stamped the shared
  /// stamp and kept an arbitrarily old streak "fresh" forever.
  /// Persisted as its own blob field; see [_applyDiskMap] for the
  /// legacy-blob migration rule.
  DateTime? _streakFetchedAt;

  // ── Round 34: event counters ─────────────────────────────────────
  /// The ACTIVE counters from the last completed profile pull, in
  /// Settings list order. The day counts are NOT cached — they are
  /// recomputed from [EventCounterItem.targetDate] at render time,
  /// so a cached counter can never show a stale day count across a
  /// local-midnight rollover.
  List<EventCounterItem> _counters = const [];
  bool _countersLoaded = false;
  DateTime? _countersFetchedAt;

  /// Counters cache max age (same policy as streaks: the values move
  /// slowly — they change only when the user edits Settings — and the
  /// background refresh corrects them within seconds anyway).
  static const Duration countersMaxAge = Duration(days: 7);

  /// Synchronous first-frame snapshot for `HomeScreen.initState`.
  ///
  /// A section with its loaded flag false means "no cache" — the caller
  /// shows its normal loading state. Loaded-but-null values mean
  /// "loaded, honestly empty" — the caller shows "--" instantly.
  ///
  /// Juno (round 16): the staleness policy is enforced here too, not
  /// just on the disk path — if the process lives past local midnight,
  /// yesterday's in-memory vitals must not seed a remount.
  HomeCacheSnapshot get snapshot {
    final now = DateTime.now();
    final vitalsFresh = _vitalsLoaded &&
        _fetchedAt != null &&
        _dayString(_fetchedAt!) == _dayString(now);
    final streakFresh = _streakLoaded &&
        _streakFetchedAt != null &&
        now.difference(_streakFetchedAt!).abs() <= streakMaxAge;
    final countersFresh = _countersLoaded &&
        _countersFetchedAt != null &&
        now.difference(_countersFetchedAt!).abs() <= countersMaxAge;
    return HomeCacheSnapshot(
      vitals: vitalsFresh ? _vitals : null,
      vitalsLoaded: vitalsFresh,
      currentStreak: streakFresh ? _currentStreak : null,
      bestStreak: streakFresh ? _bestStreak : null,
      streakLoaded: streakFresh,
      counters: countersFresh ? _counters : const [],
      countersLoaded: countersFresh,
      ownerEmail: _ownerEmail,
    );
  }

  /// Wipes memory and the active account's blob on disk (logout /
  /// account deletion — privacy §5 promises users can purge all
  /// personal and health data on request). Other accounts' parked
  /// blobs stay. Never throws.
  Future<void> clear() async {
    final departing = _ownerEmail ?? _expectedOwnerEmail;
    // Without a completed warm nothing proves whose blob the slot holds.
    final verify = !_warmed;
    _resetMemory();
    _warmed = true; // memory is authoritative-empty until next write
    await _slot.release(departing, verify: verify);
    await _refreshFenceAfterDelete();
    // Round 50 — every cache clear is also a widget clear: logout,
    // account delete, and session expiry all funnel through here
    // (an owner mismatch clears it itself), and the home-screen widget must never keep a
    // signed-out (or previous) account's numbers. Fire-and-forget;
    // WidgetSync never throws.
    unawaited(WidgetSync.clear());
  }

  /// Stores a completed vitals load (the repository never throws, so
  /// every return is an honest result — including all-null biometrics
  /// when Health Connect isn't connected). Returns true when the
  /// in-memory snapshot changed.
  bool applyVitals(TodayVitals vitals,
      {DateTime? now, String? ownerEmail}) {
    final at = now ?? DateTime.now();
    final previous = _vitals;
    final sameDay = _fetchedAt != null && _dayString(_fetchedAt!) == _dayString(at);
    final expected = ownerEmail?.trim().toLowerCase();
    final sameOwner = expected == null || expected == _ownerEmail;
    final next = !vitals.logCountKnown && sameDay && sameOwner && previous?.logCountKnown == true
        ? TodayVitals(heartRate: vitals.heartRate, activeCalories: vitals.activeCalories,
            sleepMinutes: vitals.sleepMinutes, logCountToday: previous!.logCountToday,
            coreReadWedged: vitals.coreReadWedged)
        : vitals;
    final changed = !_vitalsLoaded || !_vitalsEqual(_vitals, next);
    _vitals = next;
    _vitalsLoaded = true;
    _fetchedAt = at;
    bindToAccount(ownerEmail);
    return changed;
  }

  /// Round 59 — mirrors a JUST-CREATED entry's effect on today's
  /// log count into the snapshot, preserving every other vitals
  /// field, so the caller can [persist] (which pushes the widget)
  /// and the strip + widget move the moment an entry is created —
  /// not whenever Home next happens to reload.
  ///
  /// Why this exists: entry creation lives OUTSIDE Home (Quick Log's
  /// save / re-log, History's repeat / delete). Those paths updated
  /// only [QuickLogCache]; the Home snapshot kept the count from its
  /// last full load, and the widget kept showing it (founder,
  /// Round 58 phone test: strip 7 after a Home reload, widget 1).
  ///
  /// Staleness guard (same policy as [snapshot]): the preserved
  /// biometrics are carried over ONLY when the cached vitals are
  /// from today — a process living past local midnight must not
  /// resurrect yesterday's heart rate / calories / sleep as today's
  /// by re-stamping them. Stale or absent vitals seed a count-only
  /// vitals section (biometrics honestly null → "--"), which the
  /// next Home load replaces wholesale via [applyVitals].
  /// Returns true when the in-memory snapshot changed.
  bool applyLogCountToday(int count, {DateTime? now}) {
    final at = now ?? DateTime.now();
    final vitalsFresh = _vitalsLoaded &&
        _fetchedAt != null &&
        _dayString(_fetchedAt!) == _dayString(at);
    final base = vitalsFresh ? _vitals : null;
    final next = TodayVitals(
      heartRate: base?.heartRate,
      activeCalories: base?.activeCalories,
      sleepMinutes: base?.sleepMinutes,
      logCountToday: count,
    );
    final changed = !vitalsFresh || !_vitalsEqual(_vitals, next);
    _vitals = next;
    _vitalsLoaded = true;
    _fetchedAt = at;
    return changed;
  }

  /// Stores a completed streak load. Nulls are honest for a
  /// CONFIRMED-empty load (the pull succeeded and the profile holds
  /// no streak) and are cached as "loaded, empty" — but a FAILED
  /// pull must never reach this method at all (C-02a): the caller
  /// checks the load's success bit and skips the apply on failure,
  /// so the previously cached streak stands. Returns true when
  /// the in-memory snapshot changed.
  ///
  /// Stamps ONLY the streak's own [_streakFetchedAt] (C-02c) —
  /// never the vitals stamp [_fetchedAt].
  bool applyStreak(int? current, int? best,
      {DateTime? now, String? ownerEmail}) {
    final changed = !_streakLoaded ||
        _currentStreak != current ||
        _bestStreak != best;
    _currentStreak = current;
    _bestStreak = best;
    _streakLoaded = true;
    _streakFetchedAt = now ?? DateTime.now();
    bindToAccount(ownerEmail);
    return changed;
  }

  /// Stores a completed counters load (the ACTIVE counters only —
  /// the caller filters archived out via [activeEventCounters], so
  /// an archived counter is never persisted or rendered). An empty
  /// list is an honest completed load ("no active counters") and is
  /// cached as loaded. Returns true when the snapshot changed.
  bool applyCounters(List<EventCounterItem> counters,
      {DateTime? now, String? ownerEmail}) {
    final changed = !_countersLoaded || !_countersEqual(_counters, counters);
    _counters = List<EventCounterItem>.unmodifiable(counters);
    _countersLoaded = true;
    _countersFetchedAt = now ?? DateTime.now();
    bindToAccount(ownerEmail);
    return changed;
  }

  static bool _countersEqual(
      List<EventCounterItem> a, List<EventCounterItem> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Persists the current memory state to disk. No-op when nothing has
  /// ever loaded. Never throws — storage failures keep the memory
  /// cache and are silently dropped.
  ///
  /// C-02b warm gate (PR #44 pattern): a no-op until a disk warm has
  /// SUCCEEDED in this process. [persist] first ensures that warm
  /// itself (the [_ensureWarmed] idiom from HealthHistoryStore, so
  /// callers that never warm cannot write blind either): the warm
  /// adopts any sections the caller did not apply, and only then is
  /// the whole-blob write safe. When the warm's storage read throws,
  /// the cache stays unwarmed and this write is dropped — the
  /// on-disk blob (counters, owner, unwarmed sections) survives
  /// untouched until a later warm succeeds.
  ///
  /// The ensured warm is OWNER-AWARE (Vera PR #65 D1): it reuses the
  /// owner recorded by the last attempted owner-bound warm
  /// ([_expectedOwnerEmail], falling back to the in-memory
  /// [_ownerEmail] binding), so a healed read that finds a FOREIGN
  /// blob takes the reset+park branch — never adoption. After such
  /// a reset only the bound account's own sections can be loaded, so
  /// the write below is re-gated on a section still being loaded:
  /// persist never writes an empty (or mixed) blob.
  bool get _hasLoaded =>
      _vitalsLoaded || _streakLoaded || _countersLoaded || _ringReadings.isNotEmpty;

  Future<void> persist({bool publishWidget = true}) async {
    if (!_hasLoaded) return;
    if (!_warmed) {
      await warmFromDisk(
          currentEmail: _expectedOwnerEmail ?? _ownerEmail);
      if (!_warmed) return;
      // A foreign-blob reset inside the ensured warm wiped every
      // section: do not write an empty blob.
      if (!_hasLoaded) return;
    }
    final pending = _pendingSettle();
    if (pending != null) {
      await pending;
      if (!_hasLoaded) return;
    }
    // The slot may still hold another account's only copy.
    if (_slot.unsettled) return;
    var landed = false;
    try {
      final payload = jsonEncode(_toJson());
      final wf = _writeFenced;
      if (wf != null) {
        final committed = await wf(storageKey, payload, _diskFence);
        if (committed != null) {
          _diskFence = committed;
          landed = true;
        }
        // Refused: the disk blob moved (another engine committed,
        // or a wipe deleted it) since our snapshot. The disk
        // truth stands; this stale snapshot does not land and is
        // not pushed to the widget either.
      } else {
        await _write(storageKey, payload);
        landed = true;
      }
    } catch (_) {
      // Memory cache stays; disk just won't have this refresh.
    }
    // Round 50 — persist() is the choke point every fresh Home load
    // lands through (HomeScreen's vitals/streak and counters loads
    // both end here), so the home-screen widget is pushed the SAME
    // snapshot Home renders from, every refresh. A completed load
    // reaching persist() only ever happens inside a signed-in Home
    // session (Home mounts post-login only), so the payload is
    // signed-in; the signed-out widget state is owned exclusively
    // by clear(). Fire-and-forget; WidgetSync never throws and
    // never blocks Home. The push follows the write: a persist the
    // fence refused pushes nothing.
    if (publishWidget && landed) {
      unawaited(WidgetSync.pushSnapshot(snapshot, signedIn: true));
    }
  }

  /// Cold-start warm: reads the disk blob into memory, applying the
  /// staleness policy. Call once before `runApp()`. Never throws — a
  /// missing or corrupt cache starts empty. A storage READ failure
  /// is neither: the warm does not complete and the cache stays
  /// unwarmed (C-02b — see the read gate in the body).
  ///
  /// Sections already loaded in memory are left alone (warm is only
  /// meant to fill an empty cache).
  ///
  /// Account binding (Vera BLOCKING 1): when [currentEmail] (the
  /// stored session account) is known, a blob owned by a different
  /// account is parked for that account instead of loaded, and the
  /// current account is bound in its place. A blob without an owner
  /// is adopted when an earlier build wrote it and dropped otherwise.
  Future<void> warmFromDisk({DateTime? now, String? currentEmail}) async {
    final at = now ?? DateTime.now();
    // Vera PR #65 D1 — record the attempted owner BEFORE the read:
    // when the read throws (the C-02b window), this expectation is
    // the only record of which account the session belongs to, and
    // [persist]'s ensure-warm retry enforces it against the healed
    // read instead of warming unbound and adopting whatever blob —
    // including a foreign account's — it finds.
    // While an account change is unfinished the slot can still hold the
    // previous account's blob, so even an unbound warm has an owner.
    final expected = _normalizeEmail(currentEmail) ??
        (_slot.unsettled || _settling != null ? _ownerEmail : null);
    if (expected != null) _expectedOwnerEmail = expected;
    // C-02b — the read is separated from the decode so a storage
    // READ failure is neither missing nor corrupt (the pre-PR-#44
    // conflation): on a throw the warm does not complete — the
    // cache stays unwarmed, binds nothing, resets nothing, and
    // [persist] stays gated off — so a transient failure can never
    // be mistaken for an empty blob and overwritten by a later
    // partial apply. The next warm (or [persist]'s ensure-warm)
    // retries the read.
    String? raw;
    final snapshotFor = _snapshotFor;
    if (snapshotFor != null) {
      // Payload + fence from ONE snapshot. A null snapshot (the
      // disk state could not be determined) is a READ failure in
      // the C-02b sense below: the warm does not complete.
      ({String? value, CacheFence fence})? snap;
      try {
        snap = await snapshotFor(storageKey);
      } catch (_) {
        snap = null;
      }
      if (snap == null) return;
      raw = snap.value;
      _diskFence = snap.fence;
    } else {
      try {
        raw = await _read(storageKey);
      } catch (_) {
        return;
      }
    }
    if (raw == null || raw.isEmpty) {
      // Missing blob: a completed warm over an empty disk. The account
      // may have one parked; it comes back when the account is bound.
      _slot.disposable = true;
      _warmed = true;
      return;
    }
    Map<String, dynamic> map;
    try {
      map = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      // Corrupt blob: provably unusable — a completed warm that
      // starts empty (the blob may safely be overwritten later).
      _slot.disposable = true;
      _warmed = true;
      return;
    }
    final SlotRecord known =
        (value: raw, fence: snapshotFor == null ? null : _diskFence);
    final blobOwner = OwnerSlot.ownerOf(map);
    final unverified = map[unverifiedOwnerField] == true;
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || unverified)) {
      // A blob that could not be parked earlier is no reason to drop
      // what the bound account has loaded since.
      if (!(_slot.unsettled && _ownerEmail == expected)) {
        _resetMemory();
        _ownerEmail = expected;
        // Round 52 — this mismatch path bypasses clear() (it resets
        // memory inline), so it must clear the widget explicitly:
        // otherwise a parked previous-account blob leaves that
        // account's numbers sitting in the widget store until Home
        // next mounts. Fire-and-forget; WidgetSync never throws.
        unawaited(WidgetSync.clear());
      }
      _warmed = true;
      await _settle(expected, known: known, at: at);
      return;
    }
    final wasEmpty = !_hasLoaded;
    try {
      _applyDiskMap(map, at);
    } catch (_) {
      // Malformed blob (wrong types): start empty. Never crash startup.
    }
    _warmed = true;
    if (blobOwner != null || unverified) return;
    if (expected != null) {
      // An earlier build's blob: adopt it, and record the owner on disk
      // now so no later account can adopt it too.
      _ownerEmail = expected;
      await _settle(expected, known: known, load: false);
    } else {
      _unownedIsLegacy = wasEmpty && _ownerEmail == null;
    }
  }

  /// Applies a decoded disk blob to memory, enforcing the staleness
  /// policy. May throw on malformed types — the caller guards it.
  void _applyDiskMap(Map<String, dynamic> map, DateTime at) {
    final fetchedAt = DateTime.tryParse(map['fetchedAt'] as String? ?? '');
    // Round 34: a counters-only blob carries no vitals/streak stamp
    // (fetchedAt) — it must not bail before the counters section,
    // which judges staleness on its own stamp.
    final countersAt =
        DateTime.tryParse(map['countersFetchedAt'] as String? ?? '') ??
            fetchedAt;
    // C-02c: the streak's own fetch stamp. Absent on every blob
    // written before the split (see the migration rule at the
    // streak adoption below).
    final streakAt =
        DateTime.tryParse(map['streakFetchedAt'] as String? ?? '');
    final rawOwner = map['ownerEmail'];
    if (rawOwner is String) _ownerEmail = _normalizeEmail(rawOwner);
    final date = map['ringDate'];
    final readings = map['ringReadings'];
    if (date is String && date == _dayString(at) && readings is Map &&
        _ringDate == null && _ownerEmail != null) {
      _ringDate = date;
      for (final metric in [SnapshotMetric.calories, SnapshotMetric.hrSpikes]) {
        final raw = readings[metric.stableKey];
        if (raw is! Map || raw['canonical'] is! bool) continue;
        final value = raw['value'];
        if (value != null && (value is! int || value < 0)) continue;
        _ringReadings[metric] =
            (value: value as int?, canonical: raw['canonical'] as bool);
      }
    }

    // Vitals are date-bound: only today's cache applies.
    var vitalsAdopted = false;
    if (fetchedAt != null &&
        !_vitalsLoaded &&
        map['vitalsLoaded'] == true &&
        _dayString(fetchedAt) == _dayString(at)) {
      final v = map['vitals'] as Map<String, dynamic>?;
      _vitals = TodayVitals(
        heartRate: v?['heartRate'] as int?,
        activeCalories: v?['activeCalories'] as int?,
        sleepMinutes: v?['sleepMinutes'] as int?,
        logCountToday: (v?['logCountToday'] as int?) ?? 0,
        logCountKnown: v?['logCountKnown'] != false,
      );
      _vitalsLoaded = true;
      vitalsAdopted = true;
    }
    // Streaks: valid up to streakMaxAge, judged on the streak's
    // OWN stamp alone (C-02c).
    //
    // MIGRATION (legacy blobs): a blob written before
    // `streakFetchedAt` existed carries no streak stamp — its only
    // stamp is the shared `fetchedAt`, which vitals and log-count
    // applies also re-stamped, so it cannot prove when the streak
    // itself was fetched. Falling back to it could present an
    // arbitrarily old streak as fresh (sub-claim (c) itself), so a
    // legacy streak is treated as STALE and not adopted: the next
    // successful streak pull rewrites the blob with its own stamp.
    // The one cost is a single cold start showing the streak's
    // loading/"--" state until that refresh lands — honest, and
    // never a resurrected stale number.
    if (streakAt != null &&
        !_streakLoaded &&
        map['streakLoaded'] == true &&
        at.difference(streakAt).abs() <= streakMaxAge) {
      _currentStreak = map['currentStreak'] as int?;
      _bestStreak = map['bestStreak'] as int?;
      _streakLoaded = true;
      _streakFetchedAt = streakAt;
    }
    // Counters (round 34): valid up to countersMaxAge, judged on
    // their own fetch stamp (falling back to the blob's stamp for
    // blobs written before the counters stamp existed — in practice
    // those blobs carry no counters at all).
    if (countersAt != null &&
        !_countersLoaded &&
        map['countersLoaded'] == true &&
        at.difference(countersAt).abs() <= countersMaxAge) {
      final raw = map['counters'] as List?;
      _counters = List<EventCounterItem>.unmodifiable([
        for (final e in raw ?? const [])
          if (e is Map<String, dynamic>) EventCounterItem.fromMap(e),
      ]);
      _countersLoaded = true;
      _countersFetchedAt = countersAt;
    }
    // _fetchedAt is the VITALS stamp only (C-02c): restoring it is
    // tied to the vitals section, never to the streak's adoption.
    // Vera PR #65 D2 — restore it ONLY when the vitals section was
    // actually adopted from disk in THIS call: when this warm runs
    // after in-memory applies (persist's ensure-warm), vitals
    // already loaded in memory keep their own fresher stamp —
    // overwriting it with the older disk stamp would judge today's
    // vitals stale in the same breath that persists them.
    if (vitalsAdopted) _fetchedAt = fetchedAt;
  }

  Map<String, dynamic> _toJson() => {
        'ownerEmail': _ownerEmail,
        if (_ownerEmail == null && !_unownedIsLegacy)
          unverifiedOwnerField: true,
        'ringDate': _ringDate,
        'ringReadings': {
          for (final entry in _ringReadings.entries)
            entry.key.stableKey: {
              'value': entry.value.value,
              'canonical': entry.value.canonical,
            },
        },
        'fetchedAt': _fetchedAt?.toIso8601String(),
        'vitalsLoaded': _vitalsLoaded,
        'vitals': _vitals == null
            ? null
            : {
                'heartRate': _vitals!.heartRate,
                'activeCalories': _vitals!.activeCalories,
                'sleepMinutes': _vitals!.sleepMinutes,
                'logCountToday': _vitals!.logCountToday,
                'logCountKnown': _vitals!.logCountKnown,
              },
        'streakLoaded': _streakLoaded,
        'currentStreak': _currentStreak,
        'bestStreak': _bestStreak,
        'streakFetchedAt': _streakFetchedAt?.toIso8601String(),
        'countersLoaded': _countersLoaded,
        'counters': _counters.map((c) => c.toMap()).toList(),
        'countersFetchedAt': _countersFetchedAt?.toIso8601String(),
      };

  static bool _vitalsEqual(TodayVitals? a, TodayVitals? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.heartRate == b.heartRate &&
        a.activeCalories == b.activeCalories &&
        a.sleepMinutes == b.sleepMinutes &&
        a.logCountToday == b.logCountToday && a.logCountKnown == b.logCountKnown;
  }

  static String _dayString(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}

/// First-frame snapshot handed to `HomeScreen.initState`. See
/// [HomeDataCache.snapshot] for the loaded-flag contract.
class HomeCacheSnapshot {
  final TodayVitals? vitals;
  final bool vitalsLoaded;
  final int? currentStreak;
  final int? bestStreak;
  final bool streakLoaded;

  /// Round 34 — the cached ACTIVE counters in Settings list order
  /// (empty when [countersLoaded] is false or no counters are
  /// active). Day counts are recomputed at render time.
  final List<EventCounterItem> counters;
  final bool countersLoaded;

  /// Account that owns this snapshot (normalized session email), or
  /// null when the cache was never bound to an account.
  final String? ownerEmail;

  const HomeCacheSnapshot({
    required this.vitals,
    required this.vitalsLoaded,
    required this.currentStreak,
    required this.bestStreak,
    required this.streakLoaded,
    this.counters = const [],
    this.countersLoaded = false,
    this.ownerEmail,
  });
}
