import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

import 'test_helpers.dart';

/// Workout dedup (Dec 8, 2026) — the CORE behavior pins, written
/// against base-tree APIs only so the match case fails-first on
/// the unmodified Push-Up View base: there, workout sync cannot
/// see a Push-Up entry (it carries neither the Workout chip nor
/// the synced marker), so an overlapping Health Connect session
/// mints a SECOND entry for the same workout — the founder's
/// duplicate. After the fix the session adopts the Push-Up
/// entry and creates nothing.
///
/// The three non-match shapes pin behavior that is already
/// correct on the base and must stay correct: a Push-Up entry
/// with no HC counterpart stands alone; an overlapping WALK is
/// a different workout and syncs as its own entry; Strength
/// sessions back-to-back with, or hours away from, the Push-Up
/// window never merge.

const _owner = 'a@example.com';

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

/// The Push-Up session: starts at [t0], the in-app timer ran
/// 400 s (sets of 5/5/5 with rests) → window [t0, t0 + 400 s].
const t0 = 1796600000000;
const _puSeconds = 400;

QuickLogEntry pushUpEntry({String id = 'pu1', int startMs = t0}) =>
    buildPushUpSessionEntry(
      id: id,
      categoryId: '5',
      payload: const PushUpSessionPayload(
        reps: 15,
        sets: [5, 5, 5],
        seconds: _puSeconds,
        mode: PushUpSessionMode.camera,
      ),
      timestampMs: startMs,
    );

WorkoutSession _s(int startMs, int endMs, int type, {String hcId = ''}) =>
    WorkoutSession(
      startMs: startMs,
      endMs: endMs,
      exerciseType: type,
      hcId: hcId,
      dataOrigin: 'com.fitbit.FitbitMobile',
    );

class _Harness {
  final storeDisk = <String, String>{};
  final outboxDisk = <String, String>{};
  late final WorkoutSyncStore store;
  late final LogEntryOutbox outbox;

  List<QuickLogEntry> pulled = [];
  List<QuickLogCategory>? categories = const [_exerciseCat, _generalCat];
  HcReadOutcome<List<WorkoutSession>> outcome =
      const HcReadOutcome(value: []);
  Set<String> granted = const {kReadExercisePermission};
  HcAvailability probeResult = fakeHcSnapshot();
  int nowMsValue = t0 + 3600000;

  int allocateCalls = 0;
  int stageCalls = 0;
  int flushCalls = 0;

  Future<void> init() async {
    store = WorkoutSyncStore.testInstance();
    store.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async => storeDisk[k] = v,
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

  WorkoutSyncService service() => WorkoutSyncService.withDeps(
        store: store,
        outbox: outbox,
        probe: () async => probeResult,
        grantedPermissions: () async => granted,
        readRich: (days) async => outcome,
        fetchEntries: () async => pulled,
        fetchCategories: () async => categories,
        allocateId: () async {
          allocateCalls++;
          return outbox.allocateEntryId(ownerEmail: _owner);
        },
        stageEntry: (entry) async {
          stageCalls++;
          return outbox.stage(entry, serverKnown: false, ownerEmail: _owner);
        },
        flushOutbox: () async {
          flushCalls++;
        },
        nowMs: () => nowMsValue,
      );

  List<QuickLogEntry> get stagedEntries => outbox.entries;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('push-up merge — the match', () {
    test(
        'overlapping Strength session adopts the Push-Up entry, '
        'creates nothing', () async {
      final h = _Harness();
      await h.init();
      h.pulled = [pushUpEntry()];
      // Fitbit's recognized window: starts 2 min before the
      // phone session, runs 22 min — overlaps the Push-Up
      // window on both sides.
      final session = _s(t0 - 120000, t0 + 1200000, 70, hcId: 'hc-1');
      h.outcome = HcReadOutcome(value: [session]);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, isEmpty,
          reason: 'no second entry may be created for the workout');
      expect(h.allocateCalls, 0);
      expect(h.store.links, hasLength(1));
      final link = h.store.linkForKey(session.dedupKey);
      expect(link, isNotNull);
      expect(link!.state, WorkoutLinkState.adopted);
      expect(link.origin, WorkoutLinkOrigin.manual);
      expect(link.entryId, 'pu1');
      expect(h.store.lastRun?.entriesAdopted, 1);
      expect(h.store.lastRun?.entriesCreated, 0);
    });

    test('second run is idempotent — no re-adoption, no creation',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [pushUpEntry()];
      final session = _s(t0 - 120000, t0 + 1200000, 70, hcId: 'hc-1');
      h.outcome = HcReadOutcome(value: [session]);
      final svc = h.service();

      expect(await svc.syncAfterCapture(), isTrue);
      expect(await svc.syncAfterCapture(), isTrue);
      expect(h.stagedEntries, isEmpty);
      expect(h.store.links, hasLength(1));
      expect(h.store.lastRun?.entriesAdopted, 0);
      expect(h.store.lastRun?.entriesCreated, 0);
    });
  });

  group('push-up merge — the three non-match shapes', () {
    test('Push-Up entry with no HC counterpart stands alone',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [pushUpEntry()];
      h.outcome = const HcReadOutcome(value: []);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, isEmpty);
      expect(h.store.links, isEmpty);
    });

    test(
        'an overlapping WALK is a different workout: it syncs '
        'its own entry and the Push-Up entry stays unlinked',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [pushUpEntry()];
      final walk = _s(t0 - 60000, t0 + 1800000, 79, hcId: 'hc-walk');
      h.outcome = HcReadOutcome(value: [walk]);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(1));
      expect(h.stagedEntries.single.body, startsWith('Walking · '));
      expect(h.store.linkForEntry('pu1'), isNull);
      final walkLink = h.store.linkForKey(walk.dedupKey);
      expect(walkLink?.entryId, h.stagedEntries.single.id);
    });

    test(
        'a Strength session starting after the Push-Up window '
        'ends (back-to-back) does not merge', () async {
      final h = _Harness();
      await h.init();
      h.pulled = [pushUpEntry()];
      // Push-Up window ends at t0 + 400 s; this session starts
      // 2 minutes later — a distinct second workout.
      final next = _s(
          t0 + _puSeconds * 1000 + 120000, t0 + 1800000, 70,
          hcId: 'hc-next');
      h.outcome = HcReadOutcome(value: [next]);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(1));
      expect(h.store.linkForEntry('pu1'), isNull);
    });

    test('a Strength session hours later does not merge', () async {
      final h = _Harness();
      await h.init();
      h.pulled = [pushUpEntry()];
      final later = _s(t0 + 3 * 3600000, t0 + 3 * 3600000 + 1500000,
          70,
          hcId: 'hc-later');
      h.outcome = HcReadOutcome(value: [later]);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedEntries, hasLength(1));
      expect(h.store.linkForEntry('pu1'), isNull);
    });
  });
}
