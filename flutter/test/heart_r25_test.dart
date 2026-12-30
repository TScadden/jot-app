import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/spike_report_pdf.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';

/// Round 25 — Heart screen tests.
///
/// Pure-logic tests pin the NATIVE algorithms (traced in
/// heart_data.dart): the Heart ViewModel's awake/asleep split (hours
/// 7..22 / 23..6), the canonical card/review/PDF five-minute window,
/// the p10 baseline, load thresholds, and
/// the founder's zero rule. Widget tests run the real screens against
/// a fake Health Connect service.

int _ms(int hour, [int minute = 0]) =>
    DateTime(2026, 10, 12, hour, minute).millisecondsSinceEpoch;

HrSample _s(int hour, int bpm, [int minute = 0]) =>
    HrSample(timeMs: _ms(hour, minute), bpm: bpm);

class FakeHeartHc extends HealthConnectService {
  FakeHeartHc({this.connected = true, this.byDate = const {}});

  final bool connected;
  final Map<String, List<HrSample>> byDate;
  int readCount = 0;

  @override
  Future<bool> isConnected() async => connected;

  // HC Grant Hardening — the Heart screen gates on the probe
  // now: connected ⇒ full grant snapshot, disconnected ⇒ empty
  // grant (the old isConnected() verdicts, expressed as data).
  @override
  Future<HcAvailability> probeAvailability() async => HcAvailability(
        serviceAvailable: true,
        grantedPermissions: connected
            ? HealthConnectService.requiredPermissions
            : const <String>{},
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: connected,
      );

  @override
  Future<bool> hasPersistedConnection() async => connected;

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    readCount++;
    return byDate[dateStr] ?? const [];
  }

  /// Intraday heart-read fix (Dec 4, 2026): the Heart screen
  /// reads through the chunked day-reader over the RANGE path —
  /// the same byDate world, filtered to each window.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    readCount++;
    final d = DateTime.fromMillisecondsSinceEpoch(startMs);
    final dateStr = '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    return HcReadOutcome(
      value: (byDate[dateStr] ?? const [])
          .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
          .toList(),
    );
  }
}

String _todayStr() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

int _todayMs(int hour, [int minute = 0]) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, hour, minute)
      .millisecondsSinceEpoch;
}

void main() {
  group('heart_data pure logic', () {
    test('zero samples are filtered before every computation', () {
      final samples = [_s(8, 0), _s(9, 80), _s(10, 0)];
      final data = HeartDayData.fromSamples(samples);
      expect(data.samples, hasLength(1));
      expect(data.awakeAvg, 80);
      expect(data.peakBpm, 80);
      expect(data.latest!.bpm, 80);
    });

    test('all-zero input is honestly empty', () {
      final data = HeartDayData.fromSamples([_s(8, 0), _s(9, 0)]);
      expect(data.samples, isEmpty);
      expect(data.awakeAvg, isNull);
      expect(data.asleepAvg, isNull);
      expect(data.peakBpm, isNull);
      expect(data.spikesCard.spikeCount, 0);
      expect(data.spikesCard.loadLevel, 'Normal load');
      expect(data.spikeEvents, isEmpty);
    });

    test('awake window is hours 7..22, asleep 23..6 (Round 26 unified)', () {
      // 2:00 asleep, 6:00 asleep, 7:00 awake, 22:30 awake (the
      // Round 26 alignment hour), 23:30 asleep.
      final samples = [_s(2, 50), _s(6, 40), _s(7, 70), _s(22, 90, 30), _s(23, 60, 30)];
      // Time-weighted (Dec 30, 2026): every gap here is longer than
      // the 5-minute cap, so each reading stands for 5 minutes (2.5
      // for the first and last, which have a neighbour on one side
      // only). Awake: 70 and 90 weigh the same -> 80. Asleep:
      // (50*2.5 + 40*5 + 60*2.5) / 10 = 47.5 -> 47.
      expect(heartAwakeAverage(samples), 80);
      expect(heartAsleepAverage(samples), 47);
    });

    test('a dense workout burst cannot outvote the calm hours', () {
      // One minute of second-by-second workout samples against four
      // calm hourly readings. The plain mean is the workout's; the
      // time-weighted mean is the day's.
      final samples = <HrSample>[
        for (var h = 8; h < 12; h++) _s(h, 60),
        for (var sec = 0; sec < 60; sec++)
          HrSample(
              timeMs: _ms(12) + sec * 1000, bpm: 160),
      ];
      final plain = samples.fold<int>(0, (a, s) => a + s.bpm) /
          samples.length;
      expect(plain, greaterThan(140));
      // The burst stands for about the minute it covers, so it moves
      // the number without owning it.
      expect(heartAwakeAverage(samples), lessThan(100));
      expect(heartAwakeAverage(samples), greaterThan(60));
    });

    test('a reading either side of a long gap stands for 5 minutes at most',
        () {
      // 8:00 at 60, then nothing until 20:00 at 100 (the watch was
      // off the wrist). Neither reading may claim the hours it did
      // not measure: they weigh the same, so the average is 80.
      expect(heartAwakeAverage([_s(8, 60), _s(20, 100)]), 80);
    });

    test('real sleep sessions are excluded from the awake average', () {
      // A lie-in until 10 AM: the 8:00 and 9:00 readings fall inside
      // the sleep session, so only the waking ones count.
      final samples = [_s(8, 55), _s(9, 56), _s(11, 88), _s(12, 92)];
      expect(heartAwakeAverage(samples), 72); // clock window alone
      final sleep = <HrInterval>[
        (startMs: _ms(0), endMs: _ms(10)),
      ];
      // 11:00 stands for 5 minutes, the day's last reading for 2.5:
      // (88*5 + 92*2.5) / 7.5 = 89.3.
      expect(heartAwakeAverage(samples, sleepIntervals: sleep), 89);
      // ...and they count as asleep instead.
      expect(heartAsleepAverage(samples, sleepIntervals: sleep), 55);
    });

    test('an afternoon nap counts as asleep, not awake', () {
      final samples = [_s(9, 90), _s(14, 52), _s(18, 86)];
      final sleep = <HrInterval>[
        (startMs: _ms(13, 30), endMs: _ms(15)),
      ];
      expect(heartAwakeAverage(samples, sleepIntervals: sleep), 88);
      expect(heartAsleepAverage(samples, sleepIntervals: sleep), 52);
    });

    test('withSleepIntervals recomputes only the two averages', () {
      final samples = [_s(8, 55), _s(9, 56), _s(11, 88), _s(12, 92)];
      final base = HeartDayData.fromSamples(samples);
      final withSleep = base.withSleepIntervals(
          <HrInterval>[(startMs: _ms(0), endMs: _ms(10))]);
      expect(withSleep.awakeAvg, 89);
      expect(withSleep.peakBpm, base.peakBpm);
      expect(withSleep.latest, base.latest);
      expect(withSleep.samples, base.samples);
      expect(withSleep.spikesCard.maxBpm, base.spikesCard.maxBpm);
      // A day with no series of its own has nothing to recompute.
      expect(
          HeartDayData.fromStoredSummary(spikeCount: 2, maxHrBpm: 130)
              .withSleepIntervals(
                  <HrInterval>[(startMs: _ms(0), endMs: _ms(10))])
              .awakeAvg,
          isNull);
    });

    test('awake average has NO fallback when the window is empty', () {
      expect(heartAwakeAverage([_s(2, 50)]), isNull);
      expect(heartAsleepAverage([_s(12, 70)]), isNull);
    });

    test('averages truncate like Kotlin Double.average().toInt()', () {
      // (70 + 71) / 2 = 70.5 -> 70, not 71.
      expect(heartAwakeAverage([_s(8, 70), _s(9, 71)]), 70);
    });

    test('p10 baseline uses index (size * 0.10).toInt()', () {
      final samples = [
        for (var bpm = 50; bpm < 60; bpm++) _s(8, bpm),
      ];
      // sorted 50..59, index 1 -> 51.
      expect(heartBaselineP10(samples), 51);
      expect(heartBaselineP10(const []), isNull);
    });

    test('card spikes: 5-minute window after the last >=100 sample', () {
      final base = _ms(10);
      HrSample at(int minuteOffset, int bpm) => HrSample(
          timeMs: base + minuteOffset * 60000, bpm: bpm);
      // 0m, 4m, 8m: each within 5 min of the previous spike sample,
      // so the card counts ONE event.
      final samples = [at(0, 120), at(4, 125), at(8, 130), at(60, 70)];
      final card = computeHeartSpikesCard(samples);
      expect(card.spikeCount, 1);
      expect(card.maxBpm, 130);
      // p10 of [70,120,125,130] -> index 0 -> 70; delta = 130-70.
      expect(card.baselineP10, 70);
      expect(card.maxDelta, 60);
    });

    test('card spikes: a gap over 5 minutes starts a new event', () {
      final base = _ms(10);
      HrSample at(int minuteOffset, int bpm) => HrSample(
          timeMs: base + minuteOffset * 60000, bpm: bpm);
      final card = computeHeartSpikesCard([at(0, 120), at(6, 121)]);
      expect(card.spikeCount, 2);
    });

    test('review, card, daily sync and PDF agree at exact gap boundaries', () {
      final base = _ms(10);
      HrSample at(int seconds, int bpm) => HrSample(
          timeMs: base + seconds * 1000, bpm: bpm);
      final samples = [
        at(600, 120), // exactly 5m after the preceding high, same event
        at(0, 110), at(240, 136), at(300, 100),
        at(601, 0), // failed reading, not a high
        at(901, 100), // 5m01s after last high, new event
        at(902, 99), at(903, 70),
      ];
      final card = computeHeartSpikesCard(samples);
      final events = detectSpikeEvents(samples);
      final daily = computeDailyHrSpikeSummary(samples)!;
      final pdf = detectSpikePdfEvents(samples);
      expect(card.spikeCount, 2);
      expect(events.length, card.spikeCount);
      expect(daily.spikeCount, card.spikeCount);
      expect(pdf.length, card.spikeCount);
      expect(events.map((e) => e.peakBpm), [136,100]);
      expect(events.first.startTimeMs, base);
      expect(events.first.endTimeMs, base + 600000);
      expect(events.first.durationMins, 10);
      expect(pdf.first.durationMins, 10);
      expect(daily.allEventStarts, [base, base + 901000]);
      expect(detectSpikeEvents(const []), isEmpty);
      expect(computeDailyHrSpikeSummary(const []), isNull);
    });

    test('legacy detail extents reconcile only when saved total and peak match', () {
      final base = _ms(10);
      const card = HeartSpikesCardSummary(
          maxBpm:136, spikeCount:2, maxDelta:66, baselineP10:70);
      SpikeEvent event(int minute, int peak) => SpikeEvent(
        startTimeMs:base + minute*60000, endTimeMs:base + minute*60000,
        peakBpm:peak, jumpDelta:peak-70,
      );
      final old = [event(4,136),event(10,120),event(0,110)]; // old peak-ranked split
      final reconciled = reconcileFinalizedSpikeEvents(old,card)!;
      expect(reconciled.length,2);
      expect(reconciled.first.startTimeMs,base);
      expect(reconciled.first.endTimeMs,base+4*60000);
      expect(reconciled.first.peakBpm,136);
      expect(reconciled.first.jumpDelta,66);
      expect(reconciled.first.durationMins,4);
      expect(reconcileFinalizedSpikeEvents([event(4,136)],card),isNull);
      expect(reconcileFinalizedSpikeEvents([event(4,136),event(8,120)],card),isNull);
      expect(old.length,3); // never mutate the stored evidence
    });

    test('review events: jump is peak minus p10, duration floors at 1m', () {
      final base = _ms(9);
      HrSample at(int minuteOffset, int bpm) => HrSample(
          timeMs: base + minuteOffset * 60000, bpm: bpm);
      // 10 low readings pin p10 at 60; one spike at 150 for 1 sample.
      final samples = [
        for (var i = 0; i < 10; i++) at(i, 60),
        at(30, 150),
        at(31, 155),
      ];
      final events = detectSpikeEvents(samples);
      expect(events, hasLength(1));
      expect(events.single.peakBpm, 155);
      expect(events.single.jumpDelta, 95); // 155 - 60
      expect(events.single.durationMins, 1); // (31-30) min
      expect(events.single.source, 'Health Connect');
    });

    test('load thresholds match native exactly', () {
      expect(heartLoadLevel(maxBpm: 130, spikeCount: 0), 'High load');
      expect(heartLoadLevel(maxBpm: 100, spikeCount: 5), 'High load');
      expect(heartLoadLevel(maxBpm: 110, spikeCount: 0), 'Moderate load');
      expect(heartLoadLevel(maxBpm: 90, spikeCount: 2), 'Moderate load');
      expect(heartLoadLevel(maxBpm: 109, spikeCount: 1), 'Normal load');
      expect(heartLoadLevel(maxBpm: 0, spikeCount: 0), 'Normal load');
    });

    test('formatHrTime matches SimpleDateFormat h:mm a', () {
      expect(formatHrTime(_ms(9, 5)), '9:05 AM');
      expect(formatHrTime(_ms(12, 0)), '12:00 PM');
      expect(formatHrTime(_ms(0, 0)), '12:00 AM');
      expect(formatHrTime(_ms(13, 30)), '1:30 PM');
    });

    test('date label: Today or MMM d', () {
      expect(heartDateLabel('2026-10-12', '2026-10-12'), 'Today');
      expect(heartDateLabel('today', '2026-10-12'), 'Today');
      expect(heartDateLabel('2026-10-03', '2026-10-12'), 'Oct 3');
    });

    test('synced-ago labels derive from the real timestamp', () {
      final now = DateTime(2026, 10, 12, 12, 0);
      expect(formatSyncedAgo(null, now), 'Not synced yet');
      expect(formatSyncedAgo(now, now), 'Synced just now');
      expect(
          formatSyncedAgo(now.subtract(const Duration(minutes: 1)), now),
          'Synced 1 min ago');
      expect(
          formatSyncedAgo(now.subtract(const Duration(minutes: 2)), now),
          'Synced 2 min ago');
      expect(formatSyncedAgo(now.subtract(const Duration(hours: 3)), now),
          'Synced 3 hr ago');
    });

    test('spike context readings span +-10 minutes', () {
      final base = _ms(10);
      HrSample at(int minuteOffset, int bpm) => HrSample(
          timeMs: base + minuteOffset * 60000, bpm: bpm);
      final samples = [at(-11, 60), at(-10, 61), at(0, 120), at(10, 62), at(11, 63)];
      final event = detectSpikeEvents(samples).single;
      final ctx = spikeContextReadings(samples, event);
      expect(ctx.map((s) => s.bpm), [61, 120, 62]);
    });
  });

  group('HeartDataCache', () {
    final store = <String, String>{};

    setUp(() {
      HeartDataCache.instance.debugReset();
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
      store.clear();
    });

    test('apply filters zeros so they are never cached', () async {
      final data = HeartDataCache.instance.apply(
          '2026-10-12', [_s(8, 0), _s(9, 80)],
          ownerEmail: 'a@b.c');
      expect(data.samples, hasLength(1));
      await HeartDataCache.instance.persist();
      expect(store[HeartDataCache.storageKey], isNotNull);
      expect(store[HeartDataCache.storageKey], isNot(contains('"bpm":0')));
    });

    test('snapshot renders instantly for a loaded date only', () {
      HeartDataCache.instance
          .apply('2026-10-12', [_s(9, 80)], ownerEmail: 'a@b.c');
      expect(
          HeartDataCache.instance.snapshot('2026-10-12')?.awakeAvg, 80);
      expect(HeartDataCache.instance.snapshot('2026-10-11'), isNull);
    });

    test('owner mismatch wipes the cache', () async {
      HeartDataCache.instance
          .apply('2026-10-12', [_s(9, 80)], ownerEmail: 'a@b.c');
      final wiped = await HeartDataCache.instance
          .clearIfOwnerMismatch('other@b.c');
      expect(wiped, isTrue);
      expect(HeartDataCache.instance.snapshot('2026-10-12'), isNull);
    });

    test('disk warm restores samples and drops zeros', () async {
      HeartDataCache.instance
          .apply('2026-10-12', [_s(8, 0), _s(9, 80)], ownerEmail: 'a@b.c');
      await HeartDataCache.instance.persist();
      HeartDataCache.instance.debugReset();
      // debugReset cleared the in-memory store hooks? No: hooks persist;
      // only memory state resets. Re-set hooks to be safe.
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
      await HeartDataCache.instance.warmFromDisk(currentEmail: 'a@b.c');
      final snap = HeartDataCache.instance.snapshot('2026-10-12');
      expect(snap?.samples, hasLength(1));
      expect(snap?.awakeAvg, 80);
      expect(HeartDataCache.instance.lastSyncAt, isNotNull);
    });
  });

  group('HeartScreen widgets', () {
    setUp(() {
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
    });

    List<HrSample> todaySamples() => [
          HrSample(timeMs: _todayMs(2), bpm: 50),
          HrSample(timeMs: _todayMs(8), bpm: 70),
          HrSample(timeMs: _todayMs(9), bpm: 80),
          HrSample(timeMs: _todayMs(10), bpm: 120),
          HrSample(timeMs: _todayMs(10, 2), bpm: 125),
          HrSample(timeMs: _todayMs(11), bpm: 130),
        ];

    Future<void> pumpHeart(WidgetTester tester, FakeHeartHc hc) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: hc,
          cache: HeartDataCache.instance,
          seriesStore: HeartDaySeriesStore.testInstance(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('connected: renders native summary, pattern, spikes',
        (tester) async {
      await pumpHeart(
        tester,
        FakeHeartHc(byDate: {_todayStr(): todaySamples()}),
      );
      expect(find.text('Heart'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      // Awake avg over the 7..22 samples, time-weighted (Dec 30,
      // 2026): the 10:00 and 10:02 readings are two minutes apart,
      // so they stand for two minutes between them instead of
      // outvoting the hours around them —
      // (70*5 + 80*5 + 120*3.5 + 125*3.5 + 130*2.5) / 19.5 = 99.1.
      // The plain mean of the same samples was 105.
      expect(find.text('Awake average'), findsOneWidget);
      expect(find.text('99 bpm'), findsOneWidget);
      expect(find.text('Asleep 50 bpm'), findsOneWidget);
      expect(find.text('Last 130 bpm · 11:00 AM'), findsOneWidget);
      expect(find.text('Today’s pattern'), findsOneWidget);
      final chart = find.byKey(const ValueKey('heart_pattern_plot'));
      final size = tester.getSize(chart);
      expect(chart, paints..clipRect(
        rect: Rect.fromLTRB(38, 0, size.width - 12, size.height),
      ));
      expect(find.text('Heart rate from 12 AM to 11:59 PM'),
          findsOneWidget);
      expect(find.text('Resting range (45 to 70 bpm)'), findsOneWidget);
      expect(find.text('Peak 130 bpm'), findsOneWidget);
      // Card algorithm: 10:00 cluster + 11:00 = 2 events; max 130.
      expect(find.text('2 significant spikes'), findsOneWidget);
      expect(find.text('High load'), findsWidgets);
      expect(find.text('130'), findsOneWidget); // PEAK metric
      expect(find.text('+80'), findsOneWidget); // 130 - p10(50)
      expect(find.text('Review spikes'), findsOneWidget);
      expect(find.text('Health Connect'), findsOneWidget);
      expect(find.text('Synced just now'), findsOneWidget);
    });

    testWidgets('connected with no data: honest -- states', (tester) async {
      await pumpHeart(tester, FakeHeartHc(byDate: const {}));
      expect(find.text('-- bpm'), findsOneWidget);
      expect(find.text('Asleep -- bpm'), findsOneWidget);
      expect(find.text('Last -- bpm'), findsOneWidget);
      expect(find.text('Peak --'), findsOneWidget);
      // RE-PINNED per Juno's Vera Condition 1b addendum
      // (JUNO-COPY.md, "Addendum — Vera Condition 1b ruling",
      // §§1b.1–1b.2, Nov 24, 2026): this path is a
      // successful-but-empty read — an UNEXAMINED day. The old
      // expectations below ("0 significant spikes" / "Normal
      // load" as the day's data) do NOT stand under Juno's §4
      // all-clear gate; the spikes card renders the two ruled
      // no-readings lines instead, with no zero claim of any kind.
      expect(find.text(heartNoReadingsTitle), findsOneWidget);
      expect(find.text(heartNoReadingsBody), findsOneWidget);
      expect(find.text('0 significant spikes'), findsNothing);
      expect(find.text('Normal load'), findsNothing);
    });

    testWidgets('not connected: native Connect Vital Signs state',
        (tester) async {
      await pumpHeart(tester, FakeHeartHc(connected: false));
      expect(find.text('Connect Vital Signs'), findsOneWidget);
      expect(
          find.text(
              'Link Health Connect to automatically sync your heart rate and sleep data.'),
          findsOneWidget);
      expect(find.text('Link Health Connect'), findsOneWidget);
      expect(find.text('Awake average'), findsNothing);
    });

    testWidgets('info dialog carries the native copy', (tester) async {
      await pumpHeart(
        tester,
        FakeHeartHc(byDate: {_todayStr(): todaySamples()}),
      );
      await tester.tap(find.byIcon(Icons.info));
      await tester.pumpAndSettle();
      expect(find.text('Heart Rate Insights'), findsOneWidget);
      expect(
          find.text(
              "Tabs tracks your 'Awake Average' to better understand your physiological load throughout the day."),
          findsOneWidget);
      expect(find.text('Got it'), findsOneWidget);
    });

    testWidgets('real Heart review tap retains count for highs four minutes apart', (tester) async {
      final samples = [
        HrSample(timeMs:_todayMs(8),bpm:70),
        HrSample(timeMs:_todayMs(10),bpm:110),
        HrSample(timeMs:_todayMs(10,4),bpm:136),
        HrSample(timeMs:_todayMs(10,10),bpm:120),
      ];
      await pumpHeart(tester,FakeHeartHc(byDate:{_todayStr():samples}));
      expect(find.text('2 significant spikes'),findsOneWidget);
      await tester.ensureVisible(find.text('Review spikes'));
      await tester.tap(find.text('Review spikes'));
      await tester.pumpAndSettle();
      expect(find.text('2 Significant Spikes Detected'),findsOneWidget);
      expect(find.text('3 Significant Spikes Detected'),findsNothing);
      expect(find.text('#1'),findsOneWidget);
      expect(find.text('#2'),findsOneWidget);
      expect(find.text('#3'),findsNothing);
    });

    testWidgets('Review spikes pushes the review screen',
        (tester) async {
      await pumpHeart(
        tester,
        FakeHeartHc(byDate: {_todayStr(): todaySamples()}),
      );
      await tester.ensureVisible(find.text('Review spikes'));
      await tester.tap(find.text('Review spikes'));
      await tester.pumpAndSettle();
      expect(find.text('Spike Review'), findsOneWidget);
      // Review algorithm on the same series: also 2 events.
      expect(find.text('2 Significant Spikes Detected'), findsOneWidget);
      expect(find.text('Showing heart rate spikes ≥100 bpm for this day'),
          findsOneWidget);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('130 bpm'), findsOneWidget);
      // Expand the top spike: context readings appear.
      await tester.tap(find.text('#1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Surrounding Context'), findsOneWidget);
    });
  });

  group('HeartSpikeReviewScreen widgets', () {
    testWidgets('legacy complete detail count is the card count, not conflicting summary scalar', (tester) async {
      final base = _ms(10);
      const card = HeartSpikesCardSummary(maxBpm:136,spikeCount:2,maxDelta:66,baselineP10:70);
      SpikeEvent event(int minute,int peak) => SpikeEvent(
        startTimeMs:base+minute*60000,endTimeMs:base+minute*60000,
        peakBpm:peak,jumpDelta:peak-70);
      final detail = HeartDayData(samples:const [],awakeAvg:null,asleepAvg:null,latest:null,
        peakBpm:136,spikesCard:card,spikeEvents:[event(4,136),event(10,120),event(0,110)],
        finalizedDetail:true);
      await tester.pumpWidget(MaterialApp(home:HeartSpikeReviewScreen(
        samples:const [],heartData:detail,storedSpikeCount:8,dateStr:'2026-10-12')));
      await tester.pumpAndSettle();
      expect(find.text('Spike count saved for this day: 2'),findsOneWidget);
      expect(find.text('Spike count saved for this day: 8'),findsNothing);
      expect(find.text('#3'),findsNothing);
      expect(find.text(spikeReviewIncompatibleDetailLine),findsNothing);
    });

    testWidgets('incomplete finalized detail never invents missing events', (tester) async {
      final base = _ms(10);
      const card = HeartSpikesCardSummary(maxBpm:136,spikeCount:2,maxDelta:66,baselineP10:70);
      final detail = HeartDayData(samples:const [],awakeAvg:null,asleepAvg:null,latest:null,
        peakBpm:136,spikesCard:card,spikeEvents:[SpikeEvent(startTimeMs:base,endTimeMs:base,
          peakBpm:136,jumpDelta:66)],finalizedDetail:true);
      await tester.pumpWidget(MaterialApp(home:HeartSpikeReviewScreen(
        samples:const [],heartData:detail,dateStr:'2026-10-12')));
      await tester.pumpAndSettle();
      expect(find.text('Spike count saved for this day: 2'),findsOneWidget);
      expect(find.text(spikeReviewIncompatibleDetailLine),findsOneWidget);
      expect(find.text('#2'),findsNothing);
      expect(find.text('2 Significant Spikes Detected'),findsNothing);
    });

    testWidgets('dense context draws a bounded plot without losing raw count',
        (tester) async {
      final start = DateTime(2026, 12, 19, 10).millisecondsSinceEpoch;
      final samples = [
        for (var i = 0; i < 800; i++)
          HrSample(timeMs: start + i * 1000, bpm: i == 400 ? 147 : 70 + i % 7),
      ];
      final day = HeartDayData.fromSamples(samples);
      await tester.pumpWidget(MaterialApp(home: HeartSpikeReviewScreen(
        samples: day.samples,
        heartData: day,
      )));
      expect(find.byWidgetPredicate((w) =>
          w is CustomPaint && w.painter is SpikeContextSparkPainter), findsNothing);
      await tester.tap(find.text('#1'));
      await tester.pumpAndSettle();
      expect(find.text('Surrounding Context (800 data points):'), findsOneWidget);
      final chart = tester.widget<CustomPaint>(
        find.byWidgetPredicate((w) =>
            w is CustomPaint && w.painter is SpikeContextSparkPainter),
      );
      final points = (chart.painter! as SpikeContextSparkPainter).readings;
      expect(points.length, lessThanOrEqualTo(160));
      expect(points.any((sample) => sample.bpm == 147), isTrue);
    });


    // Juno §4 BINDING (Nov 24, 2026) supersedes the old native
    // empty-state expectation: an EMPTY series is an unexamined
    // day and never gets the all-clear or a zero-spike claim — it
    // renders the detail-unavailable line instead. The all-clear
    // survives only for an examined day with 0 events (covered in
    // heart_store_first_test.dart).
    testWidgets('empty: detail-unavailable, never the all-clear',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: HeartSpikeReviewScreen(samples: []),
      ));
      await tester.pumpAndSettle();
      expect(find.text(spikeReviewDetailUnavailableLine), findsOneWidget);
      expect(find.text('0 Significant Spikes Detected'), findsNothing);
      expect(find.text('No spikes ≥100 bpm recorded for this time range'),
          findsNothing);
      expect(find.text('No detected spike events'), findsNothing);
      expect(
          find.text(
              'No readings met the ≥100 bpm event threshold in this examined series.'),
          findsNothing);
    });

    testWidgets('zero samples never appear as spikes', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: HeartSpikeReviewScreen(samples: [_s(9, 0), _s(10, 0)]),
      ));
      await tester.pumpAndSettle();
      // All-zero input filters to an empty (unexamined) series:
      // no spike claim of any kind, per Juno §4.
      expect(find.text('0 Significant Spikes Detected'), findsNothing);
      expect(find.text(spikeReviewDetailUnavailableLine), findsOneWidget);
    });
  });
}
