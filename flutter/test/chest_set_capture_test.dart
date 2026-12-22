import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_art.dart';

/// Contact sheet of the nine chests, for the design review. Inert
/// unless $CHEST_SET_OUT is set.
void main() {
  testWidgets('dump the chest set', (tester) async {
    final out = Platform.environment['CHEST_SET_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final roboto = FontLoader('Roboto');
      roboto.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      roboto.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await roboto.load();
    });
    tester.view.physicalSize = const Size(900 * 2, 1000 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'Roboto'),
          home: Container(
            color: const Color(0xFF0A0A0B),
            padding: const EdgeInsets.all(24),
            child: GridView.count(
              crossAxisCount: 3,
              children: [
                for (final k in ChestKind.values)
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ChestArt(
                        palette: paletteForChest(k),
                        emblem: emblemForChest(k),
                        chestWidth: 150,
                      ),
                      Text(
                        k.label,
                        style: const TextStyle(
                          color: Color(0xFFF5F5F7),
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final bytes = await tester.runAsync<Uint8List>(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.5);
      return (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
    });
    await tester.runAsync(() => File(out).writeAsBytes(bytes!));
  });
}
