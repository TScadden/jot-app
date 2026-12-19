// Labs tile instant-paint fix (Dec 7, 2026) — the persisted
// DISPLAY-gate verdict.
//
// Diagnosis (~/workspace/build-labs-tile-delay/DIAGNOSIS.md): the
// Labs tile (and the Settings Labs entry) painted only after the
// full sync pull re-proved `dev_access`, and the verdict was never
// persisted — so every Tools mount after a tab switch, a process
// death, or an update started from "hidden" and waited on the
// heaviest fetch in the app.
//
// The fix: LabsGate persists every DEFINITIVE verdict (one derived
// from an actual pull body) in LabsGateVerdictStore, keyed by
// account identity; the two paint surfaces seed from it instantly
// and revalidate with the existing pull; only a fresh definitive
// verdict replaces the seed. The record is a display cache only —
// these tests also pin that it never feeds the gate itself: the
// gate's own answer still comes from the pull, and every Labs API
// call stays behind the server gate exactly as before.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_gate_verdict_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

import 'test_helpers.dart';

/// A verdict store over an in-memory map (the ToolOrderStore
/// debugSetIO pattern).
class _MemoryVerdictStore extends LabsGateVerdictStore {
  final Map<String, String> map;

  _MemoryVerdictStore([Map<String, String>? backing])
      : map = backing ?? <String, String>{} {
    debugSetIO(
      read: (key) async => map[key],
      write: (key, value) async => map[key] = value,
      delete: (key) async => map.remove(key),
    );
  }
}

/// A backend whose pull is fully scripted by the test.
class _PullBackend extends TabsBackend {
  _PullBackend({super.sessionStore});

  Map<String, dynamic>? body;
  bool throwOnPull = false;
  Completer<Map<String, dynamic>?>? hang;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() {
    final h = hang;
    if (h != null) return h.future;
    if (throwOnPull) {
      return Future<Map<String, dynamic>?>.error(StateError('offline'));
    }
    return Future<Map<String, dynamic>?>.value(body);
  }

  @override
  Future<List<HabitDto>?> fetchHabitsOrNull() async => const [];
}

ToolOrderStore _memoryOrderStore() {
  final store = ToolOrderStore();
  final map = <String, String>{};
  store.debugSetIO(
    read: (key) async => map[key],
    write: (key, value) async => map[key] = value,
  );
  return store;
}

const _acctA = 'uid:account-a';
const _acctB = 'uid:account-b';

void main() {
  late _MemoryVerdictStore verdictStore;
  String? currentIdentity;

  setUp(() {
    verdictStore = _MemoryVerdictStore();
    currentIdentity = _acctA;
    LabsGate.verdictStore = verdictStore;
    LabsGate.debugIdentityReader = () async => currentIdentity;
    LabsGate.debugOverride = null;
    LabsGate.debugResolveOverride = null;
    LabsGate.lastDecision = null;
  });

  tearDown(() {
    LabsGate.verdictStore = LabsGateVerdictStore.shared;
    LabsGate.debugIdentityReader = null;
    LabsGate.debugOverride = null;
    LabsGate.debugResolveOverride = null;
    LabsGate.lastDecision = null;
  });

  /// Lets the gate's fire-and-forget persist chain land.
  Future<void> flush() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  group('LabsGateVerdictStore', () {
    test('record + read round-trips both verdicts', () async {
      await verdictStore.record(account: _acctA, on: true);
      expect(await verdictStore.readForAccount(_acctA), isTrue);
      await verdictStore.record(account: _acctA, on: false);
      expect(await verdictStore.readForAccount(_acctA), isFalse);
    });

    test('a record for another account reads as absent', () async {
      await verdictStore.record(account: _acctA, on: true);
      expect(await verdictStore.readForAccount(_acctB), isNull);
    });

    test('absent and malformed records read as absent', () async {
      expect(await verdictStore.readForAccount(_acctA), isNull);
      verdictStore.map[LabsGateVerdictStore.storageKey] = 'not json';
      expect(await verdictStore.readForAccount(_acctA), isNull);
      verdictStore.map[LabsGateVerdictStore.storageKey] =
          jsonEncode({'account': _acctA, 'on': 'yes'});
      expect(await verdictStore.readForAccount(_acctA), isNull);
    });

    test('clear removes the record', () async {
      await verdictStore.record(account: _acctA, on: true);
      await verdictStore.clear();
      expect(await verdictStore.readForAccount(_acctA), isNull);
      expect(verdictStore.map, isNot(contains(LabsGateVerdictStore.storageKey)));
    });
  });

  group('gate persistence — only definitive decisions are written', () {
    test('a pull-derived ON decision is persisted for the account',
        () async {
      expect(LabsGate.enabledForPull({'dev_access': true}), isTrue);
      await flush();
      expect(await verdictStore.readForAccount(_acctA), isTrue);
    });

    test('a pull-derived OFF decision is persisted too', () async {
      expect(LabsGate.enabledForPull({'dev_access': false}), isFalse);
      await flush();
      expect(await verdictStore.readForAccount(_acctA), isFalse);
    });

    test('the profile-nested dev_access shape persists identically',
        () async {
      expect(
        LabsGate.enabledForPull({
          'profile': {'dev_access': true},
        }),
        isTrue,
      );
      await flush();
      expect(await verdictStore.readForAccount(_acctA), isTrue);
    });

    test('a null pull body (no server answer) writes nothing', () async {
      expect(LabsGate.enabledForPull(null), isFalse);
      await flush();
      expect(verdictStore.map, isEmpty);
    });

    test('enabledForDevAccess (build-time evaluation) writes nothing',
        () async {
      expect(LabsGate.enabledForDevAccess(true), isTrue);
      await flush();
      expect(verdictStore.map, isEmpty);
    });

    test('with no account identity available, nothing is persisted',
        () async {
      currentIdentity = null;
      expect(LabsGate.enabledForPull({'dev_access': true}), isTrue);
      await flush();
      expect(verdictStore.map, isEmpty);
      expect(await LabsGate.cachedVerdict(), isNull);
    });
  });

  group('resolve() — the revalidation the paint surfaces run', () {
    test('ON body resolves on and persists', () async {
      final backend = _PullBackend()..body = {'dev_access': true};
      expect(await LabsGate.resolve(backend: backend),
          LabsGateResolution.on);
      await flush();
      expect(await verdictStore.readForAccount(_acctA), isTrue);
    });

    test('OFF body resolves off and persists', () async {
      final backend = _PullBackend()..body = {'dev_access': false};
      expect(await LabsGate.resolve(backend: backend),
          LabsGateResolution.off);
      await flush();
      expect(await verdictStore.readForAccount(_acctA), isFalse);
    });

    test('a null body resolves unknown and writes nothing', () async {
      final backend = _PullBackend()..body = null;
      expect(await LabsGate.resolve(backend: backend),
          LabsGateResolution.unknown);
      await flush();
      expect(verdictStore.map, isEmpty);
    });

    test('a throwing pull resolves unknown and — critically — a '
        'persisted ON verdict survives it', () async {
      await verdictStore.record(account: _acctA, on: true);
      final backend = _PullBackend()..throwOnPull = true;
      expect(await LabsGate.resolve(backend: backend),
          LabsGateResolution.unknown);
      await flush();
      expect(await verdictStore.readForAccount(_acctA), isTrue);
    });

    test('the persisted verdict never feeds the gate itself: a stale '
        'ON in the store does not change an OFF pull answer', () async {
      await verdictStore.record(account: _acctA, on: true);
      final backend = _PullBackend()..body = {'dev_access': false};
      // isEnabled (the router path) and resolve both still answer
      // from the pull, never from the display cache.
      expect(await LabsGate.isEnabled(backend: backend), isFalse);
      expect(await LabsGate.resolve(backend: backend),
          LabsGateResolution.off);
    });
  });

  group('cachedVerdict() — the paint seed', () {
    test('returns the persisted verdict for the signed-in account',
        () async {
      await verdictStore.record(account: _acctA, on: true);
      expect(await LabsGate.cachedVerdict(), isTrue);
      await verdictStore.record(account: _acctA, on: false);
      expect(await LabsGate.cachedVerdict(), isFalse);
    });

    test('account mismatch: the record is ignored, never inherited',
        () async {
      await verdictStore.record(account: _acctA, on: true);
      currentIdentity = _acctB;
      expect(await LabsGate.cachedVerdict(), isNull);
    });
  });

  group('session destruction clears the record', () {
    const channel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

    test('SessionStore.clear() deletes the verdict key', () async {
      final backing = <String, String>{
        'auth_token': 'tok',
        'refresh_token': 'ref',
        'user_email': 'a@example.com',
        'user_id': 'account-a',
        LabsGateVerdictStore.storageKey: jsonEncode(
            {'account': _acctA, 'on': true, 'decidedAtMs': 1}),
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final args = (call.arguments as Map?) ?? const {};
        return switch (call.method) {
          'read' => backing[args['key']],
          'write' => backing[args['key'] as String] =
              args['value'] as String,
          'delete' => backing.remove(args['key']),
          'containsKey' => backing.containsKey(args['key']),
          'readAll' => Map<String, String>.of(backing),
          'deleteAll' => backing.clear(),
          _ => null,
        };
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      // The session teardown runs under the Patterns cache locks
      // (Dec 14); point them at a temp dir instead of path_provider.
      final lockDir = await Directory.systemTemp.createTemp('labs-verdict-');
      PatternsCacheSession.debugLockFile = File('${lockDir.path}/cache.lock');
      PatternsCacheSession.debugCommitLockFile =
          File('${lockDir.path}/commit.lock');
      addTearDown(() async {
        PatternsCacheSession.debugLockFile = null;
        PatternsCacheSession.debugCommitLockFile = null;
        await lockDir.delete(recursive: true);
      });

      expect(await SessionStore().clear(), isTrue);
      expect(backing, isNot(contains(LabsGateVerdictStore.storageKey)));
      expect(backing, isNot(contains('auth_token')));
    });

    test('LabsGate.clearCachedVerdict removes the record', () async {
      await verdictStore.record(account: _acctA, on: true);
      await LabsGate.clearCachedVerdict();
      expect(await verdictStore.readForAccount(_acctA), isNull);
    });
  });

  group('Tools tile — instant paint from the persisted verdict', () {
    Future<void> pumpTools(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(home: ToolsScreen(orderStore: _memoryOrderStore())),
      );
      // A few frames only: the seed read lands, the enter
      // animation runs — the revalidation is scripted to hang, so
      // anything visible now came from the persisted verdict.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> scrollToolsToEnd(WidgetTester tester) async {
      final grid = find.byKey(const ValueKey('tools_scroll'));
      for (var i = 0; i < 6; i++) {
        await tester.drag(grid, const Offset(0, -600));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('(1) persisted ON paints the tile with NO pull '
        'completed yet', (tester) async {
      await verdictStore.record(account: _acctA, on: true);
      LabsGate.debugResolveOverride =
          () => Completer<LabsGateResolution>().future;
      await pumpTools(tester);
      await scrollToolsToEnd(tester);
      expect(find.text('Labs'), findsOneWidget);
    });

    testWidgets('(2) persisted OFF keeps the tile hidden at mount',
        (tester) async {
      await verdictStore.record(account: _acctA, on: false);
      LabsGate.debugResolveOverride =
          () => Completer<LabsGateResolution>().future;
      await pumpTools(tester);
      await scrollToolsToEnd(tester);
      expect(find.text('Labs'), findsNothing);
    });

    testWidgets('(3) a verdict recorded under another account is '
        'not inherited', (tester) async {
      await verdictStore.record(account: _acctB, on: true);
      LabsGate.debugResolveOverride =
          () => Completer<LabsGateResolution>().future;
      await pumpTools(tester);
      await scrollToolsToEnd(tester);
      expect(find.text('Labs'), findsNothing);
    });

    testWidgets('(4) a fresh definitive OFF removes a tile painted '
        'from cache', (tester) async {
      await verdictStore.record(account: _acctA, on: true);
      final gate = Completer<LabsGateResolution>();
      LabsGate.debugResolveOverride = () => gate.future;
      await pumpTools(tester);
      await scrollToolsToEnd(tester);
      expect(find.text('Labs'), findsOneWidget);
      gate.complete(LabsGateResolution.off);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await scrollToolsToEnd(tester);
      expect(find.text('Labs'), findsNothing);
    });

    testWidgets('an unknown resolution leaves the cached paint '
        'standing', (tester) async {
      await verdictStore.record(account: _acctA, on: true);
      LabsGate.debugResolveOverride =
          () async => LabsGateResolution.unknown;
      await pumpTools(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await scrollToolsToEnd(tester);
      expect(find.text('Labs'), findsOneWidget);
    });

    testWidgets('no record + fresh ON still paints (pre-fix '
        'behavior preserved)', (tester) async {
      LabsGate.debugResolveOverride = () async => LabsGateResolution.on;
      await pumpTools(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await scrollToolsToEnd(tester);
      expect(find.text('Labs'), findsOneWidget);
    });
  });

  group('Settings Labs entry — instant paint from the same verdict',
      () {
    setUp(mockHealthConnectUnavailable);

    Future<void> pumpSettings(
      WidgetTester tester,
      _PullBackend backend,
    ) async {
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final storeMap = <String, String>{};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsScreen(
              backend: backend,
              settingsStore: SettingsStore.withStorage(
                read: (k) async => storeMap[k],
                write: (k, v) async => storeMap[k] = v,
                delete: (k) async => storeMap.remove(k),
              ),
              notificationService: FakeReminderNotificationService(),
              urlLauncher: (uri) async => true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('persisted ON shows the Labs import entry with NO '
        'pull completed yet', (tester) async {
      await verdictStore.record(account: _acctA, on: true);
      final backend = _PullBackend(sessionStore: FakeSessionStore())
        ..hang = Completer<Map<String, dynamic>?>();
      await pumpSettings(tester, backend);
      expect(
        find.byKey(const ValueKey('import_lab_results')),
        findsOneWidget,
      );
    });

    testWidgets('a fresh definitive OFF from the pull supersedes '
        'the seed', (tester) async {
      await verdictStore.record(account: _acctA, on: true);
      final backend = _PullBackend(sessionStore: FakeSessionStore())
        ..body = {'dev_access': false};
      await pumpSettings(tester, backend);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 20),
      );
      expect(
        find.byKey(const ValueKey('import_lab_results')),
        findsNothing,
      );
    });
  });
}
