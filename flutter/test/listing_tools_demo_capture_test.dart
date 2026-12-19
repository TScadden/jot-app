// Capture harness for the Tools bento redesign (Dec 18, 2026):
// still frames plus a frame sequence of a drag-to-swap, for the
// founder's review. Runs only when TOOLS_CAPTURE_OUT is set.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/tools/tools_live.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

Map<String, ToolLive> _sampleLive() => {
      'habits': const ToolLive(
        value: '3',
        unit: '/5',
        caption: 'done today',
        items: [
          ToolLiveItem('Walk 20 min', true),
          ToolLiveItem('Drink water', true),
          ToolLiveItem('Stretch', false),
        ],
      ),
      'water': const ToolLive(
          value: '48', unit: ' / 64 fl oz', caption: 'today', fill: 0.75),
      'blood_pressure':
          const ToolLive(value: '118/76', caption: '7:40 AM'),
      'runs': const ToolLive(
        value: '3.1',
        unit: ' mi',
        caption: 'Tue · 148 bpm',
        spark: [120, 128, 126, 140, 136, 150, 146, 158, 152],
      ),
    };

void main() {
  testWidgets('capture the Tools bento and a drag-to-swap', (tester) async {
    final outPath = Platform.environment['TOOLS_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('TOOLS_CAPTURE_OUT unset — capture skipped');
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

    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final rootKey = GlobalKey();
    final map = <String, String>{};
    final store = ToolOrderStore()
      ..debugSetIO(
        read: (k) async => map[k],
        write: (k, v) async => map[k] = v,
      );

    await tester.pumpWidget(RepaintBoundary(
      key: rootKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto'),
        home: MediaQuery(
          data: const MediaQueryData(
              size: Size(390, 844), devicePixelRatio: 3,
              padding: EdgeInsets.only(top: 24)),
          child: Stack(
            children: [
              ToolsScreen(
                orderStore: store,
                liveLoader: () async => _sampleLive(),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: NavDock(selected: DockTab.tools, onSelect: (_) {}),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    var frame = 0;
    Future<void> shot([String? name]) async {
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final bytes = data!.buffer.asUint8List();
        if (name != null) {
          await File('${outDir.path}/$name.png').writeAsBytes(bytes);
        } else {
          await File('${outDir.path}/frames/f${(frame++).toString().padLeft(4, '0')}.png')
              .create(recursive: true)
              .then((f) => f.writeAsBytes(bytes));
        }
      });
    }

    Future<void> hold(int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 33));
        await shot();
      }
    }

    Future<void> dragSwap(Finder from, Finder to) async {
      final start = tester.getCenter(from);
      final end = tester.getCenter(to);
      final g = await tester.startGesture(start);
      // Hold for the long-press (frames show the press).
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 33));
        await shot();
      }
      const steps = 36;
      for (var i = 1; i <= steps; i++) {
        final t = Curves.easeInOut.transform(i / steps);
        await g.moveTo(Offset.lerp(start, end, t)!);
        await tester.pump(const Duration(milliseconds: 33));
        await shot();
      }
      await hold(8);
      await g.up();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 33));
        await shot();
      }
    }

    await shot('tools_bento_dark');
    await hold(25);

    // 1) Water down into More tools, swapping with Notes.
    await dragSwap(find.text('Water').first, find.text('Notes').first);
    await hold(30);
    await shot('tools_after_water_swap');

    // 2) Lists up into the Reminders card's space.
    await dragSwap(find.text('Lists').first, find.text('Reminders').first);
    await hold(30);
    await shot('tools_after_lists_swap');

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await hold(30);
    await shot('tools_done');

    // Light mode still frame.
    NotelColors.setBrightness(Brightness.light);
    await tester.pumpWidget(const SizedBox());
    map.clear();
    await tester.pumpWidget(RepaintBoundary(
      key: rootKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto'),
        home: Stack(children: [
          ToolsScreen(orderStore: store, liveLoader: () async => _sampleLive()),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: NavDock(selected: DockTab.tools, onSelect: (_) {}),
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    await shot('tools_bento_light');
    NotelColors.setBrightness(Brightness.dark);
  });
}
