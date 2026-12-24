// Capture harness for the Dec 2026 Blood Pressure range indicators.
// Runs only when BP_CAPTURE_OUT is set.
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
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';

import 'test_helpers.dart';

void main() {
  testWidgets('capture the Blood Pressure screen', (tester) async {
    final outPath = Platform.environment['BP_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('BP_CAPTURE_OUT unset — capture skipped');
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

    int daysBack(int d, int hour) => DateTime.now()
        .subtract(Duration(days: d))
        .copyWith(hour: hour, minute: 14, second: 0, millisecond: 0)
        .millisecondsSinceEpoch;

    final rows = [
      {'systolic': 138, 'diastolic': 89, 'timeEpochMs': daysBack(0, 7), 'position': 'standing'},
      {'systolic': 121, 'diastolic': 79, 'timeEpochMs': daysBack(2, 8)},
      {'systolic': 109, 'diastolic': 68, 'timeEpochMs': daysBack(4, 21), 'position': 'sitting'},
      {'systolic': 124, 'diastolic': 82, 'timeEpochMs': daysBack(6, 9)},
      {'systolic': 118, 'diastolic': 76, 'timeEpochMs': daysBack(9, 20)},
    ];
    final client = MockClient((request) async {
      if (request.url.path == '/api/sync/pull') {
        return http.Response(
            jsonEncode({
              'profile': {'manualBloodPressureLogs': jsonEncode(rows)}
            }),
            200);
      }
      return http.Response(jsonEncode({'saved': true}), 200);
    });
    final backend = TabsBackend(
        client: client, sessionStore: FakeSessionStore()..token = 'tok');

    const channel = MethodChannel(HealthConnectService.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'isAvailable':
          return false;
        case 'getGrantedPermissions':
          return <String>[];
        case 'readBloodPressure':
          return <Map<String, Object>>[];
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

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
          child: BloodPressureToolScreen(
            backend: backend,
            healthConnect: HealthConnectService(channel: channel),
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
      await File('${outDir.path}/bp_indicators.png')
          .writeAsBytes(data!.buffer.asUint8List());
    });
  });
}
