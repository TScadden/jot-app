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
    // First capture: a 180-day window, walked backwards in 31-day
    // chunks, the last one short.
    expect(run.hc.chunkCalls.map((c) => c.endOffsetDays).toList(),
        [31, 62, 93, 124, 155]);
    expect(run.hc.chunkCalls.map((c) => c.days).toList(), [31, 31, 31, 31, 25]);
    expect(HealthHistorySync.caloriesChunkDays, 31);
    // Every chunk's day landed in the store, instead of the whole
    // window being thrown away with the one timed-out call.
    final stored = await run.store.readAll();
    final kcals = stored.values
        .map((r) => r.caloriesKcal)
        .whereType<int>()
        .toList()
      ..sort();
    expect(kcals, [1031, 1062, 1093, 1124, 1155, 2222]);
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
    final run =
        await _run(_CaloriesHc(hangWholeWindow: true, failChunkOffsets: {62}));
    final stored = await run.store.readAll();
    final kcals = stored.values
        .map((r) => r.caloriesKcal)
        .whereType<int>()
        .toList()
      ..sort();
    expect(kcals, [1031, 1093, 1124, 1155, 2222],
        reason: 'the failed chunk costs only its own days');
  });
}
