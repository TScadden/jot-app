import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/spike_capture_timing_store.dart';
import 'package:tabs_lab/src/data/spike_timing_trend.dart';

DateTime _at(int day, int hour, [int minute = 0]) =>
    DateTime(2026, 12, day, hour, minute);

SpikeCaptureTimingDay _full(int date, List<int> hours,
    {int captureDay = 21}) => SpikeCaptureTimingDay.fromStarts(
      day: _at(date, 0),
      throughMs: _at(date + 1, 0).millisecondsSinceEpoch,
      capturedAtMs: _at(captureDay, 12).millisecondsSinceEpoch,
      starts: [for (final hour in hours) _at(date, hour, 15).millisecondsSinceEpoch],
    )!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all detected starts include lower peaks outside server top five', () {
    final samples = [
      for (var i = 0; i < 8; i++)
        HrSample(timeMs: _at(17, i + 1, 15).millisecondsSinceEpoch,
            bpm: 100 + i * 5),
    ];
    final summary = computeDailyHrSpikeSummary(samples)!;
    expect(summary.spikeCount, 8);
    expect(summary.spikeEvents.length, 5);
    expect(summary.allEventStarts.length, 8);
    final full = SpikeCaptureTimingDay.fromStarts(
      day: _at(17, 0), throughMs: _at(18, 0).millisecondsSinceEpoch,
      capturedAtMs: _at(21, 12).millisecondsSinceEpoch,
      starts: summary.allEventStarts,
    )!;
    expect(full.hourStarts[1], 1);
    expect(full.hourStarts[8], 1);
    expect(full.eventCount, summary.spikeCount);
    expect(full.hourStarts.length, 24);
    expect(SpikeCaptureTimingDay.fromJson(full.toJson())!.hourStarts,
        full.hourStarts);
  });

  test('invalid or out-of-coverage timestamp invalidates full summary', () {
    expect(SpikeCaptureTimingDay.fromStarts(
      day: _at(17, 0), throughMs: _at(17, 3).millisecondsSinceEpoch,
      capturedAtMs: _at(17, 3).millisecondsSinceEpoch,
      starts: [_at(17, 4).millisecondsSinceEpoch],
    ), isNull);
    expect(SpikeCaptureTimingDay.fromStarts(
      day: _at(17, 0), throughMs: _at(18, 0).millisecondsSinceEpoch,
      capturedAtMs: _at(21, 3).millisecondsSinceEpoch,
      starts: [_at(18, 0).millisecondsSinceEpoch],
    ), isNull);
    final invalid = {..._full(17, []).toJson(), 'hourStarts': [0]};
    expect(SpikeCaptureTimingDay.fromJson(invalid), isNull);
    expect(_full(17, []).matchesLocalDay(_at(18, 0)), isFalse);
  });

  test('full timing exposes recurring low peaks absent from retained summaries', () {
    final full = {for (final d in [17, 18, 19])
      '2026-12-$d': _full(d, [3, 9, 11, 13, 15, 17])};
    final oldTop = [for (final d in [17, 18, 19])
      DailyBiometrics(date: '2026-12-$d', spikeCount: 6,
          spikeEvents: [for (final h in [9, 11, 13, 15, 17])
            HrSpikeEvent(startMs: _at(d, h, 15).millisecondsSinceEpoch,
                peakBpm: 150, durationMinutes: 1)])];
    final result = computeSpikeTimingTrend(oldTop,
        now: _at(21, 15), cleanReads: full);
    expect(result.cleanReadDays, 3);
    expect(result.cleanReadEventCount, 18);
    expect(result.retainedEventCount, 0);
    expect(result.datesByHour[3], 3);
    expect(result.repeatedWindows.any((w) =>
        w.startHour == 3 && w.dates == 3), isTrue);
  });

  test('a different stored spike total falls back to retained timing', () {
    final top = DailyBiometrics(date: '2026-12-17', spikeCount: 2,
        spikeEvents: [HrSpikeEvent(
            startMs: _at(17, 4).millisecondsSinceEpoch,
            peakBpm: 109, durationMinutes: 1)]);
    final result = computeSpikeTimingTrend([top], now: _at(21, 15),
        cleanReads: {'2026-12-17': _full(17, [3])});
    expect(result.cleanReadDays, 0);
    expect(result.retainedEventCount, 1);
    expect(result.datesByHour[3], 0);
    expect(result.datesByHour[4], 1);
  });

  test('encrypted owner cache merges, rejects old writes and clears on account exit',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    final auth = SessionStore();
    await auth.saveSession(token: 'first', refreshToken: 'refresh',
        email: 'first@example.test');
    final first = (await PatternsCacheSession.capture())!;
    final store = SpikeCaptureTimingStore();
    await store.recordBatch(first, [_full(17, [3]), _full(18, [4])],
        now: _at(21, 12));
    await store.recordBatch(first, [_full(19, [3])], now: _at(21, 12));
    expect((await store.readForEpoch(first))!.keys,
        containsAll(['2026-12-17','2026-12-18','2026-12-19']));
    // Old capture received after newer data cannot replace it.
    await store.recordBatch(first, [_full(19, [9], captureDay: 20)],
        now: _at(21, 12));
    expect((await store.readForEpoch(first))!['2026-12-19']!.hourStarts[3], 1);

    await auth.saveSession(token: 'other', refreshToken: 'other-refresh',
        email: 'other@example.test');
    final other = (await PatternsCacheSession.capture())!;
    await store.recordBatch(first, [_full(20, [4])], now: _at(21, 12));
    expect(await store.readForEpoch(first), isNull);
    expect(await store.readForEpoch(other), isEmpty);
    expect(await const FlutterSecureStorage().containsKey(
        key: SpikeCaptureTimingStore.storageKey), isFalse);
    await store.recordBatch(other, [_full(20, [6])], now: _at(21, 12));
    expect(await auth.clear(), isTrue);
    expect(await const FlutterSecureStorage().containsKey(
        key: SpikeCaptureTimingStore.storageKey), isFalse);
  });
}
