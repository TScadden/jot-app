import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart' show WorkoutDistanceStatus;
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/run_auto_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/runs_tool_screen.dart';

/// Stage 1 (fail-first) widget and owner-isolation tests for Runs Auto.
/// Mirrors the store-injection and pumping harness in runs_tool_screen_test.dart.

const _ownerA = 'a@example.com';
const _ownerB = 'b@example.com';
final _startMs = DateTime.parse('2026-11-20T14:00:00Z').millisecondsSinceEpoch;
const _min = 60 * 1000;

Future<RunStore> _makeRunStore(
  Map<String, String> disk, {
  String owner = _ownerA,
}) async {
  final store = RunStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  await store.warmFromDisk(currentEmail: owner);
  return store;
}

Future<WorkoutSyncStore> _makeSyncStore(
  Map<String, String> disk, {
  String owner = _ownerA,
}) async {
  final store = WorkoutSyncStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  await store.warmFromDisk(currentEmail: owner);
  return store;
}

List<String> _allTextStrings(WidgetTester tester) => [
      for (final widget in tester.widgetList<Text>(find.byType(Text)))
        widget.data ?? widget.textSpan?.toPlainText() ?? '',
    ];

RunRecord _sampleFileRun() => RunRecord(
      id: 'run-file-1',
      sourceFormat: 'gpx',
      sourceFileName: 'morning.gpx',
      fileSha256: 'sha-w2',
      fingerprint: 'fp-w2',
      title: 'Morning Run',
      sportLabel: 'Running',
      startMs: _startMs,
      endMs: _startMs + 47 * _min,
      elapsedSec: 47 * 60,
      movingSec: 45 * 60,
      distanceMeters: 8046.72,
      paceSecPerMile: 540,
      avgHrBpm: 152,
      maxHrBpm: 178,
      calories: 612,
      elevationGainM: 40,
      hrSeries: const [],
      entryId: 'entry-file-1',
      entryLinkState: RunEntryLinkState.linked,
      importedAtMs: _startMs + 47 * _min,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('connected distance states distinguish pending, permission, and missing data', () {
    expect(workoutDistanceUnavailableLabel(null), 'Distance unavailable from Health Connect');
    expect(workoutDistanceUnavailableLabel(WorkoutDistanceStatus.notRecorded),
        'Distance unavailable from Health Connect');
    expect(workoutDistanceUnavailableLabel(WorkoutDistanceStatus.notShared),
        'Distance permission not granted');
    expect(workoutDistanceUnavailableLabel(WorkoutDistanceStatus.pending),
        'Distance not checked yet');
    expect(workoutDistanceUnavailableLabel(WorkoutDistanceStatus.readFailed),
        'Couldn’t load distance from Health Connect');
  });

  testWidgets('cached Runs row opens while a workout read is held', (tester) async {
    final runStore = await _makeRunStore({});
    final syncStore = await _makeSyncStore({});
    await runStore.addRun(_sampleFileRun());
    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final gate = Completer<bool>();
    var refreshes = 0;
    await tester.pumpWidget(MaterialApp(home: RunsToolScreen(
      store: runStore, syncStore: syncStore,
      exerciseGrantedProbe: () async => true,
      refreshWorkouts: () { refreshes++; return gate.future; },
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(refreshes, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('SAVED · LAST 7 DAYS'), findsOneWidget);
    final row = find.text(kRunSourceFileChip);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text(kRunPreviewTitle), findsNothing);
    expect(find.byType(RunsToolScreen, skipOffstage: false), findsOneWidget);
    expect(gate.isCompleted, isFalse);
    expect(find.byType(BackButton), findsOneWidget);
    gate.complete(true);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
  });



  testWidgets('w1: unenriched type-79 auto row renders Walking and duration '
      'without fabricated metrics, zeros, or em-dashes', (tester) async {
    final runStore = await _makeRunStore({});
    final syncStore = await _makeSyncStore({});

    await syncStore.recordLink(
      key: 'hc:walk-w1',
      entryId: 'e-walk-w1',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
      hcId: 'walk-w1',
    );
    await syncStore.recordSummary(
      'hc:walk-w1',
      WorkoutSessionSummary(
        exerciseType: 79,
        startMs: _startMs,
        endMs: _startMs + 2700 * 1000,
        entryId: 'e-walk-w1',
        origin: WorkoutLinkOrigin.synced,
      ),
    );

    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          store: runStore,
          syncStore: syncStore,
          exerciseGrantedProbe: () async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Walking'), findsOneWidget);
    expect(find.text('Distance unavailable from Health Connect'), findsOneWidget);
    expect(find.textContaining(formatRunDuration(2700)), findsOneWidget);

    final texts = _allTextStrings(tester).where((t) => t.contains('Walking') || t.contains(formatRunDuration(2700)));
    for (final t in texts) {
      expect(t, isNot(contains('Distance')), reason: 'unexpected text: "$t"');
      expect(t, isNot(contains('pace')), reason: 'unexpected text: "$t"');
      expect(t, isNot(contains('bpm')), reason: 'unexpected text: "$t"');
      expect(t, isNot(contains(' mi')), reason: 'unexpected text: "$t"');
      expect(t, isNot(contains('\u2014')), reason: 'unexpected em-dash: "$t"');
      expect(t, isNot('0'), reason: 'unexpected bare zero text');
    }
  });

  testWidgets('w2: file run and linked enriched type-56 summary both render '
      'with Health Connect and File import source chips', (tester) async {
    final runStore = await _makeRunStore({});
    final syncStore = await _makeSyncStore({});

    await runStore.addRun(_sampleFileRun());
    await syncStore.recordLink(
      key: 'hc:run-w2',
      entryId: 'e-run-w2',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
      hcId: 'run-w2',
    );
    await syncStore.recordSummary(
      'hc:run-w2',
      WorkoutSessionSummary(
        exerciseType: 56,
        startMs: _startMs + 3 * 60 * _min,
        endMs: _startMs + 3 * 60 * _min + 30 * _min,
        kcalActive: 350,
        hrAvg: 150,
        hrMax: 176,
        entryId: 'e-run-w2',
        origin: WorkoutLinkOrigin.synced,
      ),
    );

    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          store: runStore,
          syncStore: syncStore,
          exerciseGrantedProbe: () async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Health Connect'), findsOneWidget);
    expect(find.text('File import'), findsOneWidget);
  });

  testWidgets('the Runs screen keys auto-merged rows by format and workout',
      (tester) async {
    const dedupKey = 'hc:run-marker';
    final runStore = await _makeRunStore({});
    final syncStore = await _makeSyncStore({});
    await runStore.addRun(_sampleFileRun());
    await syncStore.recordLink(
      key: dedupKey,
      entryId: 'e-run-marker',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
      hcId: 'run-marker',
    );
    await syncStore.recordSummary(
      dedupKey,
      WorkoutSessionSummary(
        exerciseType: 56,
        startMs: _startMs + 3 * 60 * _min,
        endMs: _startMs + 3 * 60 * _min + 30 * _min,
        entryId: 'e-run-marker',
        origin: WorkoutLinkOrigin.synced,
      ),
    );

    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          store: runStore,
          syncStore: syncStore,
          exerciseGrantedProbe: () async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final markedRow = find.byKey(const ValueKey(('runs_auto_v1', dedupKey)));
    expect(markedRow, findsOneWidget);
    expect(
      find.descendant(of: markedRow, matching: find.text('Health Connect')),
      findsOneWidget,
    );
    expect(find.text('File import'), findsOneWidget);
  });

  testWidgets('w3: tapping enriched auto row opens RunAutoDetailScreen with '
      'truthful labels; unenriched omits Avg HR', (tester) async {
    // Case 1: enriched type-56 summary
    final runStore1 = await _makeRunStore({});
    final syncStore1 = await _makeSyncStore({});

    await syncStore1.recordLink(
      key: 'hc:run-w3-enriched',
      entryId: 'e-w3-1',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
      hcId: 'run-w3-enriched',
    );
    await syncStore1.recordSummary(
      'hc:run-w3-enriched',
      WorkoutSessionSummary(
        exerciseType: 56,
        startMs: _startMs,
        endMs: _startMs + 35 * _min,
        kcalActive: 410,
        hrAvg: 154,
        hrMax: 181,
        entryId: 'e-w3-1',
        origin: WorkoutLinkOrigin.synced,
      ),
    );

    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          key: UniqueKey(),
          store: runStore1,
          syncStore: syncStore1,
          exerciseGrantedProbe: () async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Running'));
    await tester.pumpAndSettle();

    expect(find.byType(RunAutoDetailScreen), findsOneWidget);
    for (final label in ['Duration', 'Avg HR', 'Max HR', 'Calories']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    expect(find.text('Distance'), findsOneWidget);
    expect(find.text('Distance unavailable from Health Connect'), findsOneWidget);
    expect(find.text('Elapsed pace'), findsNothing);
    final detailTexts = _allTextStrings(tester);
    for (final forbidden in [
      'Avg pace',
      'Elevation',
      'Moving time',
      'Route',
    ]) {
      for (final t in detailTexts) {
        expect(
          t,
          isNot(contains(forbidden)),
          reason: 'detail text "$t" must not contain "$forbidden"',
        );
      }
    }

    // Case 2: unenriched type-56 summary
    final runStore2 = await _makeRunStore({});
    final syncStore2 = await _makeSyncStore({});

    await syncStore2.recordLink(
      key: 'hc:run-w3-bare',
      entryId: 'e-w3-2',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
      hcId: 'run-w3-bare',
    );
    await syncStore2.recordSummary(
      'hc:run-w3-bare',
      WorkoutSessionSummary(
        exerciseType: 56,
        startMs: _startMs,
        endMs: _startMs + 25 * _min,
        entryId: 'e-w3-2',
        origin: WorkoutLinkOrigin.synced,
      ),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          key: UniqueKey(),
          store: runStore2,
          syncStore: syncStore2,
          exerciseGrantedProbe: () async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Running'));
    await tester.pumpAndSettle();

    expect(find.byType(RunAutoDetailScreen), findsOneWidget);
    expect(find.text('Duration'), findsOneWidget);
    expect(find.text('Avg HR'), findsNothing);
  });

  testWidgets('w4: empty state reflects exerciseGrantedProbe result',
      (tester) async {
    final runStore1 = await _makeRunStore({});
    final syncStore1 = await _makeSyncStore({});

    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          key: UniqueKey(),
          store: runStore1,
          syncStore: syncStore1,
          exerciseGrantedProbe: () async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(kRunsEmptyStateWithAuto), findsOneWidget);

    final runStore2 = await _makeRunStore({});
    final syncStore2 = await _makeSyncStore({});

    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          key: UniqueKey(),
          store: runStore2,
          syncStore: syncStore2,
          exerciseGrantedProbe: () async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(kRunsEmptyState), findsOneWidget);
  });

  test('w5: owner switch over shared backing drops summaries and yields zero '
      'merged rows', () async {
    final sharedDisk = <String, String>{};
    final storeA = await _makeSyncStore(sharedDisk, owner: _ownerA);

    await storeA.recordLink(
      key: 'hc:owner-a-run',
      entryId: 'e-a-1',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
      hcId: 'owner-a-run',
    );
    await storeA.recordSummary(
      'hc:owner-a-run',
      WorkoutSessionSummary(
        exerciseType: 56,
        startMs: _startMs,
        endMs: _startMs + 30 * _min,
        kcalActive: 300,
        hrAvg: 150,
        hrMax: 175,
        entryId: 'e-a-1',
        origin: WorkoutLinkOrigin.synced,
      ),
    );

    final storeB = await _makeSyncStore(sharedDisk, owner: _ownerB);
    expect(storeB.summaries, isEmpty);
    expect(
      mergeRunsList(
        records: const [],
        links: storeB.links,
        summaries: storeB.summaries,
      ),
      isEmpty,
    );
  });
}
