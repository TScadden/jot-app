/// Parses local fitness files. Only summaries, capped HR samples, and a
/// bounded shape-only route are returned; callers decide whether to keep GPS.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fit_tool/fit_tool.dart' as fit;
import 'package:flutter/foundation.dart' show compute;
import 'package:xml/xml.dart';

import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';

/// Hard cap on a picked run file (Juno §A): enforced at the
/// picker and re-checked here.
const int kRunFileMaxBytes = 25 * 1024 * 1024;

/// Hard cap on the stored HR series per run (Juno §A).
const int kRunHrSeriesCap = 512;

/// Juno §D3 — malformed file error copy (verbatim).
const String kRunMalformedTitle = "Couldn't import this file";
const String kRunMalformedBody =
    "This file couldn't be read as a GPX, TCX or FIT run. It may be damaged or in a different format. No run was imported and no History entry was added.";

/// Unsupported format or non-activity FIT (never guessed as a workout).
const String kRunUnsupportedTitle = 'Format not supported yet';
const String kRunUnsupportedBody =
    'Tabs imports GPX, TCX and FIT activity files. Export an activity in one of these formats and try again. No run was imported.';

enum RunFileFormat { gpx, tcx, fit }

/// Why a parse failed. Codes only — safe to log (Juno §F.5).
enum RunParseFailureCode { malformed, unsupported, tooLarge, multipleActivities }

/// Metres in one mile — splits are kept in the unit the rest of Runs shows.
const double kRunSplitMeters = 1609.344;

/// Hard cap on stored splits, so a long or badly sampled file cannot grow
/// the stored row without bound.
const int kRunSplitCap = 100;

/// Anything shorter than this is folded into the previous split rather than
/// shown as a split of its own.
const double _runSplitMinTailMeters = 80.0;

/// One timed point of a track, already reduced to what splits need.
/// Distance is cumulative from the start of the activity.
class RunTrackSample {
  const RunTrackSample({
    required this.timeMs,
    required this.cumulativeMeters,
    this.hr,
    this.elevationM,
  });

  final int timeMs;
  final double cumulativeMeters;
  final int? hr;
  final double? elevationM;
}

/// One completed unit of the run (a mile, or the shorter tail at the end).
class RunSplit {
  const RunSplit({
    required this.index,
    required this.distanceMeters,
    required this.durationSec,
    required this.startMs,
    this.avgHrBpm,
    this.elevationGainM,
  });

  /// 1-based position in the run.
  final int index;
  final double distanceMeters;
  final int durationSec;
  final int startMs;
  final int? avgHrBpm;
  final double? elevationGainM;

  /// Seconds per mile over this split, or null when it cannot be derived.
  double? get paceSecPerMile {
    if (durationSec <= 0 || distanceMeters <= 0) return null;
    return durationSec / (distanceMeters / kRunSplitMeters);
  }

  /// True for a final split that did not cover a full unit.
  bool isPartial({double unitMeters = kRunSplitMeters}) =>
      distanceMeters < unitMeters - 1;

  Map<String, dynamic> toJson() => {
        'index': index,
        'distanceMeters': distanceMeters,
        'durationSec': durationSec,
        'startMs': startMs,
        if (avgHrBpm != null) 'avgHrBpm': avgHrBpm,
        if (elevationGainM != null) 'elevationGainM': elevationGainM,
      };

  static RunSplit? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final index = raw['index'];
    final distance = raw['distanceMeters'];
    final duration = raw['durationSec'];
    final startMs = raw['startMs'];
    if (index is! int || index <= 0) return null;
    if (distance is! num || !distance.isFinite || distance <= 0) return null;
    if (duration is! int || duration <= 0) return null;
    if (startMs is! int || startMs <= 0) return null;
    final hr = raw['avgHrBpm'];
    final gain = raw['elevationGainM'];
    return RunSplit(
      index: index,
      distanceMeters: distance.toDouble(),
      durationSec: duration,
      startMs: startMs,
      avgHrBpm: hr is int && hr > 0 ? hr : null,
      elevationGainM:
          gain is num && gain.isFinite && gain >= 0 ? gain.toDouble() : null,
    );
  }
}

/// Splits a timed track into whole units of [unitMeters].
///
/// The boundary time is interpolated between the two samples that straddle it,
/// so a sparsely sampled file still gets an honest per-split duration. HR is
/// averaged over the samples inside the split, and elevation gain uses the
/// same ≥ 1 m step rule as the whole-run figure.
List<RunSplit> computeRunSplits(
  List<RunTrackSample> samples, {
  double unitMeters = kRunSplitMeters,
}) {
  if (unitMeters <= 0) return const [];
  final ordered = [
    for (final s in samples)
      if (s.timeMs > 0 && s.cumulativeMeters.isFinite && s.cumulativeMeters >= 0) s,
  ]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  if (ordered.length < 2) return const [];

  final splits = <RunSplit>[];
  var boundary = unitMeters;
  var splitStartMs = ordered.first.timeMs;
  var splitStartMeters = ordered.first.cumulativeMeters;
  var hrSum = 0;
  var hrCount = 0;
  var gain = 0.0;
  var sawElevation = false;
  double? previousElevation = ordered.first.elevationM;

  void addSplit(int endMs, double endMeters) {
    final duration = ((endMs - splitStartMs) / 1000).round();
    final distance = endMeters - splitStartMeters;
    if (duration > 0 && distance > 0) {
      splits.add(RunSplit(
        index: splits.length + 1,
        distanceMeters: distance,
        durationSec: duration,
        startMs: splitStartMs,
        avgHrBpm: hrCount > 0 ? (hrSum / hrCount).round() : null,
        elevationGainM: sawElevation ? gain : null,
      ));
    }
    splitStartMs = endMs;
    splitStartMeters = endMeters;
    hrSum = 0;
    hrCount = 0;
    gain = 0.0;
    sawElevation = false;
  }

  for (var i = 1; i < ordered.length; i++) {
    final previous = ordered[i - 1];
    final current = ordered[i];
    final hr = current.hr;
    if (hr != null && hr > 0) {
      hrSum += hr;
      hrCount++;
    }
    final elevation = current.elevationM;
    if (elevation != null && elevation.isFinite) {
      sawElevation = true;
      if (previousElevation != null && elevation - previousElevation >= 1) {
        gain += elevation - previousElevation;
      }
      previousElevation = elevation;
    }
    while (current.cumulativeMeters >= boundary &&
        previous.cumulativeMeters < boundary &&
        splits.length < kRunSplitCap) {
      final span = current.cumulativeMeters - previous.cumulativeMeters;
      final share = span <= 0 ? 1.0 : (boundary - previous.cumulativeMeters) / span;
      final crossedMs = previous.timeMs +
          ((current.timeMs - previous.timeMs) * share).round();
      addSplit(crossedMs, boundary);
      boundary += unitMeters;
    }
    if (splits.length >= kRunSplitCap) return List.unmodifiable(splits);
  }

  final last = ordered.last;
  if (last.cumulativeMeters - splitStartMeters >= _runSplitMinTailMeters &&
      splits.length < kRunSplitCap) {
    addSplit(last.timeMs, last.cumulativeMeters);
  }
  return List.unmodifiable(splits);
}

/// Local GPS geometry only: no per-point timestamp, HR or altitude.
class RunRoutePoint {
  const RunRoutePoint({required this.latitude, required this.longitude});

  final double latitude;
  final double longitude;

  bool get isValid => latitude.isFinite &&
      longitude.isFinite &&
      latitude.abs() <= 90 &&
      longitude.abs() <= 180;
}

const int kRunRoutePointCap = 512;
const int _runRouteSegmentCap = 64;

/// Keeps at most 512 points and preserves route breaks. Only geometry is
/// kept, rounded to about one metre; this is still sensitive location data.
List<List<RunRoutePoint>> compactRunRoute(
  Iterable<Iterable<RunRoutePoint>> input,
) {
  final segments = <List<RunRoutePoint>>[];
  for (final segment in input) {
    final valid = segment.where((p) => p.isValid).toList();
    if (valid.length >= 2) segments.add(valid);
    if (segments.length == _runRouteSegmentCap) break;
  }
  if (segments.isEmpty) return const [];
  final extraBudget = kRunRoutePointCap - segments.length * 2;
  final extras = segments.fold<int>(0, (count, s) => count + s.length - 2);
  double round(double value) => (value * 100000).round() / 100000;
  return List.unmodifiable(segments.map((segment) {
    final count = extras <= extraBudget
        ? segment.length
        : 2 + (extraBudget * (segment.length - 2) ~/ extras);
    return List<RunRoutePoint>.unmodifiable([
      for (var i = 0; i < count; i++)
        (() {
          final point = segment[(i * (segment.length - 1) / (count - 1)).round()];
          return RunRoutePoint(latitude: round(point.latitude), longitude: round(point.longitude));
        })(),
    ]);
  }));
}

/// One parsed run. GPS is transient until the user chooses to keep it.
class ParsedRun {
  final RunFileFormat format;

  /// Basename only (Juno §A) — any path is stripped at parse.
  final String fileName;
  final String? title;

  /// Sport label from the file when present (e.g. `Running`),
  /// else null (callers default to `Running`).
  final String? sportLabel;
  final int startMs;
  final int endMs;

  /// Wall-clock elapsed, seconds (end − start).
  final int elapsedSec;

  /// Derived moving time, seconds — null when the file's data
  /// cannot derive one (Juno §F.2: shown only when derived).
  final int? movingSec;

  /// Device-recorded timer time, distinct from derived time spent moving.
  final int? timerSec;
  final double distanceMeters;
  final int? avgHrBpm;
  final int? maxHrBpm;

  /// File-supplied calories only — never estimated (Juno §F.3).
  final int? calories;

  /// Summed positive elevation deltas (≥ 1 m steps).
  final double? elevationGainM;

  /// bpm > 0 only, downsampled to ≤ [kRunHrSeriesCap].
  final List<HrSample> hrSeries;
  final List<List<RunRoutePoint>> routeSegments;

  /// Per-mile splits, in order, when the file carries a timed track.
  final List<RunSplit> splits;

  /// True if elapsed could only be inferred from the file's reported duration.
  final bool elapsedEstimated;

  /// SHA-256 hex of the raw file bytes (dedupe tier 1).
  final String fileSha256;

  /// SHA-256 hex of `startMs|elapsedSec|distanceMeters.round()`
  /// (dedupe tier 2, cross-format). Hashed so the stored key
  /// retains no readable health values.
  final String fingerprint;

  const ParsedRun({
    required this.format,
    required this.fileName,
    required this.title,
    required this.sportLabel,
    required this.startMs,
    required this.endMs,
    required this.elapsedSec,
    required this.movingSec,
    this.timerSec,
    required this.distanceMeters,
    required this.avgHrBpm,
    required this.maxHrBpm,
    required this.calories,
    required this.elevationGainM,
    required this.hrSeries,
    this.routeSegments = const [],
    this.splits = const [],
    this.elapsedEstimated = false,
    required this.fileSha256,
    required this.fingerprint,
  });

  /// Strips the route while preserving every workout metric.
  ParsedRun withoutRoute() => routeSegments.isEmpty ? this : ParsedRun(
    format: format,
    fileName: fileName,
    title: title,
    sportLabel: sportLabel,
    startMs: startMs,
    endMs: endMs,
    elapsedSec: elapsedSec,
    movingSec: movingSec,
    timerSec: timerSec,
    distanceMeters: distanceMeters,
    avgHrBpm: avgHrBpm,
    maxHrBpm: maxHrBpm,
    calories: calories,
    elevationGainM: elevationGainM,
    hrSeries: hrSeries,
    splits: splits,
    elapsedEstimated: elapsedEstimated,
    fileSha256: fileSha256,
    fingerprint: fingerprint,
  );

  /// The label the History entry body uses: the file's sport
  /// when present, otherwise `Running` (Juno §B).
  String get typeLabel => sportLabel ?? 'Running';

  /// Wall-clock duration in whole minutes, rounded — the same
  /// rule as [WorkoutSession.durationMinutes].
  int get durationMinutes => (elapsedSec / 60).round();

  /// Derived average pace (seconds per mile) from distance and
  /// moving time when derived, else timer or elapsed — null with no
  /// distance (Juno §F.3: pace is calculated, labelled Avg pace).
  double? get paceSecPerMile {
    if (distanceMeters <= 0) return null;
    final seconds = movingSec ?? timerSec ?? elapsedSec;
    if (seconds <= 0) return null;
    return seconds / (distanceMeters / kMetersPerMile);
  }
}

const double kMetersPerMile = 1609.344;

/// Sealed parse outcome (BP-CSV discipline): success, or a
/// failure carrying a code + the Juno-ruled user copy.
sealed class RunParseResult {
  const RunParseResult();
}

class RunParseSuccess extends RunParseResult {
  final ParsedRun run;
  const RunParseSuccess(this.run);
}

class RunParseFailure extends RunParseResult {
  final RunParseFailureCode code;
  final String title;
  final String body;
  const RunParseFailure(this.code, this.title, this.body);

  factory RunParseFailure.malformed() => const RunParseFailure(
      RunParseFailureCode.malformed, kRunMalformedTitle, kRunMalformedBody);
  factory RunParseFailure.unsupported() => const RunParseFailure(
      RunParseFailureCode.unsupported,
      kRunUnsupportedTitle,
      kRunUnsupportedBody);
  factory RunParseFailure.multipleActivities() => const RunParseFailure(
      RunParseFailureCode.multipleActivities,
      'This file contains more than one activity',
      'Export each activity separately and try again. No runs were imported.');
  factory RunParseFailure.tooLarge() => const RunParseFailure(
      RunParseFailureCode.tooLarge, 'This file is too large',
      'Import a file up to 25 MB. No run was imported.');
}

// ── Display formatting (imperial at render, per house rule) ────

/// `5.02 mi` — the metrics-line / list distance form (Juno §B).
String formatRunDistance(double distanceMeters) =>
    '${(distanceMeters / kMetersPerMile).toStringAsFixed(2)} mi';

/// `9:24/mi` from seconds-per-mile (Juno §B pace form).
String formatRunPace(double paceSecPerMile) {
  var total = paceSecPerMile.round();
  if (total < 0) total = 0;
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}/mi';
}

/// Clock duration for list/detail/preview: `42:05`, or
/// `1:02:03` at an hour or more.
String formatRunDuration(int totalSeconds) {
  final s = totalSeconds < 0 ? 0 : totalSeconds;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
  return '${h > 0 ? '$h:' : ''}$mm:${sec.toString().padLeft(2, '0')}';
}

/// `Nov 29, 2026` — the list-row / preview date form.
String formatRunDate(int startMs) {
  final d = DateTime.fromMillisecondsSinceEpoch(startMs);
  const months = [
    '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${months[d.month]} ${d.day}, ${d.year}';
}

/// Basename of a picker-supplied name (Juno §A: basename only).
String runFileBasename(String fileName) {
  final parts = fileName.split(RegExp(r'[/\\]'));
  final base = parts.isEmpty ? fileName : parts.last;
  return base.trim().isEmpty ? 'run file' : base.trim();
}

// ── Entry point ─────────────────────────────────────────────────

/// Native Flutter isolates keep XML parsing and route processing off the UI.
Future<RunParseResult> parseRunFileInBackground({
  required List<int> bytes,
  required String fileName,
}) => compute(_parseRunPayload, (bytes, fileName));

RunParseResult _parseRunPayload((List<int>, String) payload) =>
    parseRunFile(bytes: payload.$1, fileName: payload.$2);

/// Parses a GPX, TCX or FIT activity file by signature/extension.
/// Corrupt files and unsupported content return typed errors. Never throws.
RunParseResult parseRunFile({
  required List<int> bytes,
  required String fileName,
}) {
  try {
    if (bytes.length > kRunFileMaxBytes) {
      return RunParseFailure.tooLarge();
    }
    final base = runFileBasename(fileName);
    final lower = base.toLowerCase();
    final fileSha = sha256.convert(bytes).toString();
    if (_looksLikeFit(bytes)) return _parseFit(bytes, base, fileSha);
    if (lower.endsWith('.fit')) return RunParseFailure.malformed();

    String? text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      text = null;
    }
    if (text == null) {
      // Not decodable text: a GPX/TCX claim by extension is a
      // damaged file (§D3); anything else is unsupported (§D4).
      if (lower.endsWith('.gpx') || lower.endsWith('.tcx')) {
        return RunParseFailure.malformed();
      }
      return RunParseFailure.unsupported();
    }

    final isGpx = lower.endsWith('.gpx') || text.contains('<gpx');
    final isTcx =
        lower.endsWith('.tcx') || text.contains('<TrainingCenterDatabase');
    if (!isGpx && !isTcx) return RunParseFailure.unsupported();

    XmlDocument doc;
    try {
      doc = XmlDocument.parse(text);
    } catch (_) {
      return RunParseFailure.malformed();
    }
    final rootName = doc.rootElement.name.local.toLowerCase();
    if (isGpx && rootName == 'gpx') {
      return _parseGpx(doc, base, fileSha);
    }
    if (isTcx && rootName == 'trainingcenterdatabase') {
      return _parseTcx(doc, base, fileSha);
    }
    // Extension/content disagreement or an unexpected root: a
    // claimed GPX/TCX that does not parse as one is malformed.
    if (lower.endsWith('.gpx') || lower.endsWith('.tcx')) {
      return RunParseFailure.malformed();
    }
    return RunParseFailure.unsupported();
  } catch (_) {
    return RunParseFailure.malformed();
  }
}

/// FIT binary signature: byte 0 is the header size and the
/// `.FIT` magic sits at offset 8 (FIT protocol header).
bool _looksLikeFit(List<int> bytes) {
  if (bytes.length < 12) return false;
  return bytes[8] == 0x2E && // .
      bytes[9] == 0x46 && // F
      bytes[10] == 0x49 && // I
      bytes[11] == 0x54; // T
}

String _fingerprint(int startMs, int elapsedSec, double distanceMeters) =>
    sha256
        .convert(utf8.encode('$startMs|$elapsedSec|${distanceMeters.round()}'))
        .toString();

RunParseResult _finish({
  required RunFileFormat format,
  required String fileName,
  required String fileSha,
  required String? title,
  required String? sportLabel,
  required int startMs,
  required int endMs,
  required int? movingSec,
  int? timerSec,
  required double distanceMeters,
  required int? avgHrBpm,
  required int? maxHrBpm,
  required int? calories,
  required double? elevationGainM,
  required List<HrSample> rawHrSeries,
  List<List<RunRoutePoint>> route = const [],
  List<RunTrackSample> trackSamples = const [],
  bool elapsedEstimated = false,
}) {
  final elapsedSec = ((endMs - startMs) / 1000).round();
  if (startMs <= 0 || endMs <= startMs || !distanceMeters.isFinite || distanceMeters < 0) {
    return RunParseFailure.malformed();
  }
  // Zero rule + cap through the existing Heart path (Juno §A):
  // bpm > 0 only, then the bucketed min/max downsampler at 512.
  final valid = validHrSamples(rawHrSeries);
  final series = downsampleHrForChart(valid, kRunHrSeriesCap);
  var avg = avgHrBpm;
  var max = maxHrBpm;
  if (valid.isNotEmpty) {
    if (avg == null || avg <= 0) {
      avg = (valid.fold<int>(0, (a, s) => a + s.bpm) / valid.length).toInt();
    }
    if (max == null || max <= 0) {
      max = valid.map((s) => s.bpm).reduce((a, b) => a > b ? a : b);
    }
  }
  if (avg != null && avg <= 0) avg = null;
  if (max != null && max <= 0) max = null;
  return RunParseSuccess(ParsedRun(
    format: format,
    fileName: fileName,
    title: (title != null && title.trim().isNotEmpty) ? title.trim() : null,
    sportLabel: _normalizeSport(sportLabel),
    startMs: startMs,
    endMs: endMs,
    elapsedSec: elapsedSec,
    movingSec: (movingSec != null && movingSec > 0)
        ? math.min(movingSec, elapsedSec)
        : null,
    timerSec: timerSec != null && timerSec > 0
        ? math.min(timerSec, elapsedSec)
        : null,
    routeSegments: compactRunRoute(route),
    elapsedEstimated: elapsedEstimated,
    distanceMeters: distanceMeters,
    avgHrBpm: avg,
    maxHrBpm: max,
    calories: (calories != null && calories > 0) ? calories : null,
    elevationGainM: elevationGainM,
    hrSeries: series,
    splits: computeRunSplits(trackSamples),
    fileSha256: fileSha,
    fingerprint: _fingerprint(startMs, elapsedSec, distanceMeters),
  ));
}

String? _normalizeSport(String? raw) {
  final s = raw?.trim() ?? '';
  if (s.isEmpty) return null;
  return s[0].toUpperCase() + s.substring(1);
}

// ── XML helpers (local-name matching: GPX 1.0/1.1 + extensions) ─

Iterable<XmlElement> _byLocal(XmlElement root, String local) =>
    root.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == local);

XmlElement? _child(XmlElement parent, String local) {
  for (final c in parent.childElements) {
    if (c.name.local == local) return c;
  }
  return null;
}

String? _childText(XmlElement parent, String local) {
  final c = _child(parent, local);
  final t = c?.innerText.trim() ?? '';
  return t.isEmpty ? null : t;
}

double? _childDouble(XmlElement parent, String local) {
  final t = _childText(parent, local);
  final value = t == null ? null : double.tryParse(t);
  return value != null && value.isFinite ? value : null;
}

int? _parseTimeMs(String? raw) {
  final s = raw?.trim() ?? '';
  if (s.isEmpty) return null;
  try {
    return DateTime.parse(s).millisecondsSinceEpoch;
  } catch (_) {
    return null;
  }
}

double _haversineMeters(
    double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLon = (lon2 - lon1) * math.pi / 180;
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return 2 * r * math.asin(math.min(1.0, math.sqrt(a)));
}

/// Elevation gain: summed positive deltas of at least 1 m
/// (noise threshold, RECON parser structure).
double? _elevationGain(List<double?> elevations) {
  var gain = 0.0;
  var seen = false;
  double? prev;
  for (final e in elevations) {
    if (e == null) continue;
    seen = true;
    if (prev != null) {
      final delta = e - prev;
      if (delta >= 1.0) gain += delta;
    }
    prev = e;
  }
  return seen ? gain : null;
}

// ── GPX ─────────────────────────────────────────────────────────

class _GpxPoint {
  final double lat;
  final double lon;
  final double? ele;
  final int? timeMs;
  final int? hr;
  const _GpxPoint(this.lat, this.lon, this.ele, this.timeMs, this.hr);
}

RunParseResult _parseGpx(XmlDocument doc, String fileName, String fileSha) {
  final root = doc.rootElement;
  final tracks = root.childElements.where((e) => e.name.local == 'trk').toList();
  if (tracks.length > 1) return RunParseFailure.multipleActivities();
  if (tracks.isEmpty) return RunParseFailure.malformed();
  final trk = tracks.single;
  final segments = <List<_GpxPoint>>[];
  for (final seg in _byLocal(trk, 'trkseg')) {
    final points = <_GpxPoint>[];
    for (final pt in seg.childElements.where((e) => e.name.local == 'trkpt')) {
      final lat = double.tryParse(pt.getAttribute('lat') ?? '');
      final lon = double.tryParse(pt.getAttribute('lon') ?? '');
      if (lat == null || lon == null || !RunRoutePoint(latitude: lat, longitude: lon).isValid) {
        if (points.isNotEmpty) {
          segments.add(List.of(points));
          points.clear();
        }
        continue;
      }
      int? hr;
      for (final d in pt.descendants.whereType<XmlElement>()) {
        if (d.name.local == 'hr') {
          hr = int.tryParse(d.innerText.trim());
          break;
        }
      }
      points.add(_GpxPoint(
        lat,
        lon,
        _childDouble(pt, 'ele'),
        _parseTimeMs(_childText(pt, 'time')),
        hr,
      ));
    }
    if (points.isNotEmpty) segments.add(points);
  }
  final all = [for (final s in segments) ...s];
  final timed = all.where((p) => p.timeMs != null).toList()
    ..sort((a, b) => a.timeMs!.compareTo(b.timeMs!));
  if (timed.length < 2) return RunParseFailure.malformed();

  var distance = 0.0;
  var movingSec = 0.0;
  var gain = 0.0;
  var hasElevation = false;
  final trackSamples = <RunTrackSample>[];
  for (final seg in segments) {
    final segTimed = seg.where((p) => p.timeMs != null).toList()
      ..sort((a, b) => a.timeMs!.compareTo(b.timeMs!));
    final segmentGain = _elevationGain([for (final point in segTimed) point.ele]);
    if (segmentGain != null) {
      gain += segmentGain;
      hasElevation = true;
    }
    for (var i = 0; i < segTimed.length; i++) {
      final cur = segTimed[i];
      if (i > 0) {
        final prev = segTimed[i - 1];
        final d = _haversineMeters(prev.lat, prev.lon, cur.lat, cur.lon);
        distance += d;
        final dt = (cur.timeMs! - prev.timeMs!) / 1000.0;
        // Moving = intervals where the point actually moved
        // (speed above a walk-noise floor of 0.5 m/s).
        if (dt > 0 && d / dt >= 0.5) movingSec += dt;
      }
      trackSamples.add(RunTrackSample(
        timeMs: cur.timeMs!,
        cumulativeMeters: distance,
        hr: cur.hr,
        elevationM: cur.ele,
      ));
    }
  }

  String? title;
  String? sport;
  title = _childText(trk, 'name');
  sport = _childText(trk, 'type');
  title ??= _childText(root, 'name');
  final metadata = _child(root, 'metadata');
  if (title == null && metadata != null) title = _childText(metadata, 'name');

  return _finish(
    format: RunFileFormat.gpx,
    fileName: fileName,
    fileSha: fileSha,
    title: title,
    sportLabel: sport,
    startMs: timed.first.timeMs!,
    endMs: timed.last.timeMs!,
    movingSec: movingSec.round(),
    distanceMeters: distance,
    avgHrBpm: null,
    maxHrBpm: null,
    calories: null,
    elevationGainM: hasElevation ? gain : null,
    route: [for (final segment in segments) [for (final p in segment) RunRoutePoint(latitude: p.lat, longitude: p.lon)]],
    rawHrSeries: [
      for (final p in timed)
        if (p.hr != null) HrSample(timeMs: p.timeMs!, bpm: p.hr!),
    ],
    trackSamples: trackSamples,
  );
}

// ── TCX ─────────────────────────────────────────────────────────

RunParseResult _parseTcx(XmlDocument doc, String fileName, String fileSha) {
  final root = doc.rootElement;
  final activities = _byLocal(root, 'Activity').toList();
  if (activities.isEmpty) return RunParseFailure.malformed();
  if (activities.length > 1) return RunParseFailure.multipleActivities();
  final activity = activities.single;
  final sport = activity.getAttribute('Sport');

  final laps = _byLocal(activity, 'Lap').toList();
  var lapTimeSec = 0.0;
  var lapDistance = 0.0;
  int? calories;
  var weightedHrSum = 0.0;
  var weightedHrTime = 0.0;
  int? maxHr;
  int? firstLapStartMs;
  int? lastLapEndMs;
  var timedLapCount = 0;
  var distanceLapCount = 0;
  for (final lap in laps) {
    final lapStart = _parseTimeMs(lap.getAttribute('StartTime'));
    if (lapStart != null && (firstLapStartMs == null || lapStart < firstLapStartMs)) {
      firstLapStartMs = lapStart;
    }
    final t = _childDouble(lap, 'TotalTimeSeconds');
    if (t != null && t > 0) {
      lapTimeSec += t;
      timedLapCount++;
      if (lapStart != null) {
        final lapEnd = lapStart + (t * 1000).round();
        if (lastLapEndMs == null || lapEnd > lastLapEndMs) lastLapEndMs = lapEnd;
      }
    }
    final d = _childDouble(lap, 'DistanceMeters');
    if (d != null && d >= 0) {
      lapDistance += d;
      distanceLapCount++;
    }
    final cal = _childDouble(lap, 'Calories');
    if (cal != null && cal >= 0) calories = (calories ?? 0) + cal.round();
    final avgEl = _child(lap, 'AverageHeartRateBpm');
    final avg = avgEl == null ? null : _childDouble(avgEl, 'Value');
    if (avg != null && avg > 0 && t != null && t > 0) {
      weightedHrSum += avg * t;
      weightedHrTime += t;
    }
    final maxEl = _child(lap, 'MaximumHeartRateBpm');
    final mx = maxEl == null ? null : _childDouble(maxEl, 'Value');
    if (mx != null && mx > 0) {
      maxHr = maxHr == null ? mx.round() : math.max(maxHr, mx.round());
    }
  }

  // Trackpoints: HR series + fallbacks. Distance must NOT depend
  // on Position (treadmill files carry none — RECON §Parser).
  final hrRaw = <HrSample>[];
  final route = <List<RunRoutePoint>>[];
  int? firstTpMs;
  int? lastTpMs;
  var tpDistance = 0.0;
  var hasTpDistance = false;
  var movingSec = 0.0;
  var haversine = 0.0;
  var gain = 0.0;
  var hasElevation = false;
  var splitDistance = 0.0;
  final trackSamples = <RunTrackSample>[];
  int? prevTime;
  double? prevDistance;
  RunRoutePoint? prevPoint;
  double? prevElevation;
  final tracks = [
    for (final lap in laps)
      for (final (index, track) in _byLocal(lap, 'Track').indexed)
        (track, index == 0 ? _parseTimeMs(lap.getAttribute('StartTime')) : null),
  ];
  for (final (track, lapStart) in tracks) {
    // A new lap is often a separate Track even though the run is continuous.
    // Join only if the previous point actually reached the next lap start.
    final joinsPrevious = lapStart != null && lapStart == prevTime;
    var segment = joinsPrevious && route.isNotEmpty && prevPoint != null
        ? route.removeLast()
        : <RunRoutePoint>[];
    if (!joinsPrevious) {
      prevTime = null;
      prevDistance = null;
      prevPoint = null;
      prevElevation = null;
    }
    for (final tp in _byLocal(track, 'Trackpoint')) {
      final time = _parseTimeMs(_childText(tp, 'Time'));
      if (time != null) {
        if (firstTpMs == null || time < firstTpMs) firstTpMs = time;
        if (lastTpMs == null || time > lastTpMs) lastTpMs = time;
      }
      final hrEl = _child(tp, 'HeartRateBpm');
      final hr = hrEl == null ? null : _childDouble(hrEl, 'Value');
      if (time != null && hr != null && hr > 0) {
        hrRaw.add(HrSample(timeMs: time, bpm: hr.round()));
      }
      final elevation = _childDouble(tp, 'AltitudeMeters');
      if (elevation != null) {
        hasElevation = true;
        final previous = prevElevation;
        if (previous != null && elevation - previous >= 1) {
          gain += elevation - previous;
        }
      }
      prevElevation = elevation;
      final distance = _childDouble(tp, 'DistanceMeters');
      final dist = distance != null && distance >= 0 ? distance : null;
      if (dist != null) {
        hasTpDistance = true;
        tpDistance = math.max(tpDistance, dist);
      }
      final pos = _child(tp, 'Position');
      final lat = pos == null ? null : _childDouble(pos, 'LatitudeDegrees');
      final lon = pos == null ? null : _childDouble(pos, 'LongitudeDegrees');
      final rawPoint = lat != null && lon != null ? RunRoutePoint(latitude: lat, longitude: lon) : null;
      final point = rawPoint != null && rawPoint.isValid ? rawPoint : null;
      double? gpsDelta;
      if (point != null) {
        segment.add(point);
        if (prevPoint != null) {
          gpsDelta = _haversineMeters(
            prevPoint.latitude, prevPoint.longitude, point.latitude, point.longitude,
          );
          haversine += gpsDelta;
        }
      } else if (segment.isNotEmpty) {
        route.add(segment);
        segment = [];
      }
      if (time != null && prevTime != null) {
        final dt = (time - prevTime) / 1000.0;
        final delta = dist != null && prevDistance != null && dist >= prevDistance
            ? dist - prevDistance
            : gpsDelta;
        if (delta != null && dt > 0 && delta / dt >= 0.5) movingSec += dt;
      }
      // Splits need one cumulative distance per timed point: the file's own
      // reading when it has one, otherwise the GPS distance so far.
      if (dist != null) {
        splitDistance = math.max(splitDistance, dist);
      } else if (gpsDelta != null) {
        splitDistance += gpsDelta;
      }
      if (time != null) {
        trackSamples.add(RunTrackSample(
          timeMs: time,
          cumulativeMeters: splitDistance,
          hr: hr != null && hr > 0 ? hr.round() : null,
          elevationM: elevation,
        ));
      }
      prevTime = time;
      prevDistance = dist;
      prevPoint = point;
    }
    if (segment.isNotEmpty) route.add(segment);
  }

  // Standard TCX Activity Id is the start timestamp. Lap metadata also lets
  // us keep elapsed time distinct from paused timer time.
  final idStart = _parseTimeMs(_childText(activity, 'Id'));
  final starts = [idStart, firstLapStartMs, firstTpMs].whereType<int>();
  if (starts.isEmpty) return RunParseFailure.malformed();
  final startMs = starts.reduce(math.min);
  final observedEnd = lastTpMs ?? startMs;
  final reportedEnd = lastLapEndMs ??
      (timedLapCount == laps.length && lapTimeSec > 0
          ? startMs + (lapTimeSec * 1000).round()
          : startMs);
  final endMs = math.max(observedEnd, reportedEnd);
  if (endMs <= startMs) return RunParseFailure.malformed();

  // Fully supplied lap distance is authoritative. Do not treat one missing
  // lap as a zero; fall back to a session cumulative reading or GPS.
  final distance = distanceLapCount == laps.length && distanceLapCount > 0
      ? lapDistance
      : hasTpDistance && tpDistance > 0
          ? tpDistance
          : haversine;

  return _finish(
    format: RunFileFormat.tcx,
    fileName: fileName,
    fileSha: fileSha,
    title: null,
    sportLabel: sport,
    startMs: startMs,
    endMs: endMs,
    movingSec: timedLapCount == laps.length && lapTimeSec > 0
        ? math.min(movingSec, lapTimeSec).round()
        : movingSec.round(),
    distanceMeters: distance,
    avgHrBpm: weightedHrTime > 0
        ? (weightedHrSum / weightedHrTime).round()
        : null,
    maxHrBpm: maxHr,
    calories: calories,
    elevationGainM: hasElevation ? gain : null,
    route: route,
    elapsedEstimated: observedEnd < reportedEnd,
    rawHrSeries: hrRaw,
    trackSamples: trackSamples,
  );
}


// FIT parser: public CRC-validating FIT SDK; never emits library diagnostics
// because vendor messages may contain location or device identifiers.
RunParseResult _parseFit(List<int> raw, String fileName, String fileSha) {
  if (raw.length < 14 || (raw.first != 12 && raw.first != 14)) {
    return RunParseFailure.malformed();
  }
  final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
  final dataEnd = bytes.first + ByteData.sublistView(bytes).getUint32(4, Endian.little);
  if (dataEnd + 2 != bytes.length) {
    if (dataEnd + 14 <= bytes.length &&
        _looksLikeFit(Uint8List.sublistView(bytes, dataEnd + 2))) {
      return RunParseFailure.multipleActivities();
    }
    return RunParseFailure.malformed();
  }

  final decoded = runZoned(
    () => fit.FitFile.fromBytes(bytes),
    zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}),
  );
  final messages = decoded.records.map((entry) => entry.message);
  final fileIds = messages.whereType<fit.FileIdMessage>();
  if (fileIds.length != 1 || fileIds.first.type != fit.FileType.activity) {
    return RunParseFailure.unsupported();
  }
  final sessions = messages.whereType<fit.SessionMessage>().toList();
  if (sessions.length > 1) return RunParseFailure.multipleActivities();
  if (sessions.isEmpty) return RunParseFailure.malformed();
  final session = sessions.single;
  final startMs = session.startTime;
  if (startMs == null || startMs <= 0) return RunParseFailure.malformed();
  final elapsed = session.totalElapsedTime;
  final elapsedRecorded = elapsed != null && elapsed.isFinite && elapsed > 0;
  var endMs = elapsedRecorded ? startMs + (elapsed * 1000).round() : startMs;
  if (!elapsedRecorded) {
    for (final row in messages.whereType<fit.RecordMessage>()) {
      final timestamp = row.timestamp;
      if (timestamp != null) endMs = math.max(endMs, timestamp);
    }
  }
  if (endMs <= startMs) return RunParseFailure.malformed();

  final route = <List<RunRoutePoint>>[];
  var segment = <RunRoutePoint>[];
  final rawHr = <HrSample>[];
  var geographicDistance = 0.0;
  var cumulativeDistance = 0.0;
  var estimatedMoving = 0.0;
  var splitDistance = 0.0;
  final trackSamples = <RunTrackSample>[];
  var gain = 0.0;
  var hasElevation = false;
  int? previousTime;
  double? previousDistance;
  double? previousElevation;
  RunRoutePoint? previousPoint;
  final timer = session.totalTimerTime;
  final hasTimer = timer != null && timer.isFinite && timer > 0;

  for (final message in messages) {
    if (message is fit.EventMessage && message.event == fit.Event.timer) {
      if (segment.isNotEmpty) route.add(segment);
      segment = [];
      previousTime = null;
      previousDistance = null;
      previousElevation = null;
      previousPoint = null;
      continue;
    }
    if (message is! fit.RecordMessage) continue;
    final time = message.timestamp;
    if (time == null) {
      // Do not connect across points whose chronology could not be decoded.
      if (segment.isNotEmpty) route.add(segment);
      segment = [];
      previousTime = null;
      previousDistance = null;
      previousElevation = null;
      previousPoint = null;
      continue;
    }
    if (time < startMs || time > endMs) continue;
    final bpm = message.heartRate;
    if (bpm != null && bpm > 0) {
      rawHr.add(HrSample(timeMs: time, bpm: bpm));
    }
    final lat = message.positionLat;
    final lon = message.positionLong;
    final point = lat != null && lon != null
        ? RunRoutePoint(latitude: lat, longitude: lon)
        : null;
    final validPoint = point != null && point.isValid ? point : null;
    double? delta;
    if (validPoint != null) {
      segment.add(validPoint);
      if (previousPoint != null) {
        delta = _haversineMeters(previousPoint.latitude, previousPoint.longitude,
          validPoint.latitude, validPoint.longitude);
        geographicDistance += delta;
      }
    } else if (segment.isNotEmpty) {
      route.add(segment);
      segment = [];
    }
    final distance = message.distance;
    final validDistance = distance != null && distance.isFinite && distance >= 0
        ? distance
        : null;
    if (validDistance != null) {
      cumulativeDistance = math.max(cumulativeDistance, validDistance);
      if (previousDistance != null && validDistance >= previousDistance) {
        delta = validDistance - previousDistance;
      }
    }
    if (previousTime != null && delta != null) {
      final duration = (time - previousTime) / 1000.0;
      if (duration > 0 && delta / duration >= 0.5) estimatedMoving += duration;
    }
    final elevation = message.enhancedAltitude ?? message.altitude;
    if (elevation != null && elevation.isFinite) {
      hasElevation = true;
      if (previousElevation != null && elevation - previousElevation >= 1) {
        gain += elevation - previousElevation;
      }
      previousElevation = elevation;
    } else {
      previousElevation = null;
    }
    // Splits follow the record's own distance when it has one, else GPS.
    if (validDistance != null) {
      splitDistance = math.max(splitDistance, validDistance);
    } else if (delta != null) {
      splitDistance += delta;
    }
    trackSamples.add(RunTrackSample(
      timeMs: time,
      cumulativeMeters: splitDistance,
      hr: bpm != null && bpm > 0 ? bpm : null,
      elevationM: elevation != null && elevation.isFinite ? elevation : null,
    ));
    previousPoint = validPoint;
    previousTime = time;
    previousDistance = validDistance;
  }
  if (segment.isNotEmpty) route.add(segment);
  final suppliedDistance = session.totalDistance;
  final coveredDistance = suppliedDistance != null &&
          suppliedDistance.isFinite && suppliedDistance >= 0
      ? suppliedDistance
      : cumulativeDistance > 0 ? cumulativeDistance : geographicDistance;

  return _finish(
    format: RunFileFormat.fit,
    fileName: fileName,
    fileSha: fileSha,
    title: null,
    sportLabel: session.sport?.name ?? 'Workout',
    startMs: startMs,
    endMs: endMs,
    // FIT records often use sparse intervals. The official recorded timer is
    // not a moving-time measurement; keep the two values separately.
    timerSec: hasTimer ? timer.round() : null,
    movingSec: hasTimer ? null : estimatedMoving.round(),
    distanceMeters: coveredDistance,
    calories: session.totalCalories,
    avgHrBpm: session.avgHeartRate,
    maxHrBpm: session.maxHeartRate,
    elevationGainM: session.totalAscent?.toDouble() ?? (hasElevation ? gain : null),
    rawHrSeries: rawHr,
    route: route,
    trackSamples: trackSamples,
  );
}
