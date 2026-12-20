import 'dart:async';
import 'dart:convert';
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
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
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


// Fictional geography only. Never used by a production consumer.
class _DemoBasemap implements RunBasemapProvider {
  int requests = 0;

  @override
  Future<RunVectorBasemap?> load(RunMapViewport viewport) async {
    requests++;
    RunMapCoordinate point(double x, double y) => (
      latitude: viewport.north + (viewport.south - viewport.north) * y,
      longitude: viewport.westUnwrapped +
          (viewport.eastUnwrapped - viewport.westUnwrapped) * x,
    );
    RunVectorFeature feature(RunVectorKind kind, List<(double, double)> xy,
      {bool closed = false}) => RunVectorFeature(kind: kind,
        points: xy.map((p) => point(p.$1, p.$2)).toList(), closed: closed);
    final features = <RunVectorFeature>[
      feature(RunVectorKind.park, const [(.04,.04), (.23,.02), (.25,.15), (.18,.26), (.04,.24)], closed: true),
      feature(RunVectorKind.park, const [(.72,.55), (.98,.52), (.97,.77), (.90,.83), (.78,.76)], closed: true),
      feature(RunVectorKind.water, const [(.71,.95), (.76,.87), (.85,.85),
        (.86,.71), (.94,.59), (1.04,.55), (1.05,.68), (.99,.70), (.91,.80),
        (.91,.91), (.82,.94), (.78,1.02)], closed: true),
      feature(RunVectorKind.mainRoad, const [(-.02,.35), (.22,.35), (.38,.33),
        (.49,.34), (.66,.36), (.80,.32), (1.03,.34)]),
      feature(RunVectorKind.mainRoad, const [(.52,-.06), (.49,.16), (.50,.34),
        (.56,.50), (.60,.69), (.66,.86), (.65,1.04)]),
      feature(RunVectorKind.mainRoad, const [(-.02,.80), (.20,.75), (.40,.76),
        (.60,.69), (.72,.69), (.84,.66), (.93,.57), (1.02,.53)]),
      for (final y in [.08,.17,.26,.44,.53,.62,.91])
        feature(RunVectorKind.street, [(-.02,y), (.22,y-.02),
          (.39,y+.01), (.56,y-.02), (.74,y), (1.04,y-.03)]),
      for (final x in [.08,.18,.26,.35,.43,.68,.77,.88,.98])
        feature(RunVectorKind.street, [(x,-.03), (x-.012,.25), (x+.018,.48),
          (x+.028,.68), (x+.016,.84), (x+.012,1.04)]),
      for (var row = 2; row < 8; row++)
        for (var col = 2; col < 10; col++)
          if ((row * 7 + col) % 5 != 0)
            feature(RunVectorKind.building, [
              (col*.087+.016, row*.104 + .012), (col*.087+.049, row*.104+.009),
              (col*.087+.050, row*.104+.031), (col*.087+.011, row*.104+.033),
            ], closed: true),
      feature(RunVectorKind.path, const [(.06,.20), (.09,.15), (.11,.10), (.17,.12), (.21,.17)]),
    ];
    return RunVectorBasemap(features: features,
      attribution: 'Demo basemap · fictional streets', attributionUrl: '');
  }
}

class _LoadedBasemap implements RunBasemapProvider {
  _LoadedBasemap(this.value);
  final RunVectorBasemap value;

  @override
  Future<RunVectorBasemap?> load(RunMapViewport viewport) async => value;
}

class _DelayedBasemap implements RunBasemapProvider {
  final result = Completer<RunVectorBasemap?>();

  @override
  Future<RunVectorBasemap?> load(RunMapViewport viewport) => result.future;
}

Future<void> pumpMap(WidgetTester tester, RunStore store, {
  GlobalKey? captureKey,
  Future<bool> Function()? verify,
  Future<RunHeatMapGeometry> Function(List<HeatRoute>)? calculate,
  RunBasemapProvider? basemapProvider,
  Future<bool> Function(BuildContext)? manageBasemap,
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
        basemapProvider: basemapProvider,
        manageBasemap: manageBasemap,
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
    expect(find.text('Route only · no offline street map here'), findsOneWidget);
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

  testWidgets('reads an installed offline street-pack file through the real provider',
      (tester) async {
    final store = newStore();
    await store.warmFromDisk(currentEmail: owner);
    await store.addRun(fixture('run'));
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('tabs-heatmap-pack-'),
    ))!;
    addTearDown(() => directory.delete(recursive: true));
    final provider = LocalRunBasemapProvider(directory: () async => directory);
    final fixtureBytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'tabs-osm-vector-1',
      'license': 'ODbL-1.0',
      'source': 'OpenStreetMap',
      'region': 'Synthetic map fixture',
      'bbox': [-101.10, 34.90, -100.90, 35.10],
      'features': [{
        'kind': 'street',
        'closed': false,
        'rings': [[[-101.08, 34.99], [-100.92, 34.99]]],
      }],
    })));
    await tester.runAsync(() => provider.install(fixtureBytes));
    final reopened = LocalRunBasemapProvider(directory: () async => directory);
    final installed = await tester.runAsync(() async {
      final view = buildRunHeatMap([
        [for (final line in store.runs.single.routeSegments)
          [for (final p in line) (latitude: p.latitude, longitude: p.longitude)]],
      ]).viewport!;
      final map = await reopened.load(view);
      expect(map?.features, hasLength(1));
      return map;
    });
    // Use the real decoded file result, without letting FakeAsync own the
    // provider's Flutter isolate callback during this paint assertion.
    await pumpMap(tester, store, basemapProvider: _LoadedBasemap(installed!));
    await tester.pumpAndSettle();
    expect(find.byKey(chart), findsOneWidget);
    expect(find.text(osmRunMapAttribution), findsOneWidget);
    expect(find.text('www.openstreetmap.org/copyright'), findsOneWidget);
    expect(find.text('Route only · no offline street map here'), findsNothing);
  });

  testWidgets('a saved local map never delays the route or survives removal', (tester) async {
    final store = newStore();
    await store.warmFromDisk(currentEmail: owner);
    await store.addRun(fixture('run'));
    final provider = _DelayedBasemap();
    await pumpMap(tester, store, basemapProvider: provider);
    await tester.pumpAndSettle();
    expect(find.byKey(chart), findsOneWidget);
    expect(find.text('Loading offline map…'), findsOneWidget);
    expect(await store.removeRoute('run'), isTrue);
    final delayed = await _DemoBasemap().load(RunMapViewport.fit(const [
      (latitude: 35.0, longitude: -101.0),
      (latitude: 35.01, longitude: -101.01),
    ]));
    provider.result.complete(delayed);
    await tester.pumpAndSettle();
    expect(find.byKey(chart), findsNothing);
    expect(find.text('Demo basemap · fictional streets'), findsNothing);
  });

  testWidgets('changing offline packs reloads the same private route', (tester) async {
    final store = newStore();
    await store.warmFromDisk(currentEmail: owner);
    await store.addRun(fixture('run'));
    final provider = _DemoBasemap();
    var managed = false;
    await pumpMap(tester, store, basemapProvider: provider,
      manageBasemap: (_) async { managed = true; return true; });
    await tester.pumpAndSettle();
    expect(provider.requests, 1);
    await tester.tap(find.byTooltip('Offline maps'));
    await tester.pumpAndSettle();
    expect(managed, isTrue);
    expect(provider.requests, 2);
    expect(find.byKey(chart), findsOneWidget);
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
    final provider = _DemoBasemap();
    await pumpMap(tester, store, captureKey: key, basemapProvider: provider,
      manageBasemap: (_) async => false);
    await tester.pumpAndSettle();
    expect(find.text('8 saved routes'), findsOneWidget);
    expect(find.text('Demo basemap · fictional streets'), findsOneWidget);
    expect(provider.requests, 1);
    if (capture.isNotEmpty) {
      Future<void> writeCapture(String path) async {
        await tester.runAsync(() async {
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(path).writeAsBytes(
            data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
          image.dispose();
        });
      }
      await writeCapture(capture);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await pumpMap(tester, store, captureKey: key,
        manageBasemap: (_) async => false);
      await tester.pumpAndSettle();
      expect(find.text('Route only · no offline street map here'), findsOneWidget);
      await writeCapture(capture.replaceFirst('.png', '-Route-Only.png'));
    }
  });
  final licensedInput = Platform.environment['TABS_LICENSED_HEAT_PACK'];
  final capturesLicensed = licensedInput != null && capture.isNotEmpty;
  late List<RunRecord> licensedRuns;
  late RunVectorBasemap licensedBasemap;
  if (licensedInput != null && capture.isNotEmpty) {
    setUpAll(() async {
      final directory = await Directory.systemTemp.createTemp('tabs-monaco-heat-');
      addTearDown(() => directory.delete(recursive: true));
      final local = LocalRunBasemapProvider(directory: () async => directory);
      await local.install(await File(licensedInput).readAsBytes());
      final streets = (await local.load(RunMapViewport.fit(const [
        (longitude: 7.423, latitude: 43.731),
        (longitude: 7.431, latitude: 43.737),
      ], aspectRatio: heatMapAspectRatio)))!;
    final nearby = <List<RunMapCoordinate>>[];
    final paths = streets.features.where((f) =>
      f.kind == RunVectorKind.mainRoad || f.kind == RunVectorKind.street);
    for (final path in paths) {
      var segment = <RunMapCoordinate>[];
      for (final point in path.points) {
        if (point.longitude >= 7.424 && point.longitude <= 7.430 &&
            point.latitude >= 43.732 && point.latitude <= 43.736) {
          segment.add(point);
        } else {
          if (segment.length >= 2) nearby.add(segment);
          segment = [];
        }
      }
      if (segment.length >= 2) nearby.add(segment);
    }
    final lengths = <List<RunMapCoordinate>, double>{
      for (final path in nearby) path: [
        for (var i = 1; i < path.length; i++)
          (path[i].longitude - path[i-1].longitude).abs() +
              (path[i].latitude - path[i-1].latitude).abs(),
      ].fold(0.0, (a, b) => a + b),
    };
    nearby.sort((a, b) => lengths[b]!.compareTo(lengths[a]!));
    expect(nearby.length, greaterThanOrEqualTo(4));

      licensedRuns = [];
    for (var i = 0; i < 8; i++) {
      final begin = now.subtract(Duration(days: i + 1)).millisecondsSinceEpoch;
      final record = RunRecord.fromJson({
        'id': 'invented-monaco-$i',
        'startMs': begin,
        'endMs': begin + 60000,
        'elapsedSec': 60,
        'distanceMeters': 1234,
        // A frequently repeated main stretch, plus one alternative street.
        'routeSegments': [
          for (final line in [nearby.first, nearby[1 + i % 3]])
            [for (final p in line) [p.latitude, p.longitude]],
        ],
      })!;
      licensedRuns.add(record);
    }

      final viewport = buildRunHeatMap([
        for (final run in licensedRuns)
          [for (final line in run.routeSegments)
            [for (final point in line)
              (latitude: point.latitude, longitude: point.longitude)]],
      ]).viewport!;
      licensedBasemap = (await local.load(viewport))!;
      expect(licensedBasemap.features, isNotEmpty);
    });
  }

  testWidgets('capture licensed public Monaco streets with invented workouts',
      (tester) async {
    NotelColors.setBrightness(Brightness.dark);
    await tester.runAsync(() async {
      final fonts = FontLoader('Roboto')
        ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await fonts.load();
      final icons = await File(Platform.environment['MATERIAL_ICONS_OTF']!).readAsBytes();
      await (FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons)))).load();
    });
    final store = newStore();
    await store.warmFromDisk(currentEmail: owner);
    for (final record in licensedRuns) {
      expect(await store.addRun(record), isTrue);
    }
    final key = GlobalKey();
    await pumpMap(tester, store, captureKey: key, basemapProvider: _LoadedBasemap(licensedBasemap),
      manageBasemap: (_) async => false);
    await tester.pumpAndSettle();
    expect(find.text(osmRunMapAttribution), findsOneWidget);
    expect(find.text('www.openstreetmap.org/copyright'), findsOneWidget);
    expect(find.text('8 saved routes'), findsOneWidget);
    await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(capture.replaceFirst('.png', '-Licensed-Monaco.png')).writeAsBytes(
        data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      image.dispose();
    });
  }, skip: !capturesLicensed);

}
