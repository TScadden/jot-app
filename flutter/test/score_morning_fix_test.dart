import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/daily_score_screen.dart';
import 'package:tabs_lab/src/features/home/daily_score_vocabulary.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';

/// Daily Score morning fix (founder-directed Dec 10, 2026):
/// night-shaped HRV attribution, the provisional cutoff
/// (10:00 as shipped; moved to 08:00 by founder direction,
/// Dec 11, 2026), and Juno's named pending / provisional
/// strings. Fail-first suite for the package in
/// ~/workspace/sync-speed-audit/SCORE-FIX-PACKAGE.md.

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

HealthHistoryStore _fakeStore(_FakeStore fake) {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: fake.read, write: fake.write, delete: fake.delete);
  return store;
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

int _ms(DateTime d) => d.millisecondsSinceEpoch;

/// 28 prior days ending the day before [anchor], each carrying
/// sleep 480, HRV 50, resting HR 60 — full baselines for every
/// component of [anchor].
List<DailyBiometrics> _priors(String anchor, {int count = 28}) {
  final a = DateTime.parse(anchor);
  return [
    for (var i = count; i >= 1; i--)
      DailyBiometrics(
        date: _ds(DateTime(a.year, a.month, a.day - i)),
        sleepMinutes: 480,
        hrvRmssdMs: 50,
        restingHrBpm: 60,
      ),
  ];
}

const _today = '2026-12-10';

Future<HealthHistoryStore> _seededStore(
  _FakeStore fake, {
  required List<DailyBiometrics> todayRows,
}) async {
  final store = _fakeStore(fake);
  await store.mergeRefresh([..._priors(_today), ...todayRows]);
  return store;
}

void main() {
  group('Part 1 — HRV attribution into sleep sessions', () {
    // The night ending on 2026-12-10: 23:00 Dec 9 → 06:00 Dec 10.
    final session = SleepSessionRaw(
      date: '2026-12-10',
      startMs: _ms(DateTime(2026, 12, 9, 23, 0)),
      endMs: _ms(DateTime(2026, 12, 10, 6, 0)),
    );
    const dates = {'2026-12-09', '2026-12-10'};

    test('pre-midnight overnight sample lands on the wake date', () {
      final out = attributeDailyHrv(
        [(t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 50.0, tier: 1)],
        dates,
        sessions: [session],
      );
      expect(out, {'2026-12-10': 50.0});
    });

    test('sample at session start is inside; just before is not', () {
      final out = attributeDailyHrv(
        [
          (t: session.startMs, ms: 40.0, tier: 1),
          (t: session.startMs - 1, ms: 90.0, tier: 1),
        ],
        dates,
        sessions: [session],
      );
      expect(out['2026-12-10'], 40.0);
      expect(out['2026-12-09'], 90.0);
    });

    test('tier rule holds under attribution (highest tier average)',
        () {
      final out = attributeDailyHrv(
        [
          (t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 40.0, tier: 1),
          (t: _ms(DateTime(2026, 12, 10, 1, 0)), ms: 60.0, tier: 2),
          (t: _ms(DateTime(2026, 12, 10, 2, 0)), ms: 80.0, tier: 2),
        ],
        dates,
        sessions: [session],
      );
      expect(out, {'2026-12-10': 70.0});
    });

    test('multi-session tie-break: greatest endMs, then startMs', () {
      final a = SleepSessionRaw(
        date: '2026-12-10',
        startMs: _ms(DateTime(2026, 12, 9, 22, 0)),
        endMs: _ms(DateTime(2026, 12, 10, 6, 0)),
      );
      final b = SleepSessionRaw(
        date: '2026-12-11',
        startMs: _ms(DateTime(2026, 12, 10, 1, 0)),
        endMs: _ms(DateTime(2026, 12, 10, 9, 0)),
      );
      final c = SleepSessionRaw(
        date: '2026-12-12',
        startMs: _ms(DateTime(2026, 12, 10, 3, 0)),
        endMs: _ms(DateTime(2026, 12, 10, 9, 0)),
      );
      final t = _ms(DateTime(2026, 12, 10, 4, 0));
      // Inside all three: b and c tie on endMs, c starts later.
      expect(
        attributeDailyHrv([(t: t, ms: 50.0, tier: 1)],
            {'2026-12-10', '2026-12-11', '2026-12-12'},
            sessions: [a, b, c]),
        {'2026-12-12': 50.0},
      );
      // Inside a and b only: b has the greater endMs.
      expect(
        attributeDailyHrv([(t: t, ms: 50.0, tier: 1)],
            {'2026-12-10', '2026-12-11'},
            sessions: [a, b]),
        {'2026-12-11': 50.0},
      );
    });

    test('no-session sample keeps its calendar date; default '
        'parameter is pure calendar', () {
      final samples = [
        (t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 50.0, tier: 1),
        (t: _ms(DateTime(2026, 12, 10, 12, 0)), ms: 70.0, tier: 1),
      ];
      expect(attributeDailyHrv(samples, dates, sessions: [session]),
          {'2026-12-10': 60.0});
      expect(attributeDailyHrv(samples, dates),
          {'2026-12-09': 50.0, '2026-12-10': 70.0});
    });

    test('attributed date outside the caller date set is dropped',
        () {
      final out = attributeDailyHrv(
        [(t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 50.0, tier: 1)],
        {'2026-12-09'},
        sessions: [session],
      );
      expect(out, isEmpty);
    });

    test('SDNN mean under attribution', () {
      final out = attributeDailySdnn(
        [
          HrvSdnnSample(t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 40),
          HrvSdnnSample(t: _ms(DateTime(2026, 12, 10, 2, 0)), ms: 60),
          HrvSdnnSample(t: _ms(DateTime(2026, 12, 10, 12, 0)), ms: 80),
        ],
        dates,
        sessions: [session],
      );
      expect(out, {'2026-12-10': 60.0});
    });

    test('zero and negative samples still dropped under attribution',
        () {
      final out = attributeDailyHrv(
        [
          (t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 0.0, tier: 1),
          (t: _ms(DateTime(2026, 12, 10, 1, 0)), ms: -5.0, tier: 1),
        ],
        dates,
        sessions: [session],
      );
      expect(out, isEmpty);
    });
  });

  group('Part 2 — cutoff, provisional, finalize', () {
    // Ported (9349876d): the 08:00 provisional cutoff is gone —
    // a two-leg score lands at any hour (daily_score_min_legs
    // t7 pins the same before-08:00 scoring through its rig).
    test('no-HRV today: two-leg score at any hour, renormalized, '
        'upgrades when HRV lands', () async {
      final fake = _FakeStore();
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(date: _today, sleepMinutes: 480, restingHrBpm: 60),
      ]);

      // 07:00 — two counted legs score immediately, renormalized
      // over sleep + resting HR (HRV absent). The provisional
      // state is the two-leg row itself; the meta flag stays
      // false under the leg-count rules.
      var engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 7, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      var days = await store.readAll();
      final row = days[_today]!;
      expect(row.dailyScore, isNotNull);
      expect(row.scoreHrv, isNull);
      expect(row.scoreSleep, isNotNull);
      expect(row.scoreRestingHr, isNotNull);
      final expected = computeDailyScore(days, _today)!;
      expect(row.dailyScore, expected.dailyScore);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);
      final twoLegAt = store.scoreMetaFor(_today)!.computedAt;

      // 08:00 — a later run at the same leg count changes
      // nothing (no churn, stamp stands).
      engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 8, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      days = await store.readAll();
      expect(days[_today]!.dailyScore, row.dailyScore);
      expect(store.scoreMetaFor(_today)!.computedAt, twoLegAt);

      // HRV lands later that day → the next run upgrades the
      // row to three legs.
      await store.mergeRefresh(const [
        DailyBiometrics(date: _today, hrvRmssdMs: 50),
      ]);
      engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 15, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      days = await store.readAll();
      final fin = days[_today]!;
      expect(fin.scoreHrv, isNotNull);
      expect(fin.dailyScore, computeDailyScore(days, _today)!.dailyScore);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);
    });

    // Ported (9349876d): a two-leg score no longer updates when
    // a component VALUE changes (daily_score_min_legs t5 pins
    // the same no-churn rule through its rig); only the third
    // leg landing upgrades it.
    test('two-leg score is left alone when a component value '
        'changes; the third leg upgrades it', () async {
      final fake = _FakeStore();
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(date: _today, sleepMinutes: 480, restingHrBpm: 60),
      ]);
      final engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 11, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      final first = (await store.readAll())[_today]!;
      final firstAt = store.scoreMetaFor(_today)!.computedAt;
      expect(first.scoreLegCount, 2);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);

      // Identical recompute at a LATER clock: no rewrite (the
      // stamp stays the first run's).
      final engineSame = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 11, 30));
      await engineSame.computeMissingScores(completeOnlyDate: _today);
      expect(store.scoreMetaFor(_today)!.computedAt, firstAt);

      // Sleep value changes → the two-leg score stands anyway.
      await store.mergeRefresh(const [
        DailyBiometrics(date: _today, sleepMinutes: 240),
      ]);
      final engine2 = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 12, 0));
      await engine2.computeMissingScores(completeOnlyDate: _today);
      final second = (await store.readAll())[_today]!;
      expect(second.dailyScore, first.dailyScore);
      expect(store.scoreMetaFor(_today)!.computedAt, firstAt);

      // The third leg lands → the single upward upgrade writes.
      await store.mergeRefresh(const [
        DailyBiometrics(date: _today, hrvRmssdMs: 50),
      ]);
      final engine3 = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 13, 0));
      await engine3.computeMissingScores(completeOnlyDate: _today);
      final third = (await store.readAll())[_today]!;
      expect(third.scoreLegCount, 3);
      expect(third.scoreHrv, isNotNull);
    });

    test('no component available at any hour: no provisional '
        'from nothing', () async {
      final fake = _FakeStore();
      // Today carries data (calories) but NO score component.
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(date: _today, caloriesKcal: 2000),
      ]);
      final engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 12, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      expect((await store.readAll())[_today]!.dailyScore, isNull);
    });

    // Ported (9349876d): there is no provisional flag to clear
    // on the post-day run — the two-leg score written on the
    // day stands as the day's score, unchanged by later runs.
    test('two-leg past date keeps its score at its first '
        'post-day run', () async {
      final fake = _FakeStore();
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(date: _today, sleepMinutes: 480, restingHrBpm: 60),
      ]);
      var engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 11, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);
      final twoLegScore = (await store.readAll())[_today]!.dailyScore;
      expect(twoLegScore, isNotNull);

      // Next day's run (gated date is now Dec 11): Dec 10 keeps
      // the score it holds.
      engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 11, 8, 0));
      await engine.computeMissingScores(completeOnlyDate: '2026-12-11');
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);
      expect((await store.readAll())[_today]!.dailyScore, twoLegScore);
    });

    // Ported from the removed replaceProvisionalScore test
    // (9349876d): that method was superseded by persistScore's
    // leg-count guards with allowScoreUpgrade. The guarantees
    // below pin the same contract at the store level — an
    // incomplete-leg row may be replaced only by a strictly
    // better write, and a complete row refuses replacement.
    // (daily_score_min_legs_test t4/t6 pin the same policy
    // through the engine; these pin the store guard directly.)
    test('persistScore upgrade path replaces an incomplete-leg '
        'row only with strictly more legs', () async {
      final fake = _FakeStore();
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(date: _today, sleepMinutes: 480, restingHrBpm: 60),
      ]);
      // Legacy incomplete-leg row (one counted leg) via the
      // write-once path — the provisional row of the old API.
      expect(
          await store.persistScore(_today,
              dailyScore: 50,
              scoreSleep: 50,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 1000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion),
          isTrue);

      // A two-leg write strictly betters it: replacement lands.
      expect(
          await store.persistScore(_today,
              dailyScore: 60,
              scoreSleep: 60,
              scoreRestingHr: 60,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 2000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
              allowScoreUpgrade: true),
          isTrue);
      expect((await store.readAll())[_today]!.dailyScore, 60);

      // Same leg count is not strictly better: refused.
      expect(
          await store.persistScore(_today,
              dailyScore: 10,
              scoreSleep: 10,
              scoreRestingHr: 10,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 3000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
              allowScoreUpgrade: true),
          isFalse);
      expect((await store.readAll())[_today]!.dailyScore, 60);

      // The single upward 2-to-3 upgrade lands, exactly once.
      expect(
          await store.persistScore(_today,
              dailyScore: 80,
              scoreSleep: 80,
              scoreHrv: 80,
              scoreRestingHr: 80,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 4000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
              allowScoreUpgrade: true),
          isTrue);
      expect((await store.readAll())[_today]!.dailyScore, 80);
      expect(
          await store.persistScore(_today,
              dailyScore: 10,
              scoreSleep: 10,
              scoreHrv: 10,
              scoreRestingHr: 10,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 5000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
              allowScoreUpgrade: true),
          isFalse);
      expect((await store.readAll())[_today]!.dailyScore, 80);
    });

    test('persistScore upgrade path refuses a complete row '
        'and a sub-minimum write on an unscored day', () async {
      final fake = _FakeStore();
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(date: _today, sleepMinutes: 480, restingHrBpm: 60),
      ]);
      // Complete (three-leg) score via the write-once path.
      expect(
          await store.persistScore(_today,
              dailyScore: 70,
              scoreSleep: 70,
              scoreHrv: 70,
              scoreRestingHr: 70,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 1000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion),
          isTrue);
      expect(
          await store.persistScore(_today,
              dailyScore: 10,
              scoreSleep: 10,
              scoreHrv: 10,
              scoreRestingHr: 10,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 2000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
              allowScoreUpgrade: true),
          isFalse);
      expect((await store.readAll())[_today]!.dailyScore, 70);

      // Unscored day: an upgrade write carrying fewer than the
      // two-leg minimum writes nothing — there is no score it
      // may replace or create below the floor.
      final fake2 = _FakeStore();
      final store2 = await _seededStore(fake2, todayRows: const [
        DailyBiometrics(date: _today, sleepMinutes: 480),
      ]);
      expect(
          await store2.persistScore(_today,
              dailyScore: 10,
              scoreSleep: 10,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: 2000,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
              allowScoreUpgrade: true),
          isFalse);
      expect((await store2.readAll())[_today]!.dailyScore, isNull);
    });

    test('a FINAL score is never rewritten by the engine paths',
        () async {
      final fake = _FakeStore();
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(
            date: _today,
            sleepMinutes: 480,
            restingHrBpm: 60,
            hrvRmssdMs: 50),
      ]);
      var engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 9, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      final scored = (await store.readAll())[_today]!;
      expect(scored.dailyScore, isNotNull);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);

      await store.mergeRefresh(const [
        DailyBiometrics(date: _today, sleepMinutes: 120),
      ]);
      engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 12, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      expect((await store.readAll())[_today]!.dailyScore, scored.dailyScore);
      expect((await store.readAll())[_today]!.scoreSleep, scored.scoreSleep);
    });

    // Ported (9349876d): a past day with ONE counted leg no
    // longer scores renormalized over that leg — it stays
    // unscored until a second leg counts, then scores and
    // stays write-once at that leg count.
    test('past-day one-leg partial stays unscored; a second '
        'leg scores it and it stays write-once', () async {
      const past = '2026-12-05';
      final fake = _FakeStore();
      final store = _fakeStore(fake);
      // The 28 priors of today, with Dec 5 itself replaced by a
      // sleep-only row (its baselines come from Nov 12 – Dec 4).
      await store.mergeRefresh([
        for (final r in _priors(_today))
          if (r.date != past) r,
        const DailyBiometrics(date: past, sleepMinutes: 480),
        const DailyBiometrics(date: _today, sleepMinutes: 480),
      ]);
      final engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 10, 9, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      var days = await store.readAll();
      expect(days[past]!.dailyScore, isNull);
      expect(store.scoreMetaFor(past), isNull);

      // The second leg lands: the day scores, renormalized over
      // sleep + HRV (resting HR absent).
      await store.mergeRefresh(const [
        DailyBiometrics(date: past, hrvRmssdMs: 90),
      ]);
      await engine.computeMissingScores(completeOnlyDate: _today);
      days = await store.readAll();
      expect(days[past]!.dailyScore, isNotNull);
      expect(days[past]!.scoreRestingHr, isNull);
      expect(store.scoreMetaFor(past)!.provisional, isFalse);
      final pastScore = days[past]!.dailyScore;

      // A changed HRV value at the same leg count never
      // rewrites it.
      await store.mergeRefresh(const [
        DailyBiometrics(date: past, hrvRmssdMs: 40),
      ]);
      await engine.computeMissingScores(completeOnlyDate: _today);
      days = await store.readAll();
      expect(days[past]!.dailyScore, pastScore);
    });

    // Ported (9349876d): two-leg scores are real scores and
    // ARE queued for sync; the 2-to-3 upgrade queues as its
    // own record when it lands.
    test('two-leg scores are queued for sync; the upgrade is '
        'queued as its own record', () async {
      final fake = _FakeStore();
      final store = await _seededStore(fake, todayRows: const [
        DailyBiometrics(date: _today, sleepMinutes: 480, restingHrBpm: 60),
      ]);
      final syncStorage = <String, String>{};
      final posted = <DailyScoreSyncRecord>[];
      final sync = DailyScoreSync.withDeps(
        store: store,
        poster: (records) async {
          posted.addAll(records);
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => 'founder@example.com',
        read: (k) async => syncStorage[k],
        write: (k, v) async => syncStorage[k] = v,
        delete: (k) async => syncStorage.remove(k),
      );
      var engine = DailyScoreEngine(
          store: store,
          scoreSync: sync,
          now: () => DateTime(2026, 12, 10, 11, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);
      await sync.flush();
      final twoLeg = posted.where((r) => r.date == _today).toList();
      expect(twoLeg, hasLength(1),
          reason: 'a two-leg score is a real score and syncs');
      expect(twoLeg.single.score,
          (await store.readAll())[_today]!.dailyScore);

      await store.mergeRefresh(const [
        DailyBiometrics(date: _today, hrvRmssdMs: 50),
      ]);
      engine = DailyScoreEngine(
          store: store,
          scoreSync: sync,
          now: () => DateTime(2026, 12, 10, 15, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);
      await sync.flush();
      final all = posted.where((r) => r.date == _today).toList();
      expect(all, hasLength(2));
      expect(all.last.score,
          (await store.readAll())[_today]!.dailyScore);
    });

    test('meta JSON: provisional written only when true; legacy '
        'rows read as final', () {
      const meta = DailyScoreMeta(
          source: 'auto',
          computedAt: 5,
          algorithmVersion: 3,
          provisional: true);
      expect(meta.toJson()['provisional'], isTrue);
      expect(DailyScoreMeta.fromJson(meta.toJson())!.provisional, isTrue);
      const legacy = DailyScoreMeta(
          source: 'auto', computedAt: 5, algorithmVersion: 3);
      expect(legacy.toJson().containsKey('provisional'), isFalse);
      expect(
          DailyScoreMeta.fromJson(const {
            'source': 'auto',
            'computedAt': 5,
            'algorithmVersion': 3,
          })!.provisional,
          isFalse);
    });
  });

  group('Part 1/2 — baselines over re-attributed rows + clear', () {
    test('baseline median is the same for the same value '
        'multiset on wake dates vs calendar dates', () {
      // Two stores identical except one HRV value sits on
      // Dec 9 (calendar) in one and Dec 10 (wake) in the other;
      // the baseline pool for Dec 11 is the same multiset.
      Map<String, DailyBiometrics> build(String hrvDate) => {
            for (final r in _priors('2026-12-11')) r.date: r,
            '2026-12-09': DailyBiometrics(
                date: '2026-12-09',
                sleepMinutes: 480,
                restingHrBpm: 60,
                hrvRmssdMs: hrvDate == '2026-12-09' ? 62 : 50),
            '2026-12-10': DailyBiometrics(
                date: '2026-12-10',
                sleepMinutes: 480,
                restingHrBpm: 60,
                hrvRmssdMs: hrvDate == '2026-12-10' ? 62 : 50),
            '2026-12-11': const DailyBiometrics(
                date: '2026-12-11',
                sleepMinutes: 480,
                restingHrBpm: 60,
                hrvRmssdMs: 50),
          };
      final a = computeDailyScore(build('2026-12-09'), '2026-12-11')!;
      final b = computeDailyScore(build('2026-12-10'), '2026-12-11')!;
      expect(b.hrvBaselineMs, a.hrvBaselineMs);
      expect(b.hrvScore, a.hrvScore);
    });

    test('scoped clear nulls exactly the named series field', () async {
      final fake = _FakeStore();
      final store = _fakeStore(fake);
      await store.mergeRefresh(const [
        DailyBiometrics(
            date: '2026-12-09', hrvRmssdMs: 55, hrvSdnnMs: 33, sleepMinutes: 400),
        DailyBiometrics(date: '2026-12-08', hrvRmssdMs: 44),
      ]);
      final stamp = store.ownerStamp;
      expect(
          await store.clearHrvFieldsForDates({'2026-12-09'},
              sdnn: false, stamp: stamp),
          1);
      var days = await store.readAll();
      expect(days['2026-12-09']!.hrvRmssdMs, isNull);
      expect(days['2026-12-09']!.hrvSdnnMs, 33);
      expect(days['2026-12-09']!.sleepMinutes, 400);
      expect(days['2026-12-08']!.hrvRmssdMs, 44);
      // A stale stamp clears nothing.
      expect(
          await store.clearHrvFieldsForDates({'2026-12-08'},
              sdnn: false,
              stamp: (email: 'other@example.com', generation: 999)),
          0);
      expect((await store.readAll())['2026-12-08']!.hrvRmssdMs, 44);
      days = await store.readAll();
      expect(days['2026-12-09']!.hrvRmssdMs, isNull);
    });
  });

  group('Part 3 — vocabulary (Juno byte-exact)', () {
    const s = DailyScoreComponent.sleep;
    const h = DailyScoreComponent.hrv;
    const r = DailyScoreComponent.restingHr;

    test('Home pending lines, all seven expansions', () {
      expect(homeWaitingOnLine(const [s]), 'Waiting on sleep');
      expect(homeWaitingOnLine(const [h]), 'Waiting on HRV');
      expect(homeWaitingOnLine(const [r]),
          'Waiting on resting heart rate');
      expect(homeWaitingOnLine(const [s, h]), 'Waiting on sleep and HRV');
      expect(homeWaitingOnLine(const [s, r]),
          'Waiting on sleep and resting heart rate');
      expect(homeWaitingOnLine(const [h, r]),
          'Waiting on HRV and resting heart rate');
      expect(homeWaitingOnLine(const [s, h, r]),
          'Waiting on sleep, HRV and resting heart rate');
    });

    test('score screen pending lines, all seven expansions', () {
      expect(scoreScreenWaitingOnLine(const [s]),
          'The score for today is waiting on sleep.');
      expect(scoreScreenWaitingOnLine(const [h]),
          'The score for today is waiting on HRV.');
      expect(scoreScreenWaitingOnLine(const [r]),
          'The score for today is waiting on resting heart rate.');
      expect(scoreScreenWaitingOnLine(const [s, h]),
          'The score for today is waiting on sleep and HRV.');
      expect(scoreScreenWaitingOnLine(const [s, r]),
          'The score for today is waiting on sleep and resting heart rate.');
      expect(scoreScreenWaitingOnLine(const [h, r]),
          'The score for today is waiting on HRV and resting heart rate.');
      expect(scoreScreenWaitingOnLine(const [s, h, r]),
          'The score for today is waiting on sleep, HRV and resting heart rate.');
    });

    test('provisional strings', () {
      expect(provisionalMarker, 'Provisional');
      expect(provisionalChangeLine, 'This score can still change.');
    });

    test('missingScoreComponents derives from component scores',
        () {
      final days = <String, DailyBiometrics>{
        for (final r in _priors(_today)) r.date: r,
        _today: const DailyBiometrics(
            date: _today, sleepMinutes: 480, restingHrBpm: 60),
      };
      expect(missingScoreComponents(days, _today),
          [DailyScoreComponent.hrv]);
      final none = <String, DailyBiometrics>{
        for (final r in _priors(_today)) r.date: r,
      };
      expect(
          missingScoreComponents(none, _today),
          [
            DailyScoreComponent.sleep,
            DailyScoreComponent.hrv,
            DailyScoreComponent.restingHr,
          ]);
    });
  });

  group('Part 3 — widgets (Home + score screen)', () {
    String todayStr() => _ds(DateTime.now());

    Future<HealthHistoryStore> seedToday(
      _FakeStore fake, {
      required bool provisional,
    }) async {
      final today = todayStr();
      final store = _fakeStore(fake);
      await store.mergeRefresh([
        ..._priors(today),
        DailyBiometrics(date: today, sleepMinutes: 420),
      ]);
      if (provisional) {
        // Ported (9349876d): the provisional state is a TWO-leg
        // score (the third component still missing), derived
        // from the row's leg count — give today a resting HR so
        // the engine writes one.
        await store.mergeRefresh([
          DailyBiometrics(date: today, restingHrBpm: 60),
        ]);
        final now = DateTime.now();
        final engine = DailyScoreEngine(
            store: store,
            now: () => DateTime(now.year, now.month, now.day, 11, 0));
        await engine.computeMissingScores(completeOnlyDate: today);
        final row = (await store.readAll())[today]!;
        assert(row.dailyScore != null &&
            row.scoreLegCount == dailyScoreMinimumLegs);
      }
      return store;
    }

    Future<void> pumpHome(WidgetTester tester, HealthHistoryStore store) async {
      final mockWeather = MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
              '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
              200);
        }
        return http.Response(
            '{"current":{"temperature_2m":55.0,"weather_code":2,"is_day":1}}',
            200);
      });
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          weatherApi: WeatherApiClient(client: mockWeather),
          healthHistoryStore: store,
          dailyScoreSnapshotCapture: ({bool force = false}) async => true,
        ),
      ));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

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

    Future<void> openScoreFromCorner(WidgetTester tester) async {
      await tester
          .tap(find.byKey(const ValueKey('home_daily_score_corner')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('Home pending label names the missing components',
        (tester) async {
      final store = await seedToday(_FakeStore(), provisional: false);
      await pumpHome(tester, store);
      final label = cornerLabel(tester);
      expect(label, contains('Waiting on HRV and resting heart rate'));
      expect(label, isNot(contains('Provisional')));
      // The mockup keeps the corner clean: no visible lines.
      expect(find.text('Waiting on HRV and resting heart rate'),
          findsNothing);
      // Tapping the ring opens the Daily Score screen, whose today
      // card shows the waiting line.
      await openScoreFromCorner(tester);
      final card = find.byKey(const ValueKey('daily_score_today_status'));
      expect(card, findsOneWidget);
      expect(
          find.descendant(
              of: card,
              matching: find.text('The score for today is waiting on HRV '
                  'and resting heart rate.')),
          findsOneWidget);
      expect(
          find.descendant(
              of: card, matching: find.textContaining('Provisional')),
          findsNothing);
    });

    testWidgets('Home provisional state is in the score label',
        (tester) async {
      final store = await seedToday(_FakeStore(), provisional: true);
      final score = (await store.readAll())[todayStr()]!.dailyScore!;
      await pumpHome(tester, store);
      expect(find.text('$score'), findsOneWidget);
      final label = cornerLabel(tester);
      expect(label, contains('Daily Score $score'));
      expect(label, contains('Provisional'));
      // Ported (9349876d): the two-leg state also names the one
      // missing component.
      expect(label, contains('Waiting on HRV'));
      expect(find.text('Provisional'), findsNothing);
      // The Daily Score screen shows both on today's row: the
      // Provisional chip and the waiting line.
      await openScoreFromCorner(tester);
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('daily_score_today_provisional_chip')),
          200,
          scrollable: find.byType(Scrollable).last);
      expect(
          find.byKey(const ValueKey('daily_score_today_provisional_chip')),
          findsOneWidget);
      final waiting =
          find.byKey(const ValueKey('daily_score_today_waiting_line'));
      expect(waiting, findsOneWidget);
      expect(tester.widget<Text>(waiting).data, 'Waiting on HRV');
      expect(find.byKey(const ValueKey('daily_score_today_status')),
          findsNothing);
    });

    testWidgets('score screen pending line is Juno byte-exact',
        (tester) async {
      final store = await seedToday(_FakeStore(), provisional: false);
      await tester.pumpWidget(MaterialApp(
        home: DailyScoreDayScreen(store: store, date: todayStr()),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
          find.text('The score for today is waiting on HRV and '
              'resting heart rate.'),
          findsOneWidget);
    });

    Future<HealthHistoryStore> seedCompleteUnscored(
        _FakeStore fake) async {
      final today = todayStr();
      final store = _fakeStore(fake);
      // Today holds ALL THREE components (with full priors) but
      // NO stored score and no engine run: the complete-but-
      // unscored state (F1). missingScoreComponents must be
      // empty while a computation exists.
      await store.mergeRefresh([
        ..._priors(today),
        DailyBiometrics(
            date: today,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
            restingHrBpm: 60),
      ]);
      final days = await store.readAll();
      assert(days[today]!.dailyScore == null);
      assert(computeDailyScore(days, today) != null);
      assert(missingScoreComponents(days, today).isEmpty);
      return store;
    }

    testWidgets('F1 score screen: complete-but-unscored today '
        'shows the not-calculated-yet text, never a Juno line '
        'composed from an empty missing list', (tester) async {
      final store = await seedCompleteUnscored(_FakeStore());
      await tester.pumpWidget(MaterialApp(
        home: DailyScoreDayScreen(store: store, date: todayStr()),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Ported (6bb51135, STRING-B): with all three legs counted
      // but no score persisted yet, the screen states exactly
      // that, byte-exact — never a waiting-on line composed
      // from the empty missing list.
      expect(
          find.text("Today's score has not been calculated yet."),
          findsOneWidget);
      expect(find.text('The score for today is waiting on .'),
          findsNothing);
      expect(find.textContaining('waiting on .'), findsNothing);
    });

    testWidgets('F1 Home: complete-but-unscored today shows no '
        'visible waiting line and its semantics label is the '
        'pre-fix generic label, agreeing with the visible state',
        (tester) async {
      final store = await seedCompleteUnscored(_FakeStore());
      await pumpHome(tester, store);
      final semantics = tester.ensureSemantics();
      await tester.pump(const Duration(milliseconds: 100));
      // Visible: no Juno waiting line (and no other waiting text)
      // under the face.
      expect(find.textContaining('Waiting on'), findsNothing);
      expect(find.text('Provisional'), findsNothing);
      // Semantics: the pre-fix, non-composed pending label (the
      // same label DailyScoreCircle's pending state carries) —
      // never a Juno line composed from the empty list.
      // (Prefix-anchored like daily_score_refresh_test: the
      // semantics node merges the face's "--" into its label.)
      expect(
          find.bySemanticsLabel(
              RegExp(r"^Daily Score, waiting for today's health data")),
          findsOneWidget);
      expect(
          find.bySemanticsLabel(
              RegExp(r'^Daily Score, Waiting on')),
          findsNothing);
      semantics.dispose();
    });

    testWidgets('score screen provisional detail carries the '
        'marker and the change line', (tester) async {
      final store = await seedToday(_FakeStore(), provisional: true);
      await tester.pumpWidget(MaterialApp(
        home: DailyScoreDayScreen(store: store, date: todayStr()),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Provisional'), findsWidgets);
      expect(find.text('This score can still change.'), findsOneWidget);
    });
  });
}
