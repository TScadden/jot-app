// VERA-HEART REVISION (Dec 9, 2026) — fail-first regressions for
// the two NO SIGN findings on fix/heart-today-completion:
//  V1 midnight rollover: a load that STARTS as today must keep
//     its start-of-load classification — the terminal apply
//     union-merges, the day is NOT finalized, and the series
//     store does NOT mark the day complete when the read
//     completes after midnight.
//  V2 finality: a past-day detail verdict from a PARTIAL read
//     (windows missing, whole range attempted) is refillable,
//     never final; a clean whole read still finalizes.
//  V3 zero-only: a read whose samples are all bpm 0 is a FAILED
//     read (founder's zero rule) — it stamps no freshness,
//     persists nothing, and finalizes nothing. Positive
//     controls prove the valid path still stamps and persists.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';

String _ds(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

List<HrSample> _fullDay(DateTime day) {
  final out = <HrSample>[];
  final start = DateTime(day.year, day.month, day.day);
  for (var h = 0; h < 24; h++) {
    out.add(HrSample(
      timeMs: start.add(Duration(hours: h, minutes: 15)).millisecondsSinceEpoch,
      bpm: 55 + (h * 7) % 40,
    ));
  }
  out.add(HrSample(
    timeMs: start.add(const Duration(hours: 19, minutes: 15)).millisecondsSinceEpoch,
    bpm: 169,
  ));
  out.add(HrSample(
    timeMs: start.add(const Duration(hours: 23, minutes: 30)).millisecondsSinceEpoch,
    bpm: 66,
  ));
  out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return out;
}

List<HrSample> _sliceZero(DateTime day) {
  final start = DateTime(day.year, day.month, day.day);
  return [
    HrSample(timeMs: start.add(const Duration(minutes: 15)).millisecondsSinceEpoch, bpm: 61),
    HrSample(
        timeMs: start.add(const Duration(hours: 1, minutes: 15)).millisecondsSinceEpoch,
        bpm: 123),
  ];
}

List<HrSample> _zeroDay(DateTime day) {
  final start = DateTime(day.year, day.month, day.day);
  return [
    for (var h = 0; h < 24; h += 4)
      HrSample(
        timeMs: start.add(Duration(hours: h, minutes: 5)).millisecondsSinceEpoch,
        bpm: 0,
      ),
  ];
}

class _FakeHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: true,
      );

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async =>
      HcReadOutcome(value: const []);
}

/// A fake whose chunked reader hands the screen a canned
/// terminal outcome; [onRead] fires as the read resolves (the
/// rollover test moves the clock there).
class _CannedChunkedHc extends _FakeHc {
  _CannedChunkedHc({required this.canned, this.onRead});

  final HcReadOutcome<List<HrSample>> Function(DateTime day) canned;
  final void Function()? onRead;
  var readCount = 0;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)? onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
  }) async {
    readCount++;
    final outcome = canned(day);
    onRead?.call();
    return outcome;
  }
}

class _MemFs {
  final Map<String, String> dayFiles = {};
  String? indexJson;
}

HeartDayDetailStore _detailStore(_MemFs fs) {
  final s = HeartDayDetailStore.testInstance();
  s.debugSetIO(
    readDay: (d) async => fs.dayFiles[d],
    writeDay: (d, j) async => fs.dayFiles[d] = j,
    deleteDay: (d) async => fs.dayFiles.remove(d),
    readIndex: () async => fs.indexJson,
    writeIndex: (j) async => fs.indexJson = j,
  );
  return s;
}

HeartDaySeriesStore _seriesStore(_MemFs fs) {
  final s = HeartDaySeriesStore.testInstance();
  s.debugSetIO(
    readDay: (d) async => fs.dayFiles['series:$d'],
    writeDay: (d, j) async => fs.dayFiles['series:$d'] = j,
    deleteDay: (d) async => fs.dayFiles.remove('series:$d'),
    readIndex: () async => fs.dayFiles['series:index'],
    writeIndex: (j) async => fs.dayFiles['series:index'] = j,
  );
  return s;
}

Future<HealthHistoryStore> _historyStore() async {
  final values = <String, String>{};
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => values[k],
    write: (k, v) async => values[k] = v,
    delete: (k) async => values.remove(k),
  );
  store.bindToAccount('a@b.c');
  return store;
}

class _FakeKv {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async => values[key] = value;
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  late _FakeKv cacheKv;

  setUp(() {
    cacheKv = _FakeKv();
    HeartDataCache.instance.debugReset();
    HeartDataCache.instance.debugSetStore(
      read: cacheKv.read,
      write: cacheKv.write,
      delete: cacheKv.delete,
    );
  });

  tearDown(() {
    HeartDataCache.instance.debugReset();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    required HealthConnectService hc,
    required HeartDaySeriesStore seriesStore,
    required HeartDayDetailStore detailStore,
    required DateTime initialDate,
    required DateTime Function() now,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: hc,
          cache: HeartDataCache.instance,
          historyStore: await _historyStore(),
          seriesStore: seriesStore,
          detailStore: detailStore,
          initialDate: initialDate,
          now: now,
          staleCaptureTrigger: () async => false,
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets(
      'V1: a today load completing after midnight keeps the '
      'cached tail, records no final verdict, and does not '
      'mark the day complete', (tester) async {
    final dec8 = DateTime(2026, 12, 8);
    final dec8Str = _ds(dec8);
    var fakeNow = DateTime(2026, 12, 8, 23, 59, 30);
    // The fuller day is already cached from an earlier load.
    HeartDataCache.instance.apply(
      dec8Str,
      _fullDay(dec8),
      now: DateTime.now().subtract(const Duration(minutes: 10)),
      ownerEmail: 'a@b.c',
    );
    expect(HeartDataCache.instance.snapshot(dec8Str)!.peakBpm, 169);
    final seededTimes = HeartDataCache.instance
        .snapshot(dec8Str)!
        .samples
        .map((s) => s.timeMs)
        .toSet();
    // The re-read lands thin — and the clock crosses midnight
    // while it is in flight.
    final hc = _CannedChunkedHc(
      canned: (day) => HcReadOutcome(
        value: _sliceZero(day),
        windowsTotal: 12,
        windowsLanded: 12,
        windowsMissing: 0,
      ),
      onRead: () => fakeNow = DateTime(2026, 12, 9, 0, 1),
    );
    final detailFs = _MemFs();
    final seriesFs = _MemFs();
    final detailStore = _detailStore(detailFs);
    final seriesStore = _seriesStore(seriesFs);
    await pumpScreen(
      tester,
      hc: hc,
      seriesStore: seriesStore,
      detailStore: detailStore,
      initialDate: dec8,
      now: () => fakeNow,
    );
    expect(hc.readCount, greaterThan(0),
        reason: 'the stale cached day must actually re-read');
    // The union held: the cached tail and peak survive the
    // thinner post-midnight apply.
    final snap = HeartDataCache.instance.snapshot(dec8Str);
    expect(snap, isNotNull);
    expect(snap!.peakBpm, 169,
        reason: 'a started-as-today load union-merges at '
            'completion even after midnight');
    expect(
      snap.samples.map((s) => s.timeMs).toSet(),
      containsAll(seededTimes),
      reason: 'every seeded timestamp survives the union',
    );
    // No finalization: the day was still today when its read
    // began, and its coverage stops at the read-start moment.
    final detail = await detailStore.readDay(dec8Str);
    expect(detail, isNull,
        reason: 'a started-as-today load never finalizes its '
            'day in that load');
    final series = await seriesStore.readDay(dec8Str);
    expect(series == null || !series.complete, isTrue,
        reason: 'the series store must not mark the day '
            'complete from a read capped at its start moment');
  });

  testWidgets(
      'V1b: a today DELTA load crossing midnight keeps the '
      'tail and finalizes nothing; the next open reads the '
      'remaining tail and only then finalizes whole',
      (tester) async {
    final dec8 = DateTime(2026, 12, 8);
    final dec8Str = _ds(dec8);
    var fakeNow = DateTime(2026, 12, 8, 23, 59, 30);
    HeartDataCache.instance.apply(
      dec8Str,
      _fullDay(dec8),
      now: DateTime.now().subtract(const Duration(minutes: 10)),
      ownerEmail: 'a@b.c',
    );
    final detailFs = _MemFs();
    final seriesFs = _MemFs();
    final detailStore = _detailStore(detailFs);
    final seriesStore = _seriesStore(seriesFs);
    // An incomplete persisted series (watermark 20:00) makes
    // the load a bounded delta, not a full read.
    final cutoff =
        DateTime(2026, 12, 8, 20).millisecondsSinceEpoch;
    await seriesStore.writeDay(
      dateStr: dec8Str,
      samples: _fullDay(dec8)
          .where((s) => s.timeMs < cutoff)
          .toList(),
      coveredThroughMs: cutoff,
      complete: false,
      ownerEmail: 'a@b.c',
    );
    await seriesStore.pendingWrites;
    final hc = _CannedChunkedHc(
      canned: (day) => HcReadOutcome(
        value: _sliceZero(day),
        windowsTotal: 12,
        windowsLanded: 12,
        windowsMissing: 0,
      ),
      onRead: () => fakeNow = DateTime(2026, 12, 9, 0, 1),
    );
    await pumpScreen(
      tester,
      hc: hc,
      seriesStore: seriesStore,
      detailStore: detailStore,
      initialDate: dec8,
      now: () => fakeNow,
    );
    expect(hc.readCount, greaterThan(0));
    final snap = HeartDataCache.instance.snapshot(dec8Str);
    expect(snap!.peakBpm, 169,
        reason: 'the delta\'s post-midnight apply still '
            'union-merges over the cached day');
    expect(await detailStore.readDay(dec8Str), isNull,
        reason: 'no finalization from a started-as-today '
            'delta, capped at its start moment');
    final seriesAfter = await seriesStore.readDay(dec8Str);
    expect(seriesAfter == null || !seriesAfter.complete, isTrue);
    // The next open (Dec 9) reads the remaining tail; only
    // that whole read finalizes the day. (The cache is
    // re-stamped stale first — the reopen is hours later,
    // past the cache's 5-minute fresh window.)
    HeartDataCache.instance.apply(
      dec8Str,
      _fullDay(dec8),
      now: DateTime.now().subtract(const Duration(minutes: 10)),
      ownerEmail: 'a@b.c',
    );
    fakeNow = DateTime(2026, 12, 9, 10);
    // The next OPEN: unmount the screen first — a same-type
    // pumpWidget would reuse the live State and no new load
    // would ever fire (the reopen is a fresh mount by
    // definition).
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    final hc2 = _CannedChunkedHc(
      canned: (day) => HcReadOutcome(
        value: _fullDay(day),
        windowsTotal: 12,
        windowsLanded: 12,
        windowsMissing: 0,
      ),
    );
    await pumpScreen(
      tester,
      hc: hc2,
      seriesStore: seriesStore,
      detailStore: detailStore,
      initialDate: dec8,
      now: () => fakeNow,
    );
    await detailStore.pendingWrites;
    expect(hc2.readCount, greaterThan(0),
        reason: 'the reopen actually re-reads the unfinished day');
    final verdict = await detailStore.readDay(dec8Str);
    expect(verdict, isNotNull);
    expect(verdict!.isFinal, isTrue,
        reason: 'the whole past-day read finalizes');
    expect(verdict.peakBpm, 169);
  });

  testWidgets(
      'V1c: the load classification cannot split across a '
      'midnight crossing between the load\'s own clock reads '
      '(VERA-HEART3: the delta bound and startedAsToday used '
      'to read the clock at different moments)',
      (tester) async {
    final dec8 = DateTime(2026, 12, 8);
    final dec8Str = _ds(dec8);
    // A sequence clock: every call lands one second later,
    // starting just before midnight — the crossing falls
    // BETWEEN the load's own clock reads, which is exactly
    // the split the one-snapshot rule closes. Calibrated
    // against both trees (Dec 9, 2026): the first Dec-9
    // value is call 3, which lands between the pre-fix
    // load's separate classification reads — that tree
    // finalizes the day and this test is red there; on the
    // revised production the single entry snapshot is
    // call 1 (Dec 8) and no later call can reclassify the
    // load.
    var clockCalls = 0;
    DateTime seqNow() {
      clockCalls++;
      return DateTime(2026, 12, 8, 23, 59, 57)
          .add(Duration(seconds: clockCalls));
    }

    HeartDataCache.instance.apply(
      dec8Str,
      _fullDay(dec8),
      now: DateTime.now().subtract(const Duration(minutes: 10)),
      ownerEmail: 'a@b.c',
    );
    final detailFs = _MemFs();
    final seriesFs = _MemFs();
    final detailStore = _detailStore(detailFs);
    final seriesStore = _seriesStore(seriesFs);
    final cutoff = DateTime(2026, 12, 8, 20).millisecondsSinceEpoch;
    await seriesStore.writeDay(
      dateStr: dec8Str,
      samples:
          _fullDay(dec8).where((s) => s.timeMs < cutoff).toList(),
      coveredThroughMs: cutoff,
      complete: false,
      ownerEmail: 'a@b.c',
    );
    await seriesStore.pendingWrites;
    var callsAtRead = -1;
    final hc = _CannedChunkedHc(
      canned: (day) => HcReadOutcome(
        value: _sliceZero(day),
        windowsTotal: 12,
        windowsLanded: 12,
        windowsMissing: 0,
      ),
      onRead: () => callsAtRead = clockCalls,
    );
    await pumpScreen(
      tester,
      hc: hc,
      seriesStore: seriesStore,
      detailStore: detailStore,
      initialDate: dec8,
      now: seqNow,
    );
    expect(callsAtRead, greaterThan(0),
        reason: 'the reader was actually invoked (the '
            'calibration above keys off its call count)');
    expect(hc.readCount, greaterThan(0));
    final snap = HeartDataCache.instance.snapshot(dec8Str);
    expect(snap!.peakBpm, 169,
        reason: 'the union-merge still holds the cached day');
    expect(await detailStore.readDay(dec8Str), isNull,
        reason: 'a load that began as today never finalizes '
            'its day in that load — its classification comes '
            'from ONE load-start snapshot, so a midnight '
            'crossing between the old code\'s separate reads '
            'cannot reclassify it as a past-day load');
    final seriesAfter = await seriesStore.readDay(dec8Str);
    expect(seriesAfter == null || !seriesAfter.complete, isTrue);
  });

  testWidgets(
      'V2: a partial past-day read leaves a refillable verdict',
      (tester) async {
    final dec7 = DateTime(2026, 12, 7);
    final dec7Str = _ds(dec7);
    final pinnedNow = DateTime(2026, 12, 8, 23, 5);
    // Partial: every window attempted (no budget cut, none
    // unanswered) but three windows missing.
    final detailFsP = _MemFs();
    final detailStoreP = _detailStore(detailFsP);
    await pumpScreen(
      tester,
      hc: _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: _fullDay(day),
          partialCode: 'HR_SAMPLES_PARTIAL',
          windowsTotal: 12,
          windowsLanded: 9,
          windowsMissing: 3,
        ),
      ),
      seriesStore: _seriesStore(_MemFs()),
      detailStore: detailStoreP,
      initialDate: dec7,
      now: () => pinnedNow,
    );
    final partialDetail = await detailStoreP.readDay(dec7Str);
    expect(partialDetail == null || !partialDetail.isFinal, isTrue,
        reason: 'a partial read must never freeze the day as '
            'final (got isFinal=${partialDetail?.isFinal})');
  });

  testWidgets('V2b: a clean whole past-day read still finalizes',
      (tester) async {
    final dec7 = DateTime(2026, 12, 7);
    final dec7Str = _ds(dec7);
    final pinnedNow = DateTime(2026, 12, 8, 23, 5);
    final detailFsC = _MemFs();
    final detailStoreC = _detailStore(detailFsC);
    await pumpScreen(
      tester,
      hc: _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: _fullDay(day),
          windowsTotal: 12,
          windowsLanded: 12,
          windowsMissing: 0,
        ),
      ),
      seriesStore: _seriesStore(_MemFs()),
      detailStore: detailStoreC,
      initialDate: dec7,
      now: () => pinnedNow,
    );
    final cleanDetail = await detailStoreC.readDay(dec7Str);
    expect(cleanDetail, isNotNull);
    expect(cleanDetail!.isFinal, isTrue,
        reason: 'a clean whole-day read still finalizes');
  });

  testWidgets(
      'V3: a zero-only read stamps no freshness and persists '
      'nothing', (tester) async {
    final dec8 = DateTime(2026, 12, 8);
    final pinnedNow = DateTime(2026, 12, 8, 23, 5);
    await pumpScreen(
      tester,
      hc: _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: _zeroDay(day),
          windowsTotal: 12,
          windowsLanded: 12,
          windowsMissing: 0,
        ),
      ),
      seriesStore: _seriesStore(_MemFs()),
      detailStore: _detailStore(_MemFs()),
      initialDate: dec8,
      now: () => pinnedNow,
    );
    expect(HeartDataCache.instance.lastSyncAt, isNull,
        reason: 'zero-only data is a failed read: no freshness '
            'stamp');
    expect(cacheKv.values, isEmpty,
        reason: 'zero-only data persists no cache blob');
  });

  testWidgets('V3c: a valid clean read still stamps freshness',
      (tester) async {
    final dec8 = DateTime(2026, 12, 8);
    final pinnedNow = DateTime(2026, 12, 8, 23, 5);
    await pumpScreen(
      tester,
      hc: _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: _fullDay(day),
          windowsTotal: 12,
          windowsLanded: 12,
          windowsMissing: 0,
        ),
      ),
      seriesStore: _seriesStore(_MemFs()),
      detailStore: _detailStore(_MemFs()),
      initialDate: dec8,
      now: () => pinnedNow,
    );
    expect(HeartDataCache.instance.lastSyncAt, isNotNull,
        reason: 'a valid clean read still stamps freshness');
  });

  testWidgets(
      'V3b: a zero-only past-day read records no verdict and '
      'no series coverage', (tester) async {
    final dec7 = DateTime(2026, 12, 7);
    final dec7Str = _ds(dec7);
    final pinnedNow = DateTime(2026, 12, 8, 23, 5);
    final detailFs = _MemFs();
    final seriesFs = _MemFs();
    final detailStore = _detailStore(detailFs);
    final seriesStore = _seriesStore(seriesFs);
    await pumpScreen(
      tester,
      hc: _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: _zeroDay(day),
          windowsTotal: 12,
          windowsLanded: 12,
          windowsMissing: 0,
        ),
      ),
      seriesStore: seriesStore,
      detailStore: detailStore,
      initialDate: dec7,
      now: () => pinnedNow,
    );
    expect(await detailStore.readDay(dec7Str), isNull,
        reason: 'zero-only data finalizes nothing');
    final series = await seriesStore.readDay(dec7Str);
    expect(series == null || series.coveredThroughMs == 0, isTrue,
        reason: 'zero-only data moves no clean watermark');
  });
}
