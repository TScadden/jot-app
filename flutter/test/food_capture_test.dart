// Env-gated capture harness for the Food Sensitivity screen.
//
// Not part of the normal suite: it only does anything when FOOD_OUT
// names a directory, e.g.
//   FOOD_OUT=/tmp/shots flutter test test/food_capture_test.dart
// Real fonts come from FOOD_FONTS (a directory holding
// Roboto-Regular.ttf / Roboto-Bold.ttf); without them the shot
// renders in the test framework's block font.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/food_screen.dart';

import 'test_helpers.dart';

class _MemStore implements FoodHistoryStore {
  String? value;
  _MemStore(this.value);
  @override
  Future<String?> loadEncyclopediaJson() async => value;
  @override
  Future<void> saveEncyclopediaJson(String json) async => value = json;
  @override
  Future<bool> clearIfOwnerMismatch(String? email) async => false;
}

Map<String, dynamic> _food(Map<String, List<String>> topics) => {
      for (final e in topics.entries)
        e.key: {'level': e.value[0], 'reasoning': e.value[1]},
    };

Map<String, dynamic> _foodWith(
  Map<String, List<String>> forYou,
  Map<String, List<String>> topics,
) =>
    {..._food(topics), 'forYou': _food(forYou)};

void main() {
  final outDir = Platform.environment['FOOD_OUT'];
  if (outDir == null || outDir.isEmpty) {
    test('capture skipped (no FOOD_OUT)', () {});
    return;
  }

  testWidgets('capture the Food screen', (tester) async {
    final fonts = Platform.environment['FOOD_FONTS'];
    if (fonts != null && fonts.isNotEmpty) {
      for (final entry in {
        'Roboto': ['Roboto-Regular.ttf', 'Roboto-Bold.ttf'],
        'MaterialIcons': ['MaterialIcons-Regular.otf'],
      }.entries) {
        final loader = FontLoader(entry.key);
        var any = false;
        for (final name in entry.value) {
          final f = File('$fonts/$name');
          if (f.existsSync()) {
            any = true;
            loader.addFont(
                Future.value(ByteData.view(f.readAsBytesSync().buffer)));
          }
        }
        if (any) await loader.load();
      }
    }

    final payload = {
      'spinach': _foodWith({
        'MCAS': ['High', 'High-histamine leaf that can degranulate mast cells.'],
        'POTS': ['Low', 'No meaningful blood-volume or blood-sugar swing.'],
      }, {
        'Histamine': ['High', 'Naturally rich in histamine; can trigger mast cell reactions.'],
        'Sugar': ['Low', 'Extremely low glycemic load with negligible sugar.'],
        'FODMAP': ['Low', 'Monash rated low FODMAP, safe for IBS in standard servings.'],
        'Inflammation': ['Low', 'Packed with anti-inflammatory antioxidants and flavonoids.'],
        'Oxalate': ['High', 'Exceptionally high oxalate; can irritate kidneys or tissues.'],
      }),
      'coffee': _foodWith({
        'MCAS': ['Medium', 'Roasted beans carry some histamine load.'],
        'POTS': ['High', 'Caffeine worsens orthostatic symptoms and fluid loss.'],
      }, {
        'Histamine': ['Medium', 'Roasting raises histamine moderately in most beans.'],
        'Sugar': ['Low', 'Black coffee carries no sugar.'],
        'FODMAP': ['Low', 'Low FODMAP in standard servings.'],
        'Inflammation': ['Medium', 'Caffeine can raise inflammatory markers in sensitive people.'],
        'Oxalate': ['Low', 'Modest oxalate load per cup.'],
      }),
      'banana': _foodWith({
        'MCAS': ['Low', 'Low histamine when eaten before it over-ripens.'],
        'POTS': ['Low', 'Potassium and fibre, no orthostatic trigger.'],
      }, {
        'Histamine': ['Low', 'Low histamine when eaten ripe but not overripe.'],
        'Sugar': ['Low', 'Moderate natural sugar with fibre to slow it.'],
        'FODMAP': ['Low', 'Unripe bananas are low FODMAP.'],
        'Inflammation': ['Low', 'No known inflammatory triggers.'],
        'Oxalate': ['Low', 'Very low oxalate content.'],
      }),
    };

    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/ai/advice') {
          return http.Response(
              jsonEncode({'result': jsonEncode(payload)}), 200);
        }
        return http.Response(
            jsonEncode({
              'profile': {
                'conditions': [
                  {'name': 'MCAS'},
                  {'name': 'POTS'},
                ],
              },
            }),
            200);
      }),
      sessionStore: FakeSessionStore()..token = 'tok',
    );

    tester.view.physicalSize = const Size(390 * 3, 1000 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: RepaintBoundary(
        child: FoodToolScreen(
          backend: backend,
          historyStore: _MemStore(null),
        ),
      ),
    ));
    await tester.enterText(
        find.byType(TextField), 'spinach, coffee, banana');
    await tester.pump();
    await tester.tap(find.text('Check'));
    // Not pumpAndSettle: the focused field blinks its cursor forever,
    // so it would never return.
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (find.text('Watch it').evaluate().isNotEmpty) break;
    }
    await tester.pump(const Duration(milliseconds: 20));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byType(RepaintBoundary).first);
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory(outDir).createSync(recursive: true);
    File('$outDir/food_built.png')
        .writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}
