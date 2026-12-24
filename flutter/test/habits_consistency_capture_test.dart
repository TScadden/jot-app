// Capture harness for the Dec 2026 Habits consistency card.
// Runs only when HABITS_CONSISTENCY_CAPTURE_OUT is set.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'test_helpers.dart';

String _day(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// A believable log history: [days] days back from today, kept with
/// probability [rate], from a fixed seed so the grid is stable.
List<String> _history(DateTime today, int days, double rate, int seed) {
  final rnd = Random(seed);
  final out = <String>[];
  for (var i = 0; i < days; i++) {
    if (rnd.nextDouble() < rate) {
      out.add(_day(DateTime(today.year, today.month, today.day - i)));
    }
  }
  return out;
}

void main() {
  testWidgets('capture the Habits consistency card', (tester) async {
    final outPath = Platform.environment['HABITS_CONSISTENCY_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('HABITS_CONSISTENCY_CAPTURE_OUT unset — capture skipped');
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
    TabsBackend.debugResetSharedCaches();

    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final created = DateTime(today.year, today.month, today.day - 150);
    final habits = [
      {
        'id': '1',
        'title': 'Morning walk',
        'color': '#7C6EFF',
        'logs': _history(today, 112, 0.72, 11),
        'created_at': '${_day(created)}T12:00:00Z',
      },
      {
        'id': '2',
        'title': 'Take meds',
        'color': '#4CAF50',
        'logs': _history(today, 112, 0.58, 22),
        'created_at': '${_day(created)}T12:00:00Z',
      },
      {
        'id': '3',
        'title': 'Drink 2L water',
        'color': '#42A5F5',
        'logs': _history(today, 112, 0.41, 33),
        'created_at': '${_day(created)}T12:00:00Z',
      },
      {
        'id': '4',
        'title': 'Stretch',
        'color': '#FFB74D',
        'logs': _history(today, 112, 0.30, 44),
        'created_at': '${_day(created)}T12:00:00Z',
      },
    ];

    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/api/habits') {
        return http.Response(jsonEncode({'habits': habits}), 200);
      }
      return http.Response(jsonEncode(const {'entries': []}), 200);
    });
    final backend = TabsBackend(
        client: client, sessionStore: FakeSessionStore()..token = 'tok');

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
              padding: EdgeInsets.only(top: 24)),
          child: HabitsScreen(backend: backend),
        ),
      ),
    ));
    // The streak flame animates forever, so settle a bounded window.
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    Future<void> shoot(String name) async {
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      });
    }

    await shoot('habits_top');
    // Scroll the card into view.
    await tester.drag(find.byType(ListView), const Offset(0, -520));
    await tester.pump(const Duration(milliseconds: 200));
    await shoot('habits_consistency');
  });
}
