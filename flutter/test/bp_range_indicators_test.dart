import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';

import 'test_helpers.dart';

/// Profile-sync fake, BP blob only (same shape as
/// bp_position_pills_test.dart's FakeBpServer).
class FakeBpServer {
  String? bpLogs;
  Map<String, dynamic> extraProfile = const {};

  http.Client get client => MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'profile': {
            if (bpLogs != null) 'manualBloodPressureLogs': bpLogs,
            ...extraProfile,
          },
        }),
        200,
      );
    }
    if (request.url.path == '/api/sync/profile' && request.method == 'POST') {
      return http.Response(jsonEncode({'saved': true}), 200);
    }
    return http.Response('not found', 404);
  });

  TabsBackend backend() {
    final store = FakeSessionStore()..token = 'test-token';
    return TabsBackend(client: client, sessionStore: store);
  }
}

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

BpUiRecord rec(int sys, int dia, int t) => BpUiRecord(
  record: BpRecord(systolic: sys, diastolic: dia, timeEpochMs: t),
  source: BpSource.manual,
);

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  const nowMs = 1700000000000;
  int daysAgo(int d) => nowMs - d * 24 * 60 * 60 * 1000;

  group('bp average stats', () {
    test('averages and ranges only the last 30 days', () {
      final stats = bpAverageStats([
        rec(130, 85, daysAgo(1)),
        rec(120, 79, daysAgo(5)),
        rec(110, 70, daysAgo(10)),
        rec(200, 120, daysAgo(40)), // outside the window
      ], nowMs)!;
      expect(stats.count, 3);
      expect(stats.systolic, 120);
      expect(stats.diastolic, 78);
      expect(stats.lowSystolic, 110);
      expect(stats.highSystolic, 130);
      expect(stats.lowDiastolic, 70);
      expect(stats.highDiastolic, 85);
      expect(bpRangeLine(stats), 'Range 110-130 / 70-85 mmHg');
    });

    test('too few readings in the window has no average', () {
      expect(bpAverageStats(const [], nowMs), isNull);
      expect(bpAverageStats([rec(120, 80, daysAgo(1))], nowMs), isNull);
      expect(
        bpAverageStats([
          rec(120, 80, daysAgo(1)),
          rec(130, 85, daysAgo(2)),
        ], nowMs),
        isNull,
        reason:
            'two readings only measure each other — no indicator until three',
      );
      expect(
        bpAverageStats([
          rec(120, 80, daysAgo(1)),
          rec(130, 85, daysAgo(2)),
          rec(140, 90, daysAgo(31)),
        ], nowMs),
        isNull,
        reason: 'the third reading is outside the 30-day window',
      );
    });
  });

  group('bp trend against the average', () {
    final avg = bpAverageStats([
      rec(130, 85, daysAgo(1)),
      rec(120, 78, daysAgo(2)),
      rec(110, 71, daysAgo(3)),
    ], nowMs)!; // 120 / 78

    BpTrend trendOf(int sys, int dia) =>
        bpTrendFor(BpRecord(systolic: sys, diastolic: dia, timeEpochMs: 1), avg);

    test('both numbers inside the band read as typical', () {
      expect(trendOf(120, 78), BpTrend.typical);
      expect(trendOf(125, 83), BpTrend.typical); // exactly +5 / +5
      expect(trendOf(115, 73), BpTrend.typical); // exactly -5 / -5
    });

    test('past the band reads as above or below', () {
      expect(trendOf(126, 78), BpTrend.above);
      expect(trendOf(114, 78), BpTrend.below);
      expect(trendOf(120, 84), BpTrend.above);
      expect(trendOf(120, 72), BpTrend.below);
    });

    test('when the two disagree the clearly bigger move decides', () {
      expect(trendOf(138, 72), BpTrend.above); // +18 sys beats -6 dia
      expect(trendOf(126, 60), BpTrend.below); // -18 dia beats +6 sys
    });

    test('opposite moves of about the same size read as typical', () {
      // "+8 / -8" called above would contradict its own numbers.
      expect(trendOf(128, 70), BpTrend.typical);
      expect(trendOf(112, 86), BpTrend.typical);
    });

    test('labels and deltas', () {
      expect(bpTrendLabel(BpTrend.above), 'Above your average');
      expect(bpTrendLabel(BpTrend.below), 'Below your average');
      expect(bpTrendLabel(BpTrend.typical), 'About your average');
      expect(bpTrendShortLabel(BpTrend.above), 'Above avg');
      expect(bpTrendShortLabel(BpTrend.below), 'Below avg');
      expect(bpTrendShortLabel(BpTrend.typical), 'About avg');
      expect(
        bpTrendDelta(
          const BpRecord(systolic: 129, diastolic: 75, timeEpochMs: 1),
          avg,
        ),
        '+9 / -3',
      );
      expect(
        bpTrendDelta(
          const BpRecord(systolic: 120, diastolic: 78, timeEpochMs: 1),
          avg,
        ),
        '0 / 0',
      );
    });
  });

  group('bp screen shows the indicators', () {
    Future<void> pumpWith(WidgetTester tester, List<Map<String, int>> rows) async {
      // Taller than the 800pt default so every history row is built.
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final server = FakeBpServer()..bpLogs = jsonEncode(rows);
      await tester.pumpWidget(
        MaterialApp(
          home: BloodPressureToolScreen(
            backend: server.backend(),
            healthConnect: disconnectedHc(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    int recentMs(int daysBack) => DateTime.now()
        .subtract(Duration(days: daysBack))
        .millisecondsSinceEpoch;

    testWidgets('latest card and history rows carry a trend', (tester) async {
      await pumpWith(tester, [
        {'systolic': 140, 'diastolic': 92, 'timeEpochMs': recentMs(1)},
        {'systolic': 110, 'diastolic': 70, 'timeEpochMs': recentMs(2)},
        {'systolic': 120, 'diastolic': 80, 'timeEpochMs': recentMs(3)},
      ]);
      // Average is 123 / 81; the newest reading (140/92) is above it.
      // Full wording on the Latest Reading card, compact wording on
      // the history rows.
      expect(find.text('Above your average'), findsOneWidget);
      expect(find.textContaining('Above avg · +17 / +11'), findsOneWidget);
      expect(find.textContaining('Below avg'), findsWidgets);
      expect(find.text('Range 110-140 / 70-92 mmHg'), findsOneWidget);
    });

    testWidgets('the indicator fits a narrow screen at large text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final server = FakeBpServer()
        ..bpLogs = jsonEncode([
          {'systolic': 148, 'diastolic': 96, 'timeEpochMs': recentMs(1)},
          {'systolic': 110, 'diastolic': 70, 'timeEpochMs': recentMs(2)},
          {'systolic': 120, 'diastolic': 80, 'timeEpochMs': recentMs(3)},
        ]);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
            child: BloodPressureToolScreen(
              backend: server.backend(),
              healthConnect: disconnectedHc(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The chip must shrink to the screen rather than run off it.
      // (Other rows on this card overflow at this text scale too,
      // which predates the indicator and is not this test's
      // business — hence a width check rather than takeException.)
      final chip = find.textContaining('Above your average');
      expect(chip, findsOneWidget);
      expect(tester.getSize(chip).width, lessThanOrEqualTo(320.0));
      for (final row in tester.widgetList<Text>(
        find.textContaining('avg ·'),
      )) {
        expect(
          tester.getSize(find.byWidget(row)).width,
          lessThanOrEqualTo(320.0),
        );
      }
    });

    testWidgets('the age comparison uses the profile age and sex', (
      tester,
    ) async {
      final server = FakeBpServer()
        ..extraProfile = {'age': 45, 'gender': 'male'}
        ..bpLogs = jsonEncode([
          {'systolic': 142, 'diastolic': 92, 'timeEpochMs': recentMs(1)},
        ]);
      await tester.pumpWidget(
        MaterialApp(
          home: BloodPressureToolScreen(
            backend: server.backend(),
            healthConnect: disconnectedHc(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('How this reading compares'), findsOneWidget);
      // The category is shown beside the average, never on its own.
      expect(find.text('High — stage 2'), findsOneWidget);
      expect(find.text('Above average for men 40-59'), findsOneWidget);
      expect(
        find.text('Average for men 40-59 in the US: 124 / 77 mmHg.'),
        findsOneWidget,
      );
      expect(find.textContaining('not a diagnosis'), findsOneWidget);
    });

    testWidgets('no age on the profile asks for one instead', (tester) async {
      final server = FakeBpServer()
        ..bpLogs = jsonEncode([
          {'systolic': 118, 'diastolic': 76, 'timeEpochMs': recentMs(1)},
        ]);
      await tester.pumpWidget(
        MaterialApp(
          home: BloodPressureToolScreen(
            backend: server.backend(),
            healthConnect: disconnectedHc(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Normal range'), findsOneWidget);
      expect(find.textContaining('Add your age and sex'), findsOneWidget);
      expect(find.textContaining('Average for'), findsNothing);
    });

    testWidgets('a single reading shows no indicator', (tester) async {
      await pumpWith(tester, [
        {'systolic': 118, 'diastolic': 76, 'timeEpochMs': recentMs(1)},
      ]);
      expect(find.textContaining('your average'), findsNothing);
      expect(find.textContaining('avg ·'), findsNothing);
      expect(find.textContaining('Range '), findsNothing);
    });
  });
}
