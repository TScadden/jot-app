/// Runs tool (Nov 29, 2026) — pure parser layer for imported run
/// files (SPEC.md / RECON.md proposal; Juno privacy pass
/// JUNO-PRIVACY.md §A/§D/§F).
///
/// Bytes in, one [ParsedRun] out, for every format: GPX and TCX
/// parse in v1; FIT is RECOGNISED but unsupported in v1 (Juno §D4
/// copy, never a generic error). The interface is bytes-in from
/// day one so the v1.1 FIT parser is additive only.
///
/// Privacy by construction (Juno §A): the parser computes
/// distance / elevation gain from the file's track points IN
/// MEMORY and discards the trace. [ParsedRun] carries no
/// latitude/longitude, no trackpoints, no raw file content — only
/// summaries plus the HR series (filtered to bpm > 0 and
/// downsampled to at most [kRunHrSeriesCap] points through the
/// existing Heart path). Parse failures may surface a format name
/// and a failure code only — never file content (Juno §F.5).
///
/// The parser never throws across the UI boundary: every outcome
/// is a sealed [RunParseResult] with user-facing copy constants
/// (Juno §D3/§D4 verbatim).
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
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
enum RunParseFailureCode { malformed, unsupported, tooLarge }

/// One parsed run: summaries + the capped HR series. No trace.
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
    required this.fileSha256,
    required this.fingerprint,
  });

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
  factory RunParseFailure.tooLarge() => const RunParseFailure(
      RunParseFailureCode.tooLarge, kRunMalformedTitle, kRunMalformedBody);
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
}) {
  final elapsedSec = ((endMs - startMs) / 1000).round();
  if (startMs <= 0 || endMs <= startMs || distanceMeters < 0) {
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
    movingSec: (movingSec != null && movingSec > 0) ? movingSec : null,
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
  return t == null ? null : double.tryParse(t);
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
  final segments = <List<_GpxPoint>>[];
  for (final seg in _byLocal(root, 'trkseg')) {
    final points = <_GpxPoint>[];
    for (final pt in seg.childElements.where((e) => e.name.local == 'trkpt')) {
      final lat = double.tryParse(pt.getAttribute('lat') ?? '');
      final lon = double.tryParse(pt.getAttribute('lon') ?? '');
      if (lat == null || lon == null) continue;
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
  final elevations = <double?>[];
  for (final seg in segments) {
    final segTimed = seg.where((p) => p.timeMs != null).toList()
      ..sort((a, b) => a.timeMs!.compareTo(b.timeMs!));
    for (var i = 0; i < segTimed.length; i++) {
      elevations.add(segTimed[i].ele);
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
  final trk = _byLocal(root, 'trk').firstOrNull;
  if (trk != null) {
    title = _childText(trk, 'name');
    sport = _childText(trk, 'type');
  }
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
    elevationGainM: _elevationGain(elevations),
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
  // Prefer a Running activity; accept any sport and label from it.
  final activity = activities.firstWhere(
    (a) =>
        (a.getAttribute('Sport') ?? '').trim().toLowerCase() == 'running',
    orElse: () => activities.first,
  );
  final sport = activity.getAttribute('Sport');

  final laps = _byLocal(activity, 'Lap').toList();
  var lapTimeSec = 0.0;
  var lapDistance = 0.0;
  var hasLapDistance = false;
  int? calories;
  var weightedHrSum = 0.0;
  var weightedHrTime = 0.0;
  int? maxHr;
  int? firstLapStartMs;
  for (final lap in laps) {
    firstLapStartMs ??= _parseTimeMs(lap.getAttribute('StartTime'));
    final t = _childDouble(lap, 'TotalTimeSeconds');
    if (t != null) lapTimeSec += t;
    final d = _childDouble(lap, 'DistanceMeters');
    if (d != null) {
      lapDistance += d;
      hasLapDistance = true;
    }
    final cal = _childDouble(lap, 'Calories');
    if (cal != null) calories = (calories ?? 0) + cal.round();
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
  final trackpoints = _byLocal(activity, 'Trackpoint').toList();
  final hrRaw = <HrSample>[];
  final elevations = <double?>[];
  int? firstTpMs;
  int? lastTpMs;
  double? lastTpDistance;
  var tpDistance = 0.0;
  var movingSec = 0.0;
  int? prevTpMs;
  double? prevTpDist;
  double? prevLat;
  double? prevLon;
  var haversine = 0.0;
  for (final tp in trackpoints) {
    final tMs = _parseTimeMs(_childText(tp, 'Time'));
    if (tMs != null) {
      firstTpMs ??= tMs;
      lastTpMs = tMs;
    }
    final hrEl = _child(tp, 'HeartRateBpm');
    final hr = hrEl == null ? null : _childDouble(hrEl, 'Value');
    if (tMs != null && hr != null) {
      hrRaw.add(HrSample(timeMs: tMs, bpm: hr.round()));
    }
    elevations.add(_childDouble(tp, 'AltitudeMeters'));
    final dist = _childDouble(tp, 'DistanceMeters');
    if (dist != null) {
      lastTpDistance = dist;
      if (dist > tpDistance) tpDistance = dist;
    }
    final pos = _child(tp, 'Position');
    final lat = pos == null ? null : _childDouble(pos, 'LatitudeDegrees');
    final lon = pos == null ? null : _childDouble(pos, 'LongitudeDegrees');
    if (lat != null && lon != null && prevLat != null && prevLon != null) {
      haversine += _haversineMeters(prevLat, prevLon, lat, lon);
    }
    if (lat != null && lon != null) {
      prevLat = lat;
      prevLon = lon;
    }
    if (tMs != null && prevTpMs != null && prevTpDist != null && dist != null) {
      final dt = (tMs - prevTpMs) / 1000.0;
      if (dt > 0 && dist - prevTpDist >= 0.5) movingSec += dt;
    }
    if (tMs != null) prevTpMs = tMs;
    if (dist != null) prevTpDist = dist;
  }

  final startMs = firstTpMs ?? firstLapStartMs;
  if (startMs == null) return RunParseFailure.malformed();
  final int endMs;
  if (lapTimeSec > 0) {
    endMs = startMs + (lapTimeSec * 1000).round();
  } else if (lastTpMs != null && lastTpMs > startMs) {
    endMs = lastTpMs;
  } else {
    return RunParseFailure.malformed();
  }

  // Lap aggregates are authoritative when present; trackpoint
  // distance next; position-derived haversine last (RECON).
  final distance = hasLapDistance
      ? lapDistance
      : (lastTpDistance != null ? tpDistance : haversine);

  return _finish(
    format: RunFileFormat.tcx,
    fileName: fileName,
    fileSha: fileSha,
    title: null,
    sportLabel: sport,
    startMs: startMs,
    endMs: endMs,
    movingSec: movingSec.round(),
    distanceMeters: distance,
    avgHrBpm: weightedHrTime > 0
        ? (weightedHrSum / weightedHrTime).round()
        : null,
    maxHrBpm: maxHr,
    calories: calories,
    elevationGainM: _elevationGain(elevations),
    rawHrSeries: hrRaw,
  );
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
