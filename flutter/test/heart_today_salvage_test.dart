import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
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
      })> rig(_WalkHc hc) async {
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
      now: () => noon,
      coverageStore: coverage,
      seriesStore: series,
    );

    // Close every spike day in the sweep but today and nov19.
    final keepDue = {_ds(nov19), _ds(nov20)};
    final dates = <String>{
      for (var i = 30; i >= 0; i--)
        _ds(DateTime(noon.year, noon.month, noon.day - i)),
    }..removeAll(keepDue);
    for (final type in ['spikeSummary', 'spikeCounts']) {
      await coverage.markRead(
        dates: dates,
        type: type,
        readAtMs: noon.millisecondsSinceEpoch,
        now: noon,
      );
    }
    return (store: store, coverage: coverage, series: series, sync: sync);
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
