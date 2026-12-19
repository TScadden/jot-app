import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_open_flow.dart';

/// Frame dump of the chest open flow (auto-presented, deferred
/// start), for the redesign review. Inert unless $CHEST_FRAMES_OUT
/// is set. Scripted: DAILY chest, tap 2 upgrades to STREAK
/// (CHEST_NO_UPGRADE=1: no upgrade, stays DAILY).
void main() {
  testWidgets('dump chest open frames', (tester) async {
    final outPath = Platform.environment['CHEST_FRAMES_OUT'];
    if (outPath == null) return;
    final outDir = Directory(outPath);
    await tester.runAsync(() => outDir.create(recursive: true));
    await tester.runAsync(() async {
      final roboto = FontLoader('Roboto');
      roboto.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      roboto.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await roboto.load();
      final iconsPath = Platform.environment['MATERIAL_ICONS_OTF'];
      if (iconsPath != null && await File(iconsPath).exists()) {
        final icons = await File(iconsPath).readAsBytes();
        final l = FontLoader('MaterialIcons');
        l.addFont(
          Future.value(ByteData.view(Uint8List.fromList(icons).buffer)),
        );
        await l.load();
      }
    });
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final rootKey = GlobalKey();
    final up = Platform.environment['CHEST_NO_UPGRADE'] != '1';
    await tester.pumpWidget(
      RepaintBoundary(
        key: rootKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'Roboto'),
          home: ChestOpenScreen(
            chest: const ChestItem(id: 'c1', tier: ChestTier.daily),
            deferredStart: true,
            opener: (_) async => ChestOpenResult(
              tapOutcomes: [false, up, false],
              finalTier: up ? ChestTier.streak : ChestTier.daily,
              gemsGranted: up ? 25 : 10,
              newBalance: up ? 340 : 325,
            ),
            onBalance: (_) {},
          ),
        ),
      ),
    );
    for (final f in [
      'chest_daily',
      'chest_daily_gold',
      'chest_streak',
      'chest_streak_gold',
    ]) {
      await tester.runAsync(
        () => precacheImage(
          AssetImage('assets/chests/$f.png'),
          rootKey.currentContext!,
        ),
      );
    }
    var frame = 0;
    Future<void> grab() async {
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final bytes = await tester.runAsync<Uint8List>(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List();
      });
      final name = 'f${(frame++).toString().padLeft(4, '0')}.png';
      await tester.runAsync(
        () => File('${outDir.path}/$name').writeAsBytes(bytes!),
      );
    }

    // 40 ms per frame (25 fps). Taps: chances at 1.0/1.8/2.6 s,
    // open at 3.8 s, then the 4.4 s open+reveal sequence and a hold.
    const tapFrames = {25, 45, 65, 95};
    for (var i = 0; i < 240; i++) {
      if (tapFrames.contains(i)) {
        await tester.tapAt(const Offset(195, 400));
      }
      await tester.pump(
        i == 0 ? Duration.zero : const Duration(milliseconds: 40),
      );
      await grab();
    }
  });
}
