import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

import 'test_helpers.dart';

const _target = '2026-10-16';
const _sleepAndHrv = DailyBiometrics(
  date: _target,
  sleepMinutes: 240,
  hrvRmssdMs: 40,
);
const _thirdLeg = DailyBiometrics(date: _target, restingHrBpm: 54);

String _priorDate(int days) =>
    historyDateStr(calendarDaysBefore(DateTime.parse(_target), days));

List<DailyBiometrics> _history() => [
      for (var days = 28; days >= 1; days--)
        DailyBiometrics(
          date: _priorDate(days),
          sleepMinutes: 480,
          hrvRmssdMs: 40,
          restingHrBpm: 60,
        ),
    ];

class _ScoreRig {
  final disk = <String, String>{};
  final store = HealthHistoryStore.testInstance();

  _ScoreRig() {
    store.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
  }

  Future<void> seed(DailyBiometrics target) =>
      store.mergeRefresh([..._history(), target]);

  Future<DailyBiometrics> row() async => (await store.readAll())[_target]!;

  Future<int> run({DateTime? today}) => DailyScoreEngine(
        store: store,
        now: () => today ?? DateTime(2026, 10, 17, 12),
      ).computeMissingScores(
        onlyDate: _target,
        completeOnlyDate: today == null ? null : _target,
      );

  String get blob => disk[HealthHistoryStore.storageKey]!;
}

(int?, int?, int?, int?) _storedScores(DailyBiometrics row) =>
    (row.dailyScore, row.scoreSleep, row.scoreHrv, row.scoreRestingHr);

(int, int?, int?, int?) _computedScores(DailyScoreComputation score) =>
    (score.dailyScore, score.sleepScoreRounded, score.hrvScoreRounded,
      score.restingHrScoreRounded);

Future<DailyScoreComputation> _live(_ScoreRig rig) async =>
    computeDailyScore(await rig.store.readAll(), _target)!;

void main() {
  group('minimum legs', () {
    const singleLegs = {
      'resting HR': _thirdLeg,
      'sleep': DailyBiometrics(date: _target, sleepMinutes: 240),
      'HRV': DailyBiometrics(date: _target, hrvRmssdMs: 40),
    };

    for (final entry in singleLegs.entries) {
      test('t1: past day with only ${entry.key} stays unscored', () async {
        final rig = _ScoreRig();
        await rig.seed(entry.value);
        await rig.run();

        expect(_storedScores(await rig.row()), (null, null, null, null));
      });
    }

    test('t2: one resting HR leg at the zero anchor stores no score',
        () async {
      final rig = _ScoreRig();
      await rig.seed(const DailyBiometrics(date: _target, restingHrBpm: 72));
      expect(scoreRestingHrComponent(72, 60), 0);
      await rig.run();

      expect(_storedScores(await rig.row()), (null, null, null, null));
      expect(rig.store.scoreMetaFor(_target), isNull);
      expect(rig.blob, isNot(contains('"dailyScore":0')));
      expect(rig.blob, isNot(contains('"scoreRestingHr":0')));
    });

    test('t3: two legs use the rounded 40:35 renormalized mean', () async {
      final rig = _ScoreRig();
      await rig.seed(_sleepAndHrv);
      final live = await _live(rig);
      final expected = ((40 * live.sleepScore! + 35 * live.hrvScore!) / 75)
          .round();

      await rig.run();
      expect(_storedScores(await rig.row()),
          (expected, live.sleepScoreRounded, live.hrvScoreRounded, null));
    });

    test('t4: a third leg upgrades a two-leg score exactly once', () async {
      final rig = _ScoreRig();
      await rig.seed(_sleepAndHrv);
      await rig.run();
      expect(_storedScores(await rig.row()), (46, 25, 70, null));

      await rig.store.mergeRefresh([_thirdLeg]);
      final complete = await _live(rig);
      expect(complete.hasAllComponents, isTrue);
      await rig.run();
      expect(_storedScores(await rig.row()), _computedScores(complete));

      final afterUpgrade = rig.blob;
      expect(await rig.run(), 0);
      expect(rig.blob, afterUpgrade);
    });

    test('t5: changed values do not churn a two-leg score', () async {
      final rig = _ScoreRig();
      await rig.seed(_sleepAndHrv);
      await rig.run();
      expect(_storedScores(await rig.row()), (46, 25, 70, null));

      await rig.store.mergeRefresh([
        const DailyBiometrics(date: _target, hrvRmssdMs: 50),
      ]);
      final afterCapture = rig.blob;
      expect((await _live(rig)).dailyScore, isNot(46));
      expect(await rig.run(), 0);
      expect(rig.blob, afterCapture);
    });

    test('t6: a complete score is write-once as values change', () async {
      final rig = _ScoreRig();
      await rig.seed(_sleepAndHrv.copyWith(restingHrBpm: 54));
      await rig.run();
      final initial = _storedScores(await rig.row());
      expect(initial, _computedScores(await _live(rig)));
      expect(initial, (60, 25, 70, 100));

      await rig.store.mergeRefresh([
        const DailyBiometrics(date: _target, sleepMinutes: 480,
            hrvRmssdMs: 50, restingHrBpm: 60),
      ]);
      final afterCapture = rig.blob;
      expect((await _live(rig)).dailyScore, isNot(initial.$1));
      expect(await rig.run(), 0);
      expect(rig.blob, afterCapture);
    });

    for (final hour in [7, 9]) {
      test('t7: today with one leg stays unscored at $hour:00', () async {
        final rig = _ScoreRig();
        await rig.seed(_thirdLeg);
        await rig.run(today: DateTime(2026, 10, 16, hour));

        expect(_storedScores(await rig.row()), (null, null, null, null));
      });
    }

    test('t7: today at two legs scores before 08:00 and later upgrades',
        () async {
      final rig = _ScoreRig();
      final today = DateTime(2026, 10, 16, 7);
      await rig.seed(const DailyBiometrics(date: _target, sleepMinutes: 240));
      await rig.run(today: today);
      expect(_storedScores(await rig.row()), (null, null, null, null));

      await rig.store.mergeRefresh([_sleepAndHrv]);
      await rig.run(today: today);
      expect(_storedScores(await rig.row()), (46, 25, 70, null));

      await rig.store.mergeRefresh([_thirdLeg]);
      await rig.run();
      expect(_storedScores(await rig.row()),
          _computedScores(await _live(rig)));
      expect((await rig.row()).scoreRestingHr, 100);
      final finalBlob = rig.blob;
      expect(await rig.run(), 0);
      expect(rig.blob, finalBlob);
    });

    test('t8: a legacy one-leg score waits for a real two-leg result',
        () async {
      final rig = _ScoreRig();
      await rig.seed(_thirdLeg);
      expect(await rig.store.persistScore(_target,
          dailyScore: 100, scoreRestingHr: 100), isTrue);
      final legacy = rig.blob;

      expect(await rig.run(), 0);
      expect(rig.blob, legacy); // The detail read-side is exercised by r6.

      await rig.store.mergeRefresh([
        const DailyBiometrics(date: _target, hrvRmssdMs: 40),
      ]);
      await rig.run();
      expect(_storedScores(await rig.row()), (83, null, 70, 100));
    });
  });

  group('zero biometrics', () {
    const zeros = {
      'sleep': DailyBiometrics(date: _target, sleepMinutes: 0),
      'RMSSD': DailyBiometrics(date: _target, hrvRmssdMs: 0),
      'resting HR': DailyBiometrics(date: _target, restingHrBpm: 0),
    };

    for (final entry in zeros.entries) {
      test('t11: raw zero ${entry.key} never counts as a leg', () {
        // Direct row construction bypasses merge/fromJson sanitization.
        final days = {for (final row in _history()) row.date: row,
          _target: entry.value};
        final onlyZero = computeDailyScore(days, _target);
        expect([
          onlyZero?.sleepScore, onlyZero?.hrvScore, onlyZero?.restingHrScore,
        ], everyElement(isNull));
        expect(onlyZero, isNull);

        final raw = entry.value;
        days[_target] = raw.copyWith(
          sleepMinutes: raw.sleepMinutes ?? 240,
          hrvRmssdMs: raw.hrvRmssdMs ?? 40,
          restingHrBpm: raw.restingHrBpm ?? 60,
        );
        final live = computeDailyScore(days, _target)!;
        expect([
          live.sleepScore, live.hrvScore, live.restingHrScore,
        ].whereType<double>(), hasLength(2));
      });

      test('t11: stored zero ${entry.key} alone never persists a score',
          () async {
        final rig = _ScoreRig();
        await rig.seed(entry.value.copyWith(caloriesKcal: 2000));
        await rig.run();
        expect(_storedScores(await rig.row()), (null, null, null, null));

        final payload = jsonDecode(rig.blob) as Map<String, dynamic>;
        expect(payload['scoreMeta']?[_target], isNull);
      });
    }

    test('t11: raw zeros cannot skew the baseline medians', () {
      final history = _history();
      final days = {
        for (final row in history.take(7)) row.date: row,
        for (final row in history.skip(7).take(5))
          row.date: row.copyWith(sleepMinutes: 420, hrvRmssdMs: 50,
              restingHrBpm: 72),
        _target: _sleepAndHrv.copyWith(restingHrBpm: 60),
      };
      final clean = computeDailyScore(days, _target)!;
      expect(clean.hrvBaselineMs, 40);
      expect(clean.restingHrBaselineBpm, 60);

      for (final row in history.skip(12)) {
        days[row.date] = row.copyWith(
            sleepMinutes: 0, hrvRmssdMs: 0, restingHrBpm: 0);
      }
      final withZeros = computeDailyScore(days, _target)!;
      expect((withZeros.hrvBaselineMs, withZeros.restingHrBaselineBpm),
          (40, 60));
    });

    test('t11: zero nights cannot affect the sleep baseline or need', () {
      final history = _history();
      final days = {
        for (final row in history.take(14)) row.date: row,
        _target: _sleepAndHrv,
      };
      final clean = computeDailyScore(days, _target)!;
      expect(clean.sleepBaselineMinutes, isNotNull);

      for (final row in history.skip(14)) {
        days[row.date] = DailyBiometrics(date: row.date, sleepMinutes: 0);
      }
      final withZeros = computeDailyScore(days, _target)!;
      expect((withZeros.sleepBaselineMinutes, withZeros.sleepNeedMinutes),
          (clean.sleepBaselineMinutes, clean.sleepNeedMinutes));
    });

    test('t11: raw zero baseline values cannot supply a seventh day', () {
      final history = _history();
      final days = {
        for (final row in history.take(6)) row.date: row,
        _target: _sleepAndHrv.copyWith(restingHrBpm: 60),
      };
      final seventh = history[6];
      days[seventh.date] = seventh.copyWith(hrvRmssdMs: 0, restingHrBpm: 0);
      final live = computeDailyScore(days, _target);
      expect((live?.hrvScore, live?.restingHrScore), (null, null));
    });
  });
}
