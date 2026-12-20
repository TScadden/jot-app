import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';

String _date(int daysAgo) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day - daysAgo)
      .toIso8601String().substring(0, 10);
}

class _SleepHc extends HealthConnectService {
  final _minutes = {_date(0): 442, _date(2): 445, _date(3): 446};
  final delayed = <String, Completer<SleepStages?>>{};

  @override
  Future<bool> isConnected() async => true;

  @override
  Future<int?> readSleepMinutes(String dateStr) async => _minutes[dateStr];

  @override
  Future<SleepStages?> readSleepStages(String dateStr) async {
    final wait = delayed[dateStr];
    if (wait != null) return wait.future;
    return const SleepStages(minutesAsleep: 442, deepMinutes: 37);
  }

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async => [
    for (final e in _minutes.entries) (date: e.key, mins: e.value, deep: 37),
  ];

  @override
  Future<List<({int startMs, int endMs, int asleepMinutes})>>
      readSleepSessions(int days) async => const [];
}

class _ProfileBackend extends TabsBackend {
  final profile = Completer<Map<String, dynamic>?>();

  @override
  Future<Map<String, dynamic>?> fetchProfile() => profile.future;
}

Future<void> _open(WidgetTester tester, _SleepHc hc, _ProfileBackend backend) async {
  tester.view.physicalSize = const Size(500, 1920);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final mem = <String, String>{};
  final store = HealthHistoryStore.testInstance()
    ..debugSetStore(
      read: (key) async => mem[key],
      write: (key, value) async { mem[key] = value; },
      delete: (key) async { mem.remove(key); },
    )
    ..debugReset();
  await tester.pumpWidget(MaterialApp(home: SleepScreen(
    backend: backend,
    healthConnect: hc,
    historyQueries: HealthHistoryQueries(hc: hc, store: store),
  )));
}

void main() {
  testWidgets('local minutes and stages do not wait for a profile pull', (tester) async {
    final backend = _ProfileBackend();
    await _open(tester, _SleepHc(), backend);
    await tester.pumpAndSettle();
    expect(backend.profile.isCompleted, isFalse);
    expect(find.text('37m'), findsOneWidget);
    backend.profile.complete(null);
    await tester.pumpAndSettle();
  });

  testWidgets('slower chart selection cannot overwrite the latest date', (tester) async {
    final backend = _ProfileBackend()..profile.complete(null);
    final slow = Completer<SleepStages?>();
    final hc = _SleepHc()..delayed[_date(3)] = slow;
    await _open(tester, hc, backend);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(Key('sleep_week_bar_${_date(3)}')));
    await tester.pump();
    await tester.tap(find.byKey(Key('sleep_week_bar_${_date(2)}')));
    await tester.pumpAndSettle();
    expect(find.text('37m'), findsOneWidget);

    slow.complete(const SleepStages(minutesAsleep: 446, deepMinutes: 41));
    await tester.pumpAndSettle();
    expect(find.text('37m'), findsOneWidget);
    expect(find.text('41m'), findsNothing);
  });
}
