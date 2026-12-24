// Capture harness for the Dec 2026 "battery shows with the Daily Score" change.
// Runs only when BATTERY_CAPTURE_OUT is set.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/features/home/energy_battery_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';

void main() {
  testWidgets('capture the Battery screen just after the score lands',
      (tester) async {
    final outPath = Platform.environment['BATTERY_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('BATTERY_CAPTURE_OUT unset — capture skipped');
      return;
    }
    final outDir = Directory(outPath)..createSync(recursive: true);

    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      final iconPath = Platform.environment['MATERIAL_ICONS_OTF'];
      if (iconPath != null) {
        final bytes = await File(iconPath).readAsBytes();
        final icons = FontLoader('MaterialIcons');
        icons.addFont(
            Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)));
        await icons.load();
      }
    });

    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final data = BatteryBreakdownData(
      mode: BatteryStackMode.active,
      remainingPercent: 85,
      startPercent: 85,
      spentPercent: 0,
      pace: BatteryPace.onPace,
      paceTickPercent: 78,
      zoneMinutesRest: 0,
      zoneMinutesSteady: 0,
      zoneMinutesHigh: 0,
      zoneMinutesPeak: 0,
      sentence: BatteryBreakdownData.resolveSentence(
        hold: BatteryHold.none,
        startPercent: 85,
        scoreValue: 85,
        euSpent: 0,
        remainingPercent: 85,
      ),
    );

    final rootKey = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: rootKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto'),
        home: MediaQuery(
          data: const MediaQueryData(
              size: Size(390, 844),
              devicePixelRatio: 3,
              padding: EdgeInsets.only(top: 24)),
          child: EnergyBatteryScreen(data: data),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final boundary =
        rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${outDir.path}/battery_at_score.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
