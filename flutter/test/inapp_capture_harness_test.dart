// In-app view capture harness (re-furniture package, Bram lane).
//
// Pumps DesignedReportPage with the founder 7-day payload
// (test/fixtures/result_7day_refreshed.json computed_metrics — the
// refreshed payload the preview sets share, fix round) in Light and Dark app
// modes and writes one tall RepaintBoundary PNG per mode, so the
// view's furniture can be eyeballed against the mock — the
// addendum flags this view as never sampled. (flutter_test's font
// renders glyphs as blocks; layout, cards, columns and color are
// what these captures evidence.)
//
// CI-harness fix (Dec 2026): the payload is vendored into the repo
// under test/fixtures/ and read package-relative, like every other
// fixture in this repo. The original ../../ path resolved into the
// package workspace that surrounded the local checkout, so the
// test passed locally and failed in every clean checkout (the
// ship-CI baseline gate caught it on the report package's ship).
// Outputs likewise land inside the package (build/harness/,
// gitignored) instead of outside the repo.
//
// Select the output set with --dart-define=CAPTURE_SET=before|after
// (writes to build/harness/inapp_before/ or
// build/harness/inapp_after/).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/weekly_report_v2.dart';
import 'package:tabs_lab/src/features/settings/designed_report_view.dart';

const _set = String.fromEnvironment('CAPTURE_SET', defaultValue: 'before');

ComputedMetrics founderMetrics() {
  final raw =
      File('test/fixtures/result_7day_refreshed.json').readAsStringSync();
  final doc = jsonDecode(raw) as Map<String, dynamic>;
  final m = ComputedMetrics.tryParse(doc['computed_metrics']);
  if (m == null) throw StateError('founder payload did not parse');
  return m;
}

void main() {
  for (final brightness in [Brightness.light, Brightness.dark]) {
    final mode = brightness == Brightness.light ? 'light' : 'dark';
    testWidgets('capture in-app view, founder 7-day, $mode', (tester) async {
      final capKey = GlobalKey();
      tester.view.physicalSize = const Size(800, 9000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: RepaintBoundary(
          key: capKey,
          child: DesignedReportPage(metrics: founderMetrics()),
        ),
      ));
      // Fixed pumps, not pumpAndSettle: a settle-wait after a drag
      // hung the first harness run (10-minute test timeout).
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final boundary =
          tester.renderObject(find.byKey(capKey)) as RenderRepaintBoundary;
      // toImage needs the real async zone inside a widget test.
      final image = await tester.runAsync(() => boundary.toImage());
      final data =
          await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.png));
      final outDir = Directory('build/harness/inapp_$_set')
        ..createSync(recursive: true);
      File('${outDir.path}/inapp_${mode}_full.png')
          .writeAsBytesSync(data!.buffer.asUint8List());
    });
  }
}
