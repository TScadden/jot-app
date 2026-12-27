import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/profile/profile_screen.dart';

import 'settings_r29_test.dart' as r29;

/// PROFILE CONSOLIDATION capture (Dec 27, 2026): a real synthetic
/// render of the consolidated Profile screen (Home drawer profile
/// + the moved Settings User Profile panel) at a phone viewport,
/// following the repo's capture pattern (avatar_picker_capture).
/// Fictional data only: owner "Alex" (alex@example.invalid).
///
/// Gated on PROFILE_CAPTURE_OUT: with the variable unset the test
/// skips, so normal suite runs write nothing. Run with:
///   PROFILE_CAPTURE_OUT=~/workspace/profile-consolidation-capture \
///     flutter test test/profile_consolidation_capture_test.dart
class _AlexBackend extends r29.FakeSettingsBackend {
  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => {
        'isUnlimited': false,
        'isAdmin': false,
        'nickname': 'Alex',
        'tag': '1001',
        'profile': {
          'avatarId': 'avatar_03',
          'age': 34,
          'heightCm': 172.0,
          'weightKg': 68.0,
          'medications': jsonEncode([
            {'name': 'Vitamin D3', 'dose': '1000 IU', 'archived': false},
            {
              'name': 'Magnesium',
              'dose': '200 mg',
              'archived': true,
            },
          ]),
          'conditions': jsonEncode(['POTS']),
          'userContext': '',
        },
        'insights': const [],
      };
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  testWidgets('capture the consolidated profile', (tester) async {
    final out = Platform.environment['PROFILE_CAPTURE_OUT'];
    if (out == null || out.isEmpty) {
      markTestSkipped('PROFILE_CAPTURE_OUT not set');
      return;
    }
    final outDir = Directory(out);
    await tester.runAsync(() => outDir.create(recursive: true));
    final rootKey = GlobalKey();

    // Real glyphs, not test-font blocks (repo capture pattern).
    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      final nunito = FontLoader('Nunito');
      nunito.addFont(rootBundle.load('assets/fonts/Nunito-Variable.ttf'));
      await nunito.load();
      final iconsFile = File(
        '${Platform.environment['HOME']}/workspace/toolchain/flutter-sdk/'
        'bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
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
      final boundary =
          rootKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
        final byteData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(byteData!.buffer.asUint8List());
      });
    }

    Widget app() => RepaintBoundary(
          key: rootKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: ProfileScreen(
              backend: _AlexBackend(),
              settingsStore: r29.fakeStore(const {}),
            ),
          ),
        );

    // Phone viewport: 1170x2532 @ DPR 3 (390x844 logical).
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('profile_user_profile_panel')),
      findsOneWidget,
    );
    // Let the avatar asset finish decoding on the real async loop
    // before the phone-viewport shot (the first frame otherwise
    // captures its empty placeholder circle).
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    await capture('profile-consolidated-phone');

    // Tall render: the whole consolidated scroll in one frame, so
    // the moved sections (health fields, medications, conditions,
    // privacy) are visible in a single image.
    tester.view.physicalSize = const Size(1170, 5600);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await capture('profile-consolidated-full');
  });
}
