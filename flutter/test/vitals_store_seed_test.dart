// PACKAGE VITALS (Dec 9, 2026) — fail-first tests:
//  (a) loadTodayVitals falls back to the HealthHistoryStore's
//      today row for sleep when the live sleep read fails, so the
//      Home sleep pill never blanks a store-known value.
//  (b) a never-answering scalar read (sleep) degrades within the
//      service readTimeout instead of hanging loadTodayVitals.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

class _FakeBackend extends TabsBackend {
  @override
  Future<String?> readToken() async => null;
  @override
  Future<List<int>> fetchLogEntries() async => const [];
}

class _Mem {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async {
    map[k] = v;
  }

  Future<void> delete(String k) async {
    map.remove(k);
  }
}

String _todayStr() {
  final n = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${n.year}-${two(n.month)}-${two(n.day)}';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel =
      MethodChannel('com.notel.notel.playground.flutter/health_connect');

  late _Mem mem;
  late HealthHistoryStore store;

  setUp(() async {
    mem = _Mem();
    store = HealthHistoryStore.instance;
    store.debugReset();
    store.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
    await store.warmFromDisk();
    // The store knows last night: 446 minutes for today.
    await store.mergeRefresh([
      DailyBiometrics(date: _todayStr(), sleepMinutes: 446),
    ]);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  HealthRepository repo() => HealthRepository(
        hc: HealthConnectService(),
        backend: _FakeBackend(),
        historyQueries: null,
      );

  HcAvailability snapshot() => HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: HcReadProbeOutcome.ok,
        persistedConnected: true,
      );

  testWidgets('(a) failed live sleep read keeps the store sleep value',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'readHeartRateSamples':
          return <Object>[];
        case 'readActiveCalories':
          return 210;
        case 'readSleepMinutes':
          throw PlatformException(code: 'HC_READ_FAILED');
        default:
          return null;
      }
    });
    final vitals = await repo().loadTodayVitals(snapshot: snapshot());
    expect(vitals.sleepMinutes, 446,
        reason: 'the store row fills the failed live read');
    expect(vitals.activeCalories, 210);
  });

  testWidgets('(b) a wedged sleep read resolves at the read bound',
      (tester) async {
    final wedged = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'readHeartRateSamples':
          return <Object>[];
        case 'readActiveCalories':
          return 210;
        case 'readSleepMinutes':
          return wedged.future;
        default:
          return null;
      }
    });
    TodayVitals? vitals;
    unawaited(repo()
        .loadTodayVitals(snapshot: snapshot())
        .then((v) => vitals = v));
    await tester.pump(HealthConnectService.readTimeout -
        const Duration(seconds: 1));
    expect(vitals, isNull, reason: 'still inside the read bound');
    await tester.pump(const Duration(seconds: 2));
    expect(vitals, isNotNull,
        reason: 'the scalar read must carry the service readTimeout');
    expect(vitals!.sleepMinutes, 446,
        reason: 'the timed-out read degrades to the store value');
    expect(vitals!.activeCalories, 210);
  });
}
