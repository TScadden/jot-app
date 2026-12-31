import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/google_sign_in_service.dart';
import 'package:tabs_lab/src/features/auth/bandit_welcome_screen.dart';
import 'package:tabs_lab/src/features/auth/login_screen.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'google_sign_in_r24_test.dart' show FakeAuthApiClient, FakeGoogleSignInService;
import 'onboarding_r32_test.dart' as r32;
import 'test_helpers.dart';

Future<void> chooseAccount(
  WidgetTester tester,
  String entry,
  String choice,
) async {
  final button = find.byKey(ValueKey(entry));
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey(choice)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('welcome artwork is bounded, text native and small screens scroll',
      (tester) async {
    tester.view.physicalSize = const Size(320, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: notelDarkTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(2),
        ),
        child: child!,
      ),
      home: BanditWelcomeScreen(onGoogle: () {}, onEmail: () {}),
    ));
    expect(find.text('Welcome\nto Tabs'), findsOneWidget);
    expect(find.text('A little help keeping tabs on your health.'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    // Explicit system font families keep the actual native captures and
    // button labels legible and consistent with the approved mock.
    expect(tester.widget<Text>(find.text('Continue with Google'))
        .style?.fontFamily, 'Roboto');
    expect(tester.widget<Text>(find.text('Log in / Sign up'))
        .style?.fontFamily, 'Roboto');
    expect(find.text('Log in / Sign up'), findsOneWidget);
    final art = tester.widget<Image>(find.byWidgetPredicate((w) =>
        w is Image && imageAssetName(w) == BanditWelcomeScreen.artworkAsset));
    expect(art.image, isA<ResizeImage>());
    expect((art.image as ResizeImage).height, lessThanOrEqualTo(946));
    await tester.ensureVisible(find.byKey(const ValueKey('welcome_email')));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('welcome feather masks track the painted image on phones and tablets',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final viewport in [
      const Size(320, 560),
      const Size(412, 915),
      const Size(800, 1024),
    ]) {
      tester.view.physicalSize = viewport;
      await tester.pumpWidget(MaterialApp(
        home: BanditWelcomeScreen(onGoogle: () {}, onEmail: () {}),
      ));
      await tester.pump();
      final art = find.byWidgetPredicate((w) =>
          w is Image && imageAssetName(w) == BanditWelcomeScreen.artworkAsset);
      final artSize = tester.getSize(art);
      expect(artSize.width / artSize.height, closeTo(841 / 946, .001));
      for (final key in [
        'welcome_art_vertical_fade',
        'welcome_art_horizontal_fade',
      ]) {
        final mask = find.byKey(ValueKey(key));
        expect(tester.widget<ShaderMask>(mask).blendMode, BlendMode.dstIn);
        expect(tester.getRect(mask), tester.getRect(art));
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('email entry offers login and returns to welcome via back',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: BanditOnboardingStyle.apply(notelDarkTheme()),
      home: const LoginScreen(showWelcomeInitially: true),
    ));
    await chooseAccount(tester, 'welcome_email', 'welcome_choose_login');
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.byType(BanditWelcomeScreen), findsNothing);
    expect(find.text('Forgot Password?'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pump();
    expect(find.byType(BanditWelcomeScreen), findsOneWidget);
    expect(find.text('Welcome Back'), findsNothing);
  });

  testWidgets('Google existing-account entry reuses secure session path',
      (tester) async {
    final service = FakeGoogleSignInService();
    final api = FakeAuthApiClient()
      ..googleResult = const LoginSuccess(
        token: 'demo-token',
        refreshToken: 'demo-refresh',
        userId: 'demo-user',
        email: 'demo@example.test',
      );
    final session = FakeSessionStore();
    String? email;
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        showWelcomeInitially: true,
        authApi: api,
        sessionStore: session,
        googleSignInService: service,
        onLoginSuccess: (result) => email = result.email,
      ),
    ));
    await chooseAccount(tester, 'welcome_google', 'welcome_choose_login');
    await tester.pump();
    expect(service.calls, 1);
    expect(api.googleCalls, 1);
    expect(api.lastIsRegisterMode, isFalse);
    expect(api.lastAgeConfirmed, isFalse);
    expect(email, 'demo@example.test');
    expect(session.emailVerified, isTrue);
  });

  testWidgets('cancelled Google chooser is quiet and no-account error is actionable',
      (tester) async {
    final service = FakeGoogleSignInService()
      ..outcomeToThrow = const GoogleSignInOutcome.cancelled();
    final api = FakeAuthApiClient()
      ..googleResult = const LoginFailure(
        LoginFailureKind.server,
        'No account was found with that Google account. Please sign up first.',
      );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        showWelcomeInitially: true,
        authApi: api,
        googleSignInService: service,
        sessionStore: FakeSessionStore(),
      ),
    ));
    await chooseAccount(tester, 'welcome_google', 'welcome_choose_login');
    await tester.pump();
    expect(api.googleCalls, 0);
    expect(find.byKey(const ValueKey('welcome_auth_error')), findsNothing);
    service.outcomeToThrow = null;
    await chooseAccount(tester, 'welcome_google', 'welcome_choose_login');
    await tester.pump();
    expect(api.googleCalls, 1);
    expect(find.byKey(const ValueKey('welcome_auth_error')), findsOneWidget);
    expect(find.byKey(const ValueKey('welcome_email')), findsOneWidget);
  });

  testWidgets('Google account creation retains age and terms gates',
      (tester) async {
    final service = FakeGoogleSignInService();
    final api = FakeAuthApiClient();
    await tester.pumpWidget(MaterialApp(
      theme: BanditOnboardingStyle.apply(notelDarkTheme()),
      home: LoginScreen(
        showWelcomeInitially: true,
        registrationTermsGate: true,
        googleSignInService: service,
        authApi: api,
      ),
    ));
    await chooseAccount(tester, 'welcome_google', 'welcome_choose_register');
    expect(find.text('Create Your Account'), findsOneWidget);
    final google = find.text('Continue with Google');
    await tester.ensureVisible(google);
    await tester.tap(google);
    await tester.pump();
    expect(service.calls, 0);
    final age = find.text('I confirm I am 13 or older.');
    await tester.ensureVisible(age);
    await tester.tap(age);
    await tester.pump();
    await tester.ensureVisible(google);
    await tester.tap(google);
    await tester.pumpAndSettle();
    expect(find.text('Terms and privacy'), findsOneWidget);
    expect(service.calls, 0);
    expect(api.googleCalls, 0);
    final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('registration_terms_continue')));
    expect(button.onPressed, isNull);
    // The terms ListView lazily builds the final action on short screens.
    // Scroll as a real user would; keep the actual decline assertion.
    await tester.scrollUntilVisible(
      find.text('Decline'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Decline'));
    await tester.pumpAndSettle();
    expect(service.calls, 0);
    expect(api.googleCalls, 0);
  });

  testWidgets('legacy release signup still enters existing pre-account consent',
      (tester) async {
    final session = FakeSessionStore();
    await tester.pumpWidget(MaterialApp(
      theme: notelDarkTheme(),
      home: AppFlow(
        banditWelcome: true,
        universalOnboarding: false,
        sessionStore: session,
        bootstrapSession: (email: null),
        onboardingStore: r32.fakeOnboardingStore({}),
        tabsBackend: r32.FakeOnboardingBackend(sessionStore: session),
        healthConnectService: r32.FakeOnboardingHC(),
        notificationService: FakeReminderNotificationService(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 3900));
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
    expect(find.byType(BanditWelcomeScreen), findsOneWidget);
    await chooseAccount(tester, 'welcome_email', 'welcome_choose_register');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Privacy & Data Consent'), findsOneWidget);
    expect(find.text('Create Your Account'), findsNothing);
    expect(BanditOnboardingStyle.enabled(
        tester.element(find.text('Privacy & Data Consent'))), isTrue);
  });
}
