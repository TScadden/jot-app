import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/withings_health_connect_service.dart';
import 'package:tabs_lab/src/features/connections/withings_readings_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'withings_readings_test.dart' as fixtures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const renderKey = ValueKey('synthetic_preview_render');

  setUpAll(() async {
    final font = File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf');
    final loader = FontLoader('PreviewSans')
      ..addFont(Future.value(ByteData.sublistView(await font.readAsBytes())));
    await loader.load();
  });

  testWidgets('capture actual Connected Data widgets with fictional readings', (tester) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final sampleValues = <String, num>{
      'weight': 70.4, 'height': 175, 'bodyFat': 22.1,
      'leanBodyMass': 54.8, 'boneMass': 2.7, 'bmr': 1580,
      'restingHeartRate': 64, 'hrv': 43, 'respiratoryRate': 14,
      'bodyTemperature': 36.6,
    };
    messenger.setMockMethodCallHandler(fixtures.channel, (call) async {
      final metric = call.arguments['metric'] as String;
      final t = fixtures.time;
      if (metric == 'bloodPressure') {
        return fixtures.payload(metric, [fixtures.point(t, 115, 73)]);
      }
      final value = sampleValues[metric]!;
      return fixtures.payload(metric, [
        fixtures.point(t, value),
        if (metric == 'weight') fixtures.point(t - 86400000, 70.0),
      ]);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(fixtures.channel, null));
    final theme = notelDarkTheme();
    Future<void> open(Widget home) async {
      await tester.pumpWidget(RepaintBoundary(
        key: renderKey,
        child: MaterialApp(
          theme: theme.copyWith(textTheme: theme.textTheme.apply(fontFamily: 'PreviewSans')),
          builder: (context, child) => Directionality(
            textDirection: TextDirection.ltr,
            child: Column(children: [
              Container(
                width: double.infinity,
                color: const Color(0xff40307e),
                padding: const EdgeInsets.all(6),
                child: const Text('SYNTHETIC PREVIEW • FICTIONAL DATA',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontFamily:'PreviewSans', color: Colors.white, fontSize: 11)),
              ),
              Expanded(child: child!),
            ]),
          ),
          home: home,
        ),
      ));
      await tester.pumpAndSettle();
    }
    Future<void> save(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(renderKey));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('preview').create(recursive: true);
        await File('preview/$name.png').writeAsBytes(png!.buffer.asUint8List());
        image.dispose();
      });
    }
    await open(WithingsReadingsScreen(
      sessions: fixtures.FakeSessions(),
      readingsService: WithingsHealthConnectService(channel: fixtures.channel),
    ));
    await save('01-connected-data');
    final read = find.byKey(const ValueKey('read_all_withings_measurements'));
    await tester.scrollUntilVisible(read, 300);
    await tester.tap(read);
    await tester.pumpAndSettle();
    expect(find.text('Body measurements · Withings'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Body measurements · Withings'), 200);
    await tester.drag(find.byType(Scrollable).first, const Offset(0,-350));
    await tester.pumpAndSettle();
    await save('02-withings-body-and-vitals');
    final store = ToolOrderStore();
    final map = <String,String>{};
    store.debugSetIO(read: (key) async => map[key], write: (key,value) async => map[key]=value);
    await open(ToolsScreen(orderStore: store, liveLoader: () async => const {},
      membershipReader: () async => null));
    await tester.enterText(find.byKey(const ValueKey('tools_search')), 'Connected Data');
    await tester.pumpAndSettle();
    expect(find.text('Connected Data'), findsOneWidget);
    await save('03-tools-entry');
  });
}
