// Capture harness for the logging-area polish (Dec 19, 2026):
// Quick Log, History, the entry sheet, Trends and the Most used
// symptoms sheet, for Tyson's review. Runs only when
// LOG_CAPTURE_OUT is set.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/tools/trends_screen.dart';

import 'test_helpers.dart';

const _categories = <Map<String, dynamic>>[
  {'id': 4, 'name': 'Medication', 'colorHex': '#4ECDC4', 'sortOrder': 0},
  {'id': 1, 'name': 'Symptoms', 'colorHex': '#FF6B6B', 'sortOrder': 1},
  {'id': 2, 'name': 'Mood & Energy', 'colorHex': '#FFD93D', 'sortOrder': 2},
  {'id': 5, 'name': 'Goals & Habits', 'colorHex': '#4D8EFF', 'sortOrder': 3},
  {'id': 6, 'name': 'Sleep', 'colorHex': '#A66BFF', 'sortOrder': 4},
  {'id': 7, 'name': 'General', 'colorHex': '#9A9AA3', 'sortOrder': 5},
];

int _ms(DateTime d) => d.millisecondsSinceEpoch;

List<Map<String, dynamic>> _entries() {
  final now = DateTime.now();
  DateTime at(int daysAgo, int h, int m) =>
      DateTime(now.year, now.month, now.day - daysAgo, h, m);
  Map<String, dynamic> e(
    int id,
    String body,
    int categoryId,
    DateTime when, {
    String chips = '[]',
  }) =>
      {
        'id': '$id',
        'body': body,
        'categoryId': '$categoryId',
        'timestamp': '${_ms(when)}',
        'chips': chips,
      };
  return [
    e(1, 'Feeling: 3/5 Today', 6, at(1, 8, 37), chips: '["Daily Ranking"]'),
    e(13, 'Took Ivabradine 7.5mg', 4, at(0, 8, 2)),
    e(14, 'low energy this morning', 2, at(0, 9, 40),
        chips: '["Low energy"]'),
    e(15, 'heart palpitations', 1, at(0, 13, 15),
        chips: '["Heart Palpitations","Crash"]'),
    e(2, 'took a nap', 7, at(2, 15, 42)),
    e(3, 'Took Aripiprazole 5 mg', 4, at(2, 15, 41)),
    e(4, 'Took MOTS-c Peptide 0.10', 4, at(2, 15, 41)),
    e(5, 'strong heart palpitations when moving in bed', 1, at(2, 13, 15),
        chips: '["Heart Palpitations"]'),
    e(6, 'Workout · 32 min', 5, at(2, 7, 5), chips: '["Health Connect"]'),
    e(7, 'feeling drained right now', 2, at(3, 13, 35),
        chips: '["Low energy"]'),
    e(8, 'Took Ivabradine 7.5mg', 4, at(3, 9, 12)),
    e(9, 'left rib pain, hurts to breathe', 1, at(3, 11, 20),
        chips: '["Left Rib Pain","Hurts to breathe"]'),
    e(10, 'Moderate headache', 2, at(4, 16, 34), chips: '["Headache"]'),
    e(11, 'Took BPC-157 Peptide 0.05', 4, at(4, 9, 10)),
    e(12, 'eyes are very sensitive to light', 1, at(5, 12, 19),
        chips: '["Symptoms","Crash"]'),
  ];
}

TabsBackend _backend() {
  final store = FakeSessionStore()..token = 'capture-token';
  final client = MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'entries': _entries(),
          'categories': _categories,
          'profile': <String, dynamic>{},
          'isUnlimited': false,
          'isAdmin': false,
        }),
        200,
      );
    }
    return http.Response('{}', 200);
  });
  return TabsBackend(client: client, sessionStore: store);
}

void main() {
  testWidgets('capture the polished logging screens', (tester) async {
    final outPath = Platform.environment['LOG_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('LOG_CAPTURE_OUT unset — capture skipped');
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

    Future<void> pump(Widget child, {bool dock = true}) async {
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
            child: Stack(
              children: [
                child,
                if (dock)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: NavDock(selected: DockTab.quickLog, onSelect: (_) {}),
                  ),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    TabsBackend.debugResetSharedCaches();
    QuickLogCache.instance.debugReset();
    LogEntryOutbox.instance.debugReset();
    final disk = <String, String>{};
    LogEntryOutbox.instance.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );

    await pump(QuickLogScreen(backend: _backend()));
    await shot('quick_log');

    await pump(HistoryScreen(backend: _backend()));
    await shot('history');

    await tester.tap(find.text('took a nap'));
    await tester.pumpAndSettle();
    await shot('history_entry_sheet');

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    await pump(TrendsScreen(backend: _backend()), dock: false);
    // All-time view: the sample days sit behind today.
    await tester.tap(find.textContaining('Total Entries'));
    await tester.pumpAndSettle();
    await shot('trends');

    await tester.tap(find.byTooltip('Most Used Symptoms'));
    await tester.pumpAndSettle();
    await shot('trends_most_used');
  });
}
