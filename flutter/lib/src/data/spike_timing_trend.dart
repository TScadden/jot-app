import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';

class RepeatedSpikeWindow {
  final int startHour;
  final int hours;
  final int dates;

  const RepeatedSpikeWindow({
    required this.startHour,
    required this.hours,
    required this.dates,
  });
}

/// Descriptive timing evidence, not a medical interpretation. The source is
/// the retained daily spike summary (up to five highest peaks per day).
/// A missing retained event does not establish that no spike occurred.
class SpikeTimingTrend {
  static const windowDays = 30;
  static const minimumRepeatedDates = 3;

  final int daysWithTiming;
  final int retainedEventCount;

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
}) {
  final localNow = now.toLocal();
  final recentDates = {
    for (var i = 0; i < SpikeTimingTrend.windowDays; i++)
      _dayKey(DateTime(localNow.year, localNow.month, localNow.day - i)),
  };
  final timedDates = <String>{};
  final seenStarts = <int>{};
  final dateStartsByHour = List.generate(24, (_) => <String>{});
  for (final day in rows) {
    final events = day.spikeEvents;
    final count = day.spikeCount;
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
      } catch (_) {
        // An invalid timestamp is not observable timing evidence.
      }
    }
  }
  int? repeatedHour;
  var repeatedDates = 0;
  var repeatedHours = 1;
  final windows = <RepeatedSpikeWindow>[];
  for (var h = 0; h < 24; h++) {
    final dates = dateStartsByHour[h].length;
    if (dates >= SpikeTimingTrend.minimumRepeatedDates) {
      windows.add(RepeatedSpikeWindow(startHour: h, hours: 1, dates: dates));
    }
    if (dates > repeatedDates) {
      repeatedDates = dates;
      repeatedHour = h;
    }
  }
  // Adjacent-hour union, not sum: two events on one date are not two
  // recurring dates. Ties are stable (earlier clock window first).
  for (var h = 0; h < 23; h++) {
    final dates = dateStartsByHour[h].union(dateStartsByHour[h + 1]).length;
    // A wider window with no additional observed dates is redundant.
    if (dates >= SpikeTimingTrend.minimumRepeatedDates &&
        dates > dateStartsByHour[h].length &&
        dates > dateStartsByHour[h + 1].length) {
      windows.add(RepeatedSpikeWindow(startHour: h, hours: 2, dates: dates));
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
}) async {
  final capture = captureSession ?? PatternsCacheSession.capture;
  final read = readHistory ?? HealthHistoryStore.instance.readAllForOwner;
  try {
    final epoch = await capture();
    final owner = epoch?.owner;
    if (epoch == null || owner == null || owner.isEmpty) return null;
    final rows = await read(owner);
    if (rows == null) return null;
    final trend = computeSpikeTimingTrend(rows.values, now: DateTime.now());
    if (await capture() != epoch) return null;
    return trend;
  } catch (_) {
    return null;
  }
}
