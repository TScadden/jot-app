import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

import 'test_helpers.dart';

/// Stage 1 (fail-first) store & sync summary tests for Runs Auto.
/// Mirrors the in-memory harnesses in workout_sync_store_test.dart and
/// workout_sync_service_test.dart.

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

WorkoutSyncStore _makeStore(Map<String, String> disk) {
  final store = WorkoutSyncStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  return store;
}

WorkoutSession _session(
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

class _ServiceHarness {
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
  int nowMsValue = 999000;

  int stageCalls = 0;
  final List<QuickLogEntry> stagedCaptures = [];

  Future<void> init() async {
    store = _makeStore(storeDisk);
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

  void simulatePushLanded() {
    outbox.debugReset();
    _wireOutboxDisk();
  }

  WorkoutSyncService service() => WorkoutSyncService.withDeps(
        store: store,
        outbox: outbox,
        probe: () async => probeResult,
        grantedPermissions: () async => granted,
        readRich: (days) async {
          expect(days, WorkoutSyncService.readWindowDays);
          return outcome;
        },
        fetchEntries: () async => pulled,
        fetchCategories: () async => categories,
        allocateId: () => outbox.allocateEntryId(ownerEmail: _owner),
        stageEntry: (entry) async {
          stageCalls++;
          stagedCaptures.add(entry);
          return outbox.stage(entry, serverKnown: false, ownerEmail: _owner);
        },
        flushOutbox: () async {},
        nowMs: () => nowMsValue,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final t0 = DateTime(2026, 11, 20, 9).millisecondsSinceEpoch;
  const min = 60 * 1000;

  group('WorkoutSyncStore summaries', () {
    test('s5: links-only workout_sync_v1 JSON blob warms with links intact '
        'and summaries empty', () async {
      final disk = <String, String>{
        WorkoutSyncStore.storageKey: jsonEncode({
          'ownerEmail': _owner,
          'links': {
            'hc:legacy-1': {
              'state': 'linked',
              'entryId': '581',
              'origin': 'synced',
              'hcId': 'legacy-1',
            },
          },
        }),
      };

      final store = _makeStore(disk);
      await store.warmFromDisk(currentEmail: _owner);

      expect(store.links, hasLength(1));
      expect(store.linkForKey('hc:legacy-1')?.entryId, '581');
      expect(store.summaries, isEmpty);
      expect(store.summaryForKey('hc:legacy-1'), isNull);
    });

    test('s4: tombstoneForEntry removes summary in memory and after reload',
        () async {
      final disk = <String, String>{};
      final store = _makeStore(disk);
      await store.warmFromDisk(currentEmail: _owner);

      const key = 'hc:run-tombstone';
      await store.recordLink(
        key: key,
        entryId: '701',
        state: WorkoutLinkState.linked,
        origin: WorkoutLinkOrigin.synced,
        hcId: 'run-tombstone',
      );
      await store.recordSummary(
        key,
        WorkoutSessionSummary(
          exerciseType: 56,
          startMs: t0,
          endMs: t0 + 30 * min,
          title: 'Evening Run',
          kcalActive: 350,
          hrAvg: 152,
          hrMax: 178,
          entryId: '701',
          origin: WorkoutLinkOrigin.synced,
        ),
      );

      expect(store.summaries.containsKey(key), isTrue);

      await store.tombstoneForEntry('701');
      expect(store.summaries.containsKey(key), isFalse);
      expect(store.summaryForKey(key), isNull);

      final fresh = _makeStore(disk);
      await fresh.warmFromDisk(currentEmail: _owner);
      expect(fresh.summaries.containsKey(key), isFalse);
      expect(fresh.summaryForKey(key), isNull);
    });
  });

  group('WorkoutSyncService summary recording', () {
    test('s1: enriched type-56 session records summary matching staged entry '
        'and synced origin', () async {
      final h = _ServiceHarness();
      await h.init();
      final session = _session(
        t0,
        t0 + 32 * min,
        56,
        kcalActive: 390,
        hrAvg: 155,
        hrMax: 182,
        title: 'Tempo Run',
        hcId: 'run-s1',
      );
      h.outcome = HcReadOutcome(value: [session]);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedCaptures, hasLength(1));
      final stagedId = h.stagedCaptures.single.id;

      final summary = h.store.summaryForKey(session.dedupKey);
      expect(summary, isNotNull);
      expect(summary!.exerciseType, 56);
      expect(summary.startMs, session.startMs);
      expect(summary.endMs, session.endMs);
      expect(summary.hrAvg, 155);
      expect(summary.hrMax, 182);
      expect(summary.kcalActive, 390);
      expect(summary.entryId, stagedId);
      expect(summary.origin, WorkoutLinkOrigin.synced);
    });

    test('s2: session overlapping manual Workout entry records summary with '
        'manual origin and stages no new entry', () async {
      final h = _ServiceHarness();
      await h.init();
      h.pulled = [
        QuickLogEntry(
          id: 'manual-900',
          categoryId: '7',
          body: 'Morning run',
          chips: 'Workout',
          manualText: '',
          timestamp: t0 + 5 * min,
        ),
      ];
      final session = _session(
        t0,
        t0 + 30 * min,
        56,
        kcalActive: 310,
        hrAvg: 148,
        hrMax: 170,
        hcId: 'run-s2',
      );
      h.outcome = HcReadOutcome(value: [session]);

      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stageCalls, 0);

      final summary = h.store.summaryForKey(session.dedupKey);
      expect(summary, isNotNull);
      expect(summary!.origin, WorkoutLinkOrigin.manual);
      expect(summary.entryId, 'manual-900');
    });

    test('s3: repair sync with newly enriched session updates entry manualText '
        'and summary metrics', () async {
      final h = _ServiceHarness();
      await h.init();

      final bare = _session(
        t0,
        t0 + 30 * min,
        56,
        hcId: 'run-s3',
      );
      h.outcome = HcReadOutcome(value: [bare]);
      expect(await h.service().syncAfterCapture(), isTrue);
      expect(h.stagedCaptures, hasLength(1));
      final created = h.stagedCaptures.single;

      final initialSummary = h.store.summaryForKey(bare.dedupKey);
      expect(initialSummary, isNotNull);
      expect(initialSummary!.hrAvg, isNull);

      h.simulatePushLanded();
      h.pulled = [created];

      final enriched = _session(
        t0,
        t0 + 30 * min,
        56,
        kcalActive: 340,
        hrAvg: 151,
        hrMax: 179,
        hcId: 'run-s3',
      );
      h.outcome = HcReadOutcome(value: [enriched]);
      expect(await h.service().syncAfterCapture(), isTrue);

      expect(h.stagedCaptures, hasLength(2));
      final repaired = h.stagedCaptures.last;
      expect(repaired.id, created.id);
      expect(repaired.manualText, workoutMetricsLine(enriched));

      final updatedSummary = h.store.summaryForKey(enriched.dedupKey);
      expect(updatedSummary, isNotNull);
      expect(updatedSummary!.hrAvg, 151);
      expect(updatedSummary.hrMax, 179);
      expect(updatedSummary.kcalActive, 340);
    });

    test('s6: zero hrAvg and kcalActive on directly constructed session '
        'normalize to null in summary', () async {
      final h = _ServiceHarness();
      await h.init();

      final zeroSession = _session(
        t0,
        t0 + 25 * min,
        56,
        hrAvg: 0,
        kcalActive: 0,
        hcId: 'run-s6',
      );
      h.outcome = HcReadOutcome(value: [zeroSession]);

      expect(await h.service().syncAfterCapture(), isTrue);
      final summary = h.store.summaryForKey(zeroSession.dedupKey);
      expect(summary, isNotNull);
      expect(summary!.hrAvg, isNull);
      expect(summary.kcalActive, isNull);
    });
  });
}
