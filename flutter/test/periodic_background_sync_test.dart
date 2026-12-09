import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart'
    show HrMinuteBucket, HrSample;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';

/// Periodic Background Sync (Dec 8, 2026) — the two fixes this
/// package makes to the EXISTING 30-minute background machinery:
///
/// - FIX B (ordering): the heart-history backfill tail leg was
///   fire-and-forget on EVERY capture door. In the foreground the
///   process lives on and the fills land; in the WorkManager
///   background isolate the task's lifetime is the runner's
///   future, so a wake could complete before its fills settled.
///   The background door now awaits the tail (the workout leg's
///   background treatment); the foreground doors keep the exact
///   fire-and-forget shape (the no-lag guard).
/// - Freshness (ACCEPTANCE §b): a successful background pass earns
///   the shared capture stamp the app-open 30-minute floor reads,
///   so the next open short-circuits; a failed pass earns none.
///
/// The FIX L no-session gate lives in
/// daily_score_background_test.dart (the runner's own file).

class _Disk {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// HC fake for a full due-days pass: the legacy leg reads (the
/// hc_background_sync_test pattern — outcome variants reconstruct
/// from the slot fields) plus the range/aggregate paths the
/// backfill's chunked completion reader runs on (the
/// heart_history_cache_test pattern). [failAll] makes every read
/// fail the way a wedged bridge fails it.
class _SyncHc extends HealthConnectService {
  bool failAll = false;

  bool _fail() {
    if (!failAll) return false;
    lastReadErrorCode = 'SYNC_READ_FAILED';
    return true;
  }

  @override
  Future<HcAvailability> probeAvailability() async => HcAvailability(
        serviceAvailable: true,
        grantedPermissions: failAll
            ? const {}
            : HealthConnectService.requiredPermissions,
        bridgeErrorCode: failAll ? 'SYNC_READ_FAILED' : null,
        stepsProbe: null,
        persistedConnected: true,
      );

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      _fail() ? const [] : const [];

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      _fail() ? const [] : const [];

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      _fail() ? const [] : const [];

  @override
  Future<List<({String date, int count})>> readSpikeCounts(
          int days) async =>
      _fail() ? const [] : const [];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      _fail() ? const [] : const [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome({
    required int startMs,
    required int endMs,
  }) async =>
      failAll
          ? HcReadOutcome(
              value: const [], errorCode: 'SYNC_READ_FAILED')
          : const HcReadOutcome(value: []);

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async =>
      failAll
          ? HcReadOutcome(
              value: const [], errorCode: 'SYNC_READ_FAILED')
          : const HcReadOutcome(value: []);
}

/// The four stores over in-memory IO. The DETAIL store's index
/// read can be gated on a completer: the capture tail's first
/// step is the detail warm, which reads that index — so a closed
/// gate holds the tail open deterministically.
class _Rig {
  final disk = _Disk();
  late final HealthHistoryStore history;
  late final HcCoverageStore coverage;
  late final HeartDayDetailStore detail;
  late final HeartDaySeriesStore series;

  final Map<String, String> detailFiles = {};
  String? detailIndex;
  int detailIndexReads = 0;
  Completer<void>? _detailGate;

  _Rig() {
    history = HealthHistoryStore.testInstance();
    history.debugSetStore(
        read: disk.read, write: disk.write, delete: disk.delete);
    coverage = HcCoverageStore.testInstance();
    coverage.debugSetStore(
        read: disk.read, write: disk.write, delete: disk.delete);
    detail = HeartDayDetailStore.testInstance();
    detail.debugSetIO(
      readDay: (d) async => detailFiles[d],
      writeDay: (d, j) async => detailFiles[d] = j,
      deleteDay: (d) async => detailFiles.remove(d),
      readIndex: () async {
        detailIndexReads++;
        final gate = _detailGate;
        if (gate != null) await gate.future;
        return detailIndex;
      },
      writeIndex: (j) async => detailIndex = j,
    );
    // One clock for the whole fixture: the store prunes by
    // its clock on every write, and the retention-boundary
    // day this file asserts on (_oldestGapDay, exactly
    // retentionDays before _now) survives only when the
    // prune's "today" is the fixture's today. Left on the
    // wall clock, the first real day past the fixture date
    // prunes the boundary verdict inside its own write —
    // the Dec 8, 2026 settle flake (green on Dec 8, red
    // from Dec 9, TZ-dependent until Denver crossed too).
    detail.debugSetClock(() => _now);
    series = HeartDaySeriesStore.testInstance();
    final seriesFiles = <String, String>{};
    String? seriesIndex;
    series.debugSetIO(
      readDay: (d) async => seriesFiles[d],
      writeDay: (d, j) async => seriesFiles[d] = j,
      deleteDay: (d) async => seriesFiles.remove(d),
      readIndex: () async => seriesIndex,
      writeIndex: (j) async => seriesIndex = j,
    );
  }

  void gateDetailIndex() => _detailGate = Completer<void>();

  void releaseDetailIndex() {
    final gate = _detailGate;
    _detailGate = null;
    gate?.complete();
  }

  Future<void> warm() async {
    await history.warmFromDisk(currentEmail: _owner);
    await coverage.warmFromDisk(currentEmail: _owner);
    await series.warmFromDisk(currentEmail: _owner);
  }
}

const _owner = 'a@example.com';
final _now = DateTime(2026, 12, 8, 9);

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String get _oldestGapDay =>
    _ds(DateTime(_now.year, _now.month, _now.day - 180));

HealthHistorySync _sync(_SyncHc hc, _Rig rig) => HealthHistorySync.withDeps(
      hc: hc,
      store: rig.history,
      now: () => _now,
      coverageStore: rig.coverage,
      seriesStore: rig.series,
      detailStore: rig.detail,
    );

Future<void> _pumpUntil(bool Function() cond, {int max = 300}) async {
  for (var i = 0; i < max && !cond(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  setUp(() {
    HealthHistorySync.debugResetFlight();
    HealthHistorySync.debugResetPassDiagnostics();
  });
  tearDown(() {
    HealthHistorySync.debugResetFlight();
    HealthHistorySync.debugResetPassDiagnostics();
  });

  group('FIX B — backfill tail settle by door', () {
    test(
        'background door: the capture does not return until the '
        'backfill tail settles, and the fill lands', () async {
      final rig = _Rig()..gateDetailIndex();
      final sync = _sync(_SyncHc(), rig);
      await rig.warm();

      var returned = false;
      final future = sync.captureInBackground().then((v) {
        returned = true;
        return v;
      });
      // The pass runs its legs and reaches the tail; the tail's
      // detail warm is held at the gated index read.
      await _pumpUntil(() => rig.detailIndexReads > 0);
      expect(rig.detailIndexReads, greaterThan(0),
          reason: 'the backfill tail was reached');
      // Every chance to return early (the pre-fix shape): the
      // background capture must still be open.
      await _pumpUntil(() => returned, max: 25);
      expect(returned, isFalse,
          reason: 'the background door awaits its backfill tail — '
              'a wake must not end before its fills settle');

      rig.releaseDetailIndex();
      final ok = await future;
      expect(ok, isTrue);
      expect(returned, isTrue);
      // The awaited fill actually landed: the oldest gap day
      // carries its (examined-empty) verdict.
      expect(rig.detail.peekDay(_oldestGapDay), isNotNull,
          reason: 'the settled tail finalized the oldest gap day');
    });

    test(
        'app-open door: the capture returns without waiting for '
        'the backfill tail (no-lag guard unchanged)', () async {
      final rig = _Rig()..gateDetailIndex();
      final sync = _sync(_SyncHc(), rig);
      await rig.warm();

      // Fresh store → the app-open floor does not skip.
      final ok = await sync.captureOnAppOpen();
      expect(ok, isTrue);
      expect(rig.detailIndexReads, greaterThan(0),
          reason: 'the tail still fired on the app-open door');
      expect(rig.detail.peekDay(_oldestGapDay), isNull,
          reason: 'the gated tail has not settled — the capture '
              'did not wait for it');

      // The fire-and-forget fill lands on its own time once the
      // gate opens.
      rig.releaseDetailIndex();
      await _pumpUntil(() => rig.detail.peekDay(_oldestGapDay) != null);
      expect(rig.detail.peekDay(_oldestGapDay), isNotNull);
    });
  });

  group('freshness (ACCEPTANCE §b)', () {
    test(
        'a successful background pass earns the stamp the app-open '
        'floor reads', () async {
      final rig = _Rig();
      final sync = _sync(_SyncHc(), rig);
      await rig.warm();

      final ok = await sync.captureInBackground();
      expect(ok, isTrue);
      final stamp = rig.history.lastCaptureMs;
      expect(stamp, isNotNull,
          reason: 'the background door stamps like every door');
      // Ten minutes later an app open short-circuits on that
      // stamp; forty minutes later it no longer does.
      expect(
          HealthHistorySync.shouldSkipAppOpenCapture(
              nowMs: stamp! + 10 * 60 * 1000,
              lastCaptureMs: stamp,
              isFirst: false),
          isTrue);
      expect(
          HealthHistorySync.shouldSkipAppOpenCapture(
              nowMs: stamp + 40 * 60 * 1000,
              lastCaptureMs: stamp,
              isFirst: false),
          isFalse);
    });

    test(
        'a background pass whose reads all fail earns no stamp — '
        'the foreground path is untouched', () async {
      final rig = _Rig();
      final sync = _sync(_SyncHc()..failAll = true, rig);
      await rig.warm();

      await sync.captureInBackground();
      expect(rig.history.lastCaptureMs, isNull,
          reason: 'a failed pass earns no freshness stamp');
      expect(
          HealthHistorySync.shouldSkipAppOpenCapture(
              nowMs: _now.millisecondsSinceEpoch + 60 * 1000,
              lastCaptureMs: rig.history.lastCaptureMs,
              isFirst: false),
          isFalse);
    });
  });
}
