import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

import 'test_helpers.dart';

/// Workout dedup (Dec 8, 2026) — the ARRIVAL FLIP and the
/// SPLIT session, at the service seam (ACCEPTANCE §§2.3–2.4).
///
/// Flip: the Health Connect session synced FIRST (its own
/// entry exists, linked/synced) and the user afterwards saved
/// the same workout in Push-Up View. The pair merges onto the
/// Push-Up entry: the synced entry is deleted — only when it
/// is byte-identical to what sync itself writes (unedited) —
/// and the session's link re-points to the Push-Up entry.
/// These tests fail at load on the base tree (the service has
/// no deleteEntry seam there) — the accepted precedent for
/// new-seam tests in this package family.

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

const t0 = 1796600000000;

QuickLogEntry pushUpEntry({String id = 'pu1', int startMs = t0}) =>
    buildPushUpSessionEntry(
      id: id,
      categoryId: '5',
      payload: const PushUpSessionPayload(
        reps: 15,
        sets: [5, 5, 5],
        seconds: 400,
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
  final List<String> deletedIds = [];
  bool deleteResult = true;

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

  /// Simulates the staged records' push landing (the queue
  /// drains; the pull becomes the merged truth) — the
  /// workout_sync_service_test harness pattern. Without it the
  /// outbox copy of the synced entry would shadow the pull in
  /// merge() and the edited-entry guards could never be seen.
  void simulatePushLanded() {
    outbox.debugReset();
    _wireOutboxDisk();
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
        flushOutbox: () async {},
        deleteEntry: (entry) async {
          deletedIds.add(entry.id);
          return deleteResult;
        },
        nowMs: () => nowMsValue,
      );
}

/// Runs the arrival order: the session syncs alone first and
/// its push lands (the entry is server-side truth now).
/// Returns the entry sync created.
Future<QuickLogEntry> _syncFirst(_Harness h, WorkoutSession session) async {
  h.pulled = [];
  h.outcome = HcReadOutcome(value: [session]);
  expect(await h.service().syncAfterCapture(), isTrue);
  expect(h.outbox.entries, hasLength(1));
  final created = h.outbox.entries.single;
  final link = h.store.linkForKey(session.dedupKey);
  expect(link?.state, WorkoutLinkState.linked);
  expect(link?.origin, WorkoutLinkOrigin.synced);
  expect(link?.entryId, created.id);
  h.simulatePushLanded();
  return created;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the flip — HC synced first, Push-Up saved after', () {
    test('unedited synced entry is deleted and the link '
        're-points to the Push-Up entry', () async {
      final h = _Harness();
      await h.init();
      final session = _s(t0 - 120000, t0 + 1200000, 70, hcId: 'hc-1');
      final synced = await _syncFirst(h, session);

      // The user now saves the same workout in Push-Up View;
      // the next capture's pull carries both entries.
      h.pulled = [synced, pushUpEntry()];
      expect(await h.service().syncAfterCapture(), isTrue);

      expect(h.deletedIds, [synced.id]);
      final link = h.store.linkForKey(session.dedupKey);
      expect(link!.state, WorkoutLinkState.adopted);
      expect(link.origin, WorkoutLinkOrigin.manual);
      expect(link.entryId, 'pu1');
      final summary = h.store.summaryForKey(session.dedupKey)!;
      expect(summary.startMs, session.startMs);
      expect(summary.endMs, session.endMs);
      expect(summary.exerciseType, 70);
      expect(h.store.lastRun?.entriesAdopted, 1);
      expect(h.store.lastRun?.entriesMerged, 1);
      expect(h.store.lastRun?.entriesCreated, 0);
      expect(h.allocateCalls, 1,
          reason: 'the flip allocates nothing — no new entry');
    });

    test('an EDITED synced entry (body touched) never flips',
        () async {
      final h = _Harness();
      await h.init();
      final session = _s(t0 - 120000, t0 + 1200000, 70, hcId: 'hc-1');
      final synced = await _syncFirst(h, session);

      h.pulled = [
        synced.copyWith(body: '${synced.body} — felt strong'),
        pushUpEntry(),
      ];
      expect(await h.service().syncAfterCapture(), isTrue);

      expect(h.deletedIds, isEmpty);
      final link = h.store.linkForKey(session.dedupKey);
      expect(link!.state, WorkoutLinkState.linked);
      expect(link.entryId, synced.id);
      expect(h.store.lastRun?.entriesMerged, 0);
      expect(h.store.linkForEntry('pu1'), isNull);
    });

    test('an EDITED synced entry (note added) never flips',
        () async {
      final h = _Harness();
      await h.init();
      final session = _s(t0 - 120000, t0 + 1200000, 70, hcId: 'hc-1');
      final synced = await _syncFirst(h, session);

      h.pulled = [
        synced.copyWith(manualText: 'my own note'),
        pushUpEntry(),
      ];
      expect(await h.service().syncAfterCapture(), isTrue);

      expect(h.deletedIds, isEmpty);
      expect(h.store.linkForKey(session.dedupKey)?.entryId, synced.id);
      expect(h.store.lastRun?.entriesMerged, 0);
    });

    test('a user-changed category never flips', () async {
      final h = _Harness();
      await h.init();
      final session = _s(t0 - 120000, t0 + 1200000, 70, hcId: 'hc-1');
      final synced = await _syncFirst(h, session);
      h.pulled = [synced.copyWith(categoryId: '7'), pushUpEntry()];
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.deletedIds, isEmpty);
      expect(h.store.linkForKey(session.dedupKey)?.entryId, synced.id);
    });

    test('a refused delete changes nothing and the next run '
        'retries the flip', () async {
      final h = _Harness();
      await h.init();
      final session = _s(t0 - 120000, t0 + 1200000, 70, hcId: 'hc-1');
      final synced = await _syncFirst(h, session);

      h.pulled = [synced, pushUpEntry()];
      h.deleteResult = false;
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.deletedIds, [synced.id],
          reason: 'the delete was attempted');
      final linkAfterRefusal = h.store.linkForKey(session.dedupKey);
      expect(linkAfterRefusal!.state, WorkoutLinkState.linked);
      expect(linkAfterRefusal.entryId, synced.id);
      expect(h.store.lastRun?.entriesMerged, 0);
      expect(h.store.lastRun?.sessionsSkipped, 1);

      h.deleteResult = true;
      expect(await h.service().syncAfterCapture(), isTrue);
      final link = h.store.linkForKey(session.dedupKey);
      expect(link!.state, WorkoutLinkState.adopted);
      expect(link.entryId, 'pu1');
      expect(h.store.lastRun?.entriesMerged, 1);
    });
  });

  group('the split session', () {
    test('two HC sessions for one Push-Up workout both adopt '
        'the same entry; nothing is created', () async {
      final h = _Harness();
      await h.init();
      h.pulled = [pushUpEntry()];
      final part1 = _s(t0 - 120000, t0 + 600000, 70, hcId: 'hc-p1');
      final part2 = _s(t0 + 300000, t0 + 1500000, 70, hcId: 'hc-p2');
      h.outcome = HcReadOutcome(value: [part1, part2]);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.outbox.entries, isEmpty);
      expect(h.allocateCalls, 0);
      expect(h.store.lastRun?.entriesAdopted, 2);
      expect(h.store.lastRun?.entriesCreated, 0);
      final links = h.store.summariesForEntry('pu1');
      expect(links, hasLength(2));
      expect(
        links.map((l) => l.startMs).toSet(),
        {part1.startMs, part2.startMs},
      );
      final captured = await h.store.tombstoneAllForEntry('pu1');
      expect(captured, hasLength(2));
      expect(h.store.summariesForEntry('pu1'), isEmpty);
      expect(h.store.linkForKey(part1.dedupKey)?.isTombstoned, isTrue);
      expect(h.store.linkForKey(part2.dedupKey)?.isTombstoned, isTrue);
      await h.store.restoreLinks(captured);
      expect(h.store.summariesForEntry('pu1'), hasLength(2));
    });
  });
}
