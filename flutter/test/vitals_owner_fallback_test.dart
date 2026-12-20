// VERA-OWNERATOMIC V2 (Dec 10, 2026) — fail-first: the
// repository's store sleep fallback is owner-qualified the way
// the Home seed is. A failed live sleep read may fill the pill
// from the history store only when the store is unowned (the
// standing H1-04 contract) or owned by the session account the
// caller holds. A resolved-null session (no identity) never
// receives an account-bound row (Vera VP-V5 = 420 on 84e522cb
// and on the combined tree).
//  (e) resolved-null session, standing unbound adoption of A's
//      blob, failed live sleep → no sleep (VP-V5 equivalent).
//  (f) resolved-null session, store bound to A in-process,
//      failed live sleep → no sleep.
//  (g) control: an UNOWNED store with today's row still fills
//      a failed live read for a resolved-null session.
//  (h) known session B, store bound to A, failed live sleep →
//      no sleep (foreign owner; VP-V4's sink, standalone).
//  (i) same-owner session (case/space-normalized) still gets
//      the fallback on a failed read (VP-V3 with identity).
//  (j) same-owner session, wedged sleep read → the fallback at
//      the read bound (VP-V2 with identity).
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

class _Disk {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async {
    map[k] = v;
  }

  Future<void> delete(String k) async {
    map.remove(k);
  }
}

String _today() {
  final n = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${n.year}-${two(n.month)}-${two(n.day)}';
}

const _a = 'a@example.test';
const _b = 'b@example.test';
const _channel =
    MethodChannel('com.notel.notel.playground.flutter/health_connect');

HcAvailability _snap() => HcAvailability(
      serviceAvailable: true,
      grantedPermissions: HealthConnectService.requiredPermissions,
      bridgeErrorCode: null,
      stepsProbe: HcReadProbeOutcome.ok,
      persistedConnected: true,
    );

HealthRepository _repo() => HealthRepository(
    hc: HealthConnectService(), backend: _FakeBackend(), historyQueries: null);

void _mockFailedSleep({int? totalCalories}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
    switch (call.method) {
      case 'readHeartRateSamples':
        return <Object>[];
      case 'readActiveCalories':
        return 210;
      case 'readTotalCaloriesHistory':
        return totalCalories == null
            ? <Object>[]
            : [<String, Object>{'date': _today(), 'kcal': totalCalories}];
      case 'readSleepMinutes':
        throw PlatformException(code: 'HC_READ_FAILED');
      default:
        return null;
    }
  });
}

/// The singleton store holding today's [sleep] in memory, owned by
/// [owner] (null = unowned), with the same blob on disk.
Future<_Disk> _store(String? owner, int sleep) async {
  final disk = _Disk();
  final store = HealthHistoryStore.instance;
  store.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  await store.clear();
  store.debugReset();
  if (owner != null) store.bindToAccount(owner);
  await store.warmFromDisk(currentEmail: owner);
  await store.mergeRefresh(
      [DailyBiometrics(date: _today(), sleepMinutes: sleep)]);
  return disk;
}

void _testVitals(
  String description,
  Future<void> Function(WidgetTester) body,
) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      // Capture can enqueue history writes while the widget clock is active.
      // Drain the store's disk chain before leaving that clock.
      await HealthHistoryStore.instance.clear();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  _testVitals('today total energy is distinct from active calories', (
    tester,
  ) async {
    await _store(null, 0);
    _mockFailedSleep(totalCalories: 2200);
    final present = await _repo().loadTodayVitals(snapshot: _snap());
    expect(present.activeCalories, 210);
    expect(present.totalCalories, 2200);
    _mockFailedSleep();
    final absent = await _repo().loadTodayVitals(snapshot: _snap());
    expect(absent.activeCalories, 210);
    expect(absent.totalCalories, isNull);
  });

  _testVitals('(e) resolved-null session: a standing unbound adoption of '
      'A\'s blob never fills the failed sleep read', (tester) async {
    final disk = await _store(_a, 420);
    final store = HealthHistoryStore.instance;
    // Fresh isolate shape: A's blob on disk, nothing in memory,
    // no account known — the standing unbound warm adopts A.
    final saved = Map<String, String>.of(disk.map);
    await store.clear();
    disk.map
      ..clear()
      ..addAll(saved);
    store.debugReset();
    await store.readAll();
    expect(store.ownerEmail, _a, reason: 'precondition: standing adoption');
    expect(store.peekDay(_today())?.sleepMinutes, 420);
    _mockFailedSleep();
    final v = await _repo().loadTodayVitals(snapshot: _snap());
    expect(v.sleepMinutes, isNull,
        reason: 'the repository fallback served an account-bound row '
            'to a resolved-null session');
    expect(v.activeCalories, 210);
  });

  _testVitals('(f) resolved-null session: a store bound to A never fills '
      'the failed sleep read', (tester) async {
    await _store(_a, 420);
    expect(HealthHistoryStore.instance.ownerEmail, _a);
    _mockFailedSleep();
    final v = await _repo().loadTodayVitals(snapshot: _snap());
    expect(v.sleepMinutes, isNull,
        reason: 'the repository fallback served an account-bound row '
            'to a resolved-null session');
  });

  _testVitals('(g) control: an unowned store still fills a failed sleep '
      'read (standing H1-04 contract)', (tester) async {
    await _store(null, 446);
    expect(HealthHistoryStore.instance.ownerEmail, isNull);
    _mockFailedSleep();
    final v = await _repo().loadTodayVitals(snapshot: _snap());
    expect(v.sleepMinutes, 446);
  });

  _testVitals('(h) known session B: a store bound to A never fills the '
      'failed sleep read', (tester) async {
    await _store(_a, 420);
    _mockFailedSleep();
    final v =
        await _repo().loadTodayVitals(snapshot: _snap(), sessionEmail: _b);
    expect(v.sleepMinutes, isNull,
        reason: "A's sleep reached B's vitals through the fallback");
  });

  _testVitals('(i) same-owner session still gets the fallback on a failed '
      'read', (tester) async {
    await _store(_b, 446);
    _mockFailedSleep();
    final v = await _repo()
        .loadTodayVitals(snapshot: _snap(), sessionEmail: ' B@Example.test ');
    expect(v.sleepMinutes, 446);
  });

  _testVitals('(j) same-owner session: a wedged sleep read falls back at '
      'the read bound', (tester) async {
    await _store(_b, 446);
    final wedged = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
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
    TodayVitals? v;
    unawaited(_repo()
        .loadTodayVitals(snapshot: _snap(), sessionEmail: _b)
        .then((x) => v = x));
    await tester
        .pump(HealthConnectService.readTimeout - const Duration(seconds: 1));
    expect(v, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(v, isNotNull);
    expect(v!.sleepMinutes, 446);
  });
}
