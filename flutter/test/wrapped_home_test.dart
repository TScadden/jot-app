import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

import 'test_helpers.dart';

/// Tabs Wrapped on Home (DESIGN §2) + RIDER R5 drawer order.
///
/// - R5: the drawer reads AI Advocate, Event Counters, Community,
///   Wrapped, Medications, Badges — Medications above Badges,
///   Badges LAST in its group.
/// - Banner: an existing unviewed payload shows the Home banner;
///   viewing the deck (banner tap → viewer) retires it.

class _FakeWrappedService extends WrappedService {
  final WrappedPayload? canned;

  _FakeWrappedService(this.canned, WrappedViewedStore store)
      : super(viewedStore: store, backendFactory: () => TabsBackend());

  @override
  Future<WrappedPayload?> fetchAvailable() async => canned;
}

WeatherApiClient _testWeather() => WeatherApiClient(
      client: MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
              '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
              200);
        }
        return http.Response('not found', 404);
      }),
    );

TabsBackend _backend() {
  final session = FakeSessionStore()
    ..token = 'tok'
    ..email = 'a@x.com';
  return TabsBackend(
    sessionStore: session,
    client: MockClient((request) async {
      if (request.url.path == '/api/sync/pull') {
        return http.Response(jsonEncode({'profile': {}}), 200);
      }
      return http.Response('not found', 404);
    }),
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

Future<void> _openDrawer(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('home_drawer_button')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
  expect(find.byType(Drawer), findsOneWidget);
}

/// Drain Home's Daily Score capture chain (bounded HC reads park
/// 30s timers against the missing test platform channel — the
/// repo pattern from meds_drawer_test.dart).
Future<void> _drainScoreChain(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(seconds: 31));
  }
}

WrappedPayload _payload() => const WrappedPayload(
      userId: 'u1',
      year: 2026,
      tier: 2,
      generatedAtMs: 1798761600000,
      partial: false,
      windowStart: '2026-01-01',
      windowEnd: '2026-12-31',
      cards: [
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
  setUp(() => TabsBackend.debugResetSharedCaches());

  testWidgets('R5: drawer order — Medications above Badges, '
      'Badges last in its group', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 800 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await _loadRoboto(tester);

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: HomeScreen(weatherApi: _testWeather(), tabsBackend: _backend()),
    ));
    await tester.pump();
    await _openDrawer(tester);

    const rowKeys = [
      ValueKey('home_drawer_ai_advocate'),
      ValueKey('home_drawer_event_counters'),
      ValueKey('home_drawer_community'),
      ValueKey('home_drawer_wrapped'),
      ValueKey('home_drawer_medications'),
      ValueKey('home_drawer_badges'),
    ];
    var lastDy = double.negativeInfinity;
    for (final key in rowKeys) {
      final row = find.byKey(key);
      expect(row, findsOneWidget, reason: '$key row missing');
      final dy = tester.getTopLeft(row).dy;
      expect(dy, greaterThan(lastDy), reason: '$key out of order');
      lastDy = dy;
    }
    await _drainScoreChain(tester);
  });

  testWidgets('banner shows for an unviewed payload and retires '
      'after viewing', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 800 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await _loadRoboto(tester);

    final mem = <String, String>{};
    final store = WrappedViewedStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
    );
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: HomeScreen(
        email: 'a@x.com',
        weatherApi: _testWeather(),
        tabsBackend: _backend(),
        wrappedService: _FakeWrappedService(_payload(), store),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();

    final banner = find.byKey(const ValueKey('home_wrapped_banner'));
    expect(banner, findsOneWidget);

    // Tap → the viewer opens; its onViewed stamps the year viewed.
    await tester.tap(banner);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsOneWidget);
    expect(await store.isViewed('a@x.com', 2026), isTrue);

    // Close → back on Home, the banner is retired.
    await tester.tap(find.byKey(const ValueKey('wrappedCloseButton')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.byType(WrappedViewerScreen), findsNothing);
    expect(find.byKey(const ValueKey('home_wrapped_banner')), findsNothing);
    await _drainScoreChain(tester);
  });

  testWidgets('no payload, no banner', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 800 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await _loadRoboto(tester);

    final mem = <String, String>{};
    final store = WrappedViewedStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
    );
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: HomeScreen(
        email: 'a@x.com',
        weatherApi: _testWeather(),
        tabsBackend: _backend(),
        wrappedService: _FakeWrappedService(null, store),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.byKey(const ValueKey('home_wrapped_banner')), findsNothing);
    await _drainScoreChain(tester);
  });
}
