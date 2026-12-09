import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';

/// Heart Instant Load (Dec 6, 2026) — ACCEPTANCE B/C/D/E
/// proofs: the delta reader's bounds and coverage, the
/// screen's local-first paint (zero reads for complete and
/// fresh days), the delta-only refresh, and the aggregate
/// chart painting while a raw read is still in flight.

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

class _MemSeriesFs {
  final Map<String, String> dayFiles = {};
  String? indexJson;

  HeartDaySeriesStore newStore() {
    final s = HeartDaySeriesStore.testInstance();
    s.debugSetIO(
      readDay: (d) async => dayFiles[d],
      writeDay: (d, j) async => dayFiles[d] = j,
      deleteDay: (d) async => dayFiles.remove(d),
      readIndex: () async => indexJson,
      writeIndex: (j) async => indexJson = j,
    );
    return s;
  }
}

/// HC fake: scripts the RANGE path the chunked reader runs
/// over, records every requested range, and scripts the
/// aggregates call. [gate] holds range reads open until the
/// test completes it.
class _FakeHc extends HealthConnectService {
  _FakeHc({required this.samplesFor});

  final List<HrSample> Function() samplesFor;
  final List<(int, int)> rangeRequests = [];
  Completer<void>? gate;
  bool Function(int startMs, int endMs)? failWhen;
  List<HrMinuteBucket> buckets = const [];
  int aggregateCalls = 0;

  @override
  Future<HcAvailability> probeAvailability() async =>
      const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: true,
      );

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    rangeRequests.add((startMs, endMs));
    final g = gate;
    if (g != null) await g.future;
    if (failWhen != null && failWhen!(startMs, endMs)) {
      return HcReadOutcome(
          value: const [], errorCode: 'HR_SAMPLES_READ_FAILED');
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
    return HcReadOutcome(value: buckets);
  }
}

List<HrSample> _daySamples(DateTime day) {
  final out = <HrSample>[];
  final start = DateTime(day.year, day.month, day.day);
  for (var m = 30; m < 24 * 60; m += 30) {
    final hour = m ~/ 60;
    final bpm = (hour < 7 || hour >= 23) ? 58 : 74;
    out.add(HrSample(
        timeMs: start.add(Duration(minutes: m)).millisecondsSinceEpoch,
        bpm: bpm));
  }
  return out;
}

void main() {
  group('Chunked reader delta bounds (ACCEPTANCE C2)', () {
    final day = DateTime(2026, 12, 5);
    final dayStartMs = day.millisecondsSinceEpoch;

    test('a clean delta reads only its span and vouches its end',
        () async {
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      final from = dayStartMs + 10 * 3600 * 1000;
      final until = dayStartMs + 13 * 3600 * 1000;
      final outcome =
          await hc.readHrDayChunked(day: day, fromMs: from, untilMs: until);
      expect(outcome.errorCode, isNull);
      expect(outcome.partialCode, isNull);
      expect(outcome.windowsTotal, 2);
      expect(outcome.coveredThroughMs, until);
      expect(hc.rangeRequests, [(from, from + 2 * 3600 * 1000), (from + 2 * 3600 * 1000, until)]);
      expect(
          outcome.value.every((s) => s.timeMs >= from && s.timeMs < until),
          isTrue);
    });

    test('a failed second slice stops the clean prefix at its start',
        () async {
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      final from = dayStartMs + 10 * 3600 * 1000;
      final until = dayStartMs + 13 * 3600 * 1000;
      final secondSliceStart = from + 2 * 3600 * 1000;
      hc.failWhen = (s, e) => s >= secondSliceStart && s < until;
      final outcome =
          await hc.readHrDayChunked(day: day, fromMs: from, untilMs: until);
      expect(outcome.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(outcome.coveredThroughMs, secondSliceStart);
      expect(outcome.value, isNotEmpty);
    });

    test('the unbounded read is unchanged: 12 clock-hour windows, '
        'coverage to the day end', () async {
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      final outcome = await hc.readHrDayChunked(day: day);
      expect(outcome.errorCode, isNull);
      expect(outcome.windowsTotal, 12);
      expect(hc.rangeRequests.length, 12);
      expect(hc.rangeRequests.first,
          (dayStartMs, dayStartMs + 2 * 3600 * 1000));
      expect(outcome.coveredThroughMs,
          dayStartMs + 24 * 3600 * 1000);
    });

    test('an already-covered delta reads nothing and is clean',
        () async {
      final hc = _FakeHc(samplesFor: () => _daySamples(day));
      final at = dayStartMs + 5 * 3600 * 1000;
      final outcome =
          await hc.readHrDayChunked(day: day, fromMs: at, untilMs: at);
      expect(outcome.errorCode, isNull);
      expect(outcome.windowsTotal, 0);
      expect(outcome.coveredThroughMs, at);
      expect(hc.rangeRequests, isEmpty);
    });
  });

  group('Heart screen instant load (ACCEPTANCE B/C/D/E)', () {
    setUp(() {
      HeartDataCache.instance.debugReset();
    });

    Future<void> pumpScreen(
      WidgetTester tester, {
      required _FakeHc hc,
      required HealthHistoryStore store,
      required HeartDaySeriesStore seriesStore,
      required DateTime initialDate,
      DateTime Function()? now,
    }) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          now: now,
          email: 'a@b.c',
          healthConnectService: hc,
          cache: HeartDataCache.instance,
          historyStore: store,
          seriesStore: seriesStore,
          initialDate: initialDate,
          staleCaptureTrigger: () async => false,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<HealthHistoryStore> emptyStore() async {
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

    testWidgets(
        'B/C1: a complete past day paints from the local series '
        'with ZERO reads — refresh included', (tester) async {
      final today = DateTime.now();
      final yesterday = DateTime(today.year, today.month, today.day - 1);
      final yStr = _ds(yesterday);
      final samples = _daySamples(yesterday);
      final fs = _MemSeriesFs();
      final seriesStore = fs.newStore();
      await seriesStore.writeDay(
        dateStr: yStr,
        samples: samples,
        coveredThroughMs:
            DateTime(yesterday.year, yesterday.month, yesterday.day + 1)
                .millisecondsSinceEpoch,
        complete: true,
        ownerEmail: 'a@b.c',
      );
      final hc = _FakeHc(samplesFor: () => samples);
      await pumpScreen(
        tester,
        hc: hc,
        store: await emptyStore(),
        seriesStore: seriesStore,
        initialDate: yesterday,
      );
      expect(hc.rangeRequests, isEmpty);
      expect(hc.aggregateCalls, 0);
      final derived = HeartDayData.fromSamples(samples);
      expect(find.text('Asleep ${derived.asleepAvg} bpm'), findsOneWidget);
      expect(find.text(heartChartSummaryOnlyMessage), findsNothing);
      // Refresh on a complete day reads nothing either.
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(hc.rangeRequests, isEmpty);
    });

    testWidgets(
        'B/C2: today with a fresh watermark paints with zero reads',
        (tester) async {
      final nowReal = DateTime.now();
      final today = DateTime(nowReal.year, nowReal.month, nowReal.day);
      final tStr = _ds(today);
      final samples = _daySamples(today);
      final fs = _MemSeriesFs();
      final seriesStore = fs.newStore();
      await seriesStore.writeDay(
        dateStr: tStr,
        samples: samples,
        coveredThroughMs:
            nowReal.millisecondsSinceEpoch - 60 * 1000, // 1 min ago
        complete: false,
        ownerEmail: 'a@b.c',
      );
      final hc = _FakeHc(samplesFor: () => samples);
      await pumpScreen(
        tester,
        hc: hc,
        store: await emptyStore(),
        seriesStore: seriesStore,
        initialDate: today,
        now: () => today,
      );
      expect(hc.rangeRequests, isEmpty);
      final derived = HeartDayData.fromSamples(samples);
      expect(find.text('Asleep ${derived.asleepAvg} bpm'), findsOneWidget);
    });

    testWidgets(
        'C2: today with a stale watermark reads ONLY the delta '
        'span and advances the watermark', (tester) async {
      final nowReal = DateTime.now();
      var coveredBefore =
          nowReal.millisecondsSinceEpoch - 2 * 3600 * 1000; // 2h ago
      // The fixture day is the calendar day containing the stale
      // watermark. Early in a local day (and in UTC CI runners)
      // "2h ago" falls on the previous calendar day; the scenario
      // is about the watermark's own day either way, so the
      // screen's injected "today" is that day. (Gate delta,
      // VC 100248: this test and the C-1 test below failed the
      // TEMP CI Test step under TZ=UTC while passing under
      // TZ=America/Denver.)
      final coveredDay =
          DateTime.fromMillisecondsSinceEpoch(coveredBefore);
      var today =
          DateTime(coveredDay.year, coveredDay.month, coveredDay.day);
      // Early-day mirror guard (gate delta, VC 100259 — the
      // C-1 VC 100253 guard's mirror image): when the stale
      // watermark lands in the fixture day's first 30 minutes,
      // the stored base series (fixture samples before the
      // watermark) is EMPTY — the fixture's first sample is at
      // 00:30 — so the screen's init seed finds no data, _init
      // takes its cold path through the cache's disk warm, and
      // that platform-channel read never answers inside a
      // widget test's pump budget: the load never starts and
      // the screen issues no read at all. TEMP CI run
      // 48264088341 failed on exactly this twice (Test steps in
      // the 02:00–02:30 local window; the green runs that night
      // tallied outside it). Use the previous day with a 22:00
      // watermark — the identical shape the post-midnight runs
      // (watermark late in the previous day) already pass with.
      if (coveredBefore <=
          today.millisecondsSinceEpoch + 30 * 60 * 1000) {
        today = DateTime(today.year, today.month, today.day - 1);
        coveredBefore =
            DateTime(today.year, today.month, today.day + 1)
                    .millisecondsSinceEpoch -
                2 * 3600 * 1000;
      }
      final tStr = _ds(today);
      final samples = _daySamples(today);
      final fs = _MemSeriesFs();
      final seriesStore = fs.newStore();
      await seriesStore.writeDay(
        dateStr: tStr,
        samples: samples
            .where((s) => s.timeMs < coveredBefore)
            .toList(),
        coveredThroughMs: coveredBefore,
        complete: false,
        ownerEmail: 'a@b.c',
      );
      final hc = _FakeHc(samplesFor: () => samples);
      await pumpScreen(
        tester,
        hc: hc,
        store: await emptyStore(),
        seriesStore: seriesStore,
        initialDate: today,
        now: () => today,
      );
      expect(hc.rangeRequests, isNotEmpty);
      final expectFrom =
          coveredBefore - 15 * 60 * 1000; // watermark − overlap
      expect(hc.rangeRequests.first.$1, expectFrom);
      expect(
          hc.rangeRequests
              .every((r) => r.$1 >= expectFrom && r.$2 <= nowReal.millisecondsSinceEpoch + 1000),
          isTrue);
      expect(hc.rangeRequests.length, lessThanOrEqualTo(3));
      final after = seriesStore.peekDay(tStr);
      expect(after, isNotNull);
      expect(after!.coveredThroughMs,
          greaterThan(coveredBefore));
      // The merged series holds every fixture sample up to the
      // read's moment (the fixture's later samples are in the
      // future — no read can return them yet).
      final expectedCount = samples
          .where((s) => s.timeMs <= nowReal.millisecondsSinceEpoch)
          .length;
      expect(after.samples.length, expectedCount);
    });

    testWidgets(
        'C-1 (Vera): a partial-empty DELTA over a stored series '
        'keeps the series paint — partial line, never the §1 '
        'stale state, never summary-only', (tester) async {
      final nowReal = DateTime.now();
      final rawCoveredBefore =
          nowReal.millisecondsSinceEpoch - 2 * 3600 * 1000; // 2h ago
      // Fixture day = the watermark's calendar day (see the C2
      // test above for why; TZ-hermetic gate delta, VC 100248).
      final coveredDay =
          DateTime.fromMillisecondsSinceEpoch(rawCoveredBefore);
      var today =
          DateTime(coveredDay.year, coveredDay.month, coveredDay.day);
      var rawCovered = rawCoveredBefore;
      // Early-day mirror of the cap below (gate delta,
      // VC 100253): when "2h ago" lands in the day's FIRST
      // 2h30m, no watermark on that day can be both ≥ 2h30m
      // into the day and behind the real clock, so the delta
      // span never forms and the screen issues no read at
      // all. TEMP CI run 47970689751 (TZ=UTC, 02:26 UTC) and
      // a local 02:41 UTC run failed on exactly this while
      // Denver/Auckland/Tokyo passed at the same instant.
      // Use the previous day with its capped watermark — the
      // identical shape a late-evening local run already
      // passes with (rawCovered in the day's last 2.5 hours,
      // capped below).
      final dayStartMs = today.millisecondsSinceEpoch;
      if (rawCovered < dayStartMs + (2 * 3600 + 30 * 60) * 1000) {
        today = DateTime(today.year, today.month, today.day - 1);
        rawCovered = DateTime(today.year, today.month, today.day + 1)
                .millisecondsSinceEpoch -
            (2 * 3600 + 30 * 60) * 1000;
      }
      // The reader clamps a day's delta read at the day end, so
      // the partial shape (one slice lands, the next fails) needs
      // the in-day span to hold two slices: cap the watermark at
      // day end − 2h30m. Only binds when "2h ago" lands in the
      // day's last 2.5 hours (e.g. a UTC runner just after
      // midnight); the Denver-afternoon shape is untouched.
      final dayEndMs =
          DateTime(today.year, today.month, today.day + 1)
              .millisecondsSinceEpoch;
      final latestCovered = dayEndMs - (2 * 3600 + 30 * 60) * 1000;
      final coveredBefore = rawCovered < latestCovered
          ? rawCovered
          : latestCovered;
      final tStr = _ds(today);
      final allSamples = _daySamples(today);
      // The base series ends 30 min before the watermark (the
      // watch was off at the seam), so the delta span holds NO
      // fixture samples at all: its landed slice is honestly
      // empty and the outcome is partial with zero samples.
      final baseSamples = allSamples
          .where((s) =>
              s.timeMs < coveredBefore - 30 * 60 * 1000)
          .toList();
      final fs = _MemSeriesFs();
      final seriesStore = fs.newStore();
      await seriesStore.writeDay(
        dateStr: tStr,
        samples: baseSamples,
        coveredThroughMs: coveredBefore,
        complete: false,
        ownerEmail: 'a@b.c',
      );
      // The fake serves ONLY the base samples (nothing new in
      // the delta span) and fails the delta's last slice (and
      // its halves): the delta outcome is partial with ZERO
      // samples — the exact Vera F-1 shape. The HeartDataCache
      // holds nothing for the date (setUp reset), so the
      // pre-fix fallback had only the summary seed to fall to.
      final hc = _FakeHc(samplesFor: () => baseSamples);
      // Fail every request at or after the delta span's final
      // slice start: slice 1 lands clean-empty, slice 2 (and
      // its halves) fail → partial, zero samples.
      final spanStart = coveredBefore - 15 * 60 * 1000;
      final finalSliceStart = spanStart + 2 * 3600 * 1000;
      hc.failWhen = (s, e) => s >= finalSliceStart;
      await pumpScreen(
        tester,
        hc: hc,
        store: await emptyStore(),
        seriesStore: seriesStore,
        initialDate: today,
        now: () => today,
      );
      expect(hc.rangeRequests, isNotEmpty);
      final derived = HeartDayData.fromSamples(baseSamples);
      // The series paint stands, with its real averages…
      expect(find.text('Asleep ${derived.asleepAvg} bpm'), findsOneWidget);
      // …the partial line shows over it (Juno J4)…
      expect(find.text(heartPartialMessage), findsOneWidget);
      // …and the date is NOT marked failed: no §1 stale state,
      // no summary-only displacement.
      expect(find.text(heartStaleDataMessage), findsNothing);
      expect(find.text(heartChartSummaryOnlyMessage), findsNothing);
    });

    testWidgets(
        'D/E3: summary-only day paints the aggregate chart while '
        'the raw read is still in flight; the summary-only line '
        'never renders', (tester) async {
      final nowReal = DateTime.now();
      final today = DateTime(nowReal.year, nowReal.month, nowReal.day);
      final tStr = _ds(today);
      final values = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => values[k],
        write: (k, v) async => values[k] = v,
        delete: (k) async => values.remove(k),
      );
      await store.mergeRefresh([
        DailyBiometrics(
          date: tStr,
          restingHrBpm: 58,
          spikeCount: 3,
          maxHrBpm: 140,
          minutesOver100: 12,
          minutesOver120: 2,
        ),
      ]);
      store.bindToAccount('a@b.c');
      final fs = _MemSeriesFs();
      final hc = _FakeHc(samplesFor: () => _daySamples(today));
      hc.gate = Completer<void>();
      final dayStartMs = today.millisecondsSinceEpoch;
      hc.buckets = [
        for (var m = 0; m < 600; m += 30)
          HrMinuteBucket(
            timeMs: dayStartMs + m * 60 * 1000,
            avgBpm: 66,
            minBpm: 52,
            maxBpm: 121,
          ),
      ];
      await pumpScreen(
        tester,
        hc: hc,
        store: store,
        seriesStore: fs.newStore(),
        initialDate: today,
        now: () => today,
      );
      // The raw read is still gated open; the aggregates landed.
      expect(hc.aggregateCalls, 1);
      expect(find.text(heartChartSummaryOnlyMessage), findsNothing);
      // Stored summary values still paint (they are real data).
      expect(find.text('Asleep -- bpm'), findsOneWidget);
      // Release the read: real samples replace the buckets.
      hc.gate!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text(heartChartSummaryOnlyMessage), findsNothing);
      final derived = HeartDayData.fromSamples(_daySamples(today));
      expect(find.text('Asleep ${derived.asleepAvg} bpm'), findsOneWidget);
    });
  });
}
