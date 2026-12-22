import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_card_view.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';

void main() {
  testWidgets('capture corrected actual closing card with synthetic data', (tester) async {
    final out = Platform.environment['WRAPPED_CAPTURE_OUT'];
    if (out == null) return;
    const card = WrappedCard(
      cardId: 'closing', streamId: 'closing', fieldId: 'g12',
      kicker: 'Your year', heroValue: '2026', heroLabel: 'Year in review',
      body: 'A 42-day best streak, and 982 entries. You kept track of '
          'the little things that mattered, especially the days that felt harder. '
          'Your notebook can help you review patterns, share questions with '
          'your care team, and prepare for the year ahead. See you in Wrapped 2027.',
      sourceLine: 'Your Tabs year started March 3, 2026 — every card in this deck covers that window.',
      rows: [
        WrappedRow(label: 'entries logged', value: '982'),
        WrappedRow(label: 'longest streak', value: '42'),
        WrappedRow(label: 'heart spikes', value: '2,354'),
        WrappedRow(label: 'hours slept', value: '1,201'),
      ],
    );
    const size = Size(540, 960);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.runAsync(() async {
      await Directory(out).create(recursive: true);
      await (FontLoader('Anton')..addFont(rootBundle.load('assets/fonts/Anton-Regular.ttf'))).load();
      await (FontLoader('Montserrat')
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Bold.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-ExtraBold.ttf'))).load();
    });
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: RepaintBoundary(key: key,
          child: const WrappedCardView(card: card, year: 2026, width: 540, height: 960)),
      ),
    ));
    await tester.runAsync(() => WrappedCardView.preloadArtwork(key.currentContext!, card));
    await tester.pumpAndSettle();
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final shot = await boundary.toImage(pixelRatio: 2);
      final data = await shot.toByteData(format: ui.ImageByteFormat.png);
      shot.dispose();
      await File('$out/closing-fixed.png').writeAsBytes(data!.buffer.asUint8List());
    });
    expect(tester.takeException(), isNull);
  });
}
