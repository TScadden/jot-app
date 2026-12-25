import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';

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
/// round-19c rule): the snapshot is owned by one account; a differing
/// or missing owner drops the whole snapshot as soon as a current
/// account is known. Health values are the user's own on-device data
/// in the same Keystore-backed store as the auth session; no new
/// transmission path.
class HeartDataCache {
  static const String storageKey = 'heart_data_cache_v1';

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
  CacheFence _diskFence = const CacheFence.absent();
  bool _fenceEstablished = false;

  /// Re-snapshots the disk fence after THIS cache's own delete,
  /// so its next persist carries the post-delete fence instead of
  /// being refused as a stranger's stale write. The fence is
  /// adopted ONLY when the snapshot shows the post-delete state
  /// (no value): if another engine committed after our delete,
  /// that commit's fence is NOT adopted — adopting it would hand
  /// this session a foreign fence, so the fence stays
  /// unestablished and the next persist refuses until a warm
  /// validates the new state.
  Future<void> _refreshFenceAfterDelete() async {
    final s = _snapshotFor;
    if (s == null) return;
    try {
      final snap = await s(storageKey);
      if (snap != null && snap.value == null) {
        _diskFence = snap.fence;
        _fenceEstablished = true;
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
    _diskFence = const CacheFence.absent();
    _fenceEstablished = false;
  }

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

  void bindToAccount(String? email) {
    final normalized = _normalizeEmail(email);
    if (normalized != null) {
      _ownerEmail = normalized;
      _requiredOwner = normalized;
    }
  }

  /// Ownership enforcement — same contract as HomeDataCache: a cache
  /// owned by a different account (or carrying data with no recorded
  /// owner) is wiped; a matching owner keeps everything. Never throws.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    _requiredOwner = expected;
    final hasData = _byDate.isNotEmpty;
    if (_ownerEmail == expected) return false;
    if (_ownerEmail == null && !hasData) {
      _ownerEmail = expected;
      return false;
    }
    // VERA-OWNERATOMIC A2 (Dec 10, 2026): a claim wipe is not
    // a logout. [clear] nulls the requirement; re-assert it
    // (and the owner) right after clear()'s synchronous reset —
    // before its disk delete is awaited. This cache has no
    // warmed latch, so without the requirement a later
    // unbound warm would re-adopt a foreign blob whose delete
    // failed.
    final wipe = clear();
    _requiredOwner = expected;
    _ownerEmail = expected;
    await wipe;
    return true;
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
    final payload = jsonEncode({
      'ownerEmail': _ownerEmail,
      'dateStr': dateStr,
      'fetchedAt': _lastSyncAt?.toIso8601String(),
      'samples': [
        for (final s in samples) {'t': s.timeMs, 'bpm': s.bpm}
      ],
    });
    try {
      final wf = _writeFenced;
      if (wf != null) {
        if (!_fenceEstablished) {
          // No owner-validated snapshot fence exists for this
          // payload: no warm validated a blob for the bound
          // session, and no commit of ours has landed. Querying
          // the CURRENT fence now — after the payload was built —
          // could hand this session's stale payload a fence the
          // NEXT owner just created (their logout wipe or first
          // commit landing in between), and the write would land
          // over their state. Refuse instead: the persist is
          // dropped, and the next warm establishes a validated
          // fence for the then-current session.
          return;
        }
        final committed = await wf(storageKey, payload, _diskFence);
        if (committed == null) {
          // Fenced out: the disk blob moved (another engine
          // committed, or a wipe deleted it) since our snapshot.
          // Drop this persist — the disk truth stands and the
          // next warm reconciles memory with it.
          return;
        }
        _diskFence = committed;
        _fenceEstablished = true;
      } else {
        await _write(storageKey, payload);
      }
    } catch (_) {
      // Memory cache stays; disk just won't have this refresh.
    }
  }

  /// Cold-start warm from the disk blob. Never throws — a missing or
  /// corrupt blob starts empty. Owner enforcement mirrors
  /// [clearIfOwnerMismatch].
  Future<void> warmFromDisk({String? currentEmail}) async {
    Map<String, dynamic>? map;
    try {
      String? raw;
      final snapshotFor = _snapshotFor;
      if (snapshotFor != null) {
        // Payload + fence from ONE snapshot; a null snapshot
        // (indeterminate disk state) is a read failure here —
        // warm nothing, bind nothing.
        final snap = await snapshotFor(storageKey);
        if (snap == null) return;
        raw = snap.value;
        _diskFence = snap.fence;
        _fenceEstablished = true;
      } else {
        raw = await _read(storageKey);
      }
      if (raw == null || raw.isEmpty) return;
      map = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final expected = _normalizeEmail(currentEmail) ?? _requiredOwner;
    if (expected != null) {
      final rawOwner = map['ownerEmail'];
      final blobOwner = rawOwner is String ? _normalizeEmail(rawOwner) : null;
      if (blobOwner != expected) {
        _resetMemory();
        _ownerEmail = expected;
        try {
          await _delete(storageKey);
        } catch (_) {}
        await _refreshFenceAfterDelete();
        return;
      }
    }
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
      // Zero rule applies to the disk path too: a blob written by any
      // older path can never resurrect a failed read.
      _byDate[dateStr] = validHrSamples(samples);
      _diskDateStr = dateStr;
      final fetchedAt = DateTime.tryParse(map['fetchedAt'] as String? ?? '');
      if (fetchedAt != null) {
        _lastSyncAt = fetchedAt;
        _fetchedAtByDate[dateStr] = fetchedAt;
      }
      final rawOwner = map['ownerEmail'];
      if (rawOwner is String) _ownerEmail = _normalizeEmail(rawOwner);
    } catch (_) {
      // Malformed blob: start empty.
    }
  }

  /// Wipes memory + disk (logout / account-deletion hook). Never throws.
  Future<void> clear() async {
    _resetMemory();
    _requiredOwner = null;
    try {
      await _delete(storageKey);
    } catch (_) {}
    await _refreshFenceAfterDelete();
  }
}
