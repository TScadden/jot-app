import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'package:tabs_lab/src/features/auth/bandit_welcome_screen.dart';
import 'package:tabs_lab/src/features/auth/login_screen.dart';
import 'package:tabs_lab/src/features/auth/email_verification_screen.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_flow.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'google_sign_in_r24_test.dart'
    show FakeAuthApiClient, FakeGoogleSignInService;

import 'onboarding_r32_test.dart' show FakeOnboardingHC;
import 'test_helpers.dart';

const fixtureHost = 'tabs-staging.example.test';
const fixtureUrl = 'https://$fixtureHost';

void main() {
  test('approved canonical dedicated HTTPS origin only', () {
    expect(TabsEnvironment.validStagingOrigin(fixtureHost, fixtureUrl), isTrue);
    for (final url in [
      '', 'http://$fixtureHost', '$fixtureUrl/', '$fixtureUrl:444',
      '$fixtureUrl/path', '$fixtureUrl?q=x', '$fixtureUrl#x',
      'https://me@$fixtureHost', TabsEnvironment.productionBaseUrl,
      'https://unapproved.example.test',
    ]) {
      expect(TabsEnvironment.validStagingOrigin(fixtureHost, url), isFalse);
    }
    for (final forbidden in ['api.jottracker.com', 'jottracker.com',
      'www.jottracker.com', '127.0.0.1', 'localhost', 'staging.example.test.']) {
      expect(TabsEnvironment.validStagingOrigin(forbidden, 'https://$forbidden'), isFalse);
    }
  });

  test('stage HTTP fence refuses prod, alternate host, credentials and redirects', () async {
    var calls = 0;
    final client = StagingApiClient(MockClient((request) async {
      calls++;
      expect(request.url.host, fixtureHost);
      expect(request.followRedirects, isFalse);
      return http.Response('', 302, headers: {'location': TabsEnvironment.productionBaseUrl});
    }), Uri.parse(fixtureUrl));
    for (final url in [
      TabsEnvironment.productionBaseUrl, 'https://other.example.test',
      'http://$fixtureHost', '$fixtureUrl:444', 'https://user@$fixtureHost',
    ]) {
      await expectLater(client.get(Uri.parse(url)), throwsStateError);
    }
    expect(calls, 0);
    final response = await client.get(Uri.parse('$fixtureUrl/api/auth/login'));
    expect(response.statusCode, 302);
    expect(calls, 1);
    client.close();
    final unapproved = StagingApiClient(MockClient((_) async =>
        throw StateError('must never reach network')), null);
    await expectLater(unapproved.get(Uri.parse(fixtureUrl)), throwsStateError);
    unapproved.close();
  });

  test('auth and authed API default to the same isolated build origin', () async {
    final expected = TabsEnvironment.isStaging ? fixtureUrl : TabsEnvironment.productionBaseUrl;
    expect(TabsEnvironment.validBuild, isTrue);
    expect(AuthApiClient.defaultBaseUrl, expected);
    expect(TabsBackend.defaultBaseUrl, expected);
    var authCalls = 0;
    final auth = AuthApiClient(client: MockClient((request) async {
      authCalls++;
      expect(request.url.origin, expected);
      expect(request.url.path, '/api/auth/login');
      if (TabsEnvironment.isStaging) expect(request.followRedirects, isFalse);
      return http.Response('{"error":"fixture"}', 400);
    }));
    await auth.login(email: 'fixture@example.test', password: 'test-only');
    expect(authCalls, 1);
    final session = FakeSessionStore()
      ..token = 'synthetic-token'
      ..email = 'fixture@example.test'
      ..emailVerified = true;
    var calls = 0;
    final tabs = TabsBackend(sessionStore: session, client: MockClient((request) async {
      calls++;
      expect(request.url.origin, expected);
      expect(request.headers['authorization'], 'Bearer synthetic-token');
      if (TabsEnvironment.isStaging) expect(request.followRedirects, isFalse);
      return http.Response('{}', 200);
    }));
    expect((await tabs.labsJsonRequest('GET', '/api/ai-consent'))?.status, 200);
    expect(calls, 1);
  });

  testWidgets('welcome Google remains visible but inert in staging',
      (tester) async {
    var googleCalls = 0;
    var emailCalls = 0;
    await tester.pumpWidget(MaterialApp(home: BanditWelcomeScreen(
      onGoogle: () { googleCalls++; },
      onEmail: () { emailCalls++; },
    )));
    await tester.pumpAndSettle();
    final google = find.byKey(const ValueKey('welcome_google'));
    final email = find.byKey(const ValueKey('welcome_email'));
    expect(google, findsOneWidget);
    expect(email, findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(tester.widget<FilledButton>(google).onPressed == null,
        TabsEnvironment.isStaging);
    if (TabsEnvironment.isStaging) {
      expect(find.textContaining('separate test account'), findsOneWidget);
      expect(tester.widget<FilledButton>(google).style!.backgroundColor!
          .resolve({WidgetState.disabled}), const Color(0x55FFFFFF));
    } else {
      expect(find.textContaining('separate test account'), findsNothing);
    }
    await tester.ensureVisible(google);
    await tester.tap(google);
    await tester.pumpAndSettle();
    expect(googleCalls, TabsEnvironment.isStaging ? 0 : 1);
    await tester.ensureVisible(email);
    await tester.tap(email);
    await tester.pumpAndSettle();
    expect(emailCalls, 1);
    expect(tester.takeException(), isNull);
  });

  for (final register in [false, true]) {
    testWidgets('Google form button preserves stage isolation (register=$register)',
        (tester) async {
      final service = FakeGoogleSignInService();
      final api = FakeAuthApiClient();
      await tester.pumpWidget(MaterialApp(home: LoginScreen(
        initialRegisterMode: register,
        googleSignInService: service,
        authApi: api,
        sessionStore: FakeSessionStore(),
      )));
      final button = find.byKey(const ValueKey('auth_google'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      expect(button, findsOneWidget);
      expect(find.text(register ? 'Continue with Google' : 'Log in with Google'),
          findsOneWidget);
      expect(tester.widget<ElevatedButton>(button).onPressed == null,
          TabsEnvironment.isStaging);
      if (TabsEnvironment.isStaging) {
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(service.calls, 0);
        expect(api.googleCalls, 0);
        expect(tester.takeException(), isNull);
      }
    });
  }

  test('staging pending token permits only mailbox calls; stale success cannot verify replacement session',
      () async {
    final session = FakeSessionStore();
    await session.saveSession(token: 'old-fixture-token',
        refreshToken: 'old-fixture-refresh', email: 'old@example.test',
        emailVerified: false);
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add(request.url.path);
      if (request.url.path == '/api/auth/verify-email') {
        expect(request.headers['authorization'], 'Bearer old-fixture-token');
        started.complete();
        return pending.future;
      }
      throw StateError('unexpected pending product request');
    });
    final backend = TabsBackend(client: client, sessionStore: session);
    TabsBackend.debugResetSharedCaches();
    expect(await backend.fetchSyncPull(), isNull);
    expect(calls, isEmpty);
    final proof = backend.verifyEmailCode('001234');
    await started.future;
    await session.saveSession(token: 'new-fixture-token',
        refreshToken: 'new-fixture-refresh', email: 'new@example.test',
        emailVerified: false);
    pending.complete(http.Response('{}', 200));
    expect(await proof, isA<VerifyEmailUnreachable>());
    expect(session.emailVerified, isFalse);
    expect(session.token, 'new-fixture-token');
    expect(calls, ['/api/auth/verify-email']);
    backend.close();
  }, skip: !TabsEnvironment.isStaging);

  testWidgets('actual compact staging signup survives email switch and process reopen before verification',
      (tester) async {
    TabsBackend.debugResetSharedCaches();
    mockHealthConnectUnavailable();
    mockHcPersistedGrantUnset();
    const email = 'pending-fixture@example.test';
    final disk = <String, String>{};
    final store = OnboardingStore.withStorage(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    final session = FakeSessionStore();
    final calls = <String>[];
    var registrations = 0;
    var pendingProductCalls = 0;
    var refreshes = 0;
    var serverVerified = false;
    var verifyStatus = 401;
    final proofCodes = <Object?>[];
    final proofBearers = <bool>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      calls.add(path);
      if (path == '/api/auth/register') {
        registrations++;
        return http.Response(jsonEncode({
          'token': 'synthetic-pending-bearer',
          'refreshToken': 'synthetic-pending-refresh',
          'email': email, 'emailVerified': false,
        }), 200);
      }
      if (path == '/api/auth/verify-email') {
        proofBearers.add(request.headers['authorization'] ==
            'Bearer synthetic-pending-bearer');
        final code = (jsonDecode(request.body) as Map)['code'];
        proofCodes.add(code);
        if (!proofBearers.last || code != '001234') {
          return http.Response('{}', 400);
        }
        if (verifyStatus == 200) serverVerified = true;
        return http.Response('{}', verifyStatus);
      }
      if (path == '/api/auth/resend-verification') {
        expect(request.headers['authorization'], 'Bearer synthetic-pending-bearer');
        return http.Response('{}', 200);
      }
      if (path == '/api/auth/refresh') {
        refreshes++;
        return http.Response('{}', 401);
      }
      if (!serverVerified || session.emailVerified != true) {
        pendingProductCalls++;
        return http.Response('{"error":"AUTH_TOKEN_INVALID"}', 401);
      }
      return http.Response('{"entries":[],"categories":[],"profile":{"onboardingComplete":false}}', 200);
    });
    final auth = AuthApiClient(client: client);
    final backend = TabsBackend(client: client, sessionStore: session, authApi: auth);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(416, 940);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<void> until(Finder finder) async {
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 160));
        if (finder.evaluate().isNotEmpty) {
          await tester.pump(const Duration(milliseconds: 420));
          return;
        }
      }
      expect(finder, findsOneWidget);
    }

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }

    Future<void> mount() async {
      await tester.pumpWidget(MaterialApp(
        theme: notelDarkTheme(),
        home: AppFlow(
          universalOnboarding: true, banditWelcome: true,
          bootstrapSession: (email: session.email),
          authApi: auth, sessionStore: session, onboardingStore: store,
          tabsBackend: backend, healthConnectService: FakeOnboardingHC(),
          notificationService: FakeReminderNotificationService(),
          weatherApi: WeatherApiClient(client: MockClient((_) async =>
              http.Response('{}', 404))),
        ),
      ));
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
    }

    void stillPending() {
      expect(find.byType(EmailVerificationScreen), findsOneWidget);
      expect(find.byType(OnboardingFlow), findsNothing);
      expect(find.byType(MainShell), findsNothing);
      expect(session.emailVerified, isFalse);
      expect(session.token, 'synthetic-pending-bearer');
      expect(pendingProductCalls, 0);
      expect(refreshes, 0);
      expect(registrations, 1);
    }

    await mount();
    await until(find.text('Welcome\nto Tabs'));
    await tap(find.byKey(const ValueKey('welcome_email')));
    await until(find.byKey(const ValueKey('welcome_choose_login')));
    await tap(find.byKey(const ValueKey('welcome_choose_login')));
    await until(find.text('Welcome Back'));
    await tap(find.text("Don't have an account? Sign Up"));
    await until(find.text('Create Your Account'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), email);
    await tester.enterText(fields.at(1), 'fixture-password-not-real');
    await tap(find.text('I confirm I am 13 or older.'));
    await tap(find.widgetWithText(ElevatedButton, 'Sign Up'));
    await until(find.text('Terms and privacy'));
    await tap(find.byKey(const ValueKey('registration_terms_accept_checkbox')));
    await tap(find.byKey(const ValueKey('registration_manual_data_consent')));
    await tap(find.byKey(const ValueKey('registration_terms_continue')));
    await until(find.byType(EmailVerificationScreen));
    stillPending();

    // Direct app-level product work during the pending session must
    // fail locally, even if an independent observer attempts a pull.
    expect(await backend.fetchSyncPull(), isNull);
    for (final state in [AppLifecycleState.inactive,
      AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(seconds: 4));
    for (final state in [AppLifecycleState.hidden,
      AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    stillPending();

    // Destroy all widget state, then restore from the same durable-session
    // fixture. Do not resubmit registration or auto-renew a pending token.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await mount();
    await until(find.byType(EmailVerificationScreen));
    stillPending();
    expect(await backend.fetchSyncPull(), isNull);
    expect(await backend.resendVerificationCode(), isA<ResendVerificationSent>());

    // A 401 from the mailbox endpoint itself must not initiate a destructive
    // refresh. The code screen remains usable for an explicit retry/login.
    await tester.enterText(find.byKey(const ValueKey('verify_digit_0')), '001234');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    stillPending();

    verifyStatus = 200;
    await tester.enterText(find.byKey(const ValueKey('verify_digit_0')), '001234');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls.where((p) => p == '/api/auth/verify-email'), hasLength(2));
    expect(proofBearers, [true, true]);
    expect(proofCodes, ['001234', '001234']);
    expect(serverVerified, isTrue);
    expect(session.emailVerified, isTrue);
    await until(find.byType(OnboardingFlow));
    expect(tester.widget<OnboardingFlow>(find.byType(OnboardingFlow)).initialStep,
        OnboardingStep.trackingGoals);
    expect(find.text('What are you tracking?'), findsOneWidget);
    expect(find.byType(MainShell), findsNothing);
    expect(await backend.fetchSyncPull(), isNotNull);
    expect(calls.where((p) => p == '/api/auth/verify-email'), hasLength(2));
    expect(calls.where((p) => p == '/api/auth/resend-verification'), hasLength(1));
    expect(calls.where((p) => p == '/api/auth/register'), hasLength(1));
    expect(pendingProductCalls, 0);
    expect(refreshes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }, skip: !TabsEnvironment.isStaging);

  testWidgets('staging password-proved pending login routes to mailbox proof without a product pull',
      (tester) async {
    TabsBackend.debugResetSharedCaches();
    mockHealthConnectUnavailable();
    mockHcPersistedGrantUnset();
    const email = 'pending-login@example.test';
    final session = FakeSessionStore();
    final disk = <String, String>{};
    final store = OnboardingStore.withStorage(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add(request.url.path);
      if (request.url.path == '/api/auth/login') {
        return http.Response(jsonEncode({
          'token': 'synthetic-relogin-bearer',
          'refreshToken': 'synthetic-relogin-refresh',
          'email': email, 'emailVerified': false,
        }), 200);
      }
      return http.Response('{"error":"AUTH_TOKEN_INVALID"}', 401);
    });
    final auth = AuthApiClient(client: client);
    final backend = TabsBackend(client: client, authApi: auth, sessionStore: session);
    await tester.pumpWidget(MaterialApp(home: AppFlow(
      authApi: auth, tabsBackend: backend, sessionStore: session,
      onboardingStore: store, healthConnectService: FakeOnboardingHC(),
      notificationService: FakeReminderNotificationService(),
      weatherApi: WeatherApiClient(client: MockClient((_) async =>
          http.Response('{}', 404))),
    )));
    await tester.pump(const Duration(milliseconds: 3900));
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
    await tester.tap(find.text('Log In'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), email);
    await tester.enterText(fields.at(1), 'fictional-password');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Log In'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.byType(EmailVerificationScreen), findsOneWidget);
    expect(session.emailVerified, isFalse);
    expect(session.token, 'synthetic-relogin-bearer');
    expect(calls, ['/api/auth/login']);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }, skip: !TabsEnvironment.isStaging);

  const owner = '11111111-1111-4111-8111-111111111111';
  const family = '22222222-2222-4222-8222-222222222222';
  const address = 'fixture@example.test';
  final challenge = List.filled(64, 'a').join();
  final proof = List.filled(64, 'b').join();
  final refresh = List.filled(80, 'c').join();
  String fixtureToken(String issuer) => 'fixture.${base64Url.encode(utf8.encode(
      jsonEncode({'iss':issuer,'userId':owner,'email':address,
        'stageSessionFamily':family,'securityVersion':1})))}.fixture';
  Map<String,Object> session(String issuer) => {
    'token':fixtureToken(issuer),'refreshToken':refresh,'userId':owner,
    'email':address,'emailVerified':true,
  };

  test('standing enrollment requests are stage origin only with proof before password', () async {
    final calls = <String>[];
    var wrongIssuer = false;
    final api = AuthApiClient(client: MockClient((request) async {
      expect(request.url.origin, fixtureUrl);
      expect(request.followRedirects, isFalse);
      final body = jsonDecode(request.body) as Map<String,dynamic>;
      final step = request.url.path.split('/').last;
      calls.add(step);
      switch (step) {
        case 'start':
          expect(body, {'email':address});
          return http.Response(jsonEncode({'challenge':challenge}),200);
        case 'verify':
          expect(body, {'challenge':challenge,'code':'012345'});
          return http.Response(jsonEncode({'proof':proof}),200);
        case 'complete':
          expect(body, {'proof':proof, 'password':'stage-test-password','ageConfirmed':true});
          return http.Response(jsonEncode(session(wrongIssuer ?
              TabsEnvironment.productionBaseUrl : fixtureUrl)),201);
        default:
          fail('Unexpected route');
      }
    }));
    if (!TabsEnvironment.isStaging) {
      expect(await api.startStagingEnrollment(email:address), isNull);
      expect(await api.verifyStagingEnrollment(challenge:challenge,code:'012345'),isNull);
      expect(await api.completeStagingEnrollment(proof:proof,email:address,
          password:'stage-test-password',ageConfirmed:true),isA<LoginFailure>());
      expect(calls,isEmpty);
      return;
    }
    expect(await api.startStagingEnrollment(email:address), challenge);
    expect(await api.verifyStagingEnrollment(challenge:challenge,code:'012345'),proof);
    expect(await api.completeStagingEnrollment(proof:proof,email:address,
        password:'stage-test-password',ageConfirmed:true),isA<LoginSuccess>());
    expect(calls,['start','verify','complete']);
    wrongIssuer=true;
    expect(await api.completeStagingEnrollment(proof:proof,email:address,
        password:'stage-test-password',ageConfirmed:true),isA<LoginFailure>());
  });

  testWidgets('approved-email signup is red-only; password first appears after verified mailbox',
      (tester) async {
    final store = FakeSessionStore();
    final calls = <String>[];
    AuthSuccess? success;
    final api = AuthApiClient(client:MockClient((request) async {
      expect(request.url.origin, fixtureUrl);
      final step=request.url.path.split('/').last;
      calls.add(step);
      final body=jsonDecode(request.body) as Map<String,dynamic>;
      switch(step) {
        case 'start':
          expect(body,{'email':address});
          return http.Response(jsonEncode({'challenge':challenge}),200);
        case 'verify':
          expect(body,{'challenge':challenge,'code':'012345'});
          return http.Response(jsonEncode({'proof':proof}),200);
        case 'complete':
          expect(body,{'proof':proof,'password':'stage-test-password','ageConfirmed':true});
          return http.Response(jsonEncode(session(fixtureUrl)),201);
        default: fail('Unexpected route');
      }
    }));
    await tester.pumpWidget(MaterialApp(home:LoginScreen(
        initialRegisterMode:true,authApi:api,sessionStore:store,
        onRegisterSuccess:(value){success=value;})));
    final option=find.byKey(const ValueKey('stage_approved_email_signup'));
    if(!TabsEnvironment.isStaging) {
      expect(option,findsNothing);
      expect(calls,isEmpty);
      return;
    }
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.ensureVisible(option);
    await tester.tap(option);
    // The underlying registration spinner intentionally runs while the modal is open.
    // Pump its opening animation without waiting for an unrelated endless ticker.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final email=find.byKey(const ValueKey('stage_enroll_email'));
    final code=find.byKey(const ValueKey('stage_enroll_code'));
    final password=find.byKey(const ValueKey('stage_enroll_password'));
    final next=find.byKey(const ValueKey('stage_enroll_next'));
    expect(email,findsOneWidget);
    expect(password,findsNothing);
    await tester.enterText(email,address);
    await tester.tap(next);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(code,findsOneWidget);
    expect(password,findsNothing);
    expect(store.token,isNull);
    await tester.enterText(code,'012345');
    await tester.tap(next);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(password,findsOneWidget);
    expect(store.token,isNull);
    await tester.enterText(password,'stage-test-password');
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(calls,['start','verify','complete']);
    expect(store.email,address);
    expect(store.emailVerified,true);
    expect(store.userId,owner);
    expect(success?.emailVerified,true);
    expect(tester.takeException(),isNull);
  });
}
