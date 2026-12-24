import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/spike_capture_timing_store.dart';
import 'package:tabs_lab/src/data/spike_timing_trend.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/trends_screen.dart';

DateTime _at(int day, int hour, [int minute = 0]) =>
    DateTime(2026, 12, day, hour, minute);

HrSpikeEvent _event(int day, int hour, int minute, [int peak = 109]) =>
    HrSpikeEvent(
      startMs: _at(day, hour, minute).millisecondsSinceEpoch,
      peakBpm: peak,
      durationMinutes: 1,
    );

DailyBiometrics _row(int day, List<HrSpikeEvent>? events, {int? count}) =>
    DailyBiometrics(
      date: '2026-12-${day.toString().padLeft(2, '0')}',
      spikeEvents: events,
      spikeCount: count ?? events?.length,
    );

class _DelayedLogs extends TabsBackend {
  final result = Completer<Map<String, dynamic>?>();

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() => result.future;
}

SpikeTimingTrend _repeated() => computeSpikeTimingTrend([
  _row(17, [_event(17, 3, 42)]),
  _row(18, [_event(18, 4, 2)]),
  _row(19, [_event(19, 3, 49)]),
  _row(20, [_event(20, 4, 23)]),
], now: _at(21, 6));

void main() {
  test('adjacent hours use distinct dates, not the count of events', () {
    final result = computeSpikeTimingTrend([
      _row(18, [_event(18, 3, 21), _event(18, 4, 45), _event(18, 3, 35)],
          count: 28),
      _row(19, [_event(19, 3, 55)], count: 21),
      _row(20, [_event(20, 4, 23)], count: 5),
      _row(21, []),
      _row(16, null, count: 8),
    ], now: _at(21, 6));
    expect(result.daysWithTiming, 4);
    expect(result.retainedEventCount, 5);
    expect(result.datesByHour[3], 2);
    expect(result.datesByHour[4], 2);
    expect(result.repeatedWindowStartHour, 3);
    expect(result.repeatedWindowHours, 2);
    expect(result.repeatedWindowDates, 3);
  });

  test('window evidence uses only the same accepted positive dates and starts',
      () {
    final saved = SpikeCaptureTimingDay.fromStarts(
      day: _at(18, 0),
      throughMs: _at(18, 6).millisecondsSinceEpoch,
      capturedAtMs: _at(18, 7).millisecondsSinceEpoch,
      starts: [
        _at(18, 3, 14).millisecondsSinceEpoch,
        _at(18, 4, 1).millisecondsSinceEpoch,
      ],
    )!;
    final retained = _event(19, 3, 55, 147);
    final trend = computeSpikeTimingTrend([
      // The clean capture supersedes the retained subset on this date.
      _row(18, [_event(18, 3, 14)], count: 2),
      _row(19, [retained, retained, _event(19, 13, 1)], count: 8),
      _row(20, [_event(20, 4, 23, 121)]),
      _row(21, []),
      _row(17, null, count: 5),
    ], now: _at(21, 6), cleanReads: {saved.date: saved});

    final window = trend.repeatedWindows.first;
    expect((window.startHour, window.hours, window.dates), (3, 2, 3));
    expect(window.evidence.map((e) => e.date),
        ['2026-12-20', '2026-12-19', '2026-12-18']);
    expect(window.evidence.map((e) => e.starts), [1, 1, 2]);
    final legacy = window.evidence[1];
    expect(legacy.fromCleanRead, isFalse);
    expect(legacy.retainedEvents.single.startMs, retained.startMs);
    expect(legacy.retainedEvents.single.peakBpm, 147);
    final clean = window.evidence.last;
    expect(clean.fromCleanRead, isTrue);
    expect(clean.readThroughMs, saved.throughMs);
    expect(clean.capturedAtMs, saved.capturedAtMs);
    expect(clean.retainedEvents, isEmpty);
    expect(() => window.evidence.clear(), throwsUnsupportedError);
  });

  test('narrower hour is preferred rather than widening a tied window', () {
    final result = computeSpikeTimingTrend([
      _row(18, [_event(18, 3, 20)]),
      _row(19, [_event(19, 3, 55)]),
      _row(20, [_event(20, 3, 23)]),
    ], now: _at(21, 6));
    expect(result.repeatedWindowStartHour, 3);
    expect(result.repeatedWindowHours, 1);
    expect(result.repeatedWindowDates, 3);
  });

  test('the early-hour pattern is retained even when daytime repeats more', () {
    final result = computeSpikeTimingTrend([
      _row(16, [_event(16, 13, 25)]),
      _row(17, [_event(17, 13, 25), _event(17, 3, 5)]),
      _row(18, [_event(18, 13, 25), _event(18, 4, 5)]),
      _row(19, [_event(19, 13, 25), _event(19, 3, 55)]),
      _row(20, [_event(20, 13, 25)]),
    ], now: _at(21, 6));
    expect(result.repeatedWindowStartHour, 13);
    expect(result.repeatedWindowDates, 5);
    expect(result.repeatedWindows.map((w) => (w.startHour, w.hours, w.dates)),
        contains((3, 2, 3)));
  });

  test('one night and duplicate events do not establish repetition', () {
    final event = _event(20, 3, 30);
    final result = computeSpikeTimingTrend([
      _row(20, [event, event, _event(20, 3, 45), _event(20, 4, 18)]),
    ], now: _at(21, 6));
    expect(result.retainedEventCount, 3);
    expect(result.repeatedWindowDates, 1);
    expect(result.repeatedWindowStartHour, isNull);
  });

  test('out-of-window, wrong-date, future, absent and invalid records ignored', () {
    final old = DateTime(2026, 11, 21, 3);
    final result = computeSpikeTimingTrend([
      DailyBiometrics(date: '2026-11-21', spikeCount: 1, spikeEvents: [
        HrSpikeEvent(startMs: old.millisecondsSinceEpoch, peakBpm: 110,
            durationMinutes: 1),
      ]),
      _row(18, [_event(18, 3, 21, 99)]),
      _row(19, [_event(20, 3, 21)]),
      _row(20, []),
      _row(21, [_event(21, 7, 0)]),
      _row(22, [_event(22, 3, 0)]),
      _row(17, null, count: 10),
    ], now: _at(21, 6));
    expect(result.daysWithTiming, 1); // exactly one sampled zero.
    expect(result.retainedEventCount, 0);
    expect(result.repeatedWindowStartHour, isNull);
    expect(result.datesByHour, everyElement(0));
  });

  test('owner-bound read must discard a departing session result', () async {
    var captured = 0;
    String? requestedOwner;
    final trend = await loadSavedSpikeTimingTrend(
      captureSession: () async => captured++ == 0
          ? (generation: 1, owner: 'first@example.test')
          : (generation: 2, owner: 'other@example.test'),
      readHistory: (owner) async {
        requestedOwner = owner;
        return {'fixture': _row(20, [_event(20, 3, 0)])};
      },
    );
    expect(trend, isNull);
    expect(captured, 2);
    expect(requestedOwner, 'first@example.test');
  });

  test('no authenticated owner cannot read saved health history', () async {
    var reads = 0;
    final trend = await loadSavedSpikeTimingTrend(
      captureSession: () async => null,
      readHistory: (owner) async {
        reads++;
        return {};
      },
    );
    expect(trend, isNull);
    expect(reads, 0);
  });

  testWidgets('saved timing paints before slow logs and remains on offline failure',
      (tester) async {
    final backend = _DelayedLogs();
    await tester.pumpWidget(MaterialApp(home: TrendsScreen(
      backend: backend,
      spikeTimingLoader: () async => _repeated(),
    )));
    await tester.pump();
    expect(find.text('Saved heart-rate spike timing'), findsOneWidget);
    expect(find.text('3 AM–5 AM'), findsOneWidget);
    expect(find.textContaining('4 different dates'), findsOneWidget);
    expect(find.textContaining('five highest-peak events per day'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    backend.result.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Saved heart-rate spike timing'), findsOneWidget);
    expect(find.text('3 AM–5 AM'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('other repeat windows reveal early pattern beneath strongest',
      (tester) async {
    final backend = _DelayedLogs()..result.complete({'entries': [], 'categories': []});
    final trend = computeSpikeTimingTrend([
      _row(16, [_event(16, 13, 25)]),
      _row(17, [_event(17, 13, 25), _event(17, 3, 5)]),
      _row(18, [_event(18, 13, 25), _event(18, 4, 5)]),
      _row(19, [_event(19, 13, 25), _event(19, 3, 55)]),
      _row(20, [_event(20, 13, 25)]),
    ], now: _at(21, 6));
    await tester.pumpWidget(MaterialApp(home: TrendsScreen(
      backend: backend,
      spikeTimingLoader: () async => trend,
    )));
    await tester.pumpAndSettle();
    expect(find.text('1 PM–2 PM'), findsOneWidget);
    await tester.tap(find.text('Other repeated windows'));
    await tester.pumpAndSettle();
    expect(find.text('3 AM–5 AM'), findsOneWidget);
    expect(find.text('3 dates'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('supporting dates disclose original starts only and can collapse',
      (tester) async {
    final backend = _DelayedLogs()
      ..result.complete({'entries': [], 'categories': []});
    final saved = SpikeCaptureTimingDay.fromStarts(
      day: _at(18, 0),
      throughMs: _at(18, 6).millisecondsSinceEpoch,
      capturedAtMs: _at(18, 7).millisecondsSinceEpoch,
      starts: [_at(18, 3, 14).millisecondsSinceEpoch],
    )!;
    final trend = computeSpikeTimingTrend([
      _row(18, [_event(18, 3, 14, 190)], count: 1),
      _row(19, [_event(19, 3, 55, 147)]),
      _row(20, [_event(20, 3, 23, 121)]),
      _row(21, []),
    ], now: _at(21, 6), cleanReads: {saved.date: saved});
    await tester.pumpWidget(MaterialApp(home: TrendsScreen(
      backend: backend,
      spikeTimingLoader: () async => trend,
    )));
    await tester.pumpAndSettle();
    expect(find.text('2026-12-18'), findsNothing);
    await tester.tap(find.text('Supporting dates'));
    await tester.pumpAndSettle();
    expect(find.text('Recorded dates · 3 AM–4 AM'), findsOneWidget);
    expect(find.textContaining('reference for a healthcare conversation'),
        findsOneWidget);
    // Scroll the screen to inspect the evidence rows on small test surfaces.
    await tester.ensureVisible(find.text('2026-12-18'));
    await tester.pumpAndSettle();
    expect(find.text('1 detected start in this window'), findsOneWidget);
    expect(find.textContaining('Saved local read · through'), findsOneWidget);
    expect(find.text('Hour buckets only; exact starts and peaks unavailable.'),
        findsOneWidget);
    expect(find.textContaining('190 bpm'), findsNothing);
    expect(find.text('2026-12-21'), findsNothing);
    await tester.ensureVisible(find.text('2026-12-19'));
    await tester.pumpAndSettle();
    expect(find.textContaining('event peak 147 bpm'), findsOneWidget);
    await tester.ensureVisible(find.text('Hide supporting dates'));
    await tester.tap(find.text('Hide supporting dates'));
    await tester.pumpAndSettle();
    expect(find.text('2026-12-18'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('timing card independently renders even with zero log entries',
      (tester) async {
    final backend = _DelayedLogs()..result.complete({'entries': [], 'categories': []});
    await tester.pumpWidget(MaterialApp(home: TrendsScreen(
      backend: backend,
      spikeTimingLoader: () async => _repeated(),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Saved heart-rate spike timing'), findsOneWidget);
    expect(find.text('No logs yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
