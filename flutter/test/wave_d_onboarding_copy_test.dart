import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/features/onboarding/profile_setup_screen.dart';
import 'package:tabs_lab/src/features/onboarding/setup_loading_screen.dart';

/// Quick picks are independent goal context. Only typed/dictated
/// words belong in the editable field; zero picks remains valid.

OnboardingStore _fakeStore(Map<String, String> map) =>
    OnboardingStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

class _FakeBackend extends TabsBackend {
  Map<String, dynamic>? postedProfile;
  int profilePosts = 0;

  @override
  Future<Map<String, dynamic>?> fetchProfile() async => null;
  @override
  Future<bool> fetchIsUnlimited() async => false;
  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    profilePosts++;
    postedProfile = fields;
    return true;
  }
}

class _FakeVoice extends VoiceInput {
  @override
  Future<String> startVoiceInput() async => 'dictated words';
}

Future<void> _pumpProfile(
  WidgetTester tester, {
  required void Function() onNext,
  OnboardingStore? store,
  _FakeBackend? backend,
  bool deferServerSync = false,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: ProfileSetupScreen(
      onBack: () {},
      onNavigateNext: onNext,
      onboardingStore: store ?? _fakeStore({}),
      backend: backend ?? _FakeBackend(),
      voiceInput: _FakeVoice(),
      deferServerSync: deferServerSync,
    ),
  ));
  await tester.pumpAndSettle();
}

String _boxText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('D3 quick-picks', () {
    testWidgets('prompt, five signed picks and microcopy render '
        'byte-exact, above the unchanged free-text step copy',
        (tester) async {
      await _pumpProfile(tester, onNext: () {});
      expect(
        find.text('What brought you to Tabs? Tap any that fit, or '
            'just write below.'),
        findsOneWidget,
      );
      const labels = [
        'Track my symptoms day to day',
        'Notice patterns over time',
        'Get ready for doctor visits',
        'Keep track of treatments I try',
        'Keep everything in one place',
      ];
      for (var i = 0; i < labels.length; i++) {
        expect(
          find.byKey(ValueKey('profile_quick_pick_$i')),
          findsOneWidget,
        );
        expect(find.text(labels[i]), findsOneWidget, reason: labels[i]);
      }
      expect(
        find.text('Selected goals are included as context. '
            'The box below is just for your own words.'),
        findsOneWidget,
      );
      // The existing step copy is untouched (Juno §4).
      expect(find.text('Tell it like you would tell a new doctor.'),
          findsOneWidget);
      expect(
        find.text('Tabs builds your tracking categories from what '
            'you write here, and your coach uses it from day one.'),
        findsOneWidget,
      );
      // The picks sit ABOVE the free-text box.
      final promptY = tester
          .getTopLeft(find.text('What brought you to Tabs? Tap any '
              'that fit, or just write below.'))
          .dy;
      final boxY = tester.getTopLeft(find.byType(TextField)).dy;
      expect(promptY, lessThan(boxY));
    });

    testWidgets('quick-picks toggle selected state without touching the box',
        (tester) async {
      await _pumpProfile(tester, onNext: () {});
      final first = find.byKey(const ValueKey('profile_quick_pick_0'));
      final third = find.byKey(const ValueKey('profile_quick_pick_2'));
      bool selected(Finder f) => tester.widget<Semantics>(
        find.descendant(of: f, matching: find.byType(Semantics)).first,
      ).properties.selected!;
      await tester.ensureVisible(first);
      await tester.tap(first);
      await tester.pump();
      expect(selected(first), isTrue);
      expect(_boxText(tester), '');
      await tester.ensureVisible(third);
      await tester.tap(third);
      await tester.pump();
      expect(selected(third), isTrue);
      expect(_boxText(tester), '');
      expect(find.text('0 / 100 words'), findsOneWidget);

      await tester.ensureVisible(first);
      await tester.tap(first);
      await tester.pump();
      expect(selected(first), isFalse);
      expect(selected(third), isTrue);
      expect(_boxText(tester), '');
    });

    testWidgets('typed starter-like words and cursor survive a toggle',
        (tester) async {
      await _pumpProfile(tester, onNext: () {});
      const words = 'I want to keep everything in one place.';
      await tester.enterText(find.byType(TextField), words);
      await tester.pump();
      final controller = tester.widget<TextField>(find.byType(TextField)).controller!;
      controller.selection = const TextSelection(baseOffset: 2, extentOffset: 5);
      final pick = find.byKey(const ValueKey('profile_quick_pick_4'));
      await tester.ensureVisible(pick);
      await tester.pump();
      await tester.tap(pick);
      await tester.pump();
      expect(_boxText(tester), words);
      await tester.tap(pick);
      await tester.pump();
      expect(_boxText(tester), words);
    });

    testWidgets('Next sends typed text and only selected context; Back restores both',
        (tester) async {
      final store = _fakeStore({});
      final backend = _FakeBackend();
      var advanced = false;
      const words = 'I feel tired and want to keep track of my fictional daily symptoms.';
      await _pumpProfile(tester, onNext: () => advanced = true, store: store, backend: backend);
      await tester.enterText(find.byType(TextField), words);
      await tester.pump();
      final first = find.byKey(const ValueKey('profile_quick_pick_0'));
      final third = find.byKey(const ValueKey('profile_quick_pick_2'));
      await tester.ensureVisible(first);
      await tester.tap(first);
      await tester.pump();
      await tester.ensureVisible(third);
      await tester.tap(third);
      await tester.pump();
      await tester.ensureVisible(first);
      await tester.tap(first);
      await tester.pump();
      expect(_boxText(tester), words);
      final next = find.widgetWithText(FilledButton, 'Next Step');
      await tester.ensureVisible(next);
      await tester.pump();
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(advanced, isTrue);
      const selectedGoal = 'I want to be ready for doctor visits.';
      final combined = '$words\n\nSelected goals:\n$selectedGoal';
      expect(backend.postedProfile?['userContext'], combined);
      expect(await store.getUserContext(), combined);
      expect((await store.getProfileContextDraft())?.text, words);
      expect((await store.getProfileContextDraft())?.goals, [selectedGoal]);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await _pumpProfile(tester, onNext: () {}, store: store, backend: backend);
      expect(_boxText(tester), words);
      final selected = tester.widget<Semantics>(find.descendant(
        of: find.byKey(const ValueKey('profile_quick_pick_2')),
        matching: find.byType(Semantics),
      ).first).properties.selected;
      expect(selected, isTrue);
    });

    testWidgets('pre-account picks remain local and count as context',
        (tester) async {
      final store = _fakeStore({});
      final backend = _FakeBackend();
      var advanced = false;
      await _pumpProfile(tester, onNext: () => advanced = true,
        store: store, backend: backend, deferServerSync: true);
      for (final i in [0, 2]) {
        final pick = find.byKey(ValueKey('profile_quick_pick_$i'));
        await tester.ensureVisible(pick);
        await tester.tap(pick);
        await tester.pump();
      }
      expect(_boxText(tester), '');
      final next = find.widgetWithText(FilledButton, 'Next Step');
      await tester.ensureVisible(next);
      await tester.pump();
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(advanced, isTrue);
      expect(backend.profilePosts, 0);
      expect((await store.getProfileContextDraft())?.text, '');
      expect((await store.getProfileContextDraft())?.goals.length, 2);
      expect(await store.getUserContext(), contains('Selected goals:'));
      await store.clearPreAccountState();
      expect(await store.getUserContext(), '');
      expect(await store.getProfileContextDraft(), isNull);
    });

    testWidgets('legacy pre-account starter-only draft restores selected goals '
        'with an empty story box', (tester) async {
      const goals = [
        'I want to track my symptoms day to day.',
        'I want to notice patterns over time.',
        'I want to be ready for doctor visits.',
        'I want to keep track of the treatments I try.',
      ];
      final old = goals.join('\n');
      final store = _fakeStore({OnboardingStore.userContextKey: old});
      final backend = _FakeBackend();
      var advanced = false;
      await _pumpProfile(tester, onNext: () => advanced = true, store: store,
          backend: backend, deferServerSync: true);
      expect(_boxText(tester), '');
      expect(find.text('0 / 100 words'), findsOneWidget);
      for (var i = 0; i < 5; i++) {
        final selected = tester.widget<Semantics>(find.descendant(
          of: find.byKey(ValueKey('profile_quick_pick_$i')),
          matching: find.byType(Semantics),
        ).first).properties.selected;
        expect(selected, i < 4);
      }
      // Restore is non-destructive until the user actually advances.
      expect(await store.getUserContext(), old);
      final next = find.widgetWithText(FilledButton, 'Next Step');
      await tester.ensureVisible(next);
      await tester.pump();
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(advanced, isTrue);
      expect(backend.profilePosts, 0);
      expect((await store.getProfileContextDraft())?.text, '');
      expect((await store.getProfileContextDraft())?.goals, goals);
    });

    testWidgets('mixed legacy draft preserves handwritten and edited lines',
        (tester) async {
      const edited = 'I want to notice patterns over time because I track fictional symptoms.';
      const own = 'My own fictional notes stay here.';
      const starter = 'I want to track my symptoms day to day.';
      final store = _fakeStore({
        OnboardingStore.userContextKey: '$starter\n$edited\n$own',
      });
      await _pumpProfile(tester, onNext: () {}, store: store,
          deferServerSync: true);
      expect(_boxText(tester), '$edited\n$own');
      final active = tester.widget<Semantics>(find.descendant(
        of: find.byKey(const ValueKey('profile_quick_pick_0')),
        matching: find.byType(Semantics),
      ).first).properties.selected;
      expect(active, isTrue);
      final inactive = tester.widget<Semantics>(find.descendant(
        of: find.byKey(const ValueKey('profile_quick_pick_1')),
        matching: find.byType(Semantics),
      ).first).properties.selected;
      expect(inactive, isFalse);
    });

    testWidgets('current split draft and account-backed legacy story '
        'retain personally typed exact starter words', (tester) async {
      const own = 'I want to keep everything in one place.';
      final store = _fakeStore({});
      await store.setProfileContext(own, const []);
      await _pumpProfile(tester, onNext: () {}, store: store,
          deferServerSync: true);
      expect(_boxText(tester), own);
      expect(tester.widget<Semantics>(find.descendant(
        of: find.byKey(const ValueKey('profile_quick_pick_4')),
        matching: find.byType(Semantics),
      ).first).properties.selected, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await store.setUserContext(own);
      await _pumpProfile(tester, onNext: () {}, store: store);
      expect(_boxText(tester), own);
    });

    testWidgets('ambiguous composed local context is not rewritten',
        (tester) async {
      const own = 'My own saved story.\n\nSelected goals:\nI want to track my symptoms day to day.';
      final store = _fakeStore({OnboardingStore.userContextKey: own});
      await _pumpProfile(tester, onNext: () {}, store: store,
          deferServerSync: true);
      expect(_boxText(tester), own);
    });

    testWidgets('zero taps is complete: typed text alone enables '
        'Next and advances', (tester) async {
      var advanced = false;
      await _pumpProfile(tester, onNext: () => advanced = true);
      await tester.enterText(
        find.byType(TextField),
        'I have POTS and I want to understand my crashes better '
        'over the coming months.',
      );
      await tester.pump();
      final next = find.widgetWithText(FilledButton, 'Next Step');
      await tester.ensureVisible(next);
      await tester.pump();
      await tester.tap(next);
      await tester.pump();
      expect(advanced, isTrue);
    });
  });

  _d4Main();
}

/// Wave D — D4 (SCORECARD-11 §4 item 4; copy: JUNO-WAVE-D-COPY,
/// Juno's signed heading/templates/closing byte-exact). "Here's
/// what you told us" on setup loading's finished state: pure
/// reflection of the user's own inputs — conditions chosen, goal
/// text verbatim, trackers actually built from their text. Empty
/// elements are omitted; all three empty renders nothing.
class _SetupBackend extends TabsBackend {
  List<String>? generated;

  @override
  Future<List<String>?> generateCategories(String userContext) async =>
      generated;
  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => const [];
  @override
  Future<({String owner, int generation})?> captureCoachActionSession() async => null;
  @override
  Future<List<QuickLogCategory>?> fetchLogCategoriesOrNull() async => const [];
  @override
  Future<bool> postLogCategories(List<QuickLogCategory> cats) async => true;
  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async => true;
}

Future<void> _pumpSetupFinished(
  WidgetTester tester, {
  required Map<String, String> storeMap,
  required _SetupBackend backend,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: SetupLoadingScreen(
      onNavigateMain: () {},
      onboardingStore: _fakeStore(storeMap),
      backend: backend,
    ),
  ));
  await tester.pump();
  // Finalize runs its 2 s settle before the finished state.
  await tester.pump(const Duration(seconds: 3));
  await tester.pump();
  expect(find.text('Your profile is all set up!'), findsOneWidget);
}

void _d4Main() {
  group('D4 reflective summary', () {
    testWidgets('all three elements render with Juno\'s exact '
        'templates, below the unchanged confirmation', (tester) async {
      const goal = 'I want to track my symptoms day to day.\n'
          'I have POTS and bad afternoons.';
      final backend = _SetupBackend()
        ..generated = ['Energy crashes', 'Brain fog'];
      await _pumpSetupFinished(
        tester,
        storeMap: {
          OnboardingStore.userContextKey: goal,
          OnboardingStore.userConditionsKey:
              jsonEncode(['POTS', 'Chronic Migraine']),
        },
        backend: backend,
      );
      expect(find.text('Welcome to Tabs'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('setup_reflective_summary')),
        findsOneWidget,
      );
      expect(find.text("Here's what you told us"), findsOneWidget);
      expect(
        find.text("You told us you're tracking: POTS, Chronic Migraine"),
        findsOneWidget,
      );
      // The goal text is quoted VERBATIM — newline and all.
      expect(find.text('In your words: "$goal"'), findsOneWidget);
      expect(
        find.text('From what you wrote, Tabs built these trackers: '
            'Energy crashes, Brain fog'),
        findsOneWidget,
      );
      expect(
        find.text('You can change any of this anytime in Settings.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('conditions only: goal and trackers lines are '
        'omitted, never filled', (tester) async {
      final backend = _SetupBackend()..generated = ['Unused'];
      await _pumpSetupFinished(
        tester,
        storeMap: {
          OnboardingStore.userConditionsKey: jsonEncode(['Asthma']),
        },
        backend: backend,
      );
      expect(find.text("Here's what you told us"), findsOneWidget);
      expect(find.text("You told us you're tracking: Asthma"),
          findsOneWidget);
      expect(find.textContaining('In your words:'), findsNothing);
      expect(find.textContaining('Tabs built these trackers:'),
          findsNothing);
      expect(
        find.text('You can change any of this anytime in Settings.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('goal only with generation unavailable: the '
        'fallback categories are NOT claimed as built from the '
        'user\'s text', (tester) async {
      final backend = _SetupBackend()..generated = null;
      await _pumpSetupFinished(
        tester,
        storeMap: {
          OnboardingStore.userContextKey:
              'Standing too long makes me dizzy most days.',
        },
        backend: backend,
      );
      expect(
        find.text('In your words: "Standing too long makes me '
            'dizzy most days."'),
        findsOneWidget,
      );
      expect(find.textContaining("You told us you're tracking:"),
          findsNothing);
      expect(find.textContaining('Tabs built these trackers:'),
          findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });

    testWidgets('all three empty: the summary does not render at '
        'all and the finished state is exactly today\'s welcome',
        (tester) async {
      final backend = _SetupBackend();
      await _pumpSetupFinished(
        tester,
        storeMap: const {},
        backend: backend,
      );
      expect(
        find.byKey(const ValueKey('setup_reflective_summary')),
        findsNothing,
      );
      expect(find.text("Here's what you told us"), findsNothing);
      expect(
        find.text('You can change any of this anytime in Settings.'),
        findsNothing,
      );
      expect(find.text('Welcome to Tabs'), findsOneWidget);
      expect(find.text('Start keeping Tabs'), findsOneWidget);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    });
  });
}
