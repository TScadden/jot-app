import 'dart:async';
import 'dart:convert';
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

const _storage = FlutterSecureStorage();
const _a = 'departing@example.com';
const _b = 'arriving@example.com';
const _aDay = '2026-12-12';
const _bDay = '2026-12-10';
const _aRotatedAccess = 'a-rotated-access';
const _aRotatedRefresh = 'a-rotated-refresh';
const _wait = Duration(seconds: 5);

Future<void> _signIn(String owner) async {
  await SessionStore().saveAuthenticatedSession(
    token: 'access-$owner',
    refreshToken: 'refresh-$owner',
    email: owner,
  );
  await PatternsCacheSession.claim(owner);
}

Future<HealthHistoryStore> _warmHistory(String owner, String day) async {
  final foreground = HealthHistoryStore.testInstance();
  // Replace disk contents as the foreground would on a switch. Any
  // previously warmed worker still holds its own copy of the rows.
  await foreground.clear();
  await foreground.warmFromDisk(currentEmail: owner);
  await foreground.mergeRefresh([
    DailyBiometrics(
      date: day,
      sleepMinutes: 420,
      restingHrBpm: 65,
      dailyScore: 70,
    ),
  ]);
  await foreground.persist();
  final worker = HealthHistoryStore.testInstance();
  await worker.warmFromDisk(currentEmail: owner);
  expect(worker.ownerEmail, owner);
  expect((await worker.readAll()).keys, [day]);
  return worker;
}

Future<CorrelationRefreshOutcome> _refresh(
  TabsBackend backend,
  HealthHistoryStore workerHistory,
) => CorrelationRefresher(
  backend: backend,
  historyStore: workerHistory,
  insightStore: CorrelationInsightStore.forRefresh(),
  surfaceStore: PatternSurfaceStore.forRefresh(),
  fenceSession: true,
  habitsLoader: backend.fetchHabitsOrNull,
  medListProvider: BackendMedicationListProvider(backend: backend),
  medEventProvider: BackendMedChangeEventProvider(backend: backend),
  now: () => DateTime(2026, 12, 13, 12),
).refreshIfStale();

Future<
  ({
    bool surfaceKey,
    bool insightsKey,
    String? surfaceDay,
    List<String> insightDays,
  })
>
_cacheState() async {
  final surface = PatternSurfaceStore.instance..forgetSession();
  final insights = CorrelationInsightStore.instance..forgetSession();
  return (
    surfaceKey: await _storage.containsKey(key: PatternSurfaceStore.storageKey),
    insightsKey: await _storage.containsKey(
      key: CorrelationInsightStore.storageKey,
    ),
    surfaceDay: (await surface.read())?.throughDate,
    insightDays: (await insights.readAll()).values
        .map((r) => r.throughDate)
        .toList(),
  );
}

const _empty = (
  surfaceKey: false,
  insightsKey: false,
  surfaceDay: null,
  insightDays: <String>[],
);

Future<void> _expectEmpty() async {
  final state = await _cacheState();
  expect(
    <Object?>[
      state.surfaceKey,
      state.insightsKey,
      state.surfaceDay,
      state.insightDays,
    ],
    <Object?>[
      _empty.surfaceKey,
      _empty.insightsKey,
      _empty.surfaceDay,
      _empty.insightDays,
    ],
    reason: 'surface key, insights key, surface through date, insight through dates',
  );
}

Future<({String? access, String? refresh, String? owner})>
_credentials() async {
  final session = SessionStore();
  return (
    access: await session.readToken(),
    refresh: await session.readRefreshToken(),
    owner: await session.readEmail(),
  );
}

http.Response _inputs(http.Request request) => switch (request.url.path) {
  '/api/sync/pull' => http.Response(
    '{"entries":[],"categories":[],"profile":{"medications":[]}}',
    200,
  ),
  '/api/sync/medication-events' => http.Response('{"events":[]}', 200),
  '/api/habits' => http.Response('{"habits":[]}', 200),
  _ => http.Response('', 404),
};

Future<void> _verifyBRefresh() async {
  final history = await _warmHistory(_b, _bDay);
  final requests = <String, String?>{};
  final backend = TabsBackend(
    client: MockClient((request) async {
      requests[request.url.path] = request.headers['Authorization'];
      return _inputs(request);
    }),
  );
  expect((await _refresh(backend, history)).ran, isTrue);
  expect(
    requests.keys,
    containsAll([
      '/api/sync/pull',
      '/api/sync/medication-events',
      '/api/habits',
    ]),
  );
  expect(requests.values, everyElement('Bearer access-$_b'));
  final state = await _cacheState();
  expect(state.surfaceKey, isTrue);
  expect(state.insightsKey, isTrue);
  expect(state.surfaceDay, _bDay);
  expect(state.insightDays, contains(_bDay));
  expect(state.insightDays, isNot(contains(_aDay)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('patterns-inputs-');
    PatternsCacheSession.debugLockFile = File('${directory.path}/cache.lock');
    PatternsCacheSession.debugCommitLockFile = File('${directory.path}/commit.lock');
    addTearDown(() async {
      PatternsCacheSession.debugLockFile = null;
      PatternsCacheSession.debugCommitLockFile = null;
      await directory.delete(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({});
    TabsBackend.debugResetSharedCaches();
    await _signIn(_a);
  });

  test(
    'a worker warmed as A cannot publish its history in B’s epoch',
    () async {
      final workerHistory = await _warmHistory(_a, _aDay);
      await SessionStore().clear();
      await _signIn(_b);
      expect((await PatternsCacheSession.capture())?.owner, _b);
      await _expectEmpty();

      final backend = TabsBackend(
        client: MockClient((request) async {
          expect(request.headers['Authorization'], 'Bearer access-$_b');
          return _inputs(request);
        }),
      );
      await _refresh(backend, workerHistory);
      await _expectEmpty();
      await _verifyBRefresh();
    },
  );

  test(
    'a successful A rotation arriving after B’s claim is discarded',
    () async {
      final workerHistory = await _warmHistory(_a, _aDay);
      final receivedRotation = Completer<String>();
      final releaseRotation = Completer<void>();
      final sentAccess = <String?>[];
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            receivedRotation.complete(body['refreshToken'] as String);
            await releaseRotation.future;
            return http.Response(
              jsonEncode({
                'token': _aRotatedAccess,
                'refreshToken': _aRotatedRefresh,
              }),
              200,
            );
          }
          final bearer = request.headers['Authorization'];
          sentAccess.add(bearer);
          return bearer == 'Bearer access-$_a'
              ? http.Response('', 401)
              : _inputs(request);
        }),
      );

      final work = _refresh(backend, workerHistory);
      try {
        expect(await receivedRotation.future.timeout(_wait), 'refresh-$_a');
        await _signIn(_b);
        expect((await PatternsCacheSession.capture())?.owner, _b);
        await _expectEmpty();
      } finally {
        releaseRotation.complete();
        await work.timeout(_wait);
      }

      await _expectEmpty();
      expect(
        {'credentials': await _credentials(), 'bearers': sentAccess.toSet()},
        {
          'credentials': (
            access: 'access-$_b',
            refresh: 'refresh-$_b',
            owner: _b,
          ),
          'bearers': {'Bearer access-$_a'},
        },
      );
      await _verifyBRefresh();
    },
  );
}
