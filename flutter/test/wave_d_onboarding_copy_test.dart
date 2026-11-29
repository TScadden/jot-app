import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/features/onboarding/profile_setup_screen.dart';
import 'package:tabs_lab/src/features/onboarding/setup_loading_screen.dart';

/// Wave D — D3 (SCORECARD-11 §4 item 3; copy: JUNO-WAVE-D-COPY,
/// Juno's signed strings byte-exact). Tappable quick-picks ahead
/// of the profile free-text: a tap inserts the signed starter
/// line as plain editable text, a second tap removes it, zero
/// taps is a complete way through, and the free-text path stays
/// fully sufficient on its own.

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

class _FakeVoice extends VoiceInput {
  @override
  Future<String> startVoiceInput() async => 'dictated words';
}

Future<void> _pumpProfile(
  WidgetTester tester, {
  required void Function() onNext,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: ProfileSetupScreen(
      onBack: () {},
      onNavigateNext: onNext,
      onboardingStore: _fakeStore({}),
      backend: _FakeBackend(),
      voiceInput: _FakeVoice(),
    ),
  ));
  await tester.pump();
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
        find.text('Tapping adds a starting line to the box. Change '
            'or delete any of it — your own words work just as well.'),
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

    testWidgets('tap inserts the exact starter line; a second tap '
        'removes exactly that line', (tester) async {
      await _pumpProfile(tester, onNext: () {});
      await tester.ensureVisible(
          find.byKey(const ValueKey('profile_quick_pick_0')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('profile_quick_pick_0')));
      await tester.pump();
      expect(_boxText(tester), 'I want to track my symptoms day to day.');

      await tester.tap(find.byKey(const ValueKey('profile_quick_pick_2')));
      await tester.pump();
      expect(
        _boxText(tester),
        'I want to track my symptoms day to day.\n'
        'I want to be ready for doctor visits.',
      );

      // Second tap on pick 0 removes ONLY its line.
      await tester.tap(find.byKey(const ValueKey('profile_quick_pick_0')));
      await tester.pump();
      expect(_boxText(tester), 'I want to be ready for doctor visits.');

      // Second tap on pick 2 empties the box again.
      await tester.tap(find.byKey(const ValueKey('profile_quick_pick_2')));
      await tester.pump();
      expect(_boxText(tester), '');
    });

    testWidgets('inserted lines append after text the user already '
        'typed, and stay plain editable text', (tester) async {
      await _pumpProfile(tester, onNext: () {});
      await tester.enterText(
          find.byType(TextField), 'My own opening words come first here.');
      await tester.pump();
      await tester.ensureVisible(
          find.byKey(const ValueKey('profile_quick_pick_4')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('profile_quick_pick_4')));
      await tester.pump();
      expect(
        _boxText(tester),
        'My own opening words come first here.\n'
        'I want to keep everything in one place.',
      );
      // The user can edit the combined text freely (it is ordinary
      // field text, not a locked chip).
      await tester.enterText(
        find.byType(TextField),
        'I want to keep everything in one place, especially my '
        'migraine notes and the treatments I have already tried.',
      );
      await tester.pump();
      expect(
        _boxText(tester),
        'I want to keep everything in one place, especially my '
        'migraine notes and the treatments I have already tried.',
      );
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
