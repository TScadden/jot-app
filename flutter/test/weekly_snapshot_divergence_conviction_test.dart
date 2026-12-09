import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';

import 'test_helpers.dart';

/// Weekly Snapshot local rolling cache — the CONVICTION tests
/// (founder report, Dec 8, 2026, 2:35 PM MST: Home's Weekly Snapshot
/// "Sleep Hours" read "Not enough sleep data yet" while the header
/// pill in the same screenshot showed last night's 7h26m, and the
/// card was really slow to load).
///
/// Written against the BASE tree's APIs only (HealthRepository's
/// existing constructor, WeeklySnapshotCard's existing `loadData`),
/// so they run unmodified on the base head and fail there for the
/// convicted reasons (STAGE-LOG.md, Diagnosis Q3):
///  - C1 (M2): the snapshot's union range read FAILS while the
///    pill's single-day read of the same night succeeds; the base
///    snapshot renders the failure as the no-data verdict.
///  - C2 (M1): the snapshot's union range read is SLOW (contended);
///    the local history store already holds the week and the pill
///    read last night; the base card paints the no-data verdict at
///    the 30 s empty-state delay because its paint path has no
///    local source.

/// Last night, as the founder's pill showed it: 7h26m.
const int _lastNightMins = 7 * 60 + 26;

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

HealthHistoryStore _freshStore() {
  final mem = _Mem();
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
  s.debugReset();
  return s;
}

String _ago(int n) {
  final now = DateTime.now();
  return historyDateStr(DateTime(now.year, now.month, now.day - n));
}

/// The capture is fire-and-forget from the repository; these tests
/// isolate the snapshot's own read path, so the capture is a no-op.
class _NoopSync implements HealthHistorySync {
  @override
  Future<bool> capture({bool force = false}) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

enum _RangeMode { fail, hang }

class _FounderHc extends HealthConnectService {
  _FounderHc(this.rangeMode);

  final _RangeMode rangeMode;
  final Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>
  _hang = Completer();
  int sleepDayReads = 0;

  @override
  Future<HcAvailability> probeAvailability() async => HcAvailability(
    serviceAvailable: true,
    grantedPermissions: HealthConnectService.requiredPermissions,
    bridgeErrorCode: null,
    stepsProbe: HcReadProbeOutcome.ok,
    persistedConnected: true,
  );

  // The pill's read: ONE single-day read of last night (wake date
  // today) — it lands.
  @override
  Future<int?> readSleepMinutes(String dateStr) async {
    sleepDayReads++;
    return dateStr == _ago(0) ? _lastNightMins : null;
  }

  // The snapshot's read: the union's range read.
  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
  readSleepHistoryWithOutcome(int days) {
    if (rangeMode == _RangeMode.hang) return _hang.future;
    return Future.value(
      HcReadOutcome(
        value: const <({String date, int mins, int deep})>[],
        errorCode: 'SLEEP_HISTORY_READ_FAILED',
        errorDetails: 'RemoteException',
      ),
    );
  }

  @override
  Future<HcReadOutcome<List<HrSample>>> readHeartRateSamplesWithOutcome(
    String dateStr,
  ) async => HcReadOutcome<List<HrSample>>(value: const <HrSample>[]);

  @override
  Future<int?> readActiveCalories(String dateStr) async => null;
}

class _Backend extends TabsBackend {
  _Backend() : super(sessionStore: FakeSessionStore());

  @override
  Future<List<int>> fetchLogEntries() async => const <int>[];
}

void main() {
  test('C1 (M2) — a failed snapshot range read is not a no-data verdict: '
      'the snapshot shows last night exactly as the pill does', () async {
    final hc = _FounderHc(_RangeMode.fail);
    final repo = HealthRepository(
      hc: hc,
      backend: _Backend(),
      historySync: _NoopSync(),
      historyQueries: HealthHistoryQueries(hc: hc, store: _freshStore()),
    );

    // The pill's read succeeds: 7h26m.
    final vitals = await repo.loadTodayVitals(
      snapshot: await hc.probeAvailability(),
    );
    expect(vitals.sleepMinutes, _lastNightMins);

    // The snapshot, same moment, same device.
    final snap = await repo.loadSnapshot(SnapshotMetric.sleepHours);
    expect(
      snap.emptyMessage,
      isNull,
      reason:
          'base renders the failed range read as '
          '"Not enough sleep data yet" while the pill shows 7h26m',
    );
    expect(snap.points.last.dateStr, _ago(0));
    expect(
      snap.points.last.value,
      _lastNightMins / 60.0,
      reason: "the snapshot's last night equals the pill's",
    );
  });

  testWidgets('C2 (M1) — a slow snapshot read never paints the no-data verdict '
      'while the week is held locally and the pill has last night', (
    tester,
  ) async {
    final store = _freshStore();
    await tester.runAsync(
      () => store.mergeRefresh([
        for (var i = 6; i >= 1; i--)
          DailyBiometrics(date: _ago(i), sleepMinutes: 420),
      ]),
    );
    final hc = _FounderHc(_RangeMode.hang);
    final repo = HealthRepository(
      hc: hc,
      backend: _Backend(),
      historySync: _NoopSync(),
      historyQueries: HealthHistoryQueries(hc: hc, store: store),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: WeeklySnapshotCard(
              loadData: repo.loadSnapshot,
              cache: WeeklySnapshotCache.testInstance(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // Past the founder-spec 30 s empty-state delay.
    await tester.pump(const Duration(seconds: 31));
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      find.text('Not enough sleep data yet'),
      findsNothing,
      reason:
          'base paints the no-data verdict at 30 s although the '
          'store holds six nights and the pill read last night',
    );
    expect(find.textContaining('7-Day Avg'), findsOneWidget);
  });
}
