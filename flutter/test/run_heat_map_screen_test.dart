import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/run_heat_map_geometry.dart';
import 'package:tabs_lab/src/features/tools/run_heat_map_screen.dart';
import 'package:tabs_lab/src/features/tools/runs_tool_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

const owner = 'runner@example.com';
final now = DateTime(2026, 12, 20, 12);
const chart = ValueKey('personal_heat_map_canvas');

RunStore newStore() {
  final disk = <String, String>{};
  return RunStore.testInstance()..debugSetStore(
    read: (key) async => disk[key],
    write: (key, value) async { disk[key] = value; },
    delete: (key) async { disk.remove(key); },
  );
}

RunRecord fixture(String id, {int daysAgo = 4, int variant = 0}) {
  final route = <List<double>>[];
  // Distinct invented loops with a repeating western out-and-back stretch.
  final paths = [
    const [[.2, .6], [.1, .46], [.12, .24], [.25, .14], [.48, .17],
      [.64, .24], [.78, .21], [.90, .34], [.92, .55], [.84, .72],
      [.69, .76], [.59, .88], [.38, .84], [.25, .72], [.2, .6]],
    const [[.2, .6], [.1, .46], [.12, .24], [.25, .14], [.48, .17],
      [.61, .38], [.56, .53], [.44, .62], [.35, .73], [.25, .72], [.2, .6]],
    const [[.2, .6], [.1, .46], [.12, .24], [.25, .14], [.43, .26],
      [.51, .40], [.57, .48], [.71, .53], [.83, .46], [.90, .34]],
    const [[.2, .6], [.1, .46], [.12, .24], [.25, .14], [.42, .25],
      [.41, .45], [.30, .47], [.2, .6], [.25, .72], [.36, .91], [.5, .95]],
  ];
  final path = paths[variant % paths.length];
  for (var i = 0; i < path.length - 1; i++) {
    for (var j = 0; j < 9; j++) {
      final f = j / 8;
      final x = ui.lerpDouble(path[i][0], path[i + 1][0], f)!;
      final y = ui.lerpDouble(path[i][1], path[i + 1][1], f)!;
      final curve = math.sin((f + i) * 2.5) * .014;
      route.add([35 - (y + curve) * .023, -101 + (x - curve) * .026]);
    }
  }
  final start = now.subtract(Duration(days: daysAgo)).millisecondsSinceEpoch;
  return RunRecord.fromJson({
    'id': id,
    'startMs': start,
    'endMs': start + 60000,
    'elapsedSec': 60,
    'distanceMeters': 1234,
    'routeSegments': [route],
  })!;
}

Future<void> pumpMap(WidgetTester tester, RunStore store, {
  GlobalKey? captureKey,
  Future<bool> Function()? verify,
  Future<RunHeatMapGeometry> Function(List<HeatRoute>)? calculate,
}) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(824, 1780);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(RepaintBoundary(
    key: captureKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: notelDarkTheme().copyWith(
        textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto'),
      ),
      home: RunHeatMapScreen(
        store: store,
        owner: owner,
        verifyOwner: verify ?? () async => true,
        now: () => now,
        calculate: calculate ?? (routes) async => buildRunHeatMap(routes),
      ),
    ),
  ));
}

void main() {
  test('overlap counts unique runs, not repeated passes inside one run', () {
    const segment = [(latitude: 35.0, longitude: -101.0),
      (latitude: 35.002, longitude: -100.99)];
    final map = buildRunHeatMap([
      [segment, segment, segment],
      [segment],
    ]);
    expect(map.peak, 2);
    expect(map.cells.map((c) => c.visits), everyElement(2));
  });

  testWidgets('the actual Runs dashboard opens the private heat map', (tester) async {
    final store = newStore();
    final workoutStore = WorkoutSyncStore.testInstance()..debugSetStore(
      read: (_) async => null,
      write: (_, _) async {},
    );
    await store.warmFromDisk(currentEmail: owner);
    await workoutStore.warmFromDisk(currentEmail: owner);
    await tester.pumpWidget(MaterialApp(
      home: RunsToolScreen(store: store, syncStore: workoutStore, now: () => now),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('runs_personal_heat_map')));
    await tester.pumpAndSettle();
    expect(find.byType(RunHeatMapScreen), findsOneWidget);
    expect(find.text('No saved routes in this range'), findsOneWidget);
  });

  testWidgets('empty saved routes and date filters are honest', (tester) async {
    final store = newStore();
    await store.warmFromDisk(currentEmail: owner);
    await store.addRun(fixture('old', daysAgo: 120));
    await pumpMap(tester, store);
    await tester.pumpAndSettle();
    expect(find.text('No saved routes in this range'), findsOneWidget);
    await tester.tap(find.text('All time'));
    await tester.pumpAndSettle();
    expect(find.byKey(chart), findsOneWidget);
    expect(find.text('1 saved route'), findsOneWidget);
  });

  testWidgets('removed route redacts an already open map', (tester) async {
    final store = newStore();
    await store.warmFromDisk(currentEmail: owner);
    await store.addRun(fixture('run'));
    await pumpMap(tester, store);
    await tester.pumpAndSettle();
    expect(find.byKey(chart), findsOneWidget);
    expect(await store.removeRoute('run'), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(chart), findsNothing);
    expect(find.text('No saved routes in this range'), findsOneWidget);
  });

  testWidgets('owner switch rejects stale heat computation', (tester) async {
    final store = newStore();
    await store.warmFromDisk(currentEmail: owner);
    await store.addRun(fixture('run'));
    final pending = Completer<RunHeatMapGeometry>();
    await pumpMap(tester, store, calculate: (_) => pending.future);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await store.clearIfOwnerMismatch('different@example.com');
    pending.complete(buildRunHeatMap([[[
      (latitude: 35.0, longitude: -101.0),
      (latitude: 35.01, longitude: -101.01),
    ]]]));
    await tester.pumpAndSettle();
    expect(find.byKey(chart), findsNothing);
    expect(find.text('Heat map unavailable'), findsOneWidget);
  });

  const capture = String.fromEnvironment('TABS_HEAT_CAPTURE');
  testWidgets('capture actual Tabs private heat map', (tester) async {
    final store = newStore();
    final key = GlobalKey();
    NotelColors.setBrightness(Brightness.dark);
    if (capture.isNotEmpty) {
      await tester.runAsync(() async {
        final fonts = FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await fonts.load();
        final iconPath = Platform.environment['MATERIAL_ICONS_OTF'];
        if (iconPath == null || iconPath.isEmpty) {
          throw StateError('Missing capture icon font');
        }
        final bytes = await File(iconPath).readAsBytes();
        await (FontLoader('MaterialIcons')
          ..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      });
    }
    await store.warmFromDisk(currentEmail: owner);
    for (var i = 0; i < 8; i++) {
      await store.addRun(fixture('demo-$i', daysAgo: i + 1, variant: i));
    }
    await pumpMap(tester, store, captureKey: key);
    await tester.pumpAndSettle();
    expect(find.text('8 saved routes'), findsOneWidget);
    if (capture.isNotEmpty) {
      await tester.runAsync(() async {
        final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(capture).writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }
  });
}
