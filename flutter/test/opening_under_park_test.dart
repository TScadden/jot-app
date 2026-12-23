import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

import 'test_helpers.dart';

/// Opening-splash under-tree park (Dec 23, 2026) — the fix for "the
/// intro splash screen is lagging out now" (founder, Dec 23).
///
/// The stage below the opening is mounted while the splash plays and
/// covered by it for all 3900ms, so laying it out and painting it
/// cost the opening its frame budget for nothing (a probe measured
/// the opening's frames at a 5ms median / 12ms p90 with a 95ms spike
/// against 2ms / 3ms parked). It is now parked [Offstage] until
/// 3800ms, 100ms before the exit sweep starts.
///
/// These tests pin what has to stay true: the stage still MOUNTS at
/// once (its loads must not move), it is really off stage while the
/// splash plays, its tickers keep running, and it is back on stage
/// before the sweep reveals it.
const _email = 'founder@tabs.app';

FakeSessionStore _seededStore() => FakeSessionStore()
  ..token = 'fake-access-old'
  ..refreshToken = 'fake-refresh-old'
  ..email = _email;

OnboardingStore _fakeOnboardingStore() => OnboardingStore.withStorage(
      read: (k) async => null,
      write: (k, v) async {},
      delete: (k) async {},
    );

MockClient _weather() => MockClient((request) async {
      if (request.url.host == 'ipinfo.io') {
        return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}', 200);
      }
      return http.Response(
          '{"current":{"temperature_2m":61.0,"weather_code":2,"is_day":1}}',
          200);
    });

Widget _app() => MaterialApp(
      home: AppFlow(
        authApi: AuthApiClient(
            client: MockClient((_) async => http.Response('{}', 200))),
        sessionStore: _seededStore(),
        onboardingStore: _fakeOnboardingStore(),
        weatherApi: WeatherApiClient(client: _weather()),
      ),
    );

Future<void> _pumpSteps(WidgetTester tester, int ms) async {
  var elapsed = 0;
  while (elapsed < ms) {
    await tester.pump(const Duration(milliseconds: 50));
    elapsed += 50;
  }
}

/// The park wrapper: the innermost [Offstage] above the stage.
Offstage _park(WidgetTester tester) => tester.widget<Offstage>(
      find
          .ancestor(
            of: find.byType(MainShell, skipOffstage: false),
            matching: find.byType(Offstage, skipOffstage: false),
          )
          .first,
    );

void main() {
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    TabsBackend.onSessionExpired = null;
  });
  tearDown(() {
    TabsBackend.onSessionExpired = null;
  });

  testWidgets('the shell still mounts under the splash, parked off stage',
      (tester) async {
    await tester.pumpWidget(_app());
    await _pumpSteps(tester, 500);
    // Mounted (so its cold-start loads run on the old schedule)…
    expect(find.byType(MainShell, skipOffstage: false), findsOneWidget);
    expect(find.byType(HomeScreen, skipOffstage: false), findsOneWidget);
    // …and really off stage: not laid out, not painted.
    expect(_park(tester).offstage, isTrue);
    expect(find.byType(HomeScreen), findsNothing);
    expect(find.byType(SplashScreen), findsOneWidget);
    await _pumpSteps(tester, 4500);
  });

  testWidgets('parking leaves the tickers running', (tester) async {
    await tester.pumpWidget(_app());
    await _pumpSteps(tester, 500);
    expect(_park(tester).offstage, isTrue);
    final tickers = find
        .ancestor(
          of: find.byType(MainShell, skipOffstage: false),
          matching: find.byType(TickerMode, skipOffstage: false),
        )
        .evaluate()
        .map((e) => (e.widget as TickerMode).enabled);
    expect(tickers.every((enabled) => enabled), isTrue,
        reason: 'Home must keep animating behind the splash as before: '
            'the park skips layout and paint, not the tickers');
    await _pumpSteps(tester, 4500);
  });

  testWidgets('the stage is back on stage before the exit sweep',
      (tester) async {
    await tester.pumpWidget(_app());
    // 3750ms: still parked, the splash has not started leaving.
    await _pumpSteps(tester, 3750);
    expect(_park(tester).offstage, isTrue);
    // 3850ms: on stage, 50ms before the 3900ms sweep begins.
    await _pumpSteps(tester, 100);
    expect(_park(tester).offstage, isFalse);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(SplashScreen), findsOneWidget);
    await _pumpSteps(tester, 700);
    // Sweep done: the splash is gone and Home is on screen.
    expect(find.byType(SplashScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });
}
