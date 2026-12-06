import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

/// Sleep Need v2 — ACCEPTANCE S1 (snapshot contract): a v3 Daily
/// Score record carries sleep_need_minutes = that night's
/// TonightNeed, sleep_baseline_minutes = the baseline in force,
/// and the half-range, under algorithm_version 3; v2-era rows
/// (version 2, no snapshot keys) stay version 2 and parse with
/// null snapshot fields — never a backfilled baseline.

String _key(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

void main() {
  test('S1: v3 computation + record carry the snapshot fields', () {
    // 30 flat nights at 480: baseline pins at the 480 prior,
    // ledgers stay at zero, so the last night's TonightNeed is
    // exactly its baseline.
    final start = DateTime(2026, 1, 5);
    final days = <String, DailyBiometrics>{
      for (var i = 0; i < 30; i++)
        _key(start.add(Duration(days: i))): DailyBiometrics(
          date: _key(start.add(Duration(days: i))),
          sleepMinutes: 480,
          hrvRmssdMs: 60,
          restingHrBpm: 60,
        ),
    };
    final lastDate = _key(start.add(const Duration(days: 29)));
    final c = computeDailyScore(days, lastDate)!;
    expect(c.sleepScore, isNotNull);
    expect(c.sleepNeedMinutes, 480,
        reason: 'sleep_need_minutes keeps meaning TonightNeed');
    expect(c.sleepBaselineMinutes, 480);
    expect(c.sleepNeedHalfRangeMinutes, 60,
        reason: 'Tier 3 only on this history = provisional ±60');

    final record = buildDailyScoreRecord(
      c,
      source: dailyScoreSourceAuto,
      computedAt: 1793500000000,
    );
    expect(record.algorithmVersion, 3);
    expect(record.sleepNeedMinutes, 480);
    expect(record.sleepBaselineMinutes, 480);
    expect(record.sleepNeedHalfRangeMinutes, 60);
    final json = record.toJson();
    // Contract style: keys always present.
    expect(json.containsKey('sleepBaselineMinutes'), isTrue);
    expect(json.containsKey('sleepNeedHalfRangeMinutes'), isTrue);
    // Round-trip equality.
    expect(DailyScoreSyncRecord.fromJson(json), record);
  });

  test('S1: a v2-era record stays version 2 with null snapshot '
      'fields', () {
    final legacy = DailyScoreSyncRecord.fromJson({
      'date': '2026-11-20',
      'score': 74,
      'sleepScore': 80,
      'hrvScore': 65,
      'restingHrScore': 77,
      'asleepMinutes': 432,
      'sleepNeedMinutes': 625,
      'hrvMs': 42.5,
      'hrvBaselineMs': 45.25,
      'hrvSeries': 'rmssd',
      'restingHrBpm': 58,
      'restingHrBaselineBpm': 57.5,
      'source': 'auto',
      'algorithmVersion': 2,
      'computedAt': 1793500000000,
    })!;
    expect(legacy.algorithmVersion, 2);
    expect(legacy.sleepNeedMinutes, 625,
        reason: 'the v2-era figure keeps its stored meaning');
    expect(legacy.sleepBaselineMinutes, isNull);
    expect(legacy.sleepNeedHalfRangeMinutes, isNull);
    // Re-serializing a legacy record emits explicit nulls.
    final json = legacy.toJson();
    expect(json['sleepBaselineMinutes'], isNull);
    expect(json['sleepNeedHalfRangeMinutes'], isNull);
  });

  test('S1: the sleep component now needs 14 prior nights '
      '(v2 availability rule)', () {
    final start = DateTime(2026, 1, 5);
    Map<String, DailyBiometrics> daysFor(int n) => {
          for (var i = 0; i < n; i++)
            _key(start.add(Duration(days: i))): DailyBiometrics(
              date: _key(start.add(Duration(days: i))),
              sleepMinutes: 480,
            ),
        };
    // 10 prior nights: R70 would have scored this night; v2
    // honestly has no estimate yet.
    final ten = computeDailyScore(
        daysFor(11), _key(start.add(const Duration(days: 10))));
    expect(ten?.sleepScore, isNull);
    expect(ten?.sleepNeedMinutes, isNull);
    // 14 prior nights: the component is available.
    final fourteen = computeDailyScore(
        daysFor(15), _key(start.add(const Duration(days: 14))));
    expect(fourteen?.sleepScore, isNotNull);
    expect(fourteen?.sleepNeedMinutes, 480);
  });
}
