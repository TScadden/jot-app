// VITALS scope revision (Dec 9, 2026) — fail-first tests for
// the two scope findings in VERA-VITALS.md:
//  (c) the store fallback in loadTodayVitals fires only when
//      the sleep read was actually ATTEMPTED — a gate-closed
//      skip (permission not granted, slot prefilled null)
//      must not serve the retained store value as if a read
//      had failed;
//  (d) the _readDouble scalar reads (respiratory rate,
//      oxygen saturation) carry the same readTimeout bound
//      as the _readInt reads — a wedged double read degrades
//      to null at the bound instead of hanging its caller.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_availability.dart';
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

  testWidgets('(c) a gate-closed sleep skip does NOT fall back '
      'to the store value', (tester) async {
    var sleepCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'readHeartRateSamples':
          return <Object>[];
        case 'readActiveCalories':
          return 210;
        case 'readSleepMinutes':
          sleepCalls++;
          return 300;
        default:
          return null;
      }
    });
    // Every permission granted EXCEPT sleep: the sleep slot is
    // never attempted (its gate is closed), so there is no
    // failed read for the fallback to answer.
    final granted = HealthConnectService.requiredPermissions
        .difference(sleepPermissions);
    final snapshot = HcAvailability(
      serviceAvailable: true,
      grantedPermissions: granted,
      bridgeErrorCode: null,
      stepsProbe: HcReadProbeOutcome.ok,
      persistedConnected: true,
    );
    final vitals = await repo().loadTodayVitals(snapshot: snapshot);
    expect(sleepCalls, 0,
        reason: 'the gate-closed read is never attempted');
    expect(vitals.sleepMinutes, isNull,
        reason: 'a skipped read must not serve the retained '
            'store value — the fallback answers failed or '
            'timed-out attempts only');
    expect(vitals.activeCalories, 210);
  });

  testWidgets('(d) a wedged respiratory-rate read resolves at '
      'the read bound', (tester) async {
    final wedged = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readRespiratoryRate') return wedged.future;
      return null;
    });
    double? result;
    var completed = false;
    unawaited(HealthConnectService()
        .readRespiratoryRate(_todayStr())
        .then((v) {
      result = v;
      completed = true;
    }));
    await tester.pump(
        HealthConnectService.readTimeout - const Duration(seconds: 1));
    expect(completed, isFalse, reason: 'still inside the read bound');
    await tester.pump(const Duration(seconds: 2));
    expect(completed, isTrue,
        reason: 'the double read must carry the service readTimeout');
    expect(result, isNull,
        reason: 'a timed-out read degrades to the same null as '
            'a failed read');
  });
}
