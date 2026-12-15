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
/// 8 AM, and if the rest lands later it rescores. This suite
/// pins:
///  (a) the cutoff is 08:00 local (07:59 scoreless, 08:00
///      provisional — engine level, injected clocks);
///  (b) a PARTIAL capture at/after the cutoff still evaluates
///      TODAY (provisional created from the components the
///      merged store holds) — B-02's skip no longer starves
///      the provisional;
///  (c) a partial capture BEFORE the cutoff creates nothing;
///  (d) a late HRV landing finalizes a standing provisional on
///      a partial capture (the rescore half, wired);
///  (e) a changed component updates the provisional on a
///      partial capture;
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

  group('(a) the cutoff is 08:00 local', () {
    Future<HealthHistoryStore> engineStore(_FakeStore fake) async {
      final store = _fakeStore(fake);
      await store.mergeRefresh([
        ..._priors(),
        const DailyBiometrics(
            date: _today, sleepMinutes: 480, restingHrBpm: 60),
      ]);
      return store;
    }

    test('07:59 — incomplete today stays scoreless', () async {
      final store = await engineStore(_FakeStore());
      final engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 11, 7, 59));
      await engine.computeMissingScores(completeOnlyDate: _today);
      expect((await store.readAll())[_today]!.dailyScore, isNull);
    });

    test('08:00 — incomplete today scores provisionally', () async {
      final store = await engineStore(_FakeStore());
      final engine = DailyScoreEngine(
          store: store, now: () => DateTime(2026, 12, 11, 8, 0));
      await engine.computeMissingScores(completeOnlyDate: _today);
      final row = (await store.readAll())[_today]!;
      expect(row.dailyScore, isNotNull);
      expect(row.scoreHrv, isNull);
      expect(store.scoreMetaFor(_today)!.provisional, isTrue);
    });
  });

  group('(b/c) partial captures and the cutoff', () {
    test(
        'partial capture at 08:30 creates today\'s provisional '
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
          reason: 'a partial capture must still evaluate today '
              'past the cutoff — B-02 protects past days, and a '
              'provisional today cannot freeze');
      expect(row.scoreSleep, isNotNull);
      expect(row.scoreRestingHr, isNotNull);
      expect(row.scoreHrv, isNull);
      expect(store.scoreMetaFor(_today)!.provisional, isTrue);
      expect(row.dailyScore, computeDailyScore(days, _today)!.dailyScore);
    });

    test('partial capture at 07:30 creates nothing', () async {
      final store = await _seededStore(_FakeStore());
      final hc = _StarvedHc()..hrvPartial = true;
      await _capture(hc, store, DateTime(2026, 12, 11, 7, 30));
      expect((await store.readAll())[_today]!.dailyScore, isNull);
    });
  });

  group('(d/e) the rescore half, on partial captures', () {
    test(
        'late HRV landing finalizes the provisional on a '
        'partial capture', () async {
      final store = await _seededStore(_FakeStore());
      final hc = _StarvedHc();
      // Clean capture at 08:30: provisional (HRV absent).
      await _capture(hc, store, DateTime(2026, 12, 11, 8, 30));
      expect(store.scoreMetaFor(_today)!.provisional, isTrue);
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
          reason: 'the rescore must fire on the partial capture '
              'that merged the missing component');
      expect(row.dailyScore, computeDailyScore(days, _today)!.dailyScore);
      expect(store.scoreMetaFor(_today)!.provisional, isFalse);
    });

    test(
        'a changed component updates the provisional on a '
        'partial capture; the flag stays', () async {
      final store = await _seededStore(_FakeStore());
      final hc = _StarvedHc();
      await _capture(hc, store, DateTime(2026, 12, 11, 8, 30));
      final first = (await store.readAll())[_today]!;
      expect(store.scoreMetaFor(_today)!.provisional, isTrue);

      hc.hrvPartial = true;
      hc.session = _shortSession;
      await _capture(hc, store, DateTime(2026, 12, 11, 9, 0));
      final second = (await store.readAll())[_today]!;
      expect(second.sleepMinutes, 210);
      expect(second.dailyScore, isNot(first.dailyScore));
      expect(store.scoreMetaFor(_today)!.provisional, isTrue);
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
