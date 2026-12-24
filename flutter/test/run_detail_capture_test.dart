// Capture harness for the Dec 2026 map-first Run details redesign.
// Runs only when RUN_DETAIL_CAPTURE_OUT is set.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/features/tools/run_detail_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

final int _start = DateTime(2026, 12, 24, 7, 42).millisecondsSinceEpoch;

/// A rectangular loop on a city grid, like the sample GPX.
List<List<RunRoutePoint>> _route() {
  const lat0 = 33.50920;
  const lon0 = -112.06650;
  const dLat = 0.01667;
  const dLon = 0.02520;
  const corners = [
    [lat0, lon0],
    [lat0, lon0 + dLon],
    [lat0 + dLat, lon0 + dLon],
    [lat0 + dLat, lon0],
    [lat0, lon0],
  ];
  final points = <RunRoutePoint>[];
  for (var i = 0; i < corners.length - 1; i++) {
    final a = corners[i];
    final b = corners[i + 1];
    for (var step = 0; step < 40; step++) {
      final t = step / 40;
      points.add(RunRoutePoint(
        latitude: a[0] + (b[0] - a[0]) * t,
        longitude: a[1] + (b[1] - a[1]) * t,
      ));
    }
  }
  points.add(const RunRoutePoint(latitude: lat0, longitude: lon0));
  return [points];
}

List<RunSplit> _splits() {
  const paces = [588, 532, 545, 561, 538];
  const hrs = [139, 152, 156, 158, 163];
  final splits = <RunSplit>[];
  var clock = _start;
  for (var i = 0; i < paces.length; i++) {
    splits.add(RunSplit(
      index: i + 1,
      distanceMeters: kRunSplitMeters,
      durationSec: paces[i],
      startMs: clock,
      avgHrBpm: hrs[i],
      elevationGainM: 5.0 + i * 2,
    ));
    clock += paces[i] * 1000;
  }
  splits.add(RunSplit(
    index: paces.length + 1,
    distanceMeters: 0.28 * kRunSplitMeters,
    durationSec: 150,
    startMs: clock,
    avgHrBpm: 168,
    elevationGainM: 2.0,
  ));
  return splits;
}

RunRecord _run() => RunRecord(
      id: 'capture',
      sourceFormat: 'gpx',
      sourceFileName: 'sample-run.gpx',
      fileSha256: 'sha',
      fingerprint: 'fp',
      title: 'Morning run',
      sportLabel: 'Running',
      startMs: _start,
      endMs: _start + 2870 * 1000,
      elapsedSec: 2870,
      movingSec: 2870,
      distanceMeters: 5.28 * kRunSplitMeters,
      paceSecPerMile: 544,
      avgHrBpm: 156,
      maxHrBpm: 171,
      calories: 612,
      elevationGainM: 30.5,
      hrSeries: [
        for (var i = 0; i <= 120; i++)
          HrSample(
            timeMs: _start + i * 24 * 1000,
            bpm: 110 +
                (46 * (i / 120)).round() +
                (i % 7) -
                (i > 90 ? 6 : 0),
          ),
      ],
      routeSegments: _route(),
      splits: _splits(),
      entryId: null,
      entryLinkState: null,
      importedAtMs: _start,
    );

Future<void> _shoot(
  WidgetTester tester,
  GlobalKey key,
  Directory outDir,
  String name,
) async {
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('${outDir.path}/$name.png')
        .writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  testWidgets('capture the Run details screen', (tester) async {
    final outPath = Platform.environment['RUN_DETAIL_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('RUN_DETAIL_CAPTURE_OUT unset — capture skipped');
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
    addTearDown(() => NotelColors.setBrightness(Brightness.dark));

    for (final brightness in [Brightness.dark, Brightness.light]) {
      NotelColors.setBrightness(brightness);
      final rootKey = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: rootKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            fontFamily: 'Roboto',
            brightness: brightness,
          ),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              devicePixelRatio: 3,
              padding: EdgeInsets.only(top: 24),
            ),
            child: RunDetailScreen(run: _run()),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final name = brightness == Brightness.dark ? 'dark' : 'light';
      await _shoot(tester, rootKey, outDir, 'run_detail_$name');

      // And the same screen scrolled to the stats table and HR chart.
      await tester.drag(find.byType(ListView), const Offset(0, -520));
      await tester.pumpAndSettle();
      await _shoot(tester, rootKey, outDir, 'run_detail_${name}_scrolled');
    }
  });
}
