import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// Capture-level pins for the Daily Score morning fix
/// (Dec 10, 2026): the sleep leg's sessions feed HRV
/// attribution, and a fully clean HRV leg clears exactly the
/// window dates whose stored value the new attribution derives
/// nothing for (the becomes-empty clear) — never on a partial
/// or failed read.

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

int _ms(DateTime d) => d.millisecondsSinceEpoch;

/// The night ending Dec 10: 23:00 Dec 9 → 06:00 Dec 10.
final _session = SleepSessionRaw(
  date: '2026-12-10',
  startMs: _ms(DateTime(2026, 12, 9, 23, 0)),
  endMs: _ms(DateTime(2026, 12, 10, 6, 0)),
);

class _CaptureHc extends HealthConnectService {
  _CaptureHc({super.isIOSOverride});

  bool hrvPartial = false;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async => const [];

  /// Models the production totals core's outcome shape: the
  /// totals summarized from the sessions, with the sessions
  /// riding the outcome's sidecar.
  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) async => HcReadOutcome(
            value: summarizeSleepSessions([_session]),
            sleepSessions: [_session],
          );

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
      int days) async => [
        (t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 50.0, tier: 1),
      ];

  @override
  Future<HcReadOutcome<List<({int t, double ms, int tier})>>>
      readHrvSamplesWithOutcome(int days) async {
    if (hrvPartial) {
      return HcReadOutcome(
        value: await readHrvSamples(days),
        partialCode: 'HRV_SAMPLES_PARTIAL',
      );
    }
    return super.readHrvSamplesWithOutcome(days);
  }

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
      int days) async => const [];
}

class _SdnnCaptureHc extends _CaptureHc {
  _SdnnCaptureHc() : super(isIOSOverride: true);

  @override
  Future<List<HrvSdnnSample>> readHrvSdnnSamples(int days) async => [
        HrvSdnnSample(t: _ms(DateTime(2026, 12, 9, 23, 30)), ms: 40),
      ];
}

Future<HealthHistoryStore> _runCapture(
  _CaptureHc hc, {
  required List<DailyBiometrics> seed,
}) async {
  final fake = _FakeStore();
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: fake.read, write: fake.write, delete: fake.delete);
  await store.mergeRefresh(seed);
  await store.markSleepTotalsRuleVersion(
      HealthHistoryStore.currentSleepTotalsRuleVersion);
  await store.markHrvBackfillComplete();
  await store.markSpikeBackfillComplete();
  final sync = HealthHistorySync.withDeps(
    hc: hc,
    store: store,
    now: () => DateTime(2026, 12, 10, 12, 0),
  );
  await sync.captureFromHealthConnect(force: true);
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('clean HRV leg: attribution + becomes-empty clear', () {
    test('pre-midnight sample lands on the wake date and the '
        'stale calendar-date value is cleared', () async {
      final store = await _runCapture(_CaptureHc(), seed: const [
        DailyBiometrics(
            date: '2026-12-09', hrvRmssdMs: 55, sleepMinutes: 400),
        // A stored value whose samples this leg does NOT return
        // at all (aged out of Health Connect retention): its
        // samples moved nowhere, so it must NOT be cleared —
        // the stored value is the only copy.
        DailyBiometrics(date: '2026-12-08', hrvRmssdMs: 44),
      ]);
      final days = await store.readAll();
      // Attributed by the sleep session: Dec 10 carries the value.
      expect(days['2026-12-10']!.hrvRmssdMs, 50.0);
      // The same samples no longer derive a Dec 9 value: the
      // stale stored one is cleared, not double-counted.
      expect(days['2026-12-09']!.hrvRmssdMs, isNull);
      // Sleep totals came from the sessions read (7h night).
      expect(days['2026-12-10']!.sleepMinutes, 420);
      // The clear touched nothing else on Dec 9.
      expect(days['2026-12-09']!.sleepMinutes, 400);
      // The unreturned Dec 8 value survives the clean leg.
      expect(days['2026-12-08']!.hrvRmssdMs, 44.0);
    });

    test('partial HRV read: NO clear (stale value survives)', () async {
      final hc = _CaptureHc()..hrvPartial = true;
      final store = await _runCapture(hc, seed: const [
        DailyBiometrics(
            date: '2026-12-09', hrvRmssdMs: 55, sleepMinutes: 400),
      ]);
      final days = await store.readAll();
      expect(days['2026-12-09']!.hrvRmssdMs, 55.0);
      expect(days['2026-12-10']!.hrvRmssdMs, 50.0);
    });
  });

  group('clean SDNN leg (iOS): attribution + clear', () {
    test('SDNN sample attributes to the wake date; stale SDNN '
        'cleared; RMSSD untouched', () async {
      final store = await _runCapture(_SdnnCaptureHc(), seed: const [
        DailyBiometrics(
            date: '2026-12-09',
            hrvSdnnMs: 44,
            hrvRmssdMs: 55,
            sleepMinutes: 400),
      ]);
      final days = await store.readAll();
      expect(days['2026-12-10']!.hrvSdnnMs, 40.0);
      expect(days['2026-12-09']!.hrvSdnnMs, isNull);
      expect(days['2026-12-09']!.hrvRmssdMs, 55.0);
    });
  });
}
