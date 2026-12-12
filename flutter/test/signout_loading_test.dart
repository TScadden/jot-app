import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/settings/sign_out_loading_screen.dart';

import 'test_helpers.dart';

/// Sign-out loading screen (founder report Dec 11, 2026: a tap on
/// sign out read as "nothing happened" while the chain ran).
///
/// Seams (the same ones the existing logout suites use):
/// - the REAL [AccountActions] chain runs, with the server revoke
///   faked at [TabsBackend.logoutAccount] (gated by a Completer —
///   logout_bounded_sync_test's `_DialogBackend` seam) and the cache
///   wipe injected via `AccountActions(clearCaches:)`;
/// - chain FAILURE is faked by injecting an [AccountActions] whose
///   `logout()` throws, through `SettingsScreen(accountActions:)` —
///   the screen's existing injection seam. The real chain swallows
///   every leg's error, so a throw out of logout() is the only
///   failure the screen can observe.
/// - AppFlow's navigation is mirrored by [_FlowHost]: MaterialApp
///   whose home swaps its stage on onLogout, with Settings pushed on
///   the ROOT navigator on top of it — exactly how HomeScreen opens
///   Settings (Navigator.of(context).push) above AppFlow.

const _loadingKey = ValueKey('signout_loading_screen');
const _lineKey = ValueKey('signout_heartbeat_line');

SettingsStore _fakeSettings() {
  final map = <String, String>{};
  return SettingsStore.withStorage(
    read: (k) async => map[k],
    write: (k, v) async => map[k] = v,
    delete: (k) async => map.remove(k),
  );
}

class _GatedBackend extends TabsBackend {
  _GatedBackend({super.sessionStore});

  final Completer<void> logoutGate = Completer<void>();

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => {
        'isUnlimited': false,
        'isAdmin': false,
        'nickname': 'Tyson',
        'tag': '1234',
        'profile': <String, dynamic>{},
        'insights': const [],
      };

  @override
  Future<List<HabitDto>?> fetchHabitsOrNull() async => const [];

  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async => true;

  @override
  Future<bool> logoutAccount() async {
    await logoutGate.future;
    return true;
  }
}

class _ThrowingLogoutActions extends AccountActions {
  _ThrowingLogoutActions({super.backend, super.sessionStore, super.settingsStore})
      : super(clearCaches: () async {});

  int calls = 0;

  @override
  Future<bool> logout() {
    calls++;
    return Future<bool>.error(StateError('sign-out chain failed'));
  }
}

class _Harness {
  _Harness({bool failing = false}) {
    session = FakeSessionStore()
      ..token = 'tok'
      ..refreshToken = 'ref'
      ..email = 'a@example.com';
    backend = _GatedBackend(sessionStore: session);
    actions = failing
        ? _ThrowingLogoutActions(
            backend: backend,
            sessionStore: session,
            settingsStore: _fakeSettings())
        : AccountActions(
            backend: backend,
            sessionStore: session,
            settingsStore: _fakeSettings(),
            clearCaches: () async {},
          );
  }

  late final FakeSessionStore session;
  late final _GatedBackend backend;
  late final AccountActions actions;
  int logoutCalls = 0;

  SettingsScreen settings({required VoidCallback onLogout}) => SettingsScreen(
        backend: backend,
        settingsStore: _fakeSettings(),
        accountActions: actions,
        onLogout: onLogout,
        notificationService: FakeReminderNotificationService(),
        urlLauncher: (_) async => true,
      );
}

/// AppFlow mirror: home stage ↔ welcome stage, Settings pushed on the
/// root navigator above it.
class _FlowHost extends StatefulWidget {
  const _FlowHost({required this.harness});
  final _Harness harness;

  @override
  State<_FlowHost> createState() => _FlowHostState();
}

class _FlowHostState extends State<_FlowHost> {
  bool signedIn = true;

  @override
  Widget build(BuildContext context) {
    if (!signedIn) {
      return const Scaffold(
          body: Center(child: Text('WELCOME_STAGE')));
    }
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          key: const ValueKey('open_settings'),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => widget.harness.settings(onLogout: () {
              widget.harness.logoutCalls++;
              setState(() => signedIn = false);
            }),
          )),
          child: const Text('HOME_STAGE'),
        ),
      ),
    );
  }
}

Future<void> _pumpFlow(WidgetTester tester, _Harness h) async {
  tester.view.physicalSize = const Size(1080, 3400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: _FlowHost(harness: h)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('open_settings')));
  await tester.pumpAndSettle();
  expect(find.byType(SettingsScreen), findsOneWidget);
}

/// Opens the Logout? confirmation and confirms it — the user's
/// "sign out" tap. Pumps only one frame afterwards so the chain is
/// still in flight.
Future<void> _tapSignOut(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('logout_button')));
  await tester.pumpAndSettle();
  expect(find.text('Logout?'), findsOneWidget);
  await tester.tap(find.byKey(const ValueKey('confirm_logout')));
  await tester.pump();
}

double _glow(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(find.byKey(_lineKey));
  // The painter's animated parameter: the pulsing glow intensity.
  return ((paint.painter as dynamic).glow as num).toDouble();
}

void main() {
  setUp(() {
    final disk = <String, String>{};
    LogEntryOutbox.instance.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    LogEntryOutbox.instance.debugReset();
  });
  tearDown(() => LogEntryOutbox.instance.debugReset());

  group('sign-out loading screen', () {
    testWidgets(
        'tapping sign out presents the loading state before the chain '
        'resolves', (tester) async {
      final h = _Harness();
      await _pumpFlow(tester, h);
      await _tapSignOut(tester);
      // First frame after the tap: the loading screen is already up
      // while the revoke is still parked on its gate.
      expect(find.byKey(_loadingKey), findsOneWidget);
      expect(find.text('Logout?'), findsNothing,
          reason: 'the confirmation dialog gives way to the loading '
              'screen');
      expect(h.logoutCalls, 0);
      expect(h.backend.logoutGate.isCompleted, isFalse);

      h.backend.logoutGate.complete();
      await tester.pumpAndSettle();
    });

    testWidgets(
        'loading screen shows the heartbeat line with a live pulsing '
        'glow and contains no text widgets at all', (tester) async {
      final h = _Harness();
      await _pumpFlow(tester, h);
      await _tapSignOut(tester);
      expect(find.byKey(_loadingKey), findsOneWidget);
      expect(find.byKey(_lineKey), findsOneWidget);

      // The animated parameter actually changes over pumped time
      // (all pumps stay inside the 2 s revoke bound).
      final samples = <double>[_glow(tester)];
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        samples.add(_glow(tester));
      }
      expect(samples.toSet().length, greaterThan(1),
          reason: 'glow must pulse, got $samples');
      for (final g in samples) {
        expect(g, inInclusiveRange(0.0, 1.0));
      }

      // No text of any kind, no spinner, no other element.
      for (final type in [Text, RichText, EditableText]) {
        expect(
            find.descendant(
                of: find.byKey(_loadingKey), matching: find.byType(type)),
            findsNothing,
            reason: 'no $type on the loading screen');
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      h.backend.logoutGate.complete();
      await tester.pumpAndSettle();
    });

    testWidgets(
        'chain completion navigates to the signed-out state and the '
        'loading state is gone (animation disposed)', (tester) async {
      final h = _Harness();
      await _pumpFlow(tester, h);
      await _tapSignOut(tester);
      expect(find.byKey(_loadingKey), findsOneWidget);

      h.backend.logoutGate.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(_loadingKey), findsNothing);
      expect(find.byType(SettingsScreen), findsNothing,
          reason: 'Settings must not survive sign-out on top of the '
              'signed-out stage');
      expect(find.text('WELCOME_STAGE'), findsOneWidget);
      expect(h.logoutCalls, 1);
      expect(h.session.token, isNull);
      // pumpAndSettle returned, so nothing is still ticking: the
      // pulse controller stopped with the screen.
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets(
        'chain failure keeps the loading screen and surfaces the '
        'failure — no silent return, no message-less hang',
        (tester) async {
      final h = _Harness(failing: true);
      await _pumpFlow(tester, h);
      await _tapSignOut(tester);
      // Well past every sign-out bound: the outcome is settled.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect((h.actions as _ThrowingLogoutActions).calls, 1);
      expect(find.byKey(_loadingKey), findsOneWidget,
          reason: 'the loading screen stays in place on failure');
      expect(
          find.descendant(
              of: find.byKey(_loadingKey),
              matching: find.text(signOutFailureMessage)),
          findsOneWidget);
      expect(find.byKey(_lineKey), findsOneWidget);
      expect(h.logoutCalls, 0,
          reason: 'a failed chain must not navigate as if signed out');
      expect(find.text('WELCOME_STAGE'), findsNothing);

      // Leaving the tree disposes the pulse cleanly (no leaked
      // ticker or controller on the failure path either).
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('the loading state cannot be dismissed mid-chain',
        (tester) async {
      final h = _Harness();
      await _pumpFlow(tester, h);
      await _tapSignOut(tester);
      expect(find.byKey(_loadingKey), findsOneWidget);

      // System back.
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byKey(_loadingKey), findsOneWidget);
      // A tap anywhere (no barrier to dismiss).
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      expect(find.byKey(_loadingKey), findsOneWidget);
      // A programmatic maybePop (what a back affordance would do).
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      await nav.maybePop();
      await tester.pump();
      expect(find.byKey(_loadingKey), findsOneWidget);
      expect(h.logoutCalls, 0);
      expect(h.session.token, 'tok',
          reason: 'still mid-chain: nothing wiped yet');

      h.backend.logoutGate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(_loadingKey), findsNothing);
      expect(find.text('WELCOME_STAGE'), findsOneWidget);
    });
  });
}
