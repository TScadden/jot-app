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
import 'package:tabs_lab/src/features/tools/project_focus_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'test_helpers.dart';

void main() {
  testWidgets('Project Focus entry and goal choice use real widgets',
      (tester) async {
    TabsBackend.debugResetSharedCaches();
    var aiRequests = 0;
    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/ai/focus-suggestions') {
          aiRequests++;
          return http.Response(jsonEncode({'result': [
            {'title': 'Consistent bedtime', 'desc': 'Pick a consistent bedtime for a week.'},
            {'title': 'Evening wind-down', 'desc': 'Set aside time to unwind before bed.'},
          ]}), 200);
        }
        if (request.method == 'POST') return http.Response('{"success":true}', 200);
        return http.Response('{"profile":{"focusState":"{}"},"isUnlimited":true}', 200);
      }),
      sessionStore: FakeSessionStore()..token = 'focus-demo'..email = 'preview@example.invalid',
    );
    final out = Platform.environment['FOCUS_CAPTURE_OUT'];
    final key = GlobalKey();
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    addTearDown(backend.close);
    if (out != null) {
      await tester.runAsync(() async {
        await Directory(out).create(recursive: true);
        final font = FontLoader('Roboto');
        font.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        font.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await font.load();
        final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
        if (await icons.exists()) {
          final loader = FontLoader('MaterialIcons');
          loader.addFont(Future.value(ByteData.sublistView(await icons.readAsBytes())));
          await loader.load();
        }
      });
    }
    Future<void> capture(String name) async {
      if (out == null) return;
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 3);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        await File('$out/$name.png').writeAsBytes(data!.buffer.asUint8List());
        img.dispose();
      });
    }
    NotelColors.setBrightness(Brightness.dark);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true).copyWith(
          textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'Roboto'),
        ),
        home: ProjectFocusScreen(backend: backend),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('STEP 1 OF 4'), findsOneWidget);
    expect(find.text('What are you trying to work towards?'), findsOneWidget);
    expect(aiRequests, 0);
    expect(tester.widget<ElevatedButton>(find.ancestor(of: find.text('Find my focus'), matching: find.byWidgetPredicate((widget) => widget is ElevatedButton))).onPressed, isNull);
    await capture('project-focus-empty');
    await tester.tap(find.text('Sleep'));
    await tester.pumpAndSettle();
    expect(find.text('I want to improve my sleep routine.'), findsOneWidget);
    expect(aiRequests, 0);
    await capture('project-focus-filled');
    await tester.ensureVisible(find.text('Find my focus'));
    await tester.tap(find.text('Find my focus'));
    await tester.pumpAndSettle();
    expect(aiRequests, 1);
    expect(find.text('STEP 2 OF 4'), findsOneWidget);
    expect(find.text('Consistent bedtime'), findsOneWidget);
    await capture('project-focus-suggestions');
  });
}
