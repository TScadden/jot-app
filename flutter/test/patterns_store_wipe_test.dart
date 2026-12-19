import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart';
import 'package:tabs_lab/src/data/correlation_insight_store.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/pattern_surface.dart';
import 'package:tabs_lab/src/data/pattern_surface_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';

const _owner = 'a@example.com';
const _surfaceKey = 'pattern_surface_v1';
const _insightsKey = 'correlation_insights_v1';

const _snapshot = PatternSurfaceSnapshot(
  windowStart: '2026-09-15',
  throughDate: '2026-12-13',
  computedAtMs: 1797177600000,
  rows: {},
  hardDays: HardDaysCard(meetsFloor: false, hardDays: 2, otherDays: 8),
);

const _record = InsightRecord(
  familyId: 'F1',
  splitId: 'F1a',
  windowKey: 'last90d',
  state: InsightState.progress,
  groups: [InsightGroup(label: 'days with short sleep', n: 2)],
  computedAtMs: 1797177600000,
  throughDate: '2026-12-13',
  inputFingerprint: 'test-fingerprint',
);

class _Backend extends TabsBackend {
  _Backend({required this.confirmLogs});

  final bool confirmLogs;
  int logPosts = 0;

  @override
  Future<String?> readEmail() async => _owner;

  @override
  Future<bool> postLogEntries(List<QuickLogEntry> entries) async {
    logPosts++;
    return confirmLogs;
  }

  @override
  Future<bool> logoutAccount() async => true;

  @override
  Future<bool> deleteAccount() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final surface = PatternSurfaceStore.instance;
  final insights = CorrelationInsightStore.instance;
  final logOutbox = LogEntryOutbox.instance;
  final onboardingOutbox = OnboardingSyncOutbox.instance;
  late Map<String, String> disk;
  late SessionStore session;

  setUp(() async {
    // Sibling caches in the real wipe funnel also use secure storage.
    FlutterSecureStorage.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp('patterns-wipe-');
    PatternsCacheSession.debugLockFile = File('${directory.path}/cache.lock');
    PatternsCacheSession.debugCommitLockFile = File('${directory.path}/commit.lock');
    addTearDown(() async {
      PatternsCacheSession.debugLockFile = null;
      PatternsCacheSession.debugCommitLockFile = null;
      await directory.delete(recursive: true);
    });
    session = SessionStore();
    await session.saveSession(token: 'token', refreshToken: 'refresh', email: _owner);
    disk = <String, String>{};
    Future<String?> read(String key) async => disk[key];
    Future<void> write(String key, String value) async => disk[key] = value;
    Future<void> delete(String key) async => disk.remove(key);

    surface.debugSetStore(read: read, write: write, delete: delete);
    insights.debugSetStore(read: read, write: write, delete: delete);
    logOutbox.debugSetStore(read: read, write: write, delete: delete);
    onboardingOutbox.debugSetStore(read: read, write: write, delete: delete);
    surface.debugReset();
    insights.debugReset();
    logOutbox.debugReset();
    onboardingOutbox.debugReset();

    await PatternsCacheSession.claim(_owner);
    expect(await surface.read(), isNull);
    expect(await insights.readAll(), isEmpty);
    await surface.write(_snapshot);
    await insights.writeRecords([_record]);

    expect(jsonDecode(disk[_surfaceKey]!)['ownerEmail'], _owner);
    expect(jsonDecode(disk[_insightsKey]!)['ownerEmail'], _owner);
    expect(await surface.read(), same(_snapshot));
    expect((await insights.readAll())[_record.storeKey], same(_record));
  });

  AccountActions actionsFor(_Backend backend) {
    final settings = <String, String>{};
    return AccountActions(
      backend: backend,
      sessionStore: session,
      settingsStore: SettingsStore.withStorage(
        read: (key) async => settings[key],
        write: (key, value) async => settings[key] = value,
        delete: (key) async => settings.remove(key),
      ),
    );
  }

  Future<void> expectPatternsWiped() async {
    expect({
      _surfaceKey: disk.containsKey(_surfaceKey),
      _insightsKey: disk.containsKey(_insightsKey),
    }, {_surfaceKey: false, _insightsKey: false});
    expect(await surface.read(), isNull);
    // CorrelationInsightStore exposes readAll(), whose empty result is {}.
    expect(await insights.readAll(), isEmpty);
  }

  for (final confirmLogs in [true, false]) {
    final mode = confirmLogs ? 'normal' : 'retain-unconfirmed';
    test('logout in $mode mode wipes both owned Patterns stores', () async {
      final backend = _Backend(confirmLogs: confirmLogs);
      expect(await logOutbox.stage(
        const QuickLogEntry(
          id: '42',
          categoryId: '3',
          body: 'pending entry',
          chips: '[]',
          manualText: '',
          timestamp: 1797177600000,
        ),
        serverKnown: false,
        ownerEmail: _owner,
      ), isTrue);

      expect(await actionsFor(backend).logout(), isTrue);
      expect(backend.logPosts, 1);
      expect(disk.containsKey(LogEntryOutbox.storageKey), !confirmLogs);
      await expectPatternsWiped();
    });
  }

  test('successful account deletion wipes both owned Patterns stores', () async {
    expect(await actionsFor(_Backend(confirmLogs: true)).deleteAccount(), isTrue);
    await expectPatternsWiped();
  });
}
