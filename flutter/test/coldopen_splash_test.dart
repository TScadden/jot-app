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

/// Splash dismissal — RESTORED Dec 11, 2026 by founder ruling
/// (Production Board reply, Dec 11, 2026, 2:39 PM CST: "We had it
/// perfect before but then something got messed up and now it
/// looks weird. I want it how it looked before"). The Dec 9, 2026
/// COLDOPEN early-dismissal rule (splash ends once the restore has
/// resolved and the landing frame has painted, 600ms minimum) is
/// reverted: it cut off the opening choreography at ~600ms on
/// every normal cold start. Dismissal is again the original
/// Dec 1, 2026 rule — the splash runs its own fixed 3900ms
/// timeline (logo bloom, glide, ECG trace, heartbeat, spin-return,
/// fade-out; see SplashScreen) and only then does the 550ms exit
/// sweep reveal the landing stage, so the splash is gone at
/// ~4450ms regardless of how fast the restore resolves.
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

/// Advances fake time by [ms] in 50ms steps, so timers and the
/// exit sweep get frames to run — a single big pump would mask
/// an early dismissal (the sweep's clock starts at the first
/// frame after its timer fires).
Future<void> _pumpSteps(WidgetTester tester, int ms) async {
  var elapsed = 0;
  while (elapsed < ms) {
    await tester.pump(const Duration(milliseconds: 50));
    elapsed += 50;
  }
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
      'restored session: the splash stays for its full 3900ms '
      'choreography, then the 550ms sweep removes it (~4450ms)',
      (tester) async {
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    // Home mounts underneath almost at once; the splash covers it
    // for the whole choreography, which is why the under-tree park
    // (Dec 23, 2026) keeps it Offstage until 3800ms — mounted, not
    // laid out or painted, hence skipOffstage: false here. At 1300ms
    // — past where the reverted COLDOPEN rule had already removed
    // the splash — the splash must still be on screen, mid-glide.
    await _pumpSteps(tester, 1300);
    expect(find.byType(HomeScreen, skipOffstage: false), findsOneWidget);
    expect(find.byType(SplashScreen), findsOneWidget);
    // Still up late in the choreography (spin-return window) and
    // just before the fixed dismissal.
    await _pumpSteps(tester, 1700);
    expect(find.byType(SplashScreen), findsOneWidget);
    await _pumpSteps(tester, 850);
    expect(find.byType(SplashScreen), findsOneWidget);
    // Dismissal at 3900ms + the 550ms sweep: gone at ~4450ms.
    final goneAt = await _splashGoneAt(tester, 900);
    expect(goneAt, isNotNull);
    expect(3850 + goneAt!, greaterThanOrEqualTo(4400));
    expect(3850 + goneAt, lessThanOrEqualTo(4500));
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets(
      'the choreography window holds even when Home paints at once',
      (tester) async {
    await tester.pumpWidget(_app(
      session: _seededStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 400));
    // 500ms in: Home is mounted underneath (parked Offstage behind
    // the opening), the splash still shows.
    expect(find.byType(HomeScreen, skipOffstage: false), findsOneWidget);
    expect(find.byType(SplashScreen), findsOneWidget);
    // Past the old COLDOPEN exit point the splash still shows:
    // the composition runs to its own completion.
    await _pumpSteps(tester, 800);
    expect(find.byType(SplashScreen), findsOneWidget);
    await _splashGoneAt(tester, 4000);
  });

  testWidgets(
      'no stored session: the splash still runs its full 3900ms '
      'before revealing Welcome', (tester) async {
    await tester.pumpWidget(_app(
      session: FakeSessionStore(),
      onboarding: _fakeOnboardingStore(<String, String>{}),
    ));
    await _pumpSteps(tester, 1300);
    expect(find.byType(WelcomeScreen, skipOffstage: false), findsOneWidget);
    expect(find.byType(SplashScreen), findsOneWidget);
    final goneAt = await _splashGoneAt(tester, 3400);
    expect(goneAt, isNotNull);
    expect(1300 + goneAt!, greaterThanOrEqualTo(4400));
    expect(1300 + goneAt, lessThanOrEqualTo(4500));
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
    // timer does not wait on the restore.
    final goneAt = await _splashGoneAt(tester, 900);
    expect(goneAt, isNotNull,
        reason: 'the fixed dismissal must fire without a restore');
    expect(3850 + goneAt!, lessThanOrEqualTo(4500));
    gate.complete();
    await tester.pump(const Duration(milliseconds: 100));
    // Home mounts after the delayed restore and starts its entrance
    // timers. Drain them before the widget-test teardown.
    await tester.pump(const Duration(milliseconds: 400));
  });
}
