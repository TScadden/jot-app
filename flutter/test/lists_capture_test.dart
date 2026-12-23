// Capture harness for the Lists tool redesign (Dec 2026, option A):
// still frames of the polished Lists screen for the founder's
// review. Runs only when LISTS_CAPTURE_OUT is set.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/lists_screen.dart';

import 'test_helpers.dart';

const _lists = [
  {
    'name': '__user_notes__',
    'items': ['Hidden_||_note_||_111'],
  },
  {
    'name': 'Groceries',
    'items': [
      'Greek yogurt',
      'Low histamine veg',
      'Olive oil',
      'Rice crackers',
      'Frozen blueberries',
      'Oat milk',
    ],
  },
  {
    'name': 'Foods good for MCAS',
    'items': [
      'Fresh-cooked meat',
      'White rice',
      'Blueberries',
      'Olive oil',
    ],
  },
  {'name': 'Questions for Dr. Patel', 'items': ['Ask about resting HR']},
  {'name': 'Supplements to try', 'items': <String>[]},
  {'name': 'Packing for the trip', 'items': ['Charger', 'Meds']},
];

void main() {
  testWidgets('capture the polished Lists screen', (tester) async {
    final outPath = Platform.environment['LISTS_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('LISTS_CAPTURE_OUT unset — capture skipped');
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

    final client = MockClient((_) async => http.Response(
          jsonEncode({
            'profile': {'userLists': jsonEncode(_lists)},
          }),
          200,
        ));
    final backend = TabsBackend(
      client: client,
      sessionStore: FakeSessionStore()..token = 'tok',
    );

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
          child: ListsScreen(backend: backend),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    Future<void> shot(String name) async {
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      });
    }

    await shot('lists_top');

    // Collapse the auto-expanded first list: the index at rest.
    await tester.tap(find.text('Groceries'));
    await tester.pumpAndSettle();
    await shot('lists_index');

    // Searching across lists and items.
    await tester.enterText(find.byType(TextField).first, 'oil');
    await tester.pumpAndSettle();
    await shot('lists_search');
  });
}
