import 'package:tabs_lab/src/data/health_data.dart';

/// Ship marker (Heart screen fix, Dec 2, 2026) — the string the
/// ship gate greps for in every ABI's libapp.so to prove this fix
/// is in the built AAB (the appointmentPrepAutoV1 pattern).
/// REFERENCED from reachable code — spike_report_pdf.dart passes
/// it as the export document's keywords (the designedReportPdfV1
/// pattern); an unreferenced const is tree-shaken out of the AOT
/// binary and the gate would miss (Vera F-2).
const String heartScreenFixMarker = 'heartScreenFixV1';

/// Ship marker (Heart Instant Load, Dec 6, 2026) — the string
/// the ship gate greps for in every ABI's libapp.so to prove
/// the instant-load fix (local day-series store, delta reads,
/// query-layer chart aggregates) is in the built AAB.
/// REFERENCED from reachable code — heart_day_series_store.dart
/// writes it as the persisted index's format tag on every
/// persist, so it cannot be tree-shaken out.
const String heartInstantLoadMarker = 'heart_instant_load_v1';

/// Ship marker (Heart History Cache, Dec 6, 2026) — the string
/// the ship gate greps for in every ABI's libapp.so to prove
/// the finalized-day detail cache (per-day paint bundles,
/// summary-only verdicts, backfill) is in the built AAB.
/// REFERENCED from reachable code — heart_day_detail_store.dart
/// writes it as the persisted files' format tag on every
/// persist, so it cannot be tree-shaken out.
const String heartHistoryCacheMarker = 'heart_history_cache_v1';

/// Minute buckets computed from a day's valid raw samples in
/// Dart (Heart History Cache, Dec 6, 2026): per wall-clock
/// minute, the samples' own average / min / max — the same
/// statistics Health Connect's aggregate API returns for the
/// same samples (the readHrMinuteAggregates bridge read),
/// grouped here so a finalized day's chart series can be
/// stored without keeping the raw samples. A minute with no
/// valid sample produces no bucket; no value is invented.
List<HrMinuteBucket> hrMinuteBucketsFromSamples(
    List<HrSample> samples) {
  final valid = validHrSamples(samples);
  final out = <HrMinuteBucket>[];
  var minuteStart = -1;
  var sum = 0;
  var count = 0;
  var minBpm = 0;
  var maxBpm = 0;
  void flush() {
    if (count == 0) return;
    out.add(HrMinuteBucket(
      timeMs: minuteStart,
      avgBpm: sum / count,
      minBpm: minBpm,
      maxBpm: maxBpm,
    ));
  }

  for (final s in valid) {
    final m = s.timeMs - (s.timeMs % 60000);
    if (m != minuteStart) {
      flush();
      minuteStart = m;
      sum = 0;
      count = 0;
      minBpm = s.bpm;
      maxBpm = s.bpm;
    }
    sum += s.bpm;
    count++;
    if (s.bpm < minBpm) minBpm = s.bpm;
    if (s.bpm > maxBpm) maxBpm = s.bpm;
  }
  flush();
  return out;
}

/// Chart points synthesized from Health Connect minute
/// aggregates (Heart Instant Load, Dec 6, 2026): per bucket,
/// the average at the bucket start, then the bucket max, then
/// the bucket min — every plotted value is a statistic Health
/// Connect itself computed from that minute's real samples;
/// nothing is interpolated and no value is invented. Feeds
/// ONLY the pattern chart's painter while a day has no local
/// raw series; the raw series replaces these points the
/// moment it lands, and no card value, average, or spike
/// figure is ever derived from them.
List<HrSample> hrBucketChartPoints(List<HrMinuteBucket> buckets) {
  final out = <HrSample>[];
  for (final b in buckets) {
    out.add(HrSample(timeMs: b.timeMs, bpm: b.avgBpm.round()));
    out.add(HrSample(timeMs: b.timeMs + 20000, bpm: b.maxBpm));
    out.add(HrSample(timeMs: b.timeMs + 40000, bpm: b.minBpm));
  }
  return out;
}

/// Round 25 — pure logic for the Heart screen, ported from the native
/// Heart screen's OWN code paths (not the weekly-snapshot summary):
///
/// - Summary card: `FitbitViewModel.syncFromHealthConnect` /
///   `fetchHeartRateForDate` (FitbitViewModel.kt) — awake/asleep split
///   computed inline there.
/// - Spikes card: the `todaySpikes` block inside `FitbitScreen.kt`.
/// - Spike review list: `HeartSpikeReviewScreen.kt`'s detection block.
///
/// AWAKE WINDOW UNIFIED (Round 26, founder decision Oct 12, 2026):
/// the awake/daytime heart-rate window is **7 AM–11 PM everywhere** —
/// the Heart screen's ViewModel splits awake/asleep by device-local
/// hour **7..22 awake** / **23..6 asleep** (`h in 7..22`,
/// `h >= 23 || h < 7`), and `daytimeHeartRateAvg` in health_data.dart
/// (the Home/snapshot surfaces) now uses the same 7..22 window. This
/// supersedes the older 7 AM–10 PM (7..21) snapshot rule; the Heart
/// tab and the snapshot surfaces now agree on the 22:00–22:59 hour.
///
/// FOUNDER HARD RULES (non-negotiable):
/// - A 0 bpm sample is a failed read — filtered out BEFORE every
///   computation here, so it is never charted, averaged, counted, or
///   (via HeartDataCache) cached. Native's HC read does not filter
///   zeros; the founder rule wins.
/// - Missing data → null → the UI's "--" states. Never invented.

/// The valid (bpm > 0) samples, ascending by time. Every public
/// function in this file runs its input through this first.
List<HrSample> validHrSamples(List<HrSample> samples) {
  final valid = samples.where((s) => s.bpm > 0).toList()
    ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return valid;
}

int _hourOf(int timeMs) => DateTime.fromMillisecondsSinceEpoch(timeMs).hour;

/// A half-open time span, used for the day's real sleep sessions.
typedef HrInterval = ({int startMs, int endMs});

/// The most time a single reading is allowed to stand for when the
/// awake/asleep averages are time-weighted (Dec 30, 2026).
///
/// WHY WEIGHTING (founder ask, Dec 30, 2026 — "make the average more
/// accurate"): Health Connect does not sample evenly. A watch writes
/// a reading every few seconds during a workout and one every few
/// minutes at rest, so a plain mean of the samples is really a mean
/// of *sampling density* — one hard hour can outvote eight calm ones.
/// Each reading is therefore weighted by the time it represents (half
/// the gap to the reading before plus half the gap to the one after),
/// which is the same number a reading-per-minute series would give.
/// The cap keeps a lone reading either side of a long gap (the watch
/// off the wrist) from standing for hours it did not measure.
const int hrSampleWeightCapMs = 5 * 60 * 1000;

bool _inAnyInterval(int timeMs, List<HrInterval> intervals) {
  for (final i in intervals) {
    if (timeMs >= i.startMs && timeMs < i.endMs) return true;
  }
  return false;
}

/// Per-sample weights over the WHOLE valid series: the span of time
/// each reading stands for, capped at [hrSampleWeightCapMs] on either
/// side. Computed over the whole series (not the selected window) so
/// that filtering out the asleep samples cannot stretch an awake
/// reading's weight across the gap they left.
List<double> hrSampleWeights(List<HrSample> valid) {
  final n = valid.length;
  if (n == 0) return const <double>[];
  if (n == 1) return const <double>[1];
  double gap(int a, int b) {
    final g = (valid[b].timeMs - valid[a].timeMs).toDouble();
    if (g <= 0) return 0;
    return g > hrSampleWeightCapMs ? hrSampleWeightCapMs.toDouble() : g;
  }

  final out = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final prev = i == 0 ? 0.0 : gap(i - 1, i);
    final next = i == n - 1 ? 0.0 : gap(i, i + 1);
    out[i] = (prev + next) / 2;
  }
  return out;
}

/// Time-weighted mean of the samples [keep] selects, truncated to int
/// like the native average it replaces. Falls back to the plain mean
/// when every selected weight is zero (e.g. one reading, or several
/// sharing a timestamp). Null when nothing is selected.
int? _weightedAvgOrNull(
    List<HrSample> valid, bool Function(HrSample) keep) {
  final weights = hrSampleWeights(valid);
  var wSum = 0.0;
  var wTotal = 0.0;
  var plainSum = 0;
  var count = 0;
  for (var i = 0; i < valid.length; i++) {
    final s = valid[i];
    if (!keep(s)) continue;
    count++;
    plainSum += s.bpm;
    wSum += s.bpm * weights[i];
    wTotal += weights[i];
  }
  if (count == 0) return null;
  if (wTotal <= 0) return (plainSum / count).toInt();
  return (wSum / wTotal).toInt();
}

/// "Awake average" — the mean heart rate of the day's waking hours.
///
/// Two corrections over the older native behavior (Dec 30, 2026):
/// - time-weighted, see [hrSampleWeightCapMs];
/// - [sleepIntervals] (the day's real Health Connect sleep sessions,
///   when they could be read) are excluded, so a lie-in past 7 AM or
///   an afternoon nap no longer counts as awake. With no sleep
///   sessions to hand, the clock window alone decides, exactly as
///   before.
///
/// The window is still device-local hour 7..22. NO fallback when the
/// window is empty (the UI shows "-- bpm").
int? heartAwakeAverage(List<HrSample> samples,
    {List<HrInterval> sleepIntervals = const []}) {
  final valid = validHrSamples(samples);
  return _weightedAvgOrNull(valid, (s) {
    final h = _hourOf(s.timeMs);
    if (h < 7 || h > 22) return false;
    return !_inAnyInterval(s.timeMs, sleepIntervals);
  });
}

/// "Asleep" average — the hours the awake average leaves out: the
/// 23..6 clock window, plus any sample inside a real sleep session
/// from [sleepIntervals]. Time-weighted like the awake average.
/// Null when the window is empty ("Asleep -- bpm").
int? heartAsleepAverage(List<HrSample> samples,
    {List<HrInterval> sleepIntervals = const []}) {
  final valid = validHrSamples(samples);
  return _weightedAvgOrNull(valid, (s) {
    final h = _hourOf(s.timeMs);
    if (h >= 23 || h < 7) return true;
    return _inAnyInterval(s.timeMs, sleepIntervals);
  });
}

/// Peak bpm of the day (native: `maxOfOrNull { it.second }`), or null.
int? heartPeakBpm(List<HrSample> samples) {
  final valid = validHrSamples(samples);
  if (valid.isEmpty) return null;
  return valid.map((s) => s.bpm).reduce((a, b) => a > b ? a : b);
}

/// 10th-percentile baseline — native (both FitbitScreen.kt and
/// HeartSpikeReviewScreen.kt): sorted bpms, index
/// `(size * 0.10).toInt().coerceAtLeast(0)`. Null when empty.
int? heartBaselineP10(List<HrSample> samples) {
  final valid = validHrSamples(samples);
  if (valid.isEmpty) return null;
  final sorted = valid.map((s) => s.bpm).toList()..sort();
  var idx = (sorted.length * 0.10).toInt();
  if (idx < 0) idx = 0;
  if (idx > sorted.length - 1) idx = sorted.length - 1;
  return sorted[idx];
}

/// `SimpleDateFormat("h:mm a")` — e.g. "9:05 AM", "12:00 PM".
String formatHrTime(int timeMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(timeMs);
  final suffix = dt.hour < 12 ? 'AM' : 'PM';
  var h = dt.hour % 12;
  if (h == 0) h = 12;
  final m = dt.minute.toString().padLeft(2, '0');
  return '$h:$m $suffix';
}

/// Date-pill label — native FitbitScreen `displayDateLabel`: "Today"
/// for today, else `MMM d` (e.g. "Oct 3") for a "YYYY-MM-DD" string.
String heartDateLabel(String dateStr, String todayStr) {
  if (dateStr == 'today' || dateStr == todayStr) return 'Today';
  final parts = dateStr.split('-');
  if (parts.length == 3) {
    final month = int.tryParse(parts[1]) ?? 0;
    final day = int.tryParse(parts[2]) ?? 0;
    const months = [
      '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    if (month >= 1 && month <= 12 && day >= 1) return '${months[month]} $day';
  }
  return dateStr;
}

/// The Health Connect row subtitle. Native hardcodes the literal
/// "Synced 2 min ago" (FitbitScreen.kt) — it is NOT derived from any
/// timestamp. This port derives it honestly from the last successful
/// load instead (founder rule: no invented values): null → the honest
/// "Not synced yet".
String formatSyncedAgo(DateTime? lastSyncAt, DateTime now) {
  if (lastSyncAt == null) return 'Not synced yet';
  final diff = now.difference(lastSyncAt);
  if (diff.isNegative || diff.inMinutes < 1) return 'Synced just now';
  if (diff.inMinutes < 60) {
    return diff.inMinutes == 1
        ? 'Synced 1 min ago'
        : 'Synced ${diff.inMinutes} min ago';
  }
  if (diff.inHours < 24) {
    return diff.inHours == 1
        ? 'Synced 1 hr ago'
        : 'Synced ${diff.inHours} hr ago';
  }
  return diff.inDays == 1
      ? 'Synced 1 day ago'
      : 'Synced ${diff.inDays} days ago';
}

/// Load classification — native FitbitScreen.kt thresholds, verbatim:
/// High when max ≥ 130 or count ≥ 5; Moderate when max ≥ 110 or
/// count ≥ 2; otherwise Normal. Empty data (max 0, count 0) → Normal.
String heartLoadLevel({required int maxBpm, required int spikeCount}) {
  if (maxBpm >= 130 || spikeCount >= 5) return 'High load';
  if (maxBpm >= 110 || spikeCount >= 2) return 'Moderate load';
  return 'Normal load';
}

/// Spikes-card summary — verbatim port of the `todaySpikes` block in
/// FitbitScreen.kt:
///
/// - readings sorted; max = last; p10 = sorted[(size * 0.10).toInt()];
///   largest jump ("delta") = max − p10 (a GLOBAL max-vs-baseline
///   figure, not a per-event jump).
/// - spike count: walk samples in time order; a sample ≥ 100 starts a
///   new event when not already in one OR when its timestamp is after
///   `eventEndMs`; every ≥100 sample sets
///   `eventEndMs = t + 5 minutes`. So an event absorbs ≥100 samples
///   that arrive within 5 minutes of the previous ≥100 sample.
///
/// Empty input → all zeros (native's `listOf(0, 0, 0, 0)`), which the
/// UI renders as "--" / 0 / Normal load.
class HeartSpikesCardSummary {
  final int maxBpm;
  final int spikeCount;
  final int maxDelta; // max − p10
  final int baselineP10;

  const HeartSpikesCardSummary({
    required this.maxBpm,
    required this.spikeCount,
    required this.maxDelta,
    required this.baselineP10,
  });

  String get loadLevel =>
      heartLoadLevel(maxBpm: maxBpm, spikeCount: spikeCount);
}

HeartSpikesCardSummary computeHeartSpikesCard(List<HrSample> samples) {
  final valid = validHrSamples(samples);
  if (valid.isEmpty) {
    return const HeartSpikesCardSummary(
        maxBpm: 0, spikeCount: 0, maxDelta: 0, baselineP10: 0);
  }
  final sortedBpms = valid.map((s) => s.bpm).toList()..sort();
  final max = sortedBpms.last;
  var p10Idx = (sortedBpms.length * 0.10).toInt();
  if (p10Idx < 0) p10Idx = 0;
  final p10 = sortedBpms[p10Idx];

  final spikeCount = _groupCanonicalSpikeEvents(valid, p10).length;
  return HeartSpikesCardSummary(
    maxBpm: max,
    spikeCount: spikeCount,
    maxDelta: max - p10,
    baselineP10: p10,
  );
}

/// One spike event for the review list — port of native
/// `SpikeEventInfo` (HeartSpikeReviewScreen.kt). [source] is always
/// "Health Connect" in native.
class SpikeEvent {
  final int startTimeMs;
  final int endTimeMs; // timestamp of the LAST ≥100 sample in the event
  final int peakBpm;
  final int jumpDelta; // max(0, peak − p10 baseline)
  final String source;

  const SpikeEvent({
    required this.startTimeMs,
    required this.endTimeMs,
    required this.peakBpm,
    required this.jumpDelta,
    this.source = 'Health Connect',
  });

  /// Native: `maxOf(1, ((end − start) / 60000).toInt())`.
  int get durationMins {
    final mins = (endTimeMs - startTimeMs) ~/ 60000;
    return mins < 1 ? 1 : mins;
  }
}

/// Canonical event grouping for full raw day samples, in chronological
/// order. Shared by the Heart card, review and PDF; the daily sync uses
/// the same inclusive five-minute gap and 100-bpm threshold.
List<SpikeEvent> canonicalSpikeEventsInTimeOrder(List<HrSample> samples) {
  final valid = validHrSamples(samples);
  if (valid.isEmpty) return const [];
  return _groupCanonicalSpikeEvents(valid, heartBaselineP10(valid) ?? 60);
}

List<SpikeEvent> _groupCanonicalSpikeEvents(
    List<HrSample> valid, int baseline) {
  final detected = <SpikeEvent>[];
  var startMs = 0;
  var peakBpm = 0;
  var endMs = 0;
  var inEvent = false;

  void closeEvent() {
    final jump = peakBpm - baseline;
    detected.add(SpikeEvent(
      startTimeMs: startMs,
      endTimeMs: endMs,
      peakBpm: peakBpm,
      jumpDelta: jump < 0 ? 0 : jump,
    ));
  }

  for (final s in valid) {
    if (s.bpm >= DailyHrSummary.spikeThresholdBpm) {
      if (!inEvent || s.timeMs > endMs + DailyHrSummary.spikeGapMs) {
        if (inEvent) closeEvent();
        inEvent = true;
        startMs = s.timeMs;
        peakBpm = s.bpm;
      } else if (s.bpm > peakBpm) {
        peakBpm = s.bpm;
      }
      endMs = s.timeMs;
    }
  }
  if (inEvent) closeEvent();
  return detected;
}

List<SpikeEvent> _rankSpikeEvents(List<SpikeEvent> events) =>
    [...events]..sort((a, b) {
      final peak = b.peakBpm.compareTo(a.peakBpm);
      return peak != 0 ? peak : a.startTimeMs.compareTo(b.startTimeMs);
    });

/// Review event list (peak-ranked with chronological tie-break). Grouping
/// must agree with the Heart card, daily sync, watch and PDF. The old
/// review-only three-minute split produced different totals.
List<SpikeEvent> detectSpikeEvents(List<HrSample> samples) =>
    _rankSpikeEvents(canonicalSpikeEventsInTimeOrder(samples));

/// A finalized detail bundle contains the FULL legacy review event extents
/// (not the top-five summary sample): starts, last high readings, peaks and
/// jumps. The old three-minute review could split a true five-minute event.
/// Merge only known adjoining extents; do not invent missing samples,
/// peaks, coverage or events. Reject any inconsistent/incomplete bundle,
/// rather than forcing it to agree with the stored card count.
List<SpikeEvent>? reconcileFinalizedSpikeEvents(
    List<SpikeEvent> saved, HeartSpikesCardSummary card) {
  if (saved.isEmpty) return card.spikeCount == 0 ? const [] : null;
  if (card.spikeCount <= 0 || saved.length < card.spikeCount) return null;
  final sorted = [...saved]..sort((a,b) => a.startTimeMs.compareTo(b.startTimeMs));
  final merged = <SpikeEvent>[];
  for (final event in sorted) {
    if (event.startTimeMs > event.endTimeMs ||
        event.peakBpm < DailyHrSummary.spikeThresholdBpm ||
        event.peakBpm > card.maxBpm || event.jumpDelta < 0) {
      return null;
    }
    final expectedJump = event.peakBpm - card.baselineP10;
    if (event.jumpDelta != (expectedJump > 0 ? expectedJump : 0)) return null;
    if (merged.isEmpty) {
      merged.add(event);
      continue;
    }
    final previous = merged.last;
    if (event.startTimeMs <= previous.endTimeMs) return null;
    if (event.startTimeMs - previous.endTimeMs <= DailyHrSummary.spikeGapMs) {
      if (event.source != previous.source) return null;
      // Every endpoint and peak is from an existing recorded event.
      final higher = event.peakBpm > previous.peakBpm ? event : previous;
      merged[merged.length - 1] = SpikeEvent(
        startTimeMs: previous.startTimeMs,
        endTimeMs: event.endTimeMs,
        peakBpm: higher.peakBpm,
        jumpDelta: higher.jumpDelta,
        source: previous.source,
      );
    } else {
      merged.add(event);
    }
  }
  final peak = merged.map((e) => e.peakBpm).reduce((a,b) => a > b ? a : b);
  if (merged.length != card.spikeCount || peak != card.maxBpm) return null;
  return _rankSpikeEvents(merged);
}

/// Context readings around a spike (native review expansion):
/// samples within [start − 10 min, end + 10 min], time order.
List<HrSample> spikeContextReadings(List<HrSample> samples, SpikeEvent spike) =>
    spikeContextReadingsFromSorted(validHrSamples(samples), spike);

/// Same inclusive context window on an already validated, time-sorted day.
List<HrSample> spikeContextReadingsFromSorted(
  List<HrSample> valid,
  SpikeEvent spike,
) {
  int firstAtOrAfter(int timeMs) {
    var left = 0;
    var right = valid.length;
    while (left < right) {
      final mid = (left + right) ~/ 2;
      if (valid[mid].timeMs < timeMs) {
        left = mid + 1;
      } else {
        right = mid;
      }
    }
    return left;
  }

  const contextMs = 10 * 60 * 1000;
  return valid.sublist(
    firstAtOrAfter(spike.startTimeMs - contextMs),
    firstAtOrAfter(spike.endTimeMs + contextMs + 1),
  );
}

/// Perf package (Nov 2, 2026) — display-only downsampling of a raw
/// HR series for the pattern chart. The bridge returns EVERY sample
/// for the day (a dense watch day is thousands of points for a
/// ~300 px-wide plot); the painter now draws this bucketed series
/// instead. Each time bucket contributes its minimum and maximum
/// sample (in time order), so:
/// - the output has at most [maxPoints] points,
/// - the day's peak sample survives EXACTLY (it is its bucket's max,
///   keeping its own timestamp — the chart's peak marker is
///   unchanged),
/// - no value is invented: every output point is a real sample.
///
/// This is a CHART input only. The cards, the spike computations
/// (card and review's canonical 5-minute window) and every average
/// keep running on the full
/// raw series in [HeartDayData] — their semantics do not move.
List<HrSample> downsampleHrForChart(List<HrSample> samples, int maxPoints) {
  final valid = validHrSamples(samples);
  if (maxPoints < 2 || valid.length <= maxPoints) return valid;
  // Floor: two points per bucket must never exceed an odd cap.
  final bucketCount = maxPoints ~/ 2;
  final startMs = valid.first.timeMs;
  final span = valid.last.timeMs - startMs;
  final out = <HrSample>[];
  var bucket = -1;
  HrSample? lo;
  HrSample? hi;
  void flush() {
    final l = lo;
    final h = hi;
    if (l == null || h == null) return;
    // Identity, not timestamp: two readings can share an instant, and
    // the higher one must not be dropped.
    if (identical(l, h)) {
      out.add(l);
    } else if (l.timeMs < h.timeMs) {
      out
        ..add(l)
        ..add(h);
    } else {
      out
        ..add(h)
        ..add(l);
    }
  }

  for (final s in valid) {
    final b = ((s.timeMs - startMs) * bucketCount) ~/ (span + 1);
    if (b != bucket) {
      flush();
      bucket = b;
      lo = s;
      hi = s;
    } else {
      if (s.bpm < lo!.bpm) lo = s;
      if (s.bpm > hi!.bpm) hi = s;
    }
  }
  flush();
  return out;
}

/// The Heart pattern chart's input: [downsampleHrForChart] capped at
/// two points per horizontal pixel of the chart's actual width, so
/// each pixel column can still show its low and its high.
List<HrSample> heartChartPoints(List<HrSample> samples, double chartWidth) {
  final cap = (chartWidth * 2).floor();
  return downsampleHrForChart(samples, cap < 2 ? 2 : cap);
}

/// Everything the Heart screen renders for one date, derived from the
/// raw samples in one pass.
class HeartDayData {
  /// Valid (bpm > 0) samples, ascending — the ONLY series the chart,
  /// cards, and review ever see.
  final List<HrSample> samples;
  final int? awakeAvg;
  final int? asleepAvg;
  final HrSample? latest;
  final int? peakBpm;
  final HeartSpikesCardSummary spikesCard;
  final List<SpikeEvent> spikeEvents;

  /// Heart store-first fix (Nov 24, 2026): true when this data was
  /// built from a HealthHistoryStore summary row because no intraday
  /// series for the date is on the phone. The summary fields
  /// (spike count, max HR, minutes-over, resting HR) are real stored
  /// values; the chart has nothing to draw and the screen marks it
  /// stored-summary-only instead of rendering an empty day.
  final bool storedSummaryOnly;

  /// The stored summary's own fields, carried for surfaces that
  /// render them directly (Spike Review's stored count, the pattern
  /// card's minutes-over line). Null on series-derived data.
  final int? storedSpikeCount;
  final int? storedMaxHrBpm;
  final int? storedMinutesOver100;
  final int? storedMinutesOver120;
  final int? storedRestingHrBpm;

  /// Heart History Cache (Dec 6, 2026): true when this data was
  /// built from a finalized day's stored detail bundle
  /// (HeartDayDetailStore) — the day's one completed fetch was
  /// computed into stored values (summaries, spikes card, spike
  /// events) and the raw series was not kept, so [samples] is
  /// empty while every value is EXAMINED data from that read.
  /// Spike Review renders the bundle's stored events for such
  /// a day instead of re-deriving events from samples it does
  /// not have.
  final bool finalizedDetail;

  const HeartDayData({
    required this.samples,
    required this.awakeAvg,
    required this.asleepAvg,
    required this.latest,
    required this.peakBpm,
    required this.spikesCard,
    required this.spikeEvents,
    this.storedSummaryOnly = false,
    this.storedSpikeCount,
    this.storedMaxHrBpm,
    this.storedMinutesOver100,
    this.storedMinutesOver120,
    this.storedRestingHrBpm,
    this.finalizedDetail = false,
  });

  factory HeartDayData.fromSamples(List<HrSample> raw,
      {List<HrInterval> sleepIntervals = const []}) {
    final valid = validHrSamples(raw);
    return HeartDayData(
      samples: valid,
      awakeAvg: heartAwakeAverage(valid, sleepIntervals: sleepIntervals),
      asleepAvg: heartAsleepAverage(valid, sleepIntervals: sleepIntervals),
      latest: valid.isEmpty ? null : valid.last,
      peakBpm: heartPeakBpm(valid),
      spikesCard: computeHeartSpikesCard(valid),
      spikeEvents: detectSpikeEvents(valid),
    );
  }

  /// The same day with its two averages recomputed against the
  /// day's real sleep sessions (Dec 30, 2026). Used when the sleep
  /// read lands after the series has already painted; a day with no
  /// series of its own (a stored summary or a finalized bundle) has
  /// nothing to recompute and is returned unchanged.
  HeartDayData withSleepIntervals(List<HrInterval> sleepIntervals) {
    if (samples.isEmpty) return this;
    return HeartDayData(
      samples: samples,
      awakeAvg: heartAwakeAverage(samples, sleepIntervals: sleepIntervals),
      asleepAvg: heartAsleepAverage(samples, sleepIntervals: sleepIntervals),
      latest: latest,
      peakBpm: peakBpm,
      spikesCard: spikesCard,
      spikeEvents: spikeEvents,
      storedSummaryOnly: storedSummaryOnly,
      storedSpikeCount: storedSpikeCount,
      storedMaxHrBpm: storedMaxHrBpm,
      storedMinutesOver100: storedMinutesOver100,
      storedMinutesOver120: storedMinutesOver120,
      storedRestingHrBpm: storedRestingHrBpm,
      finalizedDetail: finalizedDetail,
    );
  }

  /// Builds the renderable day from a stored summary row's fields
  /// (HealthHistoryStore's DailyBiometrics heart fields) when no raw
  /// series exists for the date. Only values the store actually
  /// holds are carried — awake/asleep averages and the latest
  /// reading have no stored equivalent and stay null (the UI's
  /// honest "--" for those two fields); the spike card is built
  /// from the stored count/max, with the stored resting HR as the
  /// baseline stand-in for the largest-jump figure (max − resting,
  /// floored at 0).
  ///
  /// Vera Condition 1a (Nov 24, 2026): a NULL stored spike count is
  /// an UNEXAMINED day — the store never recorded a count, so none
  /// may be rendered. [HeartSpikesCardSummary.spikeCount] is
  /// non-nullable and carries 0 as a numeric placeholder in that
  /// case; it is NOT data. Consumers must gate every count /
  /// load-level claim on [hasExaminedSpikeData] (or equivalently on
  /// [storedSpikeCount] being non-null) — exactly the discipline
  /// Juno's label addendum applies to the stored-summary metrics,
  /// extended to the spike-count claim itself. A stored count of 0
  /// IS examined data and may render as 0.
  factory HeartDayData.fromStoredSummary({
    int? spikeCount,
    int? maxHrBpm,
    int? minutesOver100,
    int? minutesOver120,
    int? restingHrBpm,
    List<HrSpikeEvent>? storedSpikeEvents,
  }) {
    final maxBpm = maxHrBpm ?? 0;
    final baseline = restingHrBpm ?? 0;
    final delta = maxBpm > baseline ? maxBpm - baseline : 0;
    // Heart fix F5 — the store row's saved spike events ride
    // through as review events instead of being discarded: the
    // end is the stored event's own extent (start + duration),
    // and the jump is peak − resting baseline floored at 0,
    // matching this summary path's own card arithmetic above.
    // STORED ORDER IS PRESERVED VERBATIM (Juno F5 ruling §2:
    // "Do not re-sort") — storage already ranks the saved top
    // list by peak descending, ties by earlier start, and the
    // review renders the list exactly as persisted.
    final events = <SpikeEvent>[
      for (final e in storedSpikeEvents ?? const <HrSpikeEvent>[])
        SpikeEvent(
          startTimeMs: e.startMs,
          endTimeMs: e.startMs + e.durationMinutes * 60000,
          peakBpm: e.peakBpm,
          jumpDelta: e.peakBpm > baseline ? e.peakBpm - baseline : 0,
        ),
    ];
    return HeartDayData(
      samples: const [],
      awakeAvg: null,
      asleepAvg: null,
      latest: null,
      peakBpm: maxHrBpm,
      spikesCard: HeartSpikesCardSummary(
        maxBpm: maxBpm,
        spikeCount: spikeCount ?? 0,
        maxDelta: delta,
        baselineP10: baseline,
      ),
      spikeEvents: events,
      storedSummaryOnly: true,
      storedSpikeCount: spikeCount,
      storedMaxHrBpm: maxHrBpm,
      storedMinutesOver100: minutesOver100,
      storedMinutesOver120: minutesOver120,
      storedRestingHrBpm: restingHrBpm,
    );
  }

  /// True when this data carries anything renderable as the day's
  /// data: a non-empty series, or a stored summary row's heart
  /// fields. The Heart screen's honest-resolution states key off
  /// this — a day with neither is "no stored data", never a
  /// placeholder day.
  bool get hasRenderableData =>
      samples.isNotEmpty ||
      storedSpikeCount != null ||
      storedMaxHrBpm != null;

  /// True when the spikes card's count / load-level claims are
  /// backed by EXAMINED data (Juno §4 all-clear gate; Vera
  /// Condition 1): a non-empty valid series was actually examined,
  /// or the store recorded a spike count for the date (a stored 0
  /// included — it is recorded data). An empty series with no
  /// stored count is an unexamined day, whatever the reason the
  /// series is empty, and backs no zero-spike or load-level claim.
  bool get hasExaminedSpikeData =>
      samples.isNotEmpty || storedSpikeCount != null || finalizedDetail;

  static const empty = HeartDayData(
    samples: [],
    awakeAvg: null,
    asleepAvg: null,
    latest: null,
    peakBpm: null,
    spikesCard:
        HeartSpikesCardSummary(maxBpm: 0, spikeCount: 0, maxDelta: 0, baselineP10: 0),
    spikeEvents: [],
  );
}
