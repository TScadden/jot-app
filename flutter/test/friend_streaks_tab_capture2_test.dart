import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/streak_screen.dart';

/// Capture harness #2 (goes-up package): FRIENDS tab populated
/// state at 390 + 360, EDIT and non-EDIT, for the before/after
/// PNG diff (ACCEPTANCE check 1). Compiles against the base tree
/// too (tab-only) so the same harness produces the "before" set.
/// Output dir: $FRIEND_STREAKS_CAPTURE2_OUT. When the var is
/// absent (plain full-suite runs) the harness is inert: it
/// returns before any capture work, following the repo's
/// env-gated harness pattern (the original
/// friend_streaks_capture_test.dart never force-unwraps its env
/// var, and lab_navbar_test.dart guards its env-gated output
/// with `if (out != null)`). When the var IS set, capture
/// behavior is exactly as before.
void main() {
  testWidgets('capture populated tab at 390/360, EDIT + non-EDIT',
      (tester) async {
    final outPath = Platform.environment['FRIEND_STREAKS_CAPTURE2_OUT'];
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

    final state = streakSeed(
      current: 5,
      best: 12,
      now: DateTime(2026, 11, 23, 12),
    );
    final now = DateTime(2026, 11, 23, 12);
    const dto = FriendStreaksDto(
      pairs: [
        FriendStreakPairDto(
          pairId: 'pair-boston',
          partner: FriendStreakPartnerDto(
            userId: 'u-boston',
            nickname: 'Boston Scadden',
            tag: '67676',
          ),
          status: 'active',
          count: 5,
          best: 5,
          viewerFinishedToday: true,
          partnerFinishedToday: true,
        ),
        FriendStreakPairDto(
          pairId: 'pair-mom',
          partner: FriendStreakPartnerDto(
            userId: 'u-mom',
            nickname: 'Mom',
            tag: '73062',
          ),
          status: 'active',
          count: 3,
          best: 3,
          viewerFinishedToday: true,
          partnerFinishedToday: false,
        ),
      ],
    );

    Future<void> frame(int widthCss, String tag, {required bool edit}) async {
      tester.view.physicalSize = Size(widthCss * 2, 700 * 2);
      tester.view.devicePixelRatio = 2.0;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: RepaintBoundary(
            key: rootKey,
            child: StreakScreen(
              key: ValueKey('capture2-$tag'),
              state: state,
              now: now,
              nickname: 'Tyson',
              initialFriendStreaks: dto,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('streakTabFriends')));
      await tester.pump();
      await tester.pump();
      if (edit) {
        await tester.tap(find.byKey(const Key('friendStreaksEditToggle')));
        await tester.pump();
      }
      await capture('tab_populated_$tag.png');
    }

    await frame(390, '390', edit: false);
    await frame(390, '390_edit', edit: true);
    await frame(360, '360', edit: false);
    await frame(360, '360_edit', edit: true);
    addTearDown(tester.view.reset);
  });
}
