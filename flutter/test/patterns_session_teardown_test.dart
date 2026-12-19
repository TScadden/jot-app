import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart';
import 'package:tabs_lab/src/data/correlation_insight_store.dart';
import 'package:tabs_lab/src/data/correlation_refresh.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/pattern_surface_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/intake_logging.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';

const _storage = FlutterSecureStorage();
const _a = 'departing@example.com';
const _b = 'arriving@example.com';
const _targetsKey = SettingsStore.intakeTargetsKey;
const _wait = Duration(seconds: 5);

class _AccountBackend extends TabsBackend {
  @override
  Future<bool> logoutAccount() async => true;

  @override
  Future<bool> deleteAccount() async => true;
}

Future<void> _signIn(String owner) async {
  await SessionStore().saveAuthenticatedSession(
    token: 'access-$owner',
    refreshToken: 'refresh-$owner',
    email: owner,
  );
  await PatternsCacheSession.claim(owner);
}

String _day(int day) => '2026-12-${day.toString().padLeft(2, '0')}';

Future<HealthHistoryStore> _history(String owner) async {
  final foreground = HealthHistoryStore.testInstance();
  await foreground.clear();
  await foreground.warmFromDisk(currentEmail: owner);
  await foreground.mergeRefresh([
    for (var i = 0; i < 14; i++)
      DailyBiometrics(date: _day(i + 2), sleepMinutes: 420, restingHrBpm: 65),
  ]);
  for (var i = 0; i < 14; i++) {
    // Two legs (sleep + resting HR): the Dec 13 two-leg rule only counts
    // a score backed by at least two components.
    await foreground.persistScore(
      _day(i + 2),
      dailyScore: i.isEven ? 80 : 40,
      scoreSleep: 80,
      scoreRestingHr: 80,
    );
  }
  await foreground.persist();
  final worker = HealthHistoryStore.testInstance();
  await worker.warmFromDisk(currentEmail: owner);
  expect(worker.ownerEmail, owner);
  expect(await worker.readAll(), hasLength(14));
  return worker;
}

Future<CorrelationRefreshOutcome> _refresh(String owner) async {
  final backend = TabsBackend(
    client: MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer access-$owner');
      return switch (request.url.path) {
        '/api/sync/pull' => http.Response(
          jsonEncode({
            'entries': [
              for (var i = 0; i < 14; i++)
                {
                  'id': 100 + i,
                  'categoryId': 7,
                  'body': 'Water',
                  'chips': '["Intake","Water"]',
                  'manualText': jsonEncode({
                    'v': 1,
                    'kind': 'Water',
                    'fluidMl': i.isEven ? 2400 : 400,
                  }),
                  'timestamp': DateTime(
                    2026,
                    12,
                    i + 1,
                    12,
                  ).millisecondsSinceEpoch,
                },
            ],
            'categories': [],
            'profile': {'medications': []},
          }),
          200,
        ),
        '/api/sync/medication-events' => http.Response(
          '{"success":true,"events":[]}',
          200,
        ),
        '/api/habits' => http.Response('{"habits":[]}', 200),
        _ => throw StateError('Unexpected request: ${request.url.path}'),
      };
    }),
  );
  return CorrelationRefresher(
    backend: backend,
    historyStore: await _history(owner),
    insightStore: CorrelationInsightStore.forRefresh(),
    surfaceStore: PatternSurfaceStore.forRefresh(),
    fenceSession: true,
    targetProvider: SettingsIntakeTargetHistoryProvider(),
    habitsLoader: backend.fetchHabitsOrNull,
    medListProvider: BackendMedicationListProvider(backend: backend),
    medEventProvider: BackendMedChangeEventProvider(backend: backend),
    now: () => DateTime(2026, 12, 16, 12),
  ).refreshIfStale();
}

Future<({bool surface, bool insights})> _keys() async => (
  surface: await _storage.containsKey(key: PatternSurfaceStore.storageKey),
  insights: await _storage.containsKey(key: CorrelationInsightStore.storageKey),
);

Future<Map<String, Object?>> _reads() async {
  final surface = PatternSurfaceStore.instance..forgetSession();
  final insights = CorrelationInsightStore.instance..forgetSession();
  final records = await insights.readAll();
  return {
    'surface': (await surface.read())?.throughDate,
    'insights': records.keys.toList(),
    'fluidGroups': records['F2/fluid-score']?.groups.map((g) => g.n).toList(),
  };
}

const _emptyKeys = (surface: false, insights: false);
const _emptyReads = {
  'surface': null,
  'insights': <String>[],
  'fluidGroups': null,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late File lock;
  final settings = IntakeSettings(SettingsStore());

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('patterns-session-');
    lock = File('${directory.path}/cache.lock');
    PatternsCacheSession.debugLockFile = lock;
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
    'A target save across sign-in cannot supply B’s F2 target history',
    () async {
      await settings.appendTarget(
        fluidTargetMl: 100,
        now: DateTime(2026, 12, 1, 12),
      );
      final original = await _storage.read(key: _targetsKey);
      expect(original, isNotNull);
      expect((await _refresh(_a)).ran, isTrue);
      expect(await _keys(), (surface: true, insights: true));
      final read = Completer<String?>();
      final resume = Completer<void>();
      final pausedSettings = IntakeSettings(
        SettingsStore.withStorage(
          read: (key) async {
            final snapshot = await _storage.read(key: key);
            if (key == _targetsKey && !read.isCompleted) {
              read.complete(snapshot);
              await resume.future;
            }
            return snapshot;
          },
          write: (key, value) => _storage.write(key: key, value: value),
          delete: (key) => _storage.delete(key: key),
        ),
      );
      final pending = pausedSettings.appendTarget(
        fluidTargetMl: 300,
        now: DateTime(2026, 12, 2, 12),
      );
      try {
        expect(await read.future.timeout(_wait), original);
        await _signIn(_b);
        expect((await PatternsCacheSession.capture())?.owner, _b);
        expect(await _storage.read(key: _targetsKey), isNull);
        expect(await _keys(), _emptyKeys);
        expect(await _reads(), _emptyReads);
      } finally {
        resume.complete();
        await pending.timeout(_wait);
      }

      final lateTargets = await _storage.read(key: _targetsKey);
      expect(await _keys(), _emptyKeys);
      expect(await _reads(), _emptyReads);

      // Also exercise the read boundary against a foreign persisted snapshot
      // if the stale writer was fenced. The original snapshot came from A’s
      // real save, using the format this checkout actually writes.
      if (lateTargets == null) {
        await _storage.write(key: _targetsKey, value: original);
      }
      await _refresh(_b);
      expect(
        {
          'lateTargets': lateTargets,
          'keys': await _keys(),
          'reads': await _reads(),
        },
        {'lateTargets': null, 'keys': _emptyKeys, 'reads': _emptyReads},
      );

      final bTargets = await settings.appendTarget(
        fluidTargetMl: 2000,
        now: DateTime(2026, 12, 1, 12),
      );
      expect(bTargets.map((v) => v.fluidTargetMl), [2000]);
      expect(await _keys(), _emptyKeys);
      expect(await _reads(), _emptyReads);
      expect((await _refresh(_b)).ran, isTrue);
      expect(await _keys(), (surface: true, insights: true));
      final surface = PatternSurfaceStore.instance..forgetSession();
      final insights = CorrelationInsightStore.instance..forgetSession();
      expect((await surface.read())?.throughDate, _day(15));
      final f2 = (await insights.readAll())['F2/fluid-score']!;
      expect(f2.state, InsightState.numbers);
      expect(f2.groups.map((g) => (g.n, g.mean)), [(7, 80.0), (7, 40.0)]);
    },
  );

  test('an unstamped populated target history cannot feed a refresh', () async {
    await _storage.write(
      key: _targetsKey,
      value: jsonEncode([
        IntakeTargetVersion(
          fluidTargetMl: 100,
          effectiveFromDayMs: DateTime(2026, 12, 1).millisecondsSinceEpoch,
        ).toJson(),
      ]),
    );
    await _refresh(_a);
    expect(
      {'keys': await _keys(), 'reads': await _reads()},
      {'keys': _emptyKeys, 'reads': _emptyReads},
    );
  });

  for (final deleteAccount in [false, true]) {
    final action = deleteAccount ? 'account deletion' : 'logout';
    test(
      '$action invalidates credentials and Patterns if lock setup fails',
      () async {
        expect((await _refresh(_a)).ran, isTrue);
        expect(await _keys(), (surface: true, insights: true));
        final epoch = await PatternsCacheSession.capture();
        final session = SessionStore();
        expect(await session.readToken(), 'access-$_a');
        expect(await session.readRefreshToken(), 'refresh-$_a');
        expect(await session.readEmail(), _a);

        // A file cannot be opened under a nonexistent parent directory.
        PatternsCacheSession.debugLockFile = File(
          '${directory.path}/missing/cache.lock',
        );
        try {
          final actions = AccountActions(backend: _AccountBackend());
          expect(
            await (deleteAccount ? actions.deleteAccount() : actions.logout()),
            isTrue,
          );
        } finally {
          PatternsCacheSession.debugLockFile = lock;
        }
        expect(
          (
            access: await session.readToken(),
            refresh: await session.readRefreshToken(),
            owner: await session.readEmail(),
            keys: await _keys(),
          ),
          (access: null, refresh: null, owner: null, keys: _emptyKeys),
        );
        expect(
          await session.withCredentials((generation) async => generation),
          isNull,
        );
        expect(
          await PatternsCacheSession.runIfCurrent(epoch!, () async {}),
          isFalse,
        );
        expect(await _reads(), _emptyReads);
      },
    );
  }
}
