import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

import 'test_helpers.dart';

/// Wrapped share reward, client side (jot-server PR #138:
/// `POST /api/wrapped/:year/share`). The viewer reports exactly
/// once per COMPLETED share of the deck's final (closing) card,
/// with the deck's year in the path. No report on a cancelled
/// share sheet, none for a non-final card. The tests drive the
/// real viewer through the real [TabsBackend] on a mock HTTP
/// client, so they count actual wire requests.

WrappedCard _card(String id, String fieldId) {
  return WrappedCard(
    cardId: id,
    streamId: id,
    fieldId: fieldId,
    kicker: 'KICKER $id',
    heroValue: '42',
    heroLabel: 'things this year',
    body: 'A fuller body sentence about $id.',
    rows: const [
      WrappedRow(label: 'Row one', value: '1'),
      WrappedRow(label: 'Row two', value: '2'),
    ],
    shareable: true,
  );
}

/// A non-default year, so a hard-coded or clock-derived year in
/// the path cannot pass by accident.
const _deckYear = 2025;

WrappedPayload _payload() {
  return WrappedPayload(
    userId: 'u1',
    year: _deckYear,
    tier: 2,
    generatedAtMs: 1798761600000,
    partial: false,
    windowStart: '2025-01-01',
    windowEnd: '2025-12-31',
    cards: [
      _card('framing', 'g1'),
      _card('heart', 'g4'),
      _card('closing', 'g12'),
    ],
  );
}

Future<void> _loadRoboto(WidgetTester tester) async {
  await tester.runAsync(() async {
    final loader = FontLoader('Roboto');
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    await loader.load();
  });
}

void main() {
  late List<http.Request> requests;
  late List<String> shared;

  TabsBackend backend({int status = 200}) {
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    return TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode({'granted': 50}), status);
      }),
    );
  }

  List<http.Request> shareReports() => requests
      .where((r) => r.url.path.endsWith('/share'))
      .toList(growable: false);

  /// Pumps the 3-card deck; [completed] is what the share
  /// mechanism reports for every share (true = the user finished
  /// the share, false = the sheet was opened then cancelled).
  Future<void> pumpDeck(
    WidgetTester tester, {
    required bool completed,
    TabsBackend? api,
  }) async {
    await _loadRoboto(tester);
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: WrappedViewerScreen(
        payload: _payload(),
        backend: api ?? backend(),
        shareExecutor: (key, card) async {
          shared.add(card.cardId);
          return completed;
        },
      ),
    ));
    await tester.pump();
  }

  Future<void> advance(WidgetTester tester) async {
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await tester.pumpAndSettle();
  }

  /// Taps the current slide's share button and lets the share +
  /// any report settle (the mock client answers in the real
  /// zone).
  Future<void> share(WidgetTester tester, String cardId) async {
    await tester.tap(find.byKey(ValueKey('wrappedShareButton_$cardId')));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
  }

  setUp(() {
    requests = [];
    shared = [];
  });

  testWidgets(
      'a completed final-card share produces exactly one report, '
      'with the deck year in the path', (tester) async {
    await pumpDeck(tester, completed: true);
    await advance(tester);
    await advance(tester);
    await share(tester, 'closing');

    expect(shared, ['closing']);
    final reports = shareReports();
    expect(reports, hasLength(1));
    expect(reports.single.method, 'POST');
    expect(reports.single.url.path, '/api/wrapped/$_deckYear/share');
    expect(reports.single.headers['authorization'], 'Bearer tok');
  });

  testWidgets('a cancelled final-card share produces no report',
      (tester) async {
    await pumpDeck(tester, completed: false);
    await advance(tester);
    await advance(tester);
    await share(tester, 'closing');

    expect(shared, ['closing']);
    expect(shareReports(), isEmpty);
  });

  testWidgets('a completed share of a non-final card produces no report',
      (tester) async {
    await pumpDeck(tester, completed: true);
    await share(tester, 'framing');
    await advance(tester);
    await share(tester, 'heart');

    expect(shared, ['framing', 'heart']);
    expect(shareReports(), isEmpty);
  });

  testWidgets(
      'a failed report is silent: no retry, no error, share stays '
      'usable', (tester) async {
    await pumpDeck(tester, completed: true, api: backend(status: 500));
    await advance(tester);
    await advance(tester);
    await share(tester, 'closing');

    expect(shareReports(), hasLength(1));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('wrappedVideoError')), findsNothing);
    final btn = tester.widget<IconButton>(
        find.byKey(const ValueKey('wrappedShareButton_closing')));
    expect(btn.onPressed, isNotNull);
  });
}
