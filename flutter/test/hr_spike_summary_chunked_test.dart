import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// MCP HR-spike fix package (Nov 23, 2026) — the spike SUMMARY leg
/// is CHUNKED. Intraday heart-read fix (Dec 4, 2026) — the leg is
/// now DAY-GRANULAR: each due day is read through the chunked
/// day-reader (2-hour windows, per-window retry), one day at a
/// time, and the clean gate applies PER DAY.
///
/// Regression context: the shipped leg (PR #153) made ONE
/// `readHrSamples` call over the whole spike window (up to 180
/// days of raw samples as a single MethodChannel list) bounded by
/// the shared 30 s read timeout, and applied summaries only when
/// that single read was fully clean. One bad/slow stretch →
/// partial → ZERO summaries filled, on every capture, forever —
/// and the leg recorded nothing in the capture diagnostics, so
/// the no-fill was invisible. On the founder's phone (VC 100167)
/// the summary fields were NULL on every stored row. The Nov 23
/// fix chunked the walk into 7-day chunks; the Dec 4 fix retired
/// the chunk shape after the Dec 4 probe showed due=180, read=0,
/// failed=180 (every 7-day chunk a single paginated read over 7
/// dense days under one 25 s deadline, 13 at once). A day now
/// holds back only itself.

final _now = DateTime(2026, 11, 20, 12); // local noon

int _ms(DateTime d) => d.millisecondsSinceEpoch;

/// Local midnight of the day [d] falls on.
DateTime _midnight(DateTime d) => DateTime(d.year, d.month, d.day);

/// A sample at [day] + [minutes] minutes, local time.
HrSample _s(DateTime day, int minutes, int bpm) => HrSample(
    timeMs: _ms(_midnight(day).add(Duration(minutes: minutes))), bpm: bpm);

String _dateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

Future<HealthHistoryStore> _memStore(
    Map<String, String> values) async {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => values[k],
    write: (k, v) async => values[k] = v,
    delete: (k) async => values.remove(k),
  );
  // Routine-capture window (31 days) so day arithmetic is small
  // and explicit: [Oct 21, Nov 21).
  await store.markSpikeBackfillComplete();
  return store;
}

HealthHistorySync _sync(_ChunkedHc hc, HealthHistoryStore store,
        {Duration? readTimeoutOverride}) =>
    HealthHistorySync.withDeps(
      hc: hc,
      store: store,
      now: () => _now,
      readTimeoutOverride: readTimeoutOverride,
    );

void main() {
  setUp(HealthHistorySync.debugResetFlight);
  tearDown(HealthHistorySync.debugResetFlight);

  test(
      'REGRESSION (pre-fix filled NOTHING): one failing day — '
      'clean days fill (including the failed day\'s former '
      'chunk-mates), the failed day\'s stored summary stands '
      'untouched', () async {
    final values = <String, String>{};
    final store = await _memStore(values);
    // A stored summary for the day that will fail — written by
    // an earlier clean capture. The failed day must NOT
    // overwrite it (and must not erase it).
    final nov12 = DateTime(2026, 11, 12);
    await store.mergeRefresh([
      DailyBiometrics(
        date: '2026-11-12',
        maxHrBpm: 135,
        maxHrAtMs: _ms(_midnight(nov12).add(const Duration(minutes: 30))),
        minutesOver100: 9,
        minutesOver120: 2,
        spikeEvents: [
          HrSpikeEvent(
              startMs:
                  _ms(_midnight(nov12).add(const Duration(minutes: 30))),
              peakBpm: 135,
              durationMinutes: 4),
        ],
      ),
    ]);

    final nov5 = DateTime(2026, 11, 5);
    final nov13 = DateTime(2026, 11, 13); // shared Nov 12's chunk
    final nov19 = DateTime(2026, 11, 19);
    final hc = _ChunkedHc(
      samples: [
        _s(nov5, 0, 110), _s(nov5, 1, 118), _s(nov5, 2, 70),
        // In the failed day: would compute max 150 if applied.
        _s(nov12, 0, 150), _s(nov12, 1, 150),
        _s(nov13, 0, 140), _s(nov13, 1, 70),
        _s(nov19, 0, 125), _s(nov19, 1, 90), _s(nov19, 2, 70),
      ],
      failDays: {_ms(DateTime(2026, 11, 12))},
    );
    expect(await _sync(hc, store).capture(force: true), isTrue);

    // The window was read day by day in 2-hour windows: no range
    // call spans more than 2 calendar hours. (Spans are counted
    // in calendar units, not elapsed milliseconds — the
    // pre-migration test's measurement, restored per Vera
    // Condition 1 (Dec 4, 2026): the 00:00–02:00 window on the
    // Nov 1 fall-back day spans 3 elapsed hours by design, its
    // boundaries are local calendar hours, and the day's 12
    // windows still tile it exactly. Half-window retries
    // measure 1 calendar hour.)
    expect(hc.rangeCalls, isNotEmpty);
    for (final c in hc.rangeCalls) {
      final s = DateTime.fromMillisecondsSinceEpoch(c.startMs);
      final e = DateTime.fromMillisecondsSinceEpoch(c.endMs);
      final spanCalendar =
          DateTime.utc(e.year, e.month, e.day, e.hour, e.minute)
              .difference(
                  DateTime.utc(s.year, s.month, s.day, s.hour, s.minute));
      expect(spanCalendar, lessThanOrEqualTo(const Duration(hours: 2)));
    }

    final all = await store.readAll();
    // Clean days filled — including Nov 13, which the 7-day chunk
    // shape used to void wholesale beside Nov 12.
    expect(all['2026-11-05']!.maxHrBpm, 118);
    expect(all['2026-11-13']!.maxHrBpm, 140);
    expect(all['2026-11-19']!.maxHrBpm, 125);
    // Failed day: prior summary stands byte-for-byte.
    expect(all['2026-11-12']!.maxHrBpm, 135);
    expect(all['2026-11-12']!.minutesOver100, 9);
    // The count for a clean day lands from the walk itself
    // (HEART RIDER 3: the walk is the sole count writer).
    expect(all['2026-11-19']!.spikeCount, 1);

    // The leg left its OWN diagnostics trace: partial, with the
    // number of days it filled this capture.
    final diag = store.lastCaptureDiagnostics['spikeSummary'];
    expect(diag, isNotNull);
    expect(diag!.errorCode, isNull);
    expect(diag.partialCode, 'SPIKE_SUMMARY_PARTIAL');
    expect(diag.dayCount, 3);
    // HEART RIDER 3 (F1): the walk now also feeds the `spikes`
    // entry — as a partial (clean days + one failed day), the
    // partial code riding the entry's code slot per the B-02
    // failures-map contract.
    expect(store.lastCaptureDiagnostics['spikes']?.errorCode,
        'SPIKE_SUMMARY_PARTIAL');
  });

  test('every day failing: capture still succeeds, no counts '
      'land (HEART RIDER 3: the walk is the only count writer), '
      'diagnostics carry the failure code', () async {
    final values = <String, String>{};
    final store = await _memStore(values);
    final hc = _ChunkedHc(
      samples: [_s(DateTime(2026, 11, 19), 0, 125)],
      failDays: {
        for (var d = 21; d <= 31; d++) _ms(DateTime(2026, 10, d)),
        for (var d = 1; d <= 20; d++) _ms(DateTime(2026, 11, d)),
      },
    );
    expect(await _sync(hc, store).capture(force: true), isTrue);
    final all = await store.readAll();
    // Nothing landed for the failed day: no summary AND no
    // count — a count is written only for a fully clean day
    // (anti-understatement), and the retired counts read no
    // longer backstops a failed walk.
    expect(all['2026-11-19']?.spikeCount, isNull);
    expect(all['2026-11-19']?.maxHrBpm, isNull); // nothing filled
    final diag = store.lastCaptureDiagnostics['spikeSummary'];
    expect(diag, isNotNull);
    expect(diag!.errorCode, 'HR_SAMPLES_READ_FAILED');
    expect(diag.partialCode, isNull);
    expect(diag.dayCount, 0);
    // The `spikes` entry is fed from the same walk outcome.
    expect(store.lastCaptureDiagnostics['spikes']?.errorCode,
        'HR_SAMPLES_READ_FAILED');
  });

  test('a day that TIMES OUT degrades like a failed day: its '
      'summary is skipped, later days still fill', () async {
    final values = <String, String>{};
    final store = await _memStore(values);
    final nov19 = DateTime(2026, 11, 19);
    final hc = _ChunkedHc(
      samples: [
        _s(DateTime(2026, 11, 12), 0, 140), // in the hanging day
        _s(nov19, 0, 125), _s(nov19, 1, 70),
      ],
      hangDays: {_ms(DateTime(2026, 11, 12))},
    );
    final sync = _sync(hc, store,
        readTimeoutOverride: const Duration(milliseconds: 300));
    expect(await sync.capture(force: true), isTrue);
    final all = await store.readAll();
    expect(all['2026-11-12']?.maxHrBpm, isNull); // timed-out day
    expect(all['2026-11-19']!.maxHrBpm, 125); // later day filled
    final diag = store.lastCaptureDiagnostics['spikeSummary'];
    expect(diag, isNotNull);
    expect(diag!.partialCode, 'SPIKE_SUMMARY_PARTIAL');
    expect(diag.dayCount, 1);
  });

  test('F6 REGRESSION, Rider-3 form: the monolithic counts read '
      'is retired from the capture — the walk\'s own count lands '
      'for its clean days and the counts read is never consulted',
      () async {
    final values = <String, String>{};
    final store = await _memStore(values);
    final nov5 = DateTime(2026, 11, 5);
    final nov19 = DateTime(2026, 11, 19);
    final hc = _CountsDownHc(
      samples: [
        // Nov 5: two distinct events (the second ≥100 reading is
        // past the first event's +5 min reach).
        _s(nov5, 0, 110), _s(nov5, 1, 70),
        _s(nov5, 20, 118), _s(nov5, 21, 70),
        // Nov 19: one event.
        _s(nov19, 0, 125), _s(nov19, 1, 90), _s(nov19, 2, 70),
      ],
    );
    expect(await _sync(hc, store).capture(force: true), isTrue);

    final all = await store.readAll();
    // The counts read was never consulted (it would have failed
    // with READ_TIMEOUT) and no `spikes` failure is recorded —
    // the walk's clean outcome owns the entry now.
    expect(hc.countsOutcomeCalls, 0);
    expect(store.lastCaptureDiagnostics['spikes'], isNull);
    // The stored counts are the Dart walk's — the Nov 30 – Dec 2
    // production signature (summary fields present, spikeCount
    // null) cannot recur from a counts-leg failure alone.
    expect(all['2026-11-05']!.spikeCount, 2);
    expect(all['2026-11-19']!.spikeCount, 1);
    expect(all['2026-11-05']!.maxHrBpm, 118);
    expect(all['2026-11-19']!.maxHrBpm, 125);
  });

  test('large dataset: ≥100k samples across the window complete '
      'through the day-granular path', () async {
    final values = <String, String>{};
    final store = await _memStore(values);
    // 31 days × 3600 samples (one every 2 s for 2 h) = 111,600.
    final samples = <HrSample>[];
    final start = DateTime(2026, 10, 21);
    for (var d = 0; d < 31; d++) {
      // Calendar stepping: elapsed 24 h steps across the
      // Nov 1 fall-back land on Nov 1 twice and never on
      // Nov 20, silently shrinking the fixture to 30
      // distinct days in a DST zone.
      final day = DateTime(start.year, start.month, start.day + d);
      for (var i = 0; i < 3600; i++) {
        samples.add(HrSample(
          timeMs: _ms(_midnight(day)) + i * 2000,
          bpm: 70 + (i % 50), // peaks at 119 every 50 samples
        ));
      }
    }
    expect(samples.length, greaterThanOrEqualTo(100000));
    final hc = _ChunkedHc(samples: samples);
    expect(await _sync(hc, store).capture(force: true), isTrue);
    // 31 days × 12 windows, every call a ≤2-hour window.
    expect(hc.rangeCalls, hasLength(31 * 12));
    final all = await store.readAll();
    for (var d = 0; d < 31; d++) {
      final date =
          _dateStr(DateTime(start.year, start.month, start.day + d));
      expect(all[date]!.maxHrBpm, 119, reason: date);
    }
    final diag = store.lastCaptureDiagnostics['spikeSummary'];
    expect(diag, isNotNull);
    expect(diag!.errorCode, isNull);
    expect(diag.partialCode, isNull);
    expect(diag.dayCount, 31);
    expect(diag.sampleCount, samples.length);
  });
}

/// Capture fake for the summary leg: the bridge count read and
/// the range sample read describe the same world. Range reads are
/// keyed by their DAY (the local date of the range start): a day
/// in [failDays] returns an HR_SAMPLES_READ_FAILED outcome for
/// every window; a day in [hangDays] never returns (the
/// wedged-read shape the per-window bound exists for). The fake
/// overrides the outcome variant directly (the _ConcurrentHc
/// pattern — the range read's overridable surface, since its
/// legacy method delegates to the outcome variant, never the
/// reverse).
class _ChunkedHc extends HealthConnectService {
  _ChunkedHc({
    required this.samples,
    this.failDays = const {},
    this.hangDays = const {},
  });

  final List<HrSample> samples;
  final Set<int> failDays;
  final Set<int> hangDays;
  final List<({int startMs, int endMs})> rangeCalls = [];

  int _dayStartMs(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return _ms(DateTime(d.year, d.month, d.day));
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      const [];

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      const [];

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      const [];

  @override
  Future<List<({String date, int count})>> readSpikeCounts(
          int days) async =>
      const [(date: '2026-11-19', count: 1)];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      const [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) {
    rangeCalls.add((startMs: startMs, endMs: endMs));
    final dayMs = _dayStartMs(startMs);
    if (hangDays.contains(dayMs)) {
      return Completer<HcReadOutcome<List<HrSample>>>().future;
    }
    if (failDays.contains(dayMs)) {
      return Future.value(HcReadOutcome<List<HrSample>>(
        value: const [],
        errorCode: 'HR_SAMPLES_READ_FAILED',
        errorDetails: 'IOException',
      ));
    }
    return Future.value(HcReadOutcome<List<HrSample>>(
      value: samples
          .where((s) => s.timeMs >= startMs && s.timeMs < endMs)
          .toList(),
    ));
  }
}

/// Heart fix F6 fake: the range reads behave exactly like
/// [_ChunkedHc]'s, but the monolithic bridge counts read yields
/// nothing — a READ_TIMEOUT outcome with an empty value, the
/// production failure shape under the post-PR-#215 background
/// capture regime (one window-wide call, one 30 s bound, native
/// side paging every raw HR record before returning anything).
class _CountsDownHc extends _ChunkedHc {
  _CountsDownHc({required super.samples});

  int countsOutcomeCalls = 0;

  @override
  Future<HcReadOutcome<List<({String date, int count})>>>
      readSpikeCountsWithOutcome(int days) async {
    countsOutcomeCalls++;
    return HcReadOutcome<List<({String date, int count})>>(
      value: const [],
      errorCode: 'READ_TIMEOUT',
      errorDetails:
          'Health Connect did not respond in time. Please try again.',
    );
  }
}
