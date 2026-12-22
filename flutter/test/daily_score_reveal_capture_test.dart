import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Frame dump for the Daily Score reveal, for design review only.
/// Skipped unless SCORE_FRAMES_OUT names a directory:
///
///   SCORE_FRAMES_OUT=/tmp/score flutter test \
///     test/daily_score_reveal_capture_test.dart
///
/// Writes frame_000.png … at 20ms steps across the 1200ms reveal,
/// which ffmpeg turns into a GIF. Same harness shape as the streak
/// and chest capture tests.
void main() {
  final out = Platform.environment['SCORE_FRAMES_OUT'];
  if (out == null || out.isEmpty) {
    test('capture skipped (set SCORE_FRAMES_OUT)', () {});
    return;
  }

  setUpAll(() async {
    final dir = _materialFontsDir();
    if (dir == null) return;
    final loader = FontLoader('Roboto');
    Future<ByteData> load(String name) async =>
        ByteData.sublistView(await File('$dir/$name').readAsBytes());
    loader.addFont(load('Roboto-Regular.ttf'));
    loader.addFont(load('Roboto-Medium.ttf'));
    loader.addFont(load('Roboto-Bold.ttf'));
    loader.addFont(load('Roboto-Black.ttf'));
    await loader.load();
  });

  testWidgets('dump the reveal frames', (tester) async {
    tester.view.physicalSize = const Size(600, 600);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: Scaffold(
          backgroundColor: NotelColors.background,
          body: RepaintBoundary(
            key: key,
            child: const Center(
              child: DailyScoreFace(
                score: 78,
                size: 84,
                showInnerLabel: true,
                reveal: ScoreReveal.onAppear,
              ),
            ),
          ),
        ),
      ),
    );

    Directory(out).createSync(recursive: true);
    for (var i = 0; i <= 60; i++) {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      // toImage needs real async: inside the fake-async test zone
      // its future never completes.
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2.0);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$out/frame_${i.toString().padLeft(3, '0')}.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await tester.pump(const Duration(milliseconds: 20));
    }
  });
}

String? _materialFontsDir() {
  bool hasRoboto(String dir) =>
      File('$dir/Roboto-Regular.ttf').existsSync() &&
      File('$dir/Roboto-Black.ttf').existsSync();

  final env = Platform.environment['FLUTTER_ROOT'];
  if (env != null) {
    final candidate = '$env/bin/cache/artifacts/material_fonts';
    if (hasRoboto(candidate)) return candidate;
  }
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 10; i++) {
    final candidate = '${dir.path}/bin/cache/artifacts/material_fonts';
    if (hasRoboto(candidate)) return candidate;
    final alt = '${dir.path}/artifacts/material_fonts';
    if (hasRoboto(alt)) return alt;
    dir = dir.parent;
  }
  return null;
}
