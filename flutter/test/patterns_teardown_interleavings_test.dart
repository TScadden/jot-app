import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
// The storage package's test double is installed through its platform API.
// ignore: depend_on_referenced_packages
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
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
const _marker = 'patterns_cache_session_v1';
const _surface = PatternSurfaceStore.storageKey;
const _insights = CorrelationInsightStore.storageKey;
const _targets = SettingsStore.intakeTargetsKey;
const _access = 'auth_token';
const _refresh = 'refresh_token';
const _accountKeys = [
  _access,
  _refresh,
  'user_email',
  'email_verified',
  'user_id',
  _surface,
  _insights,
  _targets,
];
const _a = 'departing@example.com';
const _b = 'arriving@example.com';
const _wait = Duration(seconds: 6);

class _Gate {
  final entered = Completer<void>();
  final release = Completer<void>();

  Future<void> pause() async {
    entered.complete();
    await release.future;
  }
}

class _TempPathProvider extends PathProviderPlatform {
  _TempPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Disk extends TestFlutterSecureStoragePlatform {
  _Disk() : super({});

  Future<void> Function(String key)? afterRead;
  Future<void> Function(String key, String value)? beforeWrite;
  Future<void> Function(String key)? beforeDelete;
  void Function(String key)? afterDelete;

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    final value = data[key];
    await afterRead?.call(key);
    return value;
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    await beforeWrite?.call(key, value);
    data[key] = value;
  }

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    await beforeDelete?.call(key);
    data.remove(key);
    afterDelete?.call(key);
  }

  Map<String, String?> accountSnapshot() => {
    for (final key in [_marker, ..._accountKeys]) key: data[key],
  };
}

class _Backend extends TabsBackend {
  _Backend({this.acknowledgement});

  final _Gate? acknowledgement;

  @override
  Future<bool> logoutAccount() async => true;

  @override
  Future<bool> deleteAccount() async {
    await acknowledgement?.pause();
    return true;
  }

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => {
    'entries': [],
    'categories': [],
  };
}

Future<void> _signIn(String owner) => SessionStore().saveAuthenticatedSession(
  token: 'access-$owner',
  refreshToken: 'refresh-$owner',
  email: owner,
  emailVerified: owner == _b,
  userId: 'id-$owner',
);

Future<void> _refreshPatterns({
  PatternSurfaceStore? surface,
  void Function()? beforeSurfaceCommit,
}) async {
  await CorrelationRefresher(
    backend: _Backend(),
    historyStore: HealthHistoryStore.testInstance(),
    insightStore: CorrelationInsightStore.forRefresh(),
    surfaceStore: surface ?? PatternSurfaceStore.forRefresh(),
    fenceSession: true,
    habitsLoader: () async {
      beforeSurfaceCommit?.call();
      return [];
    },
    now: () => DateTime(2026, 12, 16, 12),
  ).refreshIfStale();
}

Future<void> _seed(String owner) async {
  await _refreshPatterns();
  await _storage.write(
    key: _insights,
    value: '{"version":1,"ownerEmail":"$owner","records":[]}',
  );
  await IntakeSettings(SettingsStore()).appendTarget(fluidTargetMl: 1800);
}

Future<Object> _outcome(Future<bool> action) async {
  try {
    return await action;
  } catch (error) {
    return error;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late File lock;
  late File brokenLock;
  late _Disk disk;
  late int generation;

  AccountActions actions([_Backend? backend]) =>
      AccountActions(backend: backend ?? _Backend(), clearCaches: () async {});

  Future<void> expectErased() async {
    final marker = jsonDecode(disk.data[_marker]!) as Map<String, dynamic>;
    expect(marker['owner'], isNull);
    expect(marker['generation'], greaterThanOrEqualTo(generation));
    expect(_accountKeys.map((key) => disk.data[key]), everyElement(isNull));
    PatternsCacheSession.debugLockFile = lock;
    expect(await PatternsCacheSession.capture(), isNull);
    expect(await PatternSurfaceStore.instance.read(), isNull);
    expect(await CorrelationInsightStore.instance.readAll(), isEmpty);
    expect(await IntakeSettings(SettingsStore()).loadTargets(), isEmpty);
    expect(await SessionStore().readToken(), isNull);
    expect(await SessionStore().readRefreshToken(), isNull);
  }

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp(
      'patterns-interleavings-',
    );
    lock = File('${directory.path}/cache.lock');
    brokenLock = File('${directory.path}/missing/cache.lock');
    PatternsCacheSession.debugLockFile = lock;
    final pathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TempPathProvider(directory.path);
    final platform = FlutterSecureStoragePlatform.instance;
    disk = _Disk();
    FlutterSecureStoragePlatform.instance = disk;
    TabsBackend.debugResetSharedCaches();
    addTearDown(() async {
      PatternsCacheSession.debugLockFile = null;
      PathProviderPlatform.instance = pathProvider;
      FlutterSecureStoragePlatform.instance = platform;
      await directory.delete(recursive: true);
    });
    await _signIn(_a);
    generation = (await PatternsCacheSession.capture())!.generation;
    await _seed(_a);
    expect(_accountKeys.where((key) => !disk.data.containsKey(key)), isEmpty);
    expect(await PatternSurfaceStore.instance.read(), isNotNull);
  });

  test(
    'lock-open fallback fences a Patterns commit already inside the lock',
    () async {
      final gate = _Gate();
      final worker = PatternSurfaceStore.forRefresh();
      var surfaceWrites = 0;
      worker.debugSetStore(
        read: (key) => _storage.read(key: key),
        write: (key, value) async {
          surfaceWrites++;
          await _storage.write(key: key, value: value);
        },
      );
      final pending = _refreshPatterns(
        surface: worker,
        beforeSurfaceCommit: () {
          disk.afterRead = (key) async {
            if (key != _marker) return;
            disk.afterRead = null;
            await gate.pause();
          };
        },
      );
      try {
        await gate.entered.future.timeout(_wait);
        PatternsCacheSession.debugLockFile = brokenLock;
        expect(await actions().logout().timeout(_wait), isTrue);
        expect(disk.data[_surface], isNull);
      } finally {
        PatternsCacheSession.debugLockFile = lock;
        gate.release.complete();
        await pending.timeout(_wait);
      }
      expect(await PatternSurfaceStore.instance.read(), isNull);
      expect((surfaceWrites, disk.data[_surface]), (0, null));
      await expectErased();
    },
  );

  test(
    'lock-open fallback fences an intake append already inside the lock',
    () async {
      final gate = _Gate();
      var reads = 0;
      final settings = IntakeSettings(
        SettingsStore.withStorage(
          read: (key) async {
            final value = await _storage.read(key: key);
            if (key == _targets && ++reads == 2) await gate.pause();
            return value;
          },
          write: (key, value) => _storage.write(key: key, value: value),
          delete: (key) => _storage.delete(key: key),
        ),
      );
      final pending = settings.appendTarget(fluidTargetMl: 2300);
      try {
        await gate.entered.future.timeout(_wait);
        PatternsCacheSession.debugLockFile = brokenLock;
        expect(await actions().logout().timeout(_wait), isTrue);
        expect(disk.data[_targets], isNull);
      } finally {
        PatternsCacheSession.debugLockFile = lock;
        gate.release.complete();
      }
      final versions = await pending.timeout(_wait);
      expect(await IntakeSettings(SettingsStore()).loadTargets(), isEmpty);
      expect((versions.length, disk.data[_targets]), (0, null));
      await expectErased();
    },
  );

  test(
    'lock-open fallback fences a rotation after its presented-token read',
    () async {
      final gate = _Gate();
      var refreshReads = 0;
      disk.afterRead = (key) async {
        if (key != _refresh || ++refreshReads != 2) return;
        disk.afterRead = null;
        await gate.pause();
      };
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            return http.Response(
              '{"token":"rotated-access","refreshToken":"rotated-refresh"}',
              200,
            );
          }
          return http.Response('', 401);
        }),
      );
      final pending = backend.fetchSyncPull();
      try {
        await gate.entered.future.timeout(_wait);
        PatternsCacheSession.debugLockFile = brokenLock;
        expect(await actions().logout().timeout(_wait), isTrue);
        expect(disk.data[_refresh], isNull);
      } finally {
        PatternsCacheSession.debugLockFile = lock;
        gate.release.complete();
        await pending.timeout(_wait);
      }
      expect(
        (
          await SessionStore().readToken(),
          await SessionStore().readRefreshToken(),
        ),
        (null, null),
      );
      await expectErased();
    },
  );

  test('fallback cannot finish ahead of a cache write already submitted to storage', () async {
    final gate = _Gate();
    final erased = Completer<void>();
    disk.beforeWrite = (key, _) async {
      if (key == _surface) await gate.pause();
    };
    disk.afterDelete = (_) {
      if (!erased.isCompleted && !_accountKeys.any(disk.data.containsKey)) {
        erased.complete();
      }
    };
    final pending = _refreshPatterns();
    late bool outcome;
    try {
      await gate.entered.future.timeout(_wait);
      PatternsCacheSession.debugLockFile = brokenLock;
      outcome = await actions().deleteAccount().timeout(_wait);
    } finally {
      PatternsCacheSession.debugLockFile = lock;
      gate.release.complete();
      await pending.timeout(_wait);
    }
    expect(outcome, isFalse);
    await erased.future.timeout(_wait);
    await expectErased();
  });

  for (final deletion in [false, true]) {
    test(
      '${deletion ? 'deletion' : 'logout'} deadline before the tombstone is durable',
      () async {
        final gate = _Gate();
        disk.beforeWrite = (key, _) async {
          if (key == _marker) await gate.pause();
        };
        final before = disk.accountSnapshot();
        final account = actions();
        final pending = _outcome(
          deletion ? account.deleteAccount() : account.logout(),
        );
        late Object outcome;
        late Map<String, String?> atDeadline;
        try {
          await gate.entered.future.timeout(_wait);
          outcome = await pending.timeout(_wait);
          atDeadline = disk.accountSnapshot();
        } finally {
          disk.beforeWrite = null;
          gate.release.complete();
        }
        // The healthy primary lock is held until the background session leg finishes.
        await PatternsCacheSession.capture().timeout(_wait);
        await expectErased();
        expect(
          outcome,
          isNot(equals(true)),
          reason:
              'old marker, credentials and both Patterns caches were still '
              'present at the deadline: ${atDeadline.entries.where((entry) => entry.value != null).map((entry) => entry.key).join(', ')}',
        );
        expect(atDeadline, before);
      },
    );
  }

  test('deferred A teardown leaves B credentials, marker and keys byte-for-byte intact', () async {
    final gate = _Gate();
    final pending = actions(_Backend(acknowledgement: gate)).deleteAccount();
    late Map<String, String?> arriving;
    try {
      await gate.entered.future.timeout(_wait);
      await _signIn(_b);
      await _seed(_b);
      arriving = disk.accountSnapshot();
      expect(arriving.values, everyElement(isNotNull));
      PatternsCacheSession.debugLockFile = brokenLock;
    } finally {
      gate.release.complete();
    }
    final outcome = await pending.timeout(_wait);
    PatternsCacheSession.debugLockFile = lock;
    expect(disk.accountSnapshot(), arriving);
    expect(outcome, isFalse);
    expect((await PatternsCacheSession.capture())?.owner, _b);
    expect(await PatternSurfaceStore.instance.read(), isNotNull);
    expect(await IntakeSettings(SettingsStore()).loadTargets(), isNotEmpty);
  });

  test('failed tombstone persistence cannot confirm teardown', () async {
    final before = disk.accountSnapshot();
    disk.beforeWrite = (key, _) async {
      if (key == _marker) throw StateError('test tombstone failure');
    };
    expect(await _outcome(actions().logout()), isNot(equals(true)));
    expect(disk.accountSnapshot(), before);
  });

  test(
    'a failed credential delete prevents success and can be retried',
    () async {
      disk.beforeDelete = (key) async {
        if (key == _access) throw StateError('test credential delete failure');
      };
      expect(await actions().deleteAccount(), isFalse);
      expect(disk.data[_access], isNotNull);
      expect(disk.data.keys.where((key) => _accountKeys.contains(key)), [
        _access,
      ]);
      expect(await PatternsCacheSession.capture(), isNull);
      disk.beforeDelete = null;
      expect(await actions().deleteAccount(), isTrue);
      await expectErased();
    },
  );
}
