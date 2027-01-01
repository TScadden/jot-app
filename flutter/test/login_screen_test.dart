import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/features/auth/login_screen.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

import 'test_helpers.dart';

/// VC 100134 — fake auth API returning canned register/login
/// results (the inherited real HTTP client is never used).
class _FakeAuthApi extends AuthApiClient {
  LoginResult registerResult = const LoginFailure(
    LoginFailureKind.server,
    'unconfigured fake',
  );
  LoginResult loginResult = const LoginFailure(
    LoginFailureKind.server,
    'unconfigured fake',
  );

  @override
  Future<LoginResult> register({
    required String email,
    required String password,
    required bool ageConfirmed,
  }) async =>
      registerResult;

  @override
  Future<LoginResult> login({
    required String email,
    required String password,
  }) async =>
      loginResult;
}

/// Vera condition 1 (PR #188 review) — Completer-gated fake: every
/// login/register call is counted and then hangs on its gate, so a
/// test can hold a submit in flight, re-enter via the keyboard, and
/// count how many API calls the `_isLoading` entry guards let
/// through. The instant-result [_FakeAuthApi] above can never
/// observe this: its calls complete before a second submit lands.
class _GatedAuthApi extends AuthApiClient {
  int loginCalls = 0;
  int registerCalls = 0;
  final Completer<LoginResult> loginGate = Completer<LoginResult>();
  final Completer<LoginResult> registerGate = Completer<LoginResult>();

  @override
  Future<LoginResult> login({
    required String email,
    required String password,
  }) {
    loginCalls++;
    return loginGate.future;
  }

  @override
  Future<LoginResult> register({
    required String email,
    required String password,
    required bool ageConfirmed,
  }) {
    registerCalls++;
    return registerGate.future;
  }
}

void main() {
  testWidgets('login screen builds in register mode by default',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    expect(find.text('Create Your Account'), findsOneWidget);
    expect(find.text('Email Address'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.text('Sign Up'), findsOneWidget);
    expect(find.text('I confirm I am 13 or older.'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Already have an account? Log In'), findsOneWidget);
  });

  testWidgets('age attestation renders above the email field in register mode',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    // Attestation (text row and its checkbox) sits above the first
    // text field (email) in the form column.
    final attestationY =
        tester.getCenter(find.text('I confirm I am 13 or older.')).dy;
    final checkboxY = tester.getCenter(find.byType(Checkbox)).dy;
    final emailFieldY = tester.getCenter(find.byType(TextField).first).dy;
    expect(attestationY, lessThan(emailFieldY));
    expect(checkboxY, lessThan(emailFieldY));
    // Toggling to login mode removes the attestation entirely.
    await tester.tap(find.text('Already have an account? Log In'));
    await tester.pump();
    expect(find.text('I confirm I am 13 or older.'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('toggle switches to login mode', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.tap(find.text('Already have an account? Log In'));
    await tester.pump();
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.text('Log In'), findsOneWidget);
    expect(find.text('Forgot Password?'), findsOneWidget);
    expect(find.text('Log in with Google'), findsOneWidget);
    // Age checkbox only exists on the sign-up form.
    expect(find.text('I confirm I am 13 or older.'), findsNothing);
  });

  testWidgets('forgot-password mode shows reset form', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.tap(find.text('Already have an account? Log In'));
    await tester.pump();
    await tester.tap(find.text('Forgot Password?'));
    await tester.pump();
    expect(find.text('Reset Password'), findsOneWidget);
    expect(find.text('Send Reset Link'), findsOneWidget);
    expect(find.text('Password'), findsNothing);
    expect(find.text('Back to Log In'), findsOneWidget);
  });

  testWidgets(
      'VC 100134: register success with emailVerified:false fires '
      'onRegisterSuccess carrying the flag, and the flag reaches '
      'saveSession', (tester) async {
    final api = _FakeAuthApi()
      ..registerResult = const LoginSuccess(
        token: 'tok',
        refreshToken: 'ref',
        email: 'new@tabs.app',
        emailVerified: false,
      );
    final store = FakeSessionStore();
    AuthSuccess? fired;
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        authApi: api,
        sessionStore: store,
        onRegisterSuccess: (s) => fired = s,
      ),
    ));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'new@tabs.app');
    await tester.enterText(fields.at(1), 'secret');
    await tester.tap(find.text('I confirm I am 13 or older.'));
    await tester.pump();
    await tester.tap(find.widgetWithText(ElevatedButton, 'Sign Up'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(fired, isNotNull);
    expect(fired!.email, 'new@tabs.app');
    expect(fired!.emailVerified, isFalse);
    expect(store.emailVerified, isFalse);
  });

  testWidgets(
      'VC 100134: login success with emailVerified:false fires '
      'onLoginSuccess carrying the flag', (tester) async {
    final api = _FakeAuthApi()
      ..loginResult = const LoginSuccess(
        token: 'tok',
        refreshToken: 'ref',
        email: 'back@tabs.app',
        emailVerified: false,
      );
    final store = FakeSessionStore();
    AuthSuccess? fired;
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        initialRegisterMode: false,
        authApi: api,
        sessionStore: store,
        onLoginSuccess: (s) => fired = s,
      ),
    ));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'back@tabs.app');
    await tester.enterText(fields.at(1), 'secret');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Log In'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(fired, isNotNull);
    expect(fired!.emailVerified, isFalse);
    expect(store.emailVerified, isFalse);
  });

  testWidgets('app flow reveals the configured entry after splash exit', (tester) async {
    // Root launches the real SessionStore. Answer ONLY its first-launch
    // reads and pre-account cleanup, rather than leaving them parked
    // on platform channels under the test clock.
    const channel = 'plugins.it_nomads.com/flutter_secure_storage';
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(channel, (message) {
      final call = codec.decodeMethodCall(message);
      final args = call.arguments;
      final key = args is Map ? args['key'] : null;
      if (call.method == 'read' &&
          (key == 'auth_token' ||
              key == 'onboarding_pre_account_in_progress' ||
              key == 'onboarding_pre_account_last_activity' ||
              key == 'onboarding_owner_email' ||
              key == 'onboarding_step_v1')) {
        return Future<ByteData?>.value(codec.encodeSuccessEnvelope(null));
      }
      if (call.method == 'delete' && const {
        'user_context', 'onboarding_profile_context_draft_v1',
        'onboarding_tracking_goals',
        'onboarding_conditions_selected', 'user_conditions',
        'onboarding_step_v1', 'has_consented', 'intro_consultation_seen',
        'onboarding_pre_account_in_progress',
        'onboarding_pre_account_last_activity',
      }.contains(key)) {
        return Future<ByteData?>.value(codec.encodeSuccessEnvelope(null));
      }
      return messenger.delegate.send(channel, message);
    });
    addTearDown(() => messenger.setMockMessageHandler(channel, null));
    await tester.pumpWidget(const TabsLabApp());
    // Splash visible first (the opening has no text at all — its
    // presence is the trace CustomPaint carrying the ship marker).
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(
      find.byKey(const ValueKey('tabs_opening_trace_v2')),
      findsOneWidget,
    );
    // Advance past the opening (3900ms) + exit sweep (550ms,
    // with the same +100ms slack the old 1900/700 pumps carried —
    // the exit ticker starts a frame after the dismissal timer).
    await tester.pump(const Duration(milliseconds: 3900));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump();
    if (const bool.fromEnvironment('TABS_UNIVERSAL_ONBOARDING')) {
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.text('For the days that'), findsNothing);
    } else {
      expect(find.text('For the days that'), findsOneWidget);
    }
    expect(find.byType(SplashScreen), findsNothing);
  });

  testWidgets('login screen honors initialRegisterMode=false', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: LoginScreen(initialRegisterMode: false),
    ));
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.text('Forgot Password?'), findsOneWidget);
    expect(find.text('I confirm I am 13 or older.'), findsNothing);
  });

  testWidgets(
      'card scroll region never overlaps the pinned header (keyboard open)',
      (tester) async {
    // Simulate a keyboard-open viewport: Pixel 9a ~800dp tall with a
    // ~350dp keyboard leaves ~450dp of body.
    tester.view.physicalSize = const Size(1236, 1350);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(
      home: LoginScreen(initialRegisterMode: false),
    ));
    await tester.pump();

    // The scrollable clips its content, so if the scroll region itself
    // starts below the header, nothing inside can ever paint under it.
    final headerRect = tester.getRect(find.text('Tabs'));
    final scrollRect = tester.getRect(find.byType(SingleChildScrollView));
    expect(scrollRect.top,
        greaterThanOrEqualTo(headerRect.bottom));
    // And the card title is fully below the header at rest.
    final titleRect = tester.getRect(find.text('Welcome Back'));
    expect(titleRect.top, greaterThanOrEqualTo(headerRect.bottom));
  });

  testWidgets('card stays vertically centered below the header (keyboard closed)',
      (tester) async {
    // Full-height viewport: Pixel 9a ~800dp tall, no keyboard.
    tester.view.physicalSize = const Size(1236, 2778);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(
      home: LoginScreen(initialRegisterMode: false),
    ));
    await tester.pump();

    final headerRect = tester.getRect(find.text('Tabs'));
    final cardRect =
        tester.getRect(find.byKey(const ValueKey('login_card')));
    final regionTop = headerRect.bottom + 16.0; // header gap
    final regionBottom = 926.0; // full Pixel 9a height in dp
    final topSpace = cardRect.top - regionTop;
    final bottomSpace = regionBottom - cardRect.bottom;
    // Roughly centered: the two spaces agree within a loose tolerance.
    expect(topSpace, greaterThan(0));
    expect(bottomSpace, greaterThan(0));
    expect((topSpace - bottomSpace).abs(), lessThan(48.0));
  });

  testWidgets(
      'Vera condition 1: re-focused password Enter during an in-flight '
      'login fires exactly one API call (double-submit guard)',
      (tester) async {
    final api = _GatedAuthApi();
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        initialRegisterMode: false,
        authApi: api,
        sessionStore: FakeSessionStore(),
      ),
    ));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'back@tabs.app');
    await tester.enterText(fields.at(1), 'secret');
    // First submit via password-field Enter. The gated fake hangs,
    // so the login stays in flight with _isLoading true.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(api.loginCalls, 1);
    // The first `done` drops focus, so a back-to-back second `done`
    // never reaches onSubmitted — the re-focus is what makes this a
    // real reproduction (Vera's mutation harness, PR #188 review).
    // Re-focus the password field and fire Enter again mid-flight:
    // the _isLoading entry guard must swallow it.
    await tester.tap(fields.at(1));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(api.loginCalls, 1);
    // Release the in-flight call so the tree settles clean.
    api.loginGate.complete(const LoginSuccess(
      token: 'tok',
      refreshToken: 'ref',
      email: 'back@tabs.app',
      emailVerified: true,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.loginCalls, 1);
  });

  testWidgets(
      'Vera condition 1: re-focused password Enter during an in-flight '
      'register fires exactly one API call (double-submit guard)',
      (tester) async {
    final api = _GatedAuthApi();
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        authApi: api,
        sessionStore: FakeSessionStore(),
      ),
    ));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'new@tabs.app');
    await tester.enterText(fields.at(1), 'secret');
    await tester.tap(find.text('I confirm I am 13 or older.'));
    await tester.pump();
    // Focus the password field, then submit via Enter; the gated
    // fake holds the register in flight.
    await tester.tap(fields.at(1));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(api.registerCalls, 1);
    // Re-focus (the first `done` dropped focus) and Enter again
    // mid-flight: _onRegisterPressed's _isLoading guard must
    // swallow the second submit.
    await tester.tap(fields.at(1));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(api.registerCalls, 1);
    // Release the in-flight call so the tree settles clean.
    api.registerGate.complete(const LoginSuccess(
      token: 'tok',
      refreshToken: 'ref',
      email: 'new@tabs.app',
      emailVerified: false,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.registerCalls, 1);
  });

  testWidgets('explicit Terms gate sends no registration before acceptance',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 940);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _GatedAuthApi();
    AuthSuccess? registration;
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        registrationTermsGate: true,
        authApi: api,
        sessionStore: FakeSessionStore(),
        onRegisterSuccess: (result) => registration = result,
      ),
    ));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'new@tabs.app');
    await tester.enterText(fields.at(1), 'long-test-password');
    await tester.tap(find.text('I confirm I am 13 or older.'));
    await tester.pumpAndSettle();

    final signUp = find.widgetWithText(ElevatedButton, 'Sign Up');
    await tester.ensureVisible(signUp);
    await tester.tap(signUp);
    await tester.pumpAndSettle();
    expect(find.text('Terms and privacy'), findsOneWidget);
    expect(api.registerCalls, 0);
    final continueButton =
        find.byKey(const ValueKey('registration_terms_continue'));
    await tester.ensureVisible(continueButton);
    expect(tester.widget<FilledButton>(continueButton).onPressed, isNull);

    await tester.ensureVisible(find.text('Decline'));
    await tester.tap(find.text('Decline'));
    await tester.pumpAndSettle();
    expect(api.registerCalls, 0);
    expect(registration, isNull);

    await tester.ensureVisible(signUp);
    await tester.tap(signUp);
    await tester.pumpAndSettle();
    final checkbox =
        find.byKey(const ValueKey('registration_terms_accept_checkbox'));
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    await tester.ensureVisible(continueButton);
    expect(tester.widget<FilledButton>(continueButton).onPressed, isNull);
    final dataConsent =
        find.byKey(const ValueKey('registration_manual_data_consent'));
    await tester.ensureVisible(dataConsent);
    await tester.tap(dataConsent);
    await tester.pumpAndSettle();
    await tester.ensureVisible(continueButton);
    await tester.tap(continueButton);
    await tester.pump(const Duration(milliseconds: 500));
    expect(api.registerCalls, 1);

    api.registerGate.complete(const LoginSuccess(
      token: 'test-token',
      refreshToken: 'test-refresh',
      email: 'new@tabs.app',
      emailVerified: false,
    ));
    await tester.pumpAndSettle();
    expect(registration?.emailVerified, false);
  });

}
