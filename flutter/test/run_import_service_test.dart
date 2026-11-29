import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_import_service.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';

/// RunImportService pins (SPEC.md; Juno §B/§D): the three
/// dedupe tiers, reverse-overlap adoption, the entry's exact
/// byte shape, the metrics-line byte-identity guarantee for
/// existing HC entries, delete/Undo in both directions, and
/// the streak boundary (an import creates at most one ordinary
/// log entry and touches nothing else).

const _owner = 'a@example.com';
final _startMs = DateTime.parse('2026-11-20T14:00:00Z').millisecondsSinceEpoch;

ParsedRun _run({
  String sha = 'sha-a',
  String fingerprint = 'fp-a',
  RunFileFormat format = RunFileFormat.gpx,
  String? title = 'Morning Run',
  int? calories = 612,
  int? avgHr = 152,
  int? maxHr = 178,
}) =>
    ParsedRun(
      format: format,
      fileName: 'run.gpx',
      title: title,
      sportLabel: 'Running',
      startMs: _startMs,
      endMs: _startMs + 2820 * 1000,
      elapsedSec: 2820,
      movingSec: null,
      distanceMeters: 8046.72, // exactly 5.00 mi
      avgHrBpm: avgHr,
      maxHrBpm: maxHr,
      calories: calories,
      elevationGainM: 40,
      hrSeries: const [],
      fileSha256: sha,
      fingerprint: fingerprint,
    );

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

class _Harness {
  final storeDisk = <String, String>{};
  final outboxDisk = <String, String>{};
  bool failStoreWrites = false;
  late final RunStore store;
  late final LogEntryOutbox outbox;

  List<QuickLogEntry> pulled = [];
  List<QuickLogCategory>? categories = const [_exerciseCat, _generalCat];
  Set<String> linkedElsewhere = {};
  bool serverDeleteResult = true;
  int allocateCalls = 0;
  int flushCalls = 0;
  int serverDeleteCalls = 0;

  Future<void> init() async {
    store = RunStore.testInstance();
    store.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async {
        if (failStoreWrites) throw StateError('injected write failure');
        storeDisk[k] = v;
      },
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

  RunImportService service() => RunImportService.withDeps(
        store: store,
        outbox: outbox,
        fetchEntries: () async => pulled,
        fetchCategories: () async => categories,
        allocateId: () async {
          allocateCalls++;
          return outbox.allocateEntryId(ownerEmail: _owner);
        },
        stageEntry: (entry, {required bool serverKnown}) =>
            outbox.stage(entry, serverKnown: serverKnown, ownerEmail: _owner),
        flushOutbox: () async {
          flushCalls++;
        },
        cancelPending: (id) => outbox.cancel(id, ownerEmail: _owner),
        restorePending: (record) =>
            outbox.restore(record, ownerEmail: _owner),
        deleteOnServer: (id) async {
          serverDeleteCalls++;
          return serverDeleteResult;
        },
        isEntryLinkedElsewhere: (id) => linkedElsewhere.contains(id),
        nowMs: () => 999000,
      );

  List<QuickLogEntry> get staged => outbox.entries;

  /// A fresh store over the same disk — persisted claims are
  /// always read back through the store's own read path.
  Future<RunStore> freshStore() async {
    final s = RunStore.testInstance();
    s.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async => storeDisk[k] = v,
      delete: (k) async => storeDisk.remove(k),
    );
    await s.warmFromDisk(currentEmail: _owner);
    return s;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('entry construction (Juno B byte shape)', () {
    test('body, chips, metrics line, category, timestamp are exact',
        () async {
      final h = _Harness();
      await h.init();
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportCreated>());
      final entry = h.staged.single;
      expect(entry.body, 'Running · 47 min');
      expect(entry.chips, 'Workout, Run Import');
      expect(
        entry.manualText,
        'Morning Run · 5.00 mi · 9:24/mi · Total 612 kcal (incl. rest) · avg HR 152 · max HR 178',
      );
      expect(entry.categoryId, '5'); // shared workoutCategoryId chain
      expect(entry.timestamp, _startMs);
      expect(h.flushCalls, 1);

      final record = (outcome as RunImportCreated).record;
      expect(record.entryId, entry.id);
      expect(record.entryLinkState, RunEntryLinkState.linked);
      // Read back through a fresh store instance.
      final fresh = await h.freshStore();
      expect(fresh.runById(record.id)!.entryId, entry.id);
    });

    test('absent parts are omitted; zeros are never rendered', () {
      final bare = _run(title: null, calories: null, avgHr: null, maxHr: null);
      expect(runMetricsLine(bare), '5.00 mi · 9:24/mi');
      final entry = buildImportedRunEntry(
        run: bare,
        id: '1',
        categoryId: '7',
      );
      expect(entry.body, 'Running · 47 min');
      expect(entry.manualText, '5.00 mi · 9:24/mi');
    });

    test('metrics-line extension is byte-identical for HC sessions', () {
      // A synthetic HC session through the ORIGINAL builder and
      // through the extended signature with no run parts: the
      // shipped line must not move by a byte (SPEC gate).
      final session = WorkoutSession(
        startMs: 0,
        endMs: 34 * 60000,
        exerciseType: 79,
        title: 'Morning walk',
        kcalTotal: 62,
        hrAvg: 104,
        hrMax: 132,
        hcId: 'x',
      );
      const legacy =
          'Morning walk · Total 62 kcal (incl. rest) · avg HR 104 · max HR 132';
      expect(workoutMetricsLine(session), legacy);
      expect(
        workoutMetricsLine(session, distanceText: null, paceText: null),
        legacy,
      );
      expect(workoutMetricsLine(session, distanceText: '', paceText: ''),
          legacy);
      final entry = buildSyncedWorkoutEntry(
        session: session,
        id: '1',
        categoryId: '5',
      );
      expect(entry.manualText, legacy);
      expect(entry.body, 'Walking · 34 min');
      expect(entry.chips, 'Workout, Health Connect');
    });
  });

  group('dedupe tiers', () {
    test('tier 1: same file sha -> duplicate, nothing new', () async {
      final h = _Harness();
      await h.init();
      expect(await h.service().importParsed(_run()), isA<RunImportCreated>());
      final again = await h.service().importParsed(_run());
      expect(again, isA<RunImportDuplicate>());
      expect(h.staged, hasLength(1));
      expect(h.allocateCalls, 1);
      expect((await h.freshStore()).runs, hasLength(1));
    });

    test('tier 2: same fingerprint, different file/format -> duplicate',
        () async {
      final h = _Harness();
      await h.init();
      await h.service().importParsed(_run());
      final other = await h.service().importParsed(
        _run(sha: 'sha-b', format: RunFileFormat.tcx),
      );
      expect(other, isA<RunImportDuplicate>());
      expect(h.staged, hasLength(1));
      expect((await h.freshStore()).runs, hasLength(1));
    });

    test('tier 3: a Workout entry in the window is adopted, 0 created',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [
        QuickLogEntry(
          id: '900',
          categoryId: '7',
          body: 'Legs workout',
          chips: 'Workout',
          manualText: '',
          timestamp: _startMs + 5 * 60000,
        ),
      ];
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportAdopted>());
      expect(h.staged, isEmpty);
      expect(h.allocateCalls, 0);
      expect(h.flushCalls, 0);
      final record = (outcome as RunImportAdopted).record;
      expect(record.entryId, '900');
      expect(record.entryLinkState, RunEntryLinkState.adopted);
      final fresh = await h.freshStore();
      expect(fresh.recordForEntry('900')!.id, record.id);
    });

    test('tier 3: a candidate linked to an HC session is NOT adopted',
        () async {
      final h = _Harness();
      await h.init();
      h.linkedElsewhere = {'900'};
      h.pulled = [
        QuickLogEntry(
          id: '900',
          categoryId: '7',
          body: 'Synced walk',
          chips: 'Workout, Health Connect',
          manualText: '',
          timestamp: _startMs + 5 * 60000,
        ),
      ];
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportCreated>());
      expect(h.staged, hasLength(1));
    });

    test('tier 3: an entry outside the grace window does not adopt',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [
        QuickLogEntry(
          id: '900',
          categoryId: '7',
          body: 'Legs workout',
          chips: 'Workout',
          manualText: '',
          timestamp: _startMs - 11 * 60000,
        ),
      ];
      expect(await h.service().importParsed(_run()), isA<RunImportCreated>());
      expect(h.staged, hasLength(1));
    });

    test('a non-workout entry in the window does not adopt', () async {
      final h = _Harness();
      await h.init();
      h.pulled = [
        QuickLogEntry(
          id: '900',
          categoryId: '7',
          body: 'Felt tired',
          chips: '',
          manualText: '',
          timestamp: _startMs + 5 * 60000,
        ),
      ];
      expect(await h.service().importParsed(_run()), isA<RunImportCreated>());
    });
  });

  group('streak boundary', () {
    test('an import stages exactly one ordinary log entry, nothing else',
        () async {
      final h = _Harness();
      await h.init();
      await h.service().importParsed(_run());
      // The service's only server-visible effect is the single
      // staged entry: day completion / streak state is not an
      // input it can reach (no streak dep exists in its
      // constructor), and the entry is a plain log entry.
      expect(h.staged, hasLength(1));
      expect(h.staged.single.chips, 'Workout, Run Import');
      expect((await h.freshStore()).runs, hasLength(1));
    });
  });

  group('honest failures', () {
    test('store write failure -> failure outcome, no entry staged',
        () async {
      final h = _Harness();
      await h.init();
      h.failStoreWrites = true;
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportFailure>());
      expect((outcome as RunImportFailure).code, 'STORE_WRITE_FAILED');
      expect(h.staged, isEmpty);
      expect(h.allocateCalls, 0);
    });

    test('categories unavailable -> no creation', () async {
      final h = _Harness();
      await h.init();
      h.categories = null;
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportFailure>());
      expect((outcome as RunImportFailure).code, 'CATEGORIES_UNAVAILABLE');
      expect(h.staged, isEmpty);
    });
  });

  group('delete / Undo (Juno D5, both directions)', () {
    test('Runs delete of a local-only entry: cancel is the delete; '
        'Undo restores record AND entry', () async {
      final h = _Harness();
      await h.init();
      final created =
          (await h.service().importParsed(_run())) as RunImportCreated;
      final entryId = created.record.entryId!;

      final snapshot = await h.service().deleteRun(created.record.id);
      expect(snapshot, isNotNull);
      expect(h.serverDeleteCalls, 0); // never reached the server
      expect(h.staged, isEmpty);
      expect((await h.freshStore()).runs, isEmpty);

      expect(await h.service().undoDelete(snapshot!), isTrue);
      expect(h.staged.single.id, entryId);
      final fresh = await h.freshStore();
      expect(fresh.runById(created.record.id)!.entryId, entryId);
      expect(fresh.runById(created.record.id)!.entryLinkState,
          RunEntryLinkState.linked);
    });

    test('Runs delete of a server-known entry: server DELETE runs; '
        'Undo restores both', () async {
      final h = _Harness();
      await h.init();
      final created =
          (await h.service().importParsed(_run())) as RunImportCreated;
      final entry = h.staged.single;
      // The push lands: the entry becomes server-known.
      await h.outbox.stage(entry, serverKnown: true, ownerEmail: _owner);

      final snapshot = await h.service().deleteRun(created.record.id);
      expect(snapshot, isNotNull);
      expect(h.serverDeleteCalls, 1);
      expect((await h.freshStore()).runs, isEmpty);

      expect(await h.service().undoDelete(snapshot!), isTrue);
      expect(h.staged.single.id, entry.id);
      expect((await h.freshStore()).runs, hasLength(1));
    });

    test('Runs delete aborts honestly when the server DELETE fails',
        () async {
      final h = _Harness();
      await h.init();
      final created =
          (await h.service().importParsed(_run())) as RunImportCreated;
      await h.outbox
          .stage(h.staged.single, serverKnown: true, ownerEmail: _owner);
      h.serverDeleteResult = false;
      expect(await h.service().deleteRun(created.record.id), isNull);
      // The record was NOT removed.
      expect((await h.freshStore()).runs, hasLength(1));
    });

    test('History direction: tombstoning the entry keeps the run '
        'and blocks re-import as a duplicate', () async {
      final h = _Harness();
      await h.init();
      final created =
          (await h.service().importParsed(_run())) as RunImportCreated;
      final entryId = created.record.entryId!;

      // The History delete hook's store effect.
      final prior = await h.store.tombstoneForEntry(entryId);
      expect(prior, isNotNull);
      final fresh = await h.freshStore();
      expect(fresh.runById(created.record.id)!.isTombstoned, isTrue);
      expect(fresh.tombstonedWindows(), hasLength(1));

      // Re-uploading the same file is a duplicate — the entry is
      // never recreated.
      final again = await h.service().importParsed(_run());
      expect(again, isA<RunImportDuplicate>());
      expect(h.staged, hasLength(1)); // only the original stage

      // History Undo restores the link exactly.
      await h.store.restoreRecord(prior!);
      final restored = await h.freshStore();
      expect(restored.runById(created.record.id)!.entryId, entryId);
      expect(restored.tombstonedWindows(), isEmpty);
    });
  });
}
