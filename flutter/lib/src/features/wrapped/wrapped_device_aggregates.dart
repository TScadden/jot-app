import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Device aggregates for Wrapped (DESIGN.md §6): the server holds
/// no REM/awakenings, no workouts/distance, and no HC flagged
/// hours, so the app computes them ON-DEVICE from Health Connect
/// history and uploads them to
/// `POST /api/sync/wrapped-device-aggregates`.
///
/// Method discipline (the R1 lesson): heart coverage comes from
/// hourly BPM_MAX AGGREGATE buckets (the bridge's
/// `readWrappedYearAggregates` uses aggregateGroupByDuration) —
/// never raw intraday sample reads. Sleep stages and exercise
/// sessions are session RECORDS (HC exposes no stage aggregate);
/// distance is one aggregate() call. All reduction below is pure
/// Dart over the seam's raw rows, so the math is testable against
/// a fake seam with no platform channel.

// ── Raw seam rows ────────────────────────────────────────────────

/// One sleep session's stage totals, as shipped by the bridge.
class WrappedRawSleepSession {
  final int startMs;
  final int endMs;
  final int remMinutes;
  final int deepMinutes;

  /// Count of awake-stage segments in the session (awakenings).
  final int awakeCount;
  final int asleepMinutes;

  const WrappedRawSleepSession({
    required this.startMs,
    required this.endMs,
    required this.remMinutes,
    required this.deepMinutes,
    required this.awakeCount,
    required this.asleepMinutes,
  });
}

/// One exercise session's span, as shipped by the bridge.
class WrappedRawExerciseSession {
  final int startMs;
  final int endMs;

  const WrappedRawExerciseSession({required this.startMs, required this.endMs});
}

/// One hourly heart-rate aggregate bucket (BPM_MAX for that hour).
class WrappedRawHourlyHr {
  final int hourStartMs;
  final int maxBpm;

  const WrappedRawHourlyHr({required this.hourStartMs, required this.maxBpm});
}

/// Everything the bridge read for one year window.
class WrappedRawYearData {
  final List<WrappedRawSleepSession> sleepSessions;
  final List<WrappedRawExerciseSession> exerciseSessions;

  /// Whether the bridge's exercise read COMPLETED — every chunk
  /// and page walked, no exception, no deadline breach (workout
  /// coverage, Dec 25, 2026). When false, [exerciseSessions] is a
  /// cleared or truncated row set and must never be uploaded as
  /// totals. Completeness is NEVER a default: it defaults to
  /// false, and only the channel parser (on the bridge's explicit
  /// marker) or an explicit test-seam declaration can set it — a
  /// null/missing/malformed bridge response can therefore never
  /// masquerade as a completed read, and a completed read with
  /// zero sessions is distinguishable from no information at all.
  final bool exerciseComplete;

  /// Window distance total in meters, or null when absent (no
  /// READ_DISTANCE grant on current builds — see the bridge doc).
  final double? distanceMeters;
  final List<WrappedRawHourlyHr> hourlyHr;

  const WrappedRawYearData({
    this.sleepSessions = const [],
    this.exerciseSessions = const [],
    this.exerciseComplete = false,
    this.distanceMeters,
    this.hourlyHr = const [],
  });
}

/// The source seam. Production is [HealthConnectWrappedSource];
/// tests substitute a fake.
abstract class WrappedHcSource {
  Future<WrappedRawYearData> readYear(int year);
}

/// Production source: the Health Connect bridge's
/// `readWrappedYearAggregates` method (aggregate queries — see
/// the file header). Throws on any channel failure; the sync
/// service below is failure-silent around it.
class HealthConnectWrappedSource implements WrappedHcSource {
  final MethodChannel _channel;

  HealthConnectWrappedSource({MethodChannel? channel})
      : _channel =
            channel ?? const MethodChannel(HealthConnectService.channelName);

  @override
  Future<WrappedRawYearData> readYear(int year) async {
    final raw = await _channel
        .invokeMethod<Map<dynamic, dynamic>>('readWrappedYearAggregates', {
      'year': year,
    });
    // A null response is NO information: an empty, INCOMPLETE
    // read (the constructor's fail-closed default) — never a
    // valid zero.
    if (raw == null) return const WrappedRawYearData();

    int asInt(dynamic v) => v is num ? v.toInt() : 0;

    List<T> parseList<T>(dynamic v, T Function(Map<dynamic, dynamic>) f) {
      if (v is! List) return const [];
      return [
        for (final item in v)
          if (item is Map<dynamic, dynamic>) f(item),
      ];
    }

    // Strict exercise parsing (Dec 25, 2026): the completion
    // marker is only as good as the rows behind it. When the
    // bridge claims completion, exerciseSessions must be an
    // actual List whose every row is a map with numeric
    // start/end — a null or string exerciseSessions, or any
    // malformed row, voids the marker (fail-closed) instead of
    // parsing to an empty list that would upload as a verified
    // zero or a silently truncated count. A genuinely empty
    // list stays a valid verified zero.
    var exerciseWellFormed = true;
    final exerciseSessions = <WrappedRawExerciseSession>[];
    final exerciseRaw = raw['exerciseSessions'];
    if (exerciseRaw is List) {
      for (final item in exerciseRaw) {
        if (item is Map<dynamic, dynamic> &&
            item['startMs'] is num &&
            item['endMs'] is num) {
          exerciseSessions.add(WrappedRawExerciseSession(
            startMs: asInt(item['startMs']),
            endMs: asInt(item['endMs']),
          ));
        } else {
          exerciseWellFormed = false;
        }
      }
    } else {
      exerciseWellFormed = false;
    }

    final distanceRaw = raw['distanceMeters'];
    return WrappedRawYearData(
      sleepSessions: parseList(
        raw['sleepSessions'],
        (m) => WrappedRawSleepSession(
          startMs: asInt(m['startMs']),
          endMs: asInt(m['endMs']),
          remMinutes: asInt(m['remMinutes']),
          deepMinutes: asInt(m['deepMinutes']),
          awakeCount: asInt(m['awakeCount']),
          asleepMinutes: asInt(m['asleepMinutes']),
        ),
      ),
      exerciseSessions: exerciseSessions,
      // Fail-closed: only the bridge's explicit completion marker
      // admits the exercise rows as totals. A missing marker (an
      // older bridge shape) reads as incomplete, never complete —
      // and a marker backed by malformed rows is void.
      exerciseComplete: raw['exerciseComplete'] == true && exerciseWellFormed,
      distanceMeters:
          distanceRaw is num && distanceRaw > 0 ? distanceRaw.toDouble() : null,
      hourlyHr: parseList(
        raw['hourlyHr'],
        (m) => WrappedRawHourlyHr(
          hourStartMs: asInt(m['hourStartMs']),
          maxBpm: asInt(m['maxBpm']),
        ),
      ),
    );
  }
}

// ── The reduced payload (DESIGN §6 upload shape) ─────────────────

class WrappedDeviceAggregatePayload {
  final int year;

  /// Sleep stage totals for the window.
  final int sleepRemMinutes;
  final int sleepDeepMinutes;
  final int sleepAwakenings;
  final int sleepSessions;

  /// Workout totals for the window.
  final int workoutSessions;
  final int workoutMinutes;
  final double? workoutDistanceMeters;

  /// Whether the exercise read completed (see
  /// [WrappedRawYearData.exerciseComplete]). The upload carries
  /// the `workouts` section ONLY when this is true — an incomplete
  /// read omits the section entirely, so the server falls back to
  /// log days or reports workouts unavailable instead of storing
  /// a cleared/truncated count as fact. A complete read with zero
  /// sessions uploads a genuine verified zero.
  final bool workoutsComplete;

  /// Per-day heart coverage: local date (`yyyy-MM-dd`) → hours in
  /// that day whose hourly BPM_MAX crossed 100 (flagged hours).
  final Map<String, int> heartFlaggedHoursByDay;

  /// Days with any HC heart-rate coverage at all.
  final Set<String> heartCoveredDays;

  final DateTime computedAt;

  /// The ACTUAL span of the data read (C-A2 / B-5 honesty): the
  /// earliest and latest local dates carrying any session or
  /// heart-coverage data in the computed sections — never an
  /// unconditional full-year claim. Null when the read carried no
  /// data at all (the sync layer does not upload in that case).
  final String? sourceWindowStart;
  final String? sourceWindowEnd;

  const WrappedDeviceAggregatePayload({
    required this.year,
    required this.sleepRemMinutes,
    required this.sleepDeepMinutes,
    required this.sleepAwakenings,
    required this.sleepSessions,
    required this.workoutSessions,
    required this.workoutMinutes,
    required this.workoutDistanceMeters,
    required this.workoutsComplete,
    required this.heartFlaggedHoursByDay,
    required this.heartCoveredDays,
    required this.computedAt,
    required this.sourceWindowStart,
    required this.sourceWindowEnd,
  });

  /// The upload body, key-by-key against the pinned contract
  /// (CONTRACT-device-aggregate.json; ground truth = the server
  /// validator in wt-server `src/routes/sync.js`,
  /// POST /wrapped-device-aggregates):
  ///
  /// - `payload.heartCoverage` is the FLAT `{date: flaggedHours}`
  ///   map (DESIGN §6, J-8) — integer hours 0–24 per `yyyy-MM-dd`
  ///   date. The server validator rejects any other shape with
  ///   400 `invalid_device_aggregate` (F-A2: the earlier nested
  ///   `{flaggedHoursByDay, coveredDays}` object never landed).
  ///   The covered-day set is NOT uploaded: the server derives
  ///   coverage from `daily_biometrics`, and no extra key rides
  ///   without a contract amendment.
  /// - `payload.sleep` / `payload.workouts` carry the section
  ///   totals the generation service reads (`sleep.remMinutes`,
  ///   `sleep.awakenings`, `workouts.sessions/minutes/
  ///   distanceMeters`).
  /// - Top level: `{year, payload, computedAt, sourceWindowStart,
  ///   sourceWindowEnd}` — the window bounds are the real data
  ///   span (C-A2), null only when no data was read.
  Map<String, dynamic> toUploadJson() => {
        'year': year,
        'payload': {
          'sleep': {
            'remMinutes': sleepRemMinutes,
            'deepMinutes': sleepDeepMinutes,
            'awakenings': sleepAwakenings,
            'sessions': sleepSessions,
          },
          // Workout coverage (Dec 25, 2026): the section rides
          // ONLY on a completed exercise read, marked
          // `complete: true` — the marker the server requires
          // before it treats device numbers as confirmed or lets
          // them replace a previously verified section.
          if (workoutsComplete)
            'workouts': {
              'sessions': workoutSessions,
              'minutes': workoutMinutes,
              'complete': true,
              if (workoutDistanceMeters != null)
                'distanceMeters': workoutDistanceMeters,
            },
          'heartCoverage': {
            for (final day in heartFlaggedHoursByDay.keys.toList()..sort())
              day: heartFlaggedHoursByDay[day],
          },
        },
        'computedAt': computedAt.millisecondsSinceEpoch,
        'sourceWindowStart': sourceWindowStart,
        'sourceWindowEnd': sourceWindowEnd,
      };
}

String _dayKey(DateTime local) {
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  return '${local.year}-$m-$d';
}

/// Pure reduction: raw seam rows → the §6 payload.
///
/// Zero rule (founder standing rule): a 0 in biometric data is a
/// failed read, never a value — a session's REM/deep minutes count
/// only when > 0, an hourly bucket counts only when its max is
/// > 0, and a bucket flags its hour only when max > 100. Counts of
/// things (sessions, awake segments) are not biometric values and
/// keep their natural zeros.
WrappedDeviceAggregatePayload computeWrappedDeviceAggregates({
  required int year,
  required WrappedRawYearData raw,
  required DateTime computedAt,
}) {
  var rem = 0;
  var deep = 0;
  var awakenings = 0;
  for (final s in raw.sleepSessions) {
    if (s.remMinutes > 0) rem += s.remMinutes;
    if (s.deepMinutes > 0) deep += s.deepMinutes;
    if (s.awakeCount > 0) awakenings += s.awakeCount;
  }

  // Workout totals with overlap dedup (Dec 25, 2026): the same
  // workout is often written by two sources (watch + phone) as
  // overlapping records, and a session can span midnight — raw
  // row counting double-counts both sessions and minutes. Merge
  // overlapping spans first; each merged span is one session and
  // minutes are the merged length. Non-positive spans are failed
  // rows and never count.
  final spans = <(int, int)>[
    for (final e in raw.exerciseSessions)
      if (e.endMs > e.startMs) (e.startMs, e.endMs),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  var workoutSessions = 0;
  var workoutMinutes = 0;
  int? mergeStart;
  var mergeEnd = 0;
  for (final (start, end) in spans) {
    if (mergeStart == null || start >= mergeEnd) {
      if (mergeStart != null) {
        workoutSessions += 1;
        workoutMinutes += (mergeEnd - mergeStart) ~/ 60000;
      }
      mergeStart = start;
      mergeEnd = end;
    } else if (end > mergeEnd) {
      mergeEnd = end;
    }
  }
  if (mergeStart != null) {
    workoutSessions += 1;
    workoutMinutes += (mergeEnd - mergeStart) ~/ 60000;
  }

  final flagged = <String, int>{};
  final covered = <String>{};
  for (final bucket in raw.hourlyHr) {
    if (bucket.maxBpm <= 0) continue;
    final day = _dayKey(
        DateTime.fromMillisecondsSinceEpoch(bucket.hourStartMs));
    covered.add(day);
    if (bucket.maxBpm > 100) {
      flagged[day] = (flagged[day] ?? 0) + 1;
    }
  }

  // C-A2 (B-5 honesty): the source window is the ACTUAL span of
  // the data read — min/max local dates across every computed
  // section (sleep sessions span start→end days, exercise
  // sessions likewise, heart coverage days from buckets that
  // carried a real read). A full-year claim here would make the
  // server's ≥90% REM/awakenings coverage gate vacuous.
  final dataDays = <String>{
    for (final s in raw.sleepSessions) ...[
      _dayKey(DateTime.fromMillisecondsSinceEpoch(s.startMs)),
      _dayKey(DateTime.fromMillisecondsSinceEpoch(s.endMs)),
    ],
    for (final e in raw.exerciseSessions) ...[
      _dayKey(DateTime.fromMillisecondsSinceEpoch(e.startMs)),
      _dayKey(DateTime.fromMillisecondsSinceEpoch(e.endMs)),
    ],
    ...covered,
  }.toList()
    ..sort();

  return WrappedDeviceAggregatePayload(
    year: year,
    sleepRemMinutes: rem,
    sleepDeepMinutes: deep,
    sleepAwakenings: awakenings,
    sleepSessions: raw.sleepSessions.length,
    workoutSessions: workoutSessions,
    workoutMinutes: workoutMinutes,
    workoutsComplete: raw.exerciseComplete,
    workoutDistanceMeters:
        (raw.distanceMeters != null && raw.distanceMeters! > 0)
            ? raw.distanceMeters
            : null,
    heartFlaggedHoursByDay: flagged,
    heartCoveredDays: covered,
    computedAt: computedAt,
    sourceWindowStart: dataDays.isEmpty ? null : dataDays.first,
    sourceWindowEnd: dataDays.isEmpty ? null : dataDays.last,
  );
}

// ── Throttled, failure-silent upload ─────────────────────────────

/// Computes + uploads the device aggregates at most once per day
/// per (owner, year), and only when there is anything to send.
/// Every failure is silent: Wrapped works without the aggregate
/// (the server falls back per DESIGN §6), and this must never
/// block app open — callers fire it unawaited.
class WrappedDeviceAggregateSync {
  final TabsBackend Function() _backendFactory;
  final WrappedHcSource _source;
  final DateTime Function() _now;
  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  /// Captures the (owner, session generation) pair under the
  /// backend's credentials lock — the existing owner-bound
  /// session helper (TabsBackend.captureCoachActionSession),
  /// consulted at the commit. The generation is the actual
  /// auth-session fence: the upload is posted with it as
  /// expectedGeneration, and the backend's authed send reads
  /// the CURRENT token under the same lock and refuses when
  /// the generation has moved, re-checking after any 401
  /// refresh. Injectable for tests.
  final Future<({String owner, int generation})?> Function(
      TabsBackend backend)? _sessionCapture;

  WrappedDeviceAggregateSync({
    TabsBackend Function()? backendFactory,
    WrappedHcSource? source,
    DateTime Function()? now,
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
    this._sessionCapture,
  })  : _backendFactory = backendFactory ?? (() => TabsBackend()),
        _source = source ?? HealthConnectWrappedSource(),
        _now = now ?? DateTime.now,
        _read = read ??
            ((key) => const FlutterSecureStorage().read(key: key)),
        _write = write ??
            ((key, value) =>
                const FlutterSecureStorage().write(key: key, value: value));

  static String _stampKey(String owner, int year) =>
      'wrapped_device_agg_last_upload_${owner.trim().toLowerCase()}_$year';

  /// True when an upload landed. Never throws.
  Future<bool> maybeUpload({
    required String ownerEmail,
    required int year,
    bool force = false,
  }) async {
    try {
      final owner = ownerEmail.trim().toLowerCase();
      if (owner.isEmpty) return false;
      final today = _dayKey(_now());
      if (!force) {
        final last = await _read(_stampKey(owner, year));
        if (last == today) return false; // once per day, per §6
      }
      final raw = await _source.readYear(year);
      // A COMPLETED exercise read is itself data (Dec 25, 2026):
      // even with zero sessions it is a genuine verified zero
      // that must be able to land and replace an older count.
      // Incomplete exercise rows are not data: they never justify
      // an upload on their own. Other streams keep their existing
      // rules exactly.
      final hasData = raw.sleepSessions.isNotEmpty ||
          raw.exerciseComplete ||
          raw.hourlyHr.isNotEmpty;
      if (!hasData) return false;
      final payload = computeWrappedDeviceAggregates(
        year: year,
        raw: raw,
        computedAt: _now(),
      );
      // Owner/session authority at the commit (Dec 25, 2026):
      // capture the (owner, generation) pair under the
      // credentials lock NOW, after the long bridge read. If the
      // signed-in account changed during the read, the captured
      // owner is no longer the owner this aggregate was computed
      // for — it does not upload. The post itself is fenced to
      // the captured generation, so a switch or sign-out in the
      // remaining instant is refused by the backend's send,
      // which re-reads the token under the same lock (and
      // re-checks after any 401 refresh). A token rotation
      // inside the same session keeps the generation — same
      // account, the upload still lands.
      final backend = _backendFactory();
      final captured = await (_sessionCapture?.call(backend) ??
          backend.captureCoachActionSession());
      if (captured == null || captured.owner != owner) return false;
      final ok = await backend.postWrappedDeviceAggregates(
          payload.toUploadJson(),
          expectedGeneration: captured.generation);
      if (ok) {
        await _write(_stampKey(owner, year), today);
      }
      return ok;
    } catch (_) {
      // Failure-silent by contract (§6): absence degrades, never
      // fabricates, never blocks.
      return false;
    }
  }

  /// Debug/testing view of the payload encoding (the upload body
  /// is otherwise only observable at the backend seam).
  @visibleForTesting
  static String debugEncodeUpload(WrappedDeviceAggregatePayload p) =>
      jsonEncode(p.toUploadJson());
}
