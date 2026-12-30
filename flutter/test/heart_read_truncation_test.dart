import 'dart:convert';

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

/// Past-Day Heart Read Truncation Fix (Dec 7, 2026) —
/// ACCEPTANCE B/C/D/E proofs.
///
/// The convicted shape (founder's Dec 5, VC 100250): a dense
/// day whose 2-hour windows cannot land inside the reader's
/// per-window timeout burns the 90 s whole-read budget in
/// two to three slices (timeout + two slow halves each), the
/// remaining slices are marked missing WITHOUT being
/// attempted, and the history cache then freezes that
/// reader-chosen subset as the day's permanent detail
/// verdict. These proofs pin the repair: the reader says
/// when its budget cut it (budgetExhausted), a fill runs to
/// completion, the bookkeeping records whether the day was
/// ever fully attempted (readComplete), and a verdict from
/// a cut read is refillable — never final.
///
/// FAIL-FIRST STATE on the pre-fix tree: this file does not
/// compile (runToCompletion / budgetExhausted /
/// readComplete / isFinal / needsRefill do not exist) — the
/// heart history cache package's Stage 2 fail-first shape.

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

int _ms(DateTime d) => d.millisecondsSinceEpoch;

DateTime _daysAgo(int n) {
  final t = DateTime.now();
  return DateTime(t.year, t.month, t.day - n);
}

/// The founder's Dec 5 shape, generalized to any day:
/// half-hourly samples (58 asleep hours, 74 awake), a
/// 117 bpm reading at 00:30 — so the first-six-hours subset
/// peaks at exactly 117, the value the founder's truncated
/// screen showed — and the day's real peak, 169 bpm at
/// 19:15, where only a whole-day read can see it.
List<HrSample> _shapedDay(DateTime day) {
  final out = <HrSample>[];
  final start = DateTime(day.year, day.month, day.day);
  for (var m = 30; m < 24 * 60; m += 30) {
    final hour = m ~/ 60;
    var bpm = (hour < 7 || hour >= 23) ? 58 : 74;
    if (hour == 0 && m == 30) bpm = 117;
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

/// What a budget-cut read of the shaped day lands: the
/// first six hours (slices 0–2), peak 117.
List<HrSample> _earlyHours(DateTime day) => _shapedDay(day)
    .where(
      (s) => DateTime.fromMillisecondsSinceEpoch(s.timeMs).hour < 6,
    )
    .toList();

/// The founder's Dec 4 shape (Diagnosis 2): a full day whose
/// REAL peak (169) sits at 10:15 — in the morning span a
/// tail-only bundle never sees — with a 138 reading at 15:30
/// inside the tail span, asleep hours at 58 and awake hours
/// at 74, exactly like the Dec 5 shape.
List<HrSample> _dec4Full(DateTime day) {
  final out = <HrSample>[];
  final start = DateTime(day.year, day.month, day.day);
  for (var m = 30; m < 24 * 60; m += 30) {
    final hour = m ~/ 60;
    var bpm = (hour < 7 || hour >= 23) ? 58 : 74;
    if (hour == 15 && m == 15 * 60 + 30) bpm = 138;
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
          .add(const Duration(hours: 10, minutes: 15))
          .millisecondsSinceEpoch,
      bpm: 169,
    ),
  );
  out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return out;
}

/// What a tail-only fill of the Dec 4 shape lands: samples
/// from 14:00 to 20:00 only — peak 138, awake average
/// present, asleep average absent. The delta-over-a-
/// watermark-only-series producer (DIAGNOSIS-2).
List<HrSample> _tailHours(DateTime day) => _dec4Full(day)
    .where((s) {
      final h = DateTime.fromMillisecondsSinceEpoch(s.timeMs).hour;
      return h >= 14 && h < 20;
    })
    .toList();

int _peakOf(List<HrSample> samples) =>
    samples.map((s) => s.bpm).reduce((a, b) => a > b ? a : b);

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
/// call recording, aggregate counting) — the backfill and
/// screen proofs run the real reader over it.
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

  List<String> get readDays {
    final seen = <String>[];
    for (final r in rangeRequests) {
      final d = _ds(DateTime.fromMillisecondsSinceEpoch(r.$1));
      if (!seen.contains(d)) seen.add(d);
    }
    return seen;
  }
}

/// A fake whose CHUNKED reader itself is canned, so a
/// writer can be handed a budgetExhausted outcome directly
/// (the production writers now read that flag off the
/// outcome they already hold).
class _CannedChunkedHc extends _FakeHc {
  _CannedChunkedHc({required this.canned}) : super(samplesFor: () => const []);

  final HcReadOutcome<List<HrSample>> Function(DateTime day) canned;
  final List<String> chunkedReadDays = [];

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
    chunkedReadDays.add(_ds(day));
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
  // cache package's harness injects it.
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

  group('B: the reader completion contract', () {
    test('B1/B2: a dense slow day is budget-cut after ~3 '
        'slices under the standard budget — and the outcome '
        'SAYS so; a completion read lands all 24 hours',
        () async {
      final day = DateTime(2026, 12, 5);
      final samples = _shapedDay(day);
      var fakeNow = DateTime(2026, 12, 7, 9);
      _ScriptedHc make() => _ScriptedHc((startMs, endMs) async {
        final spanH = (endMs - startMs) ~/ 3600000;
        if (spanH == 2) {
          // The dense day's 2-hour call cannot land inside
          // the 12 s window timeout: it burns the full 12 s
          // of (fake) budget and fails as a timeout.
          fakeNow = fakeNow.add(const Duration(seconds: 12));
          return HcReadOutcome(
            value: const [],
            errorCode: 'READ_TIMEOUT',
          );
        }
        // Each 1-hour half lands, slowly: 9 s apiece.
        fakeNow = fakeNow.add(const Duration(seconds: 9));
        return HcReadOutcome(
          value: samples
              .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
              .toList(),
        );
      });

      // Budgeted (the shipped behavior): slices 0–2 land via
      // halves at 30 s apiece; at slice 3 the 90 s budget is
      // spent and the remaining 9 slices are never attempted.
      final budgeted = await make().readHrDayChunked(
        day: day,
        clock: () => fakeNow,
      );
      expect(budgeted.budgetExhausted, isTrue);
      expect(budgeted.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(budgeted.windowsTotal, 12);
      expect(budgeted.windowsLanded, 3);
      expect(budgeted.windowsMissing, 9);
      expect(budgeted.value, hasLength(_earlyHours(day).length));
      expect(_peakOf(budgeted.value), 117);
      expect(
        budgeted.value.every(
          (s) => DateTime.fromMillisecondsSinceEpoch(s.timeMs).hour < 6,
        ),
        isTrue,
      );

      // Completion (the fill's mode): the same slow day,
      // every slice attempted — the whole day lands clean.
      // Diagnosis 2: completion reads slice at ONE hour
      // (the granularity this bridge answers), so the day
      // lands as 24 windows, not 12 — the samples, and
      // every derived value, are identical.
      fakeNow = DateTime(2026, 12, 7, 9);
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

    test('B2: a genuinely failing window — attempted at both '
        'granularities, budget never engaged — is a partial, '
        'NOT a truncation', () async {
      final day = DateTime(2026, 12, 5);
      final samples = _shapedDay(day);
      final hc = _ScriptedHc((startMs, endMs) async {
        if (startMs < _ms(DateTime(2026, 12, 5, 6)) &&
            endMs > _ms(DateTime(2026, 12, 5, 4))) {
          return HcReadOutcome(
            value: const [],
            errorCode: 'HR_SAMPLES_READ_FAILED',
          );
        }
        return HcReadOutcome(
          value: samples
              .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
              .toList(),
        );
      });
      final outcome = await hc.readHrDayChunked(day: day);
      expect(outcome.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(outcome.windowsMissing, 1);
      expect(outcome.budgetExhausted, isFalse);
    });

    test('B2: a budget break inside the half-window retry '
        'also reports budgetExhausted — the second half is '
        'never attempted', () async {
      final day = DateTime(2026, 12, 5);
      var fakeNow = DateTime(2026, 12, 7, 9);
      final hc = _ScriptedHc((startMs, endMs) async {
        fakeNow = fakeNow.add(const Duration(seconds: 50));
        return HcReadOutcome(
          value: const [],
          errorCode: 'HR_SAMPLES_READ_FAILED',
        );
      });
      final outcome = await hc.readHrDayChunked(
        day: day,
        clock: () => fakeNow,
      );
      // Slice 0's 2 h call (50 s) + first half (100 s): the
      // budget check before the second half stops the read
      // inside the retry — 2 range calls total, ever.
      expect(hc.rangeCalls, hasLength(2));
      expect(outcome.budgetExhausted, isTrue);
      expect(outcome.windowsMissing, 12);
      expect(outcome.errorCode, 'HR_SAMPLES_READ_FAILED');
    });

    test('marker: heart_read_completion_v1 rides every '
        'outcome object — through the runtime getter, the '
        'live-consumed dependent value, and toString (the '
        'full proven shape, ruling book §4)', () {
      expect(
        HealthConnectService.heartReadCompletionMarker,
        'heart_read_completion_v1',
      );
      const outcome = HcReadOutcome<List<HrSample>>(value: []);
      expect(outcome.completionMarker, 'heart_read_completion_v1');
      expect(outcome.budgetExhausted, isFalse);
      // The dependent value both finalization writers
      // consume on the live path: exactly !budgetExhausted,
      // evaluated through the marker getter.
      expect(outcome.attemptedWholeRange, isTrue);
      const cut = HcReadOutcome<List<HrSample>>(
        value: [],
        budgetExhausted: true,
      );
      expect(cut.attemptedWholeRange, isFalse);
      // Diagnosis 2: a window the bridge never answered
      // (timeouts at both granularities) is not an attempt
      // either — the dependent value the writers consume
      // folds it in exactly like a budget cut.
      const unanswered = HcReadOutcome<List<HrSample>>(
        value: [],
        windowUnanswered: true,
      );
      expect(unanswered.attemptedWholeRange, isFalse);
      expect(
        outcome.toString(),
        contains('heart_read_completion_v1'),
      );
    });
  });

  group('C: finalization bookkeeping', () {
    test('C1: readComplete round-trips through the day file',
        () async {
      final fs = _MemFs();
      final store = _detailStore(fs);
      final day = _daysAgo(3);
      await store.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: _ds(day),
          samples: _earlyHours(day),
          partial: true,
          readComplete: false,
        ),
        ownerEmail: 'a@b.c',
      );
      await store.pendingWrites;
      expect(fs.dayFiles[_ds(day)], contains('"readComplete":false'));
      final back = await store.readDay(_ds(day));
      expect(back!.readComplete, isFalse);
      expect(back.isFinal, isFalse);
      expect(back.needsRefill, isTrue);
    });

    test('C4: legacy day files (no readComplete key) parse '
        'by the repair rule — partial detail refillable, '
        'clean detail final, summaryOnly final', () async {
      Future<HeartDayDetail> legacyRoundTrip(
        HeartDayDetail detail,
      ) async {
        final fs = _MemFs();
        final writer = _detailStore(fs);
        await writer.writeDetail(detail, ownerEmail: 'a@b.c');
        await writer.pendingWrites;
        final map =
            jsonDecode(fs.dayFiles[detail.dateStr]!)
                as Map<String, dynamic>;
        map.remove('readComplete');
        fs.dayFiles[detail.dateStr] = jsonEncode(map);
        // A FRESH store over the same files: nothing in
        // memory, the parse rule alone decides.
        final reader = _detailStore(fs);
        return (await reader.readDay(detail.dateStr))!;
      }

      final day = _daysAgo(3);
      final partialDetail = await legacyRoundTrip(
        HeartDayDetail.fromSamples(
          dateStr: _ds(day),
          samples: _earlyHours(day),
          partial: true,
          readComplete: true, // stripped by the round-trip
        ),
      );
      expect(partialDetail.partial, isTrue);
      expect(partialDetail.readComplete, isFalse);
      expect(partialDetail.needsRefill, isTrue);

      final cleanDetail = await legacyRoundTrip(
        HeartDayDetail.fromSamples(
          dateStr: _ds(day),
          samples: _shapedDay(day),
          partial: false,
          readComplete: false, // stripped by the round-trip
        ),
      );
      expect(cleanDetail.readComplete, isTrue);
      expect(cleanDetail.isFinal, isTrue);

      final summary = await legacyRoundTrip(
        HeartDayDetail.summaryOnly(dateStr: _ds(day), partial: true),
      );
      expect(summary.isFinal, isTrue);
      expect(summary.needsRefill, isFalse);
    });
  });

  group('D1: the backfill repairs refillable days', () {
    HeartHistoryBackfill backfill({
      required HealthConnectService hc,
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

    test('refillable days are re-filled to the complete '
        'bundle and become final — including a partial day '
        'whose fetch attempted the whole day (VERA-HEART '
        'revision, Dec 9, 2026: a partial fetch is never '
        'final, so it refills like a truncated one)', () async {
      final detailStore = _detailStore(_MemFs());
      final seriesStore = _seriesStore(_MemFs());
      final d2 = _daysAgo(2);
      final d3 = _daysAgo(3);
      // Every other day already carries a final verdict, so
      // the walk's attention is days 2 and 3 alone.
      for (var n = 1; n <= 180; n++) {
        if (n == 2 || n == 3) continue;
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
            dateStr: _ds(_daysAgo(n)),
            partial: false,
          ),
          ownerEmail: 'a@b.c',
        );
      }
      // Day 2: a partial whose fetch attempted the whole
      // day (readComplete) but landed with windows missing.
      // The pre-revision rule called this final forever;
      // Vera's correction makes it refillable — its missing
      // windows may hold the day's real peak.
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: _ds(d2),
          samples: _earlyHours(d2),
          partial: true,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      // Day 3: the founder's Dec 5 — a reader-truncated
      // bundle (early hours, peak 117) frozen by VC 100250.
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: _ds(d3),
          samples: _earlyHours(d3),
          partial: true,
          readComplete: false,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;

      final hc = _FakeHc(
        samplesFor: () => [..._shapedDay(d2), ..._shapedDay(d3)],
      );
      final filled = await backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: seriesStore,
        historyStore: await _historyStore(const []),
      ).fillMissing();
      expect(filled, 2);
      // Both refillable days were read.
      expect(hc.readDays, containsAll([_ds(d2), _ds(d3)]));
      // Its verdict is now the COMPLETE day, and final.
      final repaired = await detailStore.readDay(_ds(d3));
      expect(repaired!.verdict, HeartDayVerdict.detail);
      expect(repaired.partial, isFalse);
      expect(repaired.readComplete, isTrue);
      expect(repaired.isFinal, isTrue);
      expect(repaired.peakBpm, 169);
      final expected = HeartDayData.fromSamples(_shapedDay(d3));
      expect(repaired.awakeAvg, expected.awakeAvg);
      expect(repaired.awakeAvg, isNotNull);
      expect(repaired.asleepAvg, expected.asleepAvg);
      // Day 2 repaired whole as well.
      final standing = await detailStore.readDay(_ds(d2));
      expect(standing!.peakBpm, 169);
      expect(standing.partial, isFalse);
      expect(standing.readComplete, isTrue);
      expect(standing.isFinal, isTrue);
    });

    test('a writer handed a budgetExhausted outcome records '
        'a REFILLABLE verdict — and the next run retries the '
        'day instead of serving the subset forever', () async {
      final detailStore = _detailStore(_MemFs());
      final seriesStore = _seriesStore(_MemFs());
      final d1 = _daysAgo(1);
      for (var n = 2; n <= 180; n++) {
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
            dateStr: _ds(_daysAgo(n)),
            partial: false,
          ),
          ownerEmail: 'a@b.c',
        );
      }
      await detailStore.pendingWrites;
      final hc = _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: _earlyHours(day),
          partialCode: 'HR_SAMPLES_PARTIAL',
          windowsTotal: 12,
          windowsLanded: 3,
          windowsMissing: 9,
          budgetExhausted: true,
        ),
      );
      final bf = backfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: seriesStore,
        historyStore: await _historyStore(const []),
      );
      expect(await bf.fillMissing(), 1);
      final verdict = await detailStore.readDay(_ds(d1));
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.partial, isTrue);
      expect(verdict.readComplete, isFalse);
      expect(verdict.isFinal, isFalse);
      // The verdict does not close the gap: run two reads
      // the day again.
      expect(await bf.fillMissing(), 1);
      expect(hc.chunkedReadDays, [_ds(d1), _ds(d1)]);
    });
  });

  group('D2/D3: the Heart screen open path', () {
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

    testWidgets('opening a refillable day fills it: the '
        'terminal paint is the WHOLE day and the stored '
        'verdict is replaced by a final one; the next open '
        'reads nothing', (tester) async {
      final day = _daysAgo(2);
      final dStr = _ds(day);
      final detailStore = _detailStore(_MemFs());
      // The frozen truncated bundle, as VC 100250 left it.
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _earlyHours(day),
          partial: true,
          readComplete: false,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      // Health Connect holds the day complete.
      final hc = _FakeHc(samplesFor: () => _shapedDay(day));
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      // The open DID read (the repair working), and the
      // terminal paint is the whole day: real peak, no
      // missing-data banner.
      expect(hc.rangeRequests, isNotEmpty);
      expect(find.text('Peak 169 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsNothing);
      await detailStore.pendingWrites;
      final verdict = await detailStore.readDay(dStr);
      expect(verdict!.readComplete, isTrue);
      expect(verdict.isFinal, isTrue);
      expect(verdict.partial, isFalse);
      expect(verdict.peakBpm, 169);

      // Second open: final now — a hostile fake is never
      // consulted.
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
      expect(find.text('Peak 169 bpm'), findsOneWidget);
    });

    testWidgets('a legacy FINAL-stamped partial detail day '
        'is refillable: the open re-reads and repairs it '
        'whole (VERA-HEART revision, Dec 9, 2026 — a partial '
        'fetch is never final, so the E3 zero-call proof no '
        'longer scopes to it)', (tester) async {
      final day = _daysAgo(3);
      final dStr = _ds(day);
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _earlyHours(day),
          partial: true,
          readComplete: true,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      final hc = _FakeHc(samplesFor: () => _shapedDay(day));
      await pumpScreen(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      // The refill ran and repaired the day whole; the
      // stored verdict is now a clean final one.
      expect(hc.rangeRequests, isNotEmpty);
      expect(find.text('Peak 169 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsNothing);
      await detailStore.pendingWrites;
      final verdict = await detailStore.readDay(dStr);
      expect(verdict!.isFinal, isTrue);
      expect(verdict.partial, isFalse);
      expect(verdict.peakBpm, 169);
    });
  });

  group('G: the VC 100251 on-device failure (Diagnosis 2)', () {
    /// The founder's bridge shape, extended past the B1
    /// script: every 2-hour call times out; 1-hour calls
    /// land (9 s) for the early hours and are UNANSWERED
    /// (timeout) from 06:00 on — the bridge never replies
    /// at either granularity for the rest of the day.
    _ScriptedHc unansweredAfter6(List<HrSample> samples) {
      var fakeNow = DateTime(2026, 12, 7, 9);
      return _ScriptedHc((startMs, endMs) async {
        final spanH = (endMs - startMs) / 3600000;
        final startHour =
            DateTime.fromMillisecondsSinceEpoch(startMs).hour;
        if (spanH == 2) {
          fakeNow = fakeNow.add(const Duration(seconds: 12));
          return HcReadOutcome(
            value: const [],
            errorCode: 'READ_TIMEOUT',
          );
        }
        if (startHour < 6) {
          fakeNow = fakeNow.add(const Duration(seconds: 9));
          return HcReadOutcome(
            value: samples
                .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
                .toList(),
          );
        }
        fakeNow = fakeNow.add(const Duration(seconds: 12));
        return HcReadOutcome(
          value: const [],
          errorCode: 'READ_TIMEOUT',
        );
      });
    }

    Future<HeartDayDetail> roundTripFile(
      HeartDayDetail detail, {
      bool stripReadComplete = false,
    }) async {
      final fs = _MemFs();
      final writer = _detailStore(fs);
      await writer.writeDetail(detail, ownerEmail: 'a@b.c');
      await writer.pendingWrites;
      final map =
          jsonDecode(fs.dayFiles[detail.dateStr]!)
              as Map<String, dynamic>;
      if (stripReadComplete) map.remove('readComplete');
      // The 100251-era file shape: no examined stamp exists
      // in that build's writer at all.
      map.remove('examined');
      fs.dayFiles[detail.dateStr] = jsonEncode(map);
      final reader = _detailStore(fs);
      return (await reader.readDay(detail.dateStr))!;
    }

    test('G1: partial detail verdicts parse REFILLABLE in '
        'both founder shapes — head-only and tail-only, '
        'legacy and 100251-written alike', () async {
      final d5 = _daysAgo(3);
      final head = await roundTripFile(
        HeartDayDetail.fromSamples(
          dateStr: _ds(d5),
          samples: _earlyHours(d5),
          partial: true,
          readComplete: true, // stripped below: the VC 100250 file
        ),
        stripReadComplete: true,
      );
      expect(head.peakBpm, 117);
      expect(head.needsRefill, isTrue);
      expect(head.isFinal, isFalse);

      final d4 = _daysAgo(4);
      final tailLegacy = await roundTripFile(
        HeartDayDetail.fromSamples(
          dateStr: _ds(d4),
          samples: _tailHours(d4),
          partial: true,
          readComplete: true, // stripped below
        ),
        stripReadComplete: true,
      );
      expect(tailLegacy.peakBpm, 138);
      expect(tailLegacy.asleepAvg, isNull);
      expect(tailLegacy.awakeAvg, isNotNull);
      expect(tailLegacy.needsRefill, isTrue);
      expect(tailLegacy.isFinal, isFalse);

      // The Dec 4 file as VC 100251's own writer left it:
      // readComplete present and TRUE (its defective fill
      // recorded the subset as examined), no examined
      // stamp. Repair rule v2: a partial detail whose
      // completeness was recorded by a pre-fix writer is
      // not honored as final — it parses refillable.
      // FAILS on the shipped head (parses final).
      final tailRefrozen = await roundTripFile(
        HeartDayDetail.fromSamples(
          dateStr: _ds(d4),
          samples: _tailHours(d4),
          partial: true,
          readComplete: true, // KEPT: the 100251 file shape
        ),
      );
      expect(tailRefrozen.peakBpm, 138);
      expect(tailRefrozen.readComplete, isFalse);
      expect(tailRefrozen.needsRefill, isTrue);
      expect(tailRefrozen.isFinal, isFalse);
    });

    test('G2: a completion read whose later windows are '
        'unanswered at both granularities does NOT claim '
        'the whole range was attempted', () async {
      final day = DateTime(2026, 12, 5);
      final outcome = await unansweredAfter6(_shapedDay(day))
          .readHrDayChunked(
            day: day,
            clock: () => DateTime(2026, 12, 7, 9),
            runToCompletion: true,
          );
      expect(outcome.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(outcome.windowsMissing, greaterThan(0));
      expect(_peakOf(outcome.value), 117);
      expect(outcome.budgetExhausted, isFalse);
      // The bridge never answered the post-06:00 windows;
      // the day was not examined there, whatever the mode.
      // FAILS on the shipped head (true by construction).
      expect(outcome.attemptedWholeRange, isFalse);
    });

    test('G3: the backfill, handed a fill whose later '
        'windows go unanswered, records a REFILLABLE '
        'verdict — the day does not freeze at peak 117',
        () async {
      final detailStore = _detailStore(_MemFs());
      final seriesStore = _seriesStore(_MemFs());
      final d3 = _daysAgo(3);
      for (var n = 1; n <= 180; n++) {
        if (n == 3) continue;
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
            dateStr: _ds(_daysAgo(n)),
            partial: false,
          ),
          ownerEmail: 'a@b.c',
        );
      }
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: _ds(d3),
          samples: _earlyHours(d3),
          partial: true,
          readComplete: false,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      final bf = HeartHistoryBackfill(
        hc: unansweredAfter6(_shapedDay(d3)),
        detailStore: detailStore,
        seriesStore: seriesStore,
        historyStore: await _historyStore(const []),
        now: DateTime.now,
      );
      expect(await bf.fillMissing(), 1);
      final verdict = await detailStore.readDay(_ds(d3));
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.partial, isTrue);
      expect(verdict.peakBpm, 117);
      // FAILS on the shipped head: the shipped writer
      // records readComplete=true here and the truncated
      // day is final forever.
      expect(verdict.readComplete, isFalse);
      expect(verdict.isFinal, isFalse);
      expect(verdict.needsRefill, isTrue);
    });

    Future<void> pumpScreenG(
      WidgetTester tester, {
      required HealthConnectService hc,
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
      await tester.pump(const Duration(milliseconds: 50));
    }

    /// Seeds a day file on a FRESH detail store (memory
    /// empty, index carrying the date, warmed) so the
    /// screen's probe reads it through the real parse —
    /// the on-device shape, where no writer in this
    /// process has the verdict in memory.
    Future<({HeartDayDetailStore store, _MemFs fs})> seedFile(
      HeartDayDetail detail, {
      bool stripReadComplete = false,
    }) async {
      final fs = _MemFs();
      final writer = _detailStore(fs);
      await writer.writeDetail(detail, ownerEmail: 'a@b.c');
      await writer.pendingWrites;
      final map =
          jsonDecode(fs.dayFiles[detail.dateStr]!)
              as Map<String, dynamic>;
      if (stripReadComplete) map.remove('readComplete');
      map.remove('examined');
      fs.dayFiles[detail.dateStr] = jsonEncode(map);
      fs.indexJson = jsonEncode({
        'format': 'heart_history_cache_v1',
        'ownerEmail': 'a@b.c',
        'days': [detail.dateStr],
      });
      final store = _detailStore(fs);
      await store.warmFromDisk(currentEmail: 'a@b.c');
      return (store: store, fs: fs);
    }

    testWidgets('G4a: the Dec 5 shape (legacy head-only '
        'bundle) heals on screen open: whole day painted, '
        'final verdict stored', (tester) async {
      final day = _daysAgo(2);
      final dStr = _ds(day);
      final seeded = await seedFile(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _earlyHours(day),
          partial: true,
          readComplete: true, // stripped: the legacy file
        ),
        stripReadComplete: true,
      );
      final hc = _FakeHc(samplesFor: () => _shapedDay(day));
      await pumpScreenG(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: seeded.store,
        initialDate: day,
      );
      expect(hc.rangeRequests, isNotEmpty);
      expect(find.text('Peak 169 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsNothing);
      await seeded.store.pendingWrites;
      final verdict = await seeded.store.readDay(dStr);
      expect(verdict!.isFinal, isTrue);
      expect(verdict.partial, isFalse);
      expect(verdict.peakBpm, 169);
      expect(seeded.fs.dayFiles[dStr], contains('"examined":true'));
    });

    testWidgets('G4b: the Dec 4 shape (a 100251-written '
        'FINAL tail-only bundle) heals on screen open — '
        'the open reads, the whole day paints, the '
        'verdict is replaced', (tester) async {
      final day = _daysAgo(3);
      final dStr = _ds(day);
      // The file VC 100251's backfill left: tail-only,
      // partial, readComplete recorded TRUE by the
      // defective fill. On the shipped head this open
      // serves it with ZERO reads and the test fails.
      final seeded = await seedFile(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _tailHours(day),
          partial: true,
          readComplete: true, // KEPT: the 100251 file shape
        ),
      );
      final hc = _FakeHc(samplesFor: () => _dec4Full(day));
      await pumpScreenG(
        tester,
        hc: hc,
        store: await _historyStore(const []),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: seeded.store,
        initialDate: day,
      );
      expect(hc.rangeRequests, isNotEmpty);
      expect(find.text('Peak 169 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsNothing);
      await seeded.store.pendingWrites;
      final verdict = await seeded.store.readDay(dStr);
      expect(verdict!.isFinal, isTrue);
      expect(verdict.partial, isFalse);
      expect(verdict.peakBpm, 169);
      expect(verdict.awakeAvg, isNotNull);
      expect(verdict.asleepAvg, isNotNull);
      expect(seeded.fs.dayFiles[dStr], contains('"examined":true'));
    });

    test('G5: the completion fill of the shaped day stays '
        'inside a watchable bound — no range call spans '
        'more than an hour, and total bridge time at the '
        'scripted shape is at most 240 s', () async {
      final day = DateTime(2026, 12, 5);
      final samples = _shapedDay(day);
      var fakeNow = DateTime(2026, 12, 7, 9);
      final start = fakeNow;
      final hc = _ScriptedHc((startMs, endMs) async {
        final spanH = (endMs - startMs) ~/ 3600000;
        if (spanH == 2) {
          // The 2-hour call cannot land inside the window
          // timeout (the B1 bridge shape).
          fakeNow = fakeNow.add(const Duration(seconds: 12));
          return HcReadOutcome(
            value: const [],
            errorCode: 'READ_TIMEOUT',
          );
        }
        fakeNow = fakeNow.add(const Duration(seconds: 9));
        return HcReadOutcome(
          value: samples
              .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
              .toList(),
        );
      });
      final outcome = await hc.readHrDayChunked(
        day: day,
        clock: () => fakeNow,
        runToCompletion: true,
      );
      expect(outcome.windowsMissing, 0);
      expect(_peakOf(outcome.value), 169);
      // FAILS on the shipped head: 12 slices x 30 s = 360 s
      // of bridge time, every call spanning 2 hours.
      expect(
        fakeNow.difference(start).inSeconds,
        lessThanOrEqualTo(240),
      );
      expect(
        hc.rangeCalls.every((c) => c.$2 - c.$1 <= 3600000),
        isTrue,
      );
    });

    test('G6 (F2): a backfill fill that lands NOTHING over '
        'a refillable detail verdict writes nothing — the '
        'bundle stands, refillable, instead of being '
        'replaced by a final summaryOnly', () async {
      final detailStore = _detailStore(_MemFs());
      final seriesStore = _seriesStore(_MemFs());
      final d3 = _daysAgo(3);
      for (var n = 1; n <= 180; n++) {
        if (n == 3) continue;
        await detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
            dateStr: _ds(_daysAgo(n)),
            partial: false,
          ),
          ownerEmail: 'a@b.c',
        );
      }
      // The founder shape: a refillable truncated bundle,
      // with a stored summary row standing behind the day
      // (the summaryOnly branch's precondition).
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: _ds(d3),
          samples: _earlyHours(d3),
          partial: true,
          readComplete: false,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      final hc = _CannedChunkedHc(
        canned: (day) => HcReadOutcome(
          value: const [],
          partialCode: 'HR_SAMPLES_PARTIAL',
          windowsTotal: 24,
          windowsLanded: 0,
          windowsMissing: 24,
        ),
      );
      final bf = HeartHistoryBackfill(
        hc: hc,
        detailStore: detailStore,
        seriesStore: seriesStore,
        historyStore: await _historyStore([
          DailyBiometrics(
            date: _ds(d3),
            restingHrBpm: 61,
            spikeCount: 2,
            maxHrBpm: 117,
            minutesOver100: 4,
            minutesOver120: 0,
          ),
        ]),
        now: DateTime.now,
      );
      // The fill ran (it read the day) but recorded
      // nothing: the empty landing must not downgrade the
      // bundle. FAILS on the shipped head: the shipped
      // branch writes a FINAL summaryOnly here and the
      // bundle (chart, events, peak 117) is discarded.
      expect(await bf.fillMissing(), 0);
      final verdict = await detailStore.readDay(_ds(d3));
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.peakBpm, 117);
      expect(verdict.needsRefill, isTrue);
      expect(verdict.isFinal, isFalse);
    });

    testWidgets('G7 (F2): a Heart-screen load that lands '
        'NOTHING over a refillable detail verdict writes '
        'nothing — the finalize keeps the bundle',
        (tester) async {
      final day = _daysAgo(2);
      final dStr = _ds(day);
      final detailStore = _detailStore(_MemFs());
      await detailStore.writeDetail(
        HeartDayDetail.fromSamples(
          dateStr: dStr,
          samples: _earlyHours(day),
          partial: true,
          readComplete: false,
        ),
        ownerEmail: 'a@b.c',
      );
      await detailStore.pendingWrites;
      // Every range answers partial-empty: the read is a
      // partial landing of zero samples — the finalize's
      // summaryOnly precondition, with a summary row
      // standing behind the day.
      final hc = _ScriptedHc(
        (startMs, endMs) async => HcReadOutcome(
          value: const [],
          partialCode: 'HR_SAMPLES_RANGE_PARTIAL',
        ),
      );
      await pumpScreenG(
        tester,
        hc: hc,
        store: await _historyStore([
          DailyBiometrics(
            date: dStr,
            restingHrBpm: 61,
            spikeCount: 2,
            maxHrBpm: 117,
            minutesOver100: 4,
            minutesOver120: 0,
          ),
        ]),
        seriesStore: _seriesStore(_MemFs()),
        detailStore: detailStore,
        initialDate: day,
      );
      await detailStore.pendingWrites;
      // FAILS on the shipped head: the shipped finalize
      // writes a FINAL summaryOnly over the bundle.
      final verdict = await detailStore.readDay(dStr);
      expect(verdict!.verdict, HeartDayVerdict.detail);
      expect(verdict.peakBpm, 117);
      expect(verdict.needsRefill, isTrue);
      expect(verdict.isFinal, isFalse);
    });
  });
}
