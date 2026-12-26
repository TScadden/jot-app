// Capture harness for the Dec 2026 Connected Apps tile redesign.
// Runs only when CONNECTED_APPS_CAPTURE_OUT is set.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/settings_store.dart';

import 'settings_r29_test.dart' as r29;
import 'settings_r30_google_test.dart' as r30g;
import 'settings_r51_connstate_test.dart' as r51;

void main() {
  testWidgets('capture Connected Apps', (tester) async {
    final outPath = Platform.environment['CONNECTED_APPS_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('CONNECTED_APPS_CAPTURE_OUT unset — capture skipped');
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
          Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)),
        );
        await icons.load();
      }
    });

    tester.view.physicalSize = const Size(1170, 3400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final backend = r30g.LinkBackend()..pullBody = r29.pull();
    await r51.pumpSettings(
      tester,
      backend: backend,
      map: {
        SettingsStore.googleAccountConnectedKey: 'true',
        SettingsStore.googleAccountEmailKey: 'you@example.com',
      },
      hc: r51.FakeHCService(HealthConnectStatus.connected),
    );
    await r51.openConnectedApps(tester);
    await tester.pumpAndSettle();

    Future<void> shot(String name) async {
      final boundary = tester.firstRenderObject<RenderRepaintBoundary>(
        find.byType(RepaintBoundary),
      );
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      });
    }

    await shot('connected_apps_tiles');
  });
}
