// Capture harness for the Dec 2026 Total cal ring gauge.
// Runs only when TOTAL_CAL_CAPTURE_OUT is set.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/features/home/home_mock_widgets.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

void main() {
  testWidgets('capture the Home rings with the Total cal gauge',
      (tester) async {
    final outPath = Platform.environment['TOTAL_CAL_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('TOTAL_CAL_CAPTURE_OUT unset — capture skipped');
      return;
    }
    final outDir = Directory(outPath)..createSync(recursive: true);

    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
    });

    tester.view.physicalSize = const Size(1080, 560);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: notelDarkTheme(),
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: RepaintBoundary(
            key: const ValueKey('shot'),
            child: ColoredBox(
              color: Colors.black,
              child: HomeVitalsRings(
              metrics: const [
                SnapshotMetric.calories,
                SnapshotMetric.sleepHours,
                SnapshotMetric.hrSpikes,
              ],
              vitals: null,
              readTodayHealth: (m, _) async =>
                  m == SnapshotMetric.calories ? 2106 : null,
              readTodaySpikes: (_) async => (value: 43, canonical: true),
                onMetricChanged: (_, _) {},
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')));
    final image = await boundary.toImage(pixelRatio: 3.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${outDir.path}/total_cal_ring.png')
        .writeAsBytesSync(Uint8List.view(bytes!.buffer));
  });
}
