import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// Intraday heart-read fix (Dec 4, 2026) — ACCEPTANCE evidence for
/// Reader 2 (the spike-summary pass, day-granular walk):
/// B1 one bad day cannot fail the pass, B2 timeout→retry→clean,
/// B3 per-day budget defer, B4 concurrency 1, B5 persisted
/// progress across passes, B6 clean gate preserved, B7 walk
/// order + pass budget.
///
/// Fixture clock: noon on 2026-11-20 (local). The sync's `_now`
/// is a mutable fake clock the fakes can advance.

int _ms(DateTime d) => d.millisecondsSinceEpoch;
DateTime _day(int y, int m, int d, [int h = 0]) => DateTime(y, m, d, h);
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
  final List<({int startMs, int endMs})> rangeCalls = [];

  /// Return an outcome to force for a range, or null for the
  /// default clean-in-range outcome.
  HcReadOutcome<List<HrSample>>? Function(int startMs, int endMs)?
      overrideFor;

  /// Side-effect hook per range call (clock advances, etc.).
  void Function(int startMs, int endMs)? onCall;

  int inFlight = 0;
  int peakInFlight = 0;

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
    rangeCalls.add((startMs: startMs, endMs: endMs));
    onCall?.call(startMs, endMs);
    inFlight++;
    if (inFlight > peakInFlight) peakInFlight = inFlight;
    try {
      // Yield so a parallel caller would actually overlap.
      await Future<void>.delayed(const Duration(milliseconds: 1));
      final forced = overrideFor?.call(startMs, endMs);
      if (forced != null) return forced;
      return HcReadOutcome(
        value: samples
            .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
            .toList(),
      );
    } finally {
      inFlight--;
    }
  }
}

class _Rig {
  _Rig(this.now);
  DateTime now;
  final storeDisk = <String, String>{};
  final covDisk = <String, String>{};
  late final HealthHistoryStore store;
  late final HcCoverageStore coverage;
  late final _WalkHc hc;
  late final HealthHistorySync sync;

  Future<void> init(List<HrSample> samples) async {
    store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async => storeDisk[k] = v,
      delete: (k) async => storeDisk.remove(k),
    );
    await store.markSpikeBackfillComplete(); // 31-day sweep
    coverage = HcCoverageStore.testInstance();
    coverage.debugSetStore(
      read: (k) async => covDisk[k],
      write: (k, v) async => covDisk[k] = v,
      delete: (k) async => covDisk.remove(k),
    );
    await coverage.warmFromDisk(currentEmail: 'a@b.c');
    hc = _WalkHc(samples: samples);
    sync = HealthHistorySync.withDeps(
      hc: hc,
      store: store,
      now: () => now,
      coverageStore: coverage,
    );
  }

  /// Close every spike day in the 31-day sweep EXCEPT
  /// [keepDue], so the walk's due set is exactly [keepDue].
  /// HEART RIDER 3 (F1): the walk set is the UNION of the
  /// spikeSummary and spikeCounts due sets, so both types are
  /// closed here — closing only spikeSummary would leave every
  /// sweep day counts-due and in the walk.
  Future<void> closeAllExcept(Set<String> keepDue) async {
    final dates = <String>{
      for (var i = 30; i >= 0; i--)
        _ds(DateTime(now.year, now.month, now.day - i)),
    }..removeAll(keepDue);
    await coverage.markRead(
      dates: dates,
      type: 'spikeSummary',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    await coverage.markRead(
      dates: dates,
      type: 'spikeCounts',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
  }

  List<String> dueNow() => hcDueDays(
        marks: coverage.marks,
        type: 'spikeSummary',
        now: now,
        sweepDays: 31,
      );

  /// The distinct days the walk started reads for, in start order.
  List<String> visitedDays() {
    final seen = <String>[];
    for (final c in hc.rangeCalls) {
      final d = _ds(DateTime.fromMillisecondsSinceEpoch(c.startMs));
      if (!seen.contains(d)) seen.add(d);
    }
    return seen;
  }
}

HcReadOutcome<List<HrSample>> _failed(String code) =>
    HcReadOutcome<List<HrSample>>(
        value: const [], errorCode: code, errorDetails: 'IOException');

void main() {
  setUp(HealthHistorySync.debugResetFlight);
  tearDown(HealthHistorySync.debugResetFlight);

  final noon = DateTime(2026, 11, 20, 12);

  test('B1: one bad day cannot fail the pass — its clean former '
      'chunk-mates fill, it alone stays due, read > 0', () async {
    final rig = _Rig(noon);
    final nov5 = _day(2026, 11, 5);
    final nov12 = _day(2026, 11, 12); // the bad day
    final nov13 = _day(2026, 11, 13); // clean, shared its chunk
    final nov19 = _day(2026, 11, 19);
    await rig.init([
      _s(nov5, 0, 110), _s(nov5, 1, 118), _s(nov5, 2, 70),
      _s(nov12, 0, 150), _s(nov12, 1, 150),
      _s(nov13, 0, 140), _s(nov13, 1, 70),
      _s(nov19, 0, 125), _s(nov19, 1, 90), _s(nov19, 2, 70),
    ]);
    // Fresh coverage: every sweep day is due (the baseline
    // fixture's shape). Any range touching Nov 12 fails.
    rig.hc.overrideFor = (startMs, endMs) {
      if (startMs < _ms(_day(2026, 11, 13)) &&
          endMs > _ms(_day(2026, 11, 12))) {
        return _failed('HR_SAMPLES_READ_FAILED');
      }
      return null;
    };
    expect(await rig.sync.capture(), isTrue);

    final all = await rig.store.readAll();
    expect(all['2026-11-05']?.maxHrBpm, 118);
    // THE fix: Nov 13 fills now — under the pre-change 7-day
    // chunk shape this exact fixture left it null (B1 baseline
    // evidence, B1-BASELINE-EVIDENCE.md).
    expect(all['2026-11-13']?.maxHrBpm, 140);
    expect(all['2026-11-19']?.maxHrBpm, 125);
    expect(all['2026-11-12']?.maxHrBpm, isNull);
    final counts = rig.coverage.lastPass!.perType['spikeSummary']!;
    expect(counts.read, greaterThan(0));
    expect(counts.failed, 1); // only the bad day
    final due = rig.dueNow();
    expect(due, contains('2026-11-12'));
    expect(due, isNot(contains('2026-11-13')));
  });

  test('B2: a day whose 2h windows time out lands clean on the '
      '1h retry and is written', () async {
    final rig = _Rig(noon);
    final nov18 = _day(2026, 11, 18);
    await rig.init([_s(nov18, 630, 145), _s(nov18, 631, 80)]);
    await rig.closeAllExcept({'2026-11-18'});
    rig.hc.overrideFor = (startMs, endMs) {
      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      if (_ds(start) == '2026-11-18' &&
          endMs - startMs == const Duration(hours: 2).inMilliseconds) {
        return _failed('READ_TIMEOUT');
      }
      return null;
    };
    expect(await rig.sync.capture(), isTrue);
    final all = await rig.store.readAll();
    expect(all['2026-11-18']?.maxHrBpm, 145);
    expect(rig.dueNow(), isNot(contains('2026-11-18')));
  });

  test('B3: a day exhausting its 45s budget defers (stays due, '
      'no summary) and the pass proceeds to the next due day',
      () async {
    final rig = _Rig(noon);
    final nov18 = _day(2026, 11, 18);
    final nov20 = _day(2026, 11, 20);
    await rig.init([
      _s(nov18, 600, 133), _s(nov18, 601, 70),
      _s(nov20, 600, 150), _s(nov20, 601, 70),
    ]);
    await rig.closeAllExcept({'2026-11-18', '2026-11-20'});
    // Today walks FIRST and is the slow day: every read for it
    // burns 20 s of the fake clock and fails. Window 1 (20s) +
    // halves (40s, 60s) → the reader's 45 s day budget stops it
    // before window 2.
    rig.hc.onCall = (startMs, endMs) {
      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      if (_ds(start) == '2026-11-20') {
        rig.now = rig.now.add(const Duration(seconds: 20));
      }
    };
    rig.hc.overrideFor = (startMs, endMs) {
      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      if (_ds(start) == '2026-11-20') {
        return _failed('HR_SAMPLES_READ_FAILED');
      }
      return null;
    };
    expect(await rig.sync.capture(), isTrue);
    final all = await rig.store.readAll();
    // Deferred: no summary for today, still due.
    expect(all['2026-11-20']?.maxHrBpm, isNull);
    expect(rig.dueNow(), contains('2026-11-20'));
    // The pass proceeded: the next due day filled in the SAME pass.
    expect(all['2026-11-18']?.maxHrBpm, 133);
    // Today was abandoned after its first window + halves (3
    // calls), not walked window by window to the bitter end.
    final todayCalls = rig.hc.rangeCalls.where((c) =>
        _ds(DateTime.fromMillisecondsSinceEpoch(c.startMs)) ==
        '2026-11-20');
    expect(todayCalls, hasLength(3));
  });

  test('B4: no bridge flood — peak concurrent day-reads during a '
      'multi-day pass is 1', () async {
    final rig = _Rig(noon);
    await rig.init([
      _s(_day(2026, 11, 18), 600, 120),
      _s(_day(2026, 11, 19), 600, 121),
      _s(_day(2026, 11, 20), 600, 122),
    ]);
    await rig.closeAllExcept(
        {'2026-11-18', '2026-11-19', '2026-11-20'});
    expect(await rig.sync.capture(), isTrue);
    expect(rig.hc.rangeCalls.length, greaterThan(24));
    expect(rig.hc.peakInFlight, 1);
  });

  test('B5: progress persists across interruption — a pass '
      'stopped by its budget keeps its completed days; the next '
      'pass excludes them', () async {
    final rig = _Rig(noon);
    await rig.init([
      _s(_day(2026, 11, 14), 600, 114),
      _s(_day(2026, 11, 16), 600, 116),
      _s(_day(2026, 11, 18), 600, 118),
      _s(_day(2026, 11, 19), 600, 119),
      _s(_day(2026, 11, 20), 600, 120),
    ]);
    await rig.closeAllExcept({
      '2026-11-14',
      '2026-11-16',
      '2026-11-18',
      '2026-11-19',
      '2026-11-20',
    });
    // Pass 1: each day's LAST window read burns 130 s of fake
    // clock (the read itself lands clean — the burn lands after
    // the day's windows are done). Today (130s) + Nov 14 (260s)
    // complete; the 4-minute pass budget then stops the walk.
    var burn = true;
    rig.hc.onCall = (startMs, endMs) {
      if (!burn) return;
      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      if (start.hour == 22) {
        rig.now = rig.now.add(const Duration(seconds: 130));
      }
    };
    expect(await rig.sync.capture(), isTrue);
    var all = await rig.store.readAll();
    expect(all['2026-11-20']?.maxHrBpm, 120); // today, walked first
    expect(all['2026-11-14']?.maxHrBpm, 114);
    expect(all['2026-11-16']?.maxHrBpm, isNull); // never started
    var due = rig.dueNow();
    // (Today is ALWAYS due by the coverage rule, so it never
    // leaves the due set — the persisted-progress evidence is
    // the past day: Nov 14's summary is written AND its due-ness
    // is closed, while unstarted Nov 16 stays due.)
    expect(due, isNot(contains('2026-11-14')));
    expect(due, contains('2026-11-16'));

    // Pass 2 (later, no clock burn): the remaining days drain;
    // the completed days are not re-walked.
    burn = false;
    rig.now = rig.now.add(const Duration(hours: 7));
    rig.hc.rangeCalls.clear();
    expect(await rig.sync.capture(), isTrue);
    all = await rig.store.readAll();
    expect(all['2026-11-16']?.maxHrBpm, 116);
    expect(all['2026-11-18']?.maxHrBpm, 118);
    expect(all['2026-11-19']?.maxHrBpm, 119);
    expect(rig.visitedDays(),
        isNot(contains('2026-11-14')));
    due = rig.dueNow();
    expect(due, isNot(contains('2026-11-16')));
  });

  test('B6: clean gate preserved — a day with ONE missing hour '
      'writes NO summary (mutation-checked: relaxing the gate to '
      'accept partial days fails this test)', () async {
    final rig = _Rig(noon);
    final nov18 = _day(2026, 11, 18);
    await rig.init([
      _s(nov18, 270, 88), // 04:30 — the landed half of hour 4–5
      _s(nov18, 630, 150), // 10:30 — would set maxHr 150 if used
      _s(nov18, 631, 70),
    ]);
    await rig.closeAllExcept({'2026-11-18'});
    rig.hc.overrideFor = (startMs, endMs) {
      // The 04:00–06:00 window fails; of its halves, 04:00–05:00
      // lands but 05:00–06:00 fails — hour 5 is missing.
      if (startMs == _ms(_day(2026, 11, 18, 4)) &&
          endMs == _ms(_day(2026, 11, 18, 6))) {
        return _failed('HR_SAMPLES_READ_FAILED');
      }
      if (startMs == _ms(_day(2026, 11, 18, 5)) &&
          endMs == _ms(_day(2026, 11, 18, 6))) {
        return _failed('HR_SAMPLES_READ_FAILED');
      }
      return null;
    };
    expect(await rig.sync.capture(), isTrue);
    final all = await rig.store.readAll();
    // No summary at all for the partial day — the landed 150 bpm
    // sample must NOT understate/overwrite anything.
    expect(all['2026-11-18']?.maxHrBpm, isNull);
    expect(all['2026-11-18']?.spikeCount, isNull);
    expect(rig.dueNow(), contains('2026-11-18')); // stays due
  });

  test('B7: walk order is today first, then oldest → newest; no '
      'new day starts after the ~4 min pass budget', () async {
    final rig = _Rig(noon);
    await rig.init([
      _s(_day(2026, 11, 14), 600, 114),
      _s(_day(2026, 11, 16), 600, 116),
      _s(_day(2026, 11, 19), 600, 119),
      _s(_day(2026, 11, 20), 600, 120),
    ]);
    await rig.closeAllExcept({
      '2026-11-14',
      '2026-11-16',
      '2026-11-19',
      '2026-11-20',
    });
    // Each day's last window burns 100 s: days start at 0s
    // (today), 100s (Nov 14), 200s (Nov 16); Nov 19 would start
    // at 300s — past the 240s pass budget — and never starts.
    rig.hc.onCall = (startMs, endMs) {
      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      if (start.hour == 22) {
        rig.now = rig.now.add(const Duration(seconds: 100));
      }
    };
    expect(await rig.sync.capture(), isTrue);
    expect(rig.visitedDays(),
        ['2026-11-20', '2026-11-14', '2026-11-16']);
    expect(rig.dueNow(), contains('2026-11-19')); // unstarted, due
    final all = await rig.store.readAll();
    expect(all['2026-11-19']?.maxHrBpm, isNull);
  });
}
