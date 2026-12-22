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
  List<List<RunRoutePoint>> route = const [],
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
      routeSegments: route,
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

  /// One-shot store-write failure (Vera condition 2 seam): the
  /// Nth RunStore write (1-based) throws; -1 disables. Lets a
  /// test fail exactly the link persist after addRun succeeded.
  int storeWriteCount = 0;
  int failStoreWriteOnCall = -1;
  bool failStage = false;
  bool failAllocate = false;
  bool failFetch = false;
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
        storeWriteCount++;
        if (failStoreWrites || storeWriteCount == failStoreWriteOnCall) {
          throw StateError('injected write failure');
        }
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
        fetchEntries: () async {
          if (failFetch) throw StateError('injected fetch failure');
          return pulled;
        },
        fetchCategories: () async => categories,
        allocateId: () async {
          allocateCalls++;
          if (failAllocate) throw StateError('injected allocate failure');
          return outbox.allocateEntryId(ownerEmail: _owner);
        },
        stageEntry: (entry, {required bool serverKnown}) async {
          if (failStage) return false;
          return outbox.stage(entry,
              serverKnown: serverKnown, ownerEmail: _owner);
        },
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

    test('tier 3: matching sport, early start and duration are adopted',
        () async {
      final h = _Harness();
      await h.init();
      h.pulled = [
        QuickLogEntry(
          id: '900',
          categoryId: '7',
          body: 'Running · 47 min',
          chips: 'Workout',
          manualText: '',
          timestamp: _startMs + 60000,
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

    test('tier 3: an unrelated workout linked to Health Connect is not adopted',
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

    test('a matching Health Connect run shares History without owning it', () async {
      final h = _Harness();
      await h.init();
      h.linkedElsewhere = {'900'};
      h.pulled = [
        QuickLogEntry(
          id: '900', categoryId: '7', body: 'Running · 47 min',
          chips: 'Workout, Health Connect', manualText: '', timestamp: _startMs,
        ),
      ];
      final service = h.service();
      final outcome = await service.importParsed(_run()) as RunImportAdopted;
      expect(outcome.record.entryId, '900');
      expect(h.staged, isEmpty);
      final deleted = await service.deleteRun(outcome.record.id);
      expect(deleted, isNotNull);
      expect(h.serverDeleteCalls, 0);
      expect(h.pulled.single.id, '900');
      expect(await service.undoDelete(deleted!), isTrue);
      expect(h.store.recordForEntry('900'), isNotNull);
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
    test('nearby unrelated workouts never adopt the run', () async {
      final h = _Harness();
      await h.init();
      h.pulled = [
        QuickLogEntry(
          id: '901', categoryId: '7', body: 'Walking · 47 min',
          chips: 'Workout', manualText: '', timestamp: _startMs,
        ),
        QuickLogEntry(
          id: '902', categoryId: '7', body: 'Running · 8 min',
          chips: 'Workout', manualText: '', timestamp: _startMs,
        ),
      ];
      expect(await h.service().importParsed(_run()), isA<RunImportCreated>());
    });

    test('GPS requires explicit retention and never reaches History', () async {
      final h = _Harness();
      await h.init();
      const route = [[RunRoutePoint(latitude: 45.12345, longitude: 10), RunRoutePoint(latitude: 45.1245, longitude: 10)]];
      final service = h.service();
      final defaultRun = (await service.importParsed(_run(route: route)))
          as RunImportCreated;
      expect(defaultRun.record.routeSegments, isEmpty);
      expect(h.storeDisk.values.join(), isNot(contains('routeSegments')));
      final optedIn = (await service.importParsed(
        _run(sha: 'sha-b', fingerprint: 'fp-b', route: route),
        keepRoute: true,
      )) as RunImportCreated;
      expect(optedIn.record.routeSegments, hasLength(1));
      final reloaded = await h.freshStore();
      expect(reloaded.runById(optedIn.record.id)!.routeSegments.single.first.latitude,
          closeTo(45.12345, 0.00001));
      expect(h.outboxDisk.values.join(), isNot(contains('45.12345')));
      expect(h.outboxDisk.values.join(), isNot(contains('routeSegments')));
      final unidentified = RunStore.testInstance();
      unidentified.debugSetStore(read: (key) async => h.storeDisk[key],
          write: (key, value) async => h.storeDisk[key] = value);
      await unidentified.warmFromDisk();
      expect(unidentified.runById(optedIn.record.id)!.routeSegments, isEmpty);
      await unidentified.clearIfOwnerMismatch(_owner);
      final authorized = unidentified.runById(optedIn.record.id)!;
      expect(authorized.routeSegments, isNotEmpty);
      await unidentified.clearIfOwnerMismatch('different@example.com');
      expect(await unidentified.restoreRun(authorized), isFalse);
      expect(unidentified.runById(optedIn.record.id), isNull);
    });

    test('removing a route retains workout and History and rolls back on failure',
        () async {
      final h = _Harness();
      await h.init();
      const route = [[
        RunRoutePoint(latitude: 50.12345, longitude: 11),
        RunRoutePoint(latitude: 50.1245, longitude: 11),
      ]];
      final outcome = await h.service().importParsed(_run(route: route), keepRoute: true);
      final record = (outcome as RunImportCreated).record;
      h.failStoreWrites = true;
      expect(await h.store.removeRoute(record.id), isFalse);
      expect(h.store.runById(record.id)!.routeSegments, isNotEmpty);
      h.failStoreWrites = false;
      expect(await h.store.removeRoute(record.id), isTrue);
      expect(h.storeDisk.values.join(), isNot(contains('routeSegments')));
      final reloaded = await h.freshStore();
      final current = reloaded.runById(record.id)!;
      expect(current.routeSegments, isEmpty);
      expect(current.distanceMeters, record.distanceMeters);
      expect(current.entryId, record.entryId);
      expect(h.staged, hasLength(1));
    });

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

    test('stage failure rolls the stored record back; a retry is a '
        'genuine fresh attempt that creates the entry (Vera c1)',
        () async {
      final h = _Harness();
      await h.init();
      h.failStage = true;
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportFailure>());
      expect((outcome as RunImportFailure).code, 'STAGE_FAILED');
      expect(outcome.record, isNull);
      // No residue: the store is empty in memory AND on disk, so
      // the retry cannot hit the duplicate dialog.
      expect(h.store.runs, isEmpty);
      expect((await h.freshStore()).runs, isEmpty);
      expect(h.staged, isEmpty);

      h.failStage = false;
      final retry = await h.service().importParsed(_run());
      expect(retry, isA<RunImportCreated>());
      expect(h.staged, hasLength(1));
      final record = (retry as RunImportCreated).record;
      expect(record.entryId, h.staged.single.id);
      expect(record.entryLinkState, RunEntryLinkState.linked);
      expect((await h.freshStore()).runById(record.id)!.entryId,
          h.staged.single.id);
    });

    test('allocate failure rolls the stored record back; a retry '
        'succeeds (Vera c1)', () async {
      final h = _Harness();
      await h.init();
      h.failAllocate = true;
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportFailure>());
      expect((outcome as RunImportFailure).code, 'ALLOCATE_FAILED');
      expect(outcome.record, isNull);
      expect((await h.freshStore()).runs, isEmpty);
      expect(h.staged, isEmpty);

      h.failAllocate = false;
      final retry = await h.service().importParsed(_run());
      expect(retry, isA<RunImportCreated>());
      expect(h.staged, hasLength(1));
      expect((await h.freshStore()).runs, hasLength(1));
    });

    test('link persist failure is not a success: the record rolls '
        'back and a retry links via tier-3 adoption (Vera c2)',
        () async {
      final h = _Harness();
      await h.init();
      // Write 1 is addRun's persist; write 2 is the link persist
      // (restoreRun) — fail exactly that one.
      h.failStoreWriteOnCall = 2;
      final outcome = await h.service().importParsed(_run());
      expect(outcome, isA<RunImportFailure>());
      expect((outcome as RunImportFailure).code, 'STORE_WRITE_FAILED');
      // The durable blob holds NO record claiming the link (the
      // rollback's write 3 removed it entirely).
      expect((await h.freshStore()).runs, isEmpty);
      // The staged entry honestly remains in the outbox.
      expect(h.staged, hasLength(1));
      final stagedId = h.staged.single.id;

      // Retry: no duplicate (the record is gone), and tier 3
      // adopts the already-staged entry — the link the first
      // attempt failed to persist is created now, for real.
      final retry = await h.service().importParsed(_run());
      expect(retry, isA<RunImportAdopted>());
      final record = (retry as RunImportAdopted).record;
      expect(record.entryId, stagedId);
      final fresh = await h.freshStore();
      expect(fresh.recordForEntry(stagedId)!.id, record.id);
      expect(h.staged, hasLength(1)); // no second entry created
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

    test('Runs delete aborts before any destructive step when the '
        'entry snapshot fetch fails for a server-known, '
        'non-pending entry (Vera c4)', () async {
      final h = _Harness();
      await h.init();
      final created =
          (await h.service().importParsed(_run())) as RunImportCreated;
      final entryId = created.record.entryId!;
      // Simulate the flushed state: the entry reached the server
      // and its outbox record is gone (non-pending, server-known).
      await h.outbox.cancel(entryId, ownerEmail: _owner);
      expect(h.outbox.recordFor(entryId), isNull);
      // The snapshot pull now fails while a server DELETE would
      // have succeeded — the stranding window.
      h.failFetch = true;
      expect(await h.service().deleteRun(created.record.id), isNull);
      expect(h.serverDeleteCalls, 0); // aborted before the DELETE
      // The record is kept, still linked.
      final fresh = await h.freshStore();
      expect(fresh.runs, hasLength(1));
      expect(fresh.runById(created.record.id)!.entryId, entryId);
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
      final tombstone = await h.store.tombstoneForEntry(entryId);
      expect(tombstone, isNotNull);
      expect(tombstone!.persisted, isTrue);
      final prior = tombstone.prior;
      final fresh = await h.freshStore();
      expect(fresh.runById(created.record.id)!.isTombstoned, isTrue);
      expect(fresh.tombstonedWindows(), hasLength(1));

      // Re-uploading the same file is a duplicate — the entry is
      // never recreated.
      final again = await h.service().importParsed(_run());
      expect(again, isA<RunImportDuplicate>());
      expect(h.staged, hasLength(1)); // only the original stage

      // History Undo restores the link exactly.
      expect(await h.store.restoreRecord(prior), isTrue);
      final restored = await h.freshStore();
      expect(restored.runById(created.record.id)!.entryId, entryId);
      expect(restored.tombstonedWindows(), isEmpty);
    });
  });
}
