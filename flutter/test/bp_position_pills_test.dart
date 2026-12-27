import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';

import 'test_helpers.dart';

/// In-memory fake of the profile sync endpoints (same shape as
/// tools_r48a_test.dart's FakeProfileServer, BP blob only).
class FakeBpServer {
  String? bpLogs;
  final List<Map<String, dynamic>> posts = [];

  http.Client get client => MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'profile': {if (bpLogs != null) 'manualBloodPressureLogs': bpLogs},
        }),
        200,
      );
    }
    if (request.url.path == '/api/sync/profile' && request.method == 'POST') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      posts.add(body);
      if (body['manualBloodPressureLogs'] is String) {
        bpLogs = body['manualBloodPressureLogs'] as String;
      }
      return http.Response(jsonEncode({'saved': true}), 200);
    }
    return http.Response('not found', 404);
  });

  TabsBackend backend() {
    final store = FakeSessionStore()..token = 'test-token';
    return TabsBackend(client: client, sessionStore: store);
  }

  List<dynamic> bpRows() => jsonDecode(bpLogs ?? '[]') as List<dynamic>;
}

/// HealthConnectService whose channel answers "not connected"
/// (same helper as tools_r48a_test.dart).
HealthConnectService disconnectedHc() {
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
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  return HealthConnectService(channel: channel);
}

Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
  // Taller than the 800pt default: the screen's cards plus two
  // history rows no longer fit one default viewport, and a row the
  // ListView has not built yet cannot be found.
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: screen));
  await tester.pumpAndSettle();
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  group('bp position: storage splice', () {
    test('each selected position writes its stored value', () {
      for (final position in ['standing', 'sitting', 'lying']) {
        final next = bpLogsWithAdded(
          const [],
          120,
          80,
          2000,
          position: position,
        )!;
        final row = next.single as Map;
        expect(
          row['position'],
          position,
          reason: 'pill $position must store "$position"',
        );
        // The stored row round-trips back into the UI model.
        expect(bpRowPosition(row), position);
        expect(bpUiRecordsFromRaw(next).single.position, position);
      }
    });

    test('no position selected writes NO position key', () {
      final next = bpLogsWithAdded(const [], 120, 80, 2000)!;
      final row = next.single as Map;
      expect(row.containsKey('position'), isFalse);
      // The row shape is byte-for-byte the pre-pills shape.
      expect(row.keys.toSet(), {
        'systolic',
        'diastolic',
        'timeEpochMs',
        'id',
        'source',
      });
    });

    test('labels map stored values to pill/chip text', () {
      expect(bpPositionLabel('standing'), 'Standing');
      expect(bpPositionLabel('sitting'), 'Sitting');
      expect(bpPositionLabel('lying'), 'Lying down');
    });

    test('old rows without a position parse with a null position', () {
      final rows = decodeBpLogsRaw(
        jsonEncode([
          {'systolic': 118, 'diastolic': 76, 'timeEpochMs': 1000},
          {
            'systolic': 122,
            'diastolic': 80,
            'timeEpochMs': 2000,
            'position': 'sitting',
          },
          {
            'systolic': 125,
            'diastolic': 82,
            'timeEpochMs': 3000,
            'position': 'sideways', // unrecognised → treated as none
          },
        ]),
      );
      final ui = bpUiRecordsFromRaw(rows);
      expect(ui.map((u) => u.position), [null, 'sitting', null]);
    });
  });

  group('bp position: dialog + display flows', () {
    FakeBpServer serverWithBp({bool withPosition = false}) {
      final server = FakeBpServer();
      server.bpLogs = jsonEncode([
        {'systolic': 118, 'diastolic': 76, 'timeEpochMs': 1700000000000},
        {
          'systolic': 122,
          'diastolic': 80,
          'timeEpochMs': 1700100000000,
          if (withPosition) 'position': 'sitting',
        },
      ]);
      return server;
    }

    Future<void> openDialogAndFill(WidgetTester tester) async {
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.text('Log Blood Pressure'), findsOneWidget);
      // The three pills are present, above Cancel/Save.
      expect(find.text('Standing'), findsOneWidget);
      expect(find.text('Sitting'), findsOneWidget);
      expect(find.text('Lying down'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(0), '131');
      await tester.enterText(find.byType(TextField).at(1), '84');
    }

    testWidgets('saving with each pill stores the right position', (
      tester,
    ) async {
      const cases = {
        'Standing': 'standing',
        'Sitting': 'sitting',
        'Lying down': 'lying',
      };
      for (final entry in cases.entries) {
        TabsBackend.debugResetSharedCaches();
        final server = serverWithBp();
        await pumpScreen(
          tester,
          // A fresh key per case: re-pumping the same screen type
          // would otherwise reuse the previous case's State (and
          // its already-saved chips) instead of loading anew.
          BloodPressureToolScreen(
            key: ValueKey(entry.key),
            backend: server.backend(),
            healthConnect: disconnectedHc(),
          ),
        );
        await openDialogAndFill(tester);
        await tester.tap(find.text(entry.key));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final added = server.bpRows().first as Map;
        expect(added['systolic'], 131);
        expect(
          added['position'],
          entry.value,
          reason: 'pill "${entry.key}" must store "${entry.value}"',
        );
      }
    });

    testWidgets('saving with no pill writes no position key', (tester) async {
      final server = serverWithBp();
      await pumpScreen(
        tester,
        BloodPressureToolScreen(
          backend: server.backend(),
          healthConnect: disconnectedHc(),
        ),
      );
      await openDialogAndFill(tester);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final added = server.bpRows().first as Map;
      expect(added.containsKey('position'), isFalse);
    });

    testWidgets('tapping the selected pill again clears it', (tester) async {
      final server = serverWithBp();
      await pumpScreen(
        tester,
        BloodPressureToolScreen(
          backend: server.backend(),
          healthConnect: disconnectedHc(),
        ),
      );
      await openDialogAndFill(tester);
      await tester.tap(find.text('Standing'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Standing'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final added = server.bpRows().first as Map;
      expect(added.containsKey('position'), isFalse);
    });

    testWidgets('selecting another pill moves the selection', (tester) async {
      final server = serverWithBp();
      await pumpScreen(
        tester,
        BloodPressureToolScreen(
          backend: server.backend(),
          healthConnect: disconnectedHc(),
        ),
      );
      await openDialogAndFill(tester);
      await tester.tap(find.text('Standing'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lying down'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final added = server.bpRows().first as Map;
      expect(added['position'], 'lying');
    });

    testWidgets('a stored position renders its chip on the history row and '
        'the Latest Reading card', (tester) async {
      final server = serverWithBp(withPosition: true);
      await pumpScreen(
        tester,
        BloodPressureToolScreen(
          backend: server.backend(),
          healthConnect: disconnectedHc(),
        ),
      );
      // The positioned log is the latest: chip on its history row
      // AND on the Latest Reading card — and nowhere else.
      expect(find.text('Sitting'), findsNWidgets(2));
      expect(find.text('Standing'), findsNothing);
      expect(find.text('Lying down'), findsNothing);
      // Both rows still carry their source chip; the latest card
      // adds a third.
      expect(find.text('Manual'), findsNWidgets(3));
    });

    testWidgets('logs without a position render exactly as before', (
      tester,
    ) async {
      final server = serverWithBp();
      await pumpScreen(
        tester,
        BloodPressureToolScreen(
          backend: server.backend(),
          healthConnect: disconnectedHc(),
        ),
      );
      expect(find.text('Sitting'), findsNothing);
      expect(find.text('Standing'), findsNothing);
      expect(find.text('Lying down'), findsNothing);
      expect(find.text('Manual'), findsNWidgets(3));
      expect(find.text('122 / 80'), findsOneWidget);
    });

    testWidgets('a freshly saved position shows its chip immediately', (
      tester,
    ) async {
      final server = serverWithBp();
      await pumpScreen(
        tester,
        BloodPressureToolScreen(
          backend: server.backend(),
          healthConnect: disconnectedHc(),
        ),
      );
      await openDialogAndFill(tester);
      await tester.tap(find.text('Sitting'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      // New reading is the latest: chip on the card + its row.
      expect(find.text('Sitting'), findsNWidgets(2));
      expect(find.text('131 / 84'), findsOneWidget);
    });
  });
}
