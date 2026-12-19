import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';

import 'test_helpers.dart';

/// Sleep screen redesign (Dec 19, 2026) — capture harness for the
/// screen as it renders today, full length, at 390dp / DPR 3.
/// Env-gated: runs only when SLEEP_CAPTURE_OUT names an output dir.
/// MATERIAL_ICONS_OTF may point at MaterialIcons-Regular.otf for
/// real icon glyphs.

String _key(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _ago(int n) => _key(DateTime.now().subtract(Duration(days: n)));

class _Hc extends HealthConnectService {
  _Hc(this.history);
  final Map<String, int> history;

  @override
  Future<bool> isConnected() async => true;
  @override
  Future<int?> readSleepMinutes(String dateStr) async => history[dateStr];
  @override
  Future<SleepStages?> readSleepStages(String dateStr) async =>
      dateStr == _ago(1)
      ? const SleepStages(
          minutesAsleep: 419,
          deepMinutes: 72,
          lightMinutes: 258,
          remMinutes: 89,
          efficiency: 92,
        )
      : null;
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async {
    final dates = history.keys.toList()..sort();
    return [for (final d in dates) (date: d, mins: history[d]!, deep: 60)];
  }

  @override
  Future<List<({int startMs, int endMs, int asleepMinutes})>> readSleepSessions(
    int days,
  ) async => const [];
}

void main() {
  final out = Platform.environment['SLEEP_CAPTURE_OUT'];
  testWidgets('capture current Sleep screen', (tester) async {
    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      final icons = Platform.environment['MATERIAL_ICONS_OTF'];
      if (icons != null && File(icons).existsSync()) {
        final bytes = await File(icons).readAsBytes();
        final l = FontLoader('MaterialIcons');
        l.addFont(
          Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)),
        );
        await l.load();
      }
    });
    tester.view.physicalSize = const Size(390 * 3, 2600 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    // Tyson's week from his Dec 19 screenshots, on top of three
    // weeks of ~7h nights so the debt model reads large.
    final history = <String, int>{
      for (var i = 30; i >= 8; i--) _ago(i): 420 + (i % 3) * 25,
      _ago(7): 538,
      _ago(6): 708,
      _ago(5): 451,
      _ago(4): 483,
      _ago(3): 436,
      _ago(2): 446,
      _ago(1): 419,
    };
    final mem = <String, String>{};
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );
    store.debugReset();
    final hc = _Hc(history);
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'Roboto', brightness: Brightness.dark),
          home: SleepScreen(
            backend: TabsBackend(
              client: MockClient(
                (_) async => http.Response(jsonEncode({'profile': {}}), 200),
              ),
              sessionStore: FakeSessionStore()..token = 'tok',
            ),
            healthConnect: hc,
            historyQueries: HealthHistoryQueries(hc: hc, store: store),
            onShowHeart: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (out == null) return;
    Future<void> shot(String name) async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 3.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(out).create(recursive: true);
        await File('$out/$name.png').writeAsBytes(data!.buffer.asUint8List());
      });
    }

    final dark = Platform.environment['SLEEP_CAPTURE_NAME'] ?? 'sleep';
    await shot('${dark}_full');
    await tester.tap(find.byKey(const Key('sleep_compare_last_week')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('sleep_week_bar_${_ago(5)}')));
    await tester.pumpAndSettle();
    await shot('${dark}_compare_select');
    await tester.tap(find.byKey(const Key('sleep_info_row')));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    await tester.pumpAndSettle();
    await shot('${dark}_sheet');
  });
}
