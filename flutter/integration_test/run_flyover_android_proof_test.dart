import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:video_player/video_player.dart';

class _OfflineFixture implements RunBasemapProvider {
  @override
  Future<RunVectorBasemap?> load(RunMapViewport view) async {
    RunMapCoordinate p(double x, double y) => (
      longitude: view.westUnwrapped + (view.eastUnwrapped - view.westUnwrapped) * x,
      latitude: view.north - (view.north - view.south) * y,
    );
    return RunVectorBasemap(features: [
      RunVectorFeature(kind: RunVectorKind.park, closed: true,
        points: [p(.51, .15),p(.92, .17),p(.95, .48),p(.55, .43)]),
      RunVectorFeature(kind: RunVectorKind.water, closed: true,
        points: [p(0, 0),p(.22, .13),p(.29, .30),p(0, .38)]),
      for (final y in [.25, .48, .72, .90])
        RunVectorFeature(kind: RunVectorKind.street,
          points: [p(0, y), p(.48, y - .06), p(1, y + .05)]),
      for (final x in [.28, .53, .78])
        RunVectorFeature(kind: RunVectorKind.mainRoad,
          points: [p(x, 0), p(x - .06, .45), p(x + .13, 1)]),
      RunVectorFeature(kind: RunVectorKind.building, closed: true, heightMeters: 26,
        points: [p(.65,.63),p(.75,.63),p(.75,.73),p(.65,.73)]),
    ], attribution: 'Synthetic Offline Map · Tabs demo', attributionUrl: '');
  }
}

Future<void> _until(WidgetTester tester, Finder finder, {int rounds = 800}) async {
  for (var i = 0; i < rounds; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 250));
  }
  expect(finder, findsOneWidget);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('produces and previews a native video, saves explicitly and clears on owner change', (tester) async {
    var owner = true;
    final stopwatch = Stopwatch()..start();
    const route = [[
      RunRoutePoint(latitude: .003, longitude: -.006),
      RunRoutePoint(latitude: .006, longitude: -.003),
      RunRoutePoint(latitude: .004, longitude: .001),
      RunRoutePoint(latitude: .007, longitude: .005),
      RunRoutePoint(latitude: .002, longitude: .007),
      RunRoutePoint(latitude: -.003, longitude: .002),
      RunRoutePoint(latitude: -.007, longitude: .004),
      RunRoutePoint(latitude: -.006, longitude: -.005),
      RunRoutePoint(latitude: -.001, longitude: -.002),
      RunRoutePoint(latitude: .003, longitude: -.006),
    ]];
    await tester.pumpWidget(MaterialApp(home: RunFlyoverScreen(
      route: route, title: 'Synthetic Saturday loop',
      stats: const [('Distance', '3.84 mi'), ('Duration', '34:13'), ('Avg pace', '8:55 /mi')],
      verifyOwner: () async => owner, entitlementLoader: () async => true,
      basemapProvider: _OfflineFixture(),
    )));
    await _until(tester, find.text('OFFLINE VECTOR MAP'), rounds: 100);
    await _until(tester, find.text('Create video'), rounds: 100);
    await tester.ensureVisible(find.text('Create video'));
    await tester.tap(find.text('Create video'));
    await _until(tester, find.byType(VideoPlayer));
    final preview = tester.widget<VideoPlayer>(find.byType(VideoPlayer));
    expect(preview.controller.value.duration.inMilliseconds, inInclusiveRange(14900,15100));
    final source = Uri.parse(preview.controller.dataSource);
    final file = source.scheme == 'file' ? File.fromUri(source) : File(preview.controller.dataSource);
    final support = await getApplicationSupportDirectory();
    await file.copy('${support.path}/flyover-proof.mp4');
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
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(minutes: 6)));
}
