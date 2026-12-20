import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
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

Widget app({required Future<bool?> Function() entitlement, double progress = 0,
    GlobalKey? capture}) => MaterialApp(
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
  )),
);

void main() {
  testWidgets('unknown or free cannot see the route; retry verifies membership', (tester) async {
    var calls = 0;
    await tester.pumpWidget(app(entitlement: () async => ++calls == 1 ? null : false));
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t verify Premium'), findsOneWidget);
    expect(find.text('PERSPECTIVE'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('A Tabs Premium feature'), findsOneWidget);
    expect(find.text('PERSPECTIVE'), findsNothing);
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
  });

  testWidgets('capture real fifteen-second Tabs route playback', (tester) async {
    final out = Platform.environment['RUN_FLYOVER_VIDEO_CAPTURE_OUT'];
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
    final key = GlobalKey();
    await tester.pumpWidget(app(entitlement: () async => true, capture: key));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Play'));
    await tester.pump();
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    const fps = 15;
    var previousUs = 0;
    for (var n = 0; n < fps * 15; n++) {
      final timeUs = (n * Duration.microsecondsPerSecond / fps).round();
      await tester.pump(Duration(microseconds: timeUs - previousUs));
      previousUs = timeUs;
      await tester.runAsync(() async {
        final shot = await boundary.toImage(pixelRatio: 1.85);
        final png = await shot.toByteData(format: ui.ImageByteFormat.png);
        shot.dispose();
        await File('$out/frame-${n.toString().padLeft(4, '0')}.png')
          .writeAsBytes(png!.buffer.asUint8List());
      });
    }
    expect(find.text('0:15 / 0:15'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 8)));
}
