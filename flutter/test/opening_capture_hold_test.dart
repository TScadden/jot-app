import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

import 'test_helpers.dart';

/// Opening-splash hold for the app-open capture (Dec 23, 2026) —
/// the fix for "the intro splash screen is lagging out now"
/// (founder, Dec 23, laggier still on 100317).
///
/// The app-open capture is the heaviest thing a cold start does on
/// the UI isolate, and since the today-salvage (#360) a device whose
/// day holds tens of thousands of readings pays a summary, a capture
/// leg merge and a series write on EVERY launch. The cold-start door
/// fired it while the opening was still playing. It now waits out
/// the opening, like this flow's tap destinations.
Widget _app() => MaterialApp(
      home: AppFlow(
        authApi: AuthApiClient(
            client: MockClient((_) async => http.Response('{}', 200))),
        sessionStore: FakeSessionStore()
          ..token = 'fake-access-old'
          ..refreshToken = 'fake-refresh-old'
          ..email = 'founder@tabs.app',
        onboardingStore: OnboardingStore.withStorage(
          read: (k) async => null,
          write: (k, v) async {},
          delete: (k) async {},
        ),
        weatherApi: WeatherApiClient(
            client: MockClient((_) async => http.Response('{}', 200))),
      ),
    );

Future<void> _pumpSteps(WidgetTester tester, int ms) async {
  var elapsed = 0;
  while (elapsed < ms) {
    await tester.pump(const Duration(milliseconds: 50));
    elapsed += 50;
  }
}

void main() {
  setUp(() {
    AppFlow.debugAppOpenCaptureHeld = false;
    TabsBackend.debugResetSharedCaches();
    TabsBackend.onSessionExpired = null;
    mockHealthConnectUnavailable();
    mockHcPersistedGrantUnset();
  });
  tearDown(() {
    AppFlow.debugAppOpenCaptureHeld = false;
    TabsBackend.onSessionExpired = null;
  });

  testWidgets('a cold start parks its app-open capture behind the opening',
      (tester) async {
    await tester.pumpWidget(_app());
    // The restore lands Home under the splash early; the capture it
    // asks for is parked rather than run.
    await _pumpSteps(tester, 500);
    expect(AppFlow.debugAppOpenCaptureHeld, isTrue);
    expect(find.byType(SplashScreen), findsOneWidget);
    // Still parked late in the choreography.
    await _pumpSteps(tester, 3300);
    expect(AppFlow.debugAppOpenCaptureHeld, isTrue);
    expect(find.byType(SplashScreen), findsOneWidget);
    // Dismissal (3900ms) + the exit sweep (550ms): released.
    await _pumpSteps(tester, 800);
    expect(find.byType(SplashScreen), findsNothing);
    expect(AppFlow.debugAppOpenCaptureHeld, isFalse,
        reason: 'the opening has finished — the capture runs now');
  });
}
