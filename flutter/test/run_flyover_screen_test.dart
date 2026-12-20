import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

final route = [
  <RunRoutePoint>[
    for (final (x, y) in <(double, double)>[
      (-.48,.28),(-.34,.35),(-.17,.32),(-.04,.25),(.08,.16),(.10,.05),
      (.05,-.03),(-.07,-.07),(-.16,-.02),(-.22,-.10),(-.15,-.23),
      (-.04,-.32),(.13,-.34),(.25,-.30),(.38,-.18),(.46,-.04),
      (.38,.05),(.28,.08),(.31,.19),(.39,.29),(.31,.37),(.16,.38),(.08,.33),
    ]) RunRoutePoint(latitude: y * .025, longitude: x * .025),
  ],
];

class DemoOfflineMap implements RunBasemapProvider {
  int loads = 0;
  @override
  Future<RunVectorBasemap?> load(RunMapViewport view) async {
    loads++;
    RunMapCoordinate p(double x, double y) => (
      longitude: view.westUnwrapped + (view.eastUnwrapped - view.westUnwrapped) * x,
      latitude: view.north - (view.north - view.south) * y,
    );
    return RunVectorBasemap(features: [
      RunVectorFeature(kind: RunVectorKind.water, closed: true,
        points: [p(0, .05), p(.28, .10), p(.22, .3), p(0, .36)]),
      RunVectorFeature(kind: RunVectorKind.park, closed: true,
        points: [p(.64, .18), p(.97, .22), p(.96, .44), p(.61, .42)]),
      for (final y in [.23, .44, .64, .84])
        RunVectorFeature(kind: RunVectorKind.street,
          points: [p(0, y), p(.40, y - .05), p(1, y + .03)]),
      for (final x in [.22, .46, .69, .87])
        RunVectorFeature(kind: RunVectorKind.street,
          points: [p(x, 0), p(x - .06, .53), p(x + .09, 1)]),
      RunVectorFeature(kind: RunVectorKind.mainRoad,
        points: [p(0, .92), p(.34, .59), p(.58, .46), p(1, .42)]),
      for (final x in [.38, .52, .68, .81])
        for (final y in [.51, .68, .82])
          RunVectorFeature(kind: RunVectorKind.building, closed: true, heightMeters: 20,
            points: [p(x, y), p(x + .04, y), p(x + .04, y + .065), p(x, y + .065)]),
    ], attribution: 'Illustrative offline map fixture', attributionUrl: '');
  }
}

Widget app({required Future<bool?> Function() entitlement, double progress = 0,
    GlobalKey? capture, RunBasemapProvider? provider}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: capture == null ? notelDarkTheme() : notelDarkTheme().copyWith(
    textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto'),
    primaryTextTheme: notelDarkTheme().primaryTextTheme.apply(fontFamily: 'Roboto'),
  ),
  home: RepaintBoundary(key: capture, child: RunFlyoverScreen(
    key: ValueKey(progress),
    route: route,
    title: 'Saturday morning loop',
    stats: const [('Distance','5.21 mi'), ('Duration','43:12'), ('Avg pace','8:17 /mi')],
    verifyOwner: () async => true,
    entitlementLoader: entitlement,
    initialProgress: progress,
    basemapProvider: provider ?? DemoOfflineMap(),
  )),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('tabs/run_flyover');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() => messenger.setMockMethodCallHandler(channel, (call) async =>
      call.method == 'capability' ? {'encode': true, 'save': true} : null));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  testWidgets('unknown or free cannot see the route; retry verifies membership', (tester) async {
    var calls = 0;
    await tester.pumpWidget(app(entitlement: () async => ++calls == 1 ? null : false));
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t verify Premium'), findsOneWidget);
    expect(find.text('OFFLINE VECTOR MAP'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('A Tabs Premium feature'), findsOneWidget);
    expect(find.text('OFFLINE VECTOR MAP'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('verified member can play and scrub the actual route', (tester) async {
    await tester.pumpWidget(app(entitlement: () async => true));
    await tester.pumpAndSettle();
    expect(find.text('On-device route replay'), findsOneWidget);
    await tester.tap(find.byTooltip('Play'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('0:02 / 0:15'), findsOneWidget);
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline map toggle keeps same route and falls back honestly', (tester) async {
    final provider = DemoOfflineMap();
    await tester.pumpWidget(app(entitlement: () async => true, provider: provider));
    await tester.pumpAndSettle();
    expect(provider.loads, 1);
    expect(find.text('OFFLINE VECTOR MAP'), findsOneWidget);
    await tester.tap(find.text('Show offline map'));
    await tester.pumpAndSettle();
    expect(find.text('ROUTE ONLY · NO MAP IMAGERY'), findsOneWidget);
    expect(provider.loads, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unowned detail cannot open the animation', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: RunFlyoverButton(
      route: route, title: 'Example', stats: const [], verifyOwner: () async => false,
    ))));
    await tester.tap(find.text('3D route animation'));
    await tester.pumpAndSettle();
    expect(find.byType(RunFlyoverScreen), findsNothing);
  });

  testWidgets('capture actual Tabs 3D route animation preview', (tester) async {
    final out = Platform.environment['RUN_FLYOVER_CAPTURE_OUT'];
    if (out == null) return;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await Directory(out).create(recursive: true);
      await (FontLoader('Roboto')
        ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'))).load();
      final iconPath = Platform.environment['MATERIAL_ICONS_OTF'];
      if (iconPath == null) throw StateError('MaterialIcons font not configured');
      final iconFont = ByteData.sublistView(await File(iconPath).readAsBytes());
      await (FontLoader('MaterialIcons')..addFont(Future.value(iconFont))).load();
    });
    for (final t in [2, 7, 15]) {
      final key = GlobalKey();
      await tester.pumpWidget(app(
        entitlement: () async => true, progress: t / 15, capture: key,
      ));
      await tester.pumpAndSettle();
      expect(find.text('0:${t.toString().padLeft(2, '0')} / 0:15'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final shot = await boundary.toImage(pixelRatio: 3);
        final png = await shot.toByteData(format: ui.ImageByteFormat.png);
        shot.dispose();
        await File('$out/tabs-route-animation-${t.toString().padLeft(2, '0')}.png')
          .writeAsBytes(png!.buffer.asUint8List());
      });
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
