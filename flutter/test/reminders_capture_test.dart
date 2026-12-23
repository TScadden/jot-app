// Capture harness for the Dec 2026 Reminders redesign (option B).
// Runs only when REMINDERS_CAPTURE_OUT is set.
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
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';

import 'test_helpers.dart';

Map<String, dynamic> _fixed(String title, int hour, int minute,
        {bool enabled = true, int id = 1}) =>
    {
      'id': id,
      'title': title,
      'type': 'FIXED',
      'fixedHour': hour,
      'fixedMinute': minute,
      'isEnabled': enabled,
    };

void main() {
  testWidgets('capture the Reminders screen', (tester) async {
    final outPath = Platform.environment['REMINDERS_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('REMINDERS_CAPTURE_OUT unset — capture skipped');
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

    final rows = [
      _fixed('Morning meds', 8, 0, id: 1),
      {
        'id': 2,
        'title': 'Drink water',
        'type': 'INTERVAL',
        'intervalHours': 2,
        'startHour': 8,
        'endHour': 21,
        'isEnabled': true,
      },
      _fixed('Log dinner', 18, 30, id: 3),
      _fixed('Blood pressure', 21, 0, id: 4),
      _fixed('Stretch break', 15, 0, enabled: false, id: 5),
    ];
    final client = MockClient((_) async => http.Response(
        jsonEncode({
          'profile': {'reminders': jsonEncode(rows)}
        }),
        200));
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
          child: RemindersScreen(
            backend: backend,
            notificationService: FakeReminderNotificationService(),
            now: () => DateTime(2026, 12, 23, 9, 41),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final boundary =
        rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${outDir.path}/reminders.png')
          .writeAsBytes(data!.buffer.asUint8List());
    });
  });
}
