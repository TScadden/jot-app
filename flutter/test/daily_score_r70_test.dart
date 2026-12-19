import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/sleep_need_v2.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/daily_score_screen.dart';
import 'package:tabs_lab/src/features/home/daily_score_vocabulary.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'test_helpers.dart';

/// In-memory fake for the store's storage functions.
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

/// [count] consecutive dates ending the day BEFORE [anchor]
/// (oldest first), for building baseline history.
List<String> _priorDates(String anchor, int count) {
  final a = DateTime.parse(anchor);
  return [
    for (var i = count; i >= 1; i--) _ds(calendarDaysBefore(a, i)),
  ];
}

Map<String, DailyBiometrics> _mapOf(Iterable<DailyBiometrics> rows) =>
    {for (final r in rows) r.date: r};

HealthHistoryStore _fakeStore(_FakeStore fake) {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: fake.read, write: fake.write, delete: fake.delete);
  return store;
}

/// Instant snapshot capture for screen pumps (amendment, Oct 20,
/// 2026): the screens await a snapshot capture before computing,
/// and an unmocked Health Connect channel's futures legitimately
/// pend in widget tests — so pumps inject a completed one.
Future<bool> _instantSnapshot({bool force = false}) async => true;

void main() {
  group('formula: sleep component', () {
    test('squared below need, capped at need, no bonus above', () {
      expect(scoreSleepComponent(0), 0);
      expect(scoreSleepComponent(0.5), 25);
      expect(scoreSleepComponent(0.75), 56.25);
      expect(scoreSleepComponent(1.0), 100);
      expect(scoreSleepComponent(1.4), 100);
    });

    // Founder decision, Oct 28, 2026: the squared curve's
    // acceptance points, computed by hand from 100 × c².
    test('acceptance points for the squared curve', () {
      expect(scoreSleepComponent(0.25), 6.25);
      // 276 asleep of a 636 need: (276/636)² × 100 = 18.8323…
      expect(scoreSleepComponent(276 / 636), closeTo(18.83, 0.01));
      expect(scoreSleepComponent(0.60), closeTo(36, 1e-9));
      expect(scoreSleepComponent(0.80), closeTo(64, 1e-9));
      expect(scoreSleepComponent(1.00), 100);
    });
  });

  group('acceptance: squared sleep curve totals (Oct 28, 2026)', () {
    const target = '2026-10-17';

    // Priors carry HRV 40 ms and resting HR 60 bpm throughout, so
    // a target day with HRV 50 ms (+25% → subscore 100) and
    // resting HR 59 bpm (−1.667% → subscore 75) holds those two
    // components fixed while sleep varies.
    Map<String, DailyBiometrics> daysWithSleep(
      List<int> priorSleep,
      int targetSleep,
    ) =>
        _mapOf([
          for (var i = 0; i < priorSleep.length; i++)
            DailyBiometrics(
              date: _priorDates(target, priorSleep.length)[i],
              sleepMinutes: priorSleep[i],
              hrvRmssdMs: 40,
              restingHrBpm: 60,
            ),
          DailyBiometrics(
            date: target,
            sleepMinutes: targetSleep,
            hrvRmssdMs: 50,
            restingHrBpm: 59,
          ),
        ]);

    void checkTotal(
      Map<String, DailyBiometrics> days, {
      required double sleepSubscore,
      required double dailyExact,
      required int dailyScore,
    }) {
      final c = computeDailyScore(days, target)!;
      expect(c.sleepScore, closeTo(sleepSubscore, 0.001));
      expect(c.hrvScore, 100);
      expect(c.restingHrScore, closeTo(75, 1e-9));
      expect(c.dailyExact, closeTo(dailyExact, 0.001));
      expect(c.dailyScore, dailyScore);
    }

    // Need 480 (28 priors at 480, no debt); weights 40/35/25 with
    // HRV 100 and RHR 75 held fixed: total = (40·sleep + 3500 +
    // 1875) / 100.
    test('sleep 25% of need → subscore 6.25, total 56', () {
      checkTotal(daysWithSleep(List.filled(28, 480), 120),
          sleepSubscore: 6.25, dailyExact: 56.25, dailyScore: 56);
    });

    test('sleep 47.4% of need (276 of 582) → subscore 22.51, total 63',
        () {
      // Sleep Need v2 (algorithm v3): the same history that gave
      // R70 a 636 need (p75 base 516 + the 120 debt cap) gives v2
      // a 492 baseline (P90 516 shrunk toward the 480 prior) and,
      // with the slow ledger at ~475 after the seven 400 nights,
      // a capped +90 spread: tonight 582. The squared curve and
      // the weights are unchanged — only the need moved, which
      // is exactly what the v3 bump records.
      final days = daysWithSleep(
          [...List.filled(21, 516), ...List.filled(7, 400)], 276);
      final c = computeDailyScore(days, target)!;
      expect(c.sleepNeedMinutes, 582);
      expect(c.sleepBaselineMinutes, 492);
      expect(c.sleepNeedHalfRangeMinutes, 60);
      expect(c.asleepMinutes, 276);
      checkTotal(days,
          sleepSubscore: 22.51, dailyExact: 62.754, dailyScore: 63);
    });

    test('sleep 60% of need → subscore 36, total 68', () {
      checkTotal(daysWithSleep(List.filled(28, 480), 288),
          sleepSubscore: 36, dailyExact: 68.15, dailyScore: 68);
    });

    test('sleep 80% of need → subscore 64, total 79', () {
      checkTotal(daysWithSleep(List.filled(28, 480), 384),
          sleepSubscore: 64, dailyExact: 79.35, dailyScore: 79);
    });

    test('sleep 100% of need → subscore 100, total 94', () {
      checkTotal(daysWithSleep(List.filled(28, 480), 480),
          sleepSubscore: 100, dailyExact: 93.75, dailyScore: 94);
    });
  });

  group('formula: HRV component anchors', () {
    // Baseline median 40 ms.
    test('at baseline = 70', () => expect(scoreHrvComponent(40, 40), 70));
    test('+25% saturates at 100', () {
      expect(scoreHrvComponent(50, 40), 100);
      expect(scoreHrvComponent(80, 40), 100);
    });
    test('-40% saturates at 0', () {
      expect(scoreHrvComponent(24, 40), 0);
      expect(scoreHrvComponent(10, 40), 0);
    });
    test('interpolates linearly between anchors', () {
      expect(scoreHrvComponent(32, 40), closeTo(35, 1e-9)); // -20%
      expect(scoreHrvComponent(45, 40), closeTo(85, 1e-9)); // +12.5%
    });
  });

  group('formula: resting HR component anchors (inverted)', () {
    // Baseline median 60 bpm.
    test('at baseline = 70', () => expect(scoreRestingHrComponent(60, 60), 70));
    test('benefit saturates at -10% and goes no higher', () {
      expect(scoreRestingHrComponent(54, 60), 100);
      expect(scoreRestingHrComponent(40, 60), 100); // far below: still 100
    });
    test('+20% saturates at 0', () {
      expect(scoreRestingHrComponent(72, 60), 0);
      expect(scoreRestingHrComponent(90, 60), 0);
    });
    test('interpolates linearly between anchors', () {
      expect(scoreRestingHrComponent(57, 60), closeTo(85, 1e-9)); // -5%
      expect(scoreRestingHrComponent(66, 60), closeTo(35, 1e-9)); // +10%
    });
  });

  test('medianOf handles odd and even counts', () {
    expect(medianOf([3, 1, 2]), 2);
    expect(medianOf([4, 1, 3, 2]), 2.5);
  });

  group('computeDailyScore', () {
    const target = '2026-10-17';

    test('sleep only: renormalized to the sleep score alone', () {
      final days = _mapOf([
        for (final d in _priorDates(target, 28))
          DailyBiometrics(date: d, sleepMinutes: 480),
        const DailyBiometrics(date: target, sleepMinutes: 240),
      ]);
      final c = computeDailyScore(days, target)!;
      // Need from priors = 480 (p75 480, no debt) → ratio 0.5,
      // squared → 25.
      expect(c.sleepScore, 25);
      expect(c.hrvScore, isNull);
      expect(c.restingHrScore, isNull);
      expect(c.dailyScore, 25);
      expect(c.asleepMinutes, 240);
      expect(c.sleepNeedMinutes, 480);
    });

    test('HRV only: at baseline median scores 70', () {
      final days = _mapOf([
        for (final d in _priorDates(target, 10))
          DailyBiometrics(date: d, hrvRmssdMs: 40),
        const DailyBiometrics(date: target, hrvRmssdMs: 40),
      ]);
      final c = computeDailyScore(days, target)!;
      expect(c.hrvScore, 70);
      expect(c.dailyScore, 70);
      expect(c.hrvBaselineMs, 40);
    });

    test('resting HR only: -10% below baseline saturates at 100', () {
      final days = _mapOf([
        for (final d in _priorDates(target, 10))
          DailyBiometrics(date: d, restingHrBpm: 60),
        const DailyBiometrics(date: target, restingHrBpm: 54),
      ]);
      final c = computeDailyScore(days, target)!;
      expect(c.restingHrScore, 100);
      expect(c.dailyScore, 100);
    });

    test('two components renormalize over their combined weight', () {
      final days = _mapOf([
        for (final d in _priorDates(target, 28))
          DailyBiometrics(date: d, sleepMinutes: 480, hrvRmssdMs: 40),
        const DailyBiometrics(date: target, sleepMinutes: 240, hrvRmssdMs: 40),
      ]);
      final c = computeDailyScore(days, target)!;
      // Sleep ratio 0.5 squared → 25: (40*25 + 35*70) / 75 = 46.
      expect(c.dailyExact, closeTo(46, 0.001));
      expect(c.dailyScore, 46);
    });

    test('fewer than 7 baseline days: component unavailable', () {
      final days = _mapOf([
        for (final d in _priorDates(target, 6))
          DailyBiometrics(date: d, hrvRmssdMs: 40),
        const DailyBiometrics(date: target, hrvRmssdMs: 40),
      ]);
      expect(computeDailyScore(days, target), isNull);
    });

    test('sleep unavailable with only 6 prior nights', () {
      final days = _mapOf([
        for (final d in _priorDates(target, 6))
          DailyBiometrics(date: d, sleepMinutes: 480),
        const DailyBiometrics(date: target, sleepMinutes: 480),
      ]);
      expect(computeDailyScore(days, target), isNull);
    });

    test('no available component: null score (cold start)', () {
      final days = _mapOf([
        const DailyBiometrics(date: target, caloriesKcal: 2000),
      ]);
      expect(computeDailyScore(days, target), isNull);
      expect(computeDailyScore(days, '2026-01-01'), isNull);
    });

    test('baseline window is the most recent 28 days with data', () {
      // 20 older days at 20 ms, then 15 newer days at 60 ms. The
      // most-recent-28 window = 13x20 + 15x60 → median 60, so a
      // 60 ms day sits AT baseline (70). Using all 35 days would
      // give median 20 and a saturated 100.
      final priors = _priorDates(target, 35);
      final days = _mapOf([
        for (var i = 0; i < priors.length; i++)
          DailyBiometrics(
              date: priors[i], hrvRmssdMs: i < 20 ? 20 : 60),
        const DailyBiometrics(date: target, hrvRmssdMs: 60),
      ]);
      expect(computeDailyScore(days, target)!.hrvScore, 70);
    });

    test('baseline counts days strictly before the scored day', () {
      // Only 6 prior HRV days; a LATER day carrying HRV must not
      // complete the baseline.
      final days = _mapOf([
        for (final d in _priorDates(target, 6))
          DailyBiometrics(date: d, hrvRmssdMs: 40),
        const DailyBiometrics(date: target, hrvRmssdMs: 40),
        const DailyBiometrics(date: '2026-10-18', hrvRmssdMs: 40),
      ]);
      expect(computeDailyScore(days, target), isNull);
    });
  });

  group('store: score persistence', () {
    late _FakeStore fake;
    late HealthHistoryStore store;

    setUp(() {
      fake = _FakeStore();
      store = _fakeStore(fake);
    });

    test('older blob without score keys loads with null scores', () async {
      fake.values[HealthHistoryStore.storageKey] = jsonEncode({
        'ownerEmail': null,
        'lastCaptureMs': null,
        'days': {
          '2026-10-01': {'date': '2026-10-01', 'restingHrBpm': 60},
        },
      });
      final all = await store.readAll();
      expect(all['2026-10-01']!.restingHrBpm, 60);
      expect(all['2026-10-01']!.dailyScore, isNull);
      expect(all['2026-10-01']!.scoreSleep, isNull);
    });

    test('score round-trips through the blob, including a 0 score',
        () async {
      await store.mergeRefresh([
        const DailyBiometrics(date: '2026-10-01', restingHrBpm: 60),
      ]);
      final ok = await store.persistScore('2026-10-01',
          dailyScore: 0, scoreSleep: 0);
      expect(ok, isTrue);
      final reloaded = _fakeStore(fake);
      final all = await reloaded.readAll();
      expect(all['2026-10-01']!.dailyScore, 0);
      expect(all['2026-10-01']!.scoreSleep, 0);
      expect(all['2026-10-01']!.scoreHrv, isNull);
    });

    test('persistScore refuses a missing day and a scored day', () async {
      expect(await store.persistScore('2026-10-01', dailyScore: 50), isFalse);
      await store.mergeRefresh([
        const DailyBiometrics(date: '2026-10-01', restingHrBpm: 60),
      ]);
      expect(await store.persistScore('2026-10-01', dailyScore: 50), isTrue);
      expect(await store.persistScore('2026-10-01', dailyScore: 99), isFalse);
      final all = await store.readAll();
      expect(all['2026-10-01']!.dailyScore, 50);
    });

    test('merges never touch score fields', () async {
      await store.mergeRefresh([
        const DailyBiometrics(
            date: '2026-10-01', restingHrBpm: 60, sleepMinutes: 400),
      ]);
      await store.persistScore('2026-10-01',
          dailyScore: 72, scoreSleep: 80, scoreRestingHr: 60);

      // A capture row that CHANGES biometrics and (maliciously /
      // accidentally) carries score values of its own.
      final bogus = const DailyBiometrics(
              date: '2026-10-01', restingHrBpm: 61, caloriesKcal: 2100)
          .withScores(
              dailyScore: 5, scoreSleep: 5, scoreHrv: 5, scoreRestingHr: 5);
      await store.mergeRefresh([bogus]);
      var row = (await store.readAll())['2026-10-01']!;
      expect(row.restingHrBpm, 61); // refresh still wins on biometrics
      expect(row.dailyScore, 72); // scores untouched
      expect(row.scoreSleep, 80);
      expect(row.scoreHrv, isNull);
      expect(row.scoreRestingHr, 60);

      await store.mergeFillGaps([bogus]);
      row = (await store.readAll())['2026-10-01']!;
      expect(row.dailyScore, 72);
      expect(row.scoreHrv, isNull);

      // A brand-new day inserted by a merge drops incoming scores.
      final bogusNew = const DailyBiometrics(date: '2026-10-02', restingHrBpm: 58)
          .withScores(
              dailyScore: 5, scoreSleep: 5, scoreHrv: 5, scoreRestingHr: 5);
      await store.mergeRefresh([bogusNew]);
      final newRow = (await store.readAll())['2026-10-02']!;
      expect(newRow.restingHrBpm, 58);
      expect(newRow.dailyScore, isNull);
      expect(newRow.scoreSleep, isNull);
    });
  });

  group('engine: write-once freeze against baseline drift', () {
    test('a scored day never changes when earlier data drifts', () async {
      final fake = _FakeStore();
      final store = _fakeStore(fake);
      const target = '2026-10-17';
      final priors = _priorDates(target, 28);
      await store.mergeRefresh([
        for (final d in priors)
          DailyBiometrics(date: d, hrvRmssdMs: 40, restingHrBpm: 60),
        const DailyBiometrics(date: target, hrvRmssdMs: 40, restingHrBpm: 54),
      ]);
      final engine = DailyScoreEngine(store: store);
      final written = await engine.computeMissingScores();
      expect(written, greaterThan(0));
      var all = await store.readAll();
      expect(all[target]!.dailyScore, 83); // (35 × 70 + 25 × 100) / 60
      expect(all[target]!.scoreHrv, 70);
      expect(all[target]!.scoreRestingHr, 100);
      expect(all[target]!.scoreSleep, isNull);
      final frozenTarget = all[target];

      // Baseline drift: every prior day's resting HR changes
      // (60 → 50 puts the target's 54 at +8% above baseline, reducing
      // the resting-HR component to 42 and the fresh total to 58).
      await store.mergeRefresh([
        for (final d in priors) DailyBiometrics(date: d, restingHrBpm: 50),
      ]);
      // A fresh computation on the drifted data WOULD differ —
      // proving the freeze below is what protects the record.
      final drifted = await store.readAll();
      expect(computeDailyScore(drifted, target)!.dailyScore, 58);

      final rewritten = await engine.computeMissingScores();
      expect(rewritten, 0);
      all = await store.readAll();
      expect(all[target], frozenTarget);
      expect(all[target]!.dailyScore, 83);
    });

    test('engine scores nothing when no baseline exists yet', () async {
      final fake = _FakeStore();
      final store = _fakeStore(fake);
      await store.mergeRefresh([
        const DailyBiometrics(
            date: '2026-10-17', restingHrBpm: 60, hrvRmssdMs: 40),
      ]);
      final written =
          await DailyScoreEngine(store: store).computeMissingScores();
      expect(written, 0);
      expect((await store.readAll())['2026-10-17']!.dailyScore, isNull);
    });
  });

  group('bands + component chips (concept vocabulary)', () {
    test('band boundaries', () {
      expect(bandForScore(100).label, 'Great');
      expect(bandForScore(80).label, 'Great');
      expect(bandForScore(79).label, 'Good');
      expect(bandForScore(60).label, 'Good');
      expect(bandForScore(59).label, 'Low');
      expect(bandForScore(40).label, 'Low');
      expect(bandForScore(39).label, 'Very low');
      expect(bandForScore(0).label, 'Very low');
    });

    test('sleep chip follows the component score', () {
      expect(sleepChipForScore(89).label, 'Good');
      // Juno C2: the 60–79 sleep tier is "Fair" on info, never
      // "Normal" (which now means only within ±2% of baseline).
      expect(sleepChipForScore(70).label, 'Fair');
      expect(sleepChipForScore(70).background, NotelColors.info);
      expect(sleepChipForScore(70).foreground, NotelColors.background);
      expect(sleepChipForScore(50).label, 'Low');
      expect(sleepChipForScore(20).label, 'Very low');
    });

    test('direction chips use the ±2% Normal deadband', () {
      expect(hrvChipForDeviation(12.5).label, 'Above');
      expect(hrvChipForDeviation(1.5).label, 'Normal');
      expect(hrvChipForDeviation(-20).label, 'Below');
      // HRV "Below" keeps the warning fill (Juno C3 carve-out).
      expect(hrvChipForDeviation(-20).background, NotelColors.warning);
      expect(restingHrChipForDeviation(0).label, 'Normal');
      expect(restingHrChipForDeviation(-10).label, 'Below');
      // Juno C3: resting-HR "Below" uses the info fill, identical
      // in color to its "Above" chip.
      expect(restingHrChipForDeviation(-10).background, NotelColors.info);
      expect(
          restingHrChipForDeviation(-10).foreground, NotelColors.background);
      expect(restingHrChipForDeviation(8).label, 'Above');
      expect(restingHrChipForDeviation(8).background, NotelColors.info);
    });
  });

  group('widgets: score circle', () {
    testWidgets('scored circle renders number + label + band chip',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: DailyScoreCircle(score: 72)),
      ));
      expect(find.text('72'), findsOneWidget);
      expect(find.text('Daily Score'), findsOneWidget);
      expect(find.text('Good'), findsOneWidget);
    });

    testWidgets('building state renders a dash and no number', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: DailyScoreCircle(score: null)),
        ),
      ));
      expect(find.text('--'), findsOneWidget);
      expect(find.text('Building'), findsOneWidget);
      // No numeric score anywhere in the building state.
      for (final t in tester.widgetList<Text>(find.byType(Text))) {
        expect(int.tryParse(t.data ?? ''), isNull,
            reason: 'building state must not render a number');
      }
    });
  });

  group('widgets: minimum-legs reasons', () {
    const target = '2026-10-16';
    const hrvDepth = 'Not counted: the baseline needs 7 earlier days.';
    const sleepDepth = 'Not counted: the target estimate needs 14 earlier nights.';

    Future<HealthHistoryStore> seedDetail(
      DailyBiometrics day, {
      int hrvDays = 28,
      int sleepNights = 28,
      DailyBiometrics? nextDay,
    }) async {
      final store = _fakeStore(_FakeStore());
      final dates = _priorDates(day.date, 28);
      await store.mergeRefresh([
        for (var i = 0; i < dates.length; i++)
          DailyBiometrics(
            date: dates[i],
            sleepMinutes: i >= dates.length - sleepNights ? 480 : null,
            hrvRmssdMs: i >= dates.length - hrvDays ? 40 : null,
            restingHrBpm: 60,
          ),
        day,
        ?nextDay,
      ]);
      return store;
    }

    Future<void> showDetail(
      WidgetTester tester, HealthHistoryStore store, String date,
    ) async {
      // Keep all three reason lines mounted for negative assertions.
      await tester.binding.setSurfaceSize(const Size(800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: DailyScoreDayScreen(store: store, date: date),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('t8: the detail read treats a one-leg legacy row as unscored',
        (tester) async {
      final store = await seedDetail(const DailyBiometrics(
        date: target, restingHrBpm: 54,
      ));
      await store.persistScore(target, dailyScore: 100, scoreRestingHr: 100);
      await DailyScoreEngine(store: store).computeMissingScores(onlyDate: target);

      await showDetail(tester, store, target);
      expect(find.text('No score stored for this day.'), findsOneWidget);
      expect(find.byType(DailyScoreFace), findsNothing);
    });

    testWidgets('r1: an existing HRV reading with five priors needs history',
        (tester) async {
      final store = await seedDetail(const DailyBiometrics(
        date: target, sleepMinutes: 480, hrvRmssdMs: 40, restingHrBpm: 60,
      ), hrvDays: 5);
      await store.persistScore(target,
          dailyScore: 88, scoreSleep: 100, scoreRestingHr: 70);
      expect(computeDailyScore(await store.readAll(), target)!.hrvScore, isNull);

      await showDetail(tester, store, target);
      expect(find.text(hrvDepth), findsOneWidget);
      expect(find.textContaining('arrived after'), findsNothing);
    });

    testWidgets('r2: late HRV that now counts gets the arrived-after reason',
        (tester) async {
      final store = await seedDetail(const DailyBiometrics(
        date: target, sleepMinutes: 480, restingHrBpm: 60,
      ));
      await store.persistScore(target,
          dailyScore: 88, scoreSleep: 100, scoreRestingHr: 70);
      await store.mergeRefresh([
        const DailyBiometrics(date: target, hrvRmssdMs: 40),
      ]);
      expect(computeDailyScore(await store.readAll(), target)!.hrvScore, 70);

      await showDetail(tester, store, target);
      expect((
        find.textContaining('arrived after').evaluate().length,
        find.textContaining('baseline needs 7 earlier days',
            skipOffstage: false).evaluate().length,
      ), (1, 0), reason: '(arrived-after lines, baseline-depth lines)');
    });

    testWidgets('r3: missing HRV today is still waiting on data',
        (tester) async {
      final today = _ds(DateTime.now());
      final store = await seedDetail(DailyBiometrics(
        date: today, restingHrBpm: 60,
      ));

      await showDetail(tester, store, today);
      expect(find.text('The score for today is waiting on sleep and HRV.'), findsOneWidget);
      expect(find.byType(DailyScoreFace), findsNothing);
      expect(find.textContaining('Daily Score:'), findsNothing);
    });

    testWidgets('r4: stored sleep with 13 prior nights needs more history',
        (tester) async {
      final store = await seedDetail(const DailyBiometrics(
        date: target, sleepMinutes: 480, hrvRmssdMs: 40, restingHrBpm: 60,
      ), sleepNights: 13);
      await store.persistScore(target,
          dailyScore: 70, scoreHrv: 70, scoreRestingHr: 70);
      expect(computeDailyScore(await store.readAll(), target)!.sleepScore,
          isNull);

      await showDetail(tester, store, target);
      expect(find.text(sleepDepth), findsOneWidget);
    });

    testWidgets('r5: a partial sleep session with history gets the arrival reason',
        (tester) async {
      final store = await seedDetail(const DailyBiometrics(
        date: target, sleepMinutes: 120, hrvRmssdMs: 40, restingHrBpm: 60,
      ), nextDay: const DailyBiometrics(
        date: '2026-10-17', sleepMinutes: 480,
      ));
      await store.persistScore(target,
          dailyScore: 70, scoreHrv: 70, scoreRestingHr: 70);
      final days = await store.readAll();
      // Sleep Need v2's partial-night guard looks at the following
      // night. The stored sequence satisfies that guard with 28 priors.
      final replay = replaySleepNeedV2([
        for (final day in days.values)
          SleepNeedV2Night(date: day.date, tstMinutes: day.sleepMinutes!),
      ], priorMinutes: 480);
      final night = replay.nights.singleWhere((night) => night.date == target);
      expect(night.exclusionBranch, 'partialNight');

      await showDetail(tester, store, target);
      expect((
        find.textContaining('fully arrived').evaluate().length,
        find.textContaining('14 earlier nights',
            skipOffstage: false).evaluate().length,
      ), (1, 0), reason: '(partial-arrival lines, sleep-history lines)');
    });

    testWidgets('r6: a legacy one-leg record still reads as unscored',
        (tester) async {
      final store = await seedDetail(const DailyBiometrics(
        date: target, restingHrBpm: 72,
      ));
      await store.persistScore(target, dailyScore: 0, scoreRestingHr: 0);
      await store.mergeRefresh([
        const DailyBiometrics(date: target, sleepMinutes: 480, hrvRmssdMs: 40),
      ]);
      expect(computeDailyScore(await store.readAll(), target)!.hasAllComponents,
          isTrue);

      await showDetail(tester, store, target);
      expect((
        find.text('No score stored for this day.').evaluate().length,
        find.byType(DailyScoreFace).evaluate().length,
        find.textContaining(hrvDepth, skipOffstage: false).evaluate().length,
        find.textContaining(sleepDepth, skipOffstage: false).evaluate().length,
      ), (1, 0, 0, 0),
          reason: '(no-score messages, faces, HRV claims, sleep claims)');
    });

    testWidgets('r7: two-leg detail shows score, band, and absent RHR',
        (tester) async {
      final store = await seedDetail(const DailyBiometrics(
        date: target, sleepMinutes: 240, hrvRmssdMs: 40,
      ));
      await store.persistScore(target, dailyScore: 46, scoreSleep: 25,
          scoreHrv: 70);

      await showDetail(tester, store, target);
      expect(find.text('46'), findsOneWidget);
      expect(find.text('Daily Score: 46 · Low'), findsOneWidget);
      expect(find.text('No resting heart rate stored for this day.'),
          findsOneWidget);
      expect(find.textContaining('arrived after'), findsNothing);
    });
  });

  group('widgets: history + detail', () {
    // 28 baseline days at 40 ms HRV and 60 bpm resting HR. On Oct 16,
    // 40 ms and 54 bpm score (35 × 70 + 25 × 100) / 60, rounded to 83.
    Future<HealthHistoryStore> seededStore() async {
      final fake = _FakeStore();
      final store = _fakeStore(fake);
      await store.mergeRefresh([
        for (final d in _priorDates('2026-10-16', 28))
          DailyBiometrics(date: d, hrvRmssdMs: 40, restingHrBpm: 60),
        const DailyBiometrics(
            date: '2026-10-16', hrvRmssdMs: 40, restingHrBpm: 54),
      ]);
      await DailyScoreEngine(store: store).computeMissingScores();
      return store;
    }

    testWidgets('history lists scored days incl. a partial-component day',
        (tester) async {
      final store = await seededStore();
      await tester.pumpWidget(MaterialApp(
          home: DailyScoreScreen(
              store: store, snapshotCapture: _instantSnapshot)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // The concept's 14-day chart card (Juno C5 heading).
      expect(find.text('Last 14 scored days'), findsOneWidget);
      // The "How this score works" sheet includes Juno's ruled sentence.
      // The card stays short (founder, Dec 18 2026); Juno's ruled
      // explainer lives verbatim behind "Learn more".
      await tester.tap(
          find.byKey(const ValueKey('daily_score_how_it_works_more')));
      await tester.pumpAndSettle();
      expect(
        find.text(
            "Each day is compared with your own recent baseline: the most recent 28 days with data before it. Sleep counts 40%, HRV 35%, and resting heart rate 25%, counting only the parts with at least 7 baseline days. HRV is measured as RMSSD on Android and as SDNN on iPhone, two of the most-studied signals in physiology; the two are never mixed, and each day is compared only with earlier days measured the same way. A day's score can still change while its sleep, HRV, and resting heart rate are arriving. After that it stays put unless you refresh it."),
        findsOneWidget,
      );
      Navigator.of(tester.element(find.text('How this score works').last))
          .pop();
      await tester.pumpAndSettle();
      // The C3-lengthened how-it-works paragraph pushes the
      // first history row below the ListView's initial build
      // window; scroll it into view before asserting on it.
      await tester.scrollUntilVisible(find.text('Fri, Oct 16'), 200);
      await tester.pump();
      // Newest scored day first: Oct 16, 2026 was a Friday.
      expect(find.text('Fri, Oct 16'), findsOneWidget);
      expect(find.text('83'), findsWidgets);
      // Each scored day names only its two counted components.
      expect(find.text('HRV (RMSSD) · Resting heart rate'), findsWidgets);
    });

    testWidgets('day detail shows inputs vs baselines + counted parts',
        (tester) async {
      final store = await seededStore();
      await tester.pumpWidget(MaterialApp(
        home: DailyScoreDayScreen(store: store, date: '2026-10-16'),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // The concept's day chip + the resting-HR direction chip
      // (54 vs a 60 baseline is 10% below → "Below").
      expect(find.text('Daily Score: 83 · Great'), findsOneWidget);
      expect(find.text('Below'), findsOneWidget);
      expect(find.text('54 bpm · your baseline 60 bpm'), findsOneWidget);
      expect(find.text('No sleep stored for this night.'), findsOneWidget);
      expect(find.text('40.0 ms · your baseline 40 ms'), findsOneWidget);
      expect(find.text('Not counted'), findsOneWidget);
      // Trend vs the previous scored day (Oct 15 scored 70).
      expect(find.textContaining('Higher by 13'), findsOneWidget);
      // Juno C7: the disclaimer footer ends the day-detail list.
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pump();
      expect(
        find.text(
            'Tabs is not a medical device. It does not diagnose, treat, cure, or prevent any condition. AI insights are informational only. Consult a healthcare professional.'),
        findsOneWidget,
      );
    });

    testWidgets('empty store renders the building state, no numbers',
        (tester) async {
      final store = _fakeStore(_FakeStore());
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: DailyScoreScreen(
              store: store, snapshotCapture: _instantSnapshot),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Building baseline'), findsWidgets);
      expect(find.text('How this score works'), findsOneWidget);
    });
  });

  group('widgets: Home header', () {
    Future<void> showHome(WidgetTester tester, HealthHistoryStore store) async {
      final mockWeather = MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
              '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}', 200);
        }
        return http.Response(
            '{"current":{"temperature_2m":55.0,"weather_code":2,"is_day":1}}',
            200);
      });
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          weatherApi: WeatherApiClient(client: mockWeather),
          healthHistoryStore: store,
          dailyScoreSnapshotCapture: _instantSnapshot,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      // Redesign body has five staggered children — the last
      // entrance timer runs 320ms; elapse past it before test end.
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('score face appears in the corner band with today\'s '
        'persisted score (redesign: bare face, no verdict text on Home)',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final fake = _FakeStore();
      final store = _fakeStore(fake);
      final today = DateTime.now();
      final todayStr = _ds(DateTime(today.year, today.month, today.day));
      await store.mergeRefresh([
        for (final d in _priorDates(todayStr, 28))
          DailyBiometrics(date: d, hrvRmssdMs: 40, restingHrBpm: 60),
        DailyBiometrics(date: todayStr, hrvRmssdMs: 40, restingHrBpm: 54),
      ]);
      // R70 fix pass (Vera F2) — TODAY RULE: Home's own trigger is
      // cut off before today, so today's score must already be
      // PERSISTED (this test's name) by the post-capture engine run.
      // Simulate that run here (no cutoff) before pumping Home.
      await DailyScoreEngine(store: store).computeMissingScores();
      expect((await store.readAll())[todayStr]!.dailyScore, 83);
      await showHome(tester, store);
      // Redesign: the header pairing (circle + number + verdict
      // column) is gone. The corner band carries the bare face;
      // the score and verdict reach assistive tech through the
      // pairing's semantics label, and NO verdict text renders.
      expect(find.byType(DailyScoreCircle), findsNothing);
      expect(find.byType(DailyScoreFace), findsOneWidget);
      expect(find.text('Great'), findsNothing);
      expect(
        // Start-anchored: the face's own painted number merges
        // into the same semantics node after the pairing label.
        find.bySemanticsLabel(RegExp(r'^Daily Score 83, Great')),
        findsOneWidget,
      );
      semantics.dispose();
    });

    Future<HealthHistoryStore> seedHome(DailyBiometrics day) async {
      final store = _fakeStore(_FakeStore());
      await store.mergeRefresh([
        for (final date in _priorDates(day.date, 28))
          DailyBiometrics(
            date: date,
            sleepMinutes: 480,
            hrvRmssdMs: 40,
            restingHrBpm: 60,
          ),
        day,
      ]);
      return store;
    }

    final face = find.byType(DailyScoreFace);
    final faceText = find.descendant(of: face, matching: find.byType(Text));

    // Founder ruling (Dec 18, 2026): Home's Daily Score corner shows
    // no visible "Waiting on…" / "Provisional" lines; the ring's
    // semantics label carries them.
    String cornerLabel(WidgetTester tester) => tester
        .widget<Semantics>(find
            .ancestor(
                of: find.byKey(const ValueKey('home_daily_score_corner')),
                matching: find.byType(Semantics))
            .first)
        .properties
        .label!;

    testWidgets('a7: Home with only resting HR at 09:00 shows dashes and waits',
        (tester) async {
      final today = _ds(DateTime.now());
      final store =
          await seedHome(DailyBiometrics(date: today, restingHrBpm: 54));
      await DailyScoreEngine(
        store: store,
        now: () => DateTime.parse('${today}T09:00:00'),
      ).computeMissingScores(onlyDate: today, completeOnlyDate: today);

      await showHome(tester, store);
      final label = cornerLabel(tester);
      expect((
        tester.widget<Text>(faceText.hitTestable()).data,
        label.contains('Waiting on sleep and HRV'),
        label.contains('Provisional'),
      ), ('--', true, false),
          reason: '(score face, waiting in label, provisional in label)');
    });

    testWidgets('a7: Home shows a pending indication alongside a two-leg score',
        (tester) async {
      final today = _ds(DateTime.now());
      final store = await seedHome(DailyBiometrics(
        date: today,
        sleepMinutes: 240,
        hrvRmssdMs: 40,
      ));
      // Use the existing ungated engine path to isolate the scored Home state.
      await DailyScoreEngine(store: store).computeMissingScores(onlyDate: today);

      await showHome(tester, store);
      expect((
        tester.widget<Text>(faceText.hitTestable()).data,
        RegExp(r'\b(waiting|pending|updating|loading)\b',
                caseSensitive: false)
            .hasMatch(cornerLabel(tester)),
      ), ('46', true), reason: '(score face, pending indication in label)');
    });
  });
}
