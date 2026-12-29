import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/owner_scoped_storage.dart';

/// Round 25 — stale-while-revalidate cache for the Heart screen,
/// patterned on [HomeDataCache] (round 16):
///
/// - **Memory** (process lifetime): per-date sample series, so tab
///   switches and date re-picks render instantly while a quiet
///   background refresh runs.
/// - **Disk** (encrypted file cache, one JSON blob): the most
///   recently loaded date's series, so a cold start shows last-known
///   values instead of "--" everywhere. Warmed before first paint via
///   [warmFromDisk] when the Heart screen first mounts (the screen
///   also works memory-only if warm is skipped).
///
/// Founder rules:
/// - Only VALID samples (bpm > 0) are ever stored — a 0 is a failed
///   read and is never cached (enforced in [apply]: the series is run
///   through [validHrSamples] before it touches memory or disk).
/// - The cache only holds real values from a completed load; a failed
///   refresh keeps the old cache.
///
/// Account binding (parity with HomeDataCache / QuickLogCache, Vera
/// round-19c rule): the snapshot is owned by one account and each
/// account's blob has its own key ([storageKeyFor]). A differing or
/// missing owner drops the snapshot from memory as soon as a current
/// account is known, and that account's own blob is loaded; the
/// previous account's blob stays on disk, unread, for its return.
/// Health values are the user's own on-device data in the same
/// Keystore-backed store as the auth session; no new transmission
/// path.
class HeartDataCache {
  /// The key every account shared before blobs were stored per account.
  /// A blob found here moves to its account's key on the first load
  /// that knows the account. Series with no known account still land
  /// here, marked with [unverifiedOwnerField] and never adopted.
  static const String storageKey = 'heart_data_cache_v1';

  /// Where [owner]'s blob lives.
  static String storageKeyFor(String owner) =>
      ownerScopedKey(storageKey, owner);

  static String _keyForOwner(String? owner) =>
      owner == null ? storageKey : storageKeyFor(owner);

  static final HeartDataCache instance = HeartDataCache._internal();
  HeartDataCache._internal();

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

  /// The fence per storage key. A key with no entry has no validated
  /// snapshot, and [persist] refuses to write it.
  final Map<String, CacheFence> _diskFences = {};

  OwnerScopedStorage get _scoped => OwnerScopedStorage(
        sharedKey: storageKey,
        read: _read,
        write: _write,
        delete: _delete,
        snapshotFor: _snapshotFor,
        writeFenced: _writeFenced,
      );

  /// Re-snapshots [key]'s fence after THIS cache's own delete,
  /// so its next persist carries the post-delete fence instead of
  /// being refused as a stranger's stale write. The fence is
  /// adopted ONLY when the snapshot shows the post-delete state
  /// (no value): if another engine committed after our delete,
  /// that commit's fence is NOT adopted — adopting it would hand
  /// this session a foreign fence, so the fence stays
  /// unestablished and the next persist refuses until a warm
  /// validates the new state.
  Future<void> _refreshFenceAfterDelete(String key) async {
    final s = _snapshotFor;
    if (s == null) return;
    final generation = _homeReadGeneration;
    try {
      final snap = await s(key);
      if (snap != null &&
          snap.value == null &&
          generation == _homeReadGeneration) {
        _diskFences[key] = snap.fence;
      }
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
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
    _snapshotFor = snapshotFor;
    _writeFenced = writeFenced;
  }

  @visibleForTesting
  void debugReset() => _resetMemory();

  int _homeReadGeneration = 0;
  int get homeReadGeneration => _homeReadGeneration;

  void _resetMemory() {
    _homeReadGeneration++;
    _byDate.clear();
    _fetchedAtByDate.clear();
    _lastSyncAt = null;
    _ownerEmail = null;
    _diskDateStr = null;
    _recordedActiveOwner = null;
    _diskFences.clear();
  }

  /// The account the active-owner record names, once written here.
  String? _recordedActiveOwner;

  /// Perf package (Nov 2, 2026) — how long a completed load for a
  /// date counts as FRESH: inside this window a surface that already
  /// holds the date's series (this cache) does not re-read Health
  /// Connect for it. Five minutes is parity with the native Heart
  /// ViewModel's sync throttle (the Heart screen's own doc cites
  /// it: native `viewModel.sync` throttles at 5 minutes; the Dart
  /// bridge previously had no throttle at all, so every Heart open,
  /// date re-pick and Home load re-read the full raw day).
  static const Duration freshWindow = Duration(minutes: 5);

  /// Per-date completion time of the last SUCCESSFUL load (memory
  /// only — a disk-warmed entry is stamped from the blob's
  /// `fetchedAt`, so a cold start can still be fresh).
  final Map<String, DateTime> _fetchedAtByDate = {};

  /// True when [dateStr] has a cached series whose successful load
  /// completed within [freshWindow] of [now]. A failed load never
  /// stamps (see [apply]), so a fresh verdict always rests on a
  /// real completed read — never on a failed one.
  bool isFresh(String dateStr, {DateTime? now}) {
    if (!_byDate.containsKey(dateStr)) return false;
    final at = _fetchedAtByDate[dateStr];
    if (at == null) return false;
    final diff = (now ?? DateTime.now()).difference(at);
    return !diff.isNegative && diff <= freshWindow;
  }

  /// True when a series for [dateStr] is held in memory —
  /// a containsKey probe only, no derivation (Heart Instant
  /// Load, Dec 6, 2026: the Heart screen asks this before
  /// spending an aggregate chart fetch on a date the cache
  /// already paints).
  bool hasSeries(String dateStr) => _byDate.containsKey(dateStr);

  String? _ownerEmail;
  String? get ownerEmail => _ownerEmail;

  /// VERA-COLDOPEN2 revision (Dec 9, 2026): the REQUIRED
  /// owner, mirroring HealthHistoryStore — set by
  /// [bindToAccount] and [clearIfOwnerMismatch], consulted
  /// by every warm, so an unbound warm can never adopt a
  /// different account's cached day once an account is
  /// known. Cleared by [clear].
  String? _requiredOwner;

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// Binds the cache to [email]. Series loaded while no account was
  /// known become this account's; another account's never do: they are
  /// dropped from memory first.
  void bindToAccount(String? email) {
    final normalized = _normalizeEmail(email);
    if (normalized == null) return;
    if (_ownerEmail != null && _ownerEmail != normalized) _resetMemory();
    _ownerEmail = normalized;
    _requiredOwner = normalized;
  }

  /// Ownership enforcement — same contract as HomeDataCache: series
  /// owned by a different account (or by no recorded account) are
  /// dropped from memory synchronously and [email]'s own blob is
  /// loaded; the previous account's blob is not touched. A matching
  /// owner keeps everything. Never throws.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    _requiredOwner = expected;
    if (_ownerEmail == expected) return false;
    final dropped = _ownerEmail != null || _byDate.isNotEmpty;
    if (dropped) _resetMemory();
    _ownerEmail = expected;
    await warmFromDisk(currentEmail: expected);
    return dropped;
  }

  final Map<String, List<HrSample>> _byDate = {};
  DateTime? _lastSyncAt;
  String? _diskDateStr;

  /// When the last successful load completed (any date) — drives the
  /// Health Connect row's "Synced … ago" subtitle.
  DateTime? get lastSyncAt => _lastSyncAt;

  // A day series is replaced, never mutated. Home and Heart reuse the
  // same derivation rather than re-analyzing it each time a ring repaints.
  final _derived = Expando<HeartDayData>();
  HeartDayData _derive(List<HrSample> samples) =>
      _derived[samples] ??= HeartDayData.fromSamples(samples);

  // Home reads the complete local day in the background. It may refresh the
  // shared source, but not overwrite a Heart read that landed after it
  // started or replace a more complete day's series with a thinner one.
  void applyHomeRead(String date, List<HrSample> samples, DateTime started,
      {required String? owner, required int generation}) {
    final email = _normalizeEmail(owner);
    if (_homeReadGeneration != generation || email != _ownerEmail) return;
    final existing = _byDate[date];
    final written = _fetchedAtByDate[date];
    if (written?.isAfter(started) == true) return;
    if (existing != null && existing.isNotEmpty) {
      final earliest = existing.first.timeMs;
      final latest = existing.last.timeMs;
      final coversStart =
          samples.any((sample) => sample.bpm > 0 && sample.timeMs <= earliest);
      final coversEnd =
          samples.any((sample) => sample.bpm > 0 && sample.timeMs >= latest);
      if (!coversStart || !coversEnd) return;
    }
    apply(date, samples, ownerEmail: email);
  }

  /// Synchronous snapshot for [dateStr] ("YYYY-MM-DD"), or null when
  /// nothing has loaded for that date yet.
  HeartDayData? snapshot(String dateStr) {
    final samples = _byDate[dateStr];
    if (samples == null) return null;
    return _derive(samples);
  }

  bool hasDate(String dateStr) => _byDate.containsKey(dateStr);

  /// Stores a completed load for [dateStr]. The series is filtered to
  /// valid samples first — zeros never reach the cache. Returns the
  /// derived data the UI should render.
  ///
  /// [succeeded] is false when the load FAILED (the bridge read
  /// errored or timed out and [raw] is just its fail-closed empty
  /// result): a failed load must never stamp [lastSyncAt] — the
  /// Heart screen's "Synced … ago" line would otherwise claim
  /// "Synced just now" over dead reads (founder defect #3) — and it
  /// must not wipe a previously cached series for the date either.
  /// The cached data (if any) is returned unchanged.
  ///
  /// B-01 empty-overwrite refusal: an apply whose valid series is
  /// EMPTY must never overwrite a previously cached NON-EMPTY series
  /// for the date, whatever [succeeded] says — an empty result
  /// carries no evidence the day's data is gone (a partial chunked
  /// read that collected nothing arrives exactly like this), so the
  /// cached series is returned unchanged and freshness is not
  /// re-stamped. This guard lives here, not only in callers, so
  /// every apply caller is protected. A clean empty apply on a date
  /// with nothing (or only an empty series) cached is unchanged.
  ///
  /// [mergeOverCached] (Dec 8, 2026) extends that protection to
  /// NON-empty partial overwrites: the stored series becomes the
  /// per-timestamp union of the cached and incoming series, so a
  /// thinner partial can never replace a fuller cached series.
  /// The Heart screen passes it for today's terminal apply only.
  HeartDayData apply(String dateStr, List<HrSample> raw,
      {DateTime? now,
      String? ownerEmail,
      bool succeeded = true,
      bool mergeOverCached = false}) {
    // Another account's series must not answer for, or merge into,
    // this account's load.
    if (_ownerEmail != null) bindToAccount(ownerEmail);
    final valid = validHrSamples(raw);
    final cachedSeries = _byDate[dateStr];
    if (valid.isEmpty && cachedSeries != null && cachedSeries.isNotEmpty) {
      return _derive(cachedSeries);
    }
    if (!succeeded) {
      final existing = _byDate[dateStr];
      if (existing != null) return _derive(existing);
      // Nothing cached (Vera F9): return the empty result WITHOUT
      // touching _byDate/_diskDateStr — a failed load must not move
      // the disk pointer, so the disk-safety invariant lives here
      // in the cache, not in callers remembering to skip persist().
      return HeartDayData.fromSamples(valid);
    }
    // Heart today-truncation fix (Dec 8, 2026) — union-merge
    // applies: with [mergeOverCached] the stored series is the
    // per-timestamp union of the cached series and the incoming
    // one, the incoming sample winning per timestamp — the same
    // merge the Heart screen's progress path and the day-series
    // store's mergeDay already perform. The B-01 guard above
    // refuses only EMPTY overwrites; tonight a NON-empty
    // slice-0 partial replaced a fuller cached today wholesale
    // and the screen rendered the subset as the day. The
    // screen's terminal apply passes this for today only;
    // every other caller keeps replace semantics (Home's
    // write-through applies clean — complete — reads, where
    // replace is the correct verdict).
    var stored = valid;
    if (mergeOverCached && cachedSeries != null && cachedSeries.isNotEmpty) {
      final byTime = <int, HrSample>{
        for (final s in cachedSeries) s.timeMs: s,
        for (final s in valid) s.timeMs: s,
      };
      stored = byTime.values.toList()
        ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    }
    _byDate[dateStr] = stored;
    _diskDateStr = dateStr;
    _lastSyncAt = now ?? DateTime.now();
    _fetchedAtByDate[dateStr] = _lastSyncAt!;
    bindToAccount(ownerEmail);
    return _derive(stored);
  }

  /// Persists the most recently applied date's series + sync time.
  /// Never throws.
  Future<void> persist() async {
    final dateStr = _diskDateStr;
    if (dateStr == null) return;
    final samples = _byDate[dateStr];
    if (samples == null) return;
    final owner = _ownerEmail;
    final key = _keyForOwner(owner);
    final generation = _homeReadGeneration;
    final fence = _diskFences[key];
    final payload = jsonEncode({
      'ownerEmail': owner,
      if (owner == null) unverifiedOwnerField: true,
      'dateStr': dateStr,
      'fetchedAt': _lastSyncAt?.toIso8601String(),
      'samples': [
        for (final s in samples) {'t': s.timeMs, 'bpm': s.bpm}
      ],
    });
    try {
      final wf = _writeFenced;
      // No owner-validated snapshot fence exists for this
      // payload: no warm validated a blob for the bound
      // session, and no commit of ours has landed. Querying
      // the CURRENT fence now — after the payload was built —
      // could hand this session's stale payload a fence another
      // engine just created, and the write would land over that
      // state. Refuse instead: the persist is dropped, and the
      // next warm establishes a validated fence for the
      // then-current session.
      if (wf != null && fence == null) return;
      if (owner == null && !await _scoped.canWriteUnverified()) return;
      if (wf != null && fence != null) {
        final committed = await wf(key, payload, fence);
        if (committed == null) {
          // Fenced out: the disk blob moved (another engine
          // committed, or a wipe deleted it) since our snapshot.
          // Drop this persist — the disk truth stands and the
          // next warm reconciles memory with it.
          return;
        }
        if (generation == _homeReadGeneration) _diskFences[key] = committed;
      } else {
        await _write(key, payload);
      }
      if (owner != null &&
          generation == _homeReadGeneration &&
          _recordedActiveOwner != owner &&
          await _scoped.recordActiveOwner(owner) &&
          generation == _homeReadGeneration) {
        _recordedActiveOwner = owner;
      }
    } catch (_) {
      // Memory cache stays; disk just won't have this refresh.
    }
  }

  /// Cold-start warm from the disk blob. Never throws — a missing or
  /// corrupt blob starts empty. Only the known account's own blob is
  /// loaded; with no account known, the last active account's is.
  Future<void> warmFromDisk({String? currentEmail}) async {
    final expected = _normalizeEmail(currentEmail);
    if (expected != null) {
      if (_ownerEmail != null && _ownerEmail != expected) {
        _resetMemory();
        _ownerEmail = expected;
      }
      _requiredOwner = expected;
    }
    final generation = _homeReadGeneration;
    final LoadedOwnerBlob loaded;
    try {
      loaded = await _scoped.loadActive(_requiredOwner ?? _ownerEmail);
    } catch (_) {
      // Indeterminate disk state: warm nothing, bind nothing.
      return;
    }
    // The account changed while this read ran; its own warm decides.
    final owner = loaded.owner;
    if (generation != _homeReadGeneration ||
        (_requiredOwner != null && _requiredOwner != owner) ||
        (_ownerEmail != null && _ownerEmail != owner)) {
      return;
    }
    final fence = loaded.fence;
    if (fence != null) _diskFences[_keyForOwner(owner)] = fence;
    final map = OwnerScopedStorage.decode(loaded.value);
    if (map == null || OwnerScopedStorage.ownerOf(map) != owner) return;
    if (owner != null) _ownerEmail = owner;
    try {
      final dateStr = map['dateStr'] as String?;
      final rawSamples = map['samples'];
      if (dateStr == null || rawSamples is! List) return;
      final samples = <HrSample>[];
      for (final item in rawSamples) {
        if (item is Map) {
          final t = item['t'];
          final bpm = item['bpm'];
          if (t is num && bpm is num) {
            samples.add(HrSample(timeMs: t.toInt(), bpm: bpm.toInt()));
          }
        }
      }
      final fetchedAt = DateTime.tryParse(map['fetchedAt'] as String? ?? '');
      // A load that completed while this read ran is newer than the blob.
      final held = _lastSyncAt;
      if (held != null && fetchedAt != null && held.isAfter(fetchedAt)) {
        return;
      }
      // Zero rule applies to the disk path too: a blob written by any
      // older path can never resurrect a failed read.
      _byDate[dateStr] = validHrSamples(samples);
      _diskDateStr = dateStr;
      if (fetchedAt != null) {
        _lastSyncAt = fetchedAt;
        _fetchedAtByDate[dateStr] = fetchedAt;
      }
    } catch (_) {
      // Malformed blob: start empty.
    }
  }

  /// Wipes memory and the departing account's blob (logout /
  /// account-deletion hook). Other accounts' blobs are not touched.
  /// Never throws.
  Future<void> clear() async {
    final departing = _ownerEmail ?? _requiredOwner;
    _resetMemory();
    _requiredOwner = null;
    final cleared = await _scoped.deleteForSignOut(departing);
    await _refreshFenceAfterDelete(storageKey);
    if (cleared != null) {
      await _refreshFenceAfterDelete(storageKeyFor(cleared));
    }
  }
}
