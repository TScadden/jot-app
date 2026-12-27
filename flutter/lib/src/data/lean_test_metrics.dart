/// Guided stand test — the derived figures the result screen and the
/// clinical report both read.
///
/// Every rule here is mirrored byte for byte by the server's
/// `src/mcp/standTestSection.js`, so the phone and the PDF never
/// disagree about the same test. Nothing in this file interprets a
/// value: it computes what was measured and stops there.
///
/// The zero rule carries through: a capture with no heart rate is
/// absent from the series, never plotted or averaged as a 0.
library;

import 'health_data.dart' show HrSample;
import 'lean_test_session.dart' show LeanCapture;


/// A rise counts as SUSTAINED only when two consecutive recorded
/// standing minutes both hold it. A minute that spikes and falls back
/// at the next reading is a peak, never a sustained rise.
const int leanSustainMinReadings = 2;

/// The commonly cited orthostatic reference rise. It is a reference
/// figure only — the app draws it beside the measured curve and never
/// compares the two, scores the person against it, or concludes
/// anything from where the curve falls.
const int leanReferenceRiseBpm = 30;

/// How fresh an automatically read heart-rate sample must be to stand
/// for a capture slot. Older than this and the slot stays empty for
/// the user to fill, rather than being filled with a stale number.
const int leanSampleFreshnessMs = 90 * 1000;

/// One minute of the standing curve.
class LeanCurvePoint {
  final int minute;
  final int hr;

  const LeanCurvePoint({required this.minute, required this.hr});
}

/// The highest single reading of the standing phase.
class LeanPeak {
  final int hr;
  final int minute;

  const LeanPeak({required this.hr, required this.minute});

  /// The rise over [baselineHr], or null without a baseline.
  int? riseOver(int? baselineHr) => baselineHr == null ? null : hr - baselineHr;
}

/// The highest rise above baseline that held across two consecutive
/// recorded minutes.
class LeanSustainedRise {
  final int rise;
  final int fromMinute;
  final int toMinute;

  const LeanSustainedRise({
    required this.rise,
    required this.fromMinute,
    required this.toMinute,
  });
}

/// The per-minute standing series, one reading per minute, sorted.
/// Where a minute carries several readings (30-second sampling), the
/// LAST one recorded for that minute stands for it.
List<LeanCurvePoint> leanMinuteSeries(List<LeanCapture> captures) {
  final byMinute = <int, int>{};
  for (final c in captures) {
    final hr = c.hr;
    // The zero rule, on derivation as on entry: 0 is a failed read,
    // so the minute is absent from the curve rather than plotted at
    // zero.
    if (hr == null || hr <= 0) continue;
    byMinute[c.minute] = hr;
  }
  final minutes = byMinute.keys.toList()..sort();
  return [
    for (final m in minutes) LeanCurvePoint(minute: m, hr: byMinute[m]!),
  ];
}

/// The peak standing reading, or null when no standing minute carried
/// one.
LeanPeak? leanPeakOf(List<LeanCapture> captures) {
  final series = leanMinuteSeries(captures);
  if (series.isEmpty) return null;
  var best = series.first;
  for (final pt in series) {
    if (pt.hr > best.hr) best = pt;
  }
  return LeanPeak(hr: best.hr, minute: best.minute);
}

/// The highest rise above [baselineHr] that HOLDS: the largest value
/// both members of some consecutive pair of recorded standing minutes
/// reach.
///
/// Null when there is no baseline, or fewer than
/// [leanSustainMinReadings] standing minutes carried a reading — the
/// result screen then shows the peak alone rather than inventing a
/// hold. A partial test with two recorded minutes still yields one:
/// stopping early does not make the values it did record unusable.
LeanSustainedRise? leanSustainedRise(
  List<LeanCapture> captures,
  int? baselineHr,
) {
  if (baselineHr == null) return null;
  final series = leanMinuteSeries(captures);
  if (series.length < leanSustainMinReadings) return null;
  LeanSustainedRise? best;
  for (var i = 0; i + 1 < series.length; i++) {
    final a = series[i];
    final b = series[i + 1];
    final held = (a.hr < b.hr ? a.hr : b.hr) - baselineHr;
    if (best == null || held > best.rise) {
      best = LeanSustainedRise(
        rise: held,
        fromMinute: a.minute,
        toMinute: b.minute,
      );
    }
  }
  return best;
}

/// The freshest stored sample at or before [nowMs] that is still
/// within [leanSampleFreshnessMs], or null. This is the value an
/// automatic capture is allowed to stand on: a sample older than the
/// window leaves the slot empty rather than recording a stale number
/// as if it were taken at that minute.
HrSample? leanFreshSample(List<HrSample> samples, {required int nowMs}) {
  HrSample? freshest;
  for (final s in samples) {
    if (s.bpm <= 0) continue;
    if (s.timeMs > nowMs) continue;
    if (nowMs - s.timeMs > leanSampleFreshnessMs) continue;
    if (freshest == null || s.timeMs > freshest.timeMs) freshest = s;
  }
  return freshest;
}

/// Merges newly read samples into the session's stored series: same
/// timestamp means same sample, and the series stays sorted. Bounded
/// to [maxSamples] (the newest), so a long test cannot grow the
/// persisted session without limit.
List<HrSample> leanMergeSamples(
  List<HrSample> existing,
  List<HrSample> incoming, {
  int maxSamples = 240,
}) {
  final byTime = <int, HrSample>{
    for (final s in existing) s.timeMs: s,
  };
  for (final s in incoming) {
    if (s.bpm <= 0) continue;
    byTime[s.timeMs] = s;
  }
  final times = byTime.keys.toList()..sort();
  final merged = [for (final t in times) byTime[t]!];
  if (merged.length <= maxSamples) return merged;
  return merged.sublist(merged.length - maxSamples);
}
