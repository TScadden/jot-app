import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/features/auth/login_screen.dart';
import 'package:tabs_lab/src/features/auth/email_verification_screen.dart';
import 'package:tabs_lab/src/features/onboarding/setup_loading_screen.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/onboarding/conditions_screen.dart';
import 'package:tabs_lab/src/features/onboarding/consent_screen.dart';
import 'package:tabs_lab/src/features/onboarding/gems_onboarding_screen.dart';
import 'package:tabs_lab/src/features/onboarding/membership_onboarding_screen.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_connections_screen.dart';
import 'package:tabs_lab/src/features/onboarding/post_onboarding_notification_card.dart';
import 'package:tabs_lab/src/features/onboarding/profile_setup_screen.dart';
import 'package:tabs_lab/src/features/onboarding/welcome_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

/// Flow3 capture harness (modeled on gems_capture_test.dart).
/// Frames @ DPR 3.0, 360dp wide, into $ONBOARDING_CAPTURE_OUT
/// (default ~/workspace/build-onboarding/captures).
class _FakeBackend extends TabsBackend {
  @override
  Future<Map<String, dynamic>?> fetchProfile() async => null;
  @override
  Future<bool> fetchIsUnlimited() async => false;
  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async => true;
  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => const [];
  @override
  Future<bool> postLogCategories(List<QuickLogCategory> cats) async => true;
}

class _FakeHC extends HealthConnectService {
  _FakeHC([this.status = HealthConnectStatus.notConnected]);
  final HealthConnectStatus status;
  @override
  bool get isIOS => false;
  @override
  Future<bool> hasPersistedConnection() async =>
      status == HealthConnectStatus.connected;
  @override
  Future<HealthConnectStatus> getGrantStatusOnly() async => status;
  @override
  Future<HealthConnectStatus> getStatus() async => status;
  @override
  Future<Set<String>> requestPermissions() async => const {};
  @override
  Future<void> openHealthConnectSettings() async {}
}

void main() {
  testWidgets('capture the flow3 frames', (tester) async {
    final outDir = Directory(
      Platform.environment['ONBOARDING_CAPTURE_OUT'] ??
          '${Platform.environment['HOME']}/workspace/build-onboarding/captures',
    );
    await tester.runAsync(() => outDir.create(recursive: true));
    final rootKey = GlobalKey();

    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      for (final alias in ['serif', 'Ahem']) {
        final font = FontLoader(alias);
        font.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        font.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await font.load();
      }
      final iconsFile = File(
        '${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/'
        'artifacts/material_fonts/MaterialIcons-Regular.otf',
      );
      if (await iconsFile.exists()) {
        final icons = await iconsFile.readAsBytes();
        final iconLoader = FontLoader('MaterialIcons');
        iconLoader.addFont(
          Future.value(ByteData.view(Uint8List.fromList(icons).buffer)),
        );
        await iconLoader.load();
      }
    });

    Future<void> saveFrame(String name) async {
      await tester.pump();
      final boundary = rootKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 3.0);
        final byteData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(byteData!.buffer.asUint8List());
      });
    }

    Future<void> capture(String name, Widget screen) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: rootKey,
          child: MaterialApp(
            key: ValueKey('capture-app-$name'),
            debugShowCheckedModeBanner: false,
            theme: notelDarkTheme().copyWith(textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'Roboto')),
            home: TickerMode(enabled: false, child: KeyedSubtree(key: ValueKey(name), child: screen)),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() async {
        await precacheImage(
          const AssetImage('assets/images/bandit_cheer_cut_v3.png'),
          rootKey.currentContext!,
        );
        await precacheImage(
          const AssetImage('assets/images/tabs_gem_icon_v1_20261119.png'),
          rootKey.currentContext!,
        );
        await precacheImage(
          const AssetImage('assets/images/ic_tabs_note.png'),
          rootKey.currentContext!,
        );
      });
      await tester.pump();
      await saveFrame(name);
    }

    await capture(
      'flow3_01_signup_360',
      WelcomeScreen(onRegister: () {}, onLogin: () {}),
    );
    await capture(
      'flow3_02_consent_360',
      OnboardingConsentScreen(
          onBack: () {}, onConsent: () {}, onDecline: () {}, preAccount: true),
    );
    await tester.ensureVisible(find.text('Decline'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Decline'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    if (find.text('We need your consent to continue').evaluate().isNotEmpty) {
      await saveFrame('branch_01_consent_declined');
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
