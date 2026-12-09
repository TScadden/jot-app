import 'dart:async';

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
import 'package:tabs_lab/src/features/onboarding/welcome_screen.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

import 'test_helpers.dart';

/// COLDOPEN package item 1 (Dec 9, 2026; AUDIT-MILES F2) — the
/// opening splash ends when the session restore has resolved AND
/// the landing stage (Home on a restored session) has painted its
/// first frame, held for a short minimum, and never later than
/// the shipped 3900ms dismissal. Founder: "open the app and boom
/// have the graph data already loaded in."
///
/// Method label (honest, launch_perf_r60_test.dart's rule): fake-
/// clock widget tests. They prove ORDER and fake-clock landing
/// times — never device numbers.
const _email = 'founder@tabs.app';

FakeSessionStore _seededStore() => FakeSessionStore()
  ..token = 'fake-access-old'
  ..refreshToken = 'fake-refresh-old'
  ..email = _email;

OnboardingStore _fakeOnboardingStore(Map<String, String> map) =>
    OnboardingStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

/// An onboarding store whose every read waits on [gate] — a
/// restore that has not resolved (slow keystore, wedged channel).
OnboardingStore _gatedOnboardingStore(Completer<void> gate) =>
    OnboardingStore.withStorage(
      read: (k) async {
        await gate.future;
        return null;
      },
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

Widget _app({
  required FakeSessionStore session,
  required OnboardingStore onboarding,
}) =>
    MaterialApp(
      home: AppFlow(
        authApi: AuthApiClient(
            client: MockClient((_) async => http.Response('{}', 200))),
        sessionStore: session,
        onboardingStore: onboarding,
        weatherApi: WeatherApiClient(client: _weather()),
      ),
    );

/// Pumps in 50ms fake-time steps up to [untilMs] since mount and
/// returns the first elapsed ms at which the splash is gone, or
/// null if it is still up at [untilMs].
Future<int?> _splashGoneAt(WidgetTester tester, int untilMs) async {
  var elapsed = 0;
  while (elapsed < untilMs) {
    await tester.pump(const Duration(milliseconds: 50));
    elapsed += 50;
    if (find.byType(SplashScreen).evaluate().isEmpty) return elapsed;
  }
  return null;
}

void main() {
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    TabsBackend.onSessionExpired = null;
  });
  tearDown(() {
    TabsBackend.onSessionExpired = null;
  });

  testWidgets(
      'restored session: the splash is gone once Home has painted '
      '(min 600ms + 550ms sweep), not at the fixed 3900+550ms',
      (tester) async {
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    final goneAt = await _splashGoneAt(tester, 5000);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(goneAt, isNotNull);
    // Minimum display (600ms) + exit sweep (550ms) = 1150ms; a
    // pump step of slack. Pre-fix this lands at ~4450ms.
    expect(goneAt!, lessThanOrEqualTo(1250),
        reason: 'splash held past Home painting (gone at ${goneAt}ms)');
    // The minimum holds: never before 600ms + the sweep.
    expect(goneAt, greaterThanOrEqualTo(1150));
  });

  testWidgets('the minimum display holds even when Home paints at once',
      (tester) async {
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 400));
    // 500ms in: Home is up underneath, the splash still shows.
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(SplashScreen), findsOneWidget);
    await _splashGoneAt(tester, 5000);
  });

  testWidgets(
      'no stored session: the splash ends once Welcome has painted '
      'behind a resolved restore', (tester) async {
    await tester.pumpWidget(_app(
      session: FakeSessionStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    final goneAt = await _splashGoneAt(tester, 5000);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(goneAt, isNotNull);
    expect(goneAt!, lessThanOrEqualTo(1250));
  });

  testWidgets(
      'hard cap: a restore that never resolves never holds the splash '
      'past the shipped 3900ms dismissal (+550ms sweep)', (tester) async {
    final gate = Completer<void>();
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _gatedOnboardingStore(gate),
    ));
    // Unresolved restore: still up just before the cap.
    await tester.pump(const Duration(milliseconds: 3850));
    expect(find.byType(SplashScreen), findsOneWidget);
    // Cap (3900) + sweep (550) + slack: gone, exactly as today.
    final goneAt = await _splashGoneAt(tester, 900);
    expect(goneAt, isNotNull,
        reason: 'the cap must dismiss an unresolved restore');
    expect(3850 + goneAt!, lessThanOrEqualTo(4500));
    gate.complete();
    await tester.pump(const Duration(milliseconds: 100));
    // Home mounts after the delayed restore and starts its entrance
    // timers. Drain them before the widget-test teardown.
    await tester.pump(const Duration(milliseconds: 400));
  });
}
