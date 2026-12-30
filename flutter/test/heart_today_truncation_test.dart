import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';

/// Heart TODAY-read truncation fix (Dec 8, 2026) —
/// ACCEPTANCE C proofs.
///
/// The convicted shape (founder's Dec 8, VC 100258):
/// Health Connect holds the whole day, the card says
/// "Synced 34 min ago", and the Heart screen's TODAY shows
/// the series ending at ~02:00 with slice 0's peak (123)
/// and Awake average "--". Today's live load was the one
/// read the Dec 7 truncation fix left budgeted: it landed
/// slice 0, burned the 90 s budget on the timeouts behind
/// it (each Dart-abandoned slice leaving a native read
/// running to its own 25 s deadline), and the terminal
/// cache apply then replaced the day wholesale with the
/// slice-0 subset.
///
/// FAIL-FIRST STATE on the pre-fix tree: the reader pair
/// (R) passes as the control — it documents the convicted
/// behavior and the completion contract side by side. The
/// screen proofs (S) fail: today's load is invoked with
/// runToCompletion == false, and a thin terminal partial
/// replaces a fuller cached today. The constant pin (K)
/// fails: chunkedWindowTimeout is 12 s, shorter than the
/// native read's own 25 s deadline.

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

int _peakOf(List<HrSample> samples) =>
    samples.map((s) => s.bpm).reduce((a, b) => a > b ? a : b);

/// Tonight's day, generalized: half-hourly samples (58
/// asleep hours, 74 awake), a 123 bpm reading at 00:30 —
/// slice 0's peak, the value the founder's truncated
/// screen showed — and the day's real peak, 169 bpm at
/// 19:15, where only a whole-day read can see it.
List<HrSample> _tonightDay(DateTime day) {
  final out = <HrSample>[];
  final start = DateTime(day.year, day.month, day.day);
  for (var m = 30; m < 24 * 60; m += 30) {
    final hour = m ~/ 60;
    var bpm = (hour < 7 || hour >= 23) ? 58 : 74;
    if (hour == 0 && m == 30) bpm = 123;
    out.add(
      HrSample(
        timeMs: start.add(Duration(minutes: m)).millisecondsSinceEpoch,
        bpm: bpm,
      ),
    );
  }
  out.add(
    HrSample(
      timeMs: start
          .add(const Duration(hours: 19, minutes: 15))
          .millisecondsSinceEpoch,
      bpm: 169,
    ),
  );
  out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return out;
}

/// What tonight's read landed: slice 0 only (00:00–02:00).
List<HrSample> _sliceZero(DateTime day) => _tonightDay(day)
    .where(
      (s) => DateTime.fromMillisecondsSinceEpoch(s.timeMs).hour < 2,
    )
    .toList();

/// Range-scripted HC fake: the REAL chunked reader runs
/// over this fake's range path; [handler] scripts each
/// window/half outcome (and advances the fake clock the
/// reader's budget reads).
class _ScriptedHc extends HealthConnectService {
  _ScriptedHc(this.handler);

  final Future<HcReadOutcome<List<HrSample>>> Function(
    int startMs,
    int endMs,
  ) handler;
  final List<(int, int)> rangeCalls = [];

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
  }) {
    rangeCalls.add((startMs, endMs));
    return handler(startMs, endMs);
  }
}

/// The cache package's HC fake (samples by range filter,
/// call recording) — the screen proofs run the real reader
/// over it.
class _FakeHc extends HealthConnectService {
  _FakeHc({required this.samplesFor});

  final List<HrSample> Function() samplesFor;
  final List<(int, int)> rangeRequests = [];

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
    return HcReadOutcome(value: const []);
  }
}

/// A _FakeHc whose range outcomes are scripted by span
/// (group P's slow-slice bridge), still recording requests
/// and still answering aggregate reads with none.
class _ScriptedRangeHc extends _FakeHc {
  _ScriptedRangeHc(this.handler) : super(samplesFor: () => const []);

  final Future<HcReadOutcome<List<HrSample>>> Function(
    int startMs,
    int endMs,
  ) handler;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome({
    required int startMs,
    required int endMs,
  }) {
    rangeRequests.add((startMs, endMs));
    return handler(startMs, endMs);
  }
}

/// Records the mode the screen's load asks the reader for,
/// then runs the REAL reader (the range path above).
class _RecordingChunkedHc extends _FakeHc {
  _RecordingChunkedHc({required super.samplesFor});

  final List<bool> completionFlags = [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)?
        onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
  }) {
    completionFlags.add(runToCompletion);
    return super.readHrDayChunked(
      day: day,
      onProgress: onProgress,
      windowTimeout: windowTimeout,
      budget: budget,
      clock: clock,
      fromMs: fromMs,
      untilMs: untilMs,
      runToCompletion: runToCompletion,
      onCaptureWindow: onCaptureWindow,
    );
  }
}

/// A fake whose CHUNKED reader itself is canned, so the
/// screen can be handed tonight's terminal outcome directly
/// (the slice-0 partial the budgeted reader produced).
class _CannedChunkedHc extends _FakeHc {
  _CannedChunkedHc({required this.canned}) : super(samplesFor: () => const []);

  final HcReadOutcome<List<HrSample>> Function(DateTime day) canned;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)?
        onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
  }) async {
    return canned(day);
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
  Future<void> write(String key, String value) async =>
      values[key] = value;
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

  group('R: the reader, tonight\'s shape', () {
    test('R1/R2: slowed slices + budget expiry land slice 0 '
        'only (peak 123, series ends 02:00) — the same script '
        'under a completion read lands the whole day '
        '(peak 169)', () async {
      final day = DateTime(2026, 12, 8);
      final dayStartMs = DateTime(2026, 12, 8).millisecondsSinceEpoch;
      final samples = _tonightDay(day);
      var fakeNow = DateTime(2026, 12, 8, 21);
      _ScriptedHc make() => _ScriptedHc((startMs, endMs) async {
            final spanMin = (endMs - startMs) ~/ 60000;
            if (spanMin == 120) {
              // A 2-hour call on this dense day never lands
              // inside the window timeout: it burns the full
              // 12 s of (fake) budget and fails as a timeout.
              fakeNow = fakeNow.add(const Duration(seconds: 12));
              return HcReadOutcome(
                value: const [],
                errorCode: 'READ_TIMEOUT',
              );
            }
            if (spanMin == 60) {
              if (startMs < dayStartMs + 2 * 3600 * 1000) {
                // Slice 0's halves land, slowly: 30 s each.
                fakeNow = fakeNow.add(const Duration(seconds: 30));
                return HcReadOutcome(
                  value: samples
                      .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
                      .toList(),
                );
              }
              // Every later hour's direct call times out too
              // (30 s burn) — tonight, only slice 0 ever came
              // back at this granularity.
              fakeNow = fakeNow.add(const Duration(seconds: 30));
              return HcReadOutcome(
                value: const [],
                errorCode: 'READ_TIMEOUT',
              );
            }
            // 30-minute halves land, 15 s apiece.
            fakeNow = fakeNow.add(const Duration(seconds: 15));
            return HcReadOutcome(
              value: samples
                  .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
                  .toList(),
            );
          });

      // Budgeted (the shipped today behavior): slice 0 lands
      // via its halves at 72 s; slice 1 starts at 72 s, its
      // 2-hour call burns to 84 s, its first half burns past
      // the 90 s budget, and slices 1–11 are written off —
      // 10 of them never attempted.
      final budgeted = await make().readHrDayChunked(
        day: day,
        clock: () => fakeNow,
      );
      expect(budgeted.budgetExhausted, isTrue);
      expect(budgeted.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(budgeted.windowsTotal, 12);
      expect(budgeted.windowsLanded, 1);
      expect(budgeted.windowsMissing, 11);
      expect(budgeted.value, hasLength(_sliceZero(day).length));
      expect(_peakOf(budgeted.value), 123);
      expect(
        budgeted.value.every(
          (s) => DateTime.fromMillisecondsSinceEpoch(s.timeMs).hour < 2,
        ),
        isTrue,
      );

      // Completion (the treatment B1 gives today): the same
      // slowed bridge, every slice attempted — hours land
      // directly or through their halves — and the whole
      // day arrives: real peak, no budget cut.
      fakeNow = DateTime(2026, 12, 8, 21);
      final complete = await make().readHrDayChunked(
        day: day,
        clock: () => fakeNow,
        runToCompletion: true,
      );
      expect(complete.budgetExhausted, isFalse);
      expect(complete.errorCode, isNull);
      expect(complete.partialCode, isNull);
      expect(complete.windowsTotal, 24);
      expect(complete.windowsLanded, 24);
      expect(complete.windowsMissing, 0);
      expect(complete.value, hasLength(samples.length));
      expect(_peakOf(complete.value), 169);
    });
  });

  group('K: the timeout stack', () {
    test('K1: the reader\'s per-window Dart timeout is '
        'aligned with the service\'s own per-read bound and '
        'past the native 25 s deadline — a window is never '
        'abandoned while its native read still runs',
        () async {
      expect(
        HealthConnectService.chunkedWindowTimeout,
        HealthConnectService.readTimeout,
      );
      expect(
        HealthConnectService.chunkedWindowTimeout >
            const Duration(seconds: 25),
        isTrue,
      );
    });
  });

  group('S: the Heart screen, today', () {
    final today = DateTime(2026, 12, 8);
    final todayStr = _ds(today);
    final pinnedNow = DateTime(2026, 12, 8, 23, 5);

    Future<void> pumpScreen(
      WidgetTester tester, {
      required HealthConnectService hc,
      required HeartDaySeriesStore seriesStore,
      required HeartDayDetailStore detailStore,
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
            initialDate: today,
            now: () => pinnedNow,
            staleCaptureTrigger: () async => false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('S1: today\'s load runs the chunked reader '
        'TO COMPLETION (never finalizes on unattempted '
        'slices) and paints the whole day', (tester) async {
      final hc = _RecordingChunkedHc(
        samplesFor: () => _tonightDay(today),
      );
      await pumpScreen(
        tester,
        hc: hc,
        seriesStore: _seriesStore(_MemFs()),
        detailStore: _detailStore(_MemFs()),
      );
      expect(hc.rangeRequests, isNotEmpty);
      expect(hc.completionFlags, isNotEmpty);
      expect(
        hc.completionFlags.every((f) => f),
        isTrue,
        reason: 'today\'s load must run to completion; '
            'got flags ${hc.completionFlags}',
      );
      expect(find.text('Peak 169 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsNothing);
    });

    testWidgets('S2: a thin terminal partial never replaces '
        'a fuller cached today — the cache and the paint '
        'keep the whole day', (tester) async {
      // An earlier load today cached the fuller day; its
      // freshness has lapsed (seeded 10 real minutes ago),
      // so this open re-reads.
      HeartDataCache.instance.apply(
        todayStr,
        _tonightDay(today),
        now: DateTime.now().subtract(const Duration(minutes: 10)),
        ownerEmail: 'a@b.c',
      );
      expect(
        HeartDataCache.instance.snapshot(todayStr)!.peakBpm,
        169,
      );
      // Tonight's terminal outcome: the slice-0 partial.
      final hc = _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: _sliceZero(day),
          partialCode: 'HR_SAMPLES_PARTIAL',
          windowsTotal: 12,
          windowsLanded: 1,
          windowsMissing: 11,
          budgetExhausted: true,
        ),
      );
      await pumpScreen(
        tester,
        hc: hc,
        seriesStore: _seriesStore(_MemFs()),
        detailStore: _detailStore(_MemFs()),
      );
      // The terminal apply union-merged over the cached
      // series: the day on screen — and in the cache — is
      // still the whole day, not the slice-0 subset.
      expect(find.text('Peak 169 bpm'), findsOneWidget);
      expect(find.text('Peak 123 bpm'), findsNothing);
      expect(
        HeartDataCache.instance.snapshot(todayStr)!.peakBpm,
        169,
      );
      expect(
        HeartDataCache.instance
            .snapshot(todayStr)!
            .samples
            .length,
        _tonightDay(today).length,
      );
    });
  });

  // ---------------------------------------------------------------
  // P — the past-day side (folded scope, Dec 8, 11:23 PM). The
  // founder opened Dec 7 — a finished day — and found the chart
  // ending at 10:18 AM with the sync strip still running. The
  // completion + finalize machinery for past days shipped
  // Dec 6/7; tonight's past-day defect is the SAME zombie-
  // stacked reader making the one-time fill crawl. These two
  // proofs pin the folded requirements on the fixed tree:
  // an unfinalized past day under the slow-slice script
  // completes and finalizes whole, and a finalized past day
  // paints with zero Health Connect reads and no sync strip.
  // ---------------------------------------------------------------
  group('P: the past-day side (Dec 7 shape)', () {
    final dec7 = DateTime(2026, 12, 7);
    const dec7Str = '2026-12-07';
    final pinnedNow = DateTime(2026, 12, 8, 23, 5);

    List<HrSample> dec7Full() {
      final out = <HrSample>[];
      final start = DateTime(2026, 12, 7);
      for (var h = 0; h < 24; h++) {
        out.add(HrSample(
          timeMs: start
              .add(Duration(hours: h, minutes: 15))
              .millisecondsSinceEpoch,
          bpm: 55 + (h * 7) % 40,
        ));
      }
      out.add(HrSample(
        timeMs: start
            .add(const Duration(hours: 9, minutes: 30))
            .millisecondsSinceEpoch,
        bpm: 105,
      ));
      out.add(HrSample(
        timeMs: start
            .add(const Duration(hours: 19, minutes: 15))
            .millisecondsSinceEpoch,
        bpm: 169,
      ));
      out.add(HrSample(
        timeMs: start
            .add(const Duration(hours: 23, minutes: 30))
            .millisecondsSinceEpoch,
        bpm: 66,
      ));
      out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
      return out;
    }

    // The founder's Dec 7 as it sat on his phone: a subset
    // ending mid-morning, peak 105 — the real peak (169, in
    // the evening) not in it.
    List<HrSample> dec7Subset() => dec7Full()
        .where((s) =>
            s.timeMs <
            DateTime(2026, 12, 7, 10, 30).millisecondsSinceEpoch)
        .toList();

    Future<void> pumpPastScreen(
      WidgetTester tester, {
      required HealthConnectService hc,
      required HeartDaySeriesStore seriesStore,
      required HeartDayDetailStore detailStore,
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
            initialDate: dec7,
            now: () => pinnedNow,
            staleCaptureTrigger: () async => false,
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets(
        'P1: an unfinalized past day under the slow-slice '
        'script completes its fill and FINALIZES whole',
        (tester) async {
      final full = dec7Full();
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dec7Str,
          samples: dec7Subset(),
          partial: true,
          readComplete: false,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;

      // The slow-slice script (group R's shape): 2-hour
      // calls time out, hour calls land only for the first
      // two hours, half-hour retries land.
      final dayStartMs = dec7.millisecondsSinceEpoch;
      final hc = _ScriptedRangeHc((startMs, endMs) async {
        final spanMin = (endMs - startMs) ~/ 60000;
        List<HrSample> inSpan() => full
            .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
            .toList();
        if (spanMin == 120) {
          return HcReadOutcome(value: const [], errorCode: 'READ_TIMEOUT');
        }
        if (spanMin == 60 && startMs >= dayStartMs + 2 * 3600 * 1000) {
          return HcReadOutcome(value: const [], errorCode: 'READ_TIMEOUT');
        }
        return HcReadOutcome(value: inSpan());
      });

      await pumpPastScreen(
        tester,
        hc: hc,
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
      );

      // The fill completed: the whole day paints, no partial
      // banner, no sync strip left standing, the real peak
      // on screen.
      expect(find.text(heartPartialMessage), findsNothing);
      expect(find.text('Peak 169 bpm'), findsOneWidget);
      expect(find.text('Updating sync data...'), findsNothing);
      // …and the day is FINAL in the detail store, recorded
      // from a complete read, carrying the full-day peak,
      // with buckets running to the end of the day.
      final verdict = await detailStore.readDay(dec7Str);
      expect(verdict, isNotNull);
      expect(verdict!.isFinal, isTrue,
          reason: 'the completion fill finalizes the day');
      expect(verdict.readComplete, isTrue);
      expect(verdict.peakBpm, 169);
      expect(
        verdict.buckets.last.timeMs,
        DateTime(2026, 12, 7, 23, 30).millisecondsSinceEpoch,
      );
    });

    testWidgets(
        'P2: a finalized past day paints from the local copy '
        'with zero Health Connect reads and no sync strip',
        (tester) async {
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dec7Str,
          samples: dec7Full(),
          partial: false,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      final hc = _FakeHc(samplesFor: dec7Full);

      await pumpPastScreen(
        tester,
        hc: hc,
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
      );

      expect(hc.rangeRequests, isEmpty,
          reason: 'a finalized past day never re-reads Health '
              'Connect (the Dec 6 immutability rule)');
      expect(find.text('Updating sync data...'), findsNothing,
          reason: 'a finalized past day never shows the sync '
              'strip');
      expect(find.text(heartLoadingMessage), findsNothing);
      expect(find.text(heartPartialMessage), findsNothing);
      expect(find.text('Peak 169 bpm'), findsOneWidget);
    });
  });

  group('C: the cache terminal apply', () {
    final today = DateTime(2026, 12, 8);
    final todayStr = _ds(today);

    test('C1: a mergeOverCached apply unions over the cached '
        'series — the fuller day survives a thinner partial, '
        'and the incoming sample wins per timestamp', () {
      final cache = HeartDataCache.instance;
      cache.apply(todayStr, _tonightDay(today), ownerEmail: 'a@b.c');
      expect(cache.snapshot(todayStr)!.peakBpm, 169);

      // Tonight's thin partial, plus one corrected reading at
      // a timestamp the cache already holds (01:00: 58 → 61).
      final dayStart = DateTime(2026, 12, 8);
      final thin = <HrSample>[
        ..._sliceZero(today),
        HrSample(
          timeMs: dayStart
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
          bpm: 61,
        ),
      ];
      final returned = cache.apply(
        todayStr,
        thin,
        ownerEmail: 'a@b.c',
        mergeOverCached: true,
      );
      final snap = cache.snapshot(todayStr)!;
      expect(snap.peakBpm, 169);
      expect(snap.samples.length, _tonightDay(today).length);
      expect(returned.peakBpm, 169);
      final at0100 = snap.samples.firstWhere(
        (s) => s.timeMs == dayStart.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      );
      expect(at0100.bpm, 61);
    });

    test('C2: the DEFAULT apply still replaces — every other '
        'caller is byte-unchanged', () {
      final cache = HeartDataCache.instance;
      cache.apply(todayStr, _tonightDay(today), ownerEmail: 'a@b.c');
      cache.apply(todayStr, _sliceZero(today), ownerEmail: 'a@b.c');
      final snap = cache.snapshot(todayStr)!;
      expect(snap.peakBpm, 123);
      expect(snap.samples.length, _sliceZero(today).length);
    });

    test('C3: a mergeOverCached apply on an uncached date '
        'stores the incoming series as-is', () {
      final cache = HeartDataCache.instance;
      final returned = cache.apply(
        todayStr,
        _sliceZero(today),
        ownerEmail: 'a@b.c',
        mergeOverCached: true,
      );
      expect(returned.peakBpm, 123);
      expect(
        cache.snapshot(todayStr)!.samples.length,
        _sliceZero(today).length,
      );
    });
  });
}
