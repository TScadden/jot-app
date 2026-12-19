import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' show MockClient;
import 'package:tabs_lab/src/data/daily_score_background.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';

import 'test_helpers.dart';

/// Background Health Connect Sync (Dec 1, 2026) — the DESIGN
/// acceptance set for the due-days pass:
///
/// - a workout recorded after the last capture lands from the
///   BACKGROUND pass alone (app-open capture never invoked),
///   even with a fresh shared throttle stamp that still gates
///   the plain door;
/// - failure isolation: one leg throws/fails → the other legs'
///   coverage marks land, the failed type stays due and is
///   retried (at its full due depth) on the next pass;
/// - finality: a past day read <24h after day end is re-read
///   once after the 24h mark, then closed — later passes no
///   longer count it due;
/// - dedup + tombstones hold on the background path;
/// - regression: app-open capture still works through the same
///   pass (30-min floor + shared 6h throttle for plain callers
///   unchanged).

class _Disk {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async => values[key] = value;
  Future<void> delete(String key) async => values.remove(key);
}

HealthHistoryStore _historyOver(_Disk disk) {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  return store;
}

HcCoverageStore _coverageOver(_Disk disk) {
  final store = HcCoverageStore.testInstance();
  store.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  return store;
}

/// HC fake over the legacy read methods (the outcome variants
/// reconstruct from the slot fields, exactly like the existing
/// capture fakes). [failMetric] names the capture leg whose
/// read fails this pass (`restingHr`, `sleep`, `hrv`,
/// `calories`, `spikes`). The spike-summary range read is
/// overridden at the outcome variant directly (its documented
/// seam) and returns clean + empty.
class _PassHc extends HealthConnectService {
  List<({String date, int bpm})> hr = const [];
  List<({String date, int mins, int deep})> sleep = const [];
  List<({String date, int kcal})> cal = const [];
  List<({String date, int count})> spikes = const [];
  List<({int t, double ms, int tier})> hrvSamples = const [];
  String? failMetric;
  String? sleepPartialCode;
  Future<void> Function()? beforeSleep;
  Future<void> Function()? beforeHrv;
  Future<void> Function()? beforeSpikeDay;

  final Map<String, int> calls = {};
  final Map<String, List<int>> windowHistory = {};

  void _note(String metric, int days) {
    calls[metric] = (calls[metric] ?? 0) + 1;
    (windowHistory[metric] ??= []).add(days);
  }

  bool _fail(String metric) {
    if (failMetric != metric) return false;
    lastReadErrorCode = '${metric.toUpperCase()}_READ_FAILED';
    return true;
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async {
    _note('restingHr', days);
    return _fail('restingHr') ? const [] : hr;
  }

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    _note('sleep', days);
    await beforeSleep?.call();
    return _fail('sleep') ? const [] : sleep;
  }

  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) async {
    final partialCode = sleepPartialCode;
    if (partialCode == null) return super.readSleepHistoryWithOutcome(days);
    return HcReadOutcome(
      value: await readSleepHistory(days),
      partialCode: partialCode,
    );
  }

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
      int days) async {
    _note('calories', days);
    return _fail('calories') ? const [] : cal;
  }

  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async {
    _note('spikes', days);
    return _fail('spikes') ? const [] : spikes;
  }

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
      int days) async {
    _note('hrv', days);
    await beforeHrv?.call();
    return _fail('hrv') ? const [] : hrvSamples;
  }

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
          {required int startMs, required int endMs}) async {
    await beforeSpikeDay?.call();
    return const HcReadOutcome(value: []);
  }
}

const _owner = 'a@example.com';
const _exerciseCat = QuickLogCategory(
  id: '5',
  name: 'Exercise',
  icon: 'circle',
  colorHex: '#4ECDC4',
  isDefault: false,
  sortOrder: 2,
);

/// A real WorkoutSyncService over in-memory disks (the
/// workout_sync_service_test harness shape): every outside
/// touch is a closure; the store + outbox are the real objects.
class _WorkoutRig {
  final storeDisk = _Disk();
  final outboxDisk = _Disk();
  late final WorkoutSyncStore store;
  late final LogEntryOutbox outbox;
  List<WorkoutSession> sessions = const [];
  int allocateCalls = 0;
  int stageCalls = 0;

  Future<void> init() async {
    store = WorkoutSyncStore.testInstance();
    store.debugSetStore(
        read: storeDisk.read,
        write: storeDisk.write,
        delete: storeDisk.delete);
    await store.warmFromDisk(currentEmail: _owner);
    outbox = LogEntryOutbox.instance;
    outbox.debugReset();
    outbox.debugSetStore(
        read: outboxDisk.read,
        write: outboxDisk.write,
        delete: outboxDisk.delete);
  }

  WorkoutSyncService service() => WorkoutSyncService.withDeps(
        store: store,
        outbox: outbox,
        probe: () async => fakeHcSnapshot(),
        grantedPermissions: () async => const {kReadExercisePermission},
        readRich: (days) async => HcReadOutcome(value: sessions),
        fetchEntries: () async => const [],
        fetchCategories: () async => const [_exerciseCat],
        allocateId: () async {
          allocateCalls++;
          return outbox.allocateEntryId(ownerEmail: _owner);
        },
        stageEntry: (entry) async {
          stageCalls++;
          return outbox.stage(entry, serverKnown: false, ownerEmail: _owner);
        },
        flushOutbox: () async {},
      );
}

class _FakeNotifier implements DailyScoreReadyNotifier {
  final List<String> calls = [];
  @override
  Future<void> showScoreReady(String date, {int? score}) async {
    calls.add(date);
  }
}

/// The background runner wired the way production wires it
/// (background door capture, verified grant, owner-bound
/// warming), with scoring stubbed — scoring is not what these
/// tests exercise.
DailyScoreBackgroundRunner _bgRunner({
  required HealthHistoryStore store,
  required HealthHistorySync sync,
  required _WorkoutRig rig,
  required DateTime now,
}) =>
    DailyScoreBackgroundRunner(
      store: store,
      hasBackgroundAccess: () async => true,
      probeChannel: () async => true,
      runCapture: () => sync.captureInBackground(),
      scorePastDays: (before) async => 0,
      notifier: _FakeNotifier(),
      now: () => now,
      readSessionEmail: () async => _owner,
      warmWorkoutSyncStores: (email) async {
        await rig.store.warmFromDisk(currentEmail: email);
        await rig.outbox.warmFromDisk(currentEmail: email);
      },
    );

WorkoutSession _session(DateTime start) => WorkoutSession(
      startMs: start.millisecondsSinceEpoch,
      endMs: start.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
      exerciseType: 56, // Running
      hcId: 'bg-workout-1',
      dataOrigin: 'com.google.android.apps.fitness',
    );

void main() {
  setUp(() {
    HealthHistorySync.debugResetFlight();
    HealthHistorySync.debugResetPassDiagnostics();
  });
  tearDown(() {
    HealthHistorySync.debugResetFlight();
    HealthHistorySync.debugResetPassDiagnostics();
  });

  group('capture progress', () {
    test(
      'app-open persists sleep for today before HRV and the slow spike walk',
      () async {
        final now = DateTime(2026, 12, 9, 12);
        const today = '2026-12-09';
        final disk = _Disk();
        final store = _historyOver(disk);
        await store.warmFromDisk(currentEmail: _owner);
        final hrvStarted = Completer<void>();
        final releaseHrv = Completer<void>();
        final spikeStarted = Completer<void>();
        final releaseSpikes = Completer<void>();
        final hc = _PassHc()
          ..sleep = const [(date: today, mins: 420, deep: 60)]
          ..beforeHrv = () {
            hrvStarted.complete();
            return releaseHrv.future;
          }
          ..beforeSpikeDay = () {
            if (!spikeStarted.isCompleted) spikeStarted.complete();
            return releaseSpikes.future;
          };
        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: store,
          now: () => now,
          coverageStore: _coverageOver(_Disk()),
        );

        final capture = sync.captureOnAppOpen();
        try {
          await hrvStarted.future.timeout(const Duration(seconds: 5));
          final reopened = _historyOver(disk);
          await reopened.warmFromDisk(currentEmail: _owner);
          expect(
            (await reopened.readDay(today))?.sleepMinutes,
            420,
            reason: 'Sleep must be durable by the start of the HRV leg',
          );
          expect(spikeStarted.isCompleted, isFalse);
          releaseHrv.complete();
          await spikeStarted.future.timeout(const Duration(seconds: 5));
          expect(sync.captureInFlight, isTrue);
          expect((await store.readDay(today))?.sleepMinutes, 420);
        } finally {
          if (!releaseHrv.isCompleted) releaseHrv.complete();
          releaseSpikes.complete();
          await capture;
        }
      },
    );

    testWidgets(
      'Home repaints from the store while the spike walk is pending',
      (tester) async {
        final now = DateTime.now();
        String day(DateTime d) =>
            '${d.year}-${d.month.toString().padLeft(2, '0')}-'
            '${d.day.toString().padLeft(2, '0')}';
        final today = day(now);
        final yesterday = day(DateTime(now.year, now.month, now.day - 1));
        final store = _historyOver(_Disk());
        await store.mergeRefresh([
          for (var i = 2; i <= 29; i++)
            DailyBiometrics(
              date: day(DateTime(now.year, now.month, now.day - i)),
              restingHrBpm: 60,
              hrvRmssdMs: 50,
            ),
          // RHR 54 vs 60 and HRV 63 vs 50 both saturate: two legs,
          // so yesterday still scores 100 under the Dec 13, 2026
          // two-leg ruling.
          DailyBiometrics(date: yesterday, restingHrBpm: 54, hrvRmssdMs: 63),
        ]);
        final releaseHrv = Completer<void>();
        final spikeStarted = Completer<void>();
        final releaseSpikes = Completer<void>();
        final hc = _PassHc()
          ..beforeHrv = (() => releaseHrv.future)
          ..beforeSpikeDay = () {
            if (!spikeStarted.isCompleted) spikeStarted.complete();
            return releaseSpikes.future;
          };
        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: store,
          now: () => now,
          coverageStore: _coverageOver(_Disk()),
        );
        final capture = sync.captureOnAppOpen();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: HomeScreen(
                healthHistoryStore: store,
                weatherApi: WeatherApiClient(
                  client: MockClient(
                    (request) async => http.Response('{}', 200),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('72'), findsNothing);
          // Simulate a score arriving from another store producer while Home
          // is waiting. This isolates repaint timing from scalar writes.
          await store.mergeRefresh([
            DailyBiometrics(date: today, restingHrBpm: 54),
          ]);
          // Two legs: a 1-leg row reads as unscored since the Dec 13,
          // 2026 two-leg ruling.
          await store.replaceScore(today,
              dailyScore: 72, scoreHrv: 72, scoreRestingHr: 72);
          releaseHrv.complete();
          await tester.pump();
          expect(spikeStarted.isCompleted, isTrue);
          expect(sync.captureInFlight, isTrue);
          expect((await store.readDay(yesterday))?.dailyScore, isNull);
          await tester.pump();
          expect(find.text('72'), findsOneWidget);
        } finally {
          if (!releaseHrv.isCompleted) releaseHrv.complete();
          releaseSpikes.complete();
          await tester.pump();
          await capture;
          await tester.pump(const Duration(milliseconds: 400));
        }
        expect((await store.readDay(yesterday))?.dailyScore, 100);
      },
    );

    test(
      'failed sleep preserves coverage and sibling writes before spikes',
      () async {
        final now = DateTime(2026, 12, 9, 12);
        const today = '2026-12-09';
        final store = _historyOver(_Disk());
        final coverage = _coverageOver(_Disk());
        await store.warmFromDisk(currentEmail: _owner);
        await coverage.warmFromDisk(currentEmail: _owner);
        final spikeStarted = Completer<void>();
        final releaseSpikes = Completer<void>();
        final hc = _PassHc()
          ..failMetric = 'sleep'
          ..hr = const [(date: today, bpm: 60)]
          ..hrvSamples = [(t: now.millisecondsSinceEpoch, ms: 55, tier: 100)]
          ..beforeSpikeDay = () {
            if (!spikeStarted.isCompleted) spikeStarted.complete();
            return releaseSpikes.future;
          };
        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: store,
          now: () => now,
          coverageStore: coverage,
        );

        final capture = sync.captureInBackground();
        try {
          await spikeStarted.future.timeout(const Duration(seconds: 5));
          expect(coverage.markFor(today, 'sleep'), isNull);
          for (final leg in ['restingHr', 'hrv', 'calories']) {
            expect(coverage.markFor(today, leg), now.millisecondsSinceEpoch);
          }
          expect(coverage.markFor(today, 'spikeCounts'), isNull);
          final row = await store.readDay(today);
          expect(row?.restingHrBpm, 60);
          expect(row?.hrvRmssdMs, 55);
          expect(row?.sleepMinutes, isNull);
        } finally {
          releaseSpikes.complete();
          expect(await capture, isTrue);
        }
        expect(coverage.markFor(today, 'sleep'), isNull);
        expect(
          coverage.markFor(today, 'spikeCounts'),
          now.millisecondsSinceEpoch,
        );
        expect(sync.lastPassDiagnostics?.perType['sleep']?.failed, 90);
      },
    );
  });

  group('Vera capture ordering', () {
    final now = DateTime(2026, 12, 9, 12);
    const today = '2026-12-09';
    const yesterday = '2026-12-08';
    const checkpointTimeout = Duration(seconds: 5);

    HealthHistorySync captureWith(
      HealthHistoryStore store,
      _PassHc hc, {
      HcCoverageStore? coverage,
    }) =>
        HealthHistorySync.withDeps(
          hc: hc,
          store: store,
          now: () => now,
          coverageStore: coverage ?? _coverageOver(_Disk()),
        );

    test('a failed retry cannot score sleep from an interrupted partial pass',
        () async {
      final liveDisk = _Disk();
      final store = _historyOver(liveDisk);
      await store.warmFromDisk(currentEmail: _owner);
      await store.mergeRefresh([
        for (var day = 8; day <= 30; day++)
          DailyBiometrics(
              date: '2026-11-${day.toString().padLeft(2, '0')}',
              sleepMinutes: 420),
        for (var day = 1; day <= 7; day++)
          DailyBiometrics(date: '2026-12-0$day', sleepMinutes: 420),
      ]);
      final hrvStarted = Completer<void>();
      final releaseHrv = Completer<void>();
      final hc = _PassHc()
        ..sleep = const [(date: yesterday, mins: 420, deep: 60)]
        ..sleepPartialCode = 'SLEEP_HISTORY_PARTIAL'
        ..beforeHrv = () {
          hrvStarted.complete();
          return releaseHrv.future;
        };
      final capture = captureWith(store, hc)
          .captureFromHealthConnect(force: true);
      final restartDisk = _Disk();
      try {
        await hrvStarted.future.timeout(checkpointTimeout);
        // Take the durable state at the kill point. The first capture
        // can finish for cleanup without touching the restarted store.
        restartDisk.values.addAll(liveDisk.values);
      } finally {
        releaseHrv.complete();
        await capture;
      }
      final restarted = _historyOver(restartDisk);
      await restarted.warmFromDisk(currentEmail: _owner);
      await captureWith(restarted, _PassHc()..failMetric = 'sleep')
          .captureFromHealthConnect(force: true);

      final retried = await restarted.readDay(yesterday);
      expect(retried?.dailyScore, isNull);
      expect(retried?.sleepMinutes, isNull);
      final completed = _historyOver(liveDisk);
      await completed.warmFromDisk(currentEmail: _owner);
      expect((await completed.readDay(yesterday))?.sleepMinutes, 420);
      expect(completed.lastCaptureDiagnostics['sleep']?.errorCode,
          'SLEEP_HISTORY_PARTIAL');
    });

    test('coverage waits until the scalar history write succeeds', () async {
      final disk = _Disk();
      final coverage = _coverageOver(_Disk());
      final store = _historyOver(disk);
      await store.warmFromDisk(currentEmail: _owner);
      await coverage.warmFromDisk(currentEmail: _owner);
      final writeStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      store.debugSetStore(
        read: disk.read,
        write: (key, value) async {
          if (!writeStarted.isCompleted) {
            writeStarted.complete();
            await releaseWrite.future;
          }
          await disk.write(key, value);
        },
        delete: disk.delete,
      );
      final hc = _PassHc()..hr = const [(date: today, bpm: 60)];
      final capture = captureWith(store, hc, coverage: coverage)
          .captureFromHealthConnect(force: true);
      try {
        await writeStarted.future.timeout(checkpointTimeout);
        expect(coverage.markFor(today, 'restingHr'), isNull);
        final reopened = _historyOver(disk);
        await reopened.warmFromDisk(currentEmail: _owner);
        expect((await reopened.readDay(today))?.restingHrBpm, isNull);
      } finally {
        releaseWrite.complete();
        await capture;
      }
      final reopened = _historyOver(disk);
      await reopened.warmFromDisk(currentEmail: _owner);
      expect((await reopened.readDay(today))?.restingHrBpm, 60);
      expect(coverage.markFor(today, 'restingHr'), now.millisecondsSinceEpoch);
    });

    test('the terminal scalar merge wins over a union write during spikes',
        () async {
      final store = _historyOver(_Disk());
      await store.warmFromDisk(currentEmail: _owner);
      final spikeStarted = Completer<void>();
      final releaseSpikes = Completer<void>();
      final hc = _PassHc()
        ..hr = const [(date: today, bpm: 60)]
        ..beforeSpikeDay = () {
          if (!spikeStarted.isCompleted) spikeStarted.complete();
          return releaseSpikes.future;
        };
      final capture =
          captureWith(store, hc).captureFromHealthConnect(force: true);
      try {
        await spikeStarted.future.timeout(checkpointTimeout);
        expect((await store.readDay(today))?.restingHrBpm, 60);
        expect(store.applyRefreshMergeNow(
          const [DailyBiometrics(date: today, restingHrBpm: 61)],
          stamp: store.ownerStamp,
        ), isTrue);
        expect((await store.readDay(today))?.restingHrBpm, 61);
      } finally {
        releaseSpikes.complete();
        await capture;
      }
      expect((await store.readDay(today))?.restingHrBpm, 60);
    });

    test('a stale capture cannot write a scalar leg after a same-owner reset',
        () async {
      final disk = _Disk();
      final store = _historyOver(disk);
      await store.warmFromDisk(currentEmail: _owner);
      final sleepStarted = Completer<void>();
      final releaseSleep = Completer<void>();
      final hc = _PassHc()
        ..sleep = const [(date: today, mins: 420, deep: 60)]
        ..beforeSleep = () {
          sleepStarted.complete();
          return releaseSleep.future;
        };
      final capture =
          captureWith(store, hc).captureFromHealthConnect(force: true);
      try {
        await sleepStarted.future.timeout(checkpointTimeout);
        final oldStamp = store.ownerStamp;
        await store.clear();
        store.bindToAccount(_owner);
        expect(store.ownerEmail, oldStamp.email);
        expect(store.stampIsCurrent(oldStamp), isFalse);
      } finally {
        releaseSleep.complete();
        await capture;
      }
      expect((await store.readDay(today))?.sleepMinutes, isNull);
      final reopened = _historyOver(disk);
      await reopened.warmFromDisk(currentEmail: _owner);
      expect((await reopened.readDay(today))?.sleepMinutes, isNull);
    });
  });

  group('background door (DESIGN acceptance)', () {
    test(
        'a workout recorded after the last capture lands from the '
        'background pass alone — no app-open capture, fresh '
        'throttle stamp notwithstanding', () async {
      final now = DateTime(2026, 12, 1, 12);
      final historyDisk = _Disk();
      // Seed history as a prior foreground capture left it: one
      // stored day + a FRESH last-capture stamp (age 0).
      final seed = _historyOver(historyDisk);
      await seed.mergeRefresh(const [
        DailyBiometrics(date: '2026-11-30', sleepMinutes: 400),
      ]);
      seed.bindToAccount(_owner);
      await seed.markCaptured(now.millisecondsSinceEpoch);

      final rig = _WorkoutRig();
      await rig.init();
      // The workout was "recorded" after that capture.
      rig.sessions = [_session(DateTime(2026, 12, 1, 7))];

      final store = _historyOver(historyDisk);
      final coverage = _coverageOver(_Disk());
      final hc = _PassHc();
      final sync = HealthHistorySync.withDeps(
        hc: hc,
        store: store,
        now: () => now,
        workoutSync: rig.service(),
        coverageStore: coverage,
      );

      // The plain door is still throttled by the fresh stamp —
      // the old background wiring (plain capture) would have
      // synced nothing on this wake.
      expect(await sync.capture(), isFalse);
      expect(rig.outbox.entries, isEmpty);

      // The background door runs the pass anyway.
      final outcome = await _bgRunner(
              store: store, sync: sync, rig: rig, now: now)
          .run();
      expect(outcome.captureAttempted, isTrue);
      expect(outcome.captureRan, isTrue);

      // The workout entry exists — staged through the outbox
      // (the History-visible artifact) and linked, from the
      // background pass alone.
      expect(rig.outbox.entries, hasLength(1));
      final entry = rig.outbox.entries.single;
      expect(entry.timestamp, rig.sessions.single.startMs);
      expect(entry.chips, kSyncedWorkoutChips);
      final link = rig.store.linkForKey('hc:bg-workout-1');
      expect(link, isNotNull);
      expect(link!.state, WorkoutLinkState.linked);

      // Coverage marked for the workout day/type, and the pass
      // diagnostics carry the workout leg's counts.
      expect(coverage.markFor('2026-12-01', 'workouts'),
          now.millisecondsSinceEpoch);
      final diag = sync.lastPassDiagnostics!;
      expect(diag.perType['workouts']!.due, 400);
      expect(diag.perType['workouts']!.read, 400);
      expect(diag.perType['workouts']!.failed, 0);

      // A second background wake creates no duplicate (dedup).
      final again = await _bgRunner(
              store: store, sync: sync, rig: rig, now: now)
          .run();
      expect(again.captureRan, isTrue);
      expect(rig.outbox.entries, hasLength(1));
      expect(rig.allocateCalls, 1);
      expect(rig.stageCalls, 1);
    });

    test(
        'a tombstoned workout never resurrects on the background '
        'path', () async {
      final now = DateTime(2026, 12, 1, 12);
      final rig = _WorkoutRig();
      await rig.init();
      rig.sessions = [_session(DateTime(2026, 12, 1, 7))];

      final store = _historyOver(_Disk());
      final sync = HealthHistorySync.withDeps(
        hc: _PassHc(),
        store: store,
        now: () => now,
        workoutSync: rig.service(),
        coverageStore: _coverageOver(_Disk()),
      );
      final runner = _bgRunner(store: store, sync: sync, rig: rig, now: now);
      await runner.run();
      expect(rig.outbox.entries, hasLength(1));
      final entryId = rig.outbox.entries.single.id;

      // The History delete hook's store effect.
      final prior = await rig.store.tombstoneForEntry(entryId);
      expect(prior, isNotNull);
      expect(rig.store.linkForKey('hc:bg-workout-1')!.state,
          WorkoutLinkState.tombstoned);

      await runner.run();
      expect(rig.allocateCalls, 1);
      expect(rig.stageCalls, 1);
      expect(rig.store.linkForKey('hc:bg-workout-1')!.state,
          WorkoutLinkState.tombstoned);
    });
  });

  group('failure isolation + retry (DESIGN acceptance)', () {
    test(
        'one leg failing leaves the others marked; the failed '
        'type stays due and retries at full due depth', () async {
      var now = DateTime(2026, 12, 1, 12);
      final store = _historyOver(_Disk());
      final coverage = _coverageOver(_Disk());
      final hc = _PassHc()..failMetric = 'sleep';
      hc.sleep = const [(date: '2026-12-01', mins: 420, deep: 60)];
      // One real row so the store holds a day after pass 1 (a
      // row-less store stays "first-ever" and every later window
      // is a full backfill window by the pre-existing rule).
      hc.hr = const [(date: '2026-12-01', bpm: 60)];
      final sync = HealthHistorySync.withDeps(
        hc: hc,
        store: store,
        now: () => now,
        coverageStore: coverage,
      );

      expect(await sync.captureInBackground(), isTrue);
      // The failed leg marked nothing; every other leg marked.
      expect(coverage.markFor('2026-12-01', 'sleep'), isNull);
      expect(coverage.markFor('2026-12-01', 'restingHr'),
          now.millisecondsSinceEpoch);
      expect(coverage.markFor('2026-12-01', 'calories'),
          now.millisecondsSinceEpoch);
      expect(coverage.markFor('2026-12-01', 'hrv'),
          now.millisecondsSinceEpoch);
      expect(coverage.markFor('2026-12-01', 'spikeCounts'),
          now.millisecondsSinceEpoch);
      // Diagnostics: sleep's due days all failed; resting HR's
      // all read. Counts only.
      var diag = sync.lastPassDiagnostics!;
      expect(diag.perType['sleep']!.due, 90);
      expect(diag.perType['sleep']!.read, 0);
      expect(diag.perType['sleep']!.failed, 90);
      expect(diag.perType['restingHr']!.failed, 0);
      expect(diag.perType['restingHr']!.read, 180);
      expect(hc.windowHistory['sleep'], [90]);

      // Next pass, an hour later, sleep healthy again: it is
      // retried at its FULL due depth (90 — it never marked, so
      // every sweep day is still due), while the succeeded
      // resting-HR leg scopes back to its routine window.
      now = now.add(const Duration(hours: 1));
      hc.failMetric = null;
      expect(await sync.captureInBackground(), isTrue);
      expect(hc.windowHistory['sleep'], [90, 90]);
      expect(hc.windowHistory['restingHr'], [180, 31]);
      expect(coverage.markFor('2026-12-01', 'sleep'),
          now.millisecondsSinceEpoch);
      expect((await store.readDay('2026-12-01'))!.sleepMinutes, 420);
      diag = sync.lastPassDiagnostics!;
      expect(diag.perType['sleep']!.failed, 0);
      expect(diag.perType['sleep']!.read, 90);
    });
  });

  group('finality (DESIGN acceptance)', () {
    test(
        'a past day read <24h after day end is re-read once after '
        'the 24h mark, then closed to later passes', () async {
      var now = DateTime(2026, 11, 20, 12);
      final store = _historyOver(_Disk());
      final coverage = _coverageOver(_Disk());
      final hc = _PassHc();
      final sync = HealthHistorySync.withDeps(
        hc: hc,
        store: store,
        now: () => now,
        coverageStore: coverage,
      );

      // Pass A (Nov 20 noon): Nov 19 is read 12h after its day
      // end (Nov 20 00:00) — before its final threshold
      // (Nov 21 00:00), so it still owes a final re-read.
      expect(await sync.captureInBackground(), isTrue);
      expect(coverage.markFor('2026-11-19', 'restingHr'),
          now.millisecondsSinceEpoch);
      expect(
        hcDueDays(
            marks: coverage.marks,
            type: 'restingHr',
            now: DateTime(2026, 11, 21, 12),
            sweepDays: 180),
        contains('2026-11-19'),
      );

      // Pass B (Nov 21 noon): the final re-read lands ≥24h
      // after Nov 19's end and closes it.
      now = DateTime(2026, 11, 21, 12);
      expect(await sync.captureInBackground(), isTrue);
      expect(coverage.markFor('2026-11-19', 'restingHr'),
          now.millisecondsSinceEpoch);

      // Later that day Nov 19 is no longer due (Nov 20 still
      // is — its own final threshold is Nov 22 00:00 — and
      // today always is).
      final dueLater = hcDueDays(
          marks: coverage.marks,
          type: 'restingHr',
          now: DateTime(2026, 11, 21, 18),
          sweepDays: 180);
      expect(dueLater, isNot(contains('2026-11-19')));
      expect(dueLater, containsAll(['2026-11-20', '2026-11-21']));

      // Pass C counts only the two still-due days as due work
      // for resting HR — the closed day is not re-read as due
      // work again. (The read window keeps its legacy 31-day
      // floor for score-baseline stability; due-ness, not the
      // window, is the finality evidence.)
      now = DateTime(2026, 11, 21, 18);
      expect(await sync.captureInBackground(), isTrue);
      expect(sync.lastPassDiagnostics!.perType['restingHr']!.due, 2);
    });
  });

  group('app-open regression (DESIGN acceptance)', () {
    test(
        'app-open capture runs through the same pass; its 30-min '
        'floor and the plain 6h throttle are unchanged', () async {
      var now = DateTime(2026, 12, 1, 12);
      final store = _historyOver(_Disk());
      // Seed one stored day so the store is not first-ever (an
      // empty store bypasses the plain throttle by design).
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-11-30', sleepMinutes: 400),
      ]);
      final coverage = _coverageOver(_Disk());
      final hc = _PassHc();
      final sync = HealthHistorySync.withDeps(
        hc: hc,
        store: store,
        now: () => now,
        coverageStore: coverage,
      );

      expect(await sync.captureOnAppOpen(), isTrue);
      expect(hc.calls['restingHr'], 1);
      // The same pass ran: coverage marked + diagnostics
      // recorded under the HC_DUE_PASS marker.
      expect(coverage.markFor('2026-12-01', 'restingHr'),
          now.millisecondsSinceEpoch);
      expect(sync.lastPassDiagnostics, isNotNull);
      expect(sync.lastPassDiagnostics!.perType['restingHr']!.read,
          greaterThan(0));

      // Ten minutes later: the app-open floor skips, and the
      // plain door is inside its 6h throttle — both unchanged.
      now = now.add(const Duration(minutes: 10));
      expect(await sync.captureOnAppOpen(), isFalse);
      expect(await sync.capture(), isFalse);
      expect(hc.calls['restingHr'], 1);
    });
  });
}
