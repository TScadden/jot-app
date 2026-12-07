import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_flow.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_header.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Wave D — D1 (SCORECARD-11 §4 item 1): onboarding motion pass.
/// A fade/slide step transition on the flow's step switch and an
/// animated segmented progress-bar fill, both under the existing
/// reduced-motion gate (animations.dart): with animations
/// disabled the final state renders instantly. Motion only — no
/// copy changes, and the transition never gates navigation.

OnboardingStore _fakeStore(Map<String, String> map) =>
    OnboardingStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

class _FakeBackend extends TabsBackend {
  @override
  Future<Map<String, dynamic>?> fetchProfile() async => null;
  @override
  Future<bool> fetchIsUnlimited() async => false;
  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async => true;
}

class _FakeHC extends HealthConnectService {
  @override
  Future<bool> hasPersistedConnection() async => false;
  @override
  Future<HealthConnectStatus> getStatus() async =>
      HealthConnectStatus.notConnected;
  @override
  Future<Set<String>> requestPermissions() async => const {};
  @override
  Future<void> openHealthConnectSettings() async {}
}

Widget _flow({bool disableAnimations = false}) {
  final flow = OnboardingFlow(
    initialStep: OnboardingStep.consent,
    onboardingStore: _fakeStore({}),
    backend: _FakeBackend(),
    healthConnectService: _FakeHC(),
    onComplete: () {},
    onDeclineConsent: () {},
  );
  return MaterialApp(
    home: disableAnimations
        ? MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: flow,
          )
        : flow,
  );
}

Color _segmentColor(WidgetTester tester, int i) {
  final container = tester.widget<Container>(
      find.byKey(ValueKey('onboarding_progress_segment_$i')));
  return (container.decoration! as BoxDecoration).color!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('D1 step transition', () {
    testWidgets('the step switch is wrapped in an AnimatedSwitcher '
        'and steps still navigate forward and back', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_flow());
      await tester.pump();

      expect(find.byType(AnimatedSwitcher), findsOneWidget);
      expect(find.text('Privacy & Data Consent'), findsOneWidget);

      // Forward: consent → profile.
      await tester.tap(find.widgetWithText(FilledButton, 'I consent'));
      await tester.pumpAndSettle();
      expect(find.text("Let's get you set up!"), findsOneWidget);
      expect(find.text('Privacy & Data Consent'), findsNothing);

      // Back: profile → consent (header back button).
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.text('Privacy & Data Consent'), findsOneWidget);
      expect(find.text("Let's get you set up!"), findsNothing);
    });

    testWidgets('reduced motion: the incoming step renders '
        'instantly, with no transition frames', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_flow(disableAnimations: true));
      await tester.pump();

      final switcher = tester.widget<AnimatedSwitcher>(
          find.byType(AnimatedSwitcher));
      expect(switcher.duration, Duration.zero);

      await tester.tap(find.widgetWithText(FilledButton, 'I consent'));
      // ONE pump: the new step is fully present and the old one
      // gone — no outgoing child lingers mid-transition.
      await tester.pump();
      expect(find.text("Let's get you set up!"), findsOneWidget);
      expect(find.text('Privacy & Data Consent'), findsNothing);
    });
  });

  group('D1 progress bar fill', () {
    testWidgets('settled bar renders exact fill colors on first '
        'build (no animation on mount)', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: OnboardingProgressBar(currentSegment: 2),
        ),
      ));
      await tester.pump();
      expect(_segmentColor(tester, 1), NotelColors.primary);
      expect(_segmentColor(tester, 2), NotelColors.primary);
      expect(_segmentColor(tester, 3), NotelColors.surfaceHigh);
      expect(_segmentColor(tester, 6), NotelColors.surfaceHigh);
    });

    testWidgets('segment change animates the fill: mid-tween the '
        'newly filling segment is between the two colors, and the '
        'bar settles on the exact final colors', (tester) async {
      var segment = 1;
      late StateSetter setHost;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setHost = setState;
              return OnboardingProgressBar(currentSegment: segment);
            },
          ),
        ),
      ));
      await tester.pump();
      expect(_segmentColor(tester, 2), NotelColors.surfaceHigh);

      setHost(() => segment = 3);
      await tester.pump();
      // 175 ms into the 250 ms tween the fill position is 2.4:
      // segment 3 is 40% filled — strictly between the two colors
      // (at exactly 125 ms the position is 2.0 and segment 3 is
      // still untouched, so the probe must sit past halfway).
      await tester.pump(const Duration(milliseconds: 175));
      final mid = _segmentColor(tester, 3);
      expect(mid, isNot(NotelColors.primary));
      expect(mid, isNot(NotelColors.surfaceHigh));

      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(_segmentColor(tester, 1), NotelColors.primary);
      expect(_segmentColor(tester, 2), NotelColors.primary);
      expect(_segmentColor(tester, 3), NotelColors.primary);
      expect(_segmentColor(tester, 4), NotelColors.surfaceHigh);
    });

    testWidgets('reduced motion: a segment change renders the '
        'final fill instantly', (tester) async {
      var segment = 1;
      late StateSetter setHost;
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setHost = setState;
                return OnboardingProgressBar(currentSegment: segment);
              },
            ),
          ),
        ),
      ));
      await tester.pump();
      setHost(() => segment = 4);
      await tester.pump();
      expect(_segmentColor(tester, 4), NotelColors.primary);
      expect(_segmentColor(tester, 5), NotelColors.surfaceHigh);
    });
  });
}
