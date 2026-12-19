import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// Daily Score provisional starvation (founder report Dec 11,
/// 2026; diagnosis ~/workspace/sync-speed-audit/
/// FOUNDER-SCORE-PROVISIONAL-STARVED.md): on VC 100267 the
/// founder's today sat at "--" at 12:27 PM, past the 10:00
/// provisional cutoff, because the ONLY run that can create a
/// provisional — the post-capture engine run — is skipped
/// entirely whenever ANY capture leg is partial (B-02), and on
/// a real device some leg (the spike walk, the HR samples read)
/// is partial on effectively every capture.
///
/// Founder ruling (Dec 11, 2026): score whatever we have at
/// 8 AM, and if the rest lands later it rescores. SUPERSEDED by
/// the founder's Dec 13, 2026 two-leg ruling (SPEC.md): a score
/// exists once 2 of 3 legs count, at any hour, and updates once
/// when the third lands. The starvation fix (partial captures
/// still evaluate today) stands. This suite pins:
///  (b) a PARTIAL capture still evaluates TODAY from the legs
///      the merged store holds — B-02's skip no longer starves
///      it;
///  (c) there is no 08:00 cutoff: a partial capture before 8 AM
///      scores today too;
///  (d) a late HRV landing completes a standing 2-leg score on
///      a partial capture (2 -> 3);
///  (e) a same-count change leaves a 2-leg score fixed;
///  (f) B-02 itself is preserved: a partial capture scores NO
///      past day; the next clean capture scores it as before.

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

const _today = '2026-12-11';

/// 28 prior days ending Dec 10, each sleep 480 / HRV 50 /
/// resting 60 — full baselines for Dec 11.
List<DailyBiometrics> _priors() {
  final a = DateTime.parse(_today);
  return [
    for (var i = 28; i >= 1; i--)
      DailyBiometrics(
        date: _ds(DateTime(a.year, a.month, a.day - i)),
        sleepMinutes: 480,
        hrvRmssdMs: 50,
        restingHrBpm: 60,
      ),
  ];
}

/// The night ending Dec 11: 23:00 Dec 10 → 06:30 Dec 11
/// (450 minutes).
final _session = SleepSessionRaw(
  date: _today,
  startMs: _ms(DateTime(2026, 12, 10, 23, 0)),
  endMs: _ms(DateTime(2026, 12, 11, 6, 30)),
);

/// A shorter night ending Dec 11 (23:00 → 02:30, 210 minutes):
/// the changed-component staging for the update test.
final _shortSession = SleepSessionRaw(
  date: _today,
  startMs: _ms(DateTime(2026, 12, 10, 23, 0)),
  endMs: _ms(DateTime(2026, 12, 11, 2, 30)),
);

class _StarvedHc extends HealthConnectService {
  bool hrvPartial = false;
  SleepSessionRaw session = _session;

  /// HRV samples the read returns. Default: none — Dec 11 HRV
  /// is ABSENT (the founder's morning), which is not the same
  /// as a partial read.
  List<({int t, double ms, int tier})> hrvSamples = const [];

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async => const [(date: _today, bpm: 60)];

  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) async => HcReadOutcome(
            value: summarizeSleepSessions([session]),
            sleepSessions: [session],
          );

  @override
  Future<HcReadOutcome<List<({int t, double ms, int tier})>>>
      readHrvSamplesWithOutcome(int days) async => HcReadOutcome(
            value: hrvSamples,
            partialCode: hrvPartial ? 'HRV_SAMPLES_PARTIAL' : null,
          );

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
      int days) async => const [];
}

Future<HealthHistoryStore> _seededStore(_FakeStore fake) async {
  final store = _fakeStore(fake);
  await store.mergeRefresh(_priors());
  await store.markSleepTotalsRuleVersion(
      HealthHistoryStore.currentSleepTotalsRuleVersion);
  await store.markHrvBackfillComplete();
  await store.markSpikeBackfillComplete();
  return store;
}

Future<void> _capture(
  _StarvedHc hc,
  HealthHistoryStore store,
  DateTime at,
) async {
  final sync = HealthHistorySync.withDeps(hc: hc, store: store, now: () => at);
  await sync.captureFromHealthConnect(force: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HealthHistorySync.debugResetFlight();
  });
  tearDown(() {
    HealthHistorySync.debugResetFlight();
  });

  // (a) — the 08:00 cutoff — is retired: the founder's Dec 13,
  // 2026 two-leg ruling (SPEC.md §2.4) replaced it. Today scores
  // as soon as two legs count, whatever the hour.

  group('(b/c) partial captures score today at two legs', () {
    test(
        'partial capture at 08:30 creates today\'s score '
        'from sleep + resting HR (HRV absent)', () async {
      final store = await _seededStore(_FakeStore());
      final hc = _StarvedHc()..hrvPartial = true;
      await _capture(hc, store, DateTime(2026, 12, 11, 8, 30));
      final days = await store.readAll();
      final row = days[_today]!;
      expect(row.sleepMinutes, 450);
      expect(row.restingHrBpm, 60);
      expect(row.hrvRmssdMs, isNull);
      expect(row.dailyScore, isNotNull,
          reason: 'a partial capture must still evaluate today — '
              'B-02 protects past days, and a 2-leg today can '
              'still complete to 3');
      expect(row.scoreSleep, isNotNull);
      expect(row.scoreRestingHr, isNotNull);
      expect(row.scoreHrv, isNull);
      expect(row.dailyScore, computeDailyScore(days, _today)!.dailyScore);
    });

    test('partial capture at 07:30 also scores today (no cutoff '
        'since the Dec 13 two-leg ruling)', () async {
      final store = await _seededStore(_FakeStore());
      final hc = _StarvedHc()..hrvPartial = true;
      await _capture(hc, store, DateTime(2026, 12, 11, 7, 30));
      final days = await store.readAll();
      expect(days[_today]!.dailyScore, isNotNull);
      expect(days[_today]!.dailyScore,
          computeDailyScore(days, _today)!.dailyScore);
    });
  });

  group('(d/e) the 2 -> 3 rule, on partial captures', () {
    test(
        'late HRV landing completes the 2-leg score on a '
        'partial capture', () async {
      final store = await _seededStore(_FakeStore());
      final hc = _StarvedHc();
      // Clean capture at 08:30: a 2-leg score (HRV absent).
      await _capture(hc, store, DateTime(2026, 12, 11, 8, 30));
      expect((await store.readAll())[_today]!.dailyScore, isNotNull);
      expect((await store.readAll())[_today]!.scoreHrv, isNull);

      // HRV lands (a sample inside last night's session window
      // attributes to today); the next capture is PARTIAL.
      hc.hrvPartial = true;
      hc.hrvSamples = [
        (t: _ms(DateTime(2026, 12, 11, 2, 0)), ms: 50.0, tier: 1),
      ];
      await _capture(hc, store, DateTime(2026, 12, 11, 9, 15));
      final days = await store.readAll();
      final row = days[_today]!;
      expect(row.hrvRmssdMs, 50.0);
      expect(row.scoreHrv, isNotNull,
          reason: 'the 2 -> 3 update must fire on the partial '
              'capture that merged the missing leg');
      expect(row.dailyScore, computeDailyScore(days, _today)!.dailyScore);
    });

    test(
        'a same-count change leaves the 2-leg score fixed on a '
        'partial capture (SPEC §2.3: never 2 -> 2)', () async {
      final store = await _seededStore(_FakeStore());
      final hc = _StarvedHc();
      await _capture(hc, store, DateTime(2026, 12, 11, 8, 30));
      final first = (await store.readAll())[_today]!;
      expect(first.dailyScore, isNotNull);
      expect(first.scoreHrv, isNull);

      hc.hrvPartial = true;
      hc.session = _shortSession;
      await _capture(hc, store, DateTime(2026, 12, 11, 9, 0));
      final second = (await store.readAll())[_today]!;
      expect(second.sleepMinutes, 210);
      expect(second.scoreHrv, isNull);
      expect(second.dailyScore, first.dailyScore);
    });
  });

  group('(f) B-02 preserved for past days', () {
    test(
        'partial capture scores NO past day; the next clean '
        'capture scores it', () async {
      const past = '2026-12-09';
      final fake = _FakeStore();
      final store = _fakeStore(fake);
      // Priors with Dec 9 itself replaced by a complete,
      // still-unscored row (its baselines come from the
      // surrounding priors).
      await store.mergeRefresh([
        for (final r in _priors())
          if (r.date != past) r,
        const DailyBiometrics(
            date: past,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
            restingHrBpm: 60),
      ]);
      await store.markSleepTotalsRuleVersion(
          HealthHistoryStore.currentSleepTotalsRuleVersion);
      await store.markHrvBackfillComplete();
      await store.markSpikeBackfillComplete();
      expect((await store.readAll())[past]!.dailyScore, isNull);

      final hc = _StarvedHc()..hrvPartial = true;
      await _capture(hc, store, DateTime(2026, 12, 11, 8, 30));
      expect((await store.readAll())[past]!.dailyScore, isNull,
          reason: 'B-02: a partial capture must not write-once-'
              'lock a past day — the today-only evaluation '
              'touches today alone');

      hc.hrvPartial = false;
      await _capture(hc, store, DateTime(2026, 12, 11, 9, 30));
      expect((await store.readAll())[past]!.dailyScore, isNotNull);
    });
  });
}
