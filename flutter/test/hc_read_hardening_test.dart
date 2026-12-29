import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'test_helpers.dart';

/// HC read hardening (founder defect #3) — regression tests:
/// - the Heart screen bounds its HR read: a wedged channel surfaces
///   a visible READ_TIMEOUT, never a permanent spinner (the bound
///   lives at the caller per the codebase's guard pattern — a
///   service-owned timer on every call fails this suite's widget
///   teardown wherever a fake/unmocked future legitimately pends);
/// - native exception class + message travel through the channel
///   error details into [HealthConnectService.lastReadErrorDetails];
/// - chunked reads return partial data + the partial error;
/// - a failed load never stamps HeartDataCache.lastSyncAt
///   ("Synced just now" over dead reads) and never wipes a cached
///   series;
/// - the grant-state probe: grants OK + probe SecurityException =
///   STALE_GRANT with plain recovery wording, and the connection is
///   NOT persisted;
/// - the Heart screen's persisted-connection fallback is
///   provisional: a failing read surfaces its error even over
///   cached data.

class MemorySecureStore implements SecureStore {
  final Map<String, String> _map = {};
  @override
  Future<String?> read(String key) async => _map[key];
  @override
  Future<void> write(String key, String value) async => _map[key] = value;
  @override
  Future<void> delete(String key) async => _map.remove(key);
}

const _channelName = HealthConnectService.channelName;

HealthConnectService serviceWith({
  required MemorySecureStore store,
  Future<dynamic> Function(MethodCall call)? handler,
  Duration? probeTimeoutOverride,
}) {
  final channel = MethodChannel(_channelName);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, handler);
  return HealthConnectService(
    channel: channel,
    store: store,
    probeTimeoutOverride: probeTimeoutOverride,
  );
}

String todayStr() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

int todayMs(int hour) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, hour).millisecondsSinceEpoch;
}

/// HC Grant Hardening — canned probe snapshots for the Heart
/// widget fakes below (the screen gates on probeAvailability()
/// now, not isConnected()): a full grant for the "connected"
/// fakes, an empty grant for the disconnected fake.
HcAvailability fullGrantSnapshot() => HcAvailability(
      serviceAvailable: true,
      grantedPermissions: HealthConnectService.requiredPermissions,
      bridgeErrorCode: null,
      stepsProbe: null,
      persistedConnected: true,
    );

HcAvailability emptyGrantSnapshot() => const HcAvailability(
      serviceAvailable: true,
      grantedPermissions: {},
      bridgeErrorCode: null,
      stepsProbe: null,
      persistedConnected: false,
    );

/// Fake service for the J4 partial-copy widget test: returns real
/// samples and records a partial (some chunks failed).
class PartialFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() async => true;

  @override
  Future<HcAvailability> probeAvailability() async => fullGrantSnapshot();

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    lastPartialErrorCode = 'HR_SAMPLES_PARTIAL';
    lastReadErrorDetails = 'IllegalStateException';
    return [HrSample(timeMs: todayMs(8), bpm: 80)];
  }

  /// Intraday heart-read fix (Dec 4, 2026): the screen reads
  /// through the chunked day-reader over the RANGE path — the
  /// first window partials (and its halves), every other window
  /// lands clean, so the day finalizes partial WITH the sample.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    final now = DateTime.now();
    final dayStart =
        DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    if (startMs >= dayStart &&
        endMs <= dayStart + const Duration(hours: 2).inMilliseconds) {
      return const HcReadOutcome(
        value: <HrSample>[],
        errorDetails: 'IllegalStateException',
        partialCode: 'HR_SAMPLES_RANGE_PARTIAL',
      );
    }
    final sample = HrSample(timeMs: todayMs(8), bpm: 80);
    return HcReadOutcome(
      value: (sample.timeMs >= startMs && sample.timeMs < endMs)
          ? [sample]
          : const [],
    );
  }
}

/// Fake service for the B-01 widget test: the HR read is PARTIAL
/// (some chunks failed) and returns NO samples at all — the exact
/// shape that used to wipe the cached series for the date.
class PartialEmptyFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() async => true;

  @override
  Future<HcAvailability> probeAvailability() async => fullGrantSnapshot();

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    lastPartialErrorCode = 'HR_SAMPLES_PARTIAL';
    lastReadErrorDetails = 'IllegalStateException';
    return const [];
  }

  /// Intraday heart-read fix: every window (and half) on the
  /// range path partial-empties too — the day finalizes
  /// partial-empty with zero samples, the B-01 shape.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
          {required int startMs, required int endMs}) async =>
      const HcReadOutcome(
        value: <HrSample>[],
        errorDetails: 'IllegalStateException',
        partialCode: 'HR_SAMPLES_RANGE_PARTIAL',
      );
}

/// Fake HC for the queries-level partial test (F2): sleep history
/// returns rows AND records a partial.
class PartialQueriesFakeHc extends HealthConnectService {
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    lastPartialErrorCode = 'SLEEP_HISTORY_PARTIAL';
    lastReadErrorDetails = 'IOException';
    final now = DateTime.now();
    final y =
        calendarDaysBefore(DateTime(now.year, now.month, now.day), 1);
    final ds = '${y.year.toString().padLeft(4, '0')}-'
        '${y.month.toString().padLeft(2, '0')}-'
        '${y.day.toString().padLeft(2, '0')}';
    return [(date: ds, mins: 420, deep: 60)];
  }
}

/// Fake service whose HR read NEVER returns — the defect #3 wedge.
class WedgedFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() async => true;

  @override
  Future<HcAvailability> probeAvailability() async => fullGrantSnapshot();

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) =>
      Completer<List<HrSample>>().future;

  /// Intraday heart-read fix: the screen's chunked reader
  /// consumes the range path — it wedges the same way, and the
  /// reader's per-window timeouts are what resolve the load.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
          {required int startMs, required int endMs}) =>
      Completer<HcReadOutcome<List<HrSample>>>().future;
}

/// Fake service whose connection check NEVER returns — the stalled
/// Health Connect platform call behind the missing date pill
/// (production VC 10097: no pill, no load, all "--").
class PendingCheckFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() => Completer<bool>().future;

  // HC Grant Hardening — the bounded check is the probe now:
  // it stalls the same way.
  @override
  Future<HcAvailability> probeAvailability() =>
      Completer<HcAvailability>().future;
}

/// Fake service that reports disconnected.
class DisconnectedFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() async => false;

  @override
  Future<HcAvailability> probeAvailability() async => emptyGrantSnapshot();
}

/// Fake service whose connection check stalls forever, but whose
/// persisted state says connected and whose HR read returns promptly:
/// once the check is bounded, the timeout must settle the screen into
/// the persisted-fallback state (connected body + refresh affordance).
class StalledCheckFallbackFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() => Completer<bool>().future;

  // HC Grant Hardening — the probe stalls the same way; the
  // screen's bound turns it into the persisted fallback.
  @override
  Future<HcAvailability> probeAvailability() =>
      Completer<HcAvailability>().future;

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async =>
      [HrSample(timeMs: todayMs(8), bpm: 80)];

  /// Intraday heart-read fix: the load the fallback paints runs
  /// the chunked reader over the range path — the sample lands
  /// there, filtered to its window.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    final sample = HrSample(timeMs: todayMs(8), bpm: 80);
    return HcReadOutcome(
      value: (sample.timeMs >= startMs && sample.timeMs < endMs)
          ? [sample]
          : const [],
    );
  }
}

/// Fake service for the Heart screen provisional-fallback test: the
/// live check throws, persisted state says connected, and the read
/// fails with a recorded bridge error.
class ProvisionalFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() async =>
      throw const HealthConnectException('GRANTED_CHECK_FAILED', 'boom');

  // HC Grant Hardening — the probe carries the same failure;
  // the screen's catch-all turns it into the persisted fallback.
  @override
  Future<HcAvailability> probeAvailability() async =>
      throw const HealthConnectException('GRANTED_CHECK_FAILED', 'boom');

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    lastReadErrorCode = 'HR_SAMPLES_READ_FAILED';
    lastReadErrorDetails = 'IllegalStateException';
    return const [];
  }

  /// Intraday heart-read fix: the screen's load runs the chunked
  /// reader over the range path — every window fails there with
  /// the same code, so the day finalizes failed.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
          {required int startMs, required int endMs}) async =>
      const HcReadOutcome(
        value: <HrSample>[],
        errorCode: 'HR_SAMPLES_READ_FAILED',
        errorDetails: 'IllegalStateException',
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(_channelName), null);
  });

  group('exception details pass through (instrument, don\'t swallow)', () {
    test('HR read: code stays stable, details carry the exception', () async {
      final service = serviceWith(
        store: MemorySecureStore(),
        handler: (call) async => throw PlatformException(
          code: 'HR_SAMPLES_READ_FAILED',
          message: 'Could not read heart rate samples.',
          details: 'SecurityException',
        ),
      );
      final out = await service.readHeartRateSamples('2026-10-18');
      expect(out, isEmpty);
      expect(service.lastReadErrorCode, 'HR_SAMPLES_READ_FAILED');
      expect(service.lastReadErrorDetails,
          contains('SecurityException'));
    });

    test('sleep stages: PlatformException is recorded, not swallowed',
        () async {
      final service = serviceWith(
        store: MemorySecureStore(),
        handler: (call) async => throw PlatformException(
          code: 'SLEEP_STAGES_READ_FAILED',
          message: 'Could not read sleep stages.',
          details: 'IllegalStateException',
        ),
      );
      final out = await service.readSleepStages('2026-10-18');
      expect(out, isNull);
      expect(service.lastReadErrorCode, 'SLEEP_STAGES_READ_FAILED');
      expect(service.lastReadErrorDetails,
          contains('IllegalStateException'));
    });
  });

  group('chunk partial failure', () {
    test('HR: partial map returns samples + partial field set, failure code null', () async {
      final service = serviceWith(
        store: MemorySecureStore(),
        handler: (call) async => {
          'samples': [
            {'t': todayMs(8), 'bpm': 72},
          ],
          'partialError': 'IllegalStateException',
        },
      );
      final out = await service.readHeartRateSamples(todayStr());
      expect(out, hasLength(1));
      expect(out.single.bpm, 72);
      // Partial is NOT a failure (F2): separate field, failure code
      // stays null so union/callers never discard the data.
      expect(service.lastPartialErrorCode, 'HR_SAMPLES_PARTIAL');
      expect(service.lastReadErrorCode, isNull);
      expect(service.lastReadErrorDetails, contains('IllegalStateException'));
    });

    test('sleep history: partial map returns days + partial field set, failure code null',
        () async {
      final service = serviceWith(
        store: MemorySecureStore(),
        handler: (call) async => {
          'items': [
            // Session payload (Oct 28, 2026 bridge contract): one
            // 420-minute session ending 08:00 on the wake date,
            // with a 60-minute deep stage — unions to the totals
            // the old {mins: 420, deep: 60} shape carried.
            {
              'date': '2026-10-17',
              'startMs': DateTime(2026, 10, 17, 1, 0)
                  .millisecondsSinceEpoch,
              'endMs':
                  DateTime(2026, 10, 17, 8, 0).millisecondsSinceEpoch,
              'awake': <List<int>>[],
              'deep': [
                [
                  DateTime(2026, 10, 17, 2, 0).millisecondsSinceEpoch,
                  DateTime(2026, 10, 17, 3, 0).millisecondsSinceEpoch,
                ],
              ],
            },
          ],
          'partialError': 'IOException',
        },
      );
      final out = await service.readSleepHistory(30);
      expect(out, hasLength(1));
      expect(out.single.mins, 420);
      expect(service.lastPartialErrorCode, 'SLEEP_HISTORY_PARTIAL');
      expect(service.lastReadErrorCode, isNull);
    });

    test('HR: bare list (all chunks OK) leaves no error recorded', () async {
      final service = serviceWith(
        store: MemorySecureStore(),
        handler: (call) async => [
          {'t': todayMs(8), 'bpm': 72},
        ],
      );
      final out = await service.readHeartRateSamples(todayStr());
      expect(out, hasLength(1));
      expect(service.lastReadErrorCode, isNull);
      expect(service.lastPartialErrorCode, isNull);
    });
  });

  group('grant-state probe', () {
    test('probe: SecurityException details → securityFailure', () async {
      final service = serviceWith(
        store: MemorySecureStore(),
        handler: (call) async => throw PlatformException(
          code: 'PROBE_READ_FAILED',
          message: 'Probe read failed.',
          details: 'SecurityException',
        ),
      );
      expect(await service.probeReadAccess(),
          HcReadProbeOutcome.securityFailure);
    });

    test('probe: other failure → failed (never a stale verdict)', () async {
      final service = serviceWith(
        store: MemorySecureStore(),
        handler: (call) async => throw PlatformException(
          code: 'PROBE_READ_FAILED',
          message: 'Probe read failed.',
          details: 'IOException',
        ),
      );
      expect(await service.probeReadAccess(), HcReadProbeOutcome.failed);
    });

    test('requestPermissions: full grant + probe SecurityException → '
        'STALE_GRANT, connection NOT persisted', () async {
      final store = MemorySecureStore();
      final granted = HealthConnectService.requiredPermissions.toList();
      final service = serviceWith(
        store: store,
        handler: (call) async {
          if (call.method == 'requestPermissions') return granted;
          if (call.method == 'probeReadAccess') {
            throw PlatformException(
              code: 'PROBE_READ_FAILED',
              message: 'Probe read failed.',
              details: 'SecurityException',
            );
          }
          return null;
        },
      );
      await expectLater(
        service.requestPermissions(),
        throwsA(isA<HealthConnectException>()
            .having((e) => e.code, 'code', HealthConnectService.staleGrantCode)
            // Juno item 5 (HC connection-honesty): the thrown message
            // IS the ruled staleGrantMessage, byte-exact.
            .having(
                (e) => e.message,
                'message',
                'Tabs is disconnected from Health Connect. Health Connect '
                    'lists Tabs as having permission, but a test read was '
                    'blocked. This sometimes happens after an app update or '
                    'reinstall. To fix it, open Health Connect, tap App '
                    'permissions, tap Tabs, then tap Remove access. Return '
                    'here and connect again.')),
      );
      // A blocked grant must never be stored as a healthy connection.
      expect(await store.read('hc_granted_permissions'), isNull);
      expect(await service.hasPersistedConnection(), isFalse);
    });

    test('requestPermissions: full grant + probe OK → granted + persisted',
        () async {
      final store = MemorySecureStore();
      final granted = HealthConnectService.requiredPermissions.toList();
      final service = serviceWith(
        store: store,
        handler: (call) async {
          if (call.method == 'requestPermissions') return granted;
          if (call.method == 'probeReadAccess') return true;
          return null;
        },
      );
      final result = await service.requestPermissions();
      expect(result, containsAll(HealthConnectService.requiredPermissions));
      expect(await service.hasPersistedConnection(), isTrue);
    });

    test('F1(i): probe hangs → requestPermissions still returns + persists '
        '(probe is internally timeout-bounded, expiry is soft)', () async {
      final store = MemorySecureStore();
      final granted = HealthConnectService.requiredPermissions.toList();
      final service = serviceWith(
        store: store,
        probeTimeoutOverride: const Duration(milliseconds: 50),
        handler: (call) {
          if (call.method == 'requestPermissions') {
            return Future.value(granted);
          }
          if (call.method == 'probeReadAccess') {
            return Completer<dynamic>().future; // never returns
          }
          return Future.value(null);
        },
      );
      final result = await service.requestPermissions();
      expect(result, containsAll(HealthConnectService.requiredPermissions));
      expect(await service.hasPersistedConnection(), isTrue);
      expect(await service.probeReadAccess(), HcReadProbeOutcome.timedOut);
    });

    test('F1(ii): non-security probe failure at requestPermissions still '
        'persists', () async {
      final store = MemorySecureStore();
      final granted = HealthConnectService.requiredPermissions.toList();
      final service = serviceWith(
        store: store,
        handler: (call) async {
          if (call.method == 'requestPermissions') return granted;
          if (call.method == 'probeReadAccess') {
            throw PlatformException(
              code: 'PROBE_READ_FAILED',
              message: 'Probe read failed.',
              details: 'IOException',
            );
          }
          return null;
        },
      );
      final result = await service.requestPermissions();
      expect(result, containsAll(HealthConnectService.requiredPermissions));
      expect(await service.hasPersistedConnection(), isTrue);
    });

    test('J3: getStatus full grants + probe SecurityException → STALE_GRANT, '
        'not persisted', () async {
      final store = MemorySecureStore();
      final granted = HealthConnectService.requiredPermissions.toList();
      final service = serviceWith(
        store: store,
        handler: (call) async {
          if (call.method == 'isAvailable') return true;
          if (call.method == 'getGrantedPermissions') return granted;
          if (call.method == 'probeReadAccess') {
            throw PlatformException(
              code: 'PROBE_READ_FAILED',
              message: 'Probe read failed.',
              details: 'SecurityException',
            );
          }
          return null;
        },
      );
      await expectLater(
        service.getStatus(),
        throwsA(isA<HealthConnectException>()
            .having((e) => e.code, 'code', HealthConnectService.staleGrantCode)),
      );
      expect(await store.read('hc_granted_permissions'), isNull);
    });

    test('J3: getStatus full grants + probe OK → connected + persisted',
        () async {
      final store = MemorySecureStore();
      final granted = HealthConnectService.requiredPermissions.toList();
      final service = serviceWith(
        store: store,
        handler: (call) async {
          if (call.method == 'isAvailable') return true;
          if (call.method == 'getGrantedPermissions') return granted;
          if (call.method == 'probeReadAccess') return true;
          return null;
        },
      );
      expect(await service.getStatus(), HealthConnectStatus.connected);
      expect(await service.hasPersistedConnection(), isTrue);
    });
  });

  group('queries-level partial handling (F2)', () {
    test('partial sleep history: rows processed, metric NOT failed, '
        'partialMetrics carries sleep', () async {
      final values = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => values[k],
        write: (k, v) async => values[k] = v,
        delete: (k) async => values.remove(k),
      );
      store.debugReset();
      final queries =
          HealthHistoryQueries(hc: PartialQueriesFakeHc(), store: store);
      final union =
          await queries.loadDays(7, metrics: {HistoryMetric.sleep});
      expect(union.failedMetrics, isEmpty);
      expect(union.partialMetrics, contains(HistoryMetric.sleep));
      expect(union.sleepMinutes.values, contains(420));
      expect(union.deepSleepMinutes.values, contains(60));
    });
  });

  group('HeartDataCache sync honesty', () {
    setUp(() {
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
    });

    test('failed apply on a fresh cache does NOT stamp lastSyncAt', () {
      HeartDataCache.instance.apply('2026-10-18', const [],
          ownerEmail: 'a@b.c', succeeded: false);
      expect(HeartDataCache.instance.lastSyncAt, isNull);
    });

    test('failed apply keeps the prior series and the prior sync time',
        () {
      final t0 = DateTime(2026, 10, 18, 9);
      HeartDataCache.instance.apply(
          '2026-10-18', [HrSample(timeMs: todayMs(8), bpm: 80)],
          now: t0, ownerEmail: 'a@b.c');
      expect(HeartDataCache.instance.lastSyncAt, t0);
      final data = HeartDataCache.instance.apply('2026-10-18', const [],
          now: DateTime(2026, 10, 18, 10),
          ownerEmail: 'a@b.c',
          succeeded: false);
      expect(HeartDataCache.instance.lastSyncAt, t0);
      expect(data.samples, hasLength(1));
      expect(
          HeartDataCache.instance.snapshot('2026-10-18')?.samples,
          hasLength(1));
    });

    test('F9: failed apply on a cold date touches no cache state — '
        'snapshot stays null and persist() writes nothing', () async {
      final data = HeartDataCache.instance.apply('2026-10-18', const [],
          ownerEmail: 'a@b.c', succeeded: false);
      expect(data.samples, isEmpty);
      expect(HeartDataCache.instance.snapshot('2026-10-18'), isNull);
      expect(HeartDataCache.instance.hasDate('2026-10-18'), isFalse);
      expect(HeartDataCache.instance.lastSyncAt, isNull);
    });

    test('B-01: an empty apply does NOT wipe a cached non-empty series '
        'or re-stamp freshness', () {
      final t0 = DateTime(2026, 10, 18, 9);
      HeartDataCache.instance.apply(
          '2026-10-18', [HrSample(timeMs: todayMs(8), bpm: 80)],
          now: t0, ownerEmail: 'a@b.c');
      expect(HeartDataCache.instance.lastSyncAt, t0);
      expect(HeartDataCache.instance.isFresh('2026-10-18', now: t0),
          isTrue);
      // An empty series (e.g. a partial read that collected no
      // samples, passed on by ANY apply caller) carries no evidence
      // the day's data is gone: the cached series must survive and
      // the freshness stamp must stay at the real load's time.
      final data = HeartDataCache.instance.apply('2026-10-18', const [],
          now: DateTime(2026, 10, 18, 10), ownerEmail: 'a@b.c');
      expect(data.samples, hasLength(1));
      expect(
          HeartDataCache.instance.snapshot('2026-10-18')?.samples,
          hasLength(1));
      expect(HeartDataCache.instance.lastSyncAt, t0);
    });

    test('successful apply stamps lastSyncAt (unchanged behavior)', () {
      final t0 = DateTime(2026, 10, 18, 9);
      HeartDataCache.instance.apply(
          '2026-10-18', [HrSample(timeMs: todayMs(8), bpm: 80)],
          now: t0, ownerEmail: 'a@b.c');
      expect(HeartDataCache.instance.lastSyncAt, t0);
    });
  });

  group('Heart screen hardening', () {
    testWidgets(
        'J4: partial read shows the partial sentence, not a total '
        'failure, and still stamps the sync', (tester) async {
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: PartialFakeHc(),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pumpAndSettle();
      // Juno Ruling 2 (Dec 4, 2026): the ruled replacement
      // partial sentence.
      expect(find.text(heartPartialMessage), findsOneWidget);
      expect(
        find.textContaining("Some of this day's heart data is missing."),
        findsOneWidget,
      );
      expect(HeartDataCache.instance.lastSyncAt, isNotNull);
    });

    testWidgets(
        'wedged HR read → READ_TIMEOUT surfaces, spinner does not '
        'wedge forever, no sync stamped', (tester) async {
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: WedgedFakeHc(),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pump();
      // The reads never return; the chunked reader resolves the
      // load through its per-window timeouts (24 windows x
      // (30 s + two 30 s halves) = 2160 s of fake time — today
      // runs to completion at 1-hour slicing and the window
      // timeout is aligned past the native deadline, both
      // Dec 8, 2026) — elapse past the whole cascade.
      await tester.pump(const Duration(seconds: 2200));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not read heart rate data.'),
          findsOneWidget);
      expect(find.text('Updating sync data...'), findsNothing);
      expect(HeartDataCache.instance.lastSyncAt, isNull);
    });

    setUp(() {
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
    });

    testWidgets(
        'live check throws → persisted fallback paints, but the failing '
        'read error surfaces over cached data and no sync is stamped',
        (tester) async {
      // Pre-seed the cache with a successful earlier load for today.
      final seededAt = DateTime.now().subtract(const Duration(hours: 2));
      HeartDataCache.instance.apply(
        todayStr(),
        [HrSample(timeMs: todayMs(8), bpm: 80)],
        now: seededAt,
        ownerEmail: 'a@b.c',
      );
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: ProvisionalFakeHc(),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pumpAndSettle();
      // The error is visible even though cached data is on screen.
      expect(
        find.textContaining('Could not read heart rate data.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Could not read heart rate data.'),
        findsOneWidget,
      );
      // And the failed load did not re-stamp the sync time.
      expect(HeartDataCache.instance.lastSyncAt, seededAt);
    });

    testWidgets(
        'B-01: partial read with EMPTY samples does not overwrite the '
        'cached series (memory or disk), does not re-stamp freshness, '
        'and the partial banner still shows', (tester) async {
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
      // Pre-seed + persist a real series for today.
      final seededAt = DateTime.now().subtract(const Duration(hours: 2));
      HeartDataCache.instance.apply(
        todayStr(),
        [HrSample(timeMs: todayMs(8), bpm: 80)],
        now: seededAt,
        ownerEmail: 'a@b.c',
      );
      await HeartDataCache.instance.persist();
      final seededBlob = store[HeartDataCache.storageKeyFor('a@b.c')];
      expect(seededBlob, contains('"bpm":80'));

      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: PartialEmptyFakeHc(),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pumpAndSettle();
      // The partial banner shows (its copy is the Juno Ruling 2
      // replacement string since Dec 4, 2026; the B-01 behavior
      // it rides on is unchanged).
      expect(find.text(heartPartialMessage), findsOneWidget);
      // Memory: the cached series survives the partial-empty read.
      expect(
          HeartDataCache.instance.snapshot(todayStr())?.samples,
          hasLength(1));
      // Freshness: no re-stamp — the sync time is still the seeded
      // load's, not "just now".
      expect(HeartDataCache.instance.lastSyncAt, seededAt);
      // Disk: the persisted blob still holds the real series.
      expect(store[HeartDataCache.storageKeyFor('a@b.c')], seededBlob);
      expect(store[HeartDataCache.storageKeyFor('a@b.c')], contains('"bpm":80'));
    });
  });

  group('Heart day picker availability (fix/heart-day-picker)', () {
    setUp(() {
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
    });

    // The date pill is identified by its label ("Today" for the
    // default selected date) plus its chevron glyph.
    Finder datePill() => find.ancestor(
          of: find.text('Today'),
          matching: find.byType(InkWell),
        );

    testWidgets(
        '(a) date pill renders while the connection check is still '
        'pending', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: PendingCheckFakeHc(),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pump();
      // The check has not landed, yet the pill is on screen (its
      // onTap opens the date picker).
      expect(datePill(), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);
      // The refresh button stays gated on a landed "connected"
      // verdict, exactly as before.
      expect(find.byIcon(Icons.refresh), findsNothing);
      // Drain the bound's timer so the test leaves nothing pending:
      // the check settles into the fallback, which (unknown probe)
      // paints the connected body and attempts the load — its
      // unmocked channel reads never answer, so the chunked
      // reader cascades out through its per-window timeouts
      // (2160 s of fake time since Dec 8, 2026) before the test
      // ends. The pill survives all of it.
      await tester.pump(HealthConnectService.readTimeout +
          const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 2200));
      await tester.pump();
      expect(datePill(), findsOneWidget);
    });

    testWidgets('(b) date pill renders when disconnected',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: DisconnectedFakeHc(),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pumpAndSettle();
      // Disconnected body paints…
      expect(find.text('Connect Vital Signs'), findsOneWidget);
      // …and the pill is still in the AppBar.
      expect(datePill(), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);
      expect(find.byIcon(Icons.refresh), findsNothing);
    });

    testWidgets(
        '(c) stalled isConnected settles via the timeout into the '
        'persisted-fallback state — no perpetual pending',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: StalledCheckFallbackFakeHc(),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pump();
      // Still pending: no refresh affordance yet.
      expect(find.byIcon(Icons.refresh), findsNothing);
      // Elapse past the shared 30s read bound (fake async — no real
      // waiting): the TimeoutException lands in the existing catch,
      // the persisted fallback (true) paints the connected layout,
      // and the load runs.
      await tester.pump(HealthConnectService.readTimeout +
          const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.refresh), findsOneWidget);
      expect(datePill(), findsOneWidget);
      expect(find.text('Connect Vital Signs'), findsNothing);
      expect(HeartDataCache.instance.lastSyncAt, isNotNull);
    });
  });
}
