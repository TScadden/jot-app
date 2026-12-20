/// Parses local fitness files. Only summaries, capped HR samples, and a
/// bounded shape-only route are returned; callers decide whether to keep GPS.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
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
    "This file couldn't be read as a GPX or TCX run. It may be damaged or in a different format. No run was imported and no History entry was added.";

/// Juno §D4 — unsupported format error copy (verbatim, incl. FIT).
const String kRunUnsupportedTitle = 'Format not supported yet';
const String kRunUnsupportedBody =
    'Tabs imports GPX and TCX run files in this version. FIT files are not supported yet. Export this activity as GPX or TCX and try again. No run was imported.';

enum RunFileFormat { gpx, tcx, fit }

/// Why a parse failed. Codes only — safe to log (Juno §F.5).
enum RunParseFailureCode { malformed, unsupported, tooLarge, multipleActivities }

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
    required this.distanceMeters,
    required this.avgHrBpm,
    required this.maxHrBpm,
    required this.calories,
    required this.elevationGainM,
    required this.hrSeries,
    this.routeSegments = const [],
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
    distanceMeters: distanceMeters,
    avgHrBpm: avgHrBpm,
    maxHrBpm: maxHrBpm,
    calories: calories,
    elevationGainM: elevationGainM,
    hrSeries: hrSeries,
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
  /// moving time when derived, else elapsed — null with no
  /// distance (Juno §F.3: pace is calculated, labelled Avg pace).
  double? get paceSecPerMile {
    if (distanceMeters <= 0) return null;
    final seconds = movingSec ?? elapsedSec;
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

/// Parses [bytes] as a run file. Dispatch: FIT signature →
/// unsupported (Juno §D4); extension, then content sniff, for
/// GPX/TCX; anything else → unsupported. A damaged GPX/TCX →
/// malformed (§D3). Never throws.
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
    if (_looksLikeFit(bytes) || lower.endsWith('.fit')) {
      return RunParseFailure.unsupported();
    }
    final fileSha = sha256.convert(bytes).toString();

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
  required double distanceMeters,
  required int? avgHrBpm,
  required int? maxHrBpm,
  required int? calories,
  required double? elevationGainM,
  required List<HrSample> rawHrSeries,
  List<List<RunRoutePoint>> route = const [],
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
    routeSegments: compactRunRoute(route),
    elapsedEstimated: elapsedEstimated,
    distanceMeters: distanceMeters,
    avgHrBpm: avg,
    maxHrBpm: max,
    calories: (calories != null && calories > 0) ? calories : null,
    elevationGainM: elevationGainM,
    hrSeries: series,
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
  for (final seg in segments) {
    final segTimed = seg.where((p) => p.timeMs != null).toList()
      ..sort((a, b) => a.timeMs!.compareTo(b.timeMs!));
    final segmentGain = _elevationGain([for (final point in segTimed) point.ele]);
    if (segmentGain != null) {
      gain += segmentGain;
      hasElevation = true;
    }
    for (var i = 0; i < segTimed.length; i++) {
      if (i == 0) continue;
      final prev = segTimed[i - 1];
      final cur = segTimed[i];
      final d = _haversineMeters(prev.lat, prev.lon, cur.lat, cur.lon);
      distance += d;
      final dt = (cur.timeMs! - prev.timeMs!) / 1000.0;
      // Moving = intervals where the point actually moved
      // (speed above a walk-noise floor of 0.5 m/s).
      if (dt > 0 && d / dt >= 0.5) movingSec += dt;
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
  );
}

