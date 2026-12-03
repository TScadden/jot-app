import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_screen.dart';

/// Goes-up screen captures at 390 + 360 (ACCEPTANCE check 1):
/// one goes-up row, one gray row with the Nudge pill, one
/// blue-flame row. Output dir: $GOESUP_CAPTURE_OUT. When the
/// var is absent (plain full-suite runs) the harness is inert:
/// it returns before any capture work, following the repo's
/// env-gated harness pattern (the original
/// friend_streaks_capture_test.dart never force-unwraps its env
/// var, and lab_navbar_test.dart guards its env-gated output
/// with `if (out != null)`). When the var IS set, capture
/// behavior is exactly as before.
void main() {
  testWidgets('capture goes-up screen at 390/360', (tester) async {
    final outPath = Platform.environment['GOESUP_CAPTURE_OUT'];
    if (outPath == null) return;
    final outDir = Directory(outPath);
    await tester.runAsync(() => outDir.create(recursive: true));
    final rootKey = GlobalKey();
    await tester.runAsync(() async {
      final nunito = FontLoader('Nunito');
      nunito.addFont(rootBundle.load('assets/fonts/Nunito-Variable.ttf'));
      await nunito.load();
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
        final iconLoader = FontLoader('MaterialIcons');
        iconLoader.addFont(
          Future.value(ByteData.view(Uint8List.fromList(icons).buffer)),
        );
        await iconLoader.load();
      }
    });

    Future<void> capture(String name) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      late ui.Image image;
      await tester.runAsync(() async {
        image = await boundary.toImage(pixelRatio: 2.0);
      });
      final bytes = await tester.runAsync<Uint8List>(
        () async =>
            (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
                .asUint8List(),
      );
      await tester.runAsync(
        () => File('${outDir.path}/$name').writeAsBytes(bytes!),
      );
    }

    FriendStreakPairDto pair(String id, String name,
            {int count = 4,
            bool partnerDone = false,
            bool freeze = false,
            bool nudged = false}) =>
        FriendStreakPairDto(
          pairId: id,
          partner: FriendStreakPartnerDto(
              userId: 'u-$id', nickname: name, tag: '10001'),
          status: 'active',
          count: count,
          best: count,
          viewerFinishedToday: true,
          partnerFinishedToday: partnerDone,
          freezeKeptAlive: freeze,
          viewerNudgedToday: nudged,
        );

    final dto = FriendStreaksDto(pairs: [
      pair('p-both', 'Boston Scadden', count: 6, partnerDone: true),
      pair('p-gray', 'Mom', count: 3),
      pair('p-blue', 'Dad', count: 8, partnerDone: true, freeze: true),
    ]);

    Future<void> frame(int widthCss, String tag) async {
      tester.view.physicalSize = Size(widthCss * 2, 700 * 2);
      tester.view.devicePixelRatio = 2.0;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: RepaintBoundary(
            key: rootKey,
            child: FriendStreakGoesUpScreen(
              key: ValueKey('goesup-capture-$tag'),
              dto: dto,
              dayKey: '2026-12-03',
              clientTabsDate: '2026-12-03',
            ),
          ),
        ),
      );
      await tester.pump();
      await capture('goesup_$tag.png');
    }

    await frame(390, '390');
    await frame(360, '360');
    addTearDown(tester.view.reset);
  });
}
