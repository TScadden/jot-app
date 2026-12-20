import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_scene.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

class CappedVerifiedMap implements RunBasemapProvider {
  CappedVerifiedMap(this.map);
  final RunVectorBasemap map;
  @override
  Future<RunVectorBasemap?> load(RunMapViewport viewport) async => map;
}

void main() {
  testWidgets('capture actual in-app vector replay for a fictional Monaco route', (tester) async {
    final packPath = Platform.environment['MONACO_PACK']!;
    final out = Platform.environment['MONACO_CAPTURE_OUT']!;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const channel = MethodChannel('tabs/run_flyover');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => {'encode': true, 'save': true});
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final testMap = await tester.runAsync(() async {
      await Directory(out).create(recursive: true);
      await (FontLoader('Roboto')
        ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'))).load();
      final icon = ByteData.sublistView(await File(Platform.environment['MATERIAL_ICONS_OTF']!).readAsBytes());
      await (FontLoader('MaterialIcons')..addFont(Future.value(icon))).load();
      final temp = await Directory.systemTemp.createTemp('tabs-proof-monaco');
      try {
        final map = LocalRunBasemapProvider(directory: () async => temp);
        await map.install(await File(packPath).readAsBytes());
        final broad = RunMapViewport.fit(const [
          (latitude: 43.7310, longitude: 7.4228),
          (latitude: 43.7372, longitude: 7.4300),
        ], padding: .21);
        final candidates = await map.load(broad);
        expect(candidates, isNotNull);
        final route = _actualPublicWays(candidates!);
        final loaded = await map.load(RunFlyoverScene.viewport(route)!);
        expect(loaded?.attribution, osmRunMapAttribution);
        expect(loaded?.attributionUrl, osmRunMapAttributionUrl);
        expect(loaded!.features, isNotEmpty);
        return (route: route, map: loaded);
      } finally {
        await temp.delete(recursive: true);
      }
    });
    final proof = testMap!;
    final miles = (_length(proof.route.single) / 1609.344).toStringAsFixed(2);
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false,
      theme: notelDarkTheme(),
      home: RepaintBoundary(key: key, child: RunFlyoverScreen(
        route: proof.route, title: 'Monaco streets · demo run', initialProgress: 7 / 15,
        stats: [('Distance', '$miles mi'), ('Duration', '4:15'), ('Avg pace', '8:55 /mi')],
        verifyOwner: () async => true, entitlementLoader: () async => true,
        basemapProvider: CappedVerifiedMap(proof.map),
      ))));
    await tester.pumpAndSettle();
    expect(find.text('OFFLINE VECTOR MAP'), findsOneWidget);
    expect(find.textContaining(osmRunMapAttribution), findsOneWidget);
    expect(find.textContaining(osmRunMapAttributionUrl), findsOneWidget);
    expect(find.text('0:07 / 0:15'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final shot = await boundary.toImage(pixelRatio: 3);
      final png = await shot.toByteData(format: ui.ImageByteFormat.png);
      shot.dispose();
      await File('$out/Tabs-Dark-Chrome-Monaco-Street-Replay.png').writeAsBytes(png!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

typedef _Key = (int,int);

double _meters(RunFlyoverPointPair line) {
  final dx = (line.$1.longitude - line.$2.longitude) * .722;
  final dy = line.$1.latitude - line.$2.latitude;
  return math.sqrt(dx * dx + dy * dy) * 111195;
}
typedef RunFlyoverPointPair = (RunRoutePoint, RunRoutePoint);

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
      p.latitude >= 43.7310 && p.latitude <= 43.7372;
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
