import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';

import 'test_helpers.dart';

/// Heart store-first fix (Nov 24, 2026) — fail-first tests for the
/// proven diagnosis (~/workspace/build-heart-not-loading/DIAGNOSIS.md):
///
/// 1. A store row for a PAST date renders its summary with the
///    bridge read never completing (store-first render).
/// 2. A read timeout with stored data shows the stored data + the
///    Juno §1 stale state, not placeholders; with NO stored data it
///    shows the Juno §2 state and no placeholder data at all.
/// 3. A date switch during a pending load loads the picked date
///    with its own data (both load races fixed).
/// 4. Spike Review with an empty series + stored spikes shows the
///    stored count (Juno §4), never the all-clear; the all-clear
///    survives only for an examined day with 0 events.
/// 5. The service's outcome path is bounded inside the service,
///    and Home's cache write-through gate claims the HR read's
///    own outcome (a sibling read's slot writes cannot block it).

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

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

int _msOn(DateTime day, int hour, [int minute = 0]) =>
    DateTime(day.year, day.month, day.day, hour, minute)
        .millisecondsSinceEpoch;

/// HC fake whose HR read behavior is scripted per date.
class _ScriptedHc extends HealthConnectService {
  _ScriptedHc({required this.handler});

  /// Per-date read script; receives the date string.
  final Future<List<HrSample>> Function(String dateStr) handler;
  final List<String> readDates = [];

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

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) {
    readDates.add(dateStr);
    return handler(dateStr);
  }

  /// Vera Condition 2 discharge: the Heart screen now claims each
  /// load's outcome through the outcome variant, so the scripted
  /// fake scripts THAT method too — same per-date handler, wrapped
  /// as the read's own outcome (the handler sets no error/partial
  /// codes, so the outcome is the value alone).
  @override
  Future<HcReadOutcome<List<HrSample>>> readHeartRateSamplesWithOutcome(
      String dateStr) async {
    readDates.add(dateStr);
    return HcReadOutcome(value: await handler(dateStr));
  }

  /// Intraday heart-read fix (Dec 4, 2026): the Heart screen now
  /// reads through the chunked day-reader over the RANGE path —
  /// the same per-date handler scripts it, filtered to the
  /// call's window. The handler's future shape (never-completing,
  /// delayed, immediate) drives the reader's per-window timeout
  /// and retry exactly as it drove the single-day read before.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    final dateStr =
        _ds(DateTime.fromMillisecondsSinceEpoch(startMs));
    readDates.add(dateStr);
    final samples = await handler(dateStr);
    return HcReadOutcome(
      value: samples
          .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
          .toList(),
    );
  }
}

Future<HealthHistoryStore> _seededStore(
    _FakeKv kv, List<DailyBiometrics> rows) async {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: kv.read, write: kv.write, delete: kv.delete);
  await store.mergeRefresh(rows);
  // The screen warms the store with the session email; an unowned
  // populated store is fail-closed dropped on an owner-known warm,
  // so the seed binds the same account the screen carries.
  store.bindToAccount('a@b.c');
  return store;
}

/// A2 test health (Dec 2026): the pinned "now" for the three
/// date-picker tests (3, Condition 2, Condition 2 reverse). They pick
/// "yesterday"/"today" by day number in the DatePickerDialog grid; on
/// the real clock that broke on the 1st of a month (yesterday is not
/// in the visible month). Pinned mid-month by default; a clock-pinned
/// proof run can move the pin with
/// `--dart-define=A2_HEART_PIN=2026-12-01T02:00:00` (test-only).
DateTime _heartPin() {
  const pin = String.fromEnvironment('A2_HEART_PIN');
  return pin.isEmpty ? DateTime(2026, 11, 18, 10) : DateTime.parse(pin);
}

/// Taps [target]'s day cell in the open DatePickerDialog, which opened
/// on [shown]'s month: pages to the target's month first, so a "now"
/// on the 1st of a month (yesterday in the previous month) picks the
/// right date instead of a same-numbered cell in the wrong month.
Future<void> _tapPickerDay(
  WidgetTester tester, {
  required DateTime shown,
  required DateTime target,
}) async {
  final delta =
      (target.year - shown.year) * 12 + (target.month - shown.month);
  for (var i = 0; i < delta.abs(); i++) {
    await tester.tap(
        find.byTooltip(delta < 0 ? 'Previous month' : 'Next month'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
  await tester.tap(find.descendant(
    of: find.byType(DatePickerDialog),
    matching: find.text('${target.day}'),
  ));
}

void main() {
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
    DateTime Function()? now,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: HeartScreen(
        now: now,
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

  group('Heart store-first render', () {
    testWidgets(
        '1. past-date store row renders summary while the bridge '
        'read never completes', (tester) async {
      final yesterday = calendarDaysBefore(DateTime.now(), 1);
      final yStr = _ds(yesterday);
      final store = await _seededStore(_FakeKv(), [
        DailyBiometrics(
          date: yStr,
          restingHrBpm: 58,
          spikeCount: 24,
          maxHrBpm: 151,
          minutesOver100: 62,
          minutesOver120: 13,
        ),
      ]);
      final never = Completer<List<HrSample>>();
      final hc = _ScriptedHc(handler: (_) => never.future);

      await pumpHeart(tester, hc: hc, store: store, initialDate: yesterday);

      // The load is still in flight (spinner up, read never
      // answered) — and the stored day is already on screen.
      expect(find.text('Updating sync data...'), findsOneWidget);
      expect(find.text('24 significant spikes'), findsOneWidget);
      expect(find.text('Peak 151 bpm'), findsOneWidget);
      expect(find.text('151'), findsWidgets);
      expect(find.text(heartChartSummaryOnlyMessage), findsOneWidget);
      expect(hc.readDates, contains(yStr));

      // Drain the load's per-window timeout timers so the test
      // does not end with a pending timer: the chunked reader
      // resolves a never-answering day through its windows x
      // (30 s window + two 30 s halves) of fake time. This is
      // a PAST day, so its read is a completion read —
      // Diagnosis 2 (Dec 7, 2026) slices those at one hour,
      // and the window timeout is aligned past the native
      // deadline since Dec 8, 2026: 24 windows x 90 s =
      // 2160 s of fake time.
      await tester.pump(const Duration(seconds: 2200));
      await tester.pump();
    });

    testWidgets(
        '2a. read timeout with stored data: stored data + Juno §1 '
        'stale state, spinner cleared, heartRead diagnostic written',
        (tester) async {
      final today = DateTime.now();
      final tStr = _ds(today);
      final store = await _seededStore(_FakeKv(), [
        DailyBiometrics(
          date: tStr,
          restingHrBpm: 60,
          spikeCount: 3,
          maxHrBpm: 116,
          minutesOver100: 3,
          minutesOver120: 0,
        ),
      ]);
      final hc = _ScriptedHc(
        handler: (_) =>
            Future<List<HrSample>>.delayed(const Duration(seconds: 60),
                () => const <HrSample>[]),
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      expect(find.text('3 significant spikes'), findsOneWidget);

      // Advance past the chunked reader's per-window timeouts:
      // every window call is the fake's 60 s delayed read, so each
      // window times out at 30 s and its halves likewise — the
      // day resolves as READ_TIMEOUT after 24 x 90 s of fake
      // time (today runs to completion at 1-hour slicing with
      // the aligned window timeout, Dec 8, 2026), exactly the
      // semantics asserted below.
      await tester.pump(const Duration(seconds: 2200));
      await tester.pump();
      await tester.pump();

      expect(find.text('Updating sync data...'), findsNothing);
      expect(find.text(heartStaleDataMessage), findsOneWidget);
      // Stored data stays on screen.
      expect(find.text('3 significant spikes'), findsOneWidget);
      expect(find.text('Peak 116 bpm'), findsOneWidget);
      // The read-error line is above the fold now (same body).
      expect(find.text('Could not read heart rate data.'), findsOneWidget);
      // The Heart read's own outcome is in the capture diagnostics.
      final diag = store.lastCaptureDiagnostics['heartRead'];
      expect(diag, isNotNull);
      expect(diag!.errorCode, 'READ_TIMEOUT');

      // Drain the fake's outstanding 60 s delayed-read timers
      // (the last window's calls answer ~60 s after they start).
      await tester.pump(const Duration(seconds: 90));
      await tester.pump();
    });

    testWidgets(
        '2b. read timeout with NO stored data: Juno §2 state and '
        'no placeholder data rendered as data', (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _ScriptedHc(
        handler: (_) =>
            Future<List<HrSample>>.delayed(const Duration(seconds: 60),
                () => const <HrSample>[]),
      );

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      // Advance past the chunked reader's per-window timeouts
      // (see 2a) — every window times out and the day resolves
      // failed with the original timeout's semantics.
      await tester.pump(const Duration(seconds: 2200));
      await tester.pump();
      await tester.pump();

      expect(find.text('Updating sync data...'), findsNothing);
      expect(find.text(heartNoDataTitle), findsOneWidget);
      expect(find.text(heartNoDataBody), findsOneWidget);
      // Binding §2: none of the placeholder data may render.
      expect(find.text('-- bpm'), findsNothing);
      expect(find.text('Awake average'), findsNothing);
      expect(find.text('0 significant spikes'), findsNothing);
      expect(find.text("Today’s pattern"), findsNothing);

      // Drain the fake's outstanding 60 s delayed-read timers.
      await tester.pump(const Duration(seconds: 90));
      await tester.pump();
    });

    testWidgets(
        '3. date switch during a pending load loads the picked '
        'date with its own data', (tester) async {
      final today = _heartPin();
      final yesterday = calendarDaysBefore(today, 1);
      final tStr = _ds(today);
      final yStr = _ds(yesterday);
      final store = await _seededStore(_FakeKv(), const []);
      final completers = <String, Completer<List<HrSample>>>{};
      final hc = _ScriptedHc(handler: (dateStr) {
        // ONE completer per date: every window call for the date
        // awaits the same future (the range fake filters it per
        // window), so completing it lands the whole day.
        return completers
            .putIfAbsent(dateStr, () => Completer<List<HrSample>>())
            .future;
      });

      await pumpHeart(tester, hc: hc, store: store, initialDate: today,
          now: () => today);
      expect(completers.containsKey(tStr), isTrue);

      // Pick yesterday while today's load is still pending. (No
      // pumpAndSettle anywhere here: the in-flight load's spinner
      // animates forever by design, so settle never comes — the
      // dialog is driven with bounded pumps instead.)
      await tester.tap(find.text('Today'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _tapPickerDay(tester, shown: today, target: yesterday);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('OK'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      // The picked date started its OWN load (not dropped).
      expect(completers.containsKey(yStr), isTrue,
          reason: 'picked date load must start during a pending load');

      // The picked date's load lands with its own data.
      completers[yStr]!.complete([
        HrSample(timeMs: _msOn(yesterday, 9), bpm: 70),
        HrSample(timeMs: _msOn(yesterday, 10), bpm: 140),
      ]);
      await tester.pump();
      await tester.pump();
      expect(find.text('105 bpm'), findsOneWidget);

      // Today's load finishing late must NOT overwrite the picked
      // date's screen (it applies under today's key only).
      completers[tStr]!.complete([
        HrSample(timeMs: _msOn(today, 9), bpm: 80),
      ]);
      await tester.pump();
      await tester.pump();
      expect(find.text('105 bpm'), findsOneWidget);
      expect(find.text('80 bpm'), findsNothing);
    });
  });

  group('Spike Review truth (Juno §4)', () {
    testWidgets(
        '4a. empty series + stored spikes: stored count shown, '
        'all-clear and zero header suppressed', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: HeartSpikeReviewScreen(samples: [], storedSpikeCount: 24),
      ));
      await tester.pumpAndSettle();
      expect(find.text(spikeReviewStoredCountLine(24)), findsOneWidget);
      expect(find.text(spikeReviewDetailUnavailableLine), findsOneWidget);
      expect(find.text('0 Significant Spikes Detected'), findsNothing);
      expect(find.text('Normal Physiological Load'), findsNothing);
      expect(
          find.text(
              'All heart rate readings stayed within normal resting and active ranges.'),
          findsNothing);
    });

    testWidgets(
        '4b. empty series + no stored count: detail line alone',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: HeartSpikeReviewScreen(samples: []),
      ));
      await tester.pumpAndSettle();
      expect(find.text(spikeReviewDetailUnavailableLine), findsOneWidget);
      expect(find.textContaining('Spike count saved'), findsNothing);
      expect(find.text('0 Significant Spikes Detected'), findsNothing);
      expect(find.text('Normal Physiological Load'), findsNothing);
    });

    testWidgets(
        '4c. empty series + stored count 0: detail line alone, '
        'no zero-spike claim', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: HeartSpikeReviewScreen(samples: [], storedSpikeCount: 0),
      ));
      await tester.pumpAndSettle();
      expect(find.text(spikeReviewDetailUnavailableLine), findsOneWidget);
      expect(find.textContaining('Spike count saved'), findsNothing);
      expect(find.text('0 Significant Spikes Detected'), findsNothing);
    });

    testWidgets(
        '4d. examined day with 0 events keeps the all-clear',
        (tester) async {
      final base = DateTime(2026, 10, 12, 9).millisecondsSinceEpoch;
      await tester.pumpWidget(MaterialApp(
        home: HeartSpikeReviewScreen(samples: [
          HrSample(timeMs: base, bpm: 60),
          HrSample(timeMs: base + 60000, bpm: 65),
        ]),
      ));
      await tester.pumpAndSettle();
      expect(find.text('0 Significant Spikes Detected'), findsOneWidget);
      expect(find.text('Normal Physiological Load'), findsOneWidget);
      expect(
          find.text(
              'All heart rate readings stayed within normal resting and active ranges.'),
          findsOneWidget);
    });
  });

  group('Shared bounds', () {
    test('5a. the outcome path is bounded inside the service '
        '(READ_TIMEOUT, fail-closed); the legacy path still '
        'delegates on an answering bridge', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final channel =
          MethodChannel(HealthConnectService.channelName);
      var answer = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'readHeartRateSamples') {
          if (!answer) {
            // A bridge that never answers inside the test window.
            return Future<dynamic>.delayed(const Duration(seconds: 10));
          }
          return [
            {'t': 1763937600000, 'bpm': 72},
          ];
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      final svc = HealthConnectService(
        readTimeoutOverride: const Duration(milliseconds: 100),
      );
      // The outcome variant (Home's vitals path) inherits the
      // in-service bound: a wedged bridge fails closed as
      // READ_TIMEOUT instead of hanging the load forever.
      final outcome = await svc.readHeartRateSamplesWithOutcome('2026-11-23');
      expect(outcome.value, isEmpty);
      expect(outcome.errorCode, 'READ_TIMEOUT');
      expect(svc.lastReadErrorCode, 'READ_TIMEOUT');
      // The legacy method stays unbounded by design (a timeout
      // Timer would outlive wedged legacy reads in existing
      // callers' widget tests — see the core's comment); on an
      // answering bridge it delegates and returns the samples.
      answer = true;
      final legacy = await svc.readHeartRateSamples('2026-11-23');
      expect(legacy, hasLength(1));
      expect(legacy.single.bpm, 72);
    });

    test('5b. Home write-through gate claims the HR read own '
        'outcome: a sibling partial cannot block it', () async {
      HeartDataCache.instance.debugReset();
      final hc = _SiblingDirtHc();
      final backend = TabsBackend(
        client: MockClient((request) async =>
            http.Response(jsonEncode({'entries': [], 'categories': []}), 200)),
        sessionStore: FakeSessionStore()..token = 'fake-token',
      );
      addTearDown(TabsBackend.debugResetSharedCaches);
      TabsBackend.debugResetSharedCaches();
      final repo = HealthRepository(hc: hc, backend: backend);
      const snapshot = HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: true,
      );
      final vitals = await repo.loadTodayVitals(snapshot: snapshot);
      expect(vitals.heartRate, isNotNull);
      // The sleep sibling wrote the shared partial slot during
      // the parallel load — the old slot-based gate would have
      // skipped the write-through on exactly this evidence.
      expect(hc.lastPartialErrorCode, 'CAL_PARTIAL_SENTINEL');
      final today = _ds(DateTime.now());
      expect(HeartDataCache.instance.snapshot(today), isNotNull,
          reason:
              'clean HR read must write through even when a sibling '
              'read dirtied the shared slot fields');
      expect(
          HeartDataCache.instance.snapshot(today)!.samples, hasLength(1));
    });
  });

  group('Vera conditions discharge (PR #171)', () {
    testWidgets(
        '1a. stored summary with a NULL spike count renders no '
        'zero-spike / load claim; the stored peak still renders',
        (tester) async {
      final yesterday = calendarDaysBefore(DateTime.now(), 1);
      final yStr = _ds(yesterday);
      final store = await _seededStore(_FakeKv(), [
        DailyBiometrics(
          date: yStr,
          restingHrBpm: 58,
          // spikeCount deliberately NULL: the store never recorded
          // a count for this day — it is unexamined, and the old
          // fromStoredSummary fabricated "0 significant spikes".
          maxHrBpm: 151,
          minutesOver100: 62,
          minutesOver120: 13,
        ),
      ]);
      final hc = _ScriptedHc(handler: (_) async => const <HrSample>[]);

      await pumpHeart(tester, hc: hc, store: store, initialDate: yesterday);
      await tester.pump();
      await tester.pump();

      // The stored day is on screen (its peak is recorded data)…
      expect(find.text('Peak 151 bpm'), findsOneWidget);
      expect(find.text('151'), findsWidgets);
      // …but NO count claim is fabricated from the null count.
      expect(find.text('0 significant spikes'), findsNothing);
      expect(find.text('Normal load'), findsNothing);
      expect(find.text('TOTAL'), findsNothing);
    });

    testWidgets(
        '1a. stored count 0 is examined data: its zero claim '
        'still renders', (tester) async {
      final yesterday = calendarDaysBefore(DateTime.now(), 1);
      final yStr = _ds(yesterday);
      final store = await _seededStore(_FakeKv(), [
        DailyBiometrics(
          date: yStr,
          restingHrBpm: 58,
          spikeCount: 0,
          maxHrBpm: 90,
          minutesOver100: 0,
          minutesOver120: 0,
        ),
      ]);
      final hc = _ScriptedHc(handler: (_) async => const <HrSample>[]);

      await pumpHeart(tester, hc: hc, store: store, initialDate: yesterday);
      await tester.pump();
      await tester.pump();

      expect(find.text('0 significant spikes'), findsOneWidget);
      expect(find.text('Normal load'), findsWidgets);
    });

    testWidgets(
        '1b. successful-but-empty read: Juno §1b.2 two lines, no '
        'zero claim, and §2 failure wording NOT reused',
        (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _ScriptedHc(handler: (_) async => const <HrSample>[]);

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.pump();
      await tester.pump();

      expect(find.text(heartNoReadingsTitle), findsOneWidget);
      expect(find.text(heartNoReadingsBody), findsOneWidget);
      expect(find.text('0 significant spikes'), findsNothing);
      expect(find.text('Normal load'), findsNothing);
      // This load did not fail — §1/§2 wording must not appear.
      expect(find.text(heartNoDataTitle), findsNothing);
      expect(find.text(heartStaleDataMessage), findsNothing);
    });

    testWidgets(
        '1b. pending first load with no seed painted: no spike '
        'claims at all while the load is in flight', (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final never = Completer<List<HrSample>>();
      final hc = _ScriptedHc(handler: (_) => never.future);

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);

      // Juno Ruling 1 (Dec 4, 2026): the zero-data in-flight
      // state is the ruled loading state — 'Loading heart
      // data...' as the sole state string, data cards suppressed;
      // 'Updating sync data...' stands only with data on screen.
      expect(find.text(heartLoadingMessage), findsOneWidget);
      expect(find.text('Updating sync data...'), findsNothing);
      expect(find.text('0 significant spikes'), findsNothing);
      expect(find.text('Normal load'), findsNothing);
      expect(find.text(heartNoReadingsTitle), findsNothing);

      // Drain the load's per-window timeout timers (24 windows
      // x 90 s of fake time, as in test 1) so the test does not
      // end with a pending timer.
      await tester.pump(const Duration(seconds: 2200));
      await tester.pump();
    });

    testWidgets(
        '1b. a backing stored count is NOT displaced by a '
        'successful-but-empty read', (tester) async {
      final today = DateTime.now();
      final tStr = _ds(today);
      final store = await _seededStore(_FakeKv(), [
        DailyBiometrics(
          date: tStr,
          restingHrBpm: 60,
          spikeCount: 3,
          maxHrBpm: 116,
          minutesOver100: 3,
          minutesOver120: 0,
        ),
      ]);
      final hc = _ScriptedHc(handler: (_) async => const <HrSample>[]);

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.pump();
      await tester.pump();

      // The stored count is recorded data for the date — it stays.
      expect(find.text('3 significant spikes'), findsOneWidget);
      expect(find.text(heartNoReadingsTitle), findsNothing);
    });

    testWidgets(
        '1c. partial-empty read with NO stored data takes the '
        'failed path: Juno §2 state, no placeholder claims',
        (tester) async {
      final today = DateTime.now();
      final store = await _seededStore(_FakeKv(), const []);
      final hc = _PartialEmptyOutcomeHc();

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.pump();
      await tester.pump();

      expect(find.text(heartNoDataTitle), findsOneWidget);
      expect(find.text(heartNoDataBody), findsOneWidget);
      expect(find.text('0 significant spikes'), findsNothing);
      expect(find.text('Normal load'), findsNothing);
      // The error line stays the partial sentence (Juno J4 /
      // Ruling 2, Dec 4, 2026 — the ruled replacement string).
      expect(find.text(heartPartialMessage), findsOneWidget);
      expect(
          find.text("Some of this day's heart data is missing."),
          findsOneWidget);
    });

    testWidgets(
        '1c. partial-empty read WITH stored data takes the failed '
        'path: Juno §1 stale state over the stored claims',
        (tester) async {
      final today = DateTime.now();
      final tStr = _ds(today);
      final store = await _seededStore(_FakeKv(), [
        DailyBiometrics(
          date: tStr,
          restingHrBpm: 60,
          spikeCount: 3,
          maxHrBpm: 116,
          minutesOver100: 3,
          minutesOver120: 0,
        ),
      ]);
      final hc = _PartialEmptyOutcomeHc();

      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.pump();
      await tester.pump();

      expect(find.text(heartStaleDataMessage), findsOneWidget);
      expect(find.text('3 significant spikes'), findsOneWidget);
      expect(find.text(heartNoDataTitle), findsNothing);
    });

    testWidgets(
        'Condition 2. overlapping loads over the REAL service '
        '(mock channel): the first date times out, the second '
        'succeeds — each load keeps its OWN outcome', (tester) async {
      final today = _heartPin();
      final yesterday = calendarDaysBefore(today, 1);
      final tStr = _ds(today);
      final yStr = _ds(yesterday);
      final store = await _seededStore(_FakeKv(), const []);
      final channel = MethodChannel(HealthConnectService.channelName);
      // Intraday heart-read fix: the screen's loads run the
      // chunked day-reader over the RANGE channel method. The
      // handler answers per window (samples filtered to the
      // call's own range, as the real bridge returns them).
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'readHrSamplesRange') {
          final args = call.arguments as Map;
          final startMs = args['startMs'] as int;
          final endMs = args['endMs'] as int;
          final ds =
              _ds(DateTime.fromMillisecondsSinceEpoch(startMs));
          if (ds == tStr) {
            // Today's bridge reads hang — the range core's
            // in-service bound (2 s override) turns each into a
            // READ_TIMEOUT outcome; the day resolves failed after
            // its 24 windows x 3 bounded calls (today runs to
            // completion since Dec 8, 2026).
            return Future<dynamic>.delayed(const Duration(seconds: 10));
          }
          if (ds == yStr) {
            // Yesterday answers 1.5 s after each window call
            // (inside its own 2 s bound): its day lands clean
            // well before today's timeout cascade finishes.
            return Future<dynamic>.delayed(
                const Duration(milliseconds: 1500), () {
              final all = [
                {'t': _msOn(yesterday, 9), 'bpm': 70},
                {'t': _msOn(yesterday, 10), 'bpm': 140},
              ];
              return all
                  .where((m) =>
                      (m['t'] as int) >= startMs &&
                      (m['t'] as int) < endMs)
                  .toList();
            });
          }
          return const <dynamic>[];
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      // The read is NOT overridden: it runs the real service's
      // channel + outcome machinery. Only the probe is faked.
      final hc = _ProbeOnlyHc(
          readTimeoutOverride: const Duration(seconds: 2));

      await pumpHeart(tester, hc: hc, store: store, initialDate: today,
          now: () => today);

      // Pick yesterday while today's load is still in flight.
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _tapPickerDay(tester, shown: today, target: yesterday);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('OK'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      // Let both loads resolve: yesterday lands (~36 s of window
      // calls), today cascades out at ~144 s (24 windows x 3
      // calls x 2 s bound).
      await tester.pump(const Duration(seconds: 160));
      await tester.pump();
      await tester.pump();

      // Yesterday paints its OWN successful outcome and is NOT
      // marked failed by today's timeout; today applied nothing.
      expect(find.text('105 bpm'), findsOneWidget);
      expect(find.text(heartStaleDataMessage), findsNothing);
      expect(find.text(heartNoDataTitle), findsNothing);
      expect(HeartDataCache.instance.snapshot(yStr)?.samples,
          hasLength(2));
      expect(HeartDataCache.instance.snapshot(tStr), isNull);
      // Today's OWN outcome is the last heartRead record:
      // READ_TIMEOUT — under the old shared-slot claim, the
      // overlapping yesterday load would have inherited or
      // erased exactly this.
      final diag = store.lastCaptureDiagnostics['heartRead'];
      expect(diag, isNotNull);
      expect(diag!.errorCode, 'READ_TIMEOUT');

      // Drain today's hung channel futures.
      await tester.pump(const Duration(seconds: 15));
      await tester.pump();
    });

    testWidgets(
        'Condition 2 (reverse). overlapping loads over the REAL '
        'service: the first date succeeds, the second times out — '
        'the timeout is the second date\'s own', (tester) async {
      final today = _heartPin();
      final yesterday = calendarDaysBefore(today, 1);
      final tStr = _ds(today);
      final yStr = _ds(yesterday);
      final store = await _seededStore(_FakeKv(), const []);
      final channel = MethodChannel(HealthConnectService.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'readHrSamplesRange') {
          final args = call.arguments as Map;
          final startMs = args['startMs'] as int;
          final endMs = args['endMs'] as int;
          final ds =
              _ds(DateTime.fromMillisecondsSinceEpoch(startMs));
          if (ds == tStr) {
            return Future<dynamic>.delayed(const Duration(seconds: 10));
          }
          if (ds == yStr) {
            final all = [
              {'t': _msOn(yesterday, 9), 'bpm': 70},
              {'t': _msOn(yesterday, 10), 'bpm': 140},
            ];
            return all
                .where((m) =>
                    (m['t'] as int) >= startMs &&
                    (m['t'] as int) < endMs)
                .toList();
          }
          return const <dynamic>[];
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      final hc = _ProbeOnlyHc(
          readTimeoutOverride: const Duration(milliseconds: 300));

      await pumpHeart(tester, hc: hc, store: store, initialDate: yesterday,
          now: () => today);
      await tester.pump();
      await tester.pump();
      // The first date's load succeeded with its own data.
      expect(find.text('105 bpm'), findsOneWidget);
      expect(HeartDataCache.instance.snapshot(yStr)?.samples,
          hasLength(2));

      // Pick today; its reads hang and time out on their own
      // bound (300 ms core bound x 3 calls x 24 windows —
      // today runs to completion since Dec 8, 2026).
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _tapPickerDay(tester, shown: yesterday, target: today);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('OK'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();

      // Today resolves to ITS OWN failed state (§2, no stored
      // data); yesterday's success is untouched in the cache.
      expect(find.text(heartNoDataTitle), findsOneWidget);
      expect(find.text('105 bpm'), findsNothing);
      final diag = store.lastCaptureDiagnostics['heartRead'];
      expect(diag, isNotNull);
      expect(diag!.errorCode, 'READ_TIMEOUT');
      expect(HeartDataCache.instance.snapshot(tStr), isNull);
      expect(HeartDataCache.instance.snapshot(yStr)?.samples,
          hasLength(2));

      // Drain today's hung channel futures.
      await tester.pump(const Duration(seconds: 12));
      await tester.pump();
    });
  });
}

/// Outcome fake for the Condition 1c tests: every read is a
/// PARTIAL that collected nothing — the B-01 shape — delivered
/// through the read's own outcome object.
class _PartialEmptyOutcomeHc extends HealthConnectService {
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

  @override
  Future<HcReadOutcome<List<HrSample>>> readHeartRateSamplesWithOutcome(
          String dateStr) async =>
      const HcReadOutcome(
        value: <HrSample>[],
        errorDetails: 'IllegalStateException',
        partialCode: 'HR_SAMPLES_PARTIAL',
      );

  /// Intraday heart-read fix: the chunked reader consumes the
  /// RANGE path — every window (and half) partial-empties there
  /// too, so the day finalizes partial-empty with zero samples.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
          {required int startMs, required int endMs}) async =>
      const HcReadOutcome(
        value: <HrSample>[],
        errorDetails: 'IllegalStateException',
        partialCode: 'HR_SAMPLES_RANGE_PARTIAL',
      );
}

/// Condition 2 regression fake: the probe is scripted, but the HR
/// read itself is NOT overridden — it runs the REAL service's
/// channel + outcome machinery over the mock method channel, so
/// the overlapping loads exercise the genuine per-load outcome
/// claim (not a fake that sets its own codes).
class _ProbeOnlyHc extends HealthConnectService {
  _ProbeOnlyHc({super.readTimeoutOverride});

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

/// HR read clean; the SLEEP sibling dirties the shared partial
/// slot during the parallel load (the exact interleaving the old
/// slot-based gate misread: it claimed the shared slots at gate
/// time instead of the HR read's own outcome, so a sibling's
/// partial silently blocked the Heart cache write-through).
class _SiblingDirtHc extends HealthConnectService {
  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12);
    return [HrSample(timeMs: noon.millisecondsSinceEpoch, bpm: 72)];
  }

  @override
  Future<int?> readActiveCalories(String dateStr) async => 500;

  @override
  Future<int?> readSleepMinutes(String dateStr) async {
    lastPartialErrorCode = 'CAL_PARTIAL_SENTINEL';
    return 420;
  }
}
