import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';

const owner = 'weekly-reopen@example.test';

class _Hc extends HealthConnectService {
  int probes = 0;
  @override
  Future<HcAvailability> probeAvailability() {
    probes++;
    throw StateError('Health Connect is unavailable');
  }
}

class _Backend extends TabsBackend {
  final habits = Completer<List<HabitDto>?>();
  @override
  Future<List<HabitDto>?> fetchHabitsOrNull() => habits.future;
}

String day(DateTime value) => value.toIso8601String().substring(0, 10);

void main() {
  test('a missing spike day is not a measured zero', () {
    final data = buildSpikesMetric(
      const ['2026-12-17', '2026-12-18', '2026-12-19'],
      const ['Thu', 'Fri', 'Sat'],
      const {'2026-12-17': 0, '2026-12-19': 3},
      preserveUnknownDays: true,
    );
    expect(data.points.map((point) => point.value), [0.0, null, 3.0]);
    expect(data.averageOrTotalText, 'Recorded Total: 3 spikes');
  });

  testWidgets('late health rows fill the same mounted Weekly Snapshot card', (
    tester,
  ) async {
    final cache = WeeklySnapshotCache.testInstance();
    final refresh = Completer<WeeklySnapshotMetricData>();
    var loads = 0;
    WeeklySnapshotMetricData? local;
    Widget app(int revision) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: WeeklySnapshotCard(
                cache: cache,
                localHealthRevision: revision,
                localData: (_) => local,
                loadData: (_) {
                  loads++;
                  return refresh.future;
                },
              ),
            ),
          ),
        );
    await tester.pumpWidget(app(0));
    expect(loads, 1);
    expect(find.text('Weekly Average: 7h'), findsNothing);
    final empty = emptyMetricData(SnapshotMetric.sleepHours);
    local = WeeklySnapshotMetricData(
      metric: SnapshotMetric.sleepHours,
      points: [
        for (final p in empty.points)
          DailySnapshotPoint(dateStr: p.dateStr, dayLabel: p.dayLabel, value: 7),
      ],
      averageOrTotalText: 'Weekly Average: 7h',
    );
    await tester.pumpWidget(app(1));
    expect(find.text('Weekly Average: 7h'), findsOneWidget);
    expect(loads, 1, reason: 'paint from capture without a second fetch');
    refresh.complete(empty);
    await tester.pumpAndSettle();
    expect(find.text('Weekly Average: 7h'), findsOneWidget);
  });


  test('saved weeks warm after reopening; owner checks never rebind', () async {
    final disk = <String, String>{};
    OfflineSyncSnapshot makeStore() =>
        OfflineSyncSnapshot.testInstance()..debugSetStore(
          read: (key) async => disk[key],
          write: (key, value) async {
            disk[key] = value;
          },
        );
    final store = makeStore();
    final now = DateTime(2026, 12, 19, 15);
    await store.saveHabits([
      {
        'id': 'h1',
        'title': 'Test habit',
        'logs': [day(now)],
      },
    ], owner: owner);
    await store.savePull({
      'entries': [
        {
          'id': 1,
          'categoryId': 6,
          'timestamp': now.millisecondsSinceEpoch,
          'body': 'Feeling: 3/5 Today',
          'chips': '["Daily Ranking"]',
        },
      ],
      'categories': [
        {'id': 6, 'name': 'Mood & Energy'},
      ],
    }, owner: owner);
    final stale = store.beginSnapshotBloodPressure(owner);
    final current = store.beginSnapshotBloodPressure(owner);
    await store.saveSnapshotBloodPressure(owner, current, [
      BpRecord(
        systolic: 120,
        diastolic: 80,
        timeEpochMs: now.millisecondsSinceEpoch,
      ),
    ], now);
    await store.saveSnapshotBloodPressure(owner, stale, [], now);
    final reopened = makeStore();
    await reopened.warmFromDisk(currentEmail: owner);
    expect(reopened.peekSnapshotHabits('wrong@example.test'), isNull);
    expect(reopened.peekSnapshotHabits(owner)?.single.id, 'h1');
    expect(
      reopened.peekSnapshotMorningScore(owner)?.entries.single.body,
      'Feeling: 3/5 Today',
    );
    expect(reopened.peekSnapshotBloodPressure(null, now), isNull);
    expect(
      reopened.peekSnapshotBloodPressure(owner, now)?.single.systolic,
      120,
    );
    expect(
      reopened.peekSnapshotBloodPressure(
        owner,
        now.add(const Duration(days: 7)),
      ),
      isNull,
    );
  });

  testWidgets('Home scroll stays usable while a saved Habit week refreshes', (
    tester,
  ) async {
    final store = OfflineSyncSnapshot.instance;
    store.debugSetStore(
      read: (_) async => null,
      write: (_, _) async {},
      delete: (_) async {},
    );
    addTearDown(store.clear);
    await store.saveHabits([
      {
        'id': 'h1',
        'title': 'Test habit',
        'logs': [day(DateTime.now())],
      },
    ], owner: owner);
    final hc = _Hc();
    final backend = _Backend();
    final repo = HealthRepository(hc: hc, backend: backend);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                const SizedBox(height: 120),
                WeeklySnapshotCard(
                  cache: WeeklySnapshotCache.testInstance(),
                  loadData: (m) => m == SnapshotMetric.habitCompletion
                      ? repo.loadHomeSnapshot(m, owner: owner)
                      : Future.value(emptyMetricData(m)),
                  localData: (m) => repo.peekLocalSnapshot(m, owner: owner),
                ),
                const SizedBox(height: 900),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sleep Hours').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Habit Completion').last);
    await tester.pump();
    expect(find.text('7-Day Completion: 14%'), findsOneWidget);
    expect(find.text('Loading your week...'), findsNothing);
    expect(backend.habits.isCompleted, isFalse);
    expect(hc.probes, 0);
    await tester.drag(find.byType(WeeklySnapshotCard), const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    backend.habits.complete(null);
    await tester.pumpAndSettle();
    scroll.jumpTo(0);
    await tester.pump();
    expect(find.text('7-Day Completion: 14%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'large health history write remains ordered before logout wipe',
    () async {
      final store = HealthHistoryStore.testInstance();
      final disk = <String, String>{};
      store.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async {
          disk[key] = value;
        },
        delete: (key) async {
          disk.remove(key);
        },
      );
      await store.warmFromDisk();
      await store.mergeRefresh([
        for (var i = 0; i < 120; i++)
          DailyBiometrics(
            date: day(DateTime(2026, 12, 19 - i)),
            sleepMinutes: 420,
          ),
      ]);
      final saved = disk.values
          .map(jsonDecode)
          .whereType<Map>()
          .firstWhere((m) => m['days'] is Map);
      expect((saved['days'] as Map).length, 120);
      final persist = store.persist();
      final clear = store.clear();
      await Future.wait([persist, clear]);
      expect(
        disk.values
            .map(jsonDecode)
            .whereType<Map>()
            .where((m) => m['days'] is Map && (m['days'] as Map).isNotEmpty),
        isEmpty,
      );
    },
  );
}
