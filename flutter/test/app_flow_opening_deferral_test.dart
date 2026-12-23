import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/daily_summary_open_signal.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';

import 'test_helpers.dart';

/// Opening-splash deferral at the AppFlow level (Dec 2, 2026):
/// a notification destination that arrives while the opening is
/// still showing must WAIT until the opening finishes and Home
/// is up — the destination is delivered then, never dropped and
/// never presented early. The report-presentation half of the
/// same rule lives in the generation service and is covered by
/// report_presentation_hold_test.dart; this file covers AppFlow's
/// own tap routings through the daily-summary destination (the
/// score and migraine routings share the same _splashVisible
/// gate + _onOpeningFinished flush).
///
/// Harness mirrors session_restore_r31_test.dart: a seeded
/// legacy session (empty onboarding map) restores straight to
/// Home underneath the splash.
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

void main() {
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    TabsBackend.onSessionExpired = null;
    NotificationBootstrap.debugReset();
    DailySummaryOpenSignal.instance.debugReset();
  });
  tearDown(() {
    TabsBackend.onSessionExpired = null;
    NotificationBootstrap.debugReset();
    DailySummaryOpenSignal.instance.debugReset();
  });

  MockClient weather() => MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
              '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
              200);
        }
        return http.Response(
            '{"current":{"temperature_2m":61.0,"weather_code":2,"is_day":1}}',
            200);
      });

  /// Pumps AppFlow and waits (in small fake-time steps, staying
  /// well inside the 3900ms opening) until the restore has
  /// landed the flow on Home underneath the splash.
  Future<void> pumpToHomeUnderSplash(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: AppFlow(
        authApi: AuthApiClient(
            client: MockClient((_) async => http.Response('{}', 200))),
        sessionStore: _seededStore(),
        onboardingStore: _fakeOnboardingStore(<String, String>{}),
        weatherApi: WeatherApiClient(client: weather()),
      ),
    ));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      // skipOffstage: false — the stage under the opening is mounted
      // but parked Offstage until 3800ms (the under-tree park, Dec 23,
      // 2026; see main.dart), and finders skip off-stage subtrees.
      if (find.byType(HomeScreen, skipOffstage: false).evaluate().isNotEmpty) {
        return;
      }
    }
    fail('the flow never landed on Home under the splash');
  }

  void dispatchDailySummaryTap() {
    NotificationBootstrap.dispatchNotificationResponse(
      const NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotification,
        payload: dailySummaryNotificationPayload,
      ),
    );
  }

  testWidgets('a daily-summary tap arriving during the opening '
      'is delivered only when the opening finishes', (tester) async {
    await pumpToHomeUnderSplash(tester);
    // The flow IS home (HomeScreen is in the tree, parked Offstage
    // behind the opening) — under the pre-fix routing this tap would
    // have raised the sheet over the opening. The stage is not the
    // gate; the opening is.
    expect(find.byType(HomeScreen, skipOffstage: false), findsOneWidget);
    expect(DailySummaryOpenSignal.instance.hasPendingRequest, isFalse);

    dispatchDailySummaryTap();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(DailySummaryOpenSignal.instance.hasPendingRequest, isFalse,
        reason: 'the destination must wait out the opening');

    // Cross the dismissal (3900ms) and the exit sweep (550ms):
    // the held destination now delivers onto Home.
    await tester.pump(const Duration(milliseconds: 4000));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(DailySummaryOpenSignal.instance.hasPendingRequest, isTrue);
  });

  testWidgets('a daily-summary tap arriving after the opening '
      'delivers immediately (no regression)', (tester) async {
    await pumpToHomeUnderSplash(tester);
    await tester.pump(const Duration(milliseconds: 4000));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(DailySummaryOpenSignal.instance.hasPendingRequest, isFalse);

    dispatchDailySummaryTap();
    await tester.pump();
    await tester.pump();
    expect(DailySummaryOpenSignal.instance.hasPendingRequest, isTrue);
  });
}
