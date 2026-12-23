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
import 'package:tabs_lab/src/features/tools/body_info_screen.dart';

import 'test_helpers.dart';

/// Body Load (Body Info) revamp, Dec 2026 — env-gated capture of the
/// CURRENT screen with a realistic day. Writes PNGs to $BODY_OUT.
void main() {
  final outPath = Platform.environment['BODY_OUT'];
  final skip = outPath == null;
  final rootKey = GlobalKey();

  Future<void> loadFonts(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (final fam in ['Roboto', 'FlutterTest', 'Ahem', '']) {
        final l = FontLoader(fam);
        l.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        l.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await l.load();
      }
      final p = Platform.environment['MATERIAL_ICONS_OTF'];
      if (p != null && File(p).existsSync()) {
        final bytes = await File(p).readAsBytes();
        final l = FontLoader('MaterialIcons');
        l.addFont(Future.value(ByteData.view(bytes.buffer)));
        await l.load();
      }
    });
  }

  Future<void> capture(WidgetTester tester, String name) async {
    final b =
        rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image img = await b.toImage(pixelRatio: 2.0);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      await Directory(outPath!).create(recursive: true);
      await File('$outPath/$name.png').writeAsBytes(bd!.buffer.asUint8List());
    });
  }

  Widget host(Widget child) => RepaintBoundary(
        key: rootKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(brightness: Brightness.dark, fontFamily: 'Roboto'),
          home: child,
        ),
      );

  testWidgets('capture current Body Info screen', (tester) async {
    TabsBackend.debugResetSharedCaches();
    await loadFonts(tester);
    tester.view.physicalSize = const Size(390 * 2, 1500 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    final now = DateTime.now().millisecondsSinceEpoch;
    final pull = <String, dynamic>{
      'profile': {
        'gender': 'man',
        'conditions': jsonEncode([
          {'name': 'Hypothyroidism'},
          {'name': 'Seasonal allergies'},
        ]),
      },
      'entries': [
        {
          'id': 1,
          'categoryId': 1,
          'body': 'Semaglutide 0.5mg injection right abdomen',
          'chips': 'Medication Tab',
          'manualText': '',
          'timestamp': now - 3 * 60 * 60 * 1000,
        },
        {
          'id': 2,
          'categoryId': 1,
          'body': 'Blood draw left arm, 3 vials',
          'chips': '',
          'manualText': '',
          'timestamp': now - 5 * 60 * 60 * 1000,
        },
        {
          'id': 3,
          'categoryId': 1,
          'body': 'Mild headache behind the eyes',
          'chips': '',
          'manualText': '',
          'timestamp': now - 90 * 60 * 1000,
        },
        {
          'id': 4,
          'categoryId': 3,
          'body': 'leg workout 4 sets',
          'chips': 'Workout',
          'manualText': '',
          'timestamp': now - 20 * 60 * 60 * 1000,
        },
        {
          'id': 5,
          'categoryId': 3,
          'body': 'chest workout 3 sets',
          'chips': 'Workout',
          'manualText': '',
          'timestamp': now - 2 * 60 * 60 * 1000,
        },
      ],
      'categories': [
        {'id': 3, 'name': 'Exercise', 'isDefault': false},
        {'id': 1, 'name': 'Notes', 'isDefault': true},
      ],
    };
    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/ai/body-impacts') {
          return http.Response('{"result":{"impacts":[]}}', 200);
        }
        return http.Response(jsonEncode(pull), 200);
      }),
      sessionStore: FakeSessionStore()..token = 'tok',
    );

    await tester.pumpWidget(host(BodyInfoScreen(backend: backend)));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    // Asset images resolve only inside runAsync; without this the
    // figure renders as an empty panel.
    await tester.runAsync(() async {
      final ctx = rootKey.currentContext!;
      for (final v in ['male', 'female']) {
        for (final view in ['front', 'back']) {
          await precacheImage(
            AssetImage('assets/body/${v}_${view}_base.png'),
            ctx,
          );
        }
      }
      for (final z in [
        'head', 'chest', 'core', 'quad_l', 'quad_r', 'shin_l', 'shin_r',
        'forearm_l', 'forearm_r', 'bicep_l', 'bicep_r', 'shoulder_l',
        'shoulder_r',
      ]) {
        await precacheImage(
          AssetImage('assets/body/zones/male_front_$z.png'),
          ctx,
        );
      }
    });
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await capture(tester, 'now_top');
    for (var s = 1; s <= 3; s++) {
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      await capture(tester, 'now_scroll$s');
    }
  }, skip: skip);
}
