// Capture harness for the Profile Streak + Gems cards (Dec 2026,
// Tyson's option C). Runs only when PROFILE_CAPTURE_OUT is set.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/features/profile/profile_screen.dart';

import 'profile_tiles_test.dart' as tiles;
import 'settings_r29_test.dart' as r29;

void main() {
  testWidgets('capture Profile with the Streak and Gems cards',
      (tester) async {
    final outPath = Platform.environment['PROFILE_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('PROFILE_CAPTURE_OUT unset — capture skipped');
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

    final disk = <String, String>{
      StreakStore.storageKey: tiles.streakBlob(days: 69, best: 69),
    };
    StreakStore.instance.debugReset();
    StreakStore.instance.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    addTearDown(StreakStore.instance.debugReset);

    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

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
            padding: EdgeInsets.only(top: 24),
          ),
          child: ProfileScreen(
            backend: r29.FakeSettingsBackend()..pullBody = r29.pull(),
            settingsStore: r29.fakeStore(<String, String>{
              SettingsStore.userContextHiddenKey: 'true',
            }),
            onOpenStreak: () {},
            onOpenGems: () {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final boundary =
        rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${outDir.path}/profile_streak_gems.png')
          .writeAsBytes(data!.buffer.asUint8List());
    });
  });
}
