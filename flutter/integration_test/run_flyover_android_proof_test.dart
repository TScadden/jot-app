import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:video_player/video_player.dart';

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
    final pack = await rootBundle.load('assets/flyover-proof/Tabs-Monaco.offline-map.json');
    final provider = LocalRunBasemapProvider.instance;
    await provider.install(pack.buffer.asUint8List(pack.offsetInBytes, pack.lengthInBytes));
    addTearDown(provider.remove);
    // Fictional test track; the roads and measured building heights come
    // from the certified OpenStreetMap provider pack selected for Monaco.
    const route = [[
      RunRoutePoint(latitude: 43.7322, longitude: 7.4231),
      RunRoutePoint(latitude: 43.7355, longitude: 7.4250),
      RunRoutePoint(latitude: 43.7363, longitude: 7.4270),
      RunRoutePoint(latitude: 43.7352, longitude: 7.4298),
      RunRoutePoint(latitude: 43.7320, longitude: 7.4296),
      RunRoutePoint(latitude: 43.7313, longitude: 7.4255),
      RunRoutePoint(latitude: 43.7322, longitude: 7.4231),
    ]];
    await tester.pumpWidget(MaterialApp(home: RunFlyoverScreen(
      route: route, title: 'Synthetic Saturday loop',
      stats: const [('Distance', '3.84 mi'), ('Duration', '34:13'), ('Avg pace', '8:55 /mi')],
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
