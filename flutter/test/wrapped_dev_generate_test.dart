import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/generate_wrapped_entry.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_device_aggregates.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

import 'test_helpers.dart';

/// Dev-area "Generate Wrapped" (ACCEPTANCE G-1/G-3 shape): a tap
/// runs the real pipeline endpoint for the signed-in account and
/// opens the viewer on the returned payload; a 403 (non-dev
/// account) surfaces as a plain error and opens nothing.

class _EmptySource implements WrappedHcSource {
  @override
  Future<WrappedRawYearData> readYear(int year) async =>
      const WrappedRawYearData();
}

Map<String, dynamic> _payloadJson() => {
      'userId': 'u1',
      'year': DateTime.now().year,
      'tier': 2,
      'generatedAt': 1798761600000,
      'partial': true,
      'windowStart': '2026-01-01',
      'windowEnd': '2026-12-31',
      'cards': [
        {
          'cardId': 'framing',
          'streamId': 'framing',
          'fieldId': 'g1',
          'kicker': 'TABS PRESENTS',
          'heroValue': '2026',
          'heroUnit': null,
          'heroLabel': 'your year in review',
          'body': 'It happened.',
          'rows': [],
          'forScale': null,
          'sourceLine': null,
          'shareable': true,
        },
      ],
    };

void main() {
  setUp(() => TabsBackend.debugResetSharedCaches());

  Future<void> pumpEntry(
    WidgetTester tester, {
    required int status,
    Map<String, dynamic>? body,
  }) async {
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    final backend = TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        if (request.url.path.endsWith('/generate-dev')) {
          return http.Response(jsonEncode(body ?? {}), status);
        }
        return http.Response('not found', 404);
      }),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GenerateWrappedEntry(
          backend: backend,
          aggregateSync: WrappedDeviceAggregateSync(source: _EmptySource()),
          sessionStore: session,
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('200 with a deck opens the viewer on the payload',
      (tester) async {
    await pumpEntry(tester, status: 200, body: _payloadJson());
    await tester.tap(find.byKey(const Key('generateWrappedButton')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsOneWidget);
    expect(
        find.byKey(const ValueKey('wrappedKicker_framing')), findsWidgets);
  });

  testWidgets('403 surfaces a plain error and opens nothing',
      (tester) async {
    await pumpEntry(tester, status: 403, body: {'error': 'dev_access_required'});
    await tester.tap(find.byKey(const Key('generateWrappedButton')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsNothing);
    final status = find.byKey(const Key('generateWrappedStatus'));
    expect(status, findsOneWidget);
    expect((tester.widget<Text>(status)).data, contains('403'));
  });
}
