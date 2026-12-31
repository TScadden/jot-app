import 'dart:io';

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
  final readRanges = <({int start, int end})>[];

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
    readRanges.add((start: startMs, end: endMs));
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
        Map<String, String> dayFiles,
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
    return (store: store, coverage: coverage, series: series, sync: sync,
        dayFiles: dayFiles);
  }

  test('a PARTIAL read of today publishes its count and series, '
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

    // The count the partial read could see is published.
    final row = await r.store.readDay(_ds(nov20));
    expect(row, isNotNull);
    expect(row!.spikeCount, 1);
    expect(row.maxHrBpm, 118);

    // The samples it paid for are kept, bounded by how far the
    // read honestly got (6 AM here, where its windows began to
    // fail) and never marked complete.
    final today = await r.series.readDay(_ds(nov20));
    expect(today, isNotNull);
    expect(today!.complete, isFalse);
    expect(today.samples.map((s) => s.bpm).toList(), [118, 72]);
    expect(today.coveredThroughMs, _ms(DateTime(2026, 11, 20, 6)));
    expect(today.hasVerifiedPrefix, isTrue);
    expect(today.verifiedFromMs, _ms(nov20));
    expect(today.verifiedThroughMs, cutoff);
    expect(today.hasVerifiedFullDay, isFalse);

    // The day is NOT settled: the next pass re-reads it.
    expect(r.coverage.marks[_ds(nov20)]?['spikeSummary'], isNull);

    // A salvaged-only pass reports PARTIAL, not a hard failure.
    final heart = r.store.lastCaptureDiagnostics['spikeSummary'];
    expect(heart, isNotNull);
    expect(heart!.errorCode, isNull);
    expect(heart.partialCode, 'SPIKE_SUMMARY_PARTIAL');
    // Both filled days count: nov19 read clean, today salvaged.
    expect(heart.dayCount, 2);
  });

  test('real capture certifies only a clean first half before a gap',
      () async {
    final start = _ms(nov20);
    final gap = _ms(nov20.add(const Duration(hours: 1)));
    final afterGap = _ms(nov20.add(const Duration(hours: 2)));
    final hc = _WalkHc(samples: [
      _s(nov20, 15, 72), _s(nov20, 145, 120),
    ]);
    // First full window and second retry half fail; the first half
    // and later hours land. A later high sample cannot bridge the gap.
    hc.failWhen = (s, e) => s < afterGap && e > gap;
    final r = await rig(hc);
    expect(await r.sync.capture(), isTrue);
    final current = await r.series.readDay(_ds(nov20));
    expect(current, isNotNull);
    expect(current!.verifiedFromMs, start);
    expect(current.verifiedThroughMs, gap);
    expect(current.hasVerifiedFullDay, isFalse);
    expect(current.samples.map((s) => s.bpm), [72, 120]);
    expect(current.samples.where((s) => s.timeMs < gap).single.bpm, 72);
    expect(r.coverage.marks[_ds(nov20)]?['spikeSummary'], isNull);
  });

  test('clean real capture marks current and completed civil-day prefixes',
      () async {
    final hc = _WalkHc(samples: [
      _s(nov19, 60, 72), _s(nov20, 60, 72),
    ]);
    final r = await rig(hc);
    expect(await r.sync.capture(), isTrue);
    final today = await r.series.readDay(_ds(nov20));
    final yesterday = await r.series.readDay(_ds(nov19));
    expect(today, isNotNull);
    expect(today!.verifiedFromMs, _ms(nov20));
    expect(today.verifiedThroughMs, _ms(noon));
    expect(today.hasVerifiedFullDay, isFalse);
    expect(yesterday, isNotNull);
    expect(yesterday!.verifiedFromMs, _ms(nov19));
    expect(yesterday.verifiedThroughMs, _ms(nov20));
    expect(yesterday.hasVerifiedFullDay, isTrue);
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
      complete: false, ownerEmail: owner,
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
    expect((await r.store.readDay(date))?.spikeCount, greaterThan(0));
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

  test('52k dense samples checkpoint and resume after a fresh store '
      'without rereading the verified morning', () async {
    final start = _ms(nov20);
    final cutoff = start + const Duration(hours: 6).inMilliseconds;
    final end = _ms(nov20.add(const Duration(days: 1)));
    final fixture = <HrSample>[
      for (var i = 0; i < 52000; i++)
        HrSample(timeMs: start + i * 750, bpm: 68 + i % 65),
      HrSample(timeMs: start + 1000 * 750, bpm: 190),
      HrSample(timeMs: start + 1000 * 750, bpm: 190),
    ];
    final beforeRss = ProcessInfo.currentRss;
    final beforePeak = ProcessInfo.maxRss;
    final hc = _WalkHc(samples: fixture);
    hc.failWhen = (s, e) => s >= cutoff && s < end;
    final r = await rig(hc);
    expect(await r.sync.capture(), isTrue);
    final savedMorning = await r.series.readSavedDayForSync(_ds(nov20), 'a@b.c');
    expect(savedMorning!.verifiedThroughMs, cutoff);
    expect(savedMorning.samples.length,
        fixture.where((sample) => sample.timeMs < cutoff).length);
    // Simulate process loss, specifically a new raw-series store reading
    // only the committed day file, without relying on prior RAM.
    final reloaded = HeartDaySeriesStore.testInstance();
    reloaded.debugSetIO(
      readDay: (d) async => r.dayFiles[d],
      writeDay: (d, j) async => r.dayFiles[d] = j,
      deleteDay: (d) async => r.dayFiles.remove(d),
      readIndex: () async => null,
      writeIndex: (j) async {},
    );
    final later = noon.add(const Duration(hours: 1));
    final resumed = _WalkHc(samples: fixture);
    HealthHistorySync.debugResetFlight();
    final sync = HealthHistorySync.withDeps(
      hc: resumed, store: r.store, coverageStore: r.coverage,
      seriesStore: reloaded, now: () => later,
    );
    expect(await sync.captureOnAppOpen(), isTrue);
    final todayReads = resumed.readRanges.where((range) =>
        range.start >= start && range.start < end).toList();
    expect(todayReads, isNotEmpty);
    expect(todayReads.first.start,
        cutoff - const Duration(minutes: 15).inMilliseconds);
    final saved = await reloaded.readSavedDayForSync(_ds(nov20), 'a@b.c');
    expect(saved!.verifiedThroughMs, _ms(later));
    expect(saved.samples.length, fixture.length);
    expect(saved.samples.map((sample) => (sample.timeMs, sample.bpm)).toSet(),
        fixture.map((sample) => (sample.timeMs, sample.bpm)).toSet());
    expect(saved.samples.where((sample) => sample.bpm == 190).length, 2);
    expect((await r.store.readDay(_ds(nov20)))!.spikeCount,
        computeDailyHrSpikeSummary(fixture)!.spikeCount);
    // Whole test-process RSS high-water (not Android device memory).
    // ignore: avoid_print
    print('DENSE_CAPTURE_RSS samples=${fixture.length} '
        'before=$beforeRss beforePeak=$beforePeak '
        'after=${ProcessInfo.currentRss} peak=${ProcessInfo.maxRss}');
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

  /// STALE COVERAGE (founder report, Dec 30, 2026) — at 6:16 PM the
  /// Battery screen read 0% spent and 0m in Rest, Steady, High and
  /// Peak, while Home counted 34 HR spikes and a full day of calories
  /// for the same date. Heart held the day; Battery refused it.
  ///
  /// The refusal was the app-open recovery's freshness gate: it
  /// discarded the whole day unless the Heart cache's coverage
  /// watermark was within 45 minutes of the clock. A partial spike
  /// pass stores the day's readings without advancing that watermark,
  /// so on a phone whose captures stop short the watermark sits hours
  /// behind readings that are right there, and the one screen that
  /// refused the data was the one that looked broken.
  test('stale Heart coverage still gives Battery today\'s zone minutes',
      () async {
    final real = DateTime.now();
    final now = DateTime(real.year, real.month, real.day, 18, 16);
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

    // The day Heart is painting: 07:00 through 17:40, a reading a
    // minute, with a worked hour in the middle.
    final samples = <HrSample>[
      for (var minute = 7 * 60; minute < 17 * 60 + 40; minute++)
        HrSample(
          timeMs: _ms(day) + minute * Duration.millisecondsPerMinute,
          bpm: minute >= 12 * 60 && minute < 13 * 60 ? 120 : 70,
        ),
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

    // The readings are saved, but the watermark is stuck at 2 AM —
    // the device state a partial spike pass leaves behind.
    await r.series.warmFromDisk(currentEmail: owner);
    await r.series.writeDay(
      dateStr: date, samples: samples,
      coveredThroughMs: _ms(DateTime(now.year, now.month, now.day, 2)),
      complete: false, ownerEmail: owner,
    );
    await r.series.pendingWrites;
    expect(battery.peekDay(date), isNull);

    // The app-open recovery alone — no provider read, no catch-up.
    await r.sync.recoverTodayBatteryFromSavedHeart();

    final summary = battery.peekDay(date);
    expect(summary, isNotNull);
    expect(summary!.zoneMinutesSteady + summary.zoneMinutesHigh +
        summary.zoneMinutesPeak, greaterThan(0),
        reason: 'the worked hour has to be counted');
    expect(summary.euSpent, greaterThan(0));

    final score = EnergyBatteryStore.scoreInputsFromHistory(
      await r.store.readAll(), date,
    );
    final result = resolveTodayBattery(
      store: battery, today: date, scoreInputs: score,
      expectedOwnerEmail: owner, now: now,
    );
    expect(result.stackState.mode, BatteryStackMode.active);
    expect(result.breakdownData.spentPercent, greaterThan(0));
  });

  /// A battery still at its starting percent late in the day is
  /// AHEAD of the even-burn line, not behind it (founder report,
  /// Dec 30, 2026: "Spent 0%" beside "Pace Behind").
  test('an unspent battery in the evening reads as ahead of pace', () {
    final day = DateTime(2026, 12, 30);
    final pace = batteryPace(
      remainingPercent: 75,
      tickPercent: batteryPaceTickPercent(
        startPercent: 75,
        nowMs: _ms(DateTime(2026, 12, 30, 18, 16)),
        wakingStartMs: _ms(DateTime(day.year, day.month, day.day, 7)),
        wakingEndMs: _ms(DateTime(day.year, day.month, day.day, 23)),
      ),
    );
    expect(pace, BatteryPace.ahead);
  });
}
