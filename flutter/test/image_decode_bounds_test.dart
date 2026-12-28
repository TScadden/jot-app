import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/onboarding/gems_onboarding_screen.dart';
import 'package:tabs_lab/src/features/onboarding/post_onboarding_notification_card.dart';
import 'package:tabs_lab/src/features/settings/connected_apps_tiles.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/widgets/image_decode_bounds.dart';

import 'test_helpers.dart';

/// Pins the decode bounds on art that is drawn far smaller than its
/// source. The onboarding avatars are pinned in welcome_screen_test.
void main() {
  Future<void> pump(WidgetTester tester, Widget child) =>
      tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(body: Center(child: child)),
        ),
      ));

  ImageProvider providerOf(WidgetTester tester, String asset) => tester
      .widget<Image>(find.byWidgetPredicate(
          (w) => w is Image && imageAssetName(w) == asset))
      .image;

  test('imageDecodeExtent is 3x the drawn size, never below 1', () {
    expect(imageDecodeExtent(58), 174);
    expect(imageDecodeExtent(40.5), 122);
    expect(imageDecodeExtent(0), 1);
  });

  test('shared bounds cover the largest site that uses them', () {
    expect(kGoogleLogoDecodeExtent, 66);
    expect(kHealthConnectLogoDecodeExtent, 84);
    expect(kBanditCheerDecodeHeight, 420);
  });

  testWidgets('cheering Bandit shares one bound across onboarding',
      (tester) async {
    const cheer = 'assets/images/bandit_cheer_cut_v3.png';
    await pump(
        tester, GemsOnboardingScreen(onBack: () {}, onContinue: () {}));
    final gems = providerOf(tester, cheer) as ResizeImage;
    await pump(tester,
        PostOnboardingNotificationCard(onAllow: () {}, onDontAllow: () {}));
    final card = providerOf(tester, cheer) as ResizeImage;
    for (final resize in [gems, card]) {
      // Height only, so the decoder keeps the source aspect.
      expect(resize.height, 420);
      expect(resize.width, isNull);
    }
  });

  testWidgets('small mascots are bounded and share a decode across sizes',
      (tester) async {
    for (final size in [20.0, 28.0, 30.0, 36.0]) {
      await pump(tester, CoachMascotAvatar(size: size));
      final resize = providerOf(tester, kCoachAvatarAsset) as ResizeImage;
      expect(resize.width, 108, reason: 'avatar $size');
      expect(resize.height, 108, reason: 'avatar $size');
    }
    for (final height in [54.0, 75.0, 84.0, 96.0]) {
      await pump(tester, CoachMascotFigure(height: height));
      final resize = providerOf(tester, kCoachFullAsset) as ResizeImage;
      expect(resize.height, 288, reason: 'figure $height');
      expect(resize.width, isNull, reason: 'figure $height');
    }
  });

  testWidgets('a mascot that needs the whole source is not bounded',
      (tester) async {
    await pump(tester, const CoachMascotFigure(height: 210));
    expect(providerOf(tester, kCoachFullAsset), isA<AssetImage>());
  });

  testWidgets('AI app marks decode at 3x their 34 dp badge', (tester) async {
    await pump(tester, const AiAppsStack());
    for (final name in ['chatgpt', 'claude', 'muse']) {
      final resize =
          providerOf(tester, 'assets/ai_providers/$name.png') as ResizeImage;
      expect(resize.width, 102, reason: name);
      expect(resize.height, 102, reason: name);
    }
  });
}
