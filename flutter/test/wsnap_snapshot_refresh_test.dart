import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';

import 'test_helpers.dart';

/// PACKAGE WSNAP (Dec 9, 2026) — the Weekly Snapshot refresh read
/// (AUDIT-MILES F1):
/// (b) the refresh HC-reads only today + days not final per the
///     HcCoverageStore marks (or absent from the store), never the
///     whole 7-day window when 5 nights are already final;
/// (c) the loadSnapshot path is bounded (per-read timeout + union
///     budget): a wedged bridge read no longer hangs the card, and
///     the result is not gated on the store's disk persist.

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

/// Records every window the union asked the bridge for, per leg.
class _RecordingHc extends HealthConnectService {
  final List<int> sleepDaysAsked = [];
  final List<int> hrDaysAsked = [];
  List<({String date, int mins, int deep})> sleep = const [];
  List<({String date, int bpm})> hr = const [];

  /// When set, the sleep read never completes (a wedged bridge).
  Completer<List<({String date, int mins, int deep})>>? wedgedSleep;

  @override
  Future<HcAvailability> probeAvailability() async => fakeHcSnapshot();

  @override
  Future<HcAvailability> probeGrantState() => probeAvailability();

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) {
    sleepDaysAsked.add(days);
    final w = wedgedSleep;
    if (w != null) return w.future;
    return Future.value(sleep);
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async {
    hrDaysAsked.add(days);
    return hr;
  }
}

/// History capture is fire-and-forget behind the snapshot; it is
/// out of scope here and must not touch the recording fake.
class _NoopSync implements HealthHistorySync {
  @override
  Future<bool> capture({bool force = false}) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<HealthHistoryStore> _store(_Mem mem, List<int> agoDays) async {
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
  s.debugReset();
  await s.warmFromDisk();
  await s.mergeRefresh([
    for (final n in agoDays)
      DailyBiometrics(date: _ago(n), sleepMinutes: 420, restingHrBpm: 60),
  ]);
  return s;
}

/// Seeds the shared coverage store (the production singleton the
/// repository reads by default) with clean reads for [finalAgo]
/// days, each stamped NOW — which closes every day at least two
/// days back (its end + 24 h has passed) and leaves yesterday
/// still owing its final read.
Future<void> _seedCoverage(String type, List<int> finalAgo) async {
  final c = HcCoverageStore.instance;
  final mem = _Mem();
  c.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
  c.debugReset();
  await c.warmFromDisk();
  final now = DateTime.now();
  await c.markRead(
    dates: [for (final n in finalAgo) _ago(n)],
    type: type,
    readAtMs: now.millisecondsSinceEpoch,
    now: now,
  );
}

HealthRepository _repo(_RecordingHc hc, HealthHistoryStore store) =>
    HealthRepository(
      hc: hc,
      historySync: _NoopSync(),
      historyQueries: HealthHistoryQueries(hc: hc, store: store),
    );

void main() {
  tearDown(() => HcCoverageStore.instance.debugReset());

  group('(b) refresh reads only due days', () {
    test('5 final nights + store holds all 7: sleep reads only '
        'yesterday + today (window 2), not 7', () async {
      final store = await _store(_Mem(), [0, 1, 2, 3, 4, 5, 6]);
      await _seedCoverage('sleep', [2, 3, 4, 5, 6]);
      final hc = _RecordingHc()
        ..sleep = [(date: _ago(0), mins: 446, deep: 60)];
      final data = await _repo(hc, store).loadSnapshot(SnapshotMetric.sleepHours);
      expect(hc.sleepDaysAsked, [2],
          reason: 'only today + yesterday are due; final nights '
              'must not be re-read');
      // Fresh today wins; the final nights come from the store.
      expect(data.points.last.value, closeTo(446 / 60, 0.01));
      expect(data.points.first.value, closeTo(7.0, 0.01));
    });

    test('an unmarked night 4 days back widens the read to 5 days '
        '(the window-shaped API reaches the oldest due day)', () async {
      final store = await _store(_Mem(), [0, 1, 2, 3, 4, 5, 6]);
      await _seedCoverage('sleep', [2, 3, 5, 6]);
      final hc = _RecordingHc();
      await _repo(hc, store).loadSnapshot(SnapshotMetric.sleepHours);
      expect(hc.sleepDaysAsked, [5]);
    });

    test('a final-marked day the store lacks entirely is due', () async {
      final store = await _store(_Mem(), [0, 1, 2, 4, 5, 6]); // no day 3
      await _seedCoverage('sleep', [2, 3, 4, 5, 6]);
      final hc = _RecordingHc();
      await _repo(hc, store).loadSnapshot(SnapshotMetric.sleepHours);
      expect(hc.sleepDaysAsked, [4]);
    });

    test('resting HR consults its OWN coverage type (restingHr)',
        () async {
      final store = await _store(_Mem(), [0, 1, 2, 3, 4, 5, 6]);
      await _seedCoverage('restingHr', [2, 3, 4, 5, 6]);
      final hc = _RecordingHc();
      await _repo(hc, store)
          .loadSnapshot(SnapshotMetric.restingHeartRate);
      expect(hc.hrDaysAsked, [2]);
    });

    test('no coverage marks at all: the full 7-day window (safe '
        'fallback, unchanged behavior)', () async {
      final store = await _store(_Mem(), [0, 1, 2, 3, 4, 5, 6]);
      await _seedCoverage('sleep', const []);
      final hc = _RecordingHc();
      await _repo(hc, store).loadSnapshot(SnapshotMetric.sleepHours);
      expect(hc.sleepDaysAsked, [7]);
    });
  });

  group('(c) unbounded-read regression', () {
    testWidgets('a wedged sleep read resolves at the per-read timeout '
        'with the store data, instead of hanging the snapshot',
        (tester) async {
      final store = await _store(_Mem(), [1, 2, 3, 4, 5, 6]);
      await _seedCoverage('sleep', const []);
      final hc = _RecordingHc()..wedgedSleep = Completer();
      WeeklySnapshotMetricData? result;
      unawaited(_repo(hc, store)
          .loadSnapshot(SnapshotMetric.sleepHours)
          .then((d) => result = d));
      await tester.pump(
          HealthConnectService.readTimeout - const Duration(seconds: 1));
      expect(result, isNull, reason: 'still inside the read bound');
      await tester.pump(const Duration(seconds: 2));
      expect(result, isNotNull,
          reason: 'loadSnapshot must pass readTimeout to the union');
      // The failed read degrades to the stored nights.
      expect(result!.points.where((p) => p.value != null).length, 6);
    });

    test('the snapshot result is not gated on the store persist',
        () async {
      final mem = _Mem();
      final store = await _store(mem, [1, 2, 3, 4, 5, 6]);
      // From here on the disk write never completes.
      final neverWrite = Completer<void>();
      store.debugSetStore(
        read: mem.read,
        write: (k, v) => neverWrite.future,
        delete: mem.delete,
      );
      await _seedCoverage('sleep', const []);
      final hc = _RecordingHc()
        ..sleep = [(date: _ago(0), mins: 446, deep: 60)];
      final data = await _repo(hc, store)
          .loadSnapshot(SnapshotMetric.sleepHours)
          .timeout(const Duration(seconds: 5));
      expect(data.points.last.value, closeTo(446 / 60, 0.01));
      // The fresh night still reached the store's memory.
      expect(store.peekDay(_ago(0))?.sleepMinutes, 446);
    });
  });
}
