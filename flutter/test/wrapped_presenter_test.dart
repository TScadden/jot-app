import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_device_aggregates.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_presenter.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

import 'test_helpers.dart';

/// Tabs Wrapped presenter (DESIGN §2, ACCEPTANCE A-4 shape): an
/// unviewed payload presents the viewer exactly once; a viewed
/// payload never presents; dismissal never re-presents.

class _FakeWrappedService extends WrappedService {
  final WrappedPayload? canned;

  _FakeWrappedService(this.canned, WrappedViewedStore store)
      : super(
          viewedStore: store,
          backendFactory: () => TabsBackend(),
        );

  @override
  Future<WrappedPayload?> fetchAvailable() async => canned;
}

class _EmptySource implements WrappedHcSource {
  @override
  Future<WrappedRawYearData> readYear(int year) async =>
      const WrappedRawYearData();
}

WrappedPayload _payload() => WrappedPayload(
      userId: 'u1',
      year: 2026,
      tier: 1,
      generatedAtMs: 1798761600000,
      partial: false,
      windowStart: '2026-01-01',
      windowEnd: '2026-12-31',
      cards: const [
        WrappedCard(
          cardId: 'framing',
          streamId: 'framing',
          fieldId: 'g1',
          kicker: 'TABS PRESENTS',
          heroValue: '2026',
          heroLabel: 'your year in review',
          body: 'It happened.',
          shareable: true,
        ),
      ],
    );

void main() {
  late Map<String, String> mem;
  late WrappedViewedStore store;
  late WrappedPresentationService service;
  late GlobalKey<NavigatorState> navKey;

  setUp(() {
    mem = {};
    store = WrappedViewedStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
    );
    service = WrappedPresentationService.instance..debugReset();
    navKey = GlobalKey<NavigatorState>();
  });

  tearDown(() {
    service.debugReset();
  });

  Future<void> pumpApp(WidgetTester tester, WrappedPayload? payload) async {
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      home: WrappedPresenter(
        service: service,
        wrappedService: _FakeWrappedService(payload, store),
        aggregateSync: WrappedDeviceAggregateSync(source: _EmptySource()),
        sessionStore: session,
        navigatorKey: navKey,
        child: const Scaffold(body: Text('home')),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
  }

  testWidgets('unviewed payload presents the viewer once', (tester) async {
    await pumpApp(tester, _payload());
    expect(find.byType(WrappedViewerScreen), findsOneWidget);
    // Viewed stamp landed via the viewer's onViewed.
    expect(await store.isViewed('a@x.com', 2026), isTrue);

    // Dismiss: the viewer never re-presents this run.
    await tester.tap(find.byKey(const ValueKey('wrappedCloseButton')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsNothing);
  });

  testWidgets('an already-viewed payload never presents', (tester) async {
    await store.markViewed('a@x.com', 2026);
    await pumpApp(tester, _payload());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsNothing);
  });

  testWidgets('no payload, no presentation', (tester) async {
    await pumpApp(tester, null);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsNothing);
  });
}
