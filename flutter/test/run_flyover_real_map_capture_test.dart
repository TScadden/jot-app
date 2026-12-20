import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_scene.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';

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
    const route = [[
      RunRoutePoint(latitude: 43.7322, longitude: 7.4231),
      RunRoutePoint(latitude: 43.7355, longitude: 7.4250),
      RunRoutePoint(latitude: 43.7363, longitude: 7.4270),
      RunRoutePoint(latitude: 43.7352, longitude: 7.4298),
      RunRoutePoint(latitude: 43.7320, longitude: 7.4296),
      RunRoutePoint(latitude: 43.7313, longitude: 7.4255),
      RunRoutePoint(latitude: 43.7322, longitude: 7.4231),
    ]];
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
        final loaded = await map.load(RunFlyoverScene.viewport(route)!);
        expect(loaded?.attribution, osmRunMapAttribution);
        expect(loaded?.attributionUrl, osmRunMapAttributionUrl);
        expect(loaded!.features.any((f) => f.heightMeters != null), true);
        return loaded;
      } finally {
        await temp.delete(recursive: true);
      }
    });
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false,
      home: RepaintBoundary(key: key, child: RunFlyoverScreen(
        route: route, title: 'Monaco loop · demo run', initialProgress: 7 / 15,
        stats: const [('Distance', '2.18 mi'), ('Duration', '19:26'), ('Avg pace', '8:55 /mi')],
        verifyOwner: () async => true, entitlementLoader: () async => true,
        basemapProvider: CappedVerifiedMap(testMap!),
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
      await File('$out/Tabs-Real-Monaco-Route-Preview.png').writeAsBytes(png!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
