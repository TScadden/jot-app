import 'dart:async';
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

/// Wedge regression (ACCEPTANCE A1, Dec 4, 2026): the Generate
/// Wrapped tap awaited the on-device aggregate upload before the
/// generate-dev POST, and the native year read behind that upload
/// could never return on a dense Health Connect store — the await
/// wedged, `_running` never reset, and the POST never fired.
///
/// These tests substitute a NEVER-RETURNING aggregate source and
/// prove the bounded pre-step degrades like an upload failure: the
/// POST still fires, the phase status text advances, and the button
/// unwedges (`_running` resets). Without the `.timeout(...)` on the
/// pre-step in `_onTap`, the first two tests hang at the reading
/// phase and the POST count stays 0 — they fail.

class _NeverReturningSource implements WrappedHcSource {
  @override
  Future<WrappedRawYearData> readYear(int year) =>
      Completer<WrappedRawYearData>().future; // never completes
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
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    WrappedGenerateBoundedGate.lastDecision = null;
  });

  WrappedDeviceAggregateSync neverReturningSync() =>
      WrappedDeviceAggregateSync(
        source: _NeverReturningSource(),
        read: (_) async => null,
        write: (_, _) async {},
      );

  Future<FakeSessionStore> pumpEntry(
    WidgetTester tester, {
    required TabsBackend backend,
    required FakeSessionStore session,
  }) async {
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GenerateWrappedEntry(
          backend: backend,
          aggregateSync: neverReturningSync(),
          sessionStore: session,
          aggregateUploadTimeout: const Duration(milliseconds: 200),
        ),
      ),
    ));
    await tester.pump();
    return session;
  }

  TabsBackend backendWith(
    FakeSessionStore session,
    Future<http.Response> Function(http.Request request) handler, {
    required void Function() onGenerateDev,
  }) {
    return TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        if (request.url.path.endsWith('/generate-dev')) {
          onGenerateDev();
          return handler(request);
        }
        return http.Response('not found', 404);
      }),
    );
  }

  String? statusText(WidgetTester tester) {
    final finder = find.byKey(const Key('generateWrappedStatus'));
    if (finder.evaluate().isEmpty) return null;
    return tester.widget<Text>(finder).data;
  }

  bool buttonEnabled(WidgetTester tester) =>
      tester
          .widget<ElevatedButton>(
              find.byKey(const Key('generateWrappedButton')))
          .onPressed !=
      null;

  testWidgets(
      'A1: never-returning aggregate read still fires the POST and '
      'the button unwedges', (tester) async {
    var generateDevHits = 0;
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    final backend = backendWith(
      session,
      (_) async =>
          http.Response(jsonEncode({'error': 'dev_access_required'}), 403),
      onGenerateDev: () => generateDevHits++,
    );
    await pumpEntry(tester, backend: backend, session: session);

    await tester.tap(find.byKey(const Key('generateWrappedButton')));
    await tester.pump();

    // Pre-step phase: reading status, button running/disabled, and
    // the POST has NOT fired yet (the upload still leads).
    expect(statusText(tester), 'Reading your year from Health Connect…');
    expect(buttonEnabled(tester), isFalse);
    expect(generateDevHits, 0);

    // Advance past the injected 200 ms bound: the timeout degrades
    // the pre-step, the POST fires, and its 403 surfaces as the
    // existing plain error with the button re-enabled.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    await tester.pump();

    expect(generateDevHits, 1);
    expect(statusText(tester), contains('403'));
    expect(buttonEnabled(tester), isTrue,
        reason: '_running must reset so the button unwedges');
    expect(
        WrappedGenerateBoundedGate.lastDecision?.aggregateTimedOut, isTrue);
    expect(WrappedGenerateBoundedGate.lastDecision?.marker,
        'wrapped_generate_bounded_v1');
  });

  testWidgets(
      'A3: status advances to Generating… after the POST fires, '
      'then the deck opens', (tester) async {
    var generateDevHits = 0;
    final postGate = Completer<http.Response>();
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    final backend = backendWith(
      session,
      (_) => postGate.future,
      onGenerateDev: () => generateDevHits++,
    );
    await pumpEntry(tester, backend: backend, session: session);

    await tester.tap(find.byKey(const Key('generateWrappedButton')));
    await tester.pump();
    expect(statusText(tester), 'Reading your year from Health Connect…');

    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    await tester.pump();

    // The POST has fired and is in flight: the generating phase
    // status shows and the button is still running.
    expect(generateDevHits, 1);
    expect(statusText(tester), 'Generating…');
    expect(buttonEnabled(tester), isFalse);

    postGate.complete(http.Response(jsonEncode(_payloadJson()), 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsOneWidget);
  });

  group('wrapped_generate_bounded_v1 ship marker (runtime path)', () {
    test('marker string, defaults, and gate decision path', () {
      expect(wrappedGenerateBoundedMarker, 'wrapped_generate_bounded_v1');
      expect(wrappedGenerateAggregateTimeout, const Duration(seconds: 90));
      const entry = GenerateWrappedEntry();
      expect(entry.aggregateUploadTimeout,
          const Duration(seconds: 90));

      const decision =
          WrappedGenerateBoundedDecision(aggregateTimedOut: true);
      expect(decision.marker, 'wrapped_generate_bounded_v1');
      expect(decision.proceed, isTrue);
      expect(decision.toString(), contains('wrapped_generate_bounded_v1'));
      expect(decision.toString(), contains('aggregateTimedOut=true'));

      final recorded =
          WrappedGenerateBoundedGate.record(aggregateTimedOut: false);
      expect(WrappedGenerateBoundedGate.lastDecision, same(recorded));
      expect(recorded.marker, 'wrapped_generate_bounded_v1');
      expect(recorded.aggregateTimedOut, isFalse);
      expect(recorded.proceed, isTrue);
    });
  });
}
