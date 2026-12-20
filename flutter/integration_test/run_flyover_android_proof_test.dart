import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';
import 'package:video_player/video_player.dart';

Future<void> _until(WidgetTester tester, Finder finder, {int rounds = 800}) async {
  for (var i = 0; i < rounds; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 250));
  }
  expect(finder, findsOneWidget);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('produces and previews a native video, saves explicitly and clears on owner change', (tester) async {
    var owner = true;
    final stopwatch = Stopwatch()..start();
    final pack = await rootBundle.load('assets/flyover-proof/Tabs-Monaco.offline-map.json');
    final provider = LocalRunBasemapProvider.instance;
    await provider.install(pack.buffer.asUint8List(pack.offsetInBytes, pack.lengthInBytes));
    addTearDown(provider.remove);
    final broad = RunMapViewport.fit(const [
      (latitude: 43.7310, longitude: 7.4228),
      (latitude: 43.7372, longitude: 7.4300),
    ], padding: .21);
    final publicMap = await provider.load(broad);
    expect(publicMap, isNotNull);
    final route = _actualPublicWays(publicMap!);
    final miles = (_length(route.single) / 1609.344 * 100).round() / 100;
    final elapsed = (miles * 535).round();
    final time = '${elapsed ~/ 60}:${(elapsed % 60).toString().padLeft(2, '0')}';
    await tester.pumpWidget(MaterialApp(theme: notelDarkTheme(), home: RunFlyoverScreen(
      route: route, title: 'Monaco streets · demo run',
      stats: [('Distance', '${miles.toStringAsFixed(2)} mi'), ('Duration', time), ('Avg pace', '8:55 /mi')],
      verifyOwner: () async => owner, entitlementLoader: () async => true,
      basemapProvider: provider,
    )));
    await _until(tester, find.text('OFFLINE VECTOR MAP'), rounds: 100);
    expect(find.textContaining('© OpenStreetMap contributors'), findsOneWidget);
    expect(find.textContaining('https://www.openstreetmap.org/copyright'), findsOneWidget);
    await _until(tester, find.text('Create video'), rounds: 100);
    await tester.ensureVisible(find.text('Create video'));
    await tester.tap(find.text('Create video'));
    await _until(tester, find.byType(VideoPlayer));
    final preview = tester.widget<VideoPlayer>(find.byType(VideoPlayer));
    expect(preview.controller.value.duration.inMilliseconds, inInclusiveRange(14900,15100));
    final source = Uri.parse(preview.controller.dataSource);
    final file = source.scheme == 'file' ? File.fromUri(source) : File(preview.controller.dataSource);
    final recording = base64Encode(await file.readAsBytes());
    await tester.ensureVisible(find.text('Play video'));
    await tester.tap(find.text('Play video'));
    for (var i = 0; i < 30 && preview.controller.value.position.inMilliseconds < 450; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(preview.controller.value.position.inMilliseconds, greaterThanOrEqualTo(450));
    await preview.controller.pause();
    debugPrint('Native flyover encoded plus Flutter preview in ${stopwatch.elapsedMilliseconds}ms');
    await tester.ensureVisible(find.text('Save video'));
    await tester.tap(find.text('Save video'));
    await _until(tester, find.text('Saved to Movies/Tabs.'), rounds: 80);
    owner = false;
    await _until(tester, find.text('Couldn’t verify Premium'), rounds: 60);
    expect(find.byType(VideoPlayer), findsNothing);
    for (var i = 0; i < 20 && await file.exists(); i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(await file.exists(), isFalse);
    binding.reportData = {'synthetic_native_mp4': recording};
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(minutes: 6)));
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
