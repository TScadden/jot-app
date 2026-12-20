import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

import 'test_helpers.dart';

/// WorkoutSyncService pins (workout sync package, DESIGN §7):
/// the §4 dedup/merge rule over the founder's real 28-session
/// fixture, the permission tri-state, fail-closed reads, field
/// construction (DECISIONS decision 6 / JUNO-STRINGS §1.3), and
/// the rich-read channel parse.

const _owner = 'a@example.com';

WorkoutSession _s(
  int startMs,
  int endMs,
  int type, {
  int? kcalTotal,
  int? kcalActive,
  int? hrAvg,
  int? hrMax,
  String? title,
  String hcId = '',
  String? clientRecordId,
  String dataOrigin = 'com.google.android.apps.fitness',
}) =>
    WorkoutSession(
      startMs: startMs,
      endMs: endMs,
      exerciseType: type,
      title: title,
      hcId: hcId,
      clientRecordId: clientRecordId,
      dataOrigin: dataOrigin,
      kcalActive: kcalActive,
      kcalTotal: kcalTotal,
      hrAvg: hrAvg,
      hrMax: hrMax,
    );

/// The founder's real acceptance set, shaped from
/// founder-workouts-raw.json (DECISIONS decision 13: 28 sessions,
/// 12 walking + 16 other, HR on all 28, calories on 22 — the
/// 0.13-kcal session's figure rounds to 0 and is missing under
/// the zero rule). The dump's per-session energy is the TOTAL
/// figure, so it lands in kcalTotal.
List<WorkoutSession> founderFixture() => [
      _s(1790119667000, 1790121729000, 79,
          hrAvg: 85, hrMax: 119, hcId: '4d2f8f09-b265-37f3-8ac3-581fd8d98ee6'),
      _s(1790469537000, 1790470722000, 79,
          hrAvg: 109, hrMax: 152, hcId: '80ffd5db-66dd-3a02-a148-f991a6ba13b2'),
      _s(1790623591000, 1790625374000, 79,
          hrAvg: 141, hrMax: 183, hcId: 'ee65c703-bd73-33a3-8a17-62fb3ee2aeca'),
      _s(1790634712000, 1790637143000, 79,
          hrAvg: 94, hrMax: 116, hcId: '4ded8d23-be25-35cb-b2fa-fbd1f566ed1f'),
      _s(1790711377000, 1790713120000, 79,
          kcalTotal: 62,
          hrAvg: 104,
          hrMax: 132,
          hcId: 'f56acac8-1b58-3ccc-8673-934f76c1db3b'),
      _s(1791837543000, 1791838541000, 79,
          kcalTotal: 34,
          hrAvg: 118,
          hrMax: 137,
          hcId: '1b762835-6bd1-3440-9a99-a9c3b50d8e35'),
      _s(1791937895000, 1791938410000, 0,
          kcalTotal: 0,
          hrAvg: 120,
          hrMax: 144,
          hcId: '763691f2-5fcd-3b26-b79b-7fe20340b0c3'),
      _s(1792028895000, 1792031216000, 79,
          kcalTotal: 113,
          hrAvg: 115,
          hrMax: 161,
          hcId: '7d34f04a-1f3b-32b5-8321-59a0843717b5'),
      _s(1792031484000, 1792033182000, 79,
          kcalTotal: 78,
          hrAvg: 144,
          hrMax: 172,
          hcId: '62bbbce0-cd6f-3eaa-972f-912c92576344'),
      _s(1792034144000, 1792035052000, 79,
          kcalTotal: 33,
          hrAvg: 122,
          hrMax: 144,
          hcId: 'e1d936ad-7c87-3cbf-81d7-950564a83352'),
      _s(1792683765000, 1792684490000, 0,
          hrAvg: 159, hrMax: 184, hcId: '532205dc-ffd8-3ff4-bb99-850441d557b3'),
      _s(1792723356000, 1792726015000, 79,
          kcalTotal: 80,
          hrAvg: 96,
          hrMax: 127,
          hcId: '75f99b31-e5e1-3694-854d-219b5d7febbe'),
      _s(1793225280000, 1793229512000, 79,
          kcalTotal: 42,
          hrAvg: 99,
          hrMax: 135,
          hcId: '6e42c71c-bcb0-35a4-a5f6-d1e8dfe502c5'),
      _s(1793668758000, 1793669448000, 0,
          kcalTotal: 13,
          hrAvg: 103,
          hrMax: 141,
          hcId: 'fa79d3cd-9704-32c6-827f-fc18336a71d9'),
      _s(1793755146000, 1793756656000, 0,
          kcalTotal: 14,
          hrAvg: 112,
          hrMax: 171,
          hcId: 'e643edae-b917-3565-9d18-b28fa67e2b63'),
      _s(1793758094000, 1793759482000, 0,
          kcalTotal: 3,
          hrAvg: 102,
          hrMax: 145,
          hcId: '8a6b73ba-76ae-34b3-9869-6f1806f053f7'),
      _s(1793838128000, 1793840093000, 0,
          kcalTotal: 19,
          hrAvg: 117,
          hrMax: 146,
          hcId: '037d104e-c95e-368b-874b-3902818f1971'),
      _s(1793927606000, 1793928728000, 0,
          kcalTotal: 6,
          hrAvg: 137,
          hrMax: 199,
          hcId: '84608917-aaeb-38ec-b0d1-e81734ff2de6'),
      _s(1794077662000, 1794078665000, 0,
          kcalTotal: 23,
          hrAvg: 100,
          hrMax: 124,
          hcId: 'fe6eaedf-3c77-344b-868a-f613167bd86f'),
      _s(1794079476000, 1794080641000, 0,
          kcalTotal: 42,
          hrAvg: 99,
          hrMax: 116,
          hcId: 'b1f89849-88fc-3a1c-a34c-a643087a036d'),
      _s(1794084313000, 1794085388000, 0,
          kcalTotal: 50,
          hrAvg: 110,
          hrMax: 125,
          hcId: '9c91fc2f-988f-351f-9c15-852402550ef3'),
      _s(1794088347000, 1794091196000, 79,
          kcalTotal: 40,
          hrAvg: 92,
          hrMax: 112,
          hcId: '259c94ea-6285-31f4-a549-07235a35e560'),
      _s(1794096748000, 1794098918000, 0,
          kcalTotal: 68,
          hrAvg: 105,
          hrMax: 139,
          hcId: '161ee0fd-195c-309e-80ef-4d1df5bfde21'),
      _s(1794160615000, 1794161403000, 0,
          kcalTotal: 10,
          hrAvg: 112,
          hrMax: 149,
          hcId: '8fceec27-ffb2-35a7-8340-c991dc8a07da'),
      _s(1794276447000, 1794277510000, 0,
          kcalTotal: 8,
          hrAvg: 105,
          hrMax: 137,
          hcId: 'f2dad8c8-eb2b-31e5-a05a-a7db3ac80b44'),
      _s(1794441448000, 1794444825000, 0,
          kcalTotal: 9,
          hrAvg: 121,
          hrMax: 163,
          hcId: '3e9b68af-78d2-353b-9dd9-d3a10329ed83'),
      _s(1795553884000, 1795555628000, 0,
          kcalTotal: 14,
          hrAvg: 107,
          hrMax: 126,
          hcId: 'd529b155-aaa8-3ef8-b26b-5e2dc306fdae'),
      _s(1795749682000, 1795751328000, 0,
          kcalTotal: 6,
          hrAvg: 104,
          hrMax: 133,
          hcId: 'c96973f6-b8e5-3cc7-8ba6-4b6ae130f819'),
    ];

const _exerciseCat = QuickLogCategory(
  id: '5',
  name: 'Exercise',
  icon: 'circle',
  colorHex: '#4ECDC4',
  isDefault: false,
  sortOrder: 2,
);
const _generalCat = QuickLogCategory(
  id: '7',
  name: 'General',
  icon: 'circle',
  colorHex: '#CCCCCC',
  isDefault: true,
  sortOrder: 0,
);

/// One harness per case: real WorkoutSyncStore (test instance)
/// and the real LogEntryOutbox singleton, both over in-memory
/// fake disks; every other touch is a closure over mutable
/// fields the case arranges.
class _Harness {
  final storeDisk = <String, String>{};
  final outboxDisk = <String, String>{};
  late final WorkoutSyncStore store;
  late final LogEntryOutbox outbox;

  HcReadOutcome<List<WorkoutSession>> Function(int)? readByWindow;
  List<QuickLogEntry> pulled = [];
  List<QuickLogCategory>? categories = const [_exerciseCat, _generalCat];
  HcReadOutcome<List<WorkoutSession>> outcome =
      const HcReadOutcome(value: []);
  Set<String> granted = const {kReadExercisePermission};
  bool grantedThrows = false;
  HcAvailability probeResult = fakeHcSnapshot();
  int nowMsValue = 999000;

  // ROUND 3 throw injection (1-based call indices; null = never).
  int? throwOnAllocateCall;
  bool throwOnEveryAllocate = false;
  int? throwOnStageCall;
  int? stageFalseOnCall;
  Object? readRichError;

  int readCalls = 0;
  int storeWrites = 0;
  final readWindows = <int>[];
  int allocateCalls = 0;
  int stageCalls = 0;
  int flushCalls = 0;

  Future<void> init() async {
    store = WorkoutSyncStore.testInstance();
    store.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async { storeWrites++; storeDisk[k] = v; },
      delete: (k) async => storeDisk.remove(k),
    );
    await store.warmFromDisk(currentEmail: _owner);
    outbox = LogEntryOutbox.instance;
    outbox.debugReset();
    _wireOutboxDisk();
  }

  void _wireOutboxDisk() {
    outbox.debugSetStore(
      read: (k) async => outboxDisk[k],
      write: (k, v) async => outboxDisk[k] = v,
      delete: (k) async => outboxDisk.remove(k),
    );
  }

  /// Simulates the staged records' push landing (the queue
  /// drains; the pull becomes the merged truth).
  void simulatePushLanded() {
    outbox.debugReset();
    _wireOutboxDisk();
  }

  WorkoutSyncService service({
    Future<void> Function()? askWorkoutPermissions,
    Future<List<List<double>>?> Function(String)? readRoute,
    Future<({String owner, int generation})?> Function()? captureAccount,
    bool incremental = false,
  }) => WorkoutSyncService.withDeps(
        askWorkoutPermissions: askWorkoutPermissions,
        readRoute: readRoute,
        captureAccount: captureAccount,
        incrementalReads: incremental,
        store: store,
        outbox: outbox,
        probe: () async => probeResult,
        grantedPermissions: () async {
          if (grantedThrows) throw StateError('grant read failed');
          return granted;
        },
        readRich: (days) async {
          readCalls++;
          readWindows.add(days);
          if (!incremental) expect(days, WorkoutSyncService.readWindowDays);
          final err = readRichError;
          if (err != null) throw err;
          return readByWindow?.call(days) ?? outcome;
        },
        fetchEntries: () async => pulled,
        fetchCategories: () async => categories,
        allocateId: () async {
          allocateCalls++;
          if (throwOnEveryAllocate ||
              throwOnAllocateCall == allocateCalls) {
            throw StateError('injected allocate failure');
          }
          return outbox.allocateEntryId(ownerEmail: _owner);
        },
        stageEntry: (entry) async {
          stageCalls++;
          if (throwOnStageCall == stageCalls) {
            throw StateError('injected stage failure');
          }
          if (stageFalseOnCall == stageCalls) return false;
          return outbox.stage(entry, serverKnown: false, ownerEmail: _owner);
        },
        flushOutbox: () async {
          flushCalls++;
        },
        nowMs: () => nowMsValue,
      );

  List<QuickLogEntry> get stagedEntries => outbox.entries;
}

/// A channel whose invoke throws [error] directly (ROUND 3):
/// stands in for a Dart-origin failure on the channel call —
/// the throw the rich read's generic catch must convert into a
/// failed outcome.
class _ThrowingChannel extends MethodChannel {
  _ThrowingChannel(this.error) : super(HealthConnectService.channelName);

  final Object error;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    throw error;
  }
}

void main() {
  group('Runs connection and selected route', () {
    test('partial history does not become the full checkpoint; then 21 days', () async {
      final h = _Harness();
      await h.init();
      final svc = h.service(incremental: true);
      h.granted = const {kReadExercisePermission, 'android.permission.health.READ_HEALTH_DATA_HISTORY'};
      h.outcome = const HcReadOutcome(value: [], partialCode: 'TEST_PARTIAL');
      expect(await svc.refreshRuns(), isTrue);
      expect(h.store.lastFullBackfillMs, isNull);
      h.nowMsValue++;
      h.outcome = const HcReadOutcome(value: []);
      expect(await svc.refreshRuns(), isTrue);
      expect(h.store.lastFullBackfillMs, h.nowMsValue);
      h.nowMsValue++;
      expect(await svc.refreshRuns(), isTrue);
      h.nowMsValue += const Duration(days: 7).inMilliseconds;
      expect(await svc.refreshRuns(), isTrue);
      expect(h.readWindows, [400, 400, 21, 400]);
    });

    test('restricted history retries recent and never claims complete history', () async {
      final h = _Harness();
      await h.init();
      h.readByWindow = (days) => days == 400
          ? const HcReadOutcome(value: [], errorCode: 'TEST_HISTORY_RESTRICTED')
          : const HcReadOutcome(value: []);
      final svc = h.service(incremental: true);
      expect(await svc.refreshRuns(), isTrue);
      expect(h.readWindows, [400, 21]);
      expect(h.store.lastFullBackfillMs, isNull);
      expect(h.store.lastRun?.historyAccess, isFalse);
      expect(h.store.lastRun?.recentFallback, isTrue);
      expect(h.store.lastBroadAttemptMs, h.nowMsValue);
      h.nowMsValue++;
      expect(await svc.refreshRuns(), isTrue);
      expect(h.readWindows, [400, 21, 21]);
    });

    test('durable link and summary use one workout data write', () async {
      final h = _Harness();
      await h.init();
      await h.outbox.load(ownerEmail: _owner);
      h.outcome = HcReadOutcome(value: [_s(120000, 240000, 79, hcId: 'batch-test')]);
      final baseline = h.storeWrites;
      expect(await h.service().refreshRuns(), isTrue);
      expect(h.store.links, hasLength(1));
      expect(h.store.summaries, hasLength(1));
      // One link+summary, one checkpoint, one diagnostic.
      expect(h.storeWrites - baseline, 3);
    });

    test('a joined refresh has one completion notification', () async {
      final h = _Harness();
      await h.init();
      final svc = h.service();
      var notified = 0;
      svc.changes.addListener(() => notified++);
      final first = svc.syncAfterCapture();
      final joined = svc.refreshRuns();
      expect(joined, same(first));
      expect(await joined, true);
      expect(notified, 1);
      expect(h.readCalls, 1);
    });
    test('walking keeps recorded distance and does not convert time to distance', () {
      final missing = WorkoutSession.tryParse({
        'startMs': 0, 'endMs': 600000, 'exerciseType': 79,
        'distanceStatus': 'notShared',
      })!;
      final saved = WorkoutSessionSummary.fromSession(missing, entryId: 'walking',
          origin: WorkoutLinkOrigin.synced);
      expect(saved.distanceMeters, isNull);
      expect(WorkoutSessionSummary.fromJson(saved.toJson())?.distanceStatus,
          WorkoutDistanceStatus.notShared);
      final measured = WorkoutSession.tryParse({
        'startMs': 0, 'endMs': 600000, 'exerciseType': 79, 'distanceMeters': 870.5,
      })!;
      final enriched = saved.withSessionEnrichment(measured);
      expect(enriched.distanceMeters, 870.5);
      expect(enriched.distanceStatus, isNull);
      final laterMissing = enriched.withSessionEnrichment(missing);
      expect(laterMissing.distanceMeters, 870.5);
      expect(laterMissing.distanceStatus, isNull);
    });

    test('missing metrics stay absent and recorded zero ascent survives', () {
      final run = WorkoutSession.tryParse({
        'startMs': 0,
        'endMs': 600000,
        'distanceMeters': double.nan,
        'elevationGainM': 0,
      })!;
      final summary = WorkoutSessionSummary.fromSession(
        run, entryId: 'run1', origin: WorkoutLinkOrigin.synced,
      );
      final roundTrip = WorkoutSessionSummary.fromJson(summary.toJson())!;
      expect(roundTrip.distanceMeters, isNull);
      expect(roundTrip.paceSecPerMile, isNull);
      expect(roundTrip.elevationGainM, 0);
      expect(summary.toJson(), isNot(contains('route')));
    });

    test('bridge only sends a selected record ID and filters invalid points', () async {
      final calls = <MethodCall>[];
      const channel = MethodChannel(HealthConnectService.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'requestWorkoutPermissions') return <String>[];
        return [
          [1.0, 2.0],
          [double.infinity, 90.0],
          [4.0, 280.0],
          [5.0, 6.0],
        ];
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      final service = HealthConnectService();
      await service.requestWorkoutPermissions();
      expect(await service.readExerciseRoute('chosen-id'), [
        [1.0, 2.0],
        [5.0, 6.0],
      ]);
      expect(calls.map((call) => call.method), [
        'requestWorkoutPermissions',
        'readExerciseRoute',
      ]);
      expect(calls.last.arguments, {'recordId': 'chosen-id'});
    });
    test('permission status is based on live grants, not launcher result', () async {
      final h = _Harness();
      await h.init();
      h.granted = {};
      final svc = h.service(askWorkoutPermissions: () async {
        h.granted = {kReadExercisePermission};
      });
      expect(await svc.connectionStatus(), WorkoutConnectionStatus.permissionNeeded);
      expect(await svc.requestWorkoutPermissions(), WorkoutConnectionStatus.connected);
      h.grantedThrows = true;
      expect(await svc.connectionStatus(), WorkoutConnectionStatus.unknown);
      expect(h.readCalls, 0);
    });

    test('linked metrics enrich locally without writing into History', () async {
      final h = _Harness();
      await h.init();
      const run = WorkoutSession(
        startMs: 0, endMs: 600000, exerciseType: 56, hcId: 'run1',
        distanceMeters: 1609.344, elevationGainM: 0,
      );
      await h.store.recordLink(
        key: run.dedupKey, entryId: 'entry1', state: WorkoutLinkState.linked,
        origin: WorkoutLinkOrigin.synced, hcId: 'run1',
      );
      h.outcome = const HcReadOutcome(value: [run]);
      expect(await h.service().refreshRuns(), isTrue);
      final summary = h.store.summaryForKey(run.dedupKey)!;
      expect(summary.distanceMeters, 1609.344);
      expect(summary.paceSecPerMile, closeTo(600, 0.001));
      expect(summary.elevationGainM, 0);
      expect(h.stageCalls, 0);
    });

    test('route belongs to the live joined record and auth epoch', () async {
      final h = _Harness();
      await h.init();
      await h.store.recordLink(
        key: 'hc:run1', entryId: 'entry1', state: WorkoutLinkState.linked,
        origin: WorkoutLinkOrigin.synced, hcId: 'run1',
      );
      const summary = WorkoutSessionSummary(
        exerciseType: 56, startMs: 0, endMs: 60, entryId: 'entry1',
        origin: WorkoutLinkOrigin.synced,
      );
      await h.store.recordSummary('hc:run1', summary);
      var generation = 1;
      var routeCalls = 0;
      final route = Completer<List<List<double>>?>();
      final requested = Completer<void>();
      final svc = h.service(
        captureAccount: () async => (owner: _owner, generation: generation),
        readRoute: (id) {
          expect(id, 'run1');
          routeCalls++;
          requested.complete();
          return route.future;
        },
      );
      expect(await svc.readRunRoute(const WorkoutSessionSummary(
        exerciseType: 56, startMs: 0, endMs: 60, entryId: 'other',
        origin: WorkoutLinkOrigin.synced,
      )), isNull);
      final running = svc.readRunRoute(h.store.summaryForKey('hc:run1')!);
      await requested.future;
      generation++;
      route.complete(const [[1, 2], [3, 4]]);
      expect(await running, isNull);
      expect(routeCalls, 1);
      expect(h.storeDisk.toString(), isNot(contains('[1, 2]')));
    });
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  group('dedup over the founder fixture (28 sessions)', () {
    test('first run creates exactly 28; second run creates 0', () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: founderFixture());
      final svc = h.service();

      expect(await svc.syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(28));
      expect(h.allocateCalls, 28);
      expect(h.stageCalls, 28);
      expect(h.flushCalls, 1); // one flush per run
      expect(h.store.links, hasLength(28));
      expect(h.store.lastSyncMs, h.nowMsValue);

      // Shape pins: 12 Walking + 16 Workout bodies.
      final bodies = h.stagedEntries.map((e) => e.body).toList();
      expect(bodies.where((b) => b.startsWith('Walking · ')), hasLength(12));
      expect(bodies.where((b) => b.startsWith('Workout · ')), hasLength(16));
      for (final e in h.stagedEntries) {
        expect(e.chips, 'Workout, Health Connect');
        expect(e.categoryId, '5'); // Exercise chain head
      }
      // Session 1: 34.37 min wall → 34; no calories in the dump.
      final first = h.stagedEntries
          .firstWhere((e) => e.timestamp == 1790119667000);
      expect(first.body, 'Walking · 34 min');
      expect(first.manualText, 'avg HR 85 · max HR 119');
      // Session 5 (JUNO-STRINGS row b): total-only calories get
      // the total label, never a bare figure.
      final fifth = h.stagedEntries
          .firstWhere((e) => e.timestamp == 1790711377000);
      expect(fifth.body, 'Walking · 29 min');
      expect(fifth.manualText,
          'Total 62 kcal (incl. rest) · avg HR 104 · max HR 132');
      // The 0.13-kcal session: the figure rounds to 0 = missing.
      final zeroKcal = h.stagedEntries
          .firstWhere((e) => e.timestamp == 1791937895000);
      expect(zeroKcal.body, 'Workout · 9 min');
      expect(zeroKcal.manualText, 'avg HR 120 · max HR 144');

      // Second run over the same read: nothing new.
      expect(await svc.syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(28));
      expect(h.allocateCalls, 28);
      expect(h.stageCalls, 28);
      expect(h.flushCalls, 1);
    });

    test('tombstoned session reappearing in the read creates 0',
        () async {
      final h = _Harness();
      await h.init();
      final session = founderFixture().first;
      h.outcome = HcReadOutcome(value: [session]);
      final svc = h.service();
      expect(await svc.syncAfterCapture(), isTrue);
      final entryId = h.stagedEntries.single.id;

      // The History delete hook's store effect.
      final prior = await h.store.tombstoneForEntry(entryId);
      expect(prior, isNotNull);

      expect(await svc.syncAfterCapture(), isTrue);
      expect(h.allocateCalls, 1);
      expect(h.stageCalls, 1);
      expect(h.store.linkForKey(session.dedupKey)!.state,
          WorkoutLinkState.tombstoned);
    });
  });

  group('merge rule (DESIGN §4)', () {
    final t0 = DateTime(2026, 11, 20, 9).millisecondsSinceEpoch;
    WorkoutSession walk() =>
        _s(t0, t0 + 30 * 60000, 79, hrAvg: 100, hrMax: 130, hcId: 'walk-1');
    QuickLogEntry manualAt(int ts, {String chips = 'Workout'}) =>
        QuickLogEntry(
          id: '900',
          categoryId: '7',
          body: 'Legs workout',
          chips: chips,
          manualText: '',
          timestamp: ts,
        );

    test('manual Workout entry inside the window → link, 0 new',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [manualAt(t0 + 5 * 60000)];
      h.outcome = HcReadOutcome(value: [walk()]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 0);
      final link = h.store.linkForKey('hc:walk-1');
      expect(link!.state, WorkoutLinkState.adopted);
      expect(link.origin, WorkoutLinkOrigin.manual);
      expect(link.entryId, '900');
    });

    test('manual Workout entry exactly at start − 10 min → adopted',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [manualAt(t0 - 10 * 60000)];
      h.outcome = HcReadOutcome(value: [walk()]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 0);
      expect(h.store.linkForKey('hc:walk-1')!.state,
          WorkoutLinkState.adopted);
    });

    test('manual Workout entry 11 min before start → no match, 1 new',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [manualAt(t0 - 11 * 60000)];
      h.outcome = HcReadOutcome(value: [walk()]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 1);
      expect(h.store.linkForKey('hc:walk-1')!.state,
          WorkoutLinkState.linked);
    });

    test('non-workout entry inside the window does not suppress',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [manualAt(t0 + 5 * 60000, chips: '')];
      h.outcome = HcReadOutcome(value: [walk()]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 1);
    });

    test('nearest manual candidate wins', () async {
      final h = _Harness();
      await h.init();
      h.pulled = [
        manualAt(t0 + 20 * 60000),
        const QuickLogEntry(
          id: '901',
          categoryId: '7',
          body: 'Morning walk',
          chips: 'Workout',
          manualText: '',
          timestamp: 0, // replaced below
        ),
      ];
      // Rebuild the near candidate with its real timestamp.
      h.pulled[1] = QuickLogEntry(
        id: '901',
        categoryId: '7',
        body: 'Morning walk',
        chips: 'Workout',
        manualText: '',
        timestamp: t0 + 2 * 60000,
      );
      h.outcome = HcReadOutcome(value: [walk()]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.store.linkForKey('hc:walk-1')!.entryId, '901');
    });

    test('two sessions the same day → 2 new', () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: [
        _s(t0, t0 + 20 * 60000, 79, hcId: 'day-1'),
        _s(t0 + 3 * 3600000, t0 + 3 * 3600000 + 25 * 60000, 0,
            hcId: 'day-2'),
      ]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 2);
      expect(h.store.links, hasLength(2));
    });

    test('staged-but-unlinked synced entry is adopted, 0 new',
        () async {
      final h = _Harness();
      await h.init();
      // A prior run staged this entry, then died before the link
      // write (§1.3 step 4 ordering).
      final stagedId =
          await h.outbox.allocateEntryId(ownerEmail: _owner);
      await h.outbox.stage(
        QuickLogEntry(
          id: stagedId,
          categoryId: '5',
          body: 'Walking · 30 min',
          chips: 'Workout, Health Connect',
          manualText: 'avg HR 100 · max HR 130',
          timestamp: t0,
        ),
        serverKnown: false,
        ownerEmail: _owner,
      );
      h.outcome = HcReadOutcome(value: [walk()]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.allocateCalls, 0);
      expect(h.stageCalls, 0);
      final link = h.store.linkForKey('hc:walk-1');
      expect(link!.state, WorkoutLinkState.adopted);
      expect(link.origin, WorkoutLinkOrigin.synced);
      expect(link.entryId, stagedId);
    });

    test('missing hcId → hashed tier-3 key, dedup on second run',
        () async {
      final h = _Harness();
      await h.init();
      final session = _s(t0, t0 + 30 * 60000, 79); // no ids at all
      final key = session.dedupKey;
      expect(key, startsWith('hc:fp:'));
      expect(key.length, 'hc:fp:'.length + 64);
      // The hashed key retains no readable session facts:
      // it is exactly 'hc:fp:' + the sha256 hex of the
      // canonical input (pkg|startMs|endMs|exerciseType),
      // pinned deterministically here. (Substring-absence
      // checks on a digest are probabilistic — about 22% of
      // hex digests contain any given digit pair by chance —
      // so they were never evidence about leakage; the
      // privacy property holds by construction.)
      expect(key.substring(6), matches(RegExp(r'^[0-9a-f]{64}$')));
      final fingerprint = sha256.convert(utf8.encode(
          '${session.dataOrigin}|${session.startMs}|${session.endMs}'
          '|${session.exerciseType}'));
      expect(key, 'hc:fp:$fingerprint');
      h.outcome = HcReadOutcome(value: [session]);
      final svc = h.service();
      expect(await svc.syncAfterCapture(), isTrue);
      expect(await svc.syncAfterCapture(), isTrue);
      expect(h.stageCalls, 1);
      expect(h.store.linkForKey(key), isNotNull);
    });

    test('clientRecordId tier keys hc:cr:<pkg>:<id>', () async {
      final h = _Harness();
      await h.init();
      final session = _s(t0, t0 + 30 * 60000, 79,
          clientRecordId: 'abc123', dataOrigin: 'com.example.app');
      expect(session.dedupKey, 'hc:cr:com.example.app:abc123');
      h.outcome = HcReadOutcome(value: [session]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.store.linkForKey('hc:cr:com.example.app:abc123'),
          isNotNull);
    });
  });

  group('field construction (DECISIONS 6 / JUNO-STRINGS §1.3)', () {
    WorkoutSession base({
      int? kcalActive,
      int? kcalTotal,
      int? hrAvg,
      int? hrMax,
      String? title,
    }) =>
        _s(1000000, 1000000 + 34 * 60000, 79,
            kcalActive: kcalActive,
            kcalTotal: kcalTotal,
            hrAvg: hrAvg,
            hrMax: hrMax,
            title: title,
            hcId: 'x');

    test('metrics line — the ruled combinations', () {
      // (a) active + avg + max
      expect(
        workoutMetricsLine(base(kcalActive: 62, hrAvg: 104, hrMax: 132)),
        '62 kcal · avg HR 104 · max HR 132',
      );
      // (b) total only + avg + max
      expect(
        workoutMetricsLine(base(kcalTotal: 62, hrAvg: 104, hrMax: 132)),
        'Total 62 kcal (incl. rest) · avg HR 104 · max HR 132',
      );
      // (c1) HR only, both
      expect(workoutMetricsLine(base(hrAvg: 104, hrMax: 132)),
          'avg HR 104 · max HR 132');
      // (c2) HR only, average only
      expect(workoutMetricsLine(base(hrAvg: 104)), 'avg HR 104');
      // (c3) HR only, maximum only
      expect(workoutMetricsLine(base(hrMax: 132)), 'max HR 132');
      // (c4) calories only, active
      expect(workoutMetricsLine(base(kcalActive: 62)), '62 kcal');
      // (c5) calories only, total
      expect(workoutMetricsLine(base(kcalTotal: 62)),
          'Total 62 kcal (incl. rest)');
      // (c6) title + full metrics (active) — title always first
      expect(
        workoutMetricsLine(base(
            title: 'Morning walk', kcalActive: 62, hrAvg: 104, hrMax: 132)),
        'Morning walk · 62 kcal · avg HR 104 · max HR 132',
      );
      // (c7) title + full metrics (total)
      expect(
        workoutMetricsLine(base(
            title: 'Morning walk', kcalTotal: 62, hrAvg: 104, hrMax: 132)),
        'Morning walk · Total 62 kcal (incl. rest) · avg HR 104 · max HR 132',
      );
      // (c8) title + HR only
      expect(
        workoutMetricsLine(base(title: 'Morning walk', hrAvg: 104, hrMax: 132)),
        'Morning walk · avg HR 104 · max HR 132',
      );
      // (c9) title only
      expect(workoutMetricsLine(base(title: 'Morning walk')), 'Morning walk');
      // (c10) nothing present
      expect(workoutMetricsLine(base()), '');
      // Both figures present: active wins, total never shown.
      expect(
        workoutMetricsLine(base(kcalActive: 62, kcalTotal: 90)),
        '62 kcal',
      );
      // Zeroes are missing data, never rendered parts.
      expect(
        workoutMetricsLine(base(kcalActive: 0, kcalTotal: 0, hrAvg: 0, hrMax: 0)),
        '',
      );
      // A whitespace-only title is no title.
      expect(workoutMetricsLine(base(title: '   ', hrAvg: 104)), 'avg HR 104');
      // The word "burned" appears in no variant.
      expect(
        workoutMetricsLine(base(kcalTotal: 62, hrAvg: 104, hrMax: 132)),
        isNot(contains('burn')),
      );
    });

    test('entry shape: body, chips, timestamp, category', () {
      final entry = buildSyncedWorkoutEntry(
        session: base(kcalActive: 62, hrAvg: 104, hrMax: 132),
        id: '581',
        categoryId: '5',
      );
      expect(entry.id, '581');
      expect(entry.body, 'Walking · 34 min');
      expect(entry.chips, 'Workout, Health Connect');
      expect(entry.timestamp, 1000000); // session startMs
      expect(entry.categoryId, '5');
      // Type labels: 79 → Walking, 0 → Workout, unknown → Workout.
      expect(
        buildSyncedWorkoutEntry(
          session: _s(0, 27 * 60000, 0, hcId: 'y'),
          id: '1',
          categoryId: '7',
        ).body,
        'Workout · 27 min',
      );
      expect(
        buildSyncedWorkoutEntry(
          session: _s(0, 27 * 60000, 999, hcId: 'z'),
          id: '1',
          categoryId: '7',
        ).body,
        'Workout · 27 min',
      );
      expect(workoutExerciseTypeLabel(70), 'Strength Training');
      expect(workoutExerciseTypeLabel(56), 'Running');
    });
  });

  group('permission tri-state (DESIGN §3.2)', () {
    test('granted → syncs', () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: [founderFixture().first]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 1);
    });

    test('verified denial → 0 creations, no store mutation', () async {
      final h = _Harness();
      await h.init();
      h.granted = const {}; // live set answered, READ_EXERCISE absent
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isFalse);
      expect(h.readCalls, 0);
      expect(h.stageCalls, 0);
      expect(h.store.links, isEmpty);
      expect(h.store.lastSyncMs, isNull);
    });

    test('grant read throws (unknown) → 0 creations, no denial claim',
        () async {
      final h = _Harness();
      await h.init();
      h.grantedThrows = true;
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isFalse);
      expect(h.readCalls, 0);
      expect(h.stageCalls, 0);
      expect(h.store.links, isEmpty);
    });

    test('probe unavailable → 0 creations', () async {
      final h = _Harness();
      await h.init();
      h.probeResult = fakeHcSnapshot(serviceAvailable: false);
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isFalse);
      expect(h.readCalls, 0);
      expect(h.stageCalls, 0);
    });

    test('probe grant layer unknown → 0 creations', () async {
      final h = _Harness();
      await h.init();
      h.probeResult = const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: null, // grant layer unknown
        bridgeErrorCode: 'TEST',
        stepsProbe: null,
        persistedConnected: false,
      );
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isFalse);
      expect(h.readCalls, 0);
      expect(h.stageCalls, 0);
    });
  });

  group('fail-closed reads (DESIGN §3.3)', () {
    test('whole-read error → 0 creations, lastSyncMs unstamped',
        () async {
      final h = _Harness();
      await h.init();
      h.outcome = const HcReadOutcome(
        value: [],
        errorCode: 'EXERCISE_SESSIONS_RICH_READ_FAILED',
      );
      expect(await h.service().syncAfterCapture(), isFalse);
      expect(h.stageCalls, 0);
      expect(h.store.links, isEmpty);
      expect(h.store.lastSyncMs, isNull);
    });

    test('empty success → 0 creations, lastSyncMs stamped', () async {
      final h = _Harness();
      await h.init();
      h.outcome = const HcReadOutcome(value: []);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 0);
      expect(h.store.lastSyncMs, h.nowMsValue);
    });

    test('partial enrichment → proceeds; missing fields stay missing',
        () async {
      final h = _Harness();
      await h.init();
      final session = founderFixture()[4]; // has kcalTotal + HR
      h.outcome = HcReadOutcome(
        value: [
          _s(session.startMs, session.endMs, session.exerciseType,
              hrAvg: session.hrAvg, hrMax: session.hrMax, hcId: session.hcId),
        ],
        partialCode: 'EXERCISE_SESSIONS_RICH_PARTIAL',
      );
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 1);
      // Calories failed to enrich this run: no calorie part, and
      // crucially no fabricated 0 — the HR parts still land.
      expect(h.stagedEntries.single.manualText, 'avg HR 104 · max HR 132');
      expect(h.store.lastSyncMs, h.nowMsValue);
    });

    test('failed categories pull aborts before creation', () async {
      final h = _Harness();
      await h.init();
      h.categories = null; // fetchLogCategoriesOrNull failure shape
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isFalse);
      expect(h.stageCalls, 0);
      expect(h.store.links, isEmpty);
      expect(h.store.lastSyncMs, isNull);
    });
  });

  group('create-only discipline', () {
    test('linked entry edited in the pull → re-run leaves it, creates 0',
        () async {
      final h = _Harness();
      await h.init();
      final session = founderFixture().first;
      h.outcome = HcReadOutcome(value: [session]);
      final svc = h.service();
      expect(await svc.syncAfterCapture(), isTrue);
      final created = h.stagedEntries.single;

      // The push lands; the user then edits the entry; the next
      // pull carries HIS version.
      h.simulatePushLanded();
      h.pulled = [created.copyWith(body: 'My morning walk, edited')];
      expect(await svc.syncAfterCapture(), isTrue);
      expect(h.allocateCalls, 1);
      expect(h.stageCalls, 1); // never re-staged over his edit
      expect(h.pulled.single.body, 'My morning walk, edited');
      expect(h.store.linkForKey(session.dedupKey)!.entryId, created.id);
    });

    test('concurrent calls join the in-flight run (single-flight)',
        () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: [founderFixture().first]);
      final svc = h.service();
      final a = svc.syncAfterCapture();
      final b = svc.syncAfterCapture();
      expect(identical(a, b), isTrue);
      expect(await a, isTrue);
      expect(await b, isTrue);
      expect(h.readCalls, 1);
      expect(h.stageCalls, 1);
    });
  });

  group('background-shape run (DESIGN §3.1)', () {
    test('service runs after an owner-bound warm of store + outbox',
        () async {
      // Mirrors DailyScoreBackgroundRunner: both stores warmed
      // owner-bound in the isolate BEFORE the service runs; no
      // foreground singleton state is involved (fresh store
      // instance, reset outbox over a fresh disk).
      final h = _Harness();
      await h.init(); // performs exactly those owner-bound warms
      h.outcome = HcReadOutcome(value: [founderFixture().first]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 1);
      expect(h.store.ownerEmail, _owner);
    });
  });

  group('per-session isolation + run record (ROUND 3)', () {
    List<WorkoutSession> fiveSessions() => [
          for (var i = 0; i < 5; i++)
            _s(1000000 + i * 3600000, 1000000 + i * 3600000 + 30 * 60000,
                79,
                hrAvg: 100, hrMax: 120, hcId: 'iso-$i'),
        ];

    test('poison session mid-list: skipped + counted, run completes',
        () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: fiveSessions());
      h.throwOnStageCall = 2;
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(4));
      expect(h.store.links, hasLength(4));
      // The skipped session holds NO link — next run retries it.
      expect(h.store.linkForKey('hc:iso-1'), isNull);
      final rec = h.store.lastRun!;
      expect(rec.stage, 'done');
      expect(rec.grantVerdict, 'granted');
      expect(rec.sessionsRead, 5);
      expect(rec.entriesCreated, 4);
      expect(rec.entriesAdopted, 0);
      expect(rec.sessionsSkipped, 1);
      expect(rec.abortCode, 'StateError');
      expect(h.store.lastSyncMs, h.nowMsValue);
    });

    test('poison FIRST session over the founder fixture: 27 created',
        () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: founderFixture());
      h.throwOnAllocateCall = 1;
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(27));
      expect(h.store.links, hasLength(27));
      final rec = h.store.lastRun!;
      expect(rec.stage, 'done');
      expect(rec.sessionsRead, 28);
      expect(rec.entriesCreated, 27);
      expect(rec.sessionsSkipped, 1);
      expect(rec.abortCode, 'StateError');
    });

    test('every allocate throws (outbox-unloaded shape): 0 created, '
        '5 skipped, stamped, no links', () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: fiveSessions());
      h.throwOnEveryAllocate = true;
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, isEmpty);
      expect(h.store.links, isEmpty); // next run retries all five
      expect(h.store.lastSyncMs, h.nowMsValue);
      final rec = h.store.lastRun!;
      expect(rec.stage, 'done');
      expect(rec.entriesCreated, 0);
      expect(rec.sessionsSkipped, 5);
      expect(rec.abortCode, 'StateError');
    });

    test('stageEntry false counts as a STAGE_FAILED skip (FM-6)',
        () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: fiveSessions().sublist(0, 3));
      h.stageFalseOnCall = 2;
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(2));
      expect(h.store.links, hasLength(2));
      final rec = h.store.lastRun!;
      expect(rec.entriesCreated, 2);
      expect(rec.sessionsSkipped, 1);
      expect(rec.abortCode, 'STAGE_FAILED');
    });

    test('enrichment-missing session imports with base data inside '
        'a partial outcome', () async {
      final h = _Harness();
      await h.init();
      final bare = _s(1000000, 1000000 + 30 * 60000, 79, hcId: 'bare-1');
      final rich = _s(2000000, 2000000 + 30 * 60000, 0,
          kcalActive: 50, hrAvg: 110, hrMax: 140, hcId: 'rich-1');
      h.outcome = HcReadOutcome(
        value: [bare, rich],
        partialCode: 'EXERCISE_SESSIONS_RICH_PARTIAL',
      );
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(2));
      final bareEntry =
          h.stagedEntries.firstWhere((e) => e.timestamp == 1000000);
      expect(bareEntry.body, 'Walking · 30 min');
      expect(bareEntry.manualText, '');
      final rec = h.store.lastRun!;
      expect(rec.readPartial, isTrue);
      expect(rec.entriesCreated, 2);
      expect(rec.sessionsSkipped, 0);
    });

    test('record matches a clean founder-fixture run', () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isTrue);
      final rec = h.store.lastRun!;
      expect(rec.stage, 'done');
      expect(rec.grantVerdict, 'granted');
      expect(rec.sessionsRead, 28);
      expect(rec.entriesCreated, 28);
      expect(rec.entriesAdopted, 0);
      expect(rec.sessionsSkipped, 0);
      expect(rec.readPartial, isFalse);
      expect(rec.abortCode, isNull);
      expect(rec.startedAtMs, h.nowMsValue);
      expect(rec.finishedAtMs, h.nowMsValue);
    });

    test('record matches the abort paths', () async {
      // Verified denial → gate/denied, no abort code.
      var h = _Harness();
      await h.init();
      h.granted = const {};
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isFalse);
      var rec = h.store.lastRun!;
      expect(rec.stage, 'gate');
      expect(rec.grantVerdict, 'denied');
      expect(rec.abortCode, isNull);
      expect(rec.sessionsRead, isNull);

      // Failed read → read stage + the bridge errorCode (FM-5).
      h = _Harness();
      await h.init();
      h.outcome = const HcReadOutcome(
        value: [],
        errorCode: 'EXERCISE_SESSIONS_RICH_READ_FAILED',
      );
      expect(await h.service().syncAfterCapture(), isFalse);
      rec = h.store.lastRun!;
      expect(rec.stage, 'read');
      expect(rec.grantVerdict, 'granted');
      expect(rec.abortCode, 'EXERCISE_SESSIONS_RICH_READ_FAILED');

      // Categories null → pull stage + fixed code.
      h = _Harness();
      await h.init();
      h.categories = null;
      h.outcome = HcReadOutcome(value: founderFixture());
      expect(await h.service().syncAfterCapture(), isFalse);
      rec = h.store.lastRun!;
      expect(rec.stage, 'pull');
      expect(rec.abortCode, 'CATEGORIES_UNAVAILABLE');
      expect(rec.sessionsRead, 28);

      // Probe unavailable → probe stage, verdict notChecked.
      h = _Harness();
      await h.init();
      h.probeResult = fakeHcSnapshot(serviceAvailable: false);
      expect(await h.service().syncAfterCapture(), isFalse);
      rec = h.store.lastRun!;
      expect(rec.stage, 'probe');
      expect(rec.grantVerdict, 'notChecked');

      // Probe grant layer unknown → probe stage, verdict unknown.
      h = _Harness();
      await h.init();
      h.probeResult = const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: null,
        bridgeErrorCode: 'TEST',
        stepsProbe: null,
        persistedConnected: false,
      );
      expect(await h.service().syncAfterCapture(), isFalse);
      rec = h.store.lastRun!;
      expect(rec.stage, 'probe');
      expect(rec.grantVerdict, 'unknown');

      // Grant read throws → gate stage, verdict unknown.
      h = _Harness();
      await h.init();
      h.grantedThrows = true;
      expect(await h.service().syncAfterCapture(), isFalse);
      rec = h.store.lastRun!;
      expect(rec.stage, 'gate');
      expect(rec.grantVerdict, 'unknown');
    });

    test('readRich closure throws (non-outcome) → failed run, '
        'record names the exception type', () async {
      final h = _Harness();
      await h.init();
      h.readRichError = TimeoutException('bridge stalled');
      expect(await h.service().syncAfterCapture(), isFalse);
      expect(h.stageCalls, 0);
      expect(h.store.lastSyncMs, isNull);
      final rec = h.store.lastRun!;
      expect(rec.stage, 'read');
      expect(rec.abortCode, 'TimeoutException');
    });

    test('adopted sessions count in entriesAdopted, not created',
        () async {
      final h = _Harness();
      await h.init();
      final t0 = DateTime(2026, 11, 20, 9).millisecondsSinceEpoch;
      h.pulled = [
        QuickLogEntry(
          id: '900',
          categoryId: '7',
          body: 'Legs workout',
          chips: 'Workout',
          manualText: '',
          timestamp: t0 + 5 * 60000,
        ),
      ];
      h.outcome = HcReadOutcome(value: [
        _s(t0, t0 + 30 * 60000, 79,
            hrAvg: 100, hrMax: 130, hcId: 'adopt-1'),
      ]);
      expect(await h.service().syncAfterCapture(), isTrue);
      final rec = h.store.lastRun!;
      expect(rec.stage, 'done');
      expect(rec.entriesAdopted, 1);
      expect(rec.entriesCreated, 0);
      expect(rec.sessionsSkipped, 0);
    });

    test('owner-unverified store: run aborts and records NOTHING',
        () async {
      // An unowned-but-populated blob warmed unbound: the
      // service must not write the record (persist would
      // re-stamp the unowned blob).
      final disk = <String, String>{
        WorkoutSyncStore.storageKey: jsonEncode({
          'ownerEmail': null,
          'links': {
            'hc:seed': {
              'state': 'linked',
              'entryId': 1,
              'origin': 'synced',
              'hcId': 'seed',
            },
          },
        }),
      };
      final store = WorkoutSyncStore.testInstance();
      store.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      final outbox = LogEntryOutbox.instance;
      outbox.debugReset();
      final svc = WorkoutSyncService.withDeps(
        store: store,
        outbox: outbox,
        probe: () async => fakeHcSnapshot(),
        grantedPermissions: () async => const {kReadExercisePermission},
        readRich: (days) async => const HcReadOutcome(value: []),
        fetchEntries: () async => const [],
        fetchCategories: () async => const [_exerciseCat, _generalCat],
        allocateId: () async => throw StateError('unreachable'),
        stageEntry: (e) async => throw StateError('unreachable'),
        flushOutbox: () async {},
        nowMs: () => 4242,
      );
      expect(await svc.syncAfterCapture(), isFalse);
      expect(store.lastRun, isNull);
      final blob = jsonDecode(disk[WorkoutSyncStore.storageKey]!)
          as Map<String, dynamic>;
      expect(blob.containsKey('lastRun'), isFalse);
    });
  });

  group('enrichment repair pass (ROUND 4, DIAGNOSIS-ROUND4 §F2)', () {
    const t0 = 1000000;
    const targetLine =
        'Total 62 kcal (incl. rest) · avg HR 104 · max HR 132';

    WorkoutSession bare({String? title}) => _s(t0, t0 + 30 * 60000, 79,
        title: title, hcId: 'repair-1');
    WorkoutSession enriched({String? title}) => _s(
        t0, t0 + 30 * 60000, 79,
        title: title,
        kcalTotal: 62,
        hrAvg: 104,
        hrMax: 132,
        hcId: 'repair-1');

    /// Runs one bare creation, lands the push, and leaves the
    /// created entry in the pull — the founder's post-round-3
    /// production shape, ready for a second (repair) run.
    Future<({ _Harness h, QuickLogEntry created })> createdBare({
      String? title,
    }) async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: [bare(title: title)]);
      expect(await h.service().syncAfterCapture(), isTrue);
      final created = h.stagedEntries.single;
      h.simulatePushLanded();
      h.pulled = [created];
      return (h: h, created: created);
    }

    test('(a) eligible repair stages once with the full line, '
        'counts repaired not created', () async {
      final s = await createdBare();
      expect(s.created.manualText, '');
      s.h.outcome = HcReadOutcome(value: [enriched()]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      expect(s.h.stageCalls, 2); // 1 create + 1 repair
      expect(s.h.allocateCalls, 1); // a repair never allocates
      expect(s.h.flushCalls, 2); // flush on repairedAny
      final repaired = s.h.stagedEntries.single;
      expect(repaired.id, s.created.id);
      expect(repaired.body, s.created.body); // body untouched
      expect(repaired.manualText, targetLine);
      final rec = s.h.store.lastRun!;
      expect(rec.entriesRepaired, 1);
      expect(rec.entriesCreated, 0);
      expect(rec.sessionsSkipped, 0);
      // Link unchanged.
      final link = s.h.store.linkForKey('hc:repair-1')!;
      expect(link.state, WorkoutLinkState.linked);
      expect(link.origin, WorkoutLinkOrigin.synced);
      expect(link.entryId, s.created.id);
    });

    test('(a2) bare-title shape repairs to title + metrics', () async {
      final s = await createdBare(title: 'Activity');
      expect(s.created.manualText, 'Activity');
      s.h.outcome = HcReadOutcome(value: [enriched(title: 'Activity')]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      expect(s.h.stagedEntries.single.manualText,
          'Activity · $targetLine');
      expect(s.h.store.lastRun!.entriesRepaired, 1);
    });

    test('(b) hand-edited manualText is untouched', () async {
      final s = await createdBare();
      s.h.pulled = [s.created.copyWith(manualText: 'my own note')];
      s.h.outcome = HcReadOutcome(value: [enriched()]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      expect(s.h.stageCalls, 1); // create only
      expect(s.h.stagedEntries, isEmpty);
      expect(s.h.store.lastRun!.entriesRepaired, 0);
    });

    test('(c) adopted / manual-origin links are never repaired',
        () async {
      for (final (state, origin) in [
        (WorkoutLinkState.adopted, WorkoutLinkOrigin.manual),
        (WorkoutLinkState.adopted, WorkoutLinkOrigin.synced),
        (WorkoutLinkState.linked, WorkoutLinkOrigin.manual),
      ]) {
        final h = _Harness();
        await h.init();
        await h.store.recordLink(
          key: 'hc:repair-1',
          entryId: '900',
          state: state,
          origin: origin,
          hcId: 'repair-1',
        );
        h.pulled = [
          const QuickLogEntry(
            id: '900',
            categoryId: '7',
            body: 'Legs workout',
            chips: 'Workout',
            manualText: '',
            timestamp: t0,
          ),
        ];
        h.outcome = HcReadOutcome(value: [enriched()]);
        expect(await h.service().syncAfterCapture(), isTrue);
        expect(h.stageCalls, 0, reason: '$state/$origin');
        expect(h.allocateCalls, 0);
        expect(h.store.lastRun!.entriesRepaired, 0);
      }
    });

    test('(d) tombstoned link: untouched, 0 created, 0 repaired',
        () async {
      final s = await createdBare();
      await s.h.store.tombstoneForEntry(s.created.id);
      s.h.pulled = []; // the deleted entry is gone from the pull
      s.h.outcome = HcReadOutcome(value: [enriched()]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      expect(s.h.stageCalls, 1);
      expect(s.h.allocateCalls, 1);
      expect(s.h.stagedEntries, isEmpty);
      final rec = s.h.store.lastRun!;
      expect(rec.entriesCreated, 0);
      expect(rec.entriesRepaired, 0);
      expect(s.h.store.linkForKey('hc:repair-1')!.state,
          WorkoutLinkState.tombstoned);
    });

    test('(e) linked entry absent from the pull: nothing staged, '
        'nothing created', () async {
      final s = await createdBare();
      s.h.pulled = []; // link lives, entry missing from the pull
      s.h.outcome = HcReadOutcome(value: [enriched()]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      expect(s.h.stageCalls, 1);
      expect(s.h.allocateCalls, 1);
      expect(s.h.stagedEntries, isEmpty);
      expect(s.h.store.lastRun!.entriesRepaired, 0);
      expect(s.h.store.linkForKey('hc:repair-1')!.state,
          WorkoutLinkState.linked);
    });

    test('(f) session still metric-free: no stage', () async {
      final s = await createdBare();
      s.h.outcome = HcReadOutcome(value: [bare()]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      expect(s.h.stageCalls, 1);
      expect(s.h.stagedEntries, isEmpty);
      expect(s.h.store.lastRun!.entriesRepaired, 0);
    });

    test('(g) entry already at target: no stage', () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: [enriched()]);
      expect(await h.service().syncAfterCapture(), isTrue);
      final created = h.stagedEntries.single;
      expect(created.manualText, targetLine);
      h.simulatePushLanded();
      h.pulled = [created];
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 1);
      expect(h.store.lastRun!.entriesRepaired, 0);
    });

    test('(h) repair stage false: counted skip, link unchanged',
        () async {
      final s = await createdBare();
      s.h.stageFalseOnCall = 2; // the repair stage is call #2
      s.h.outcome = HcReadOutcome(value: [enriched()]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      final rec = s.h.store.lastRun!;
      expect(rec.entriesRepaired, 0);
      expect(rec.sessionsSkipped, 1);
      expect(rec.abortCode, 'STAGE_FAILED');
      final link = s.h.store.linkForKey('hc:repair-1')!;
      expect(link.state, WorkoutLinkState.linked);
      expect(link.entryId, s.created.id);
    });

    test('(h2) repair stage throws: counted skip, link unchanged, '
        'next run retries', () async {
      final s = await createdBare();
      s.h.throwOnStageCall = 2;
      s.h.outcome = HcReadOutcome(value: [enriched()]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      var rec = s.h.store.lastRun!;
      expect(rec.entriesRepaired, 0);
      expect(rec.sessionsSkipped, 1);
      expect(rec.abortCode, 'StateError');
      // Next run (no injection) repairs it.
      expect(await s.h.service().syncAfterCapture(), isTrue);
      rec = s.h.store.lastRun!;
      expect(rec.entriesRepaired, 1);
      expect(s.h.stagedEntries.single.manualText, targetLine);
    });

    test('(i) body-edited entry (manualText cleared) is repaired '
        'under its edited body', () async {
      final s = await createdBare(title: 'Activity');
      // The History text edit (editedEntryText): the edited
      // combined text becomes the body, manualText clears to ''.
      s.h.pulled = [
        s.created.copyWith(body: 'My edited body', manualText: ''),
      ];
      s.h.outcome = HcReadOutcome(value: [enriched(title: 'Activity')]);
      expect(await s.h.service().syncAfterCapture(), isTrue);
      final repaired = s.h.stagedEntries.single;
      expect(repaired.body, 'My edited body'); // his body stands
      expect(repaired.manualText, 'Activity · $targetLine');
      expect(s.h.store.lastRun!.entriesRepaired, 1);
    });
  });

  group('founder-shape reproduction (ROUND 4 acceptance)', () {
    // 65 sessions shaped like the founder's production state:
    // titles in the server's pattern, enrichment null except the
    // FIRST session (the one window the aggregate seam landed).
    (int, int, int) groundTruth(int i) =>
        i == 0 ? (129, 127, 174) : (40 + i, 90 + i % 40, 115 + i % 40);

    List<WorkoutSession> shape65({required bool withEnrichment}) {
      final base = DateTime(2025, 11, 3, 17, 49).millisecondsSinceEpoch;
      const titles = <String?>[
        null,
        'Activity',
        'Strength Training',
        'Strength training',
      ];
      return [
        for (var i = 0; i < 65; i++)
          _s(
            base + i * 86400000,
            base + i * 86400000 + 30 * 60000,
            i.isEven ? 79 : 0,
            title: titles[i % 4],
            hcId: 'prod-$i',
            kcalTotal: (withEnrichment || i == 0)
                ? groundTruth(i).$1
                : null,
            hrAvg: (withEnrichment || i == 0) ? groundTruth(i).$2 : null,
            hrMax: (withEnrichment || i == 0) ? groundTruth(i).$3 : null,
          ),
      ];
    }

    test('bare 65 reproduce the server state; the enriched '
        're-run repairs 64 to the ruled metrics lines', () async {
      final h = _Harness();
      await h.init();
      h.outcome = HcReadOutcome(value: shape65(withEnrichment: false));
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(65));
      // Exactly 1 of 65 carries an HR/kcal part — the production
      // count query's shape, reproduced at the service seam.
      final withMetrics = h.stagedEntries
          .where((e) => e.manualText.contains('avg HR'))
          .toList();
      expect(withMetrics, hasLength(1));
      expect(withMetrics.single.manualText,
          'Total 129 kcal (incl. rest) · avg HR 127 · max HR 174');
      for (final e in h.stagedEntries) {
        if (e.manualText.contains('avg HR')) continue;
        // Title-only or empty — nothing else.
        expect(e.manualText.isEmpty || !e.manualText.contains('·'),
            isTrue,
            reason: e.manualText);
      }
      final created = h.stagedEntries.toList();
      h.simulatePushLanded();
      h.pulled = created;

      // The same sessions WITH ground-truth enrichment: the
      // repair pass lands the ruled lines on 64 entries (the
      // first is already at its target).
      final enrichedSessions = shape65(withEnrichment: true);
      h.outcome = HcReadOutcome(value: enrichedSessions);
      expect(await h.service().syncAfterCapture(), isTrue);
      final rec = h.store.lastRun!;
      expect(rec.entriesCreated, 0);
      expect(rec.entriesRepaired, 64);
      // Exactly 64 NEW stages in run 2 (65 creates + 64 repairs);
      // the first session was already at its target. (The outbox
      // also re-surfaces run 1's persisted records from disk, so
      // stagedEntries is not the repair count — stageCalls is.)
      expect(h.stageCalls, 65 + 64);
      expect(h.allocateCalls, 65);
      final byTs = {for (final s in enrichedSessions) s.startMs: s};
      for (final e in h.stagedEntries) {
        expect(e.manualText, workoutMetricsLine(byTs[e.timestamp]!));
        expect(e.manualText, contains('avg HR'));
      }
    });

    test('the enriched 65 create the ruled metrics lines '
        'directly', () async {
      final h = _Harness();
      await h.init();
      final sessions = shape65(withEnrichment: true);
      h.outcome = HcReadOutcome(value: sessions);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(65));
      final byTs = {for (final s in sessions) s.startMs: s};
      for (final e in h.stagedEntries) {
        expect(e.manualText, workoutMetricsLine(byTs[e.timestamp]!));
        expect(e.manualText, contains('avg HR'));
      }
      expect(h.store.lastRun!.entriesCreated, 65);
    });
  });

  group('rich read channel parse (health_connect_service)', () {
    const channel =
        MethodChannel(HealthConnectService.channelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    HealthConnectService svc() => HealthConnectService(channel: channel);

    Map<String, dynamic> row({
      Object? kcalActive = 62,
      Object? kcalTotal,
      Object? hrAvg = 104,
      Object? hrMax = 132,
    }) =>
        {
          'startMs': 1000000,
          'endMs': 3040000,
          'exerciseType': 79,
          'title': 'Morning walk',
          'notes': null,
          'hcId': 'uuid-1',
          'clientRecordId': null,
          'clientRecordVersion': 0,
          'dataOrigin': 'com.example.app',
          'lastModifiedMs': 2000000,
          'recordingMethod': 1,
          'startZoneOffsetSec': -21600,
          'endZoneOffsetSec': -21600,
          'kcalActive': kcalActive,
          'kcalTotal': kcalTotal,
          'hrAvg': hrAvg,
          'hrMax': hrMax,
        };

    test('bare list parses the full field set; 0 aggregates → null',
        () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'readExerciseSessionsRich');
        return [row(kcalActive: 0, hrAvg: 0)];
      });
      final outcome = await svc().readExerciseSessionsRich(400);
      expect(outcome.failed, isFalse);
      expect(outcome.partial, isFalse);
      final s = outcome.value.single;
      expect(s.startMs, 1000000);
      expect(s.endMs, 3040000);
      expect(s.exerciseType, 79);
      expect(s.typeLabel, 'Walking');
      expect(s.title, 'Morning walk');
      expect(s.hcId, 'uuid-1');
      expect(s.dataOrigin, 'com.example.app');
      expect(s.recordingMethod, 1);
      expect(s.startZoneOffsetSec, -21600);
      expect(s.kcalActive, isNull); // 0 = missing (zero rule)
      expect(s.hrAvg, isNull);
      expect(s.hrMax, 132);
      expect(s.dedupKey, 'hc:uuid-1');
      expect(s.durationMinutes, 34);
    });

    test('partial envelope parses items + partial code, not a failure',
        () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        return {
          'items': [row()],
          'partialError': 'SecurityException',
        };
      });
      final outcome = await svc().readExerciseSessionsRich(400);
      expect(outcome.failed, isFalse);
      expect(outcome.partial, isTrue);
      expect(outcome.partialCode, 'EXERCISE_SESSIONS_RICH_PARTIAL');
      expect(outcome.value, hasLength(1));
      expect(outcome.value.single.kcalActive, 62);
    });

    test('whole-read PlatformException → error outcome, NOT a list',
        () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(
            code: 'EXERCISE_SESSIONS_RICH_READ_FAILED',
            message: 'Could not read exercise sessions.');
      });
      final outcome = await svc().readExerciseSessionsRich(400);
      expect(outcome.failed, isTrue);
      expect(outcome.errorCode, 'EXERCISE_SESSIONS_RICH_READ_FAILED');
      expect(outcome.value, isEmpty);
    });

    test('empty success is an empty list, not an error', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => []);
      final outcome = await svc().readExerciseSessionsRich(400);
      expect(outcome.failed, isFalse);
      expect(outcome.value, isEmpty);
    });

    test('non-Platform throw → failed outcome, errorCode UNEXPECTED '
        '(ROUND 3, FM-3)', () async {
      // The FM-3 shape is a throw that originates in DART (e.g. a
      // TimeoutException off a bounded channel call, a cast
      // error) — it reaches the read unwrapped. (A mock-HANDLER
      // throw cannot stand in for it: the test messenger rewraps
      // those as PlatformException with code 'error'.) A channel
      // whose invokeMethod throws directly is the faithful seam.
      final throwing = _ThrowingChannel(StateError('bridge exploded'));
      final outcome = await HealthConnectService(channel: throwing)
          .readExerciseSessionsRich(400);
      expect(outcome.failed, isTrue);
      expect(outcome.errorCode, 'UNEXPECTED');
      // Details carry the exception CLASS only, never the message.
      expect(outcome.errorDetails, 'StateError');
      expect(outcome.value, isEmpty);
    });
  });
}
