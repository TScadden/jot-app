import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/correlation_copy.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart';
import 'package:tabs_lab/src/features/home/patterns_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

void main() {
  testWidgets('capture approved real Patterns widget, synthetic data only',
      (tester) async {
    final out = Platform.environment['PATTERNS_CAPTURE_OUT'];
    if (out == null) return;
    InsightRecord record(String family, String split, List<InsightGroup> groups) =>
      InsightRecord(familyId: family, splitId: split,
        windowKey: correlationWindowKeyLast90,
        state: groups.isEmpty ? InsightState.unavailable : InsightState.progress,
        groups: groups, computedAtMs: 1, throughDate: '',
        inputFingerprint: 'synthetic-approved-design');
    final records = [
      record('F1', 'F1a', const [InsightGroup(label: f1aGroupALabel, n: 3),
        InsightGroup(label: f1aGroupBLabel, n: 8)]),
      record('F1', 'F1b', const [InsightGroup(label: f1bGroupALabel, n: 4),
        InsightGroup(label: f1bGroupBLabel, n: 9)]),
      record('F2', '', const []),
      record('F3', 'F3', const [InsightGroup(label: f3GroupALabel, n: 2),
        InsightGroup(label: f3GroupBLabel, n: 12)]),
      record('F4', 'F4', const [InsightGroup(label: f4GroupALabel, n: 2),
        InsightGroup(label: f4GroupBLabel, n: 7)]),
    ];
    tester.view.physicalSize = const Size(456, 1024);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final capture = GlobalKey();
    await tester.runAsync(() async {
      await Directory(out).create(recursive: true);
      await (FontLoader('PreviewRoboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'))).load();
      try {
        await (FontLoader('MaterialIcons')
            ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
      } catch (_) {}
    });
    final theme = notelDarkTheme();
    await tester.pumpWidget(RepaintBoundary(
      key: capture,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'PreviewRoboto'),
          primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: 'PreviewRoboto'),
        ),
        home: PatternsScreen(
          records: records,
          initialTab: PatternsScreenTab.dailyScore,
          isUnlimited: true,
          surfaceLoader: () async => null,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(correlationProgressRequirements), findsOneWidget);
    expect(find.text('11 / 14 days'), findsOneWidget);
    expect(find.text(correlationUnavailableF2Compact), findsOneWidget);
    expect(tester.takeException(), isNull);
    final boundary =
        capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final shot = await boundary.toImage(pixelRatio: 2);
      final data = await shot.toByteData(format: ui.ImageByteFormat.png);
      shot.dispose();
      await File('$out/Tabs-Patterns-Actual-Synthetic.png')
          .writeAsBytes(data!.buffer.asUint8List());
    });
  });
}
