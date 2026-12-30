import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';

/// Intraday heart-read fix (Dec 4, 2026) — ACCEPTANCE evidence for
/// Reader 1 (the chunked day-reader + the Heart screen):
/// A1 progressive fill, A2 timeout→1h retry, A3 honest partial,
/// A4 truthful loading state, A5 total failure, A6 diagnostics
/// shape, A7 whole-load budget.

int _ms(DateTime d) => d.millisecondsSinceEpoch;

HrSample _s(DateTime day, int hour, int minute, int bpm) => HrSample(
    timeMs: _ms(DateTime(day.year, day.month, day.day, hour, minute)),
    bpm: bpm);

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Range-scripted HC fake: the REAL chunked reader runs over this
/// fake's [readHrSamplesRangeWithOutcome]. [handler] decides each
/// window/half-window outcome from its range.
class _RangeHc extends HealthConnectService {
  _RangeHc({required this.handler, this.samples = const []});

  final Future<HcReadOutcome<List<HrSample>>> Function(
      int startMs, int endMs) handler;
  final List<HrSample> samples;
  final List<({int startMs, int endMs})> rangeCalls = [];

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
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) {
    rangeCalls.add((startMs: startMs, endMs: endMs));
    return handler(startMs, endMs);
  }

  /// Clean outcome carrying this fake's samples inside the range.
  HcReadOutcome<List<HrSample>> cleanIn(int startMs, int endMs) =>
      HcReadOutcome(
        value: samples
            .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
            .toList(),
      );
}

HcReadOutcome<List<HrSample>> _failed(String code) =>
    HcReadOutcome<List<HrSample>>(
        value: const [], errorCode: code, errorDetails: 'IOException');

void main() {
  group('chunked day-reader (service)', () {
    final day = DateTime(2026, 11, 20);

    test('marker: hr_chunked_read_v1 is the reader marker', () {
      expect(HealthConnectService.chunkedReadMarker, 'hr_chunked_read_v1');
      const ledger = HrWindowLedger(
          total: 12, landed: 0, missing: 12, elapsedMs: 0);
      expect(ledger.marker, 'hr_chunked_read_v1');
    });

    test('A2: a 2h window that times out retries as two 1h halves '
        'and the day completes clean', () async {
      final samples = [
        _s(day, 0, 30, 70),
        _s(day, 1, 15, 80),
        _s(day, 10, 0, 99),
      ];
      final hc = _RangeHc(
        samples: samples,
        handler: (startMs, endMs) async {
          final span = endMs - startMs;
          final startHour =
              DateTime.fromMillisecondsSinceEpoch(startMs).hour;
          // The 00:00–02:00 window times out at 2h granularity…
          if (span == const Duration(hours: 2).inMilliseconds &&
              startHour == 0) {
            return _failed('READ_TIMEOUT');
          }
          return HcReadOutcome(
            value: samples
                .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
                .toList(),
          );
        },
      );
      final outcome = await hc.readHrDayChunked(day: day);
      expect(outcome.errorCode, isNull);
      expect(outcome.partialCode, isNull);
      expect(outcome.windowsTotal, 12);
      expect(outcome.windowsLanded, 12);
      expect(outcome.windowsMissing, 0);
      expect(outcome.value, hasLength(3));
      // The retry really happened at 1h granularity.
      final oneHourCalls = hc.rangeCalls
          .where((c) =>
              c.endMs - c.startMs == const Duration(hours: 1).inMilliseconds)
          .toList();
      expect(oneHourCalls, hasLength(2));
    });

    test('A3 (reader): a window failing its 2h read AND both 1h '
        'halves is missing; the read finalizes partial with the '
        'landed samples kept', () async {
      final samples = [_s(day, 0, 30, 70), _s(day, 10, 0, 130)];
      final hc = _RangeHc(
        samples: samples,
        handler: (startMs, endMs) async {
          // Every read intersecting [04:00, 06:00) fails — the
          // 04–06 window and both its 1h halves.
          if (startMs < _ms(DateTime(2026, 11, 20, 6)) &&
              endMs > _ms(DateTime(2026, 11, 20, 4))) {
            return _failed('HR_SAMPLES_READ_FAILED');
          }
          return HcReadOutcome(
            value: samples
                .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
                .toList(),
          );
        },
      );
      final outcome = await hc.readHrDayChunked(day: day);
      expect(outcome.errorCode, isNull);
      expect(outcome.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(outcome.windowsLanded, 11);
      expect(outcome.windowsMissing, 1);
      expect(outcome.value, hasLength(2)); // landed samples kept
      expect(outcome.elapsedMs, isNotNull);
    });

    test('a clean first half advances the prefix but later windows cannot bridge a gap', () async {
      final start = _ms(day);
      final oneHour = start + const Duration(hours: 1).inMilliseconds;
      final twoHours = start + const Duration(hours: 2).inMilliseconds;
      final hc = _RangeHc(handler: (from, to) async {
        if ((from == start && to == twoHours) ||
            (from == oneHour && to == twoHours)) {
          return _failed('READ_TIMEOUT');
        }
        return const HcReadOutcome(value: []);
      });
      final outcome = await hc.readHrDayChunked(day: day);
      expect(outcome.coveredThroughMs, oneHour);
      expect(outcome.partialCode, 'HR_SAMPLES_PARTIAL');
    });

    test('A7 (fake clock): the 90s budget stops starting windows; '
        'the read finalizes instead of hanging', () async {
      var fakeNow = DateTime(2026, 11, 20, 12);
      final hc = _RangeHc(
        handler: (startMs, endMs) async {
          // Every read burns 40 s of the fake clock and fails.
          fakeNow = fakeNow.add(const Duration(seconds: 40));
          return _failed('HR_SAMPLES_READ_FAILED');
        },
      );
      final outcome = await hc.readHrDayChunked(
        day: day,
        clock: () => fakeNow,
      );
      // Window 1 (40s) + its two halves (80s, 120s): the budget
      // check before window 2 sees 120s ≥ 90s and stops.
      expect(hc.rangeCalls, hasLength(3));
      expect(outcome.windowsLanded, 0);
      expect(outcome.windowsMissing, 12);
      expect(outcome.errorCode, 'HR_SAMPLES_READ_FAILED');
      expect(outcome.elapsedMs, 120000);
    });

    test('A7 (never answers): per-window timeouts + budget '
        'finalize a wedged read — no hang', () async {
      final hc = _RangeHc(
        handler: (startMs, endMs) =>
            Completer<HcReadOutcome<List<HrSample>>>().future,
      );
      final outcome = await hc
          .readHrDayChunked(
            day: day,
            windowTimeout: const Duration(milliseconds: 30),
            budget: const Duration(milliseconds: 100),
          )
          .timeout(const Duration(seconds: 10));
      expect(outcome.windowsLanded, 0);
      expect(outcome.windowsMissing, 12);
      expect(outcome.errorCode, 'READ_TIMEOUT');
    });
  });

  group('A6 diagnostics record shape (store)', () {
    test('heartRead record carries the aggregate ledger and '
        'NOTHING outside the Juno Ruling 3 permitted set', () async {
      final disk = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      await store.recordCaptureDiagnostics(
        failures: const {},
        succeeded: const {'heartRead'},
        atMs: 1795176000000,
        heartReadSampleCount: 1234,
        heartReadPartialCode: 'HR_SAMPLES_PARTIAL',
        heartReadWindowsTotal: 12,
        heartReadWindowsLanded: 11,
        heartReadWindowsMissing: 1,
        heartReadElapsedMs: 4321,
      );
      final entry = store.lastCaptureDiagnostics['heartRead']!;
      expect(entry.windowsTotal, 12);
      expect(entry.windowsLanded, 11);
      expect(entry.windowsMissing, 1);
      expect(entry.elapsedMs, 4321);
      expect(entry.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(entry.sampleCount, 1234);
      expect(entry.errorCode, isNull);

      // The persisted blob's heartRead map has EXACTLY the
      // permitted keys — no per-window breakdown, no sample data,
      // no exception text, no extra field of any kind.
      final blob = jsonDecode(disk[HealthHistoryStore.storageKey]!)
          as Map<String, dynamic>;
      final diags = blob['lastCaptureDiagnostics'] as Map<String, dynamic>;
      final heartRead = diags['heartRead'] as Map<String, dynamic>;
      expect(
        heartRead.keys.toSet(),
        {
          'partialCode',
          'samples',
          'windowsTotal',
          'windowsLanded',
          'windowsMissing',
          'elapsedMs',
          'atMs',
        },
      );

      // Round-trip: a cold store reads the same record back.
      final cold = HealthHistoryStore.testInstance();
      cold.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      await cold.warmFromDisk();
      final back = cold.lastCaptureDiagnostics['heartRead']!;
      expect(back, entry);
    });
  });

  group('Heart screen (chunked reader)', () {
    late Map<String, String> cacheDisk;

    setUp(() {
      cacheDisk = <String, String>{};
      HeartDataCache.instance.debugReset();
      HeartDataCache.instance.debugSetStore(
        read: (k) async => cacheDisk[k],
        write: (k, v) async => cacheDisk[k] = v,
        delete: (k) async => cacheDisk.remove(k),
      );
    });
    tearDown(() => HeartDataCache.instance.debugReset());

    Future<HealthHistoryStore> memStore(
        List<DailyBiometrics> rows) async {
      final disk = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      await store.mergeRefresh(rows);
      store.bindToAccount('a@b.c');
      return store;
    }

    Future<void> pumpHeart(
      WidgetTester tester, {
      required HealthConnectService hc,
      required HealthHistoryStore store,
      required DateTime initialDate,
      DateTime Function()? now,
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
          now: now,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    group('Heart missing-data parity', () {
      final day = DateTime(2026, 11, 20, 14);
      const partial = "Some of this day's heart data is missing.";
      const failed = 'Could not read heart rate data.';

      testWidgets('h1: a completed empty day shows the notice and both lines',
          (tester) async {
        final store = await memStore(const []);
        final hc = _RangeHc(handler: (_, _) async =>
            const HcReadOutcome(value: <HrSample>[]));

        await pumpHeart(tester, hc: hc, store: store, initialDate: day,
            now: () => day);
        await tester.pump();
        await tester.pump();

        expect(find.text(heartNoReadingsTitle), findsOneWidget);
        expect(find.text(heartNoReadingsBody), findsOneWidget);
        expect(find.text(failed), findsNothing);
        expect(find.text(partial), findsOneWidget);
      });

      testWidgets('h2: a partial day with samples keeps the notice',
          (tester) async {
        final store = await memStore(const []);
        final samples = [_s(day, 10, 30, 130), _s(day, 12, 30, 90)];
        final missingStart = _ms(DateTime(day.year, day.month, day.day, 4));
        final missingEnd = _ms(DateTime(day.year, day.month, day.day, 6));
        final hc = _RangeHc(handler: (start, end) async {
          if (start < missingEnd && end > missingStart) {
            return _failed('HR_SAMPLES_READ_FAILED');
          }
          return HcReadOutcome(value: [
            for (final sample in samples)
              if (sample.timeMs >= start && sample.timeMs < end) sample,
          ]);
        });

        await pumpHeart(tester, hc: hc, store: store, initialDate: day,
            now: () => day);
        await tester.pump();
        await tester.pump();

        expect(find.text('Peak 130 bpm'), findsOneWidget);
        expect(find.text(partial), findsOneWidget);
        expect(find.text(failed), findsNothing);
      });

      testWidgets('h3: failed read shows only the failure notice',
          (tester) async {
        final store = await memStore(const []);
        final hc = _RangeHc(
            handler: (_, _) async => _failed('HR_SAMPLES_READ_FAILED'));

        await pumpHeart(tester, hc: hc, store: store, initialDate: day,
            now: () => day);
        await tester.pump();
        await tester.pump();

        expect(find.text(failed), findsOneWidget);
        expect(find.text(partial), findsNothing);
      });

      testWidgets('h4: a complete day with samples shows neither notice',
          (tester) async {
        final store = await memStore(const []);
        final sample = _s(day, 10, 30, 130);
        final hc = _RangeHc(handler: (start, end) async => HcReadOutcome(
          value: [if (sample.timeMs >= start && sample.timeMs < end) sample],
        ));

        await pumpHeart(tester, hc: hc, store: store, initialDate: day,
            now: () => day);
        await tester.pump();
        await tester.pump();

        expect(find.text('Peak 130 bpm'), findsOneWidget);
        expect(find.text('Updating sync data...'), findsNothing);
        expect(find.text(partial), findsNothing);
        expect(find.text(failed), findsNothing);
      });
    });

    testWidgets('A1: progressive fill — after window 1 of 24 the '
        'chart renders its samples while the load is still in '
        'flight, and the intermediate paint writes NO cache',
        (tester) async {
      final today = DateTime.now();
      final store = await memStore(const []);
      final pending = <int, Completer<HcReadOutcome<List<HrSample>>>>{};
      final hc = _RangeHc(
        samples: [_s(today, 0, 30, 70), _s(today, 1, 0, 140)],
        handler: (startMs, endMs) {
          final start = DateTime.fromMillisecondsSinceEpoch(startMs);
          // Today runs to completion (Dec 8, 2026), so the
          // first window is the 00:00–01:00 hour slice.
          if (start.hour == 0 &&
              endMs - startMs == const Duration(hours: 1).inMilliseconds) {
            return Future.value(HcReadOutcome(value: [
              _s(today, 0, 30, 70),
              _s(today, 1, 0, 140),
            ]));
          }
          final c = Completer<HcReadOutcome<List<HrSample>>>();
          pending[startMs] = c;
          return c.future;
        },
      );
      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.pump();
      await tester.pump();

      // Window 1 landed: its data is on screen mid-load…
      expect(find.text('Peak 140 bpm'), findsOneWidget);
      // …the with-data in-flight strip is up (NOT the loading
      // state — the state ended at the first landed window)…
      expect(find.text('Updating sync data...'), findsOneWidget);
      expect(find.text(heartLoadingMessage), findsNothing);
      // …and the intermediate paint was DISPLAY-ONLY: the cache
      // holds nothing for the date yet.
      expect(HeartDataCache.instance.snapshot(_ds(today)), isNull);

      // Land the rest (clean, empty): windows start sequentially,
      // so drain them one pump at a time. The terminal apply
      // writes the cache and clears the strip.
      for (var i = 0; i < 40; i++) {
        for (final c in pending.values) {
          if (!c.isCompleted) {
            c.complete(const HcReadOutcome(value: <HrSample>[]));
          }
        }
        await tester.pump();
        await tester.pump();
        if (find.text('Updating sync data...').evaluate().isEmpty) break;
      }
      expect(find.text('Updating sync data...'), findsNothing);
      expect(HeartDataCache.instance.snapshot(_ds(today))!.samples,
          hasLength(2));
    });

    testWidgets('A3 (screen): a missing window → honest partial: '
        'the ruled partial banner shows and stats derive from '
        'landed samples only', (tester) async {
      final today = DateTime.now();
      final store = await memStore(const []);
      final samples = [_s(today, 10, 30, 130), _s(today, 12, 30, 90)];
      final hc = _RangeHc(
        samples: samples,
        handler: (startMs, endMs) async {
          if (startMs < _ms(DateTime(today.year, today.month, today.day, 6)) &&
              endMs > _ms(DateTime(today.year, today.month, today.day, 4))) {
            return _failed('HR_SAMPLES_READ_FAILED');
          }
          return HcReadOutcome(
            value: samples
                .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
                .toList(),
          );
        },
      );
      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.pump();
      await tester.pump();

      expect(find.text(heartPartialMessage), findsOneWidget);
      expect(find.text("Some of this day's heart data is missing."),
          findsOneWidget);
      // Stats from landed samples only (the 10:30 sample peaks).
      expect(find.text('Peak 130 bpm'), findsOneWidget);
      // The diagnostic carries the ledger: 22 landed / 2 missing
      // (today's completion read slices at one hour since
      // Dec 8, 2026 — the 04:00–06:00 failure region spans two
      // hour windows, not one 2-hour window).
      final diag = store.lastCaptureDiagnostics['heartRead'];
      expect(diag, isNotNull);
      expect(diag!.partialCode, 'HR_SAMPLES_PARTIAL');
      expect(diag.windowsTotal, 24);
      expect(diag.windowsLanded, 22);
      expect(diag.windowsMissing, 2);
      expect(diag.errorCode, isNull);
    });

    testWidgets('A4: in flight with zero landed windows and no '
        'seed, the screen renders the ruled loading state — never '
        'bare "--" as a finished result; a clean zero-sample '
        'terminal still renders the §1b empty state', (tester) async {
      final today = DateTime.now();
      final store = await memStore(const []);
      final pending = <Completer<HcReadOutcome<List<HrSample>>>>[];
      final hc = _RangeHc(
        handler: (startMs, endMs) {
          final c = Completer<HcReadOutcome<List<HrSample>>>();
          pending.add(c);
          return c.future;
        },
      );
      await pumpHeart(tester, hc: hc, store: store, initialDate: today);

      expect(find.text(heartLoadingMessage), findsOneWidget);
      expect(find.text('Loading heart data...'), findsOneWidget);
      expect(find.text('Updating sync data...'), findsNothing);
      expect(find.text('Awake average'), findsNothing);
      expect(find.text('-- bpm'), findsNothing);
      expect(find.text(heartNoReadingsTitle), findsNothing);
      expect(find.text(heartNoDataTitle), findsNothing);

      // Every window lands clean with zero samples: the §1b
      // honestly-empty state renders exactly as before. Windows
      // start sequentially — drain them one pump at a time.
      for (var i = 0; i < 40; i++) {
        for (final c in pending) {
          if (!c.isCompleted) {
            c.complete(const HcReadOutcome(value: <HrSample>[]));
          }
        }
        await tester.pump();
        await tester.pump();
        // The loading state ends at the first landed window; the
        // load itself ends when BOTH strips are gone (terminal).
        if (find.text(heartLoadingMessage).evaluate().isEmpty &&
            find.text('Updating sync data...').evaluate().isEmpty) {
          break;
        }
      }
      expect(find.text(heartLoadingMessage), findsNothing);
      expect(find.text(heartNoReadingsTitle), findsOneWidget);
      expect(find.text(heartNoReadingsBody), findsOneWidget);
    });

    testWidgets('A5: every window failing takes the existing '
        'failed path (§2 over no seed, no sync stamp) and the '
        'heartRead diagnostic carries the error code + ledger',
        (tester) async {
      final today = DateTime.now();
      final store = await memStore(const []);
      final hc = _RangeHc(
        handler: (startMs, endMs) async =>
            _failed('HR_SAMPLES_READ_FAILED'),
      );
      await pumpHeart(tester, hc: hc, store: store, initialDate: today);
      await tester.pump();
      await tester.pump();

      expect(find.text(heartNoDataTitle), findsOneWidget);
      expect(find.text('Could not read heart rate data.'),
          findsOneWidget);
      expect(find.text('Updating sync data...'), findsNothing);
      expect(find.text(heartLoadingMessage), findsNothing);
      // No sync was stamped/applied for the failed date.
      expect(HeartDataCache.instance.snapshot(_ds(today)), isNull);
      final diag = store.lastCaptureDiagnostics['heartRead'];
      expect(diag, isNotNull);
      expect(diag!.errorCode, 'HR_SAMPLES_READ_FAILED');
      expect(diag.windowsTotal, 24);
      expect(diag.windowsLanded, 0);
      expect(diag.windowsMissing, 24);
      expect(diag.elapsedMs, isNotNull);
    });
  });
}
