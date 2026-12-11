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

/// Opening splash dismissal timeline. Originally (Dec 1, 2026,
/// commit fc9cda97): a fixed 3900ms dismissal — the splash runs
/// its full authored choreography (bloom, glide, ECG trace,
/// spin-return, fade-out; see SplashScreen), then the 550ms exit
/// sweep slides the emptied stage up and off. COLDOPEN (Dec 9,
/// 2026, commit 50f5a482) replaced that with a 600ms minimum +
/// landing-frame rule, which cut the choreography off at ~600ms
/// on every normal cold start. FOUNDER DECISION (Dec 11, 2026):
/// "We had it perfect before but then something got messed up
/// and now it looks weird. I want it how it looked before." —
/// the fixed full-duration dismissal is restored; these pins
/// encode the restored timeline (gone at 3900 + 550 = 4450ms).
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
      'restored session: the splash plays its full 3900ms timeline '
      'and is gone after the 550ms sweep (3900+550ms), however fast '
      'Home paints underneath', (tester) async {
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    final goneAt = await _splashGoneAt(tester, 5000);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(goneAt, isNotNull);
    // Fixed dismissal (3900ms) + exit sweep (550ms) = 4450ms; a
    // pump step of slack. The Dec 9 COLDOPEN rule landed this at
    // ~1150-1250ms and cut the choreography off mid-bloom.
    expect(goneAt!, lessThanOrEqualTo(4500),
        reason: 'splash held past the fixed dismissal (gone at ${goneAt}ms)');
    // The full timeline holds: never before 3900ms + the sweep.
    expect(goneAt, greaterThanOrEqualTo(4450));
  });

  testWidgets(
      'the full timeline holds even when Home paints at once: the '
      'splash is still up mid-choreography', (tester) async {
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 400));
    // 500ms in: Home is up underneath, the splash still shows.
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(SplashScreen), findsOneWidget);
    // 2000ms in, stepped in 50ms frames so any exit sweep would
    // progress: the ECG trace beat (1100-2300ms) is playing; the
    // splash is still up. Under COLDOPEN it was gone by ~1250ms.
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(SplashScreen), findsOneWidget);
    await _splashGoneAt(tester, 5000);
  });

  testWidgets(
      'no stored session: the splash still runs the fixed 3900ms '
      'dismissal (+550ms sweep) over Welcome', (tester) async {
    await tester.pumpWidget(_app(
      session: FakeSessionStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    final goneAt = await _splashGoneAt(tester, 5000);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(goneAt, isNotNull);
    expect(goneAt!, lessThanOrEqualTo(4500));
    expect(goneAt, greaterThanOrEqualTo(4450));
  });

  testWidgets(
      'a restore that never resolves never holds the splash past '
      'the fixed 3900ms dismissal (+550ms sweep)', (tester) async {
    final gate = Completer<void>();
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _gatedOnboardingStore(gate),
    ));
    // Unresolved restore: still up just before the dismissal.
    await tester.pump(const Duration(milliseconds: 3850));
    expect(find.byType(SplashScreen), findsOneWidget);
    // Dismissal (3900) + sweep (550) + slack: gone — the fixed
    // timer does not wait on the restore at all.
    final goneAt = await _splashGoneAt(tester, 900);
    expect(goneAt, isNotNull,
        reason: 'the fixed dismissal must fire on an unresolved restore');
    expect(3850 + goneAt!, lessThanOrEqualTo(4500));
    gate.complete();
    await tester.pump(const Duration(milliseconds: 100));
    // Home mounts after the delayed restore and starts its entrance
    // timers. Drain them before the widget-test teardown.
    await tester.pump(const Duration(milliseconds: 400));
  });
}
