import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/heart_history_backfill.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';

/// Heart History Cache (Dec 6, 2026) — ACCEPTANCE A/B/C/D/E
/// proofs: the finalized-day detail bundle is byte-identical
/// to the read path's own derivation; a finalized past day
/// paints with ZERO Health Connect calls (open and refresh);
/// a summary-only verdict paints its stored state instantly;
/// an unfinalized past day fetches once and finalizes; a hard
/// failure never finalizes; the backfill walks oldest-gap-
/// first, bounded, and stops on a hard failure.

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime _daysAgo(int n) {
  final t = DateTime.now();
  return DateTime(t.year, t.month, t.day - n);
}

class _MemFs {
  final Map<String, String> dayFiles = {};
  String? indexJson;
}

HeartDayDetailStore _detailStore(
  _MemFs fs, {
  Future<void>? indexGate,
  Future<void>? dayGate,
}) {
  final s = HeartDayDetailStore.testInstance();
  s.debugSetIO(
    readDay: (d) async {
      if (dayGate != null) await dayGate;
      return fs.dayFiles[d];
    },
    writeDay: (d, j) async => fs.dayFiles[d] = j,
    deleteDay: (d) async => fs.dayFiles.remove(d),
    readIndex: () async {
      if (indexGate != null) await indexGate;
      return fs.indexJson;
    },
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

/// HC fake over the RANGE path the chunked reader runs on:
/// records every requested range and every aggregate call, so
/// a test can prove a finalized day costs ZERO Health Connect
/// calls of any kind.
class _FakeHc extends HealthConnectService {
  _FakeHc({required this.samplesFor});

  final List<HrSample> Function() samplesFor;
  final List<(int, int)> rangeRequests = [];
  bool Function(int startMs, int endMs)? failWhen;
  int aggregateCalls = 0;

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
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome({
    required int startMs,
    required int endMs,
  }) async {
    rangeRequests.add((startMs, endMs));
    if (failWhen != null && failWhen!(startMs, endMs)) {
      return HcReadOutcome(
        value: const [],
        errorCode: 'HR_SAMPLES_READ_FAILED',
      );
    }
    return HcReadOutcome(
      value: samplesFor()
          .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
          .toList(),
    );
  }

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async {
    aggregateCalls++;
    return HcReadOutcome(value: const []);
  }

  /// The distinct calendar days (local) this fake was asked to
  /// read, in first-request order.
  List<String> get readDays {
    final seen = <String>[];
    for (final r in rangeRequests) {
      final d = _ds(DateTime.fromMillisecondsSinceEpoch(r.$1));
      if (!seen.contains(d)) seen.add(d);
    }
    return seen;
  }
}

/// A fixture day: half-hourly samples, 58 bpm in the asleep
/// window, 74 awake, plus a three-reading spike cluster at
/// 14:00 (128 / 134 / 121) so the day has real spike events.
List<HrSample> _daySamples(DateTime day) {
  final out = <HrSample>[];
  final start = DateTime(day.year, day.month, day.day);
  for (var m = 30; m < 24 * 60; m += 30) {
    final hour = m ~/ 60;
    final bpm = (hour < 7 || hour >= 23) ? 58 : 74;
    out.add(
      HrSample(
        timeMs: start.add(Duration(minutes: m)).millisecondsSinceEpoch,
        bpm: bpm,
      ),
    );
  }
  for (var i = 0; i < 3; i++) {
    out.add(
      HrSample(
        timeMs: start
            .add(Duration(hours: 14, minutes: i * 2))
            .millisecondsSinceEpoch,
        bpm: [128, 134, 121][i],
      ),
    );
  }
  out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return out;
}

Future<HealthHistoryStore> _historyStore(List<DailyBiometrics> rows) async {
  final values = <String, String>{};
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => values[k],
    write: (k, v) async => values[k] = v,
    delete: (k) async => values.remove(k),
  );
  if (rows.isNotEmpty) await store.mergeRefresh(rows);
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
  // The HeartDataCache KV seam, injected exactly as the
  // instant-load harness injects it: without it the cache's
  // warm reads real SharedPreferences and the screen's init
  // never reaches its load.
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

  group('A/E1: bundle computation is the read path\'s own', () {
    test('stored summaries, card, and events equal fromSamples '
        'field for field; buckets are the samples\' own minute '
        'statistics; a 0 bpm sample never enters', () {
      final day = DateTime(2026, 12, 5);
      final samples = _daySamples(day);
      final withZero = [
        ...samples,
        HrSample(
          timeMs: DateTime(2026, 12, 5, 9, 15).millisecondsSinceEpoch,
          bpm: 0,
        ),
      ];
      final detail = HeartDayDetail.fromSamples(
        dateStr: '2026-12-05',
        samples: withZero,
        partial: false,
        readComplete: true,
      );
      final derived = HeartDayData.fromSamples(samples);
      expect(detail.verdict, HeartDayVerdict.detail);
      expect(detail.awakeAvg, derived.awakeAvg);
      expect(detail.asleepAvg, derived.asleepAvg);
      expect(detail.peakBpm, derived.peakBpm);
      expect(detail.latest?.timeMs, derived.latest?.timeMs);
      expect(detail.latest?.bpm, derived.latest?.bpm);
      expect(detail.spikesCard.maxBpm, derived.spikesCard.maxBpm);
      expect(detail.spikesCard.spikeCount, derived.spikesCard.spikeCount);
      expect(detail.spikesCard.maxDelta, derived.spikesCard.maxDelta);
      expect(detail.spikesCard.baselineP10, derived.spikesCard.baselineP10);
      expect(detail.spikeEvents.length, derived.spikeEvents.length);
      for (var i = 0; i < detail.spikeEvents.length; i++) {
        expect(
          detail.spikeEvents[i].startTimeMs,
          derived.spikeEvents[i].startTimeMs,
        );
        expect(
          detail.spikeEvents[i].endTimeMs,
          derived.spikeEvents[i].endTimeMs,
        );
        expect(detail.spikeEvents[i].peakBpm, derived.spikeEvents[i].peakBpm);
        expect(
          detail.spikeEvents[i].jumpDelta,
          derived.spikeEvents[i].jumpDelta,
        );
      }
      // Buckets: the 14:02 minute holds exactly one sample
      // (134) — its avg/min/max are that sample; no bucket
      // anywhere carries a non-positive stat (the 0 bpm
      // sample at 09:15 forms no bucket of its own and does
      // not move the 09:00 bucket's stats: samples at 09:00
      // and 09:30 are both 74).
      final spikeMinute = detail.buckets.where(
        (b) => b.timeMs == DateTime(2026, 12, 5, 14, 2).millisecondsSinceEpoch,
      );
      expect(spikeMinute, hasLength(1));
      expect(spikeMinute.single.avgBpm, 134);
      expect(spikeMinute.single.minBpm, 134);
      expect(spikeMinute.single.maxBpm, 134);
      expect(detail.buckets.every((b) => b.minBpm > 0), isTrue);
      final nine = detail.buckets.where(
        (b) => b.timeMs == DateTime(2026, 12, 5, 9, 0).millisecondsSinceEpoch,
      );
      expect(nine.single.avgBpm, 74);
      // The day-data conversion carries the examined flag and
      // the stored values, never the summary-only marker.
      final dayData = detail.toDayData();
      expect(dayData.finalizedDetail, isTrue);
      expect(dayData.storedSummaryOnly, isFalse);
      expect(dayData.hasExaminedSpikeData, isTrue);
      expect(dayData.awakeAvg, derived.awakeAvg);
      expect(dayData.spikeEvents.length, derived.spikeEvents.length);
    });

    test('store round-trip: a written verdict reads back '
        'byte-identical; an owner mismatch drops it', () async {
      final fs = _MemFs();
      final store = _detailStore(fs);
      final day = DateTime(2026, 12, 5);
      final detail = HeartDayDetail.fromSamples(
        dateStr: '2026-12-05',
        samples: _daySamples(day),
        partial: true,
        readComplete: true,
      );
      await store.writeDetail(detail, ownerEmail: 'a@b.c');
      await store.pendingWrites;
      expect(fs.dayFiles.keys, contains('2026-12-05'));
      expect(fs.indexJson, contains(heartHistoryCacheMarker));

      final back = await store.readDay('2026-12-05');
      expect(back, isNotNull);
      expect(back!.verdict, HeartDayVerdict.detail);
      expect(back.partial, isTrue);
      expect(back.awakeAvg, detail.awakeAvg);
      expect(back.buckets.length, detail.buckets.length);
      expect(back.spikeEvents.length, detail.spikeEvents.length);
      expect(store.hasVerdict('2026-12-05'), isTrue);

      await store.clearIfOwnerMismatch('other@x.y');
      expect(store.peekDay('2026-12-05'), isNull);
      expect(store.hasVerdict('2026-12-05'), isFalse);
    });

    test('a summaryOnly verdict round-trips with its partial '
        'flag', () async {
      final fs = _MemFs();
      final store = _detailStore(fs);
      await store.writeDetail(
        HeartDayDetail.summaryOnly(dateStr: '2026-12-04', partial: true),
        ownerEmail: 'a@b.c',
      );
      await store.pendingWrites;
      final back = await store.readDay('2026-12-04');
      expect(back!.verdict, HeartDayVerdict.summaryOnly);
      expect(back.partial, isTrue);
      expect(back.buckets, isEmpty);
    });
  });

  group('D: the Heart screen open path', () {
    Future<void> pumpScreen(
      WidgetTester tester, {
      required _FakeHc hc,
      required HealthHistoryStore store,
      required HeartDaySeriesStore seriesStore,
      required HeartDayDetailStore detailStore,
      required DateTime initialDate,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: HeartScreen(
            email: 'a@b.c',
            healthConnectService: hc,
            cache: HeartDataCache.instance,
            historyStore: store,
            seriesStore: seriesStore,
            detailStore: detailStore,
            initialDate: initialDate,
            staleCaptureTrigger: () async => false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('D1: a detail-finalized past day paints its bundle with '
        'ZERO Health Connect calls — open and refresh', (tester) async {
      final day = _daysAgo(3);
      final dStr = _ds(day);
      final samples = _daySamples(day);
      final derived = HeartDayData.fromSamples(samples);
      final detailFs = _MemFs();
      final detailStore = _detailStore(detailFs);
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: samples,
          partial: false,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      // A hostile fake: any read would return junk values and
      // be recorded. A finalized day must never consult it.
      final hc = _FakeHc(samplesFor: () => const []);
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      expect(hc.rangeRequests, isEmpty);
      expect(hc.aggregateCalls, 0);
      expect(find.text('Asleep ${derived.asleepAvg} bpm'), findsOneWidget);
      expect(
        find.text(
          'Last ${derived.latest!.bpm} bpm · '
          '${formatHrTime(derived.latest!.timeMs)}',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          '${derived.spikesCard.spikeCount} '
          'significant spikes',
        ),
        findsOneWidget,
      );
      expect(find.text('Peak ${derived.peakBpm} bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsNothing);
      expect(find.text('Updating sync data...'), findsNothing);
      // Refresh does not re-read a final day either.
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(hc.rangeRequests, isEmpty);
      expect(hc.aggregateCalls, 0);
    });

    testWidgets('cold open waits for a delayed finalized past-day index',
        (tester) async {
      final day = _daysAgo(3);
      final fs = _MemFs();
      final persisted = _detailStore(fs);
      final samples = _daySamples(day);
      await persisted.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: _ds(day),
          samples: samples,
          partial: false,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      await persisted.pendingWrites;

      final indexGate = Completer<void>();
      final hc = _FakeHc(samplesFor: () => const []);
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: _detailStore(fs, indexGate: indexGate.future),
        initialDate: day,
      );
      final readsBeforeWarm = hc.rangeRequests.length;
      indexGate.complete();
      await tester.pump();

      expect(readsBeforeWarm, 0);
      expect(hc.rangeRequests, isEmpty);
      expect(hc.aggregateCalls, 0);
      expect(find.text('Peak ${HeartDayData.fromSamples(samples).peakBpm} bpm'),
          findsOneWidget);
    });

    testWidgets('a wedged past-day index releases the live read at 250 ms',
        (tester) async {
      final day = _daysAgo(3);
      final indexGate = Completer<void>();
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: _detailStore(_MemFs(), indexGate: indexGate.future),
        initialDate: day,
      );
      await tester.pump(const Duration(milliseconds: 149));
      final readsBeforeBound = hc.rangeRequests.length;
      await tester.pump(const Duration(milliseconds: 1));
      final readsAtBound = hc.rangeRequests.length;
      indexGate.complete();
      await tester.pump();

      expect(readsBeforeBound, 0);
      expect(readsAtBound, greaterThan(0));
    });

    testWidgets('a wedged eager day read does not bypass the warm timeout',
        (tester) async {
      final day = _daysAgo(1);
      final fs = _MemFs();
      final samples = _daySamples(day);
      final persisted = _detailStore(fs);
      await persisted.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: _ds(day),
          samples: samples,
          partial: false,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      await persisted.pendingWrites;

      final dayGate = Completer<void>();
      final hc = _FakeHc(samplesFor: () => samples);
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: _detailStore(fs, dayGate: dayGate.future),
        initialDate: day,
      );
      await tester.pump(const Duration(milliseconds: 150));
      final liveReadStarted = hc.rangeRequests.isNotEmpty;
      dayGate.complete();
      await tester.pump();

      expect(liveReadStarted, isTrue);
    });

    testWidgets('D4: a partial detail verdict is refillable under '
        'the corrected finality — the open re-reads, and when the '
        'refill lands empty the stored bundle and its banner are '
        'the paint that stands (VERA-HEART2 rework: the old D4 '
        'asserted zero reads because partial+readComplete was '
        'final; that premise is the defect Vera cited)',
        (tester) async {
      final day = _daysAgo(3);
      final dStr = _ds(day);
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _daySamples(day),
          partial: true,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      final hc = _FakeHc(samplesFor: () => const []);
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      // The corrected behavior: the refillable verdict re-reads.
      expect(hc.rangeRequests, isNotEmpty);
      // The refill landed EMPTY: the paint never drops below
      // the stored bundle — bundle data and its honest banner
      // stand together (the pre-fix paint showed the no-readings
      // state with the bundle stranded on disk).
      expect(find.text('Peak 134 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsOneWidget);
      // And the stored verdict stays refillable — an empty
      // refill never closes the day.
      final verdict = await detailStore.readDay(dStr);
      expect(verdict, isNotNull);
      expect(verdict!.isFinal, isFalse);
      expect(verdict.partial, isTrue);
    });

    testWidgets('D4b: a HARD-FAILED refill still paints the '
        'stored bundle, with the failure sentence as its banner '
        '(VERA-HEART3: the failed terminal state must not '
        'suppress the bundle the fallback selected)',
        (tester) async {
      final day = _daysAgo(3);
      final dStr = _ds(day);
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _daySamples(day),
          partial: true,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      hc.failWhen = (s, e) => true;
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      // The bundle paints WITH the failure indication — the
      // day is in the stored-data-plus-banner state, not the
      // no-data failure state that suppresses the cards.
      expect(find.text('Peak 134 bpm'), findsOneWidget);
      expect(find.text('Could not read heart rate data.'),
          findsOneWidget);
      final verdict = await detailStore.readDay(dStr);
      expect(verdict, isNotNull);
      expect(verdict!.isFinal, isFalse);
    });

    testWidgets('D4c: a PARTIAL-EMPTY refill still paints the '
        'stored bundle with its partial banner (VERA-HEART3)',
        (tester) async {
      final day = _daysAgo(3);
      final dStr = _ds(day);
      final dayStartMs =
          DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _daySamples(day),
          partial: true,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      final hc = _FakeHc(samplesFor: () => const []);
      // Two windows never answer; everything else lands empty:
      // the refill is partial-empty.
      hc.failWhen = (s, e) =>
          s >= dayStartMs + 20 * 3600 * 1000 &&
          e <= dayStartMs + 22 * 3600 * 1000;
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      expect(find.text('Peak 134 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsOneWidget);
      final verdict = await detailStore.readDay(dStr);
      expect(verdict, isNotNull);
      expect(verdict!.isFinal, isFalse);
    });

    testWidgets('D3: a summaryOnly verdict paints the stored summary '
        'instantly with zero Health Connect calls', (tester) async {
      final day = _daysAgo(4);
      final dStr = _ds(day);
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.summaryOnly(dateStr: dStr, partial: false),
        ownerEmail: 'a@b.c',
      );
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore([
          DailyBiometrics(
            date: dStr,
            restingHrBpm: 58,
            spikeCount: 24,
            maxHrBpm: 151,
            minutesOver100: 62,
            minutesOver120: 13,
          ),
        ]),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      expect(hc.rangeRequests, isEmpty);
      expect(hc.aggregateCalls, 0);
      expect(find.text('24 significant spikes'), findsOneWidget);
      expect(find.text('Peak 151 bpm'), findsOneWidget);
      expect(find.text(heartChartSummaryOnlyMessage), findsOneWidget);
      expect(find.text('Updating sync data...'), findsNothing);
    });

    testWidgets('D5/B1: an unfinalized past day fetches once, '
        'finalizes from the partial outcome, and its next '
        'open reads nothing', (tester) async {
      final day = _daysAgo(5);
      final dStr = _ds(day);
      final dayStartMs = DateTime(
        day.year,
        day.month,
        day.day,
      ).millisecondsSinceEpoch;
      final samples = _daySamples(day);
      final detailStore = _detailStore(_MemFs());
      final hc = _FakeHc(samplesFor: () => samples);
      // The 12:00–14:00 window (and its halves) never lands:
      // the day's one fetch is partial.
      hc.failWhen = (s, e) =>
          s >= dayStartMs + 12 * 3600 * 1000 &&
          e <= dayStartMs + 14 * 3600 * 1000;
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      expect(hc.rangeRequests, isNotEmpty);
      await detailStore.pendingWrites;
      final verdict = await detailStore.readDay(dStr);
      expect(verdict, isNotNull);
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.partial, isTrue);
      // The bundle is computed from exactly the samples that
      // landed (the failed window's samples are absent).
      final landed = samples
          .where(
            (s) =>
                s.timeMs < dayStartMs + 12 * 3600 * 1000 ||
                s.timeMs >= dayStartMs + 14 * 3600 * 1000,
          )
          .toList();
      final expected = HeartDayData.fromSamples(landed);
      expect(verdict.awakeAvg, expected.awakeAvg);
      expect(verdict.asleepAvg, expected.asleepAvg);
      expect(verdict.peakBpm, expected.peakBpm);

      // Second open: a fresh screen over a hostile fake reads
      // nothing and paints the bundle.
      final hc2 = _FakeHc(samplesFor: () => const []);
      await pumpScreen(
        tester,
        hc: hc2,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      expect(hc2.rangeRequests, isEmpty);
      expect(hc2.aggregateCalls, 0);
      expect(find.text('Asleep ${expected.asleepAvg} bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsOneWidget);
    });

    testWidgets('B1: a hard-failed fetch never finalizes — the day '
        'stays unfinalized for the next open', (tester) async {
      final day = _daysAgo(6);
      final detailStore = _detailStore(_MemFs());
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      hc.failWhen = (s, e) => true;
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      await detailStore.pendingWrites;
      expect(await detailStore.readDay(_ds(day)), isNull);
      expect(detailStore.hasVerdict(_ds(day)), isFalse);
    });
  });

  group('C: backfill', () {
    HeartHistoryBackfill backfill({
      required _FakeHc hc,
      required HeartDayDetailStore detailStore,
      required HeartDaySeriesStore seriesStore,
      required HealthHistoryStore historyStore,
    }) => HeartHistoryBackfill(
      hc: hc,
      detailStore: detailStore,
      seriesStore: seriesStore,
      historyStore: historyStore,
      now: DateTime.now,
    );

    test('walks oldest-gap-first, skips verdict / '
        'complete-series days, FILLS summary-row days, and '
        'honors the per-run bound', () async {
      final detailStore = _detailStore(_MemFs());
      final seriesStore = _seriesStore(_MemFs());
      // Everything older than day-10 already carries a
      // verdict, so the interesting window is days 1–10.
      for (var n = 11; n <= 180; n++) {
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(dateStr: _ds(_daysAgo(n)), partial: false),
          ownerEmail: 'a@b.c',
        );
      }
      await detailStore.pendingWrites;
      // day-9 already carries a verdict.
      await detailStore.writeDetail(
        HeartDayDetail.summaryOnly(dateStr: _ds(_daysAgo(9)), partial: false),
        ownerEmail: 'a@b.c',
      );
      // day-7 already has a complete raw series.
      final d7 = _daysAgo(7);
      await seriesStore.writeDay(
        dateStr: _ds(d7),
        samples: _daySamples(d7),
        coveredThroughMs: DateTime(
          d7.year,
          d7.month,
          d7.day + 1,
        ).millisecondsSinceEpoch,
        complete: true,
        ownerEmail: 'a@b.c',
      );
      // day-8 has a stored summary row but no series and no
      // verdict — the founder's Dec 5 shape. Under ACCEPTANCE
      // C1's two-condition gap it is a GAP (Vera condition 2
      // discharge): the summary does not close it.
      final history = await _historyStore([
        DailyBiometrics(
          date: _ds(_daysAgo(8)),
          restingHrBpm: 58,
          spikeCount: 3,
          maxHrBpm: 120,
          minutesOver100: 4,
          minutesOver120: 0,
        ),
      ]);
      final hc = _FakeHc(samplesFor: () => _daySamples(_daysAgo(10)));
      final filled = await backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: seriesStore,
        historyStore: history,
      ).fillMissing(maxDays: 1);
      // The bound admits exactly one fill: the OLDEST gap.
      expect(filled, 1);
      expect(hc.readDays, [_ds(_daysAgo(10))]);
      final verdict = await detailStore.readDay(_ds(_daysAgo(10)));
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.partial, isFalse);
      // A second run fills the next-oldest gap — day-8, the
      // summary-row day (newer gaps wait their turn) — proving
      // both the resume state (verdicts themselves) and the
      // C1 gap definition: a summary row alone never closes
      // a gap.
      final hc2 = _FakeHc(samplesFor: () => _daySamples(_daysAgo(8)));
      final filled2 = await backfill(
        hc: hc2,
        detailStore: detailStore,
        seriesStore: seriesStore,
        historyStore: history,
      ).fillMissing(maxDays: 1);
      expect(filled2, 1);
      expect(hc2.readDays.first, _ds(_daysAgo(8)));
      final verdict8 = await detailStore.readDay(_ds(_daysAgo(8)));
      expect(verdict8!.verdict, HeartDayVerdict.detail);
    });

    test('Vera C1 discharge: a disk-only COMPLETE series '
        'closes its gap with zero Health Connect reads',
        () async {
      final fs = _MemFs();
      final detailStore = _detailStore(_MemFs());
      // Everything older than day-10 already carries a
      // verdict, so the scan reaches day-180 first, then
      // day-10.
      for (var n = 11; n <= 179; n++) {
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
              dateStr: _ds(_daysAgo(n)), partial: false),
          ownerEmail: 'a@b.c',
        );
      }
      await detailStore.pendingWrites;
      // day-180's complete series exists ONLY on disk: one
      // store instance writes it, a FRESH instance (same FS)
      // warms over it — the warm preloads today/yesterday
      // only, so the day stays out of memory.
      final writer = _seriesStore(fs);
      final d180 = _daysAgo(180);
      await writer.writeDay(
        dateStr: _ds(d180),
        samples: _daySamples(d180),
        coveredThroughMs: DateTime(d180.year, d180.month, d180.day + 1)
            .millisecondsSinceEpoch,
        complete: true,
        ownerEmail: 'a@b.c',
      );
      await writer.pendingWrites;
      final reader = _seriesStore(fs);
      await reader.warmFromDisk(currentEmail: 'a@b.c');
      expect(reader.peekDay(_ds(d180)), isNull);
      expect(reader.hasDay(_ds(d180)), isTrue);
      final hc = _FakeHc(samplesFor: () => _daySamples(_daysAgo(10)));
      final filled = await backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: reader,
        historyStore: await _historyStore(const []),
      ).fillMissing(maxDays: 1);
      expect(filled, 1);
      // The one fill is day-10; day-180 was never read and
      // needed no verdict (its series stands).
      expect(hc.readDays, [_ds(_daysAgo(10))]);
      expect(detailStore.hasVerdict(_ds(d180)), isFalse);
    });

    test('Vera C1 discharge: a disk-only INCOMPLETE series '
        'joins the fill\'s merge — the bundle holds its '
        'samples', () async {
      final fs = _MemFs();
      final detailStore = _detailStore(_MemFs());
      for (var n = 1; n <= 179; n++) {
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
              dateStr: _ds(_daysAgo(n)), partial: false),
          ownerEmail: 'a@b.c',
        );
      }
      await detailStore.pendingWrites;
      // day-180's disk series holds one lone sample the HC
      // read will not return: 150 bpm at 03:15 (the fixture
      // day's samples land on :00/:30 only, so no timestamp
      // collides with the read's own samples — the merge is
      // per-timestamp with the read winning).
      final writer = _seriesStore(fs);
      final d180 = _daysAgo(180);
      final lone = HrSample(
        timeMs: DateTime(d180.year, d180.month, d180.day, 3, 15)
            .millisecondsSinceEpoch,
        bpm: 150,
      );
      await writer.writeDay(
        dateStr: _ds(d180),
        samples: [lone],
        coveredThroughMs: lone.timeMs,
        complete: false,
        ownerEmail: 'a@b.c',
      );
      await writer.pendingWrites;
      final reader = _seriesStore(fs);
      await reader.warmFromDisk(currentEmail: 'a@b.c');
      expect(reader.peekDay(_ds(d180)), isNull);
      // The HC read returns the standard fixture day (peak
      // 134). If the disk sample joins the merge, the bundle's
      // peak is 150.
      final hc = _FakeHc(samplesFor: () => _daySamples(d180));
      final filled = await backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: reader,
        historyStore: await _historyStore(const []),
      ).fillMissing(maxDays: 1);
      expect(filled, 1);
      final verdict = await detailStore.readDay(_ds(d180));
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.peakBpm, 150);
    });

    test('VERA-HEART2 rework (was Vera C2/B1 discharge): a '
        'partial-empty fill records NOTHING even with a stored '
        'summary behind the day; a later clean-empty fill '
        'finalizes summary-only', () async {
      final day = _daysAgo(180);
      final dayStartMs =
          DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
      final detailStore = _detailStore(_MemFs());
      // Every OTHER retention day already carries a final
      // verdict, so the test day is the walk's only gap (a
      // fill that records nothing does not consume the run's
      // budget — the walk would otherwise move on and fill a
      // later gap, which is correct behavior, not this test's
      // subject).
      for (var n = 1; n < 180; n++) {
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
              dateStr: _ds(_daysAgo(n)), partial: false),
          ownerEmail: 'a@b.c',
        );
      }
      await detailStore.pendingWrites;
      final hc = _FakeHc(samplesFor: () => const []);
      // One window never lands and nothing else returns: the
      // fill is partial-empty.
      hc.failWhen = (s, e) =>
          s >= dayStartMs + 20 * 3600 * 1000 &&
          e <= dayStartMs + 22 * 3600 * 1000;
      final bf = backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: _seriesStore(_MemFs()),
        historyStore: await _historyStore([
          DailyBiometrics(
            date: _ds(day),
            restingHrBpm: 58,
            spikeCount: 24,
            maxHrBpm: 151,
            minutesOver100: 62,
            minutesOver120: 13,
          ),
        ]),
      );
      // The partial-empty fill must not freeze the day as a
      // final summary-only: its unread windows may hold the
      // day's data, so the day stays a gap.
      expect(await bf.fillMissing(maxDays: 1), 0);
      expect(detailStore.hasVerdict(_ds(day)), isFalse);
      // A later CLEAN-empty fill (the bridge now answers every
      // window; the day is genuinely empty) is an examined-
      // empty day: the summary-only verdict finalizes.
      hc.failWhen = null;
      expect(await bf.fillMissing(maxDays: 1), 1);
      final verdict = await detailStore.readDay(_ds(day));
      expect(verdict!.verdict, HeartDayVerdict.summaryOnly);
      expect(verdict.partial, isFalse);
      expect(verdict.isFinal, isTrue);
    });

    test('VERA-HEART2: a zero-only fill records no verdict '
        '(a bpm of 0 is a failed read, never a final day)',
        () async {
      final day = _daysAgo(180);
      final detailStore = _detailStore(_MemFs());
      // Only-gap seeding, as in the partial-empty test above.
      for (var n = 1; n < 180; n++) {
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
              dateStr: _ds(_daysAgo(n)), partial: false),
          ownerEmail: 'a@b.c',
        );
      }
      await detailStore.pendingWrites;
      final hc = _FakeHc(
        samplesFor: () => [
          for (final s in _daySamples(day))
            HrSample(timeMs: s.timeMs, bpm: 0),
        ],
      );
      final filled = await backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: _seriesStore(_MemFs()),
        historyStore: await _historyStore(const []),
      ).fillMissing(maxDays: 1);
      expect(filled, 0);
      expect(detailStore.hasVerdict(_ds(day)), isFalse,
          reason: 'the day stays a gap for a later honest fill');
    });

    test('a hard failure stops the run and finalizes nothing', () async {
      final detailStore = _detailStore(_MemFs());
      final hc = _FakeHc(samplesFor: () => const []);
      hc.failWhen = (s, e) => true;
      final filled = await backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: _seriesStore(_MemFs()),
        historyStore: await _historyStore(const []),
      ).fillMissing();
      expect(filled, 0);
      // Only the oldest gap was attempted.
      expect(hc.readDays, [_ds(_daysAgo(180))]);
      expect(detailStore.hasVerdict(_ds(_daysAgo(180))), isFalse);
    });

    test('a partial fill finalizes as a partial detail '
        'verdict', () async {
      final day = _daysAgo(180);
      final dayStartMs = DateTime(
        day.year,
        day.month,
        day.day,
      ).millisecondsSinceEpoch;
      final detailStore = _detailStore(_MemFs());
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      hc.failWhen = (s, e) =>
          s >= dayStartMs + 20 * 3600 * 1000 &&
          e <= dayStartMs + 22 * 3600 * 1000;
      final filled = await backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: _seriesStore(_MemFs()),
        historyStore: await _historyStore(const []),
      ).fillMissing(maxDays: 1);
      expect(filled, 1);
      final verdict = await detailStore.readDay(_ds(day));
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.partial, isTrue);
    });
  });

  group('D6: spike review for a finalized day', () {
    testWidgets('lists the bundle\'s stored events under the ruled '
        'stored-detail intro, never re-derived from buckets', (tester) async {
      final day = DateTime(2026, 12, 5);
      final detail = HeartDayDetail.fromSamples(
        dateStr: '2026-12-05',
        samples: _daySamples(day),
        partial: false,
        readComplete: true,
      );
      expect(detail.spikeEvents, isNotEmpty);
      await tester.pumpWidget(
        MaterialApp(
          home: HeartSpikeReviewScreen(
            samples: const [],
            dateStr: '2026-12-05',
            heartData: detail.toDayData(),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(spikeReviewSavedEventsHeader), findsOneWidget);
      expect(
        find.text(
          detail.spikeEvents.length == 1
              ? spikeReviewSavedDetailIntroSingular
              : spikeReviewSavedDetailIntroPlural,
        ),
        findsOneWidget,
      );
      expect(find.text(spikeReviewSavedIntroPlural), findsNothing);
      expect(find.text(spikeReviewSavedIntroSingular), findsNothing);
    });
  });
}
