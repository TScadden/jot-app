import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// WHOLE-PASS DEADLINE (founder report, Dec 26, 2026: "it's
/// almost 2pm why don't I have a score").
///
/// Every leg of the capture was bounded on its own and the pass
/// was not, so on a dense device the bounds stacked — a resting
/// HR read that times out at 3 minutes, a calories read that
/// times out at 3 more, a 4-minute spike walk, then the battery
/// backfill and the tail — and the pass ran past every ceiling
/// Android gives it. It was killed before `record-pass`, so
/// `markCaptured` never ran. The founder's device went two and a
/// half days without a completed capture (last one Dec 24, 2:12
/// PM), and because the post-capture run is the ONLY trigger
/// allowed to score TODAY, today was never scored: "Today's score
/// has not been calculated yet", with the Battery behind it
/// waiting on a score that could not arrive. The data was in the
/// store the whole time.
///
/// This suite pins the deadline's contract:
///  (a) when the score-critical legs eat the pass's time, the
///      best-effort calories leg is SKIPPED and the pass still
///      reaches its end — today is scored and the capture is
///      stamped;
///  (b) a pass inside the deadline is unchanged: calories reads;
///  (c) the skipped leg's days are DEFERRED, not failed — it
///      writes no diagnostics entry and marks no coverage, so
///      the next pass reads them;
///  (d) the score the pass writes carries THIS pass's pull
///      stamp, not the previous capture's — the stamp the
///      watch's provenance gate reads.

class _FakeStore {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

int _ms(DateTime d) => d.millisecondsSinceEpoch;

const _today = '2026-12-26';
final _todayStart = DateTime(2026, 12, 26);

/// 28 prior days of full baselines, so today can score.
List<DailyBiometrics> _priors() => [
      for (var i = 28; i >= 1; i--)
        DailyBiometrics(
          date: _ds(DateTime(2026, 12, 26 - i)),
          sleepMinutes: 480,
          hrvRmssdMs: 50,
          restingHrBpm: 60,
        ),
    ];

/// Last night: 23:00 Dec 25 -> 06:30 Dec 26.
final _session = SleepSessionRaw(
  date: _today,
  startMs: _ms(DateTime(2026, 12, 25, 23, 0)),
  endMs: _ms(DateTime(2026, 12, 26, 6, 30)),
);

/// A Health Connect whose reads COST TIME on the shared test
/// clock — the founder's device expressed as a fake: the reads
/// that feed the score are slow, and the calories read is slower
/// still and returns nothing (his times out 180/180 every pass).
class _SlowHc extends HealthConnectService {
  _SlowHc({required this.advance});

  /// Moves the shared clock the capture reads.
  final void Function(Duration) advance;

  Duration restingHrCost = Duration.zero;
  Duration sleepCost = Duration.zero;
  Duration hrvCost = Duration.zero;
  Duration caloriesCost = const Duration(minutes: 3);

  /// Set by the calories read — the leg the deadline drops.
  bool caloriesRead = false;
  bool caloriesTimeout = false;
  int calorieCalls = 0;
  int heartCalls = 0;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async {
    advance(restingHrCost);
    return const [(date: _today, bpm: 60)];
  }

  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) async {
    advance(sleepCost);
    return HcReadOutcome(
      value: summarizeSleepSessions([_session]),
      sleepSessions: [_session],
    );
  }

  @override
  Future<HcReadOutcome<List<({int t, double ms, int tier})>>>
      readHrvSamplesWithOutcome(int days) async {
    advance(hrvCost);
    return HcReadOutcome(value: [
      (t: _ms(DateTime(2026, 12, 26, 2, 0)), ms: 50.0, tier: 1),
    ]);
  }

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
      int days) async {
    caloriesRead = true;
    advance(caloriesCost);
    return const [];
  }

  @override
  Future<HcReadOutcome<List<({String date, int kcal})>>>
      readCaloriesHistoryWithOutcome(int days) async {
    caloriesRead = true;
    calorieCalls++;
    advance(caloriesCost);
    return HcReadOutcome(
        value: const [],
        errorCode: caloriesTimeout ? 'CALORIES_HISTORY_TIMEOUT' : null);
  }

  @override
  Future<HcReadOutcome<List<({String date, int kcal})>>>
      readCaloriesHistoryWindowWithOutcome(int days,
          {int endOffsetDays = 0}) =>
      readCaloriesHistoryWithOutcome(days);

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    heartCalls++;
    return const HcReadOutcome(value: []);
  }
}

Future<HealthHistoryStore> _seededStore() async {
  final store = HealthHistoryStore.testInstance();
  final fake = _FakeStore();
  store.debugSetStore(read: fake.read, write: fake.write, delete: fake.delete);
  await store.mergeRefresh(_priors());
  await store.markSleepTotalsRuleVersion(
      HealthHistoryStore.currentSleepTotalsRuleVersion);
  await store.markHrvBackfillComplete();
  await store.markSpikeBackfillComplete();
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DateTime nowAt;
  late _SlowHc hc;

  setUp(() {
    HealthHistorySync.debugResetFlight();
    nowAt = DateTime(2026, 12, 26, 13, 51);
    hc = _SlowHc(advance: (d) => nowAt = nowAt.add(d));
  });
  tearDown(() {
    HealthHistorySync.debugResetFlight();
    HealthHistorySync.passDeadline = const Duration(minutes: 6);
  });

  Future<void> capture(HealthHistoryStore store) async {
    final sync = HealthHistorySync.withDeps(
        hc: hc, store: store, now: () => nowAt);
    await sync.captureFromHealthConnect(force: true);
  }

  group('(a) an overdue pass drops best-effort work and finishes', () {
    test(
        'score legs that eat the deadline skip calories, and the '
        'pass still scores today and stamps the capture', () async {
      final store = await _seededStore();
      // Seven minutes of score-critical reads: past the deadline
      // before the calories leg is reached.
      hc.restingHrCost = const Duration(minutes: 3);
      hc.sleepCost = const Duration(minutes: 1);
      hc.hrvCost = const Duration(minutes: 3);
      await capture(store);

      expect(hc.caloriesRead, isFalse,
          reason: 'the deadline must drop the leg that feeds no '
              'score before it costs the pass its ending');

      final row = (await store.readAll())[_today]!;
      expect(row.dailyScore, isNotNull,
          reason: 'today is scored by the post-capture run and '
              'nothing else — a pass that does not reach it is '
              'a day with no score');
      expect(store.lastCaptureMs, isNotNull,
          reason: 'the pass must reach markCaptured: a frozen '
              'lastCaptureMs is what fails the watch provenance '
              'gate and the 30-minute app-open floor');
    });

    test('the score legs themselves are never dropped', () async {
      final store = await _seededStore();
      hc.restingHrCost = const Duration(minutes: 9);
      await capture(store);
      final row = (await store.readAll())[_today]!;
      // Resting HR ran first and overran the deadline on its
      // own; sleep and HRV still run (critical-first), so today
      // has its two legs and a score.
      expect(row.restingHrBpm, 60);
      expect(row.sleepMinutes, 450);
      expect(row.hrvRmssdMs, 50.0);
      expect(row.dailyScore, isNotNull);
    });
  });

  group('(b) a pass inside the deadline is unchanged', () {
    test('calories reads when the pass has time', () async {
      final store = await _seededStore();
      hc.restingHrCost = const Duration(seconds: 10);
      hc.sleepCost = const Duration(seconds: 10);
      hc.hrvCost = const Duration(seconds: 10);
      hc.caloriesCost = const Duration(seconds: 10);
      await capture(store);
      expect(hc.caloriesRead, isTrue);
      expect((await store.readAll())[_today]!.dailyScore, isNotNull);
      expect(store.lastCaptureMs, isNotNull);
    });
  });

  test('calorie timeout and salvage leave time for heart ingestion', () async {
    final store = await _seededStore();
    // 4m 30s critical work leaves 90s. A 20s native calorie timeout
    // can fit, but a second 25s-bounded request would consume the
    // minute reserved for Heart.
    hc.restingHrCost = const Duration(minutes: 2);
    hc.sleepCost = const Duration(minutes: 2);
    hc.hrvCost = const Duration(seconds: 30);
    hc.caloriesCost = const Duration(seconds: 20);
    hc.caloriesTimeout = true;
    await capture(store);
    expect(hc.calorieCalls, 1);
    expect(hc.heartCalls, greaterThan(0));
    expect(store.lastCaptureMs, isNotNull);
  });

  test('near deadline, calories defer rather than starving Heart', () async {
    final store = await _seededStore();
    hc.restingHrCost = const Duration(minutes: 3);
    hc.sleepCost = const Duration(minutes: 2);
    hc.hrvCost = Duration.zero;
    await capture(store);
    expect(hc.calorieCalls, 0);
    expect(hc.heartCalls, greaterThan(0));
    expect(store.lastCaptureMs, isNotNull);
  });

  group('(c) a dropped leg is deferred, not failed', () {
    test('the skipped calories leg writes no failure evidence',
        () async {
      final store = await _seededStore();
      hc.restingHrCost = const Duration(minutes: 7);
      await capture(store);
      expect(store.lastCaptureDiagnostics['calories'], isNull,
          reason: 'a leg that never ran has no read outcome — '
              'recording one would show the founder a failure '
              'that did not happen');
    });
  });

  group('(e) the score door', _scoreDoorTests);

  group('(d) the score carries this pass\'s pull stamp', () {
    test(
        'a score written by the post-capture run is stamped with '
        'the pass that merged its data', () async {
      final store = await _seededStore();
      // A capture that completed days ago: the stale stamp the
      // founder's device was carrying.
      await store.markCaptured(_ms(_todayStart.subtract(
          const Duration(days: 2))));
      hc.restingHrCost = const Duration(seconds: 10);
      hc.sleepCost = const Duration(seconds: 10);
      hc.hrvCost = const Duration(seconds: 10);
      hc.caloriesCost = const Duration(seconds: 10);
      final startedAt = nowAt;
      await capture(store);

      final meta = store.scoreMetaFor(_today);
      expect(meta, isNotNull);
      expect(meta!.pulledAtMs, _ms(startedAt),
          reason: 'the pull stamp names the capture the score '
              'followed — its own. Stamped with the PREVIOUS '
              'capture, a score computed from this morning\'s '
              'readings predates the day it scores and the '
              'watch gate nulls it.');
      expect(meta.pulledAtMs! >= _ms(_todayStart), isTrue,
          reason: 'the provenance gate requires a pull at or '
              'after the start of the scored day');
    });
  });
}

/// THE SCORE DOOR (founder, Dec 26, 2026: "is there a way we can
/// force a sync when daily score needs something?").
///
/// A pass for the score's three inputs and nothing else — the
/// deadline above, spent before the pass starts. These pin that
/// it reads the three, skips the rest, writes today down, and is
/// not turned away by the throttles that exist to stop routine
/// passes piling up.
void _scoreDoorTests() {
  late DateTime nowAt;
  late _SlowHc hc;

  setUp(() {
    HealthHistorySync.debugResetFlight();
    nowAt = DateTime(2026, 12, 26, 13, 51);
    hc = _SlowHc(advance: (d) => nowAt = nowAt.add(d));
  });
  tearDown(() => HealthHistorySync.debugResetFlight());

  Future<void> scoreCapture(HealthHistoryStore store) async {
    final sync = HealthHistorySync.withDeps(
        hc: hc, store: store, now: () => nowAt);
    await sync.captureForScore();
  }

  test('reads the three score legs, skips calories, scores today',
      () async {
    final store = await _seededStore();
    await scoreCapture(store);
    final row = (await store.readAll())[_today]!;
    expect(row.restingHrBpm, 60);
    expect(row.sleepMinutes, 450);
    expect(row.hrvRmssdMs, 50.0);
    expect(hc.caloriesRead, isFalse,
        reason: 'the score door reads what the score needs');
    expect(row.dailyScore, isNotNull);
    expect(store.lastCaptureMs, isNotNull);
  });

  test('is not turned away by the 30-minute app-open floor',
      () async {
    final store = await _seededStore();
    // A capture a minute ago: an app-open pass would be skipped.
    await store.markCaptured(
        _ms(nowAt.subtract(const Duration(minutes: 1))));
    expect(
        HealthHistorySync.shouldSkipAppOpenCapture(
          nowMs: _ms(nowAt),
          lastCaptureMs: _ms(nowAt.subtract(const Duration(minutes: 1))),
          isFirst: false,
        ),
        isTrue,
        reason: 'the premise: this is a pass the floor would skip');
    await scoreCapture(store);
    expect((await store.readAll())[_today]!.dailyScore, isNotNull,
        reason: 'the door is opened only when today has no '
            'score, which is the state a throttle has nothing '
            'to protect');
  });
}
