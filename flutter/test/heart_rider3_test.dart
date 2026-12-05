import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';

/// HEART RIDER 3 (Dec 5, 2026) — acceptance evidence for the
/// capture-side fixes:
/// (1) A1: a capture NEVER calls the monolithic counts read —
///     pinned at the Dart seam AND at the channel itself.
/// (2) A4/A3: a counts-only due day is walked, counted, and
///     settles BOTH spike coverages; an unclean day settles
///     NEITHER.
/// (3) B1: pass diagnostics separate attempted-failed from
///     budget-deferred for both spike legs.
/// (4) C1: a summary-only-success pass earns the capture stamp;
///     an all-failed pass does not.
/// (5) A6: spikeBackfillComplete is set by a pass that finds no
///     deep spike days due — and by nothing else.
/// (6) E1/E2: a Heart open with a >60-minute-old effective stamp
///     fires the foreground capture entry; a fresh stamp does not.
///
/// The rig mirrors intraday_spike_summary_walk_test.dart's:
/// fixture clock noon on 2026-11-20 (local), mutable so the
/// fakes can burn pass budget.

int _ms(DateTime d) => d.millisecondsSinceEpoch;
DateTime _day(int y, int m, int d, [int h = 0]) => DateTime(y, m, d, h);
HrSample _s(DateTime day, int minutes, int bpm) => HrSample(
    timeMs: _ms(DateTime(day.year, day.month, day.day)
        .add(Duration(minutes: minutes))),
    bpm: bpm);
String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

class _RiderHc extends HealthConnectService {
  List<HrSample> samples = const [];

  /// Capture legs (by capture name) whose legacy read fails via
  /// the slot-code pattern (the _PassHc fake's shape).
  Set<String> failMetrics = {};

  /// Days (date strings) whose range reads fail outright.
  Set<String> failDays = {};

  /// Side-effect hook per range call (fake-clock burns).
  void Function(int startMs, int endMs)? onRangeCall;

  int spikeCountsCalls = 0;

  bool _fail(String metric) {
    if (!failMetrics.contains(metric)) return false;
    lastReadErrorCode = '${metric.toUpperCase()}_READ_FAILED';
    return true;
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async {
    return _fail('restingHr') ? const [] : const [];
  }

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    return _fail('sleep') ? const [] : const [];
  }

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
      int days) async {
    return _fail('calories') ? const [] : const [];
  }

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
      int days) async {
    return _fail('hrv') ? const [] : const [];
  }

  @override
  Future<List<({String date, int count})>> readSpikeCounts(
      int days) async {
    spikeCountsCalls++;
    return const [];
  }

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    onRangeCall?.call(startMs, endMs);
    final dayStr = _ds(DateTime.fromMillisecondsSinceEpoch(startMs));
    if (failDays.contains(dayStr)) {
      return HcReadOutcome<List<HrSample>>(
        value: const [],
        errorCode: 'HR_SAMPLES_READ_FAILED',
        errorDetails: 'IOException',
      );
    }
    return HcReadOutcome(
      value: samples
          .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
          .toList(),
    );
  }
}

/// The Heart screen's service fake: the capture rig's range
/// path (clean, empty) plus the availability probe the screen's
/// connection check requires (the heart_store_first_test fake's
/// shape).
class _HeartHc extends _RiderHc {
  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: true,
      );

  @override
  Future<bool> hasPersistedConnection() async => true;
}

class _Rig {
  _Rig(this.now);
  DateTime now;
  final storeDisk = <String, String>{};
  final covDisk = <String, String>{};
  late final HealthHistoryStore store;
  late final HcCoverageStore coverage;
  late final _RiderHc hc;
  late final HealthHistorySync sync;

  Future<void> init({bool spikeBackfillComplete = true}) async {
    store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => storeDisk[k],
      write: (k, v) async => storeDisk[k] = v,
      delete: (k) async => storeDisk.remove(k),
    );
    if (spikeBackfillComplete) {
      await store.markSpikeBackfillComplete(); // 31-day sweep
    }
    coverage = HcCoverageStore.testInstance();
    coverage.debugSetStore(
      read: (k) async => covDisk[k],
      write: (k, v) async => covDisk[k] = v,
      delete: (k) async => covDisk.remove(k),
    );
    await coverage.warmFromDisk(currentEmail: 'a@b.c');
    hc = _RiderHc();
    sync = HealthHistorySync.withDeps(
      hc: hc,
      store: store,
      now: () => now,
      coverageStore: coverage,
    );
  }

  /// Close [type] coverage for every day in the 31-day sweep
  /// EXCEPT [keepDue] (marks at the fixture now — final for
  /// every past day old enough to have a past final threshold).
  Future<void> closeExcept(String type, Set<String> keepDue) async {
    final dates = <String>{
      for (var i = 30; i >= 0; i--)
        _ds(DateTime(now.year, now.month, now.day - i)),
    }..removeAll(keepDue);
    await coverage.markRead(
      dates: dates,
      type: type,
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
  }

  Future<void> closeBothExcept(Set<String> keepDue) async {
    await closeExcept('spikeSummary', keepDue);
    await closeExcept('spikeCounts', keepDue);
  }

  List<String> dueNow(String type, {int sweepDays = 31}) => hcDueDays(
        marks: coverage.marks,
        type: type,
        now: now,
        sweepDays: sweepDays,
      );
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

  final noon = DateTime(2026, 11, 20, 12);

  test('(1) A1: a capture never invokes the counts read (Dart seam)',
      () async {
    final rig = _Rig(noon);
    await rig.init();
    rig.hc.samples = [_s(_day(2026, 11, 20), 600, 130)];
    expect(await rig.sync.capture(), isTrue);
    expect(rig.hc.spikeCountsCalls, 0);
  });

  test('(1) A1: a capture never invokes the readSpikeCounts '
      'CHANNEL method (real service, mocked bridge)', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final invoked = <String>[];
    const channel = MethodChannel(HealthConnectService.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      invoked.add(call.method);
      return switch (call.method) {
        'readRestingHrHistory' ||
        'readCaloriesHistory' ||
        'readSleepHistory' ||
        'readHrvSamples' ||
        'readHrSamplesRange' =>
          const [],
        _ => null,
      };
    });
    try {
      final rig = _Rig(noon);
      await rig.init();
      final sync = HealthHistorySync.withDeps(
        hc: HealthConnectService(),
        store: rig.store,
        now: () => noon,
        coverageStore: rig.coverage,
      );
      expect(await sync.capture(), isTrue);
      expect(invoked, contains('readHrSamplesRange'),
          reason: 'the walk really ran against the channel');
      expect(invoked.where((m) => m == 'readSpikeCounts'), isEmpty);
    } finally {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    }
  });

  test('(2) A4/A3: a counts-only due day is walked, counted, and '
      'settles BOTH coverages', () async {
    final rig = _Rig(noon);
    final target = _day(2026, 11, 18);
    await rig.init();
    // Every sweep day closed for spikeSummary; for spikeCounts
    // the target day stays open too.
    await rig.closeExcept('spikeSummary', const {});
    await rig.closeExcept('spikeCounts', {'2026-11-18'});
    expect(rig.dueNow('spikeCounts'), contains('2026-11-18'));
    expect(rig.dueNow('spikeSummary'), isNot(contains('2026-11-18')));
    // One spike event on the target day (two ≥100 readings
    // inside one 5-minute event window, then a low reading).
    rig.hc.samples = [
      _s(target, 0, 110),
      _s(target, 1, 118),
      _s(target, 2, 70),
    ];
    expect(await rig.sync.capture(), isTrue);
    final all = await rig.store.readAll();
    expect(all['2026-11-18']?.spikeCount, 1);
    expect(all['2026-11-18']?.maxHrBpm, 118);
    // Both coverages settled for the date.
    expect(rig.coverage.markFor('2026-11-18', 'spikeCounts'),
        noon.millisecondsSinceEpoch);
    expect(rig.coverage.markFor('2026-11-18', 'spikeSummary'),
        noon.millisecondsSinceEpoch);
    expect(rig.dueNow('spikeCounts'), isNot(contains('2026-11-18')));
    expect(rig.hc.spikeCountsCalls, 0);
  });

  test('(2) A3: an unclean day settles NEITHER coverage and stays '
      'due for both', () async {
    final rig = _Rig(noon);
    await rig.init();
    await rig.closeBothExcept({'2026-11-18'});
    rig.hc.failDays = {'2026-11-18'};
    rig.hc.samples = [_s(_day(2026, 11, 18), 0, 150)];
    expect(await rig.sync.capture(), isTrue);
    expect(rig.coverage.markFor('2026-11-18', 'spikeCounts'), isNull);
    expect(rig.coverage.markFor('2026-11-18', 'spikeSummary'), isNull);
    expect(rig.dueNow('spikeCounts'), contains('2026-11-18'));
    expect(rig.dueNow('spikeSummary'), contains('2026-11-18'));
    final all = await rig.store.readAll();
    expect(all['2026-11-18']?.spikeCount, isNull);
    expect(all['2026-11-18']?.maxHrBpm, isNull);
    // The spikes diagnostics entry carries the walk's aggregate
    // outcome: other days cleaned, so the walk reads partial —
    // a non-HRV partial rides the entry's code slot (the B-02
    // failures-map contract), and the spikeSummary entry
    // carries its own partial code.
    final diag = rig.store.lastCaptureDiagnostics['spikes'];
    expect(diag?.errorCode, 'SPIKE_SUMMARY_PARTIAL');
    final summaryDiag = rig.store.lastCaptureDiagnostics['spikeSummary'];
    expect(summaryDiag?.partialCode, 'SPIKE_SUMMARY_PARTIAL');
  });

  test('(3) B1: pass diagnostics separate attempted-failed from '
      'budget-deferred for both spike legs', () async {
    final rig = _Rig(noon);
    await rig.init();
    // Due for both types: today + three past days. Walk order is
    // today, then oldest → newest (11-14, 11-16, 11-19).
    await rig.closeBothExcept(
        {'2026-11-14', '2026-11-16', '2026-11-19', '2026-11-20'});
    // 11-14's reads fail; every day's last (22:00) window burns
    // 130 s of fake clock, so after today (130 s) and 11-14
    // (260 s) the 4-minute pass budget stops the walk before
    // 11-16 ever starts.
    rig.hc.failDays = {'2026-11-14'};
    rig.hc.onRangeCall = (startMs, endMs) {
      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      if (start.hour == 22) {
        rig.now = rig.now.add(const Duration(seconds: 130));
      }
    };
    expect(await rig.sync.capture(), isTrue);
    final pass = rig.coverage.lastPass!;
    for (final type in const ['spikeSummary', 'spikeCounts']) {
      final counts = pass.perType[type]!;
      expect(counts.due, 4, reason: type);
      expect(counts.read, 1, reason: '$type: only today cleaned');
      expect(counts.failed, 1, reason: '$type: only 11-14 attempted-failed');
      expect(counts.deferred, 2,
          reason: '$type: 11-16 and 11-19 never started');
    }
    // The persisted record round-trips the deferred count.
    final reloaded = HcCoverageStore.testInstance();
    reloaded.debugSetStore(
      read: (k) async => rig.covDisk[k],
      write: (k, v) async => rig.covDisk[k] = v,
      delete: (k) async => rig.covDisk.remove(k),
    );
    await reloaded.warmFromDisk(currentEmail: 'a@b.c');
    expect(reloaded.lastPass?.perType['spikeSummary']?.deferred, 2);
    expect(reloaded.lastPass?.perType['spikeCounts']?.failed, 1);
  });

  test('(4) C1: a summary-only-success pass earns the capture '
      'stamp; an all-failed pass does not', () async {
    // Core legs all fail; the walk fills today from samples.
    final rig = _Rig(noon);
    await rig.init();
    rig.hc.failMetrics = {'restingHr', 'sleep', 'hrv', 'calories'};
    rig.hc.samples = [
      _s(_day(2026, 11, 20), 600, 150),
      _s(_day(2026, 11, 20), 601, 70),
    ];
    expect(await rig.sync.capture(), isTrue);
    expect(rig.store.lastCaptureMs, noon.millisecondsSinceEpoch);

    // Same core failures, and every walk day fails too: nothing
    // landed, so no stamp.
    final rig2 = _Rig(noon);
    await rig2.init();
    rig2.hc.failMetrics = {'restingHr', 'sleep', 'hrv', 'calories'};
    rig2.hc.failDays = {
      for (var i = 30; i >= 0; i--)
        _ds(DateTime(2026, 11, 20 - i)),
    };
    expect(await rig2.sync.capture(), isTrue);
    expect(rig2.store.lastCaptureMs, isNull);
  });

  test('(5) A6: spikeBackfillComplete is set when a pass finds '
      'no deep spike days due — and not while one stays due',
      () async {
    final rig = _Rig(noon);
    await rig.init(spikeBackfillComplete: false);
    // Close the deep backlog (days 31..179 back) for both types;
    // one deep day (100 back) stays due for spikeCounts because
    // its reads fail.
    final deepDay = _ds(DateTime(2026, 11, 20 - 100));
    final deepDates = <String>{
      for (var i = 179; i >= 31; i--)
        _ds(DateTime(2026, 11, 20 - i)),
    };
    await rig.coverage.markRead(
      dates: deepDates,
      type: 'spikeSummary',
      readAtMs: noon.millisecondsSinceEpoch,
      now: noon,
    );
    await rig.coverage.markRead(
      // The deep day itself stays UNMARKED for spikeCounts.
      dates: deepDates.difference({deepDay}),
      type: 'spikeCounts',
      readAtMs: noon.millisecondsSinceEpoch,
      now: noon,
    );
    rig.hc.failDays = {deepDay};
    expect(await rig.sync.capture(), isTrue);
    expect(rig.store.spikeBackfillComplete, isFalse,
        reason: 'the failed deep day is still due for spikeCounts');
    // Heal the day; the next pass (past the shared throttle)
    // drains it and the flag sets.
    rig.hc.failDays = {};
    rig.now = noon.add(const Duration(hours: 7));
    expect(await rig.sync.capture(), isTrue);
    expect(rig.store.spikeBackfillComplete, isTrue);
  });

  group('(6) E1/E2: Heart-open stale-stamp capture', () {
    setUp(() {
      HeartDataCache.instance.debugReset();
      final kv = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => kv[k],
        write: (k, v) async => kv[k] = v,
        delete: (k) async => kv.remove(k),
      );
    });
    tearDown(() => HeartDataCache.instance.debugReset());

    Future<HealthHistoryStore> storeWithStamp(int stampMs) async {
      final kv = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => kv[k],
        write: (k, v) async => kv[k] = v,
        delete: (k) async => kv.remove(k),
      );
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-01-01', restingHrBpm: 58),
      ]);
      store.bindToAccount('a@b.c');
      await store.markCaptured(stampMs);
      return store;
    }

    testWidgets('a stamp older than 60 minutes fires the capture '
        'entry exactly once', (tester) async {
      final store = await storeWithStamp(
          DateTime.now()
              .subtract(const Duration(hours: 2))
              .millisecondsSinceEpoch);
      var triggerCalls = 0;
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: _HeartHc(),
          cache: HeartDataCache.instance,
          historyStore: store,
          staleCaptureTrigger: () async {
            triggerCalls++;
            return true;
          },
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(triggerCalls, 1);
    });

    testWidgets('a fresh stamp (10 minutes) triggers nothing',
        (tester) async {
      final store = await storeWithStamp(
          DateTime.now()
              .subtract(const Duration(minutes: 10))
              .millisecondsSinceEpoch);
      var triggerCalls = 0;
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: _HeartHc(),
          cache: HeartDataCache.instance,
          historyStore: store,
          staleCaptureTrigger: () async {
            triggerCalls++;
            return true;
          },
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(triggerCalls, 0);
    });
  });
}
