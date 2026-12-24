import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';

/// Round 13 — pure health-data logic: no platform channel, fully testable.
///
/// Ports from the native app (`data/healthconnect/HealthConnectManager.kt`,
/// `data/repository/WeeklySnapshotRepository.kt`):
/// - [daytimeHeartRateAvg] — daytime-only (7am–11pm) HR average.
/// - [computeDailyHrSummary] — verbatim port of native
///   `computeDailyHeartRateSummary` (spike detection, 10th-percentile
///   baseline, day/night split).
/// - `build*Metric` snapshot builders — replicate the native
///   `WeeklySnapshotAggregator` exactly: same average texts, same empty
///   messages, same null-vs-0 rules.
///
/// FOUNDER HARD RULES (non-negotiable):
/// - A 0 in biometric data is a failed read — excluded BEFORE aggregating,
///   never charted, averaged, or cached. (`bpm <= 0`, `<= 0` for calories,
///   sleep minutes, resting HR.)
/// - Heart rate is daytime-only (device-local hour 7..22, i.e.
///   [07:00, 23:00)) everywhere — founder decision Oct 12, 2026
///   (Round 26), superseding the older 7 AM–10 PM (7..21) rule.
/// - Missing data → null → the UI's "--"/empty states. Never invented.

/// One raw intraday heart-rate sample.
class HrSample {
  final int timeMs; // epoch millis
  final int bpm;

  const HrSample({required this.timeMs, required this.bpm});
}

/// One minute of heart-rate aggregates from the Health Connect
/// query layer (Heart Instant Load package, Dec 6, 2026):
/// [avgBpm] / [minBpm] / [maxBpm] are Health Connect's own
/// BPM_AVG / BPM_MIN / BPM_MAX over the minute starting at
/// [timeMs]. CHART-ONLY data: no card value, average, or spike
/// figure is ever derived from buckets — a bucket average is a
/// different statistic from the sample mean, and spike math
/// needs the raw series. Buckets paint the pattern chart while
/// a day has no local raw series; the raw series replaces them
/// the moment it lands.
class HrMinuteBucket {
  final int timeMs; // epoch millis, bucket start
  final double avgBpm;
  final int minBpm;
  final int maxBpm;

  const HrMinuteBucket({
    required this.timeMs,
    required this.avgBpm,
    required this.minBpm,
    required this.maxBpm,
  });
}

/// Per-day heart-rate summary — port of native `DailyHeartRateSummary`
/// (minus the event list, which no snapshot UI consumes).
class DailyHrSummary {
  static const int spikeThresholdBpm = 100;
  static const int spikeGapMs = 5 * 60 * 1000;

  final String date; // "YYYY-MM-DD"
  final int avg;
  final int max;
  final int min;
  final int baseline; // 10th percentile — true resting estimate
  final int spikeCount;
  final int daySpikeCount; // events starting 7am–11pm
  final int nightSpikeCount; // events starting 11pm–7am
  final int awakeAvg; // daytime-only average (falls back to [avg])
  final int maxDelta; // max - baseline (POTS orthostatic delta)

  const DailyHrSummary({
    required this.date,
    required this.avg,
    required this.max,
    required this.min,
    required this.baseline,
    required this.spikeCount,
    required this.daySpikeCount,
    required this.nightSpikeCount,
    required this.awakeAvg,
    required this.maxDelta,
  });
}

/// Blood pressure record — covers both Health Connect reads
/// (`{t, sys, dia}`) and the manual-logs JSON string
/// (`{systolic, diastolic, timeEpochMs, ...}`).
class BpRecord {
  final int systolic;
  final int diastolic;
  final int timeEpochMs;

  const BpRecord({
    required this.systolic,
    required this.diastolic,
    required this.timeEpochMs,
  });

  /// Tolerant parse: [FormatException] on malformed input; callers skip.
  factory BpRecord.fromJson(Map<String, dynamic> map) {
    final sys = _asInt(map['systolic']);
    final dia = _asInt(map['diastolic']);
    final t = _asInt(map['timeEpochMs'] ?? map['t']);
    if (sys == null || dia == null || t == null) {
      throw const FormatException('Invalid blood pressure record');
    }
    return BpRecord(systolic: sys, diastolic: dia, timeEpochMs: t);
  }

  static int? _asInt(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}

/// Habit DTO — mirrors native `HabitDtoModel` (id, title, target_time,
/// logs of date strings; other fields ignored).
class HabitDto {
  final String id;
  final String title;
  final List<String> logs; // "YYYY-MM-DD" entries

  /// Native `HabitDtoModel.target_time` — the plan row's time label.
  /// Native defaults a missing/null value to "Anytime" (the DTO's own
  /// default); the Today Summary port (round 35) needs it for the
  /// plan item's timeDisplay + overdue rule.
  final String targetTime;

  /// Habits mosaic package (§2.1) — the habit's stored color, the
  /// raw server value (`#RRGGBB` when set, null for rows that
  /// predate the field). Resolution to a display color (palette
  /// validation + deterministic id fallback) lives in
  /// `habit_color.dart` (`habitColorFor`).
  final String? color;

  /// Habits mosaic package (§2.1/§2.2) — the habit's creation
  /// timestamp, parsed tolerantly from the server's `created_at`.
  /// Null when the server omits it (old rows); the mosaic then
  /// renders no pre-creation absent cells.
  final DateTime? createdAt;

  const HabitDto({
    required this.id,
    required this.title,
    required this.logs,
    this.targetTime = 'Anytime',
    this.color,
    this.createdAt,
  });

  factory HabitDto.fromJson(Map<String, dynamic> map) {
    final logsRaw = map['logs'];
    final target = map['target_time']?.toString();
    final createdRaw = map['created_at']?.toString();
    return HabitDto(
      id: map['id']?.toString() ?? '',
      title: map['title']?.toString() ?? '',
      logs: logsRaw is List
          ? logsRaw.map((e) => e.toString()).toList()
          : const [],
      targetTime: target ?? 'Anytime',
      color: map['color']?.toString(),
      // Fix round (Dex C2, P0): the server's `created_at` is a
      // TIMESTAMPTZ rendered with a `Z` suffix — parsing it bare
      // keeps the value in UTC, and the mosaic (§2.2) reads the
      // creation date from its year/month/day fields, which must
      // be the LOCAL date. Convert at parse so every consumer sees
      // local time.
      createdAt: createdRaw == null
          ? null
          : DateTime.tryParse(createdRaw)?.toLocal(),
    );
  }
}

/// One day in the 7-day snapshot window.
typedef WindowDay = ({String dateStr, String dayLabel});

/// 7-day window ending today (device-local), oldest → today.
List<WindowDay> sevenDayWindow() {
  final now = DateTime.now();
  const dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return List.generate(7, (i) {
    final d = DateTime(now.year, now.month, now.day - (6 - i));
    final dateStr =
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return (dateStr: dateStr, dayLabel: dayNames[d.weekday - 1]);
  });
}

/// Daytime-only (device-local hour 7..22) heart-rate average.
///
/// Zero-exclusion (founder rule): bpm ≤ 0 samples are dropped first.
/// When the day has NO daytime samples, falls back to the average of all
/// non-zero samples (native `awakeAvg` behavior). Null when nothing
/// usable remains — never 0.
int? daytimeHeartRateAvg(List<HrSample> samples) {
  int hourOf(int timeMs) => DateTime.fromMillisecondsSinceEpoch(timeMs).hour;
  final valid = samples.where((s) => s.bpm > 0).toList();
  if (valid.isEmpty) return null;
  final daytime = valid.where((s) {
    final h = hourOf(s.timeMs);
    return h >= 7 && h <= 22;
  }).toList();
  final source = daytime.isNotEmpty ? daytime : valid;
  final sum = source.fold<int>(0, (a, s) => a + s.bpm);
  return (sum / source.length).toInt();
}

/// Verbatim port of native `computeDailyHeartRateSummary`
/// (HealthConnectManager.kt):
/// - baseline = 10th percentile of sorted bpm values
/// - a spike event starts at the first reading ≥ 100 and absorbs
///   subsequent ≥100 readings within 5 minutes
/// - day/night split by the event START hour in 7..22
///
/// Round 27 note: the founder approved (Oct 12, 2026) aligning the
/// day/night SPIKE split with Round 26's unified awake window — event
/// starts in hour 7..22 ([07:00, 23:00)) classify as day, everything
/// else as night. This supersedes the Round 26 decision to leave the
/// split at the native 7..21.
///
/// Deviation from native (founder rule): bpm ≤ 0 samples are excluded
/// before the algorithm runs. Null when no usable samples remain.
DailyHrSummary? computeDailyHrSummary(String date, List<HrSample> samples) {
  final usable =
      samples.where((s) => s.bpm > 0).toList()
        ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  if (usable.isEmpty) return null;

  const threshold = DailyHrSummary.spikeThresholdBpm;
  final bpms = usable.map((s) => s.bpm).toList()..sort();
  final avg = (bpms.fold<int>(0, (a, b) => a + b) / bpms.length).toInt();
  final max = bpms.last;
  final min = bpms.first;
  var p10Index = (bpms.length * 0.10).toInt();
  if (p10Index < 0) p10Index = 0;
  final baseline = bpms[p10Index];
  final maxDelta = max - baseline;

  int hourOf(int timeMs) => DateTime.fromMillisecondsSinceEpoch(timeMs).hour;
  final daytime =
      usable.where((s) {
        final h = hourOf(s.timeMs);
        return h >= 7 && h <= 22;
      }).toList();
  final awakeAvg = daytime.isNotEmpty
      ? (daytime.fold<int>(0, (a, s) => a + s.bpm) / daytime.length).toInt()
      : avg;

  int dayCount = 0;
  int nightCount = 0;
  int currentEventPeak = 0;
  int currentEventStartHour = 0;
  bool inEvent = false;
  int eventEndMs = 0;

  for (final s in usable) {
    if (s.bpm >= threshold) {
      if (!inEvent || s.timeMs > eventEndMs) {
        if (inEvent) {
          if (currentEventStartHour >= 7 && currentEventStartHour <= 22) {
            dayCount++;
          } else {
            nightCount++;
          }
        }
        inEvent = true;
        currentEventStartHour = hourOf(s.timeMs);
        currentEventPeak = s.bpm;
      } else {
        if (s.bpm > currentEventPeak) currentEventPeak = s.bpm;
      }
      eventEndMs = s.timeMs + DailyHrSummary.spikeGapMs;
    }
  }
  if (inEvent) {
    if (currentEventStartHour >= 7 && currentEventStartHour <= 22) {
      dayCount++;
    } else {
      nightCount++;
    }
  }

  return DailyHrSummary(
    date: date,
    avg: avg,
    max: max,
    min: min,
    baseline: baseline,
    spikeCount: dayCount + nightCount,
    daySpikeCount: dayCount,
    nightSpikeCount: nightCount,
    awakeAvg: awakeAvg,
    maxDelta: maxDelta,
  );
}

/// One spike event in the MCP spike summary's segmentation — the
/// STORED count's own segmentation (see [computeDailyHrSpikeSummary]):
/// [startMs] is the first ≥threshold sample of the event, the event's
/// peak is its highest sample, and [durationMinutes] is
/// max(1, whole minutes from the first to the LAST ≥threshold sample).
class HrSpikeEvent {
  final int startMs; // epoch ms of the first ≥threshold sample
  final int peakBpm;
  final int durationMinutes;

  const HrSpikeEvent({
    required this.startMs,
    required this.peakBpm,
    required this.durationMinutes,
  });

  Map<String, dynamic> toJson() => {
        'startMs': startMs,
        'peakBpm': peakBpm,
        'durationMinutes': durationMinutes,
      };

  /// Tolerant parse (server rows / stored blobs): null unless all
  /// three fields are present and sane (startMs > 0, peakBpm > 0,
  /// durationMinutes ≥ 1 — a computed event never carries less).
  static HrSpikeEvent? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    int? asInt(dynamic v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
    final start = asInt(raw['startMs']);
    final peak = asInt(raw['peakBpm']);
    final duration = asInt(raw['durationMinutes']);
    if (start == null || start <= 0) return null;
    if (peak == null || peak <= 0) return null;
    if (duration == null || duration < 1) return null;
    return HrSpikeEvent(
        startMs: start, peakBpm: peak, durationMinutes: duration);
  }

  @override
  bool operator ==(Object other) =>
      other is HrSpikeEvent &&
      other.startMs == startMs &&
      other.peakBpm == peakBpm &&
      other.durationMinutes == durationMinutes;

  @override
  int get hashCode => Object.hash(startMs, peakBpm, durationMinutes);

  @override
  String toString() =>
      'HrSpikeEvent(start=$startMs, peak=$peakBpm, dur=${durationMinutes}m)';
}

/// Per-day heart-rate SPIKE SUMMARY (MCP spike-data package,
/// Nov 23, 2026) — everything the daily-biometrics sync carries
/// about a day's spikes beyond the count itself.
///
/// Produced by ONE walk over the day's valid samples in
/// [computeDailyHrSpikeSummary], so the fields agree BY
/// CONSTRUCTION:
///
/// - [spikeCount] is the FULL count from the stored count's own
///   segmentation — the exact walk [computeDailyHrSummary] and the
///   bridge's `readSpikeCounts` run (threshold
///   [DailyHrSummary.spikeThresholdBpm] = 100 bpm; a ≥threshold
///   reading extends the open event's end to that reading + 5
///   minutes; a ≥threshold reading after that end closes the event
///   and starts a new one). It is NEVER capped.
/// - [spikeEvents] is that same segmentation's event list, capped
///   to the top [maxStoredSpikeEvents] by peak (descending; ties
///   keep the earlier start first) for storage/sync only.
/// - [maxBpm] / [maxAtMs]: the day's highest valid reading and the
///   FIRST sample attaining it.
/// - [minutesOver100] / [minutesOver120]: time-weighted estimate —
///   each valid sample covers the interval until the next sample,
///   capped at 5 minutes; the covered intervals whose bpm is
///   strictly over the threshold are summed (milliseconds summed,
///   then rounded to whole minutes). The day's last sample covers
///   nothing. These two thresholds are FIXED at 100/120 regardless
///   of any user setting (descriptive distribution stats; design
///   ruling 3).
class DailyHrSpikeSummary {
  /// Storage/sync cap for the event list (design ruling 2). The
  /// count itself is never capped.
  static const int maxStoredSpikeEvents = 5;

  final int spikeCount;
  final int maxBpm;
  final int maxAtMs; // epoch ms of the FIRST sample attaining maxBpm
  final int minutesOver100;
  final int minutesOver120;
  final List<HrSpikeEvent> spikeEvents; // top 5 by peak desc
  /// Every detected start from this computation only; deliberately not
  /// serialized to the server. The capture can project local hour counts.
  final List<int> allEventStarts;

  const DailyHrSpikeSummary({
    required this.spikeCount,
    required this.maxBpm,
    required this.maxAtMs,
    required this.minutesOver100,
    required this.minutesOver120,
    required this.spikeEvents,
    this.allEventStarts = const [],
  });
}

/// The one-walk spike summary (see [DailyHrSpikeSummary]).
///
/// Zero rule first (founder rule, same as [computeDailyHrSummary]):
/// bpm ≤ 0 samples are failed reads and are excluded BEFORE the
/// walk; the rest are walked in time order. Null when no usable
/// samples remain — a day with no HR data gets NO summary, never
/// invented zeros.
DailyHrSpikeSummary? computeDailyHrSpikeSummary(List<HrSample> samples) {
  final usable =
      samples.where((s) => s.bpm > 0).toList()
        ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  if (usable.isEmpty) return null;

  const threshold = DailyHrSummary.spikeThresholdBpm;
  const fiveMinutesMs = 300000;

  var maxBpm = 0;
  var maxAtMs = 0;
  var over100Ms = 0;
  var over120Ms = 0;

  // The stored count's segmentation, verbatim in structure from
  // computeDailyHrSummary / the bridge readSpikeCounts walk —
  // extended to record each event's start / last-high / peak.
  final events = <HrSpikeEvent>[];
  var inEvent = false;
  var eventStartMs = 0;
  var eventLastHighMs = 0;
  var eventPeak = 0;
  var eventEndMs = 0; // last ≥threshold reading + 5 minutes

  void closeEvent() {
    final wholeMinutes = (eventLastHighMs - eventStartMs) ~/ 60000;
    events.add(HrSpikeEvent(
      startMs: eventStartMs,
      peakBpm: eventPeak,
      durationMinutes: wholeMinutes < 1 ? 1 : wholeMinutes,
    ));
  }

  for (var i = 0; i < usable.length; i++) {
    final s = usable[i];

    if (s.bpm > maxBpm) {
      maxBpm = s.bpm;
      maxAtMs = s.timeMs;
    }

    // Time-weighted minutes: this sample covers the interval to
    // the next sample, capped at 5 minutes.
    if (i + 1 < usable.length) {
      var coverMs = usable[i + 1].timeMs - s.timeMs;
      if (coverMs > fiveMinutesMs) coverMs = fiveMinutesMs;
      if (coverMs > 0) {
        if (s.bpm > 100) over100Ms += coverMs;
        if (s.bpm > 120) over120Ms += coverMs;
      }
    }

    if (s.bpm >= threshold) {
      if (!inEvent || s.timeMs > eventEndMs) {
        if (inEvent) closeEvent();
        inEvent = true;
        eventStartMs = s.timeMs;
        eventPeak = s.bpm;
      } else if (s.bpm > eventPeak) {
        eventPeak = s.bpm;
      }
      eventLastHighMs = s.timeMs;
      eventEndMs = s.timeMs + DailyHrSummary.spikeGapMs;
    }
  }
  if (inEvent) closeEvent();

  // Top 5 by peak desc; the sort is made deterministic on ties by
  // keeping the earlier start first (List.sort is not stable).
  final ranked = events.asMap().entries.toList()
    ..sort((a, b) {
      final byPeak = b.value.peakBpm.compareTo(a.value.peakBpm);
      return byPeak != 0 ? byPeak : a.key.compareTo(b.key);
    });
  final top = [
    for (final e in ranked.take(DailyHrSpikeSummary.maxStoredSpikeEvents))
      e.value,
  ];

  return DailyHrSpikeSummary(
    spikeCount: events.length,
    maxBpm: maxBpm,
    maxAtMs: maxAtMs,
    minutesOver100: (over100Ms / 60000).round(),
    minutesOver120: (over120Ms / 60000).round(),
    spikeEvents: top,
    allEventStarts: [for (final event in events) event.startMs],
  );
}

// ── Snapshot builders — native WeeklySnapshotAggregator ports ────────────

String _dateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Sleep: value = minutes/60 hours; null when mins is null or ≤ 0.
WeeklySnapshotMetricData buildSleepMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  Map<String, int> minsByDate,
) {
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    final mins = minsByDate[dateStrs[i]];
    points.add(DailySnapshotPoint(
      dateStr: dateStrs[i],
      dayLabel: dayLabels[i],
      value: (mins != null && mins > 0) ? mins / 60.0 : null,
    ));
  }
  final valid = points.map((p) => p.value).whereType<double>().toList();
  String avgText;
  String? emptyMsg;
  if (valid.isNotEmpty) {
    final avg = valid.reduce((a, b) => a + b) / valid.length;
    final h = avg.toInt();
    final m = ((avg - h) * 60).toInt();
    // R61 — compact sleep format via the single shared formatter
    // (founder ruling, Oct 15, 2026: `7h6m` everywhere). The h/m split
    // above keeps the native truncation semantics for the double-hours
    // average; only the rendering changed.
    avgText = '7-Day Avg: ${formatSleepMinutes(h * 60 + m)}';
  } else {
    avgText = 'Not enough sleep data yet';
    emptyMsg = 'Not enough sleep data yet';
  }
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.sleepHours,
    points: points,
    averageOrTotalText: avgText,
    emptyMessage: emptyMsg,
  );
}

/// Resting HR: null when bpm is null or ≤ 0.
WeeklySnapshotMetricData buildRestingHrMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  Map<String, int> bpmByDate,
) {
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    final bpm = bpmByDate[dateStrs[i]];
    points.add(DailySnapshotPoint(
      dateStr: dateStrs[i],
      dayLabel: dayLabels[i],
      value: (bpm != null && bpm > 0) ? bpm.toDouble() : null,
    ));
  }
  final valid = points.map((p) => p.value).whereType<double>().toList();
  String avgText;
  String? emptyMsg;
  if (valid.isNotEmpty) {
    avgText = '7-Day Avg: ${(valid.reduce((a, b) => a + b) / valid.length).toInt()} bpm';
  } else {
    avgText = 'No heart rate data logged past 7 days';
    emptyMsg = 'No heart rate data logged past 7 days';
  }
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.restingHeartRate,
    points: points,
    averageOrTotalText: avgText,
    emptyMessage: emptyMsg,
  );
}

/// HR spikes: count per day (0 is REAL); null input → could-not-load state.
WeeklySnapshotMetricData buildSpikesMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  Map<String, int>? countsByDate, {
  bool preserveUnknownDays = false,
}) {
  if (countsByDate == null || (preserveUnknownDays && countsByDate.isEmpty)) {
    return WeeklySnapshotMetricData(
      metric: SnapshotMetric.hrSpikes,
      points: [
        for (var i = 0; i < dateStrs.length; i++)
          DailySnapshotPoint(
              dateStr: dateStrs[i], dayLabel: dayLabels[i], value: null),
      ],
      averageOrTotalText: 'Could not load HR spike records',
      emptyMessage: 'Could not load HR spike records',
    );
  }
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    points.add(DailySnapshotPoint(
      dateStr: dateStrs[i],
      dayLabel: dayLabels[i],
      value: countsByDate[dateStrs[i]]?.toDouble() ??
          (preserveUnknownDays ? null : 0),
    ));
  }
  final total =
      points.fold<int>(0, (a, p) => a + (p.value?.toInt() ?? 0));
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.hrSpikes,
    points: points,
    averageOrTotalText: preserveUnknownDays && points.any((p) => p.value == null)
        ? 'Recorded Total: $total spikes'
        : '7-Day Total: $total spikes',
  );
}

/// Calories: null when kcal is null or ≤ 0.
WeeklySnapshotMetricData buildCaloriesMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  Map<String, int> kcalByDate,
) {
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    final kcal = kcalByDate[dateStrs[i]];
    points.add(DailySnapshotPoint(
      dateStr: dateStrs[i],
      dayLabel: dayLabels[i],
      value: (kcal != null && kcal > 0) ? kcal.toDouble() : null,
    ));
  }
  final valid = points.map((p) => p.value).whereType<double>().toList();
  String avgText;
  String? emptyMsg;
  if (valid.isNotEmpty) {
    avgText = '7-Day Total: ${valid.fold<double>(0, (a, b) => a + b).toInt()} kcal';
  } else {
    avgText = 'No calorie data logged past 7 days';
    emptyMsg = 'No calorie data logged past 7 days';
  }
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.calories,
    points: points,
    averageOrTotalText: avgText,
    emptyMessage: emptyMsg,
  );
}

/// Logs: per-day counts from entry timestamps (device-local); 0 is real.
WeeklySnapshotMetricData buildLogsMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  List<int> entryTimestampsMs, {
  DateTime? lastSyncedAt,
}) {
  final counts = <String, int>{};
  for (final t in entryTimestampsMs) {
    final key = _dateStr(DateTime.fromMillisecondsSinceEpoch(t));
    counts[key] = (counts[key] ?? 0) + 1;
  }
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    points.add(DailySnapshotPoint(
      dateStr: dateStrs[i],
      dayLabel: dayLabels[i],
      value: (counts[dateStrs[i]] ?? 0).toDouble(),
    ));
  }
  final total = points.fold<int>(0, (a, p) => a + (p.value?.toInt() ?? 0));
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.logs,
    points: points,
    averageOrTotalText: '7-Day Total: $total logs',
    lastSyncedAt: lastSyncedAt,
  );
}

/// Morning Score: the day's Daily Ranking (1–5) from the Home
/// "How are you feeling?" check-in. [rankingByDay] is keyed by ENERGY
/// day label ("YYYY-MM-DD", 04:00 local start) — the correlation
/// engine's `deriveFeelingByDay` output, the app's own derivation:
/// the check-in entry for an energy day, newest wins when several
/// match. The snapshot window's calendar dates read the same labels,
/// which is exactly how entry-derived series join everywhere else
/// in the app (correlation engine day-key rule, spec §2.2).
///
/// A day with no check-in is a null point: the line chart breaks
/// there (a gap) and the day is never plotted as 0 and never
/// interpolated — a missing ranking is missing data, not a score.
/// Values outside 1–5 are dropped to null defensively (the stored
/// body only ever carries 1–5; anything else is not a ranking).
WeeklySnapshotMetricData buildMorningScoreMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  Map<String, int> rankingByDay,
) {
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    final ranking = rankingByDay[dateStrs[i]];
    points.add(DailySnapshotPoint(
      dateStr: dateStrs[i],
      dayLabel: dayLabels[i],
      value: (ranking != null && ranking >= 1 && ranking <= 5)
          ? ranking.toDouble()
          : null,
    ));
  }
  final valid = points.map((p) => p.value).whereType<double>().toList();
  String avgText;
  String? emptyMsg;
  if (valid.isNotEmpty) {
    final avg = valid.reduce((a, b) => a + b) / valid.length;
    avgText = '7-Day Avg: ${_formatScoreAverage(avg)} / 5';
  } else {
    avgText = 'No morning scores logged past 7 days';
    emptyMsg = 'No morning scores logged past 7 days';
  }
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.morningScore,
    points: points,
    averageOrTotalText: avgText,
    emptyMessage: emptyMsg,
  );
}

/// Score averages read naturally: whole numbers without a trailing
/// ".0", otherwise one decimal (4 → "4", 3.43 → "3.4") — the
/// Daily Score screen's baseline formatting rule.
String _formatScoreAverage(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// Habits: pct = completed/total*100 per day (completed when dateStr ∈
/// habit.logs); mirrors the native aggregator including its messages.
WeeklySnapshotMetricData buildHabitsMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  List<HabitDto> habits,
  bool initialized,
) {
  if (!initialized) {
    return WeeklySnapshotMetricData(
      metric: SnapshotMetric.habitCompletion,
      points: [
        for (var i = 0; i < dateStrs.length; i++)
          DailySnapshotPoint(
              dateStr: dateStrs[i], dayLabel: dayLabels[i], value: null),
      ],
      averageOrTotalText: 'Loading habits...',
    );
  }
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    if (habits.isEmpty) {
      points.add(DailySnapshotPoint(
          dateStr: dateStrs[i], dayLabel: dayLabels[i], value: null));
    } else {
      final completed = habits.where((h) => h.logs.contains(dateStrs[i])).length;
      points.add(DailySnapshotPoint(
        dateStr: dateStrs[i],
        dayLabel: dayLabels[i],
        value: (completed / habits.length) * 100.0,
      ));
    }
  }
  final valid = points.map((p) => p.value).whereType<double>().toList();
  String avgText;
  String? emptyMsg;
  if (valid.isNotEmpty) {
    avgText =
        '7-Day Completion: ${(valid.reduce((a, b) => a + b) / valid.length).toInt()}%';
  } else {
    avgText = 'No habits configured';
  }
  if (habits.isEmpty) {
    emptyMsg = 'No habits configured';
  } else if (valid.isEmpty) {
    emptyMsg = 'No habit logs past 7 days';
  }
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.habitCompletion,
    points: points,
    averageOrTotalText: avgText,
    emptyMessage: emptyMsg,
  );
}

/// Blood pressure: per-day average sys/dia (HC + manual combined, grouped
/// device-local). No records at all → the native not-available state.
WeeklySnapshotMetricData buildBpMetric(
  List<String> dateStrs,
  List<String> dayLabels,
  List<BpRecord> records,
) {
  if (records.isEmpty) {
    return WeeklySnapshotMetricData(
      metric: SnapshotMetric.bloodPressure,
      points: [
        for (var i = 0; i < dateStrs.length; i++)
          DailySnapshotPoint(
              dateStr: dateStrs[i], dayLabel: dayLabels[i], value: null),
      ],
      averageOrTotalText: 'No blood pressure records found',
      isAvailable: false,
      emptyMessage: 'No blood pressure records found',
    );
  }
  final grouped = <String, List<BpRecord>>{};
  for (final r in records) {
    final key = _dateStr(DateTime.fromMillisecondsSinceEpoch(r.timeEpochMs));
    (grouped[key] ??= []).add(r);
  }
  final points = <DailySnapshotPoint>[];
  for (var i = 0; i < dateStrs.length; i++) {
    final dayRecords = grouped[dateStrs[i]];
    if (dayRecords == null || dayRecords.isEmpty) {
      points.add(DailySnapshotPoint(
          dateStr: dateStrs[i], dayLabel: dayLabels[i], value: null));
    } else {
      final avgSys =
          dayRecords.fold<int>(0, (a, r) => a + r.systolic) / dayRecords.length;
      final avgDia =
          dayRecords.fold<int>(0, (a, r) => a + r.diastolic) / dayRecords.length;
      points.add(DailySnapshotPoint(
        dateStr: dateStrs[i],
        dayLabel: dayLabels[i],
        value: avgSys,
        secondaryValue: avgDia,
      ));
    }
  }
  final validSys = points.map((p) => p.value).whereType<double>().toList();
  final validDia =
      points.map((p) => p.secondaryValue).whereType<double>().toList();
  String avgText;
  String? emptyMsg;
  if (validSys.isNotEmpty && validDia.isNotEmpty) {
    avgText =
        '7-Day Avg: ${(validSys.reduce((a, b) => a + b) / validSys.length).toInt()}/${(validDia.reduce((a, b) => a + b) / validDia.length).toInt()} mmHg';
  } else {
    avgText = 'No blood pressure data logged past 7 days';
  }
  if (validSys.isEmpty) {
    emptyMsg = 'No blood pressure data logged past 7 days';
  }
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.bloodPressure,
    points: points,
    averageOrTotalText: avgText,
    emptyMessage: emptyMsg,
  );
}
