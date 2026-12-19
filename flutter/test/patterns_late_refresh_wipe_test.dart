import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/correlation_insight_store.dart';
import 'package:tabs_lab/src/data/correlation_refresh.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/pattern_surface_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';

const _owner = 'departing@example.com';
const _nextOwner = 'arriving@example.com';
const _storage = FlutterSecureStorage();

class _Backend extends TabsBackend {
  _Backend(SessionStore session) : super(sessionStore: session);

  final loading = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async {
    if (!loading.isCompleted) loading.complete();
    await resume.future;
    return {'entries': [], 'categories': []};
  }

  @override
  Future<bool> logoutAccount() async => true;

  @override
  Future<bool> deleteAccount() async => true;
}

Future<void> _signIn(SessionStore session, String email) async {
  await session.saveAuthenticatedSession(
    token: 'test-token-$email',
    refreshToken: 'test-refresh-$email',
    email: email,
  );
  await PatternsCacheSession.claim(email);
}

Future<void> _expectEmpty() async {
  expect({
    PatternSurfaceStore.storageKey:
        await _storage.containsKey(key: PatternSurfaceStore.storageKey),
    CorrelationInsightStore.storageKey:
        await _storage.containsKey(key: CorrelationInsightStore.storageKey),
  }, {
    PatternSurfaceStore.storageKey: false,
    CorrelationInsightStore.storageKey: false,
  });
  expect(await PatternSurfaceStore.instance.read(), isNull);
  expect(await CorrelationInsightStore.instance.readAll(), isEmpty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final surface = PatternSurfaceStore.instance;
  final insights = CorrelationInsightStore.instance;
  late SessionStore session;
  late _Backend backend;

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('patterns-fence-');
    PatternsCacheSession.debugLockFile = File('${directory.path}/cache.lock');
    PatternsCacheSession.debugCommitLockFile = File('${directory.path}/commit.lock');
    addTearDown(() async {
      PatternsCacheSession.debugLockFile = null;
      PatternsCacheSession.debugCommitLockFile = null;
      await directory.delete(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({});
    TabsBackend.debugResetSharedCaches();
    surface.debugReset();
    insights.debugReset();
    session = SessionStore();
    backend = _Backend(session);
    await _signIn(session, _owner);

    // Seed both keys with the same real refresh path used below.
    final initialBackend = _Backend(session)..resume.complete();
    await CorrelationRefresher(
      backend: initialBackend,
      historyStore: HealthHistoryStore.testInstance(),
      insightStore: CorrelationInsightStore.forRefresh(),
      surfaceStore: PatternSurfaceStore.forRefresh(),
      fenceSession: true,
      habitsLoader: () async => [],
      now: () => DateTime(2026, 12, 12, 12),
    ).refreshIfStale();
    expect(await _storage.containsKey(key: PatternSurfaceStore.storageKey), isTrue);
    expect(await _storage.containsKey(key: CorrelationInsightStore.storageKey), isTrue);
    // Make the late insight refresh eligible to write even on empty inputs.
    await _storage.write(
      key: CorrelationInsightStore.storageKey,
      value: '{"version":1,"ownerEmail":"$_owner","records":[]}',
    );
    expect(await surface.read(), isNotNull);
    expect(await insights.readAll(), isEmpty);
  });

  Future<void> afterWipe(Future<void> Function() wipe) async {
    // Workmanager uses the same refresher with a separate pair of stores.
    final workerInsights = CorrelationInsightStore.forRefresh();
    final workerSurface = PatternSurfaceStore.forRefresh();
    final refresh = CorrelationRefresher(
      backend: backend,
      historyStore: HealthHistoryStore.testInstance(),
      insightStore: workerInsights,
      surfaceStore: workerSurface,
      fenceSession: true,
      habitsLoader: () async => [],
      now: () => DateTime(2026, 12, 13, 12),
    ).refreshIfStale();
    try {
      await backend.loading.future.timeout(const Duration(seconds: 5));
      await wipe();
      await _expectEmpty();
    } finally {
      backend.resume.complete();
      expect((await refresh).skippedReason, 'session_changed');
    }
    await _expectEmpty();
    expect(await workerSurface.read(), isNull);
    expect(await workerInsights.readAll(), isEmpty);
  }

  test('a Workmanager refresh cannot restore Patterns after logout', () async {
    await afterWipe(() async {
      expect(await AccountActions(backend: backend, sessionStore: session).logout(), isTrue);
    });
  });

  test('a Workmanager refresh cannot restore Patterns after expiry', () async {
    await afterWipe(() async {
      var refreshRejected = false;
      final expiringBackend = TabsBackend(
        sessionStore: session,
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') refreshRejected = true;
          return http.Response('', 401);
        }),
      );
      // A Workmanager isolate does not have the shell expiry callback.
      expect(TabsBackend.onSessionExpired, isNull);
      expect(await expiringBackend.fetchSyncPull(), isNull);
      expect(refreshRejected, isTrue);
      expect(await session.readToken(), isNull);
    });
  });

  test('a Workmanager refresh cannot restore Patterns after switching accounts', () async {
    await afterWipe(() async {
      await _signIn(session, _nextOwner);
    });
  });

  test('signing in again with the same email does not reopen an old epoch', () async {
    await afterWipe(() async {
      expect(await AccountActions(backend: backend, sessionStore: session).logout(), isTrue);
      await _signIn(session, _owner);
    });
  });

  test('a Workmanager refresh cannot restore Patterns after account deletion', () async {
    await afterWipe(() async {
      expect(await AccountActions(backend: backend, sessionStore: session).deleteAccount(), isTrue);
    });
  });
}
