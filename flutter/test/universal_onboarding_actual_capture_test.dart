import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/daily_score_background.dart';
import 'package:tabs_lab/src/data/weekly_report_background.dart';
import 'package:workmanager/workmanager.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/features/auth/email_verification_screen.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/home_checkin_strip.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_anchors.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_overlay.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'test_helpers.dart';

class _DemoAuth extends AuthApiClient {
  _DemoAuth() : super(client: MockClient((_) async => http.Response('{}', 404)));
  int calls = 0;
  int loginCalls = 0;

  @override
  Future<LoginResult> login({required String email, required String password}) async {
    loginCalls++;
    return LoginSuccess(email: email, token: 'returning-preview-fixture',
        refreshToken: 'returning-preview-refresh', emailVerified: true);
  }

  @override
  Future<LoginResult> register({
    required String email, required String password, required bool ageConfirmed,
  }) async {
    calls++;
    return LoginSuccess(
      email: email, token: 'preview-local-only', refreshToken: 'preview-refresh',
      emailVerified: false,
    );
  }
}

class _DemoHealth extends HealthConnectService {
  @override
  bool get isIOS => false;

  @override
  Future<bool> hasPersistedConnection() async => false;

  @override
  Future<HealthConnectStatus> getStatus() async => HealthConnectStatus.notConnected;
}

class _DemoBackend extends TabsBackend {
  _DemoBackend(FakeSessionStore session)
    : this._(session, <Map<String, dynamic>>[], <String>[]);
  _DemoBackend._(FakeSessionStore session,
      List<Map<String, dynamic>> posts, List<String> writes)
    : postedEntries = posts,
      writePaths = writes,
      super(
        sessionStore: session,
        client: MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path.startsWith('/api/sync/')) {
            writes.add(request.url.path);
            if (request.url.path == '/api/sync/entries') {
              final payload = jsonDecode(request.body) as Map<String, dynamic>;
              posts.addAll((payload['entries'] as List).cast<Map<String, dynamic>>());
            }
          }
          return http.Response('{}', 200);
        }),
      );
  final List<Map<String, dynamic>> postedEntries;
  final List<String> writePaths;
  List<Map<String, dynamic>>? freshOwnerCategories;
  int verifies = 0;
  bool holdHomePull = false;
  bool existingLogin = false;
  final homePull = Completer<Map<String, dynamic>?>();

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async {
    if (holdHomePull) return homePull.future;
    final categories = freshOwnerCategories;
    if (categories != null) {
      return {
        'entries': postedEntries.map((row) => Map<String, dynamic>.of(row)).toList(),
        'categories': categories,
        'profile': {'onboardingComplete': true},
      };
    }
    if (existingLogin) {
      return {
        'entries': [
          {'id': 41, 'categoryId': 6, 'body': 'Feeling: 3/5 Today',
           'chips': '["Daily Ranking"]', 'manualText': '',
           'timestamp': DateTime.now().millisecondsSinceEpoch},
        ],
        'categories': [{'id': 6, 'name': 'Mood & Energy', 'isDefault': true}],
        'profile': {'onboardingComplete': true},
      };
    }
    return super.fetchSyncPull();
  }

  @override
  Future<VerifyEmailOutcome> verifyEmailCode(String code) async {
    expect(code, '123456');
    verifies++;
    return super.verifyEmailCode(code);
  }
}

class _PreviewOutbox extends Fake implements OnboardingSyncOutbox {
  Map<String, dynamic>? staged;
  @override
  Future<bool> stageProfile(TabsBackend backend, Map<String, dynamic> fields) async {
    staged = fields;
    return true;
  }
  @override
  Future<bool> flush(TabsBackend backend) async => true;
}

void main() {
  testWidgets('actual onboarding route through real Home, with optional PNG captures',
      (tester) async {
    // This is an isolated UI journey, not an OS scheduling or health
    // capture test. Avoid native Linux process launches and unavailable
    // test-platform bridge timeouts, without bypassing the actual flow.
    mockHealthConnectUnavailable();
    mockHcPersistedGrantUnset();
    DailyScoreBackgroundScheduler.debugSetWorkmanagerBridge(
      initialize: () async {},
      registerPeriodic: (_, _, {frequency, existingWorkPolicy}) async {},
    );
    DailyScoreBackgroundScheduler.debugSetWorkStateProbe(
      readState: () async => 'ENQUEUED',
      recordState: (_) async {},
    );
    WeeklyReportBackgroundScheduler.debugRegisterPeriodic = (
      _, _, {
      Duration frequency = const Duration(hours: 1),
      ExistingPeriodicWorkPolicy existingWorkPolicy =
          ExistingPeriodicWorkPolicy.update,
    }) async {};
    addTearDown(() {
      DailyScoreBackgroundScheduler.debugResetWorkmanagerBridge();
      WeeklyReportBackgroundScheduler.debugRegisterPeriodic = null;
    });
    final captureDir = Platform.environment['ONBOARDING_CAPTURE_OUT'];
    final boundaryKey = GlobalKey();
    final storage = <String, String>{};
    final queueDisk = <String, String>{};
    LogEntryOutbox.instance
      ..debugReset()
      ..debugSetStore(read: (k) async => queueDisk[k],
          write: (k, v) async { queueDisk[k] = v; },
          delete: (k) async { queueDisk.remove(k); });
    addTearDown(LogEntryOutbox.instance.debugReset);
    final store = OnboardingStore.withStorage(
      read: (key) async => storage[key],
      write: (key, value) async { storage[key] = value; },
      delete: (key) async { storage.remove(key); },
    );
    final auth = _DemoAuth();
    final session = FakeSessionStore();
    final backend = _DemoBackend(session);
    final outbox = _PreviewOutbox();
    final notifications = FakeReminderNotificationService();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(416, 940);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    if (captureDir != null) {
      await tester.runAsync(() async {
        await Directory(captureDir).create(recursive: true);
        for (final (family, paths) in <(String, List<String>)>[
          ('Roboto', ['assets/fonts/Roboto-Regular.ttf', 'assets/fonts/Roboto-Bold.ttf']),
          ('MaterialIcons', [
            '${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
          ]),
        ]) {
          final loader = FontLoader(family);
          var files = 0;
          for (final path in paths) {
            final file = File(path);
            if (!await file.exists()) continue;
            final bytes = await file.readAsBytes();
            loader.addFont(Future.value(ByteData.sublistView(bytes)));
            files++;
          }
          if (files > 0) await loader.load();
        }
      });
    }

    Future<void> pumpUntil(Finder finder) async {
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 160));
        if (finder.evaluate().isNotEmpty) {
          await tester.pump(const Duration(milliseconds: 420));
          return;
        }
      }
      expect(finder, findsOneWidget);
    }

    Future<void> capture(String label) async {
      if (captureDir == null) return;
      // Decode the actual on-screen AssetImages before recording. A fake
      // elapsed pump alone does not wait for the image codec's real IO.
      final images = find.byType(Image).evaluate().toList();
      await tester.runAsync(() async {
        for (final element in images) {
          final image = element.widget as Image;
          await precacheImage(image.image, element);
        }
      });
      await tester.pump(const Duration(milliseconds: 300));
      final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2.5);
        try {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$captureDir/$label.png').writeAsBytes(png!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    }

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }

    void noHomeYet() => expect(find.byType(MainShell), findsNothing);

    await tester.pumpWidget(RepaintBoundary(
      key: boundaryKey,
      child: MaterialApp(
        theme: notelDarkTheme(),
        debugShowCheckedModeBanner: false,
        home: AppFlow(
          universalOnboarding: true,
          banditWelcome: true,
          bootstrapSession: (email: null),
          authApi: auth,
          sessionStore: session,
          onboardingStore: store,
          onboardingSyncOutbox: outbox,
          tabsBackend: backend,
          healthConnectService: _DemoHealth(),
          notificationService: notifications,
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    await pumpUntil(find.text('Welcome\nto Tabs'));
    noHomeYet();
    await capture('00-welcome');
    await tap(find.byKey(const ValueKey('welcome_email')));
    await pumpUntil(find.byKey(const ValueKey('welcome_choose_login')));
    await capture('00b-account-choice');
    await tap(find.byKey(const ValueKey('welcome_choose_login')));
    await pumpUntil(find.text('Welcome Back'));
    noHomeYet();
    await capture('01-login');
    await tap(find.text("Don't have an account? Sign Up"));
    await pumpUntil(find.text('Create Your Account'));
    noHomeYet();
    await capture('02-sign-up');

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'demo@example.test');
    await tester.enterText(fields.at(1), 'preview-test-only-password');
    await tap(find.text('I confirm I am 13 or older.'));
    await tap(find.widgetWithText(ElevatedButton, 'Sign Up'));
    await pumpUntil(find.text('Terms and privacy'));
    expect(auth.calls, 0);
    noHomeYet();
    await capture('03-terms-and-privacy');
    await tap(find.byKey(const ValueKey('registration_terms_accept_checkbox')));
    await tap(find.byKey(const ValueKey('registration_manual_data_consent')));
    await tap(find.byKey(const ValueKey('registration_terms_continue')));
    await pumpUntil(find.byType(EmailVerificationScreen));
    noHomeYet();
    expect(auth.calls, 1);
    expect(find.byKey(const ValueKey('verify_resend')), findsOneWidget);
    expect(find.byKey(const ValueKey('verify_change_email')), findsOneWidget);
    await capture('04-verify-email');
    await tester.enterText(find.byKey(const ValueKey('verify_digit_0')), '123456');
    await pumpUntil(find.text('What are you tracking?'));
    expect(backend.verifies, 1);
    noHomeYet();
    await tap(find.text('Sleep'));
    await tap(find.text('Symptoms'));
    await capture('05-tracking-goals');
    await tap(find.widgetWithText(FilledButton, 'Continue'));
    await pumpUntil(find.text('Add conditions'));
    noHomeYet();
    await capture('06-conditions');
    await tap(find.text('Search conditions...'));
    await pumpUntil(find.text('Search conditions'));
    noHomeYet();
    await capture('07-conditions-search');
    await tap(find.byIcon(Icons.close).first);
    await tap(find.text('Skip for now'));
    await pumpUntil(find.text('Tell Bandit about you'));
    noHomeYet();
    await capture('08-tell-bandit');
    const sample = 'I want to keep a record of my sleep and how I feel the next morning.';
    await tester.enterText(find.byType(TextField), sample);
    await tap(find.widgetWithText(FilledButton, 'Continue'));
    await pumpUntil(find.text('Connect health data'));
    noHomeYet();
    await capture('09-connect-health');
    await tap(find.byKey(const ValueKey('universal_health_skip')));
    await pumpUntil(find.text('Want reminders?'));
    noHomeYet();
    await capture('10-optional-notifications');
    // Hold the first Home category/entries pull beyond the actual
    // onboarding transition, not a manually opened tour on settled Home.
    backend.holdHomePull = true;
    await tap(find.text('Skip for now'));
    await pumpUntil(find.byType(HomeScreen));
    expect(find.byType(MainShell), findsOneWidget);
    expect(BanditOnboardingStyle.enabled(tester.element(find.byType(HomeScreen))), isFalse);
    expect(notifications.requestCount, 0);
    expect(outbox.staged?.containsKey('conditions'), false);
    expect(outbox.staged?['userContext'],
      'Tracking goals: Sleep, Symptoms.\n\n$sample');
    expect(await store.getFlow3Completed(), isTrue);
    await pumpUntil(find.byKey(const ValueKey('walkthrough_start')));
    expect(backend.homePull.isCompleted, false);
    expect(find.byType(HomeCheckInStrip), findsOneWidget);
    expect(find.byKey(const ValueKey('home_checkin_number_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('home_checkin_number_5')), findsOneWidget);
    await capture('11-tour-intro');
    await tap(find.byKey(const ValueKey('walkthrough_start')));
    await pumpUntil(find.text('How are you feeling?'));
    final hole = tester.widget<AnimatedSpotlight>(find.byType(AnimatedSpotlight)).hole;
    final anchor = WalkthroughAnchors.rectOf(WalkthroughSpot.feeling)!;
    expect(hole.contains(anchor.center), isTrue);
    for (var level = 1; level <= 5; level++) {
      expect(hole.contains(tester.getCenter(find.byKey(ValueKey('home_checkin_number_$level')))), isTrue);
    }
    // Reproduce the old server's actual first-signup bug: the
    // successful authoritative pull has no category rows at all.
    backend.homePull.complete({
      'entries': <dynamic>[],
      'categories': <dynamic>[],
      'profile': <String, dynamic>{},
    });
    backend.holdHomePull = false;
    backend.freshOwnerCategories = [];
    await tester.pump(const Duration(milliseconds: 600));
    await tap(find.byKey(const ValueKey('walkthrough_skip')));
    expect(find.byType(AnimatedSpotlight), findsNothing);
    expect(find.byType(HomeCheckInStrip), findsOneWidget);
    await capture('11-real-home');
    expect(await store.getWalkthroughShown(), isTrue);

    // The same real Home chip is retryable, but cannot guess id 6
    // or write a ranking into an absent category on this account.
    final chip = find.byKey(const ValueKey('home_checkin_number_3'));
    expect(chip, findsOneWidget);
    await tap(chip);
    await pumpUntil(find.text("Couldn't save your check-in. Please try again."));
    expect(backend.postedEntries, isEmpty);
    expect(backend.writePaths.where((p) => p.endsWith('/categories')), isEmpty);

    // Simulate the server's additive repair/new-owner seed result,
    // not a client-written category. No restart, login or re-onboarding.
    backend.freshOwnerCategories = [
      for (final (id, name) in <(int, String)>[
        (1, 'Symptoms'), (2, 'Food & Eating'), (3, 'Weight & Vitals'),
        (8, 'Medication'), (4, 'Goals & Habits'), (5, 'Sleep'),
        (6, 'Mood & Energy'), (7, 'General'),
      ])
        {'id': id, 'name': name, 'isDefault': true},
    ];
    await tester.pump(const Duration(seconds: 4));
    await tap(chip);
    await pumpUntil(find.text('Morning Score: 3 · Average'));
    for (var i = 0; i < 20 && backend.postedEntries.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(backend.postedEntries, hasLength(1));
    final ranking = backend.postedEntries.single;
    expect(isUuidV4(ranking['id'] as String), isTrue);
    expect(ranking['categoryId'], 6);
    expect(ranking['body'], 'Feeling: 3/5 Today');
    expect(ranking['chips'], '["Daily Ranking"]');
    expect(backend.writePaths.where((p) => p.endsWith('/categories')), isEmpty);
    expect(auth.calls, 1);
    // The ranking is already durable; let the existing header drop
    // animation finish before asserting it is no longer rendered.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(HomeHeaderCenter.dropDuration);
    await tester.pump();
    expect(chip, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // A returning account uses the actual login entrypoint, not
    // _onOnboardingComplete. Even if first-run flags are present,
    // finishing real onboarding was the only automatic tour trigger.
    final returningSession = FakeSessionStore();
    final returningBackend = _DemoBackend(returningSession)..existingLogin = true;
    await tester.pumpWidget(MaterialApp(
      theme: notelDarkTheme(),
      home: AppFlow(
        universalOnboarding: true, banditWelcome: true,
        bootstrapSession: (email: null), authApi: auth,
        sessionStore: returningSession, onboardingStore: store,
        onboardingSyncOutbox: outbox, tabsBackend: returningBackend,
        healthConnectService: _DemoHealth(), notificationService: notifications,
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await pumpUntil(find.text('Welcome\n' 'to Tabs'));
    await tap(find.byKey(const ValueKey('welcome_email')));
    await pumpUntil(find.byKey(const ValueKey('welcome_choose_login')));
    await tap(find.byKey(const ValueKey('welcome_choose_login')));
    await pumpUntil(find.text('Welcome Back'));
    await tester.enterText(find.byType(TextField).at(0), 'demo@example.test');
    await tester.enterText(find.byType(TextField).at(1), 'preview-test-only-password');
    await tap(find.widgetWithText(ElevatedButton, 'Log In'));
    await pumpUntil(find.byType(HomeScreen));
    expect(auth.loginCalls, 1);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('walkthrough_start')), findsNothing);
    expect(WalkthroughAnchors.rectOf(WalkthroughSpot.feeling), isNull);
    expect(find.byType(HomeCheckInStrip), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}