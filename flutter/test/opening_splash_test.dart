import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

/// Opening splash replacement (Dec 1, 2026, trial package #2) —
/// ACCEPTANCE checks A1 (timeline math), A2 (composition), A3
/// (heartbeat sound seam). The ending is the founder's REVISED one:
/// trace fades fully out, logo spins back to center, fades out,
/// splash dismissed at 3900ms (+ 550ms AppFlow exit).

Widget _wrap(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(disableAnimations: disableAnimations),
        child: child,
      ),
    ),
  );
}

void main() {
  group('A1 timeline math (pure functions)', () {
    test('logo opacity: in 0–400, out 3300–3800', () {
      expect(openingLogoOpacityAt(0), 0.0);
      expect(openingLogoOpacityAt(400), 1.0);
      expect(openingLogoOpacityAt(550), 1.0);
      expect(openingLogoOpacityAt(1050), 1.0);
      expect(openingLogoOpacityAt(1100), 1.0);
      expect(openingLogoOpacityAt(1800), 1.0);
      expect(openingLogoOpacityAt(2300), 1.0);
      expect(openingLogoOpacityAt(2750), 1.0);
      expect(openingLogoOpacityAt(2900), 1.0);
      expect(openingLogoOpacityAt(3200), 1.0);
      expect(openingLogoOpacityAt(3550), closeTo(0.5, 0.0001));
      expect(openingLogoOpacityAt(3800), 0.0);
      expect(openingLogoOpacityAt(3900), 0.0);
    });

    test('logo scale: 0.70 → 1.00 easeOutBack over 0–550, then 1', () {
      expect(openingLogoScaleAt(0), closeTo(0.70, 0.0001));
      // easeOutBack polynomial at seg 400/550 ≈ 1.07178 (overshoot).
      expect(openingLogoScaleAt(400), closeTo(1.0215, 0.001));
      expect(openingLogoScaleAt(550), closeTo(1.0, 0.0001));
      expect(openingLogoScaleAt(1050), 1.0);
      expect(openingLogoScaleAt(2300), 1.0);
      expect(openingLogoScaleAt(3200), 1.0);
      expect(openingLogoScaleAt(3900), 1.0);
    });

    test('logo center: center → side → spin back to center, y=480', () {
      expect(openingLogoCenterAt(0), const Offset(270, 480));
      expect(openingLogoCenterAt(400), const Offset(270, 480));
      expect(openingLogoCenterAt(550), const Offset(270, 480));
      expect(openingLogoCenterAt(1050), const Offset(118, 480));
      expect(openingLogoCenterAt(1100), const Offset(118, 480));
      expect(openingLogoCenterAt(1800), const Offset(118, 480));
      expect(openingLogoCenterAt(2300), const Offset(118, 480));
      expect(openingLogoCenterAt(2750).dx, inInclusiveRange(118, 194));
      expect(openingLogoCenterAt(2750).dy, 480);
      // Mid-spin (seg 0.5 → easeInOutCubic 0.5): exactly halfway.
      expect(openingLogoCenterAt(2900), const Offset(194, 480));
      expect(openingLogoCenterAt(3200), const Offset(270, 480));
      expect(openingLogoCenterAt(3900), const Offset(270, 480));
    });

    test('logo center pinned to exact stage center Y (270, 480)', () {
      expect(openingLogoCenterAt(0), const Offset(270, 480));
      expect(openingLogoCenterAt(3200), const Offset(270, 480));
      expect(openingLogoCenterAt(3900), const Offset(270, 480));
      for (var ms = 0; ms <= 3900; ms += 250) {
        expect(openingLogoCenterAt(ms).dy, 480, reason: 'ms=$ms');
      }
      expect(openingStageWidth, 540);
      expect(openingStageHeight, 960);
      expect(480, openingStageHeight / 2);
    });

    test('logo rotation: one full clockwise turn over 2600–3200', () {
      expect(openingLogoRotationAt(0), 0.0);
      expect(openingLogoRotationAt(2300), 0.0);
      expect(openingLogoRotationAt(2600), 0.0);
      expect(openingLogoRotationAt(2900), closeTo(180.0, 0.0001));
      expect(openingLogoRotationAt(3200), closeTo(360.0, 0.0001));
      expect(openingLogoRotationAt(3900), closeTo(360.0, 0.0001));
    });

    test('trace progress: easeInOutCubic draw over 1100–2300', () {
      expect(openingTraceProgressAt(0), 0.0);
      expect(openingTraceProgressAt(1100), 0.0);
      // seg 700/1200 = 0.5833 → 1 − (0.8333³)/2 ≈ 0.7106.
      expect(openingTraceProgressAt(1800), closeTo(0.7106, 0.001));
      expect(openingTraceProgressAt(2300), 1.0);
      expect(openingTraceProgressAt(2750), 1.0);
      expect(openingTraceProgressAt(3900), 1.0);
    });

    test('trace opacity: 1 until 2300, fully gone by 2750', () {
      expect(openingTraceOpacityAt(0), 1.0);
      expect(openingTraceOpacityAt(1800), 1.0);
      expect(openingTraceOpacityAt(2300), 1.0);
      expect(openingTraceOpacityAt(2525), closeTo(0.5, 0.0001));
      expect(openingTraceOpacityAt(2750), 0.0);
      expect(openingTraceOpacityAt(2900), 0.0);
      expect(openingTraceOpacityAt(3900), 0.0);
    });
  });

  group('A2 composition', () {
    testWidgets('note image + trace + single "Tabs" Text (Dec 12 founder '
        'reversal); logo center-x center → side → center', (tester) async {
      await tester.pumpWidget(_wrap(const SplashScreen()));
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tabs_opening_trace_v2')),
        findsOneWidget,
      );
      // Dec 12, 2026 founder reversal: exactly one Text in the opening
      // composition and its data is 'Tabs'.
      final textFinder = find.byType(Text);
      expect(textFinder, findsOneWidget);
      expect(tester.widget<Text>(textFinder).data, 'Tabs');

      final width = tester.getSize(find.byType(Scaffold)).width;
      double centerFraction() =>
          tester.getCenter(find.byType(Image)).dx / width;

      // Before 0.55s: still at the center fraction.
      await tester.pump(const Duration(milliseconds: 300));
      expect(centerFraction(), closeTo(0.5, 0.001));
      // After 1.05s: at the side fraction 118/540.
      await tester.pump(const Duration(milliseconds: 900));
      expect(centerFraction(), closeTo(118 / 540, 0.001));
      // After 3.20s: spun back to the center fraction.
      await tester.pump(const Duration(milliseconds: 2100));
      expect(centerFraction(), closeTo(0.5, 0.001));
    });
  });

  group('A3 heartbeat sound', () {
    testWidgets('fake player: exactly once when fake time crosses '
        '1550ms, never twice on rebuild', (tester) async {
      var calls = 0;
      Future<void> fake() async {
        calls++;
      }

      // The Opening sound reader is injected ON: the default
      // (store) read goes through the secure-storage platform
      // channel, whose replies never land under fake async.
      await tester.pumpWidget(_wrap(SplashScreen(
        heartbeatPlayer: fake,
        openingSoundEnabled: () async => true,
      )));
      await tester.pump(const Duration(milliseconds: 1549));
      expect(calls, 0);
      await tester.pump(const Duration(milliseconds: 2));
      expect(calls, 1);
      // Rebuild (same type/position) + more time: still exactly once.
      await tester.pumpWidget(_wrap(SplashScreen(
        heartbeatPlayer: fake,
        openingSoundEnabled: () async => true,
      )));
      await tester.pump(const Duration(milliseconds: 2000));
      expect(calls, 1);
    });

    testWidgets('fake player: never called under reduced motion',
        (tester) async {
      var calls = 0;
      Future<void> fake() async {
        calls++;
      }

      await tester.pumpWidget(_wrap(
        SplashScreen(heartbeatPlayer: fake),
        disableAnimations: true,
      ));
      await tester.pump(const Duration(milliseconds: 3000));
      expect(calls, 0);
    });
  });

  group('A2b vertical centering (reduced-motion static frame)', () {
    testWidgets('logo sits at the exact vertical center of the screen',
        (tester) async {
      await tester.pumpWidget(_wrap(
        const SplashScreen(),
        disableAnimations: true,
      ));
      await tester.pump();
      final height = tester.getSize(find.byType(Scaffold)).height;
      expect(
        tester.getCenter(find.byType(Image)).dy / height,
        closeTo(0.5, 0.001),
      );
    });
  });

  group('A4 audio focus (Dec 2, 2026 fix)', () {
    test('the heartbeat context never requests audio focus, and '
        'every other field keeps the plugin default', () {
      final android = openingHeartbeatAudioContext.android;
      // The fix: no focus request — other apps' music is never
      // paused or ducked by the opening.
      expect(android.audioFocus, AndroidAudioFocus.none);
      // The heartbeat's own routing is unchanged.
      expect(android.contentType, AndroidContentType.music);
      expect(android.usageType, AndroidUsageType.media);
      expect(android.isSpeakerphoneOn, isFalse);
      expect(android.stayAwake, isFalse);
    });
  });

  group('A5 Opening sound setting (Dec 2, 2026)', () {
    testWidgets('OFF: the player is never invoked, however long '
        'the opening runs', (tester) async {
      var calls = 0;
      Future<void> fake() async {
        calls++;
      }

      await tester.pumpWidget(_wrap(SplashScreen(
        heartbeatPlayer: fake,
        openingSoundEnabled: () async => false,
      )));
      await tester.pump(const Duration(milliseconds: 1549));
      expect(calls, 0);
      await tester.pump(const Duration(milliseconds: 2000));
      expect(calls, 0);
    });

    testWidgets('a failing setting read resolves to ON (the '
        'shipped default is never silenced by a broken store)',
        (tester) async {
      var calls = 0;
      Future<void> fake() async {
        calls++;
      }

      await tester.pumpWidget(_wrap(SplashScreen(
        heartbeatPlayer: fake,
        openingSoundEnabled: () async =>
            throw StateError('store unavailable'),
      )));
      await tester.pump(const Duration(milliseconds: 1600));
      expect(calls, 1);
    });
  });
}
