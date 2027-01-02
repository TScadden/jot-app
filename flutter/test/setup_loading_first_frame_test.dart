import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/onboarding/setup_loading_screen.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_header.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_flow.dart';

/// Founder finding (Oct 28, 2026): on the 'Welcome to Tabs' setup
/// screen the content "was all on the left then randomly centered
/// itself."
///
/// Root cause: Scaffold hands its body LOOSE constraints, and a
/// Column under loose cross-axis constraints sizes itself to its
/// widest child. On this screen the widest child changes over time —
/// the title/status texts during loading (the status text even
/// wobbles as its ellipsis dots cycle), then the full-width
/// 'Start keeping Tabs' button when finalize completes — so the
/// under-wide column hugged the left padding, drifted with the dots,
/// and snapped to true center when the button arrived.
///
/// These tests pin the fixed behavior: the column is full width and
/// every element is at its settled position on the FIRST frame, and
/// nothing moves horizontally at any later stage (dot ticks, the
/// Bandit asset decoding, or the finish state arriving).
OnboardingStore _store(Map<String, String> map) => OnboardingStore.withStorage(
  read: (k) async => map[k],
  write: (k, v) async => map[k] = v,
  delete: (k) async => map.remove(k),
);

class _Backend extends TabsBackend {
  List<String>? generated;
  String? generatedContext;
  Map<String, dynamic>? profile;
  @override
  Future<List<String>?> generateCategories(String userContext) async {
    generatedContext = userContext;
    return generated;
  }
  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => const [];
  @override
  Future<({String owner, int generation})?> captureCoachActionSession() async => null;
  @override
  Future<List<QuickLogCategory>?> fetchLogCategoriesOrNull() async => const [];
  @override
  Future<bool> postLogCategories(List<QuickLogCategory> cats) async => true;
  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    profile = fields;
    return true;
  }
}

void main() {
  testWidgets('setup loading paints centered on the first frame and never '
      'shifts horizontally', (tester) async {
    // A surface where the real texts are narrower than the screen,
    // like the founder's phone — the regime where the bug showed.
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const screenCenterX = 300.0; // 600 / 2
    const contentWidth = 552.0; // 600 - 2 * 24 padding

    await tester.pumpWidget(
      MaterialApp(
        home: SetupLoadingScreen(
          onNavigateMain: () {},
          onboardingStore: _store({}),
          backend: _Backend(),
        ),
      ),
    );

    final column = find.byKey(const ValueKey('setup_completion_layout'));
    final title = find.text('Welcome to Tabs');
    final mascot = find.byType(BanditOnboardingAccent);
    final logo = find.byType(OnboardingHeader);

    void expectSettled(String stage) {
      expect(
        tester.getSize(column).width,
        contentWidth,
        reason: '$stage: column must be full width from the first frame',
      );
      expect(
        tester.getCenter(title).dx,
        screenCenterX,
        reason: '$stage: title must be at screen center',
      );
      expect(
        tester.getCenter(logo).dx,
        screenCenterX,
        reason: '$stage: logo must be at screen center',
      );
      expect(
        tester.getCenter(mascot).dx,
        screenCenterX,
        reason: '$stage: mascot must be at screen center',
      );
      // Current plush Bandit occupies its exact reserved box from
      // the first frame — no zero-width pop-in after decode.
      expect(
        tester.getSize(mascot),
        const Size(152 * 841 / 946, 152),
        reason: '$stage: mascot box must be its settled size',
      );
    }

    // FIRST FRAME — before any async work, asset decode, or timer.
    expectSettled('first frame');

    // Dot ticks: the status ellipsis must not drag the layout.
    await tester.pump(const Duration(milliseconds: 600));
    expectSettled('after dot tick 1');
    await tester.pump(const Duration(milliseconds: 600));
    expectSettled('after dot tick 2');

    // Let the Bandit asset actually decode, then paint again.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    expectSettled('after bandit decode');

    // Finalize completes: status text swaps and the button arrives.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Start keeping Tabs'), findsOneWidget);
    expect(find.text('Your profile is all set up!'), findsOneWidget);
    expectSettled('after finish');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('actual setup completion scrolls the entire recap with a fixed CTA '
      'on a compact large-text phone', (tester) async {
    tester.view.physicalSize = const Size(320, 570);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final map = <String, String>{};
    final store = _store(map);
    final story = List.generate(16, (i) =>
        'Fictional example ${i + 1}: I want to record my routine and review it later.')
        .join('\n');
    const goals = ['Track everyday patterns', 'Prepare a personal summary'];
    const conditions = ['Example condition one', 'Example condition two'];
    await store.setProfileContext(story, goals);
    await store.setConditions(conditions);
    final backend = _Backend()..generated = ['Example tracker'];
    var completed = 0;
    await tester.pumpWidget(MaterialApp(
      theme: BanditOnboardingStyle.apply(ThemeData.dark()),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.8),
        ),
        child: child!,
      ),
      home: OnboardingFlow(
        initialStep: OnboardingStep.setupLoading,
        onboardingStore: store,
        backend: backend,
        onComplete: () => completed++,
        onDeclineConsent: () {},
      ),
    ));
    final cta = find.byKey(const ValueKey('setup_completion_cta'));
    final scroll = find.byKey(const ValueKey('setup_completion_scroll'));
    expect(cta, findsNothing);
    expect(find.byType(BanditOnboardingAccent), findsOneWidget);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(cta, findsOneWidget);
    expect(find.text('Your profile is all set up!'), findsOneWidget);
    expect(find.byType(OnboardingHeader), findsOneWidget);
    expect(find.byType(OnboardingProgressBar), findsOneWidget);
    final ctaBefore = tester.getRect(cta);
    expect(ctaBefore.bottom, lessThanOrEqualTo(570));
    expect(ctaBefore.top, greaterThanOrEqualTo(tester.getRect(scroll).bottom));
    expect(map[OnboardingStore.onboardingCompleteKey], 'true');
    expect(backend.profile?['userContext'],
        OnboardingStore.composeProfileContext(story, goals));
    expect(backend.generatedContext,
        OnboardingStore.composeProfileContext(story, goals));
    expect(find.text("You told us you're tracking: ${conditions.join(', ')}"),
        findsOneWidget);
    expect(find.text('Your selected goals: ${goals.join(' ')}'), findsOneWidget);
    final words = find.text('In your words: "$story"');
    expect(words, findsOneWidget);
    expect(tester.widget<Text>(words).maxLines, isNull);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: words, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(find.text('From what you wrote, Tabs built these trackers: Example tracker'),
        findsOneWidget);
    final footer = find.text('You can change any of this anytime in Settings.');
    await tester.ensureVisible(footer);
    await tester.pumpAndSettle();
    expect(footer.hitTestable(), findsOneWidget);
    expect(tester.getRect(footer).bottom,
        lessThanOrEqualTo(tester.getRect(scroll).bottom));
    expect(tester.getRect(cta), ctaBefore);
    expect(tester.takeException(), isNull);
    await tester.tap(cta);
    await tester.pumpAndSettle();
    expect(completed, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

