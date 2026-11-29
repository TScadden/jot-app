import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

import 'test_helpers.dart';

/// Runs tool tombstone consult (SPEC decision 3): when an
/// imported run's History entry is deleted, RunStore tombstones
/// its window; a LATER first HC sync of the same session must
/// not resurrect the entry. Sessions outside the tombstoned
/// window sync normally.

const _owner = 'a@example.com';
final _t0 = DateTime.parse('2026-11-20T14:00:00Z').millisecondsSinceEpoch;

WorkoutSession _session(int startMs, int endMs, {String hcId = 'hc-1'}) =>
    WorkoutSession(
      startMs: startMs,
      endMs: endMs,
      exerciseType: 56,
      hcId: hcId,
      hrAvg: 150,
      hrMax: 175,
    );

const _exerciseCat = QuickLogCategory(
  id: '5',
  name: 'Exercise',
  icon: 'circle',
  colorHex: '#4ECDC4',
  isDefault: false,
  sortOrder: 2,
);

class _Harness {
  final storeDisk = <String, String>{};
  final outboxDisk = <String, String>{};
  late final WorkoutSyncStore store;
  late final LogEntryOutbox outbox;
  List<({int startMs, int endMs})> runWindows = const [];
  int stageCalls = 0;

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
    outbox.debugSetStore(
      read: (k) async => outboxDisk[k],
      write: (k, v) async => outboxDisk[k] = v,
      delete: (k) async => outboxDisk.remove(k),
    );
  }

  WorkoutSyncService service(List<WorkoutSession> sessions) =>
      WorkoutSyncService.withDeps(
        store: store,
        outbox: outbox,
        probe: () async => fakeHcSnapshot(),
        grantedPermissions: () async => const {kReadExercisePermission},
        readRich: (days) async => HcReadOutcome(value: sessions),
        fetchEntries: () async => const [],
        fetchCategories: () async => const [_exerciseCat],
        allocateId: () => outbox.allocateEntryId(ownerEmail: _owner),
        stageEntry: (entry) async {
          stageCalls++;
          return outbox.stage(entry, serverKnown: false, ownerEmail: _owner);
        },
        flushOutbox: () async {},
        runTombstoneWindows: () => runWindows,
        nowMs: () => 999000,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a session matching a tombstoned run window creates nothing',
      () async {
    final h = _Harness();
    await h.init();
    // The imported run occupied 14:00-14:30; its entry was deleted.
    h.runWindows = [(startMs: _t0, endMs: _t0 + 30 * 60000)];
    final svc = h.service([_session(_t0, _t0 + 30 * 60000)]);
    expect(await svc.syncAfterCapture(), isTrue);
    expect(h.stageCalls, 0);
    expect(h.outbox.entries, isEmpty);
    expect(h.store.links, isEmpty);
    // Not a failure skip: the run record is clean.
    expect(h.store.lastRun!.sessionsSkipped, 0);
    expect(h.store.lastRun!.entriesCreated, 0);
  });

  test('the grace edge: a session starting 10 min after the run ends '
      'is still suppressed; 11 min after is not', () async {
    final h = _Harness();
    await h.init();
    h.runWindows = [(startMs: _t0, endMs: _t0 + 30 * 60000)];
    final inside = _session(
      _t0 + 40 * 60000,
      _t0 + 70 * 60000,
      hcId: 'edge-in',
    );
    final outside = _session(
      _t0 + 41 * 60000,
      _t0 + 71 * 60000,
      hcId: 'edge-out',
    );
    expect(await h.service([inside]).syncAfterCapture(), isTrue);
    expect(h.stageCalls, 0);
    expect(await h.service([outside]).syncAfterCapture(), isTrue);
    expect(h.stageCalls, 1);
  });

  test('with no tombstoned windows the same session syncs normally',
      () async {
    final h = _Harness();
    await h.init();
    final svc = h.service([_session(_t0, _t0 + 30 * 60000)]);
    expect(await svc.syncAfterCapture(), isTrue);
    expect(h.stageCalls, 1);
    expect(h.outbox.entries.single.chips, 'Workout, Health Connect');
  });
}
