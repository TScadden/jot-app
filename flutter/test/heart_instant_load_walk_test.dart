import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/spike_capture_timing_store.dart';

/// Heart Instant Load (Dec 6, 2026) — ACCEPTANCE B1: the
/// capture's spike walk persists every CLEAN day's raw series
/// into the day-series store as it lands (past days complete,
/// today capped at the read's moment), and an UNCLEAN day
/// persists nothing. Rig mirrors
/// intraday_spike_summary_walk_test.dart.

int _ms(DateTime d) => d.millisecondsSinceEpoch;
HrSample _s(DateTime day, int minutes, int bpm) => HrSample(
    timeMs: _ms(DateTime(day.year, day.month, day.day)
        .add(Duration(minutes: minutes))),
    bpm: bpm);
String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

class _WalkHc extends HealthConnectService {
  _WalkHc({required this.samples});
  final List<HrSample> samples;
  bool Function(int startMs, int endMs)? failWhen;
  final walkedDates = <String>[];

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
  }) {
    walkedDates.add(_ds(day));
    return super.readHrDayChunked(
      day: day, onProgress: onProgress, windowTimeout: windowTimeout,
      budget: budget, clock: clock, fromMs: fromMs, untilMs: untilMs,
      runToCompletion: runToCompletion,
      onCaptureWindow: onCaptureWindow,
    );
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int count})>> readSpikeCounts(
          int days) async =>
      const [];
  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      const [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    if (failWhen != null && failWhen!(startMs, endMs)) {
      return HcReadOutcome(
          value: const [], errorCode: 'HR_SAMPLES_READ_FAILED');
    }
    return HcReadOutcome(
      value: samples
          .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
          .toList(),
    );
  }
}

class _HeldTimingStore extends SpikeCaptureTimingStore {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> recordBatch(PatternsCacheEpoch epoch,
      List<SpikeCaptureTimingDay> days, {required DateTime now}) async {
    started.complete();
    await release.future;
    await super.recordBatch(epoch, days, now: now);
  }
}

void main() {
  setUp(HealthHistorySync.debugResetFlight);
  tearDown(HealthHistorySync.debugResetFlight);

  final noon = DateTime(2026, 11, 20, 12);

  test('B1: clean walk days persist their series (past day '
      'complete, today capped); the unclean day persists nothing',
      () async {
    FlutterSecureStorage.setMockInitialValues({'auth_token': 'fixture', 'user_email': 'a@b.c'});
    final timingStore = _HeldTimingStore();
    final storeDisk = <String, String>{};
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async => storeDisk[k] = v,
      delete: (k) async => storeDisk.remove(k),
    );
    store.bindToAccount('a@b.c');
    await store.markSpikeBackfillComplete();
    final covDisk = <String, String>{};
    final coverage = HcCoverageStore.testInstance();
    coverage.debugSetStore(
      read: (k) async => covDisk[k],
      write: (k, v) async => covDisk[k] = v,
      delete: (k) async => covDisk.remove(k),
    );
    await coverage.warmFromDisk(currentEmail: 'a@b.c');

    final dayFiles = <String, String>{};
    String? indexJson;
    final seriesStore = HeartDaySeriesStore.testInstance();
    seriesStore.debugSetIO(
      readDay: (d) async => dayFiles[d],
      writeDay: (d, j) async => dayFiles[d] = j,
      deleteDay: (d) async => dayFiles.remove(d),
      readIndex: () async => indexJson,
      writeIndex: (j) async => indexJson = j,
    );

    final nov18 = DateTime(2026, 11, 18); // will fail
    final nov19 = DateTime(2026, 11, 19); // clean past day
    final nov20 = DateTime(2026, 11, 20); // today (rig noon)
    final hc = _WalkHc(samples: [
      _s(nov18, 60, 130), _s(nov18, 61, 131),
      _s(nov19, 60, 122), _s(nov19, 61, 70), _s(nov19, 600, 66),
      _s(nov20, 60, 118), _s(nov20, 61, 72),
    ]);
    final nov18Start = _ms(nov18);
    final nov18End = _ms(DateTime(2026, 11, 19));
    hc.failWhen = (s, e) => s >= nov18Start && s < nov18End;

    final sync = HealthHistorySync.withDeps(
      hc: hc,
      store: store,
      now: () => noon,
      coverageStore: coverage,
      seriesStore: seriesStore,
      timingStore: timingStore,
    );

    // Close every spike day in the sweep except the three
    // under test (both coverage types — Rider 3 union rule).
    final keepDue = {_ds(nov18), _ds(nov19), _ds(nov20)};
    final dates = <String>{
      for (var i = 30; i >= 0; i--)
        _ds(DateTime(noon.year, noon.month, noon.day - i)),
    }..removeAll(keepDue);
    await coverage.markRead(
      dates: dates,
      type: 'spikeSummary',
      readAtMs: noon.millisecondsSinceEpoch,
      now: noon,
    );
    await coverage.markRead(
      dates: dates,
      type: 'spikeCounts',
      readAtMs: noon.millisecondsSinceEpoch,
      now: noon,
    );

    expect(await sync.capture(), isTrue);
    await timingStore.started.future;
    expect(timingStore.release.isCompleted, isFalse);
    expect(hc.walkedDates, unorderedEquals(keepDue));

    final past = await seriesStore.readDay(_ds(nov19));
    expect(past, isNotNull);
    expect(past!.complete, isTrue);
    expect(past.samples.map((s) => s.bpm).toList(), [122, 70, 66]);
    expect(past.coveredThroughMs, _ms(DateTime(2026, 11, 20)));

    final today = await seriesStore.readDay(_ds(nov20));
    expect(today, isNotNull);
    expect(today!.complete, isFalse);
    expect(today.samples.map((s) => s.bpm).toList(), [118, 72]);
    // Today's coverage caps at the capture's moment (rig noon),
    // never the day end.
    expect(today.coveredThroughMs, _ms(noon));

    final failed = await seriesStore.readDay(_ds(nov18));
    expect(failed, isNull);

    // The same clean walk publishes compact hour counts on its optional
    // async cache lane; it does not certify the failed read.
    timingStore.release.complete();
    await sync.debugPendingSpikeTimingWrite;
    final epoch = (await PatternsCacheSession.capture())!;
    final saved = (await timingStore.readForEpoch(epoch))!;
    expect(saved[_ds(nov18)], isNull);
    expect(saved[_ds(nov19)]!.eventCount, 1);
    expect(saved[_ds(nov19)]!.hourStarts[1], 1);
    expect(saved[_ds(nov19)]!.throughMs, _ms(nov20));
    expect(saved[_ds(nov20)]!.eventCount, 1);
    expect(saved[_ds(nov20)]!.throughMs, _ms(noon));
  });
}
