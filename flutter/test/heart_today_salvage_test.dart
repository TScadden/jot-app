import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';

/// TODAY SALVAGE (Dec 23, 2026) — the founder's watch read
/// "Spikes ––" and "Data as of 1:26 PM" for six hours while the
/// phone's own screens showed 40 spikes for the same day. The
/// device diagnostics convicted the clean gate in the capture's
/// spike walk: on a day holding tens of thousands of readings
/// today's chunked read came back PARTIAL on every pass, and the
/// gate discarded every sample it had paid for — so today's
/// spike count was never written, never pushed to the watch, and
/// never posted, and the server's freshness stamp froze at the
/// last pass that happened to read clean.
///
/// A partial read of TODAY now publishes what it read, while the
/// day stays due for a cleaner pass. Rig mirrors
/// heart_instant_load_walk_test.dart.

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
  final failedRanges = <({int start, int end})>[];
  final allRanges = <({int start, int end})>[];

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days)
      async => const [];
  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days)
      async => const [];
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async => const [];
  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days)
      async => const [];
  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days)
      async => const [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    allRanges.add((start: startMs, end: endMs));
    if (failWhen != null && failWhen!(startMs, endMs)) {
      failedRanges.add((start: startMs, end: endMs));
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

void main() {
  setUp(HealthHistorySync.debugResetFlight);
  tearDown(HealthHistorySync.debugResetFlight);

  final noon = DateTime(2026, 11, 20, 12);
  final nov19 = DateTime(2026, 11, 19);
  final nov20 = DateTime(2026, 11, 20); // today, rig noon

  Future<
      ({
        HealthHistoryStore store,
        HcCoverageStore coverage,
        HeartDaySeriesStore series,
        HealthHistorySync sync,
      })> rig(_WalkHc hc, {
    EnergyBatteryStore? battery,
    DateTime? captureNow,
  }) async {
    final clock = captureNow ?? noon;
    FlutterSecureStorage.setMockInitialValues(
        {'auth_token': 'fixture', 'user_email': 'a@b.c'});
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
    final series = HeartDaySeriesStore.testInstance();
    series.debugSetIO(
      readDay: (d) async => dayFiles[d],
      writeDay: (d, j) async => dayFiles[d] = j,
      deleteDay: (d) async => dayFiles.remove(d),
      readIndex: () async => indexJson,
      writeIndex: (j) async => indexJson = j,
    );

    final sync = HealthHistorySync.withDeps(
      hc: hc,
      store: store,
      now: () => clock,
      coverageStore: coverage,
      seriesStore: series,
      batteryStore: battery,
    );

    // Close every spike day in the sweep but today and nov19.
    final keepDue = {
      _ds(DateTime(clock.year, clock.month, clock.day - 1)), _ds(clock),
    };
    final dates = <String>{
      for (var i = 30; i >= 0; i--)
        _ds(DateTime(clock.year, clock.month, clock.day - i)),
    }..removeAll(keepDue);
    for (final type in ['spikeSummary', 'spikeCounts']) {
      await coverage.markRead(
        dates: dates,
        type: type,
        readAtMs: clock.millisecondsSinceEpoch,
        now: clock,
      );
    }
    return (store: store, coverage: coverage, series: series, sync: sync);
  }

  test('a PARTIAL read of today preserves its series but withholds totals, '
      'and leaves the day due', () async {
    final hc = _WalkHc(samples: [
      _s(nov19, 60, 122), _s(nov19, 600, 66),
      _s(nov20, 60, 118), _s(nov20, 61, 72),
    ]);
    // Today's later windows fail; the early window carrying the
    // samples lands, so the day's outcome is partial, not empty.
    final cutoff = _ms(DateTime(2026, 11, 20, 6));
    final todayEnd = _ms(DateTime(2026, 11, 21));
    hc.failWhen = (s, e) => s >= cutoff && s < todayEnd;

    final r = await rig(hc);
    // The pass earns its stamp: real data landed for today.
    expect(await r.sync.capture(), isTrue);

    // A 06:00 prefix cannot represent the afternoon's total.
    final row = await r.store.readDay(_ds(nov20));
    expect(row?.spikeCount, isNull);
    expect(row?.maxHrBpm, isNull);
    expect(row?.heartAggregate?.summaryAt(noon), isNull);

    // The samples it paid for are kept, bounded by how far the
    // read honestly got (6 AM here, where its windows began to
    // fail) and never marked complete.
    final today = await r.series.readDay(_ds(nov20));
    expect(today, isNotNull);
    expect(today!.complete, isFalse);
    expect(today.samples.map((s) => s.bpm).toList(), [118, 72]);
    expect(today.coveredThroughMs, _ms(DateTime(2026, 11, 20, 6)));

    // The day is NOT settled: the next pass re-reads it.
    expect(r.coverage.marks[_ds(nov20)]?['spikeSummary'], isNull);

    // A salvaged-only pass reports PARTIAL, not a hard failure.
    final heart = r.store.lastCaptureDiagnostics['spikeSummary'];
    expect(heart, isNotNull);
    expect(heart!.errorCode, isNull);
    expect(heart.partialCode, 'SPIKE_SUMMARY_PARTIAL');
    // Only nov19 produced a verified day's total.
    expect(heart.dayCount, 1);
  });

  test('a later pass resumes the owner-bound morning prefix', () async {
    final hc = _WalkHc(samples: [
      _s(nov20, 60, 118), _s(nov20, 61, 72),
      _s(nov20, 450, 130), _s(nov20, 451, 72),
    ]);
    final cutoff = _ms(DateTime(2026, 11, 20, 6));
    final start = _ms(nov20);
    hc.failWhen = (s, e) => s >= cutoff && s < _ms(DateTime(2026, 11, 21));
    final r = await rig(hc);
    expect(await r.sync.capture(), isTrue);
    expect(r.series.peekDay(_ds(nov20))?.verifiedThroughMs, cutoff);
    expect((await r.store.readDay(_ds(nov20)))?.heartAggregate?.summaryAt(noon), isNull);
    hc.allRanges.clear();
    hc.failWhen = null;
    expect(await r.sync.capture(force: true), isTrue);
    final todayCalls = hc.allRanges.where((c) => c.start >= start &&
        c.start < _ms(noon)).toList();
    expect(todayCalls, isNotEmpty);
    expect(todayCalls.first.start, cutoff - const Duration(minutes: 15).inMilliseconds);
    expect((await r.store.readDay(_ds(nov20)))?.heartAggregate?.summaryAt(noon)?.spikeCount, 2);
  });

  test('dense current Heart window cache survives failed later provider windows '
      'and serves Battery with real evidence', () async {
    final real = DateTime.now();
    final now = DateTime(real.year, real.month, real.day, 12);
    final day = DateTime(now.year, now.month, now.day);
    final date = _ds(now);
    const owner = 'a@b.c';
    final batteryDisk = <String, String>{};
    final battery = EnergyBatteryStore.testInstance();
    battery.debugSetStore(
      read: (k) async => batteryDisk[k],
      write: (k, v) async => batteryDisk[k] = v,
      delete: (k) async => batteryDisk.remove(k),
    );
    await battery.warmFromDisk(currentEmail: owner);
    for (var ago = 1; ago <= CALIBRATION_VALID_DAYS; ago++) {
      final prior = DateTime(now.year, now.month, now.day - ago);
      await battery.finalizeDay(
        BatteryDaySummary(
          date: _ds(prior), rhrBaselineUsed: 62, tHigh: 92, tPeak: 112,
          b0InForce: 50, startPercent: 80, hold: BatteryHold.none,
          scoreValue: 80, legsPresent: 3,
          startTimestampMs: _ms(prior), euSpent: 50,
          zoneMinutesRest: 400, zoneMinutesSteady: 100,
          zoneMinutesHigh: 0, zoneMinutesPeak: 0,
          endRemainingPercent: 25, crashFlag: false,
          calibrationValidFlag: true, computedAtMs: _ms(prior),
        ),
        stamp: battery.ownerStamp,
      );
    }
    await battery.updateCalibration(asOfDate: date, stamp: battery.ownerStamp);
    expect(battery.calibration, isNotNull);

    // More than 20k readings across multiple windows, as from a dense tracker.
    final samples = [
      for (var second = 0; second < 12 * 3600; second += 2)
        HrSample(timeMs: _ms(day) + second * 1000,
            bpm: second % 600 < 20 ? 120 : 80),
    ];
    final hc = _WalkHc(samples: samples);
    final r = await rig(hc, battery: battery, captureNow: now);
    await r.store.warmFromDisk(currentEmail: owner);
    await r.store.mergeCaptureLeg(
      [
        for (var ago = 18; ago >= 0; ago--)
          DailyBiometrics(
            date: _ds(DateTime(now.year, now.month, now.day - ago)),
            restingHrBpm: 62, sleepMinutes: 480, hrvRmssdMs: 50,
          ),
      ],
      stamp: r.store.ownerStamp, obtainedAtMs: _ms(now),
    );
    await r.store.persistScore(date, dailyScore: 80, scoreSleep: 90,
        scoreHrv: 75, scoreRestingHr: 75);

    // Exercise the real Dart chunked reader; only the native provider range
    // responses are synthetic. This is a complete prefix through noon.
    final full = await hc.readHrDayChunked(
      day: day, fromMs: _ms(day), untilMs: _ms(now), clock: () => now,
    );
    expect(HealthHistorySync.hrDayReadClean(full), isTrue);
    expect(full.coveredThroughMs, _ms(now));
    expect(full.value.length, samples.length);
    await r.series.warmFromDisk(currentEmail: owner);
    await r.series.writeDay(
      dateStr: date, samples: full.value, coveredThroughMs: _ms(now),
      complete: false, ownerEmail: owner, verifiedFromMs: _ms(day),
    );
    await r.series.pendingWrites;
    expect(battery.peekDay(date), isNull);

    // A subsequent history pass cannot read later provider windows and retry
    // halves. Its thin prefix must not overwrite the complete recent cache.
    final failedAfter = _ms(day.add(const Duration(hours: 6)));
    final nextMidnight = _ms(DateTime(day.year, day.month, day.day + 1));
    hc.failWhen = (start, end) =>
        start >= failedAfter && start < nextMidnight;
    expect(await r.sync.capture(), isTrue);
    expect(hc.failedRanges, isNotEmpty);
    await r.series.pendingWrites;
    final kept = await r.series.readSavedDayForSync(date, owner);
    expect(kept, isNotNull);
    expect(kept!.samples.length, samples.length);
    expect(kept.coveredThroughMs, _ms(now));
    expect(kept.complete, isFalse);
    // The earlier complete verified prefix stays valid at noon even
    // though the new overlap read failed; it is not replaced by a thinner one.
    expect((await r.store.readDay(date))?.heartAggregate?.summaryAt(now)?.spikeCount, greaterThan(0));
    expect(r.coverage.marks[date]?['spikeSummary'], isNull);
    final summary = battery.peekDay(date);
    expect(summary, isNotNull);
    expect(summary!.zoneMinutesRest + summary.zoneMinutesSteady +
        summary.zoneMinutesHigh + summary.zoneMinutesPeak, greaterThan(0));
    final score = EnergyBatteryStore.scoreInputsFromHistory(
      await r.store.readAll(), date,
    );
    final result = resolveTodayBattery(
      store: battery, today: date, scoreInputs: score,
      expectedOwnerEmail: owner, now: now,
    );
    expect(result.stackState.mode, BatteryStackMode.active);
    expect(result.stackState.remainingPercent, isNotNull);
  });

  test('a PARTIAL read of a PAST day still publishes nothing',
      () async {
    final hc = _WalkHc(samples: [
      _s(nov19, 60, 122), _s(nov19, 600, 66),
      _s(nov20, 60, 118),
    ]);
    final cutoff = _ms(DateTime(2026, 11, 19, 6));
    final nov19End = _ms(nov20);
    hc.failWhen = (s, e) => s >= cutoff && s < nov19End;

    final r = await rig(hc);
    await r.sync.capture();

    expect(await r.series.readDay(_ds(nov19)), isNull);
    expect((await r.store.readDay(_ds(nov19)))?.spikeCount, isNull);
    expect(r.coverage.marks[_ds(nov19)]?['spikeSummary'], isNull);
  });
}
