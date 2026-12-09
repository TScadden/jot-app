import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';
import 'test_helpers.dart';

/// Heart screen fix (Dec 2, 2026) — the gate-catch tests from
/// ACCEPTANCE.md (T1–T5). The convicted paths depended on real
/// persisted storage contents, the native permission array, and
/// probe failure under load — none of which the mocked-channel
/// suite exercised. These tests pin exactly those seams:
/// T1 the three permission sources can never drift apart again;
/// T2 an unknown probe attempts the load and never paints the
/// Connect view, while a verified-missing HR still does;
/// T3 the persisted fallback judges against the requestable set;
/// T4 the day read runs through the chunked range reader
/// (intraday heart-read fix, Dec 4, 2026: the F4 full-day range
/// retry is retired for the Heart screen path — the reader's
/// per-window retry replaces it);
/// T5 (data half) stored spike events survive fromStoredSummary.

class _FakeKv {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _FakeSecureStore implements SecureStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

int _msOn(DateTime day, int hour, [int minute = 0]) =>
    DateTime(day.year, day.month, day.day, hour, minute)
        .millisecondsSinceEpoch;

/// A small plausible day: resting samples plus one spike.
List<HrSample> _daySamples(DateTime day) => [
      HrSample(timeMs: _msOn(day, 8), bpm: 62),
      HrSample(timeMs: _msOn(day, 9), bpm: 108),
      HrSample(timeMs: _msOn(day, 10), bpm: 64),
    ];

/// Scripted HC fake for the gate/read tests.
class _GateHc extends HealthConnectService {
  _GateHc({
    required this.snapshot,
    this.persisted = false,
    this.onRange,
    this.onRequest,
  });

  final HcAvailability snapshot;
  final bool persisted;
  final Future<HcReadOutcome<List<HrSample>>> Function(
      int startMs, int endMs)? onRange;
  final Future<Set<String>> Function()? onRequest;

  final List<String> readDates = [];
  final List<(int, int)> rangeArgs = [];

  @override
  Future<HcAvailability> probeAvailability() async => snapshot;

  @override
  Future<bool> hasPersistedConnection() async => persisted;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHeartRateSamplesWithOutcome(
      String dateStr) async {
    // Recorded so tests can prove the Heart screen's load no
    // longer touches the single-day read at all (Dec 4, 2026).
    readDates.add(dateStr);
    return const HcReadOutcome(value: <HrSample>[]);
  }

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    rangeArgs.add((startMs, endMs));
    final f = onRange;
    if (f != null) return f(startMs, endMs);
    return const HcReadOutcome(value: <HrSample>[]);
  }

  @override
  Future<Set<String>> requestPermissions() async {
    final f = onRequest;
    if (f != null) return f();
    return const {};
  }
}

const _fullGrantSnapshot = HcAvailability(
  serviceAvailable: true,
  grantedPermissions: HealthConnectService.requiredPermissions,
  bridgeErrorCode: null,
  stepsProbe: null,
  persistedConnected: true,
);

Future<HealthHistoryStore> _seededStore(
    _FakeKv kv, List<DailyBiometrics> rows) async {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: kv.read, write: kv.write, delete: kv.delete);
  await store.mergeRefresh(rows);
  store.bindToAccount('a@b.c');
  return store;
}

String _packageRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    if (File('${dir.path}/android/app/src/main/AndroidManifest.xml')
            .existsSync() &&
        File('${dir.path}/pubspec.yaml').existsSync()) {
      return dir.path;
    }
    dir = dir.parent;
  }
  return Directory.current.path;
}

void main() {
  group('T1 — permission-set consistency (static)', () {
    test('every required permission is requestable or named '
        'non-requestable; the constant names nothing else', () {
      final root = _packageRoot();
      final manifest =
          File('$root/android/app/src/main/AndroidManifest.xml')
              .readAsStringSync();
      final arrayXml = File(
              '$root/android/app/src/main/res/values/health_permissions.xml')
          .readAsStringSync();
      final arrayItems = RegExp(r'<item>(android\.permission\.health\.[A-Z_]+)</item>')
          .allMatches(arrayXml)
          .map((m) => m.group(1)!)
          .toSet();

      for (final p in HealthConnectService.requiredPermissions) {
        expect(manifest.contains('android:name="$p"'), isTrue,
            reason: '$p is required but missing from AndroidManifest');
        expect(
          arrayItems.contains(p) ||
              HealthConnectService.nonRequestablePermissions.contains(p),
          isTrue,
          reason: '$p is neither in the requestable array nor named '
              'in nonRequestablePermissions — the three sets drifted',
        );
      }
      for (final p in HealthConnectService.nonRequestablePermissions) {
        expect(HealthConnectService.requiredPermissions.contains(p),
            isTrue,
            reason: '$p is named non-requestable but not required');
        expect(arrayItems.contains(p), isFalse,
            reason: '$p entered the requestable array — remove it '
                'from nonRequestablePermissions');
        expect(manifest.contains('android:name="$p"'), isTrue,
            reason: '$p is named non-requestable but not declared');
      }
      expect(
        HealthConnectService.requestableRequiredPermissions,
        HealthConnectService.requiredPermissions
            .difference(HealthConnectService.nonRequestablePermissions),
      );
    });
  });

  group('T3 — hasPersistedConnection judges the requestable set', () {
    test('requestable-complete persisted set reads true; empty and '
        'partial read false', () async {
      final store = _FakeSecureStore();
      final svc = HealthConnectService(store: store);
      expect(await svc.hasPersistedConnection(), isFalse);

      // The set a real grant actually persists: every requestable
      // permission, WITHOUT the non-requestable history permission
      // (the pre-fix check demanded it and read false here).
      store.values['hc_granted_permissions'] =
          HealthConnectService.requestableRequiredPermissions.join(',');
      expect(await svc.hasPersistedConnection(), isTrue);

      store.values['hc_granted_permissions'] =
          HealthConnectService.requiredPermissions.join(',');
      expect(await svc.hasPersistedConnection(), isTrue);

      store.values['hc_granted_permissions'] =
          'android.permission.health.READ_HEART_RATE';
      expect(await svc.hasPersistedConnection(), isFalse);
    });
  });

  group('Heart gate + read (widget)', () {
    late _FakeKv cacheKv;

    setUp(() {
      cacheKv = _FakeKv();
      HeartDataCache.instance.debugReset();
      HeartDataCache.instance.debugSetStore(
        read: cacheKv.read,
        write: cacheKv.write,
        delete: cacheKv.delete,
      );
    });

    tearDown(() {
      HeartDataCache.instance.debugReset();
    });

    Future<void> pumpHeart(
      WidgetTester tester, {
      required HealthConnectService hc,
      required HealthHistoryStore store,
      required DateTime initialDate,
    }) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: hc,
          cache: HeartDataCache.instance,
          historyStore: store,
          seriesStore: HeartDaySeriesStore.testInstance()
            ..debugSetIO(
              readDay: (_) async => null,
              writeDay: (_, _) async {},
              deleteDay: (_) async {},
              readIndex: () async => null,
              writeIndex: (_) async {},
            ),
          detailStore: HeartDayDetailStore.testInstance()
            ..debugSetIO(
              readDay: (_) async => null,
              writeDay: (_, _) async {},
              deleteDay: (_) async {},
              readIndex: () async => null,
              writeIndex: (_) async {},
            ),
          initialDate: initialDate,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets(
        'T2a: unknown probe + empty persisted set attempts the load '
        'and never paints the Connect view', (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _GateHc(
        snapshot: const HcAvailability(
          serviceAvailable: false,
          grantedPermissions: null,
          bridgeErrorCode: 'TEST_BRIDGE_ERROR',
          stepsProbe: null,
          persistedConnected: false,
        ),
        persisted: false,
        onRange: (startMs, endMs) async => HcReadOutcome(
          value: _daySamples(today)
              .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
              .toList(),
        ),
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);

      // The load was attempted (the chunked reader's window
      // calls cover the day, starting at local midnight).
      expect(hc.rangeArgs, isNotEmpty);
      expect(hc.rangeArgs.first.$1,
          DateTime(today.year, today.month, today.day)
              .millisecondsSinceEpoch);
      expect(find.text('Connect Vital Signs'), findsNothing);
      expect(find.text('Link Health Connect'), findsNothing);
      expect(find.text('Peak 108 bpm'), findsOneWidget);
    });

    testWidgets(
        'T2b: verified-missing HR paints the Connect view (persisted '
        'hint cannot override a known verdict); CTA label is white',
        (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _GateHc(
        snapshot: const HcAvailability(
          serviceAvailable: true,
          grantedPermissions: <String>{},
          bridgeErrorCode: null,
          stepsProbe: null,
          persistedConnected: true,
        ),
        persisted: true,
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);

      expect(find.text('Connect Vital Signs'), findsOneWidget);
      final label = find.text('Link Health Connect');
      expect(label, findsOneWidget);
      expect(hc.readDates, isEmpty);
      final textWidget = tester.widget<Text>(label);
      expect(textWidget.style?.color, Colors.white,
          reason: 'large bold primary button labels keep white '
              '(founder exception in the onPrimary token doc)');
    });

    testWidgets(
        'F3: a non-HealthConnectException from the permission '
        'request un-wedges the button and surfaces the error line',
        (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _GateHc(
        snapshot: const HcAvailability(
          serviceAvailable: true,
          grantedPermissions: <String>{},
          bridgeErrorCode: null,
          stepsProbe: null,
          persistedConnected: false,
        ),
        onRequest: () async => throw StateError('platform surprise'),
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.tap(find.text('Link Health Connect'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // MF-3 disclosure precedes the system UI.
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Health Connect request failed.'), findsOneWidget);
      // The label is back — the busy spinner did not strand.
      expect(find.text('Link Health Connect'), findsOneWidget);
    });

    testWidgets(
        'T4a (Dec 4, 2026 shape): the day read runs through the '
        'chunked range reader — 24 windows over the exact local '
        'day — and renders', (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _GateHc(
        snapshot: _fullGrantSnapshot,
        onRange: (startMs, endMs) async => HcReadOutcome(
          value: _daySamples(today)
              .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
              .toList(),
        ),
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);

      // The single-day read is no longer this path's read at
      // all (the F4 retry is retired with it): the day arrived
      // as 24 sequential 1-hour windows covering exactly the
      // local day [midnight, next midnight). Today slices at
      // one hour because its load runs to completion since
      // the Dec 8, 2026 today-truncation fix — the same
      // slicing past-day completion reads have used since
      // Diagnosis 2 (cf. T4c's 72 calls).
      expect(hc.readDates, isEmpty);
      expect(hc.rangeArgs, hasLength(24));
      final dayStart = DateTime(today.year, today.month, today.day);
      final dayEnd = DateTime(today.year, today.month, today.day + 1);
      expect(hc.rangeArgs.first,
          (dayStart.millisecondsSinceEpoch,
              dayStart.millisecondsSinceEpoch +
                  const Duration(hours: 1).inMilliseconds));
      expect(hc.rangeArgs.last.$2, dayEnd.millisecondsSinceEpoch);
      expect(find.text(heartChartSummaryOnlyMessage), findsNothing);
      expect(find.text('Peak 108 bpm'), findsOneWidget);
    });

    testWidgets(
        'T4b (Dec 4, 2026 shape): a partial-empty window is '
        'retried as halves, the day finalizes partial, and the '
        'landed windows render with the partial banner',
        (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final dayStart = DateTime(today.year, today.month, today.day);
      final hc = _GateHc(
        snapshot: _fullGrantSnapshot,
        onRange: (startMs, endMs) async {
          // The 00:00–02:00 window (and both its halves)
          // partial-empty; every other window lands its samples.
          if (startMs < _msOn(today, 2) &&
              endMs > dayStart.millisecondsSinceEpoch &&
              startMs >= dayStart.millisecondsSinceEpoch &&
              endMs <= _msOn(today, 2)) {
            return const HcReadOutcome(
              value: <HrSample>[],
              errorDetails: 'IllegalStateException',
              partialCode: 'HR_SAMPLES_RANGE_PARTIAL',
            );
          }
          return HcReadOutcome(
            value: _daySamples(today)
                .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
                .toList(),
          );
        },
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);

      expect(find.text('Peak 108 bpm'), findsOneWidget);
      expect(find.text(heartPartialMessage), findsOneWidget);
    });

    testWidgets(
        'T4c (Dec 4, 2026 shape): every window failing — the '
        'stored summary-only state stands exactly as before',
        (tester) async {
      final yesterday = calendarDaysBefore(DateTime.now(), 1);
      final store = await _seededStore(_FakeKv(), [
        DailyBiometrics(
          date: _ds(yesterday),
          restingHrBpm: 58,
          spikeCount: 24,
          maxHrBpm: 151,
          minutesOver100: 62,
          minutesOver120: 13,
        ),
      ]);
      final hc = _GateHc(
        snapshot: _fullGrantSnapshot,
        onRange: (startMs, endMs) async => const HcReadOutcome(
          value: <HrSample>[],
          errorCode: 'HR_SAMPLES_READ_FAILED',
        ),
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: yesterday);

      // Per-window retry replaced the single F4 retry: the
      // day's windows x (1 window call + 2 half calls).
      // Yesterday is a PAST day, so its read is a completion
      // read — Diagnosis 2 (Dec 7, 2026) slices those at one
      // hour: 24 windows x 3 calls = 72 calls (was 36 under
      // the 2-hour slicing). The state assertions below are
      // unchanged: every window failing with a definitive
      // error leaves the stored state exactly as before.
      expect(hc.rangeArgs, hasLength(72));
      expect(find.text(heartChartSummaryOnlyMessage), findsOneWidget);
      expect(find.text('24 significant spikes'), findsOneWidget);
    });

    testWidgets(
        'T4d (Dec 4, 2026 shape): an honestly empty day (no '
        'error, no partial) never pays for a retry — each window '
        'is read exactly once', (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _GateHc(
        snapshot: _fullGrantSnapshot,
        onRange: (startMs, endMs) async =>
            const HcReadOutcome(value: <HrSample>[]),
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);

      // 24 windows (today's completion slicing, Dec 8, 2026),
      // each read exactly once — a clean empty outcome never
      // retries.
      expect(hc.rangeArgs, hasLength(24));
      expect(find.text(heartNoReadingsTitle), findsOneWidget);
    });
  });

  group('F5 — stored spike events survive fromStoredSummary', () {
    test('conversion: extent, jump vs resting baseline floored at '
        '0, STORED ORDER PRESERVED VERBATIM (Juno F5 ruling §2 — '
        'no re-sort)', () {
      final day = HeartDayData.fromStoredSummary(
        spikeCount: 4,
        maxHrBpm: 150,
        restingHrBpm: 60,
        // Deliberately NOT peak-ordered, with an equal-peak pair:
        // the conversion must return the list exactly as stored.
        storedSpikeEvents: const [
          HrSpikeEvent(startMs: 1000000, peakBpm: 120, durationMinutes: 4),
          HrSpikeEvent(startMs: 2000000, peakBpm: 150, durationMinutes: 2),
          HrSpikeEvent(startMs: 3000000, peakBpm: 120, durationMinutes: 3),
          HrSpikeEvent(startMs: 4000000, peakBpm: 55, durationMinutes: 1),
        ],
      );

      expect(day.spikeEvents, hasLength(4));
      expect(day.spikeEvents.map((e) => e.peakBpm), [120, 150, 120, 55]);
      expect(day.spikeEvents.map((e) => e.startTimeMs),
          [1000000, 2000000, 3000000, 4000000]);
      final first = day.spikeEvents[0];
      expect(first.endTimeMs, 1000000 + 4 * 60000);
      expect(first.durationMins, 4);
      expect(first.jumpDelta, 60); // 120 − 60 resting
      expect(day.spikeEvents[3].jumpDelta, 0); // 55 < resting → floored
    });

    test('no stored events — the list stays empty, as before', () {
      final day = HeartDayData.fromStoredSummary(spikeCount: 0);
      expect(day.spikeEvents, isEmpty);
    });
  });

  group('T5 — Spike Review saved-events state (Juno F5 ruling)', () {
    Future<void> pumpReview(
      WidgetTester tester, {
      required HeartDayData day,
      List<HrSample> samples = const [],
    }) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartSpikeReviewScreen(
          samples: samples,
          dateStr: '2026-12-02',
          heartData: day,
        ),
      ));
      await tester.pump();
    }

    testWidgets(
        'founder case: events with a null count render the saved '
        'list — no count line, no headline, no §4 detail line',
        (tester) async {
      final day = HeartDayData.fromStoredSummary(
        spikeCount: null,
        maxHrBpm: 108,
        minutesOver100: 1,
        minutesOver120: 0,
        restingHrBpm: 61,
        storedSpikeEvents: const [
          HrSpikeEvent(startMs: 1000000, peakBpm: 108, durationMinutes: 3),
          HrSpikeEvent(startMs: 2000000, peakBpm: 102, durationMinutes: 2),
          HrSpikeEvent(startMs: 3000000, peakBpm: 100, durationMinutes: 1),
        ],
      );

      await pumpReview(tester, day: day);

      expect(find.text(spikeReviewSavedIntroPlural), findsOneWidget);
      expect(find.text(spikeReviewSavedEventsHeader), findsOneWidget);
      expect(find.text(spikeReviewDetailUnavailableLine), findsNothing);
      expect(find.textContaining('Spike count saved'), findsNothing);
      expect(
          find.textContaining('Significant Spikes Detected'), findsNothing);
      expect(find.text('Detected Events'), findsNothing);
      expect(find.text('108 bpm'), findsOneWidget);
      // Jump against the real stored resting value (108 − 61),
      // the same arithmetic the Heart card shows.
      expect(find.text('+47 jump'), findsOneWidget);
      expect(find.text('3m duration'), findsOneWidget);
    });

    testWidgets('events with a stored count > 0: the §4 count line '
        'renders byte-exact above the intro', (tester) async {
      final day = HeartDayData.fromStoredSummary(
        spikeCount: 24,
        maxHrBpm: 151,
        restingHrBpm: 58,
        storedSpikeEvents: const [
          HrSpikeEvent(startMs: 1000000, peakBpm: 151, durationMinutes: 6),
        ],
      );

      await pumpReview(tester, day: day);

      expect(find.text('Spike count saved for this day: 24'),
          findsOneWidget);
      expect(find.text(spikeReviewSavedIntroSingular), findsOneWidget);
      expect(find.text(spikeReviewSavedEventsHeader), findsOneWidget);
    });

    testWidgets('exactly one saved event uses the singular intro',
        (tester) async {
      final day = HeartDayData.fromStoredSummary(
        spikeCount: null,
        maxHrBpm: 130,
        restingHrBpm: 60,
        storedSpikeEvents: const [
          HrSpikeEvent(startMs: 1000000, peakBpm: 130, durationMinutes: 2),
        ],
      );

      await pumpReview(tester, day: day);

      expect(find.text(spikeReviewSavedIntroSingular), findsOneWidget);
      expect(find.text(spikeReviewSavedIntroPlural), findsNothing);
    });

    testWidgets('no stored resting value: the jump line is omitted '
        'entirely', (tester) async {
      final day = HeartDayData.fromStoredSummary(
        spikeCount: null,
        maxHrBpm: 140,
        restingHrBpm: null,
        storedSpikeEvents: const [
          HrSpikeEvent(startMs: 1000000, peakBpm: 140, durationMinutes: 2),
        ],
      );

      await pumpReview(tester, day: day);

      expect(find.text('140 bpm'), findsOneWidget);
      expect(find.textContaining('jump'), findsNothing);
    });

    testWidgets('no stored events: the §4 state is unchanged',
        (tester) async {
      final day = HeartDayData.fromStoredSummary(
        spikeCount: 24,
        maxHrBpm: 151,
        restingHrBpm: 58,
      );

      await pumpReview(tester, day: day);

      expect(find.text('Spike count saved for this day: 24'),
          findsOneWidget);
      expect(
          find.text(spikeReviewDetailUnavailableLine), findsOneWidget);
      expect(find.text(spikeReviewSavedEventsHeader), findsNothing);
      expect(find.text(spikeReviewSavedIntroPlural), findsNothing);
    });

    testWidgets('a live series governs: the saved list never '
        'renders on an examined day', (tester) async {
      final day = DateTime(2026, 12, 2);
      final samples = [
        HrSample(timeMs: _msOn(day, 8), bpm: 62),
        HrSample(timeMs: _msOn(day, 9), bpm: 121),
        HrSample(timeMs: _msOn(day, 10), bpm: 64),
      ];
      final liveDay = HeartDayData.fromSamples(samples);

      await pumpReview(tester, day: liveDay, samples: samples);

      expect(find.text('Detected Events'), findsOneWidget);
      expect(find.text(spikeReviewSavedEventsHeader), findsNothing);
      expect(find.text(spikeReviewSavedIntroPlural), findsNothing);
    });
  });
}
