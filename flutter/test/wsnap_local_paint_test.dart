import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';

import 'test_helpers.dart';

/// PACKAGE WSNAP (Dec 9, 2026) — store-first paint (AUDIT-MILES F1):
/// (a) a cold open (empty session cache) paints the week from the
///     warmed HealthHistoryStore on the FIRST frame with zero
///     Health Connect calls; the HC refresh runs behind the paint;
/// (e) with local data painted, a refresh still in flight past the
///     30 s empty-state timer never shows "Not enough sleep data
///     yet".

class _Mem {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _ago(int n) {
  final now = DateTime.now();
  return _ds(DateTime(now.year, now.month, now.day - n));
}

class _CountingHc extends HealthConnectService {
  int calls = 0;
  final List<int> sleepDaysAsked = [];

  /// When set, the sleep read never completes.
  Completer<List<({String date, int mins, int deep})>>? wedgedSleep;

  @override
  Future<HcAvailability> probeAvailability() async {
    calls++;
    return fakeHcSnapshot();
  }

  @override
  Future<HcAvailability> probeGrantState() => probeAvailability();

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) {
    calls++;
    sleepDaysAsked.add(days);
    final w = wedgedSleep;
    if (w != null) return w.future;
    return Future.value(const []);
  }
}

class _NoopSync implements HealthHistorySync {
  @override
  Future<bool> capture({bool force = false}) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<HealthHistoryStore> _warmStore(List<int> agoDays) async {
  final mem = _Mem();
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
  s.debugReset();
  await s.warmFromDisk();
  await s.mergeRefresh([
    for (final n in agoDays) DailyBiometrics(date: _ago(n), sleepMinutes: 420),
  ]);
  return s;
}

Widget _card(HealthRepository repo, WeeklySnapshotCache cache) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: WeeklySnapshotCard(
            loadData: repo.loadSnapshot,
            localData: repo.peekLocalSnapshot,
            cache: cache,
          ),
        ),
      ),
    );

class _PendingLogsBackend extends TabsBackend {
  final pull = Completer<Map<String, dynamic>?>();
  @override
  Future<Map<String, dynamic>?> fetchSyncPull() => pull.future;
}

void main() {
  testWidgets('Logs with no cached week shows retry on a failed pull, '
      'never a zero total or a last-synced stamp', (tester) async {
    final hc = _CountingHc();
    final backend = _PendingLogsBackend();
    final repo = HealthRepository(hc: hc, backend: backend);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: WeeklySnapshotCard(
            cache: WeeklySnapshotCache.testInstance(),
            loadData: (metric) => metric == SnapshotMetric.logs
                ? repo.loadSnapshot(metric)
                : Future.value(emptyMetricData(metric)),
            localData: (metric) => repo.peekLocalSnapshot(
                metric, owner: 'no-cached-week@example.com'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sleep Hours').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Logs').last);
    await tester.pump();
    expect(find.text('Loading your week...'), findsOneWidget);

    backend.pull.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Could not load your week. Tap refresh to try again.'),
        findsOneWidget);
    expect(find.byTooltip('Refresh weekly snapshot'), findsOneWidget);
    expect(find.text('Weekly Total: 0 logs'), findsNothing);
    expect(find.textContaining('Last synced'), findsNothing);
    expect(find.text('Loading your week...'), findsNothing);
    expect(hc.calls, 0);
  });

  testWidgets('Logs first visit paints an owner-matched History snapshot '
      'and keeps it after a failed refresh', (tester) async {
    const owner = 'owner@example.com';
    final mem = _Mem();
    final disk = OfflineSyncSnapshot.instance;
    disk.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
    disk.debugReset();
    addTearDown(disk.debugReset);
    await disk.warmFromDisk(currentEmail: owner);
    await disk.savePull({
      'entries': [
        {'timestamp': DateTime.now().millisecondsSinceEpoch},
        {'timestamp': DateTime.now().millisecondsSinceEpoch},
      ],
    }, owner: owner);
    disk.debugReset();
    await disk.warmFromDisk(currentEmail: owner);
    final hc = _CountingHc();
    final backend = _PendingLogsBackend();
    final repo = HealthRepository(hc: hc, backend: backend);
    expect(repo.peekLocalSnapshot(SnapshotMetric.logs,
        owner: 'different@example.com'), isNull);
    expect(repo.peekLocalSnapshot(SnapshotMetric.logs), isNull);

    Future<void> pumpCard() => tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: WeeklySnapshotCard(
        cache: WeeklySnapshotCache.testInstance(),
        loadData: (metric) => metric == SnapshotMetric.logs
            ? repo.loadSnapshot(metric)
            : Future.value(emptyMetricData(metric)),
        localData: (metric) => repo.peekLocalSnapshot(metric, owner: owner),
      ))),
    ));
    await pumpCard();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sleep Hours').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Logs').last);
    await tester.pump();
    expect(find.text('Weekly Total: 2 logs'), findsOneWidget);
    expect(find.textContaining('Last synced'), findsOneWidget);
    expect(find.text('Loading your week...'), findsNothing);
    backend.pull.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Weekly Total: 2 logs'), findsOneWidget);
    expect(hc.calls, 0);
  });

  setUp(() {
    final mem = _Mem();
    HcCoverageStore.instance
      ..debugSetStore(read: mem.read, write: mem.write, delete: mem.delete)
      ..debugReset();
  });

  test('peekLocalSnapshot builds the week from store memory, '
      'synchronously, with zero HC calls', () async {
    final store = await _warmStore([1, 2, 3, 4, 5, 6]);
    final hc = _CountingHc();
    final repo = HealthRepository(
      hc: hc,
      historySync: _NoopSync(),
      historyQueries: HealthHistoryQueries(hc: hc, store: store),
    );
    final local = repo.peekLocalSnapshot(SnapshotMetric.sleepHours);
    expect(hc.calls, 0);
    expect(local, isNotNull);
    expect(local!.isEmpty, isFalse);
    expect(local.points.where((p) => p.value != null).length, 6);
    expect(local.points.last.value, isNull); // today not in the store
  });

  test('peekLocalSnapshot is null (normal loading flow) when the store '
      'holds nothing for the week', () async {
    final store = await _warmStore(const []);
    final hc = _CountingHc();
    final repo = HealthRepository(
      hc: hc,
      historySync: _NoopSync(),
      historyQueries: HealthHistoryQueries(hc: hc, store: store),
    );
    expect(repo.peekLocalSnapshot(SnapshotMetric.sleepHours), isNull);
    // Backend-sourced metrics have no store rows to paint from.
    expect(repo.peekLocalSnapshot(SnapshotMetric.logs), isNull);
  });

  testWidgets('(a) cold open: first frame paints store data with zero '
      'HC calls; the refresh runs behind the paint', (tester) async {
    final store = await _warmStore([1, 2, 3, 4, 5, 6]);
    final hc = _CountingHc();
    final repo = HealthRepository(
      hc: hc,
      historySync: _NoopSync(),
      historyQueries: HealthHistoryQueries(hc: hc, store: store),
    );
    final cache = WeeklySnapshotCache.testInstance(); // cold: empty
    await tester.pumpWidget(_card(repo, cache));

    expect(find.textContaining('Weekly Average'), findsOneWidget);
    expect(find.text('Loading your week...'), findsNothing);
    expect(find.text('Not enough sleep data yet'), findsNothing);
    expect(hc.calls, 0, reason: 'the first paint waits on no HC call');

    // Behind the paint: the bounded refresh runs and is cached.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(hc.sleepDaysAsked, isNotEmpty);
    expect(cache.lookup(SnapshotMetric.sleepHours), isNotNull);
    expect(find.textContaining('Weekly Average'), findsOneWidget);
  });

  testWidgets('(e) local data painted + refresh wedged past 30 s: never '
      'the empty state', (tester) async {
    final store = await _warmStore([1, 2, 3, 4, 5, 6]);
    final hc = _CountingHc()..wedgedSleep = Completer();
    final repo = HealthRepository(
      hc: hc,
      historySync: _NoopSync(),
      historyQueries: HealthHistoryQueries(hc: hc, store: store),
    );
    await tester.pumpWidget(_card(repo, WeeklySnapshotCache.testInstance()));
    await tester.pump(const Duration(seconds: 10));
    await tester.tap(find.byTooltip('Refresh weekly snapshot'));
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Not enough sleep data yet'), findsNothing);
      expect(find.textContaining('Weekly Average'), findsOneWidget);
    }
  });
}
