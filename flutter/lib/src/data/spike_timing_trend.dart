import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/spike_capture_timing_store.dart';

/// Positive timing evidence for one observed date in a repeated window.
/// A clean saved read retains hour buckets, not individual start times or
/// sample coverage. The older daily summary retains exact starts and peak
/// values only for its stored subset of events.
class SpikeTimingDateEvidence {
  final String date;
  final int starts;
  final int? readThroughMs;
  final int? capturedAtMs;
  final List<HrSpikeEvent> retainedEvents;

  const SpikeTimingDateEvidence({
    required this.date,
    required this.starts,
    this.readThroughMs,
    this.capturedAtMs,
    this.retainedEvents = const [],
  });

  bool get fromCleanRead => readThroughMs != null;
}

class RepeatedSpikeWindow {
  final int startHour;
  final int hours;
  final int dates;
  final List<SpikeTimingDateEvidence> evidence;

  const RepeatedSpikeWindow({
    required this.startHour,
    required this.hours,
    required this.dates,
    this.evidence = const [],
  });
}

/// Descriptive timing evidence, not a medical interpretation. Sources are
/// locally saved clean-read hour buckets, or older retained daily spike
/// summaries (up to five highest peaks per day). Missing events do not
/// establish that no spike occurred.
class SpikeTimingTrend {
  static const windowDays = 30;
  static const minimumRepeatedDates = 3;

  final int daysWithTiming;
  final int retainedEventCount;
  final int cleanReadDays;
  final int cleanReadEventCount;

  /// Distinct local dates with an observed retained event starting in each
  /// clock hour, counted once per date even if that day's events cluster.
  final List<int> datesByHour;

  /// A one- or two-hour, non-wrapping local clock window with the most
  /// distinct observed dates. Prefer the narrower window when tied.
  /// Null unless there is positive evidence on >=3 dates.
  final int? repeatedWindowStartHour;
  final int repeatedWindowHours;
  final int repeatedWindowDates;
  final List<RepeatedSpikeWindow> repeatedWindows;

  const SpikeTimingTrend({
    required this.daysWithTiming,
    required this.retainedEventCount,
    required this.cleanReadDays,
    required this.cleanReadEventCount,
    required this.datesByHour,
    required this.repeatedWindowStartHour,
    required this.repeatedWindowHours,
    required this.repeatedWindowDates,
    required this.repeatedWindows,
  });
}

String _dayKey(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

/// Count recorded starts, not raw HR samples or estimated spike totals.
/// Even on heavily sampled days, this never extrapolates from the retained
/// subset or treats a missing event as a negative observation.
SpikeTimingTrend computeSpikeTimingTrend(
  Iterable<DailyBiometrics> rows, {
  required DateTime now,
  Map<String, SpikeCaptureTimingDay> cleanReads = const {},
}) {
  final localNow = now.toLocal();
  final recentDates = {
    for (var i = 0; i < SpikeTimingTrend.windowDays; i++)
      _dayKey(DateTime(localNow.year, localNow.month, localNow.day - i)),
  };
  final timedDates = <String>{};
  final cleanDates = <String>{};
  final acceptedCleanReads = <String, SpikeCaptureTimingDay>{};
  final retainedByDate = <String, List<HrSpikeEvent>>{};
  var cleanReadEventCount = 0;
  final seenStarts = <int>{};
  final dateStartsByHour = List.generate(24, (_) => <String>{});
  final byDate = {for (final row in rows) row.date: row};
  for (var i = 0; i < SpikeTimingTrend.windowDays; i++) {
    final day = DateTime(localNow.year, localNow.month, localNow.day - i);
    final date = _dayKey(day);
    final cached = cleanReads[date];
    if (cached == null || !cached.matchesLocalDay(day) ||
        cached.capturedAtMs > localNow.millisecondsSinceEpoch) {
      continue;
    }
    // A changed official total signals that this complete timing read is
    // no longer interchangeable with this row's retained summary.
    final aggregate = byDate[date]?.heartAggregate;
    final count = aggregate?.summaryAt(now)?.spikeCount;
    if (count == null || count != cached.eventCount ||
        aggregate?.coveredThroughMs != cached.throughMs) {
      continue;
    }
    cleanDates.add(date);
    acceptedCleanReads[date] = cached;
    timedDates.add(date);
    cleanReadEventCount += cached.eventCount;
    for (var h = 0; h < 24; h++) {
      if (cached.hourStarts[h] > 0) dateStartsByHour[h].add(date);
    }
  }
  for (final day in byDate.values) {
    if (cleanDates.contains(day.date)) continue;
    final summary = day.heartAggregate?.summaryAt(now);
    final events = summary?.spikeEvents;
    final count = summary?.spikeCount;
    if (!recentDates.contains(day.date) ||
        events == null || count == null || count < 0) {
      continue;
    }
    // A sampled zero-spike day is valid; a malformed positive count
    // without usable event times must not fabricate any timing evidence.
    if (count == 0 && events.isEmpty) timedDates.add(day.date);
    if (count == 0) continue;
    for (final event in events) {
      if (event.peakBpm < DailyHrSummary.spikeThresholdBpm ||
          event.startMs <= 0 ||
          event.startMs > localNow.millisecondsSinceEpoch ||
          event.durationMinutes < 1) {
        continue;
      }
      try {
        final start = DateTime.fromMillisecondsSinceEpoch(event.startMs);
        // Epochs are displayed in the current device's local time. If
        // timezone travel moves one to another calendar date, exclude
        // that record rather than assign it to the wrong dated summary.
        if (_dayKey(start) != day.date ||
            !seenStarts.add(event.startMs)) {
          continue;
        }
        timedDates.add(day.date);
        dateStartsByHour[start.hour].add(day.date);
        retainedByDate.putIfAbsent(day.date, () => []).add(event);
      } catch (_) {
        // An invalid timestamp is not observable timing evidence.
      }
    }
  }
  // Build the drill-down from precisely the accepted positive observations
  // used to count dates. Never mix retained events into the clean-read day
  // or infer event-level timing from its hour buckets.
  RepeatedSpikeWindow withEvidence(int start, int hours, Set<String> dates) {
    final orderedDates = dates.toList()..sort((a, b) => b.compareTo(a));
    final evidence = <SpikeTimingDateEvidence>[];
    for (final date in orderedDates) {
      final cached = acceptedCleanReads[date];
      if (cached != null) {
        final starts = cached.hourStarts
            .skip(start)
            .take(hours)
            .fold<int>(0, (a, b) => a + b);
        evidence.add(SpikeTimingDateEvidence(
          date: date,
          starts: starts,
          readThroughMs: cached.throughMs,
          capturedAtMs: cached.capturedAtMs,
        ));
      } else {
        final events = (retainedByDate[date] ?? const <HrSpikeEvent>[])
            .where((event) {
              final hour =
                  DateTime.fromMillisecondsSinceEpoch(event.startMs).hour;
              return hour >= start && hour < start + hours;
            })
            .toList()
          ..sort((a, b) => a.startMs.compareTo(b.startMs));
        evidence.add(SpikeTimingDateEvidence(
          date: date,
          starts: events.length,
          retainedEvents: List.unmodifiable(events),
        ));
      }
    }
    return RepeatedSpikeWindow(
      startHour: start,
      hours: hours,
      dates: dates.length,
      evidence: List.unmodifiable(evidence),
    );
  }

  int? repeatedHour;
  var repeatedDates = 0;
  var repeatedHours = 1;
  final windows = <RepeatedSpikeWindow>[];
  for (var h = 0; h < 24; h++) {
    final dates = dateStartsByHour[h].length;
    if (dates >= SpikeTimingTrend.minimumRepeatedDates) {
      windows.add(withEvidence(h, 1, dateStartsByHour[h]));
    }
    if (dates > repeatedDates) {
      repeatedDates = dates;
      repeatedHour = h;
    }
  }
  // Adjacent-hour union, not sum: two events on one date are not two
  // recurring dates. Ties are stable (earlier clock window first).
  for (var h = 0; h < 23; h++) {
    final observedDates = dateStartsByHour[h].union(dateStartsByHour[h + 1]);
    final dates = observedDates.length;
    // A wider window with no additional observed dates is redundant.
    if (dates >= SpikeTimingTrend.minimumRepeatedDates &&
        dates > dateStartsByHour[h].length &&
        dates > dateStartsByHour[h + 1].length) {
      windows.add(withEvidence(h, 2, observedDates));
    }
    if (dates > repeatedDates) {
      repeatedDates = dates;
      repeatedHour = h;
      repeatedHours = 2;
    }
  }
  windows.sort((a, b) {
    final byDates = b.dates.compareTo(a.dates);
    if (byDates != 0) return byDates;
    final byHours = a.hours.compareTo(b.hours);
    return byHours != 0 ? byHours : a.startHour.compareTo(b.startHour);
  });
  return SpikeTimingTrend(
    daysWithTiming: timedDates.length,
    retainedEventCount: seenStarts.length,
    cleanReadDays: cleanDates.length,
    cleanReadEventCount: cleanReadEventCount,
    datesByHour: List.unmodifiable(dateStartsByHour.map((d) => d.length)),
    repeatedWindowStartHour:
        repeatedDates >= SpikeTimingTrend.minimumRepeatedDates
            ? repeatedHour : null,
    repeatedWindowHours: repeatedHours,
    repeatedWindowDates: repeatedDates,
    repeatedWindows: List.unmodifiable(windows),
  );
}

/// No network request or Health Connect scan. The last verified owner's
/// locally stored summary can be consulted even when logs fail to load.
/// A departing session's asynchronous result must not become visible.
Future<SpikeTimingTrend?> loadSavedSpikeTimingTrend({
  Future<PatternsCacheEpoch?> Function()? captureSession,
  Future<Map<String, DailyBiometrics>?> Function(String owner)? readHistory,
  Future<Map<String, SpikeCaptureTimingDay>?> Function(PatternsCacheEpoch)? readTiming,
}) async {
  final capture = captureSession ?? PatternsCacheSession.capture;
  final read = readHistory ?? HealthHistoryStore.instance.readAllForOwner;
  try {
    final epoch = await capture();
    final owner = epoch?.owner;
    if (epoch == null || owner == null || owner.isEmpty) return null;
    final rows = await read(owner);
    if (rows == null) return null;
    final timingReader = readTiming ??
        (captureSession == null && readHistory == null
            ? SpikeCaptureTimingStore.instance.readForEpoch : null);
    final full = await timingReader?.call(epoch);
    final trend = computeSpikeTimingTrend(rows.values, now: DateTime.now(),
        cleanReads: full ?? const {});
    if (await capture() != epoch) return null;
    return trend;
  } catch (_) {
    return null;
  }
}
