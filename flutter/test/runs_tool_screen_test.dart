import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_file_picker.dart';
import 'package:tabs_lab/src/data/run_import_service.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/run_share_card.dart';
import 'package:tabs_lab/src/features/tools/run_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/runs_tool_screen.dart';

/// Runs screens pins (SPEC.md; Juno §D/§E verbatim): tile-level
/// strings, empty state, list render, the preview dialog's exact
/// copy, the error dialogs, the detail labels, and the delete
/// confirmation + Undo restoring both surfaces.

const _owner = 'a@example.com';
final _startMs = DateTime.parse('2026-11-20T14:00:00Z').millisecondsSinceEpoch;

class _FakePicker extends RunFilePicker {
  PickedRunFile? next;
  @override
  Future<PickedRunFile?> pickRunFile() async => next;
}

ParsedRun _parsed({
  int? movingSec = 2700,
  int? calories = 612,
  double? elevation = 40,
  bool withHr = true,
}) =>
    ParsedRun(
      format: RunFileFormat.gpx,
      fileName: 'run.gpx',
      title: 'Morning Run',
      sportLabel: 'Running',
      startMs: _startMs,
      endMs: _startMs + 2820 * 1000,
      elapsedSec: 2820,
      movingSec: movingSec,
      distanceMeters: 8046.72,
      avgHrBpm: withHr ? 152 : null,
      maxHrBpm: withHr ? 178 : null,
      calories: calories,
      elevationGainM: elevation,
      hrSeries: const [],
      fileSha256: 'sha-screen',
      fingerprint: 'fp-screen',
    );

class _Harness {
  final storeDisk = <String, String>{};
  final outboxDisk = <String, String>{};
  late final RunStore store;
  late final WorkoutSyncStore syncStore;
  late final LogEntryOutbox outbox;
  final picker = _FakePicker();

  Future<void> init() async {
    store = RunStore.testInstance();
    store.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async => storeDisk[k] = v,
      delete: (k) async => storeDisk.remove(k),
    );
    await store.warmFromDisk(currentEmail: _owner);
    syncStore = WorkoutSyncStore.testInstance();
    final syncDisk = <String, String>{};
    syncStore.debugSetStore(read: (k) async => syncDisk[k], write: (k, v) async => syncDisk[k] = v,
      delete: (k) async => syncDisk.remove(k));
    await syncStore.warmFromDisk(currentEmail: _owner);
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
        fetchEntries: () async => const [],
        fetchCategories: () async => const [
          QuickLogCategory(
            id: '5',
            name: 'Exercise',
            icon: 'circle',
            colorHex: '#4ECDC4',
            isDefault: false,
            sortOrder: 2,
          ),
        ],
        allocateId: () => outbox.allocateEntryId(ownerEmail: _owner),
        stageEntry: (entry, {required bool serverKnown}) =>
            outbox.stage(entry, serverKnown: serverKnown, ownerEmail: _owner),
        flushOutbox: () async {},
        cancelPending: (id) => outbox.cancel(id, ownerEmail: _owner),
        restorePending: (record) =>
            outbox.restore(record, ownerEmail: _owner),
        deleteOnServer: (id) async => true,
        nowMs: () => 999000,
      );

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RunsToolScreen(
          store: store,
          service: service(),
          picker: picker,
          syncStore: syncStore,
          now: () => DateTime(2026, 12, 20),
          parseFile: ({required bytes, required fileName}) async => parseRunFile(bytes: bytes, fileName: fileName),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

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

Future<List<int>> _fixtureBytes(String name) =>
    File('test/fixtures/runs/$name').readAsBytes();

Future<void> pumpRunDeletion(WidgetTester tester) =>
    _deleteRun(tester, _Harness());

Future<void> _deleteRun(WidgetTester tester, _Harness h) async {
  await h.init();
  await h.service().importParsed(_parsed());
  await h.pumpScreen(tester);
  await tester.tap(find.text('5.00 mi'));
  await tester.pumpAndSettle();
  await tester.tap(find.byIcon(Icons.delete_outline));
  await tester.pumpAndSettle();
  expect(find.text('Delete this run?'), findsOneWidget);
  expect(
    find.text(
        'This removes this run from Runs and deletes its linked History entry.'),
    findsOneWidget,
  );
  await tester.tap(find.text('Delete'));
  // Bounded stepping: the delete chain (dialog pop, service
  // delete, route exit) resolves over several frames; stay
  // well inside the snackbar's dismissal window.
  for (var i = 0;
      i < 20 && find.byType(RunDetailScreen).evaluate().isNotEmpty;
      i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Juno D1 preview body is the verbatim ruled string', () {
    expect(kRunPreviewBody, contains('GPS route is discarded unless'));
    expect(kRunPreviewBody, contains('never GPS coordinates'));
    expect(kRunDuplicateBody,
        'This run was already imported. No new run or History entry was added.');
    expect(kRunsEmptyState,
        'No activities yet. Connect workouts or import a run file to get started.');
    expect(kRunDeleteBody,
        'This removes this run from Runs and deletes its linked History entry.');
    expect(kRunNoHeartRate, 'No heart rate in this file.');
  });

  testWidgets('empty state, title, and upload label (Juno E)',
      (tester) async {
    final h = _Harness();
    await h.init();
    await h.pumpScreen(tester);
    expect(find.text('Runs'), findsOneWidget);
    expect(find.text('Import run file'), findsOneWidget);
    expect(
      find.text(
          'No activities yet. Connect workouts or import a run file to get started.'),
      findsOneWidget,
    );
  });

  testWidgets(
      'list row renders date, distance, duration, pace, avg HR — '
      'distance on the primary line, date on the secondary '
      '(UXPeak fix, Nov 29 2026)', (tester) async {
    final h = _Harness();
    await h.init();
    await h.service().importParsed(_parsed());
    await h.pumpScreen(tester);
    // Primary line: distance alone, stepped up (15sp bold).
    final primary = tester.widget<Text>(find.text('5.00 mi'));
    expect(primary.style?.fontSize, 15);
    expect(primary.style?.fontWeight, FontWeight.bold);
    // Secondary line: date first, then duration, pace, avg HR.
    // Pace derives from moving time when derived (2700 s / 5 mi).
    final secondary = tester.widget<Text>(
        find.text('Nov 20, 2026 · 47:00 · 9:00/mi · avg HR 152'));
    expect(secondary.style?.fontSize, 12);
    expect(secondary.style?.fontWeight, isNot(FontWeight.bold));
    // The primary line sits above the secondary line.
    expect(
      tester.getTopLeft(find.text('5.00 mi')).dy,
      lessThan(
          tester.getTopLeft(find.text('Nov 20, 2026 · 47:00 · 9:00/mi · avg HR 152')).dy),
    );
  });

  testWidgets('detail shows Juno labels, Moving time only when derived, '
      'and no Route anything', (tester) async {
    final h = _Harness();
    await h.init();
    await h.service().importParsed(_parsed());
    await h.pumpScreen(tester);
    await tester.tap(find.text('5.00 mi'));
    await tester.pumpAndSettle();
    expect(find.byType(RunDetailScreen), findsOneWidget);
    // The header now names the run, not the screen, and Distance, Time and
    // Avg pace are the pills over the map rather than table rows.
    expect(find.text('Run details'), findsNothing);
    expect(find.text('Nov 20, 2026'), findsOneWidget);
    for (final label in [
      'Distance',
      'Time',
      'Moving time',
      'Avg pace',
      'Avg HR',
      'Max HR',
      'Elevation gain',
      'Calories',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('5.00 mi'), findsOneWidget);
    expect(find.text('47:00'), findsOneWidget); // Duration = wall clock
    expect(find.text('45:00'), findsOneWidget); // Moving time, separate
    expect(find.textContaining('Route'), findsNothing);
  });

  testWidgets('detail omits underived stats and shows the no-HR line',
      (tester) async {
    final h = _Harness();
    await h.init();
    await h.service().importParsed(
        _parsed(movingSec: null, calories: null, elevation: null,
            withHr: false));
    await h.pumpScreen(tester);
    await tester.tap(find.text('5.00 mi'));
    await tester.pumpAndSettle();
    expect(find.text('Moving time'), findsNothing);
    expect(find.text('Calories'), findsNothing);
    expect(find.text('Elevation gain'), findsNothing);
    expect(find.text('Avg HR'), findsNothing);
    expect(find.text('No heart rate in this file.'), findsOneWidget);
    expect(find.textContaining('Route'), findsNothing);
  });

  testWidgets('upload flow: preview copy verbatim, confirm imports',
      (tester) async {
    final h = _Harness();
    await h.init();
    await h.pumpScreen(tester);
    final basicBytes =
        await tester.runAsync(() => _fixtureBytes('run_basic.gpx'));
    h.picker.next = PickedRunFile(
      name: 'run_basic.gpx',
      bytes: Uint8List.fromList(basicBytes!),
    );
    await tester.tap(find.text('Import run file'));
    await tester.pumpAndSettle();
    expect(find.text('Import this run?'), findsOneWidget);
    expect(find.text('run_basic.gpx'), findsOneWidget);
    expect(find.text('Nov 20, 2026 · 0.62 mi · 9:00'), findsOneWidget);
    expect(find.text(kRunPreviewBody), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Import run'), findsOneWidget);

    await tester.tap(find.text('Import run'));
    await tester.pumpAndSettle();
    expect(find.text('Import this run?'), findsNothing);
    // The imported run is listed, read back from the store
    // (primary line = its distance; the date rides the
    // secondary line since the Nov 29, 2026 UXPeak fix).
    expect(find.text('0.62 mi'), findsOneWidget);
    expect((await h.freshStore()).runs, hasLength(1));
    expect(h.outbox.entries.single.chips, 'Workout, Run Import');
  });

  testWidgets('uploading the same file again shows Already imported',
      (tester) async {
    final h = _Harness();
    await h.init();
    await h.service().importParsed(_parsed());
    await h.pumpScreen(tester);
    // Same content as the seeded import is a different fixture;
    // use the service-level duplicate: re-pick the basic GPX
    // twice through the UI instead.
    final basicBytes =
        await tester.runAsync(() => _fixtureBytes('run_basic.gpx'));
    h.picker.next = PickedRunFile(
      name: 'run_basic.gpx',
      bytes: Uint8List.fromList(basicBytes!),
    );
    await tester.tap(find.text('Import run file'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import run'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import run file'));
    await tester.pumpAndSettle();
    expect(find.text('Already imported'), findsOneWidget);
    expect(
      find.text(
          'This run was already imported. No new run or History entry was added.'),
      findsOneWidget,
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect((await h.freshStore()).runs, hasLength(2));
  });

  testWidgets('malformed file shows the D3 dialog', (tester) async {
    final h = _Harness();
    await h.init();
    await h.pumpScreen(tester);
    final malformedBytes =
        await tester.runAsync(() => _fixtureBytes('run_malformed.tcx'));
    h.picker.next = PickedRunFile(
      name: 'run_malformed.tcx',
      bytes: Uint8List.fromList(malformedBytes!),
    );
    await tester.tap(find.text('Import run file'));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't import this file"), findsOneWidget);
    expect(
      find.text(
          "This file couldn't be read as a GPX, TCX or FIT run. It may be damaged or in a different format. No run was imported and no History entry was added."),
      findsOneWidget,
    );
  });

  testWidgets('truncated FIT file is rejected without importing', (tester) async {
    final h = _Harness();
    await h.init();
    await h.pumpScreen(tester);
    h.picker.next = PickedRunFile(
      name: 'device.fit',
      bytes: Uint8List.fromList([
        14, 32, 0, 0, 0, 0, 0, 0, 0x2E, 0x46, 0x49, 0x54, 0, 0,
        ...List.filled(32, 0),
      ]),
    );
    await tester.tap(find.text('Import run file'));
    await tester.pumpAndSettle();
    expect(find.text(kRunMalformedTitle), findsOneWidget);
    expect(find.text(kRunMalformedBody), findsOneWidget);
    expect((await h.freshStore()).runs, isEmpty);
  });

  testWidgets('share preview omits GPS and heart rate by default', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: RunSharePreview(
      stats: [('Distance', '5.00 mi'), ('Avg HR', '152 bpm')],
      route: [[RunRoutePoint(latitude: 40, longitude: -111),
        RunRoutePoint(latitude: 40.1, longitude: -111.1)]],
    )));
    final initial = tester.widget<RunShareCard>(find.byType(RunShareCard));
    expect(initial.route, isEmpty);
    expect(initial.stats, [('Distance', '5.00 mi')]);
    await tester.ensureVisible(find.text('Include GPS route'));
    await tester.tap(find.text('Include GPS route'));
    await tester.pumpAndSettle();
    expect(tester.widget<RunShareCard>(find.byType(RunShareCard)).route, hasLength(1));
    expect(tester.widget<RunShareCard>(find.byType(RunShareCard)).stats, [('Distance', '5.00 mi')]);
  });

  testWidgets('export card boundary has genuinely transparent pixels', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: RepaintBoundary(
      key: key, child: const RunShareCard(stats: [('Distance', '5.00 mi')])))));
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final result = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.getUint8(3);
    });
    expect(result, 0);
  });

  testWidgets('delete in Runs: D5 confirmation, snackbar Undo restores '
      'record AND entry', (tester) async {
    final h = _Harness();
    await _deleteRun(tester, h);
    // Back on the list; the run is gone and the snackbar offers Undo.
    expect(find.byType(RunDetailScreen), findsNothing);
    expect(find.text('Run deleted'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect((await h.freshStore()).runs, isEmpty);
    expect(h.outbox.entries, isEmpty);

    await tester.tap(find.text('Undo'));
    for (var i = 0;
        i < 20 && find.text('5.00 mi').evaluate().isEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('5.00 mi'), findsOneWidget);
    expect((await h.freshStore()).runs, hasLength(1));
    expect(h.outbox.entries, hasLength(1));
  });
}
