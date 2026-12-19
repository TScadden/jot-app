import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_screen.dart';

/// Frame dump of the current streak celebration sequence, for the
/// redesign review. Inert unless $CELEB_FRAMES_OUT is set.
void main() {
  testWidgets('dump celebration frames', (tester) async {
    final outPath = Platform.environment['CELEB_FRAMES_OUT'];
    if (outPath == null) return;
    final milestone = Platform.environment['CELEB_MILESTONE'] == '1';
    final outDir = Directory(outPath);
    await tester.runAsync(() => outDir.create(recursive: true));
    await tester.runAsync(() async {
      final roboto = FontLoader('Roboto');
      roboto.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      roboto.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await roboto.load();
      final iconsFile = File(
        '${Platform.environment['HOME']}/workspace/flutter-sdk/bin/cache/'
        'artifacts/material_fonts/MaterialIcons-Regular.otf',
      );
      if (await iconsFile.exists()) {
        final icons = await iconsFile.readAsBytes();
        final l = FontLoader('MaterialIcons');
        l.addFont(Future.value(ByteData.view(Uint8List.fromList(icons).buffer)));
        await l.load();
      }
    });
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final rootKey = GlobalKey();
    final count = milestone ? 30 : 21;
    final data = StreakCelebrationData(
      count: count,
      previousCount: count - 1,
      isMilestoneDay: milestone,
      gemLines: const ['+5 gems for today'],
      week: [
        for (var i = 0; i < 7; i++)
          (
            label: ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'][i],
            counted: i <= 4,
            isToday: i == 4,
            restored: i == 1,
          ),
      ],
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: rootKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: StreakCelebrationScreen(data: data, shareFn: (_, _) async => true),
        ),
      ),
    );
    var frame = 0;
    Future<void> grab() async {
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final bytes = await tester.runAsync<Uint8List>(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        return (await image.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
      });
      final name = 'f${(frame++).toString().padLeft(4, '0')}.png';
      await tester.runAsync(() => File('${outDir.path}/$name').writeAsBytes(bytes!));
    }

    // 40 ms per frame (25 fps): 2.2 s sequence + 1.2 s hold.
    for (var i = 0; i < 85; i++) {
      await tester.pump(i == 0 ? Duration.zero : const Duration(milliseconds: 40));
      await grab();
    }
  });
}
