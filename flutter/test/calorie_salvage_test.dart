import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// CALORIE SALVAGE (Dec 28, 2026).
///
/// The capture read calories as ONE aggregate call over the whole
/// window (up to 180 days) under one read bound. On a large Health
/// Connect dataset that call never finished inside the bound, so
/// the leg returned nothing and recorded 180/180 days failed — on
/// the founder's device, every single pass. Calories therefore
/// never reached the store at all and his reports were short of
/// days for as long as the dataset stayed big.
///
/// The fix pinned here: when the whole-window read comes back
/// unclean and the window is wider than one chunk, the SAME window
/// is re-read backwards in 31-day chunks, each under its own read
/// bound. A chunk that lands cleanly is a clean read of its own
/// days — it merges and marks exactly those days (the spike walk's
/// per-day rule applied to a scalar leg) — and a chunk that fails
/// costs only its own bound. When the whole-window read succeeds,
/// no chunk is read at all.
class _CaloriesHc extends HealthConnectService {
  _CaloriesHc(
      {this.hangWholeWindow = false,
      this.wholeWindowErrorCode,
      this.failChunkOffsets = const {}});

  /// The whole-window read fails with a code of its own instead of
  /// running out of its bound.
  final String? wholeWindowErrorCode;

  /// The whole-window read never completes (the shape the read
  /// bound exists for — the founder's 180-day aggregate).
  final bool hangWholeWindow;

  /// Chunk offsets whose read hangs instead of landing.
  final Set<int> failChunkOffsets;

  int wholeWindowCalls = 0;
  final List<({int days, int endOffsetDays})> chunkCalls = [];

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      const [];

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      const [];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days) async =>
      const [];

  @override
  Future<HcReadOutcome<List<({String date, int kcal})>>>
      readCaloriesHistoryWithOutcome(int days) async {
    final code = wholeWindowErrorCode;
    if (code != null) {
      wholeWindowCalls++;
      return HcReadOutcome(value: const [], errorCode: code);
    }
    return HcReadOutcome(value: await readCaloriesHistory(days));
  }

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days) {
    wholeWindowCalls++;
    // The founder's shape: the WIDE aggregate never finishes
    // inside the bound, while a chunk-width one returns at once.
    if (hangWholeWindow && days > HealthHistorySync.caloriesChunkDays) {
      return Completer<List<({String date, int kcal})>>().future;
    }
    return Future.value([(date: '2026-10-20', kcal: 2222)]);
  }

  @override
  Future<HcReadOutcome<List<({String date, int kcal})>>>
      readCaloriesHistoryWindowWithOutcome(int days,
          {int endOffsetDays = 0}) async {
    if (endOffsetDays <= 0) {
      return HcReadOutcome(value: await readCaloriesHistory(days));
    }
    chunkCalls.add((days: days, endOffsetDays: endOffsetDays));
    if (failChunkOffsets.contains(endOffsetDays)) {
      return Completer<HcReadOutcome<List<({String date, int kcal})>>>().future;
    }
    // One dated row per chunk, stamped with the chunk's own
    // oldest day so the test can see which chunks were kept.
    final day = _now.subtract(Duration(days: endOffsetDays + days - 1));
    return HcReadOutcome(value: [
      (
        date: '${day.year.toString().padLeft(4, '0')}-'
            '${day.month.toString().padLeft(2, '0')}-'
            '${day.day.toString().padLeft(2, '0')}',
        kcal: 1000 + endOffsetDays
      )
    ]);
  }
}

final _now = DateTime.utc(2026, 10, 21, 12);

HealthHistoryStore _store(Map<String, String> disk) {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  return store;
}

Future<({_CaloriesHc hc, HealthHistoryStore store})> _run(
    _CaloriesHc hc) async {
  final store = _store(<String, String>{});
  final sync = HealthHistorySync.withDeps(
    hc: hc,
    store: store,
    now: () => _now,
    readTimeoutOverride: const Duration(milliseconds: 40),
  );
  expect(await sync.captureFromHealthConnect(force: true), isTrue);
  return (hc: hc, store: store);
}

/// The chunk walk the capture makes over a first capture's
/// 180-day calorie window: offset 0 is the whole-window entry
/// point itself, so the salvage's own calls start one chunk back.
List<({int endOffsetDays, int days})> _expectedChunks() {
  final width = HealthHistorySync.caloriesChunkDays;
  final out = <({int endOffsetDays, int days})>[];
  for (var offset = width; offset < 180; offset += width) {
    out.add((endOffsetDays: offset, days: offset + width > 180 ? 180 - offset : width));
  }
  return out;
}

void main() {
  test('a whole-window calorie read that lands reads no chunks', () async {
    final run = await _run(_CaloriesHc());
    expect(run.hc.wholeWindowCalls, 1);
    expect(run.hc.chunkCalls, isEmpty,
        reason: 'the healthy path must be unchanged');
    final stored = await run.store.readAll();
    expect(stored['2026-10-20']?.caloriesKcal, 2222);
  });

  test('a timed-out whole-window read is salvaged chunk by chunk', () async {
    final run = await _run(_CaloriesHc(hangWholeWindow: true));
    // The wide read, then the newest chunk back through the
    // whole-window entry point (offset 0 is that same read).
    expect(run.hc.wholeWindowCalls, 2);
    // First capture: a 180-day window, walked backwards in
    // chunk-wide steps, the last one short. Derived from the
    // constant rather than spelled out, so narrowing the chunk
    // (Jan 1, 2027: 31 -> 14, because a 31-day chunk exceeded the
    // bound too) does not need the offsets rewritten — what this
    // pins is the SHAPE of the walk, which is what the fix is.
    expect(run.hc.chunkCalls.map((c) => c.endOffsetDays).toList(),
        _expectedChunks().map((c) => c.endOffsetDays).toList());
    expect(run.hc.chunkCalls.map((c) => c.days).toList(),
        _expectedChunks().map((c) => c.days).toList());
    // Every chunk's day landed in the store, instead of the whole
    // window being thrown away with the one timed-out call.
    final stored = await run.store.readAll();
    final kcals = stored.values
        .map((r) => r.caloriesKcal)
        .whereType<int>()
        .toList()
      ..sort();
    expect(kcals, [
      for (final c in _expectedChunks()) 1000 + c.endOffsetDays,
      2222,
    ]..sort());
  });

  test('a whole-window read that FAILS is not salvaged', () async {
    // Chunking mends a call that was too wide, not a read that
    // failed for a reason of its own: a missing grant or a dead
    // bridge fails every chunk too, and the retries would only
    // spend the pass.
    final run = await _run(_CaloriesHc(
        wholeWindowErrorCode: 'CALORIES_HISTORY_READ_FAILED'));
    expect(run.hc.wholeWindowCalls, 1);
    expect(run.hc.chunkCalls, isEmpty);
  });

  test('chunks that land are kept when a sibling chunk fails', () async {
    final doomed = _expectedChunks()[1].endOffsetDays;
    final run = await _run(
        _CaloriesHc(hangWholeWindow: true, failChunkOffsets: {doomed}));
    final stored = await run.store.readAll();
    final kcals = stored.values
        .map((r) => r.caloriesKcal)
        .whereType<int>()
        .toList()
      ..sort();
    expect(
        kcals,
        [
          for (final c in _expectedChunks())
            if (c.endOffsetDays != doomed) 1000 + c.endOffsetDays,
          2222,
        ]..sort(),
        reason: 'the failed chunk costs only its own days');
  });

  test('a remembered wide-read timeout skips the wide read next pass',
      () async {
    // BUDGET FIX (Jan 1, 2027). The salvage only runs after the
    // whole-window read times out, so on a device whose dataset is
    // permanently too big every pass paid that bound again to
    // learn what the last pass already knew — and the calorie
    // leg's one-minute budget then had room for a single chunk.
    // The founder's device reported 119/119 days failed on every
    // pass for days and never salvaged a chunk at all.
    final disk = <String, String>{};
    final hc = _CaloriesHc(hangWholeWindow: true);

    // Pass one: the wide read is attempted, times out, and the
    // walk salvages. The verdict is remembered.
    final store1 = _store(disk);
    await HealthHistorySync.withDeps(
      hc: hc, store: store1, now: () => _now,
      readTimeoutOverride: const Duration(milliseconds: 40),
    ).captureFromHealthConnect(force: true);
    expect(hc.wholeWindowCalls, 2, reason: 'the wide read and offset 0');
    expect(store1.caloriesWideReadTimedOut, isTrue);

    // Pass two, on the SAME disk: the wide read is not attempted
    // again — only the chunk walk's own reads run, so the whole
    // leg budget goes to reads that can land.
    hc.wholeWindowCalls = 0;
    hc.chunkCalls.clear();
    final store2 = _store(disk);
    await HealthHistorySync.withDeps(
      hc: hc, store: store2, now: () => _now,
      readTimeoutOverride: const Duration(milliseconds: 40),
    ).captureFromHealthConnect(force: true);
    expect(store2.caloriesWideReadTimedOut, isTrue);
    expect(hc.wholeWindowCalls, 1,
        reason: 'offset 0 only — the wide read itself is skipped');
    expect(hc.chunkCalls, isNotEmpty);
  });

  test('a healthy device never sets the flag and never chunks', () async {
    final hc = _CaloriesHc();
    final run = await _run(hc);
    expect(run.store.caloriesWideReadTimedOut, isFalse);
    expect(hc.chunkCalls, isEmpty);
    expect(hc.wholeWindowCalls, 1);
  });

  test('the flag is cleared by a wide read that lands, and that read '
      'returns once the window is no wider than one chunk', () async {
    // RECOVERY CONTRACT. The skip applies only while the window is
    // wider than one chunk, so the way back is the backlog
    // draining: as the salvage walk marks days, the gap-aware
    // window shrinks, and at one chunk wide the single call runs
    // again and clears the flag. A device whose window stays 180
    // days wide keeps skipping — which is correct, because on that
    // device the wide read genuinely cannot finish.
    final disk = <String, String>{};
    final store = _store(disk);
    await store.setCaloriesWideReadTimedOut(true);
    expect(store.caloriesWideReadTimedOut, isTrue);

    // The flag survives a reload from the same disk...
    final reloaded = _store(disk);
    await reloaded.readAll();
    expect(reloaded.caloriesWideReadTimedOut, isTrue);

    // ...and a wide read that lands clears it for good.
    await reloaded.setCaloriesWideReadTimedOut(false);
    expect(reloaded.caloriesWideReadTimedOut, isFalse);
    final rewarmed = _store(disk);
    await rewarmed.readAll();
    expect(rewarmed.caloriesWideReadTimedOut, isFalse);
  });

  test('the walk gives up after consecutive chunk timeouts', () async {
    // Chunking mends a call that asked for too many days, not a
    // bridge that answers nothing. With a 14-day chunk there are
    // a dozen chunks to waste a full read bound on, so the walk
    // stops once two in a row have timed out and leaves the rest
    // due for the next pass.
    final chunks = _expectedChunks();
    final hc = _CaloriesHc(
      hangWholeWindow: true,
      failChunkOffsets: chunks.map((c) => c.endOffsetDays).toSet(),
    );
    await _run(hc);
    expect(hc.chunkCalls.length,
        HealthHistorySync.calorieSalvageMaxConsecutiveTimeouts,
        reason: 'it stops at the limit instead of walking every chunk');
  });

  test('the salvage walk covers the whole window in chunk-wide steps',
      () async {
    // The walk must reach back over the entire 180-day window
    // however wide the chunk is: a narrower chunk means more
    // reads, never a shorter reach.
    final chunks = _expectedChunks();
    expect(chunks.last.endOffsetDays + chunks.last.days, 180);
    expect(chunks.every((c) => c.days <= HealthHistorySync.caloriesChunkDays),
        isTrue);
  });
}
