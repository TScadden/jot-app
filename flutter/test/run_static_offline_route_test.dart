import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/features/tools/run_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/run_route_card.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

class _MapFixture implements RunBasemapProvider {
  _MapFixture(this.map);
  final RunVectorBasemap? map;
  RunMapViewport? requested;
  @override
  Future<RunVectorBasemap?> load(RunMapViewport viewport) async {
    requested = viewport;
    return map;
  }
}

const _route = [
  [
    RunRoutePoint(latitude: 43.734, longitude: 7.425),
    RunRoutePoint(latitude: 43.735, longitude: 7.426),
  ],
];

Widget _screen(RunRouteCard card) => MaterialApp(
  theme: notelDarkTheme(),
  home: Scaffold(
    appBar: AppBar(title: const Text('Run details')),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: card,
    ),
  ),
);

void main() {
  testWidgets('no map pack preserves the dark outline; zoom and reset work', (tester) async {
    final provider = _MapFixture(null);
    await tester.pumpWidget(_screen(RunRouteCard(segments: _route, provider: provider)));
    await tester.pumpAndSettle();
    expect(find.byType(RunRouteTrace), findsOneWidget);
    expect(find.text('Route outline, not a street map.'), findsOneWidget);
    expect(find.text(osmRunMapAttribution), findsNothing);
    expect(provider.requested, isNotNull);
    await tester.tap(find.byKey(const ValueKey('expand-gps-route')));
    await tester.pumpAndSettle();
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    viewer.transformationController!.value = Matrix4.diagonal3Values(2, 2, 1);
    await tester.drag(find.byType(InteractiveViewer), const Offset(-40, 0));
    await tester.pumpAndSettle();
    expect(viewer.transformationController!.value.getTranslation().x,
      lessThan(0));
    await tester.tap(find.text('Reset view'));
    await tester.pumpAndSettle();
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(), 1);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('account change or deleted route hides the plot on resume', (tester) async {
    var allowed = true;
    final provider = _MapFixture(null);
    final binding = tester.binding;
    await tester.pumpWidget(_screen(RunRouteCard(
      segments: _route, provider: provider, verifyOwner: () async => allowed,
    )));
    await tester.pumpAndSettle();
    expect(find.byType(RunRouteTrace), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('expand-gps-route')));
    await tester.pumpAndSettle();
    allowed = false;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(RunRouteTrace, skipOffstage: false), findsNothing);
    expect(find.text('Route unavailable.'), findsOneWidget);
  });

  testWidgets('renders real public paths and local attribution in the existing card', (tester) async {
    final packPath = Platform.environment['MONACO_PACK']!;
    final out = Platform.environment['MONACO_CAPTURE_OUT']!;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final proof = (await tester.runAsync(() async {
      await Directory(out).create(recursive: true);
      await (FontLoader('Roboto')
        ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'))).load();
      final icon = ByteData.sublistView(await File(
        Platform.environment['MATERIAL_ICONS_OTF']!).readAsBytes());
      await (FontLoader('MaterialIcons')..addFont(Future.value(icon))).load();
      final temp = await Directory.systemTemp.createTemp('tabs-proof-static');
      try {
        final provider = LocalRunBasemapProvider(directory: () async => temp);
        await provider.install(await File(packPath).readAsBytes());
        final candidates = await provider.load(RunMapViewport.fit(const [
          (latitude: 43.7310, longitude: 7.4228),
          (latitude: 43.7372, longitude: 7.4300),
        ], padding: .21));
        final route = _actualPublicWays(candidates!);
        final viewport = RunMapViewport.fit(
          route.expand((s) => s).map(
            (p) => (latitude: p.latitude, longitude: p.longitude)),
          aspectRatio: 324 / 190,
        );
        final map = await provider.load(viewport);
        expect(map?.attribution, osmRunMapAttribution);
        expect(map?.features, isNotEmpty);
        return (route: route, map: map);
      } finally {
        await temp.delete(recursive: true);
      }
    }))!;
    final key = GlobalKey();
    final distance = _length(proof.route.single);
    const pace = 535.0;
    final elapsed = (distance / 1609.344 * pace).round();
    final start = DateTime(2026, 12, 20, 8).millisecondsSinceEpoch;
    await tester.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
      theme: notelDarkTheme(),
      home: RunDetailScreen(
        routeMapProvider: _MapFixture(proof.map),
        run: RunRecord(
          id: 'public-street-fixture', sourceFormat: 'gpx',
          sourceFileName: 'demo.gpx', fileSha256: 'demo', fingerprint: 'demo',
          title: 'Monaco morning run · Demo', sportLabel: 'Run',
          startMs: start, endMs: start + elapsed * 1000, elapsedSec: elapsed,
          movingSec: null, distanceMeters: distance, paceSecPerMile: pace,
          avgHrBpm: null, maxHrBpm: null, calories: null, elevationGainM: null,
          hrSeries: const [], routeSegments: proof.route, entryId: null,
          entryLinkState: null, importedAtMs: start,
        ),
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text(osmRunMapAttribution), findsOneWidget);
    expect(find.byType(RunRouteTrace), findsNothing);
    await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$out/tabs-static-route.png').writeAsBytes(data.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
    await tester.tap(find.byKey(const ValueKey('expand-gps-route')));
    await tester.pumpAndSettle();
    expect(find.text(osmRunMapAttributionUrl), findsOneWidget);
  }, skip: !Platform.environment.containsKey('MONACO_PACK'));
}

typedef _Key = (int,int);

double _meters(_PointPair line) {
  final dx = (line.$1.longitude - line.$2.longitude) * .722;
  final dy = line.$1.latitude - line.$2.latitude;
  return math.sqrt(dx * dx + dy * dy) * 111195;
}
typedef _PointPair = (RunRoutePoint, RunRoutePoint);

double _length(List<RunRoutePoint> points) {
  var total = 0.0;
  for (var i = 1; i < points.length; i++) {
    total += _meters((points[i-1], points[i]));
  }
  return total;
}

/// Synthesizes a workout by walking only edges that exist in the public
/// OSM road/footway data. No invented cross-harbor jumps.
List<List<RunRoutePoint>> _actualPublicWays(RunVectorBasemap map) {
  final point = <_Key, RunRoutePoint>{};
  final edges = <_Key, Set<_Key>>{};
  bool inside(RunMapCoordinate p) => p.longitude >= 7.4228 && p.longitude <= 7.4300 &&
      p.latitude >= 43.7323 && p.latitude <= 43.7356;
  _Key add(RunMapCoordinate p) {
    final key = ((p.latitude * 10000000).round(), (p.longitude * 10000000).round());
    point[key] = RunRoutePoint(latitude: p.latitude, longitude: p.longitude);
    return key;
  }
  for (final feature in map.features) {
    if (feature.closed || !const {RunVectorKind.path, RunVectorKind.street, RunVectorKind.mainRoad}.contains(feature.kind)) {
      continue;
    }
    for (var i = 1; i < feature.points.length; i++) {
      final a = feature.points[i - 1], b = feature.points[i];
      if (!inside(a) || !inside(b)) continue;
      final v = add(a), next = add(b);
      if (v == next) continue;
      edges.putIfAbsent(v, () => {}).add(next);
      edges.putIfAbsent(next, () => {}).add(v);
    }
  }
  final starts = edges.keys.toList();
  var best = <RunRoutePoint>[];
  var bestDistance = 0.0;
  for (var i = 0; i < starts.length; i += math.max(1, starts.length ~/ 48)) {
    final start = starts[i];
    final queue = Queue<_Key>()..add(start);
    final parent = <_Key, _Key?>{start: null};
    final distance = <_Key, double>{start: 0};
    var furthest = start;
    while (queue.isNotEmpty) {
      final v = queue.removeFirst();
      for (final next in edges[v] ?? const <_Key>{}) {
        if (parent.containsKey(next)) continue;
        parent[next] = v;
        distance[next] = distance[v]! + _meters((point[v]!, point[next]!));
        if (distance[next]! > distance[furthest]!) furthest = next;
        queue.add(next);
      }
    }
    if (distance[furthest]! <= bestDistance) continue;
    final path = <RunRoutePoint>[];
    for (_Key? v = furthest; v != null; v = parent[v]) {
      path.add(point[v]!);
    }
    best = path.reversed.take(500).toList();
    bestDistance = _length(best);
  }
  expect(best.length, greaterThan(3));
  expect(bestDistance, greaterThan(150));
  return [best];
}
