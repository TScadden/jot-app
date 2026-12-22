import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/tips_tricks_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_live.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'test_helpers.dart';

void main() {
  testWidgets('Capture real Tools and Tips with fictional membership states',
      (tester) async {
    TabsBackend.debugResetSharedCaches();
    final out = Platform.environment['TIPS_CAPTURE_OUT'];
    final key = GlobalKey();
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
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
    Future<void> screen(Widget child) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'Roboto'),
          ),
          home: child),
      ));
      await tester.pumpAndSettle();
    }
    NotelColors.setBrightness(Brightness.dark);
    LabsGate.debugIdentityReader = () async => null;
    LabsGate.debugResolveOverride = () async => LabsGateResolution.on;
    addTearDown(() {
      LabsGate.debugIdentityReader = null;
      LabsGate.debugResolveOverride = null;
    });
    final mem = <String,String>{};
    final order = ToolOrderStore()..debugSetIO(
      read: (key) async => mem[key],
      write: (key, value) async => mem[key] = value,
    );
    await order.saveOrder(['habits','reminders','water','labs','blood_pressure',
       'notes','project_focus','body_info','tips_and_tricks','health_coach',
       'key_metrics','trends','lists','food','research','runs']);
    for (final isPremium in [false, true]) {
      await screen(ToolsScreen(orderStore: order,
          membershipReader: () async => {'isUnlimited': isPremium},
          liveLoader: () async => const {'water':ToolLive(value:'17', unit:' / 128 fl oz', caption:'today')}));
    final scroll = find.descendant(of: find.byKey(const ValueKey('tools_scroll')),
        matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(find.text('Food'), 250, scrollable: scroll);
    await tester.pumpAndSettle();
    expect(find.text('Tips and Tricks'), findsOneWidget);
    expect(find.text('Health Coach'), findsOneWidget);
      await capture(isPremium ? 'tools-premium-normal' : 'tools-free-gold');
    }
    for (final state in ['free', 'unknown', 'premium']) {
      final cache = <String,String>{};
      final store = TipsCacheStore()..debugSetIO(
        read: (key) async => cache[key],
        write: (key, value) async => cache[key] = value,
        delete: (key) async => cache.remove(key),
      );
      var calls = 0;
      TabsBackend.debugResetSharedCaches();
      final backend = TabsBackend(client: MockClient((request) async {
        if (request.url.path == '/api/ai/advice') calls++;
        if (state == 'unknown') return http.Response('{}', 503);
        return http.Response(jsonEncode({'isUnlimited':state == 'premium','entries':[]}), 200);
      }), sessionStore: FakeSessionStore()..token = 'tips-$state'..email = 'demo@example.invalid');
      addTearDown(backend.close);
      await screen(TipsTricksScreen(backend: backend, cacheStore: store));
      expect(find.text('Personalized Insights'), findsOneWidget);
      expect(find.text('Tips & Insights is locked'), findsNothing);
      expect(calls, 0);
      await capture('tips-$state');
    }
  });
}
