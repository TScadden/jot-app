import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSpikeEvent;
import 'package:tabs_lab/src/data/owner_slot.dart';

const dailyScoreMinimumLegs = 2;

int dailyScoreLegCount(num? sleep, num? hrv, num? restingHr) =>
    (sleep == null ? 0 : 1) +
    (hrv == null ? 0 : 1) +
    (restingHr == null ? 0 : 1);

/// R70 WS1 — the historical health store.
///
/// The founder's standing prescription (Sep 2026): a normalized local
/// health database, fed by Health Connect syncs, so the app can reach
/// ALL-TIME data instead of Health Connect's ~2–4 week retention
/// window.
///
/// The Sep 30, 2026 incident is the design constraint: the native
/// app's caches were truncated to 14 days because writers OVERWROTE
/// instead of merging. This store is therefore MERGE-ONLY, forever:
///
/// - [mergeRefresh] (Health Connect captures): a non-null incoming
///   field overwrites the stored field (HC is the source of truth
///   inside its window); a null/absent incoming field NEVER erases a
///   stored value; the stored date set NEVER shrinks.
/// - [mergeFillGaps] (imports): fills only fields that are currently
///   null; existing stored values always win.
///
/// Founder zero rule, enforced on the way in for BOTH modes (see
/// `health_data.dart`): incoming restingHr / sleep / deep / calories /
/// HRV values ≤ 0 are treated as ABSENT — never stored, never an
/// overwrite. A CSV "0" cell is a failed read, not data. `spikeCount`
/// is the exception: 0 is REAL data there (a sampled day with no
/// spikes) and is stored.
///
/// Persistence mirrors the sibling stores (HeartDataCache /
/// HomeDataCache / CoachMemoryStore): one JSON blob in the encrypted
/// file cache (AES-256-GCM chunks, data key in Keystore-backed
/// secure storage — see encrypted_file_cache.dart), an in-memory map
/// warmed lazily, `debugSetStore`/`debugReset` test hooks, and
/// account binding by normalized owner email. An account change never
/// deletes history: a snapshot owned by a different account leaves
/// memory and is parked under that account's own key, and the current
/// account's parked snapshot comes back (see [OwnerSlot]). When no
/// account is known, nothing is moved or dropped.

/// One day of biometrics, keyed by [date] ("YYYY-MM-DD",
/// device-local). Immutable; every field nullable (null = no data,
/// never an invented value).
class DailyBiometrics {
  final String date; // "YYYY-MM-DD"

  /// Resting HR (bpm) as produced by `readRestingHrHistory` — the
  /// per-day HR series every reader uses.
  final int? restingHrBpm;

  /// Sleep minutes as produced by `readSleepHistory` (`{date, mins,
  /// deep}`).
  final int? sleepMinutes;
  final int? deepSleepMinutes;

  /// HR spike count as produced by `readSpikeCounts` /
  /// `computeDailyHrSummary`. 0 is REAL data here.
  final int? spikeCount;

  // ── Spike summary fields (MCP spike-data package, Nov 23, 2026) ──
  //
  // Produced by `computeDailyHrSpikeSummary` (health_data.dart) in
  // the SAME capture pass that produces [spikeCount], from the
  // day's valid HR samples — one walk, so the fields agree with
  // the count by construction. All five are null together on a
  // day with no HR samples (never invented); on a sampled day
  // they are all present, and 0 is REAL data for the minutes
  // fields (a sampled day with no time over the threshold),
  // exactly like [spikeCount]. [spikeEvents] is the count's own
  // segmentation capped to the top 5 by peak — an EMPTY list is
  // real data (a sampled day with no spikes); the full count
  // always lives in [spikeCount].

  /// The day's highest valid HR reading (bpm).
  final int? maxHrBpm;

  /// Epoch ms of the FIRST sample attaining [maxHrBpm].
  final int? maxHrAtMs;

  /// Time-weighted minutes with bpm over 100 (see
  /// `computeDailyHrSpikeSummary`).
  final int? minutesOver100;

  /// Time-weighted minutes with bpm over 120.
  final int? minutesOver120;

  /// Top-5 spike events by peak: `{startMs, peakBpm,
  /// durationMinutes}` each.
  final List<HrSpikeEvent>? spikeEvents;

  /// Calories (kcal) as produced by `readCaloriesHistory`.
  ///
  /// Definition note (verified against the bridge, MainActivity.kt
  /// `readCaloriesHistory`): the bridge aggregates BOTH
  /// ActiveCaloriesBurned and TotalCaloriesBurned per day and returns
  /// `active ?: total` (0 when both are null, which the zero rule
  /// then treats as absent). So despite the field's historical
  /// "total calories" naming in the brief, the stored value is the
  /// bridge's active-preferred figure — the SAME definition every
  /// other reader (Weekly Snapshot, Key Metrics, reports) uses.
  /// The definition is deliberately NOT changed here.
  final int? caloriesKcal;

  /// HRV RMSSD (ms) — the per-day value. Since R71 the store's
  /// writers (capture + the WS2 union) fill it from the bridge
  /// range read `readHrvSamples` with Dart-side day attribution
  /// (see `attributeDailyHrv`); screen-level readers may still use
  /// the per-day `readHrvRmssd`.
  final double? hrvRmssdMs;

  /// HRV SDNN (ms) — the per-day iOS value (HealthKit chunk 4,
  /// design §5). A SEPARATE field beside [hrvRmssdMs] — never
  /// instead of it, never merged into it: SDNN and RMSSD are
  /// different measurements and no conversion factor between them
  /// exists or may be invented. Written ONLY by the iOS capture
  /// leg (from `readHrvSdnnSamples` with `attributeDailySdnn`);
  /// Android capture never writes it. Since chunk 7 the Daily
  /// Score's HRV component reads this field for SDNN-only days
  /// (scored against an SDNN-only personal baseline; the series
  /// are never mixed — see `daily_score.dart`). Serialization adds the `hrvSdnnMs`
  /// key only when present; blobs written before this field
  /// existed parse with it null (migration-safe).
  final double? hrvSdnnMs;

  // ── R70 Daily Score fields (score write paths ONLY) ──────────
  //
  // Written exclusively through the store's two score write paths:
  // [HealthHistoryStore.persistScore] (the engine's write-once
  // first scoring) and [HealthHistoryStore.replaceScore] (the
  // founder-directed, user-initiated refresh — the ONLY path that
  // may ever rewrite a score, and only on an explicit tap; see
  // replaceScore's doc). Automatic behavior stays write-once:
  // once [dailyScore] is set no capture, import, or engine run
  // recomputes or rewrites it, so later baseline drift never
  // rewrites history. Captures and imports NEVER touch these
  // fields: neither merge mode includes them in its field set
  // (the merges carry the EXISTING values through untouched), and
  // [sanitized] strips them from every incoming row, so even a
  // hand-built row carrying scores cannot smuggle them in through
  // a merge. 0 is a legitimate score here — the biometric zero
  // rule does NOT apply to score fields. Which components
  // contributed to a day's score is derived from which of the
  // component fields are non-null.

  /// The day's Daily Score, 0–100 (rounded whole number).
  final int? dailyScore;

  /// Sleep component score, 0–100, or null when the sleep
  /// component did not contribute to [dailyScore].
  final int? scoreSleep;

  /// HRV component score, 0–100, or null when it did not
  /// contribute.
  final int? scoreHrv;

  /// Resting-HR component score, 0–100, or null when it did not
  /// contribute.
  final int? scoreRestingHr;

  int get scoreLegCount =>
      dailyScoreLegCount(scoreSleep, scoreHrv, scoreRestingHr);

  bool get hasMinimumScore =>
      dailyScore != null && scoreLegCount >= dailyScoreMinimumLegs;

  const DailyBiometrics({
    required this.date,
    this.restingHrBpm,
    this.sleepMinutes,
    this.deepSleepMinutes,
    this.spikeCount,
    this.caloriesKcal,
    this.hrvRmssdMs,
    this.hrvSdnnMs,
    this.maxHrBpm,
    this.maxHrAtMs,
    this.minutesOver100,
    this.minutesOver120,
    this.spikeEvents,
    this.dailyScore,
    this.scoreSleep,
    this.scoreHrv,
    this.scoreRestingHr,
  });

  bool get hasAnyValue =>
      restingHrBpm != null ||
      sleepMinutes != null ||
      deepSleepMinutes != null ||
      spikeCount != null ||
      caloriesKcal != null ||
      hrvRmssdMs != null ||
      hrvSdnnMs != null ||
      maxHrBpm != null ||
      dailyScore != null;

  DailyBiometrics copyWith({
    int? restingHrBpm,
    int? sleepMinutes,
    int? deepSleepMinutes,
    int? spikeCount,
    int? caloriesKcal,
    double? hrvRmssdMs,
    double? hrvSdnnMs,
    int? maxHrBpm,
    int? maxHrAtMs,
    int? minutesOver100,
    int? minutesOver120,
    List<HrSpikeEvent>? spikeEvents,
  }) =>
      DailyBiometrics(
        date: date,
        restingHrBpm: restingHrBpm ?? this.restingHrBpm,
        sleepMinutes: sleepMinutes ?? this.sleepMinutes,
        deepSleepMinutes: deepSleepMinutes ?? this.deepSleepMinutes,
        spikeCount: spikeCount ?? this.spikeCount,
        caloriesKcal: caloriesKcal ?? this.caloriesKcal,
        hrvRmssdMs: hrvRmssdMs ?? this.hrvRmssdMs,
        hrvSdnnMs: hrvSdnnMs ?? this.hrvSdnnMs,
        maxHrBpm: maxHrBpm ?? this.maxHrBpm,
        maxHrAtMs: maxHrAtMs ?? this.maxHrAtMs,
        minutesOver100: minutesOver100 ?? this.minutesOver100,
        minutesOver120: minutesOver120 ?? this.minutesOver120,
        spikeEvents: spikeEvents ?? this.spikeEvents,
        dailyScore: dailyScore,
        scoreSleep: scoreSleep,
        scoreHrv: scoreHrv,
        scoreRestingHr: scoreRestingHr,
      );

  /// A copy with the four score fields set EXACTLY as given
  /// (nulls included — a non-contributing component stays null).
  /// Used only by the store's two score write paths
  /// ([HealthHistoryStore.persistScore] and
  /// [HealthHistoryStore.replaceScore]); the biometric fields are
  /// carried through untouched.
  DailyBiometrics withScores({
    required int? dailyScore,
    required int? scoreSleep,
    required int? scoreHrv,
    required int? scoreRestingHr,
  }) =>
      DailyBiometrics(
        date: date,
        restingHrBpm: restingHrBpm,
        sleepMinutes: sleepMinutes,
        deepSleepMinutes: deepSleepMinutes,
        spikeCount: spikeCount,
        caloriesKcal: caloriesKcal,
        hrvRmssdMs: hrvRmssdMs,
        hrvSdnnMs: hrvSdnnMs,
        maxHrBpm: maxHrBpm,
        maxHrAtMs: maxHrAtMs,
        minutesOver100: minutesOver100,
        minutesOver120: minutesOver120,
        spikeEvents: spikeEvents,
        dailyScore: dailyScore,
        scoreSleep: scoreSleep,
        scoreHrv: scoreHrv,
        scoreRestingHr: scoreRestingHr,
      );

  Map<String, dynamic> toJson() => {
        'date': date,
        if (restingHrBpm != null) 'restingHrBpm': restingHrBpm,
        if (sleepMinutes != null) 'sleepMinutes': sleepMinutes,
        if (deepSleepMinutes != null) 'deepSleepMinutes': deepSleepMinutes,
        if (spikeCount != null) 'spikeCount': spikeCount,
        if (caloriesKcal != null) 'caloriesKcal': caloriesKcal,
        if (hrvRmssdMs != null) 'hrvRmssdMs': hrvRmssdMs,
        if (hrvSdnnMs != null) 'hrvSdnnMs': hrvSdnnMs,
        if (maxHrBpm != null) 'maxHrBpm': maxHrBpm,
        if (maxHrAtMs != null) 'maxHrAtMs': maxHrAtMs,
        if (minutesOver100 != null) 'minutesOver100': minutesOver100,
        if (minutesOver120 != null) 'minutesOver120': minutesOver120,
        if (spikeEvents != null)
          'spikeEvents': [for (final e in spikeEvents!) e.toJson()],
        if (dailyScore != null) 'dailyScore': dailyScore,
        if (scoreSleep != null) 'scoreSleep': scoreSleep,
        if (scoreHrv != null) 'scoreHrv': scoreHrv,
        if (scoreRestingHr != null) 'scoreRestingHr': scoreRestingHr,
      };

  /// Tolerant parse; applies the zero rule on the way in so a blob
  /// written by any older path can never resurrect a failed read.
  static DailyBiometrics? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final date = raw['date']?.toString();
    if (date == null || date.isEmpty) return null;
    int? asPosInt(dynamic v) {
      final n = v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
      return (n != null && n > 0) ? n : null;
    }

    int? asSpike(dynamic v) {
      final n = v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
      return (n != null && n >= 0) ? n : null;
    }

    double? asPosDouble(dynamic v) {
      final n =
          v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);
      return (n != null && n > 0) ? n : null;
    }

    // Score fields: NO zero rule (0 is a real score), but bounded
    // to the 0–100 range the engine writes. Blobs written before
    // the Daily Score existed simply lack these keys → null.
    int? asScore(dynamic v) {
      final n = v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
      return (n != null && n >= 0 && n <= 100) ? n : null;
    }

    // Spike summary fields: absent on every pre-package blob /
    // server row → null (migration-safe). Malformed event entries
    // are dropped individually; the list is capped at the stored
    // top-5. A present list (even empty) is real data.
    List<HrSpikeEvent>? asEvents(dynamic v) {
      if (v is! List) return null;
      final out = <HrSpikeEvent>[];
      for (final e in v) {
        final parsed = HrSpikeEvent.fromJson(e);
        if (parsed != null) out.add(parsed);
        if (out.length >= 5) break;
      }
      return out;
    }

    return DailyBiometrics(
      date: date,
      restingHrBpm: asPosInt(raw['restingHrBpm']),
      sleepMinutes: asPosInt(raw['sleepMinutes']),
      deepSleepMinutes: asPosInt(raw['deepSleepMinutes']),
      spikeCount: asSpike(raw['spikeCount']),
      caloriesKcal: asPosInt(raw['caloriesKcal']),
      hrvRmssdMs: asPosDouble(raw['hrvRmssdMs']),
      // Absent on every pre-chunk-4 blob → null (migration-safe).
      hrvSdnnMs: asPosDouble(raw['hrvSdnnMs']),
      maxHrBpm: asPosInt(raw['maxHrBpm']),
      maxHrAtMs: asPosInt(raw['maxHrAtMs']),
      // Minutes: 0 is real data (sampled day, nothing over the
      // threshold) — the spikeCount rule, not the positive rule.
      minutesOver100: asSpike(raw['minutesOver100']),
      minutesOver120: asSpike(raw['minutesOver120']),
      spikeEvents: asEvents(raw['spikeEvents']),
      dailyScore: asScore(raw['dailyScore']),
      scoreSleep: asScore(raw['scoreSleep']),
      scoreHrv: asScore(raw['scoreHrv']),
      scoreRestingHr: asScore(raw['scoreRestingHr']),
    );
  }

  /// The zero rule, applied to an incoming row before any merge:
  /// restingHr / sleep / deep / calories / HRV ≤ 0 become absent;
  /// a negative spike count becomes absent (0 stays — it is real).
  ///
  /// The score fields are also STRIPPED here (set to null): this
  /// is the chokepoint every capture/import row passes through, so
  /// no merge can ever write a score — scores are written only by
  /// [HealthHistoryStore.persistScore] and
  /// [HealthHistoryStore.replaceScore], and neither goes through
  /// [sanitized].
  DailyBiometrics sanitized() => DailyBiometrics(
        date: date,
        restingHrBpm:
            (restingHrBpm != null && restingHrBpm! > 0) ? restingHrBpm : null,
        sleepMinutes:
            (sleepMinutes != null && sleepMinutes! > 0) ? sleepMinutes : null,
        deepSleepMinutes: (deepSleepMinutes != null && deepSleepMinutes! > 0)
            ? deepSleepMinutes
            : null,
        spikeCount: (spikeCount != null && spikeCount! >= 0) ? spikeCount : null,
        caloriesKcal:
            (caloriesKcal != null && caloriesKcal! > 0) ? caloriesKcal : null,
        hrvRmssdMs:
            (hrvRmssdMs != null && hrvRmssdMs! > 0) ? hrvRmssdMs : null,
        hrvSdnnMs:
            (hrvSdnnMs != null && hrvSdnnMs! > 0) ? hrvSdnnMs : null,
        // Spike summary: max / its timestamp are positive-only
        // (a 0 max is a failed read, never data); the minutes
        // keep 0 (real, like spikeCount); the event list passes
        // through as parsed (entries are validated at parse).
        maxHrBpm: (maxHrBpm != null && maxHrBpm! > 0) ? maxHrBpm : null,
        maxHrAtMs: (maxHrAtMs != null && maxHrAtMs! > 0) ? maxHrAtMs : null,
        minutesOver100:
            (minutesOver100 != null && minutesOver100! >= 0)
                ? minutesOver100
                : null,
        minutesOver120:
            (minutesOver120 != null && minutesOver120! >= 0)
                ? minutesOver120
                : null,
        spikeEvents: spikeEvents,
        // dailyScore / scoreSleep / scoreHrv / scoreRestingHr:
        // deliberately null — see the doc above.
      );

  @override
  bool operator ==(Object other) =>
      other is DailyBiometrics &&
      other.date == date &&
      other.restingHrBpm == restingHrBpm &&
      other.sleepMinutes == sleepMinutes &&
      other.deepSleepMinutes == deepSleepMinutes &&
      other.spikeCount == spikeCount &&
      other.caloriesKcal == caloriesKcal &&
      other.hrvRmssdMs == hrvRmssdMs &&
      other.hrvSdnnMs == hrvSdnnMs &&
      other.maxHrBpm == maxHrBpm &&
      other.maxHrAtMs == maxHrAtMs &&
      other.minutesOver100 == minutesOver100 &&
      other.minutesOver120 == minutesOver120 &&
      listEquals(other.spikeEvents, spikeEvents) &&
      other.dailyScore == dailyScore &&
      other.scoreSleep == scoreSleep &&
      other.scoreHrv == scoreHrv &&
      other.scoreRestingHr == scoreRestingHr;

  @override
  int get hashCode => Object.hash(
      date,
      restingHrBpm,
      sleepMinutes,
      deepSleepMinutes,
      spikeCount,
      caloriesKcal,
      hrvRmssdMs,
      hrvSdnnMs,
      maxHrBpm,
      maxHrAtMs,
      minutesOver100,
      minutesOver120,
      spikeEvents == null ? null : Object.hashAll(spikeEvents!),
      dailyScore,
      scoreSleep,
      scoreHrv,
      scoreRestingHr);

  @override
  String toString() => 'DailyBiometrics($date, hr=$restingHrBpm, '
      'sleep=$sleepMinutes, deep=$deepSleepMinutes, spikes=$spikeCount, '
      'kcal=$caloriesKcal, hrv=$hrvRmssdMs, sdnn=$hrvSdnnMs, '
      'maxHr=$maxHrBpm@$maxHrAtMs, over100=$minutesOver100, '
      'over120=$minutesOver120, events=${spikeEvents?.length})';
}

/// Watch-initiated refresh (Dec 11, 2026) — the diagnostics keys
/// and the post codes [HealthHistoryStore.recordWatchRefreshOutcome]
/// writes (the run-outcome and capture codes live beside the ask
/// run in wear_companion_sync.dart). The post codes live here
/// because the store itself keys the floor's post entry on them.
const String watchRefreshDiagnosticsKey = 'watchRefresh';
const String watchRefreshPostDiagnosticsKey = 'watchRefreshPost';
const String watchRefreshPostSent = 'sent';
const String watchRefreshPostFailed = 'failed';
const String watchRefreshPostNotRun = 'not-run';

/// Watch freeze diagnosis (Dec 19, 2026): the last daily-biometrics
/// POST's outcome — [TabsBackend.postDailyBiometricsRowsWithOutcome]'s
/// code in the code slot, the server-named field and date of a
/// refusal in the partial-code slot, the rows sent in the samples
/// slot. Codes and counts only, like every other entry.
const String biometricsPostDiagnosticsKey = 'biometricsPost';

/// Device diagnostics (Dec 19, 2026): the last capture run — its outcome
/// (`completed`, `stopped`, `error:<Type>`) in the code slot, the last
/// step it reached in the partial-code slot, its door in the capture
/// slot, its start in captureAtMs and its length in elapsedMs.
const String captureRunDiagnosticsKey = 'captureRun';

/// Device diagnostics (Dec 27, 2026): the last automatic weekly-report
/// check — the run's outcome name in the code slot (a runner skip
/// reason such as `grant-absent`, or a coordinator outcome such as
/// `notDue` / `notEntitled` / `generationFailed` / `generatedNotified`
/// / `generatedHeld`), the engine that ran it in the capture slot
/// (`background` or `foreground`), and its wall-time in elapsedMs.
/// Codes and durations only — never a week, a score or any report
/// content.
const String weeklyAutoDiagnosticsKey = 'weeklyAuto';

/// The completed pass, its intended local day, and the POST for that pass.
typedef HealthCaptureCompletion = ({
  int completedAtMs,
  String date,
  String? postCode,
  String? rowsDigest,
});

/// One metric's last capture outcome, recorded by
/// [HealthHistoryStore.recordCaptureDiagnostics] (HRV capture
/// visibility fix). Contents are operational metadata only — the
/// bridge error CODE (never health values, never exception text;
/// Juno J1 rule), the partial-read code when some chunks failed,
/// and outcome COUNTS — plus when the capture ran.
///
/// A failure entry exists for any metric whose last capture read
/// failed; a metric's entry is cleared by its next successful
/// read. The HRV leg is the exception (Defect 1b): its entry is
/// written on EVERY capture, success included, carrying the raw
/// sample count returned by the bridge and the number of days
/// those samples attributed to — so a recurrence is diagnosable
/// from the record (and the Connected Apps diagnostics line)
/// instead of another code excavation.
class CaptureDiagnostic {
  /// Bridge error code of a FAILED read; null when the read
  /// returned (fully or partially).
  final String? errorCode;

  /// Partial-read code (`HRV_SAMPLES_PARTIAL`) when the read
  /// returned data with some chunks missing; null otherwise.
  final String? partialCode;

  /// Raw items the bridge read returned (HRV: samples). Counts
  /// are operational metadata, not biometric values.
  final int? sampleCount;

  /// Days the returned items attributed to (HRV: days with a
  /// daily value after Dart-side attribution).
  final int? dayCount;

  /// Intraday heart-read fix (Dec 4, 2026) — the chunked
  /// day-reader's window ledger on the `heartRead` entry, as
  /// AGGREGATE integers only (Juno Ruling 3, §3.2 — the entire
  /// permitted extension): how many windows the day's read was
  /// divided into, how many landed, how many are missing, and
  /// the whole load's elapsed ms (a duration, never a reading's
  /// timestamp). No per-window breakdown, no sample data, no
  /// health values, no exception text — counts and codes only,
  /// exactly like every other field of this record.
  final int? windowsTotal;
  final int? windowsLanded;
  final int? windowsMissing;
  final int? elapsedMs;

  /// Watch-initiated refresh (Dec 11, 2026) — the `watchRefresh`
  /// entry's two leg codes beside its run-outcome code
  /// ([errorCode]): the capture leg's code and the biometrics
  /// post's code (the post is a NAMED step of the run — DESIGN
  /// §5 amendment). Codes only, exactly like every other field of
  /// this record; null on every other entry.
  final String? captureCode;
  final String? postCode;
  final int? captureAtMs;

  final int atMs; // epoch ms of the capture

  const CaptureDiagnostic({
    this.errorCode,
    this.partialCode,
    this.sampleCount,
    this.dayCount,
    this.windowsTotal,
    this.windowsLanded,
    this.windowsMissing,
    this.elapsedMs,
    this.captureCode,
    this.postCode,
    this.captureAtMs,
    required this.atMs,
  });

  Map<String, dynamic> toJson() => {
        if (errorCode != null) 'code': errorCode,
        if (partialCode != null) 'partialCode': partialCode,
        if (sampleCount != null) 'samples': sampleCount,
        if (dayCount != null) 'days': dayCount,
        if (windowsTotal != null) 'windowsTotal': windowsTotal,
        if (windowsLanded != null) 'windowsLanded': windowsLanded,
        if (windowsMissing != null) 'windowsMissing': windowsMissing,
        if (elapsedMs != null) 'elapsedMs': elapsedMs,
        if (captureCode != null) 'capture': captureCode,
        if (postCode != null) 'post': postCode,
        if (captureAtMs != null) 'captureAtMs': captureAtMs,
        'atMs': atMs,
      };

  static CaptureDiagnostic? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final at = raw['atMs'];
    if (at is! num) return null;
    String? asCode(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    int? asCount(dynamic v) => v is num ? v.toInt() : null;
    return CaptureDiagnostic(
      errorCode: asCode(raw['code']),
      partialCode: asCode(raw['partialCode']),
      sampleCount: asCount(raw['samples']),
      dayCount: asCount(raw['days']),
      windowsTotal: asCount(raw['windowsTotal']),
      windowsLanded: asCount(raw['windowsLanded']),
      windowsMissing: asCount(raw['windowsMissing']),
      elapsedMs: asCount(raw['elapsedMs']),
      captureCode: asCode(raw['capture']),
      postCode: asCode(raw['post']),
      captureAtMs: asCount(raw['captureAtMs']),
      atMs: at.toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CaptureDiagnostic &&
      other.errorCode == errorCode &&
      other.partialCode == partialCode &&
      other.sampleCount == sampleCount &&
      other.dayCount == dayCount &&
      other.windowsTotal == windowsTotal &&
      other.windowsLanded == windowsLanded &&
      other.windowsMissing == windowsMissing &&
      other.elapsedMs == elapsedMs &&
      other.captureCode == captureCode &&
      other.postCode == postCode &&
      other.captureAtMs == captureAtMs &&
      other.atMs == atMs;

  @override
  int get hashCode => Object.hash(errorCode, partialCode, sampleCount,
      dayCount, windowsTotal, windowsLanded, windowsMissing, elapsedMs,
      captureCode, postCode, captureAtMs, atMs);

  @override
  String toString() => 'CaptureDiagnostic(code=$errorCode, '
      'partial=$partialCode, samples=$sampleCount, days=$dayCount '
      'windows=$windowsLanded/$windowsTotal missing=$windowsMissing '
      'elapsedMs=$elapsedMs'
      '${captureCode == null ? '' : ' capture=$captureCode'}'
      '${postCode == null ? '' : ' post=$postCode'}'
      ' @ $atMs)';
}

/// Per-day Daily Score metadata (server sync, Oct 28, 2026):
/// which write path produced the day's persisted score, when it
/// was computed (epoch ms), and which algorithm version computed
/// it. Kept in a SIDECAR map in the store blob (keyed by date),
/// NOT as fields on [DailyBiometrics]: the row's shape, equality,
/// and serialization are a contract every reader and merge mode
/// already relies on, and unscored days have no metadata at all —
/// a sidecar entry exists exactly for scored days.
///
/// ABSENT entry = a LEGACY record: a score persisted before sync
/// existed (or by a caller that supplied no metadata). A legacy
/// record's computedAt is treated as 0 / unknown by the hydration
/// conflict rule, so a server `manual_refresh` record with ANY
/// computedAt wins over it (see
/// [HealthHistoryStore.applyHydratedScores]).
///
/// [hrvSeries] (sync series marker package) records which HRV
/// series the score's HRV component used — the marker values are
/// the sync contract's (`dailyScoreHrvSeriesRmssd` /
/// `dailyScoreHrvSeriesSdnn` in `daily_score.dart`; this store
/// takes provenance values as opaque contract strings, exactly
/// like [source], and never interprets them beyond the hydration
/// fill branch). Null = the HRV component did not contribute, OR
/// the meta predates the marker (legacy): label consumers fall
/// back to the field derivation for a null marker, which is
/// exact for locally computed scores. The marker describes the
/// STANDING score, so it is written exactly when score + meta
/// are written — never by a biometric fill that leaves the
/// local score standing.
class DailyScoreMeta {
  /// `auto` or `manual_refresh` (the sync contract's values).
  final String source;
  final int computedAt; // epoch ms
  final int algorithmVersion;

  /// `'rmssd'` | `'sdnn'` | null — see the class doc.
  final String? hrvSeries;

  /// WATCH V2 pull-before-score provenance (Dec 9, 2026): epoch ms
  /// of the Health Connect capture (the store's `lastCaptureMs`)
  /// in force when this score was computed — the pull the
  /// computation followed. Stamped ONLY by the local compute
  /// paths (the engine's [HealthHistoryStore.persistScore] and
  /// the refresher's [HealthHistoryStore.replaceScore]) from the
  /// capture stamp in force at compute time; null when no capture
  /// had ever landed before the computation (import/hydration-only
  /// data) and on every pre-V2 record. The wear payload gate
  /// (wear_companion_sync.dart) carries a score only when this
  /// stamp proves pull-then-compute order for the day. Hydrated
  /// (server) records deliberately carry NO local pull stamp:
  /// their computation did not follow THIS phone's pull.
  final int? pulledAtMs;

  /// Provisional flag (Daily Score morning fix, Dec 10, 2026):
  /// true only for a score the engine wrote for TODAY after the
  /// morning cutoff from an incomplete component set — a real
  /// number that can still change when the missing component
  /// lands. The JSON key is written ONLY when true; absent or
  /// unrecognized on read = false, so every legacy row is final.
  /// A provisional score is never queued for sync: it exists
  /// only in this local sidecar until it finalizes.
  final bool provisional;

  const DailyScoreMeta({
    required this.source,
    required this.computedAt,
    required this.algorithmVersion,
    this.hrvSeries,
    this.pulledAtMs,
    this.provisional = false,
  });

  Map<String, dynamic> toJson() => {
        'source': source,
        'computedAt': computedAt,
        'algorithmVersion': algorithmVersion,
        if (hrvSeries != null) 'hrvSeries': hrvSeries,
        if (pulledAtMs != null) 'pulledAtMs': pulledAtMs,
        if (provisional) 'provisional': true,
      };

  static DailyScoreMeta? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final source = raw['source']?.toString();
    final computedAt = raw['computedAt'];
    final version = raw['algorithmVersion'];
    if (source == null || source.isEmpty || computedAt is! num) {
      return null;
    }
    // A stored marker this build does not recognise is treated
    // as absent (legacy), never guessed: the label falls back
    // to the field derivation.
    final series = raw['hrvSeries']?.toString();
    final pulled = raw['pulledAtMs'];
    return DailyScoreMeta(
      source: source,
      computedAt: computedAt.toInt(),
      algorithmVersion: version is num ? version.toInt() : 1,
      hrvSeries: (series == 'rmssd' || series == 'sdnn') ? series : null,
      pulledAtMs: pulled is num ? pulled.toInt() : null,
      provisional: raw['provisional'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DailyScoreMeta &&
      other.source == source &&
      other.computedAt == computedAt &&
      other.algorithmVersion == algorithmVersion &&
      other.hrvSeries == hrvSeries &&
      other.pulledAtMs == pulledAtMs &&
      other.provisional == provisional;

  @override
  int get hashCode => Object.hash(source, computedAt, algorithmVersion,
      hrvSeries, pulledAtMs, provisional);

  @override
  String toString() => 'DailyScoreMeta($source @ $computedAt, '
      'v$algorithmVersion${hrvSeries != null ? ', $hrvSeries' : ''}'
      '${pulledAtMs != null ? ', pull@$pulledAtMs' : ''}'
      '${provisional ? ', provisional' : ''})';
}

/// One server Daily Score record, translated for hydration (see
/// [HealthHistoryStore.applyHydratedScores]). [sleepNeedMinutes]
/// is deliberately absent: Sleep Need is derived locally from
/// stored nights, never stored as a biometric — only the raw
/// inputs that map onto row fields travel ([asleepMinutes] →
/// `sleepMinutes`, [hrvMs] → `hrvRmssdMs` or `hrvSdnnMs` per
/// [hrvSeries], [restingHrBpm]).
class HydratedScore {
  final String date;
  final int dailyScore;
  final int? scoreSleep;
  final int? scoreHrv;
  final int? scoreRestingHr;
  final String source;
  final int computedAt;
  final int algorithmVersion;
  final int? asleepMinutes;
  final double? hrvMs;

  /// The series [hrvMs] is expressed in: `'rmssd'` | `'sdnn'` |
  /// null (the sync contract's marker values; null only when
  /// [hrvMs] is null — the sync layer's parse applies the
  /// effective-series rule before a record reaches this shape).
  /// Decides which row field the HRV fill lands in and, when the
  /// server score is taken, the persisted [DailyScoreMeta]
  /// marker.
  final String? hrvSeries;
  final int? restingHrBpm;

  const HydratedScore({
    required this.date,
    required this.dailyScore,
    this.scoreSleep,
    this.scoreHrv,
    this.scoreRestingHr,
    required this.source,
    required this.computedAt,
    required this.algorithmVersion,
    this.asleepMinutes,
    this.hrvMs,
    this.hrvSeries,
    this.restingHrBpm,
  });
}

/// Outcome of one merge call.
class HealthHistoryMergeResult {
  /// Dates that were not in the store before this merge.
  final int daysAdded;

  /// Individual fields written (new-day fields + changed/filled
  /// fields on existing days).
  final int cellsFilled;

  /// Dates touched by the merge (added + updated).
  final int daysTouched;

  /// False when a fill could not be saved. A no-op fill succeeds.
  final bool saved;

  const HealthHistoryMergeResult({
    required this.daysAdded,
    required this.cellsFilled,
    required this.daysTouched,
    this.saved = true,
  });

  static const empty =
      HealthHistoryMergeResult(daysAdded: 0, cellsFilled: 0, daysTouched: 0);
}

/// A pinned ownership snapshot of [HealthHistoryStore]
/// (VERA-WSNAP / VERA-UNION revision, Dec 9, 2026): an async
/// reader captures one when it starts and presents it when it
/// writes. If the store's ownership has moved on since (logout,
/// account switch, wipe), the write is dropped — a previous
/// session's late completion can never mutate or persist into
/// the current session's store.
typedef HealthHistoryStoreStamp = ({String? email, int generation});

class HealthHistoryStore {
  static const String storageKey = 'health_history_store_v1';
  static const _captureCompletionKey = 'health_capture_completion_v1';

  /// The current version of the rule that computes stored sleep
  /// totals (`sleepMinutes` / `deepSleepMinutes` per night).
  ///
  /// Version 1 is the legacy rule — a single best sleep bout per
  /// night — and is the IMPLICIT version of every blob written
  /// before this key existed (pre-change blobs carry no
  /// `sleepTotalsRuleVersion` key and warm as version 1).
  ///
  /// Version 2 is the Oct 28, 2026 sleep-bouts change: all bouts
  /// for a night are unioned/summed instead of keeping only the
  /// single best bout. A store still on version 1 holds stale
  /// single-bout totals for nights inside Health Connect's
  /// window, so the capture forces one full sleep backfill and
  /// stamps this version once that re-read completes cleanly
  /// (see [HealthHistorySync.captureFromHealthConnect]).
  ///
  /// Honest limit of that upgrade: the forced re-read only
  /// replaces totals for nights it actually returns, so a
  /// version 2 stamp does NOT guarantee every stored total was
  /// recomputed under the new rule. The full list of cases in
  /// which a legacy (version 1) total is kept under the
  /// version 2 stamp:
  /// - Nights older than the 90-day re-read window are never
  ///   re-read, so their stored totals stay as they were.
  /// - Nights inside the 90-day window that Health Connect no
  ///   longer returns — for example because their sessions were
  ///   deleted at the source — are not touched by the merge, so
  ///   their stored totals stay as they were.
  /// - A night whose re-read union total is 0 is treated as
  ///   absent data under the zero rule, so a previously stored
  ///   total for that night is kept; the store never erases a
  ///   stored total on a 0.
  /// - The same applies field by field to deep sleep: a night
  ///   whose re-read deep total is 0 keeps its previously
  ///   stored deep total.
  /// In each case there is no truer value to replace the stored
  /// one with, and clearing it would break the never-shrink
  /// rule — so the legacy value is kept on purpose, and this
  /// comment is the disclosure of that choice.
  /// Version 3 is the Dec 27, 2026 sleep wake-date read fix. The
  /// bridge's sleep range read asked Health Connect for
  /// [windowStart, tomorrow) while a session belongs to its WAKE
  /// date, so the night that wakes on the window's first date —
  /// it starts the evening before — fell outside the read, and a
  /// nap on that date came back as the whole day's sleep (the
  /// founder's Saturday read 1.1 h: a nap, with a full night
  /// dropped). The bridge now reads one day deeper
  /// (SleepHistoryWindow); this version forces the same one full
  /// sleep backfill as version 2 did, so days stored from a
  /// truncated read are recomputed. Its honest limit is the one
  /// above: only nights the re-read returns are replaced.
  static const int currentSleepTotalsRuleVersion = 3;

  static final HealthHistoryStore instance = HealthHistoryStore._internal();
  HealthHistoryStore._internal();

  /// A fresh, non-singleton instance (the TodayPlanStore.testInstance
  /// pattern): tests inject one so seeded history never leaks across
  /// cases through the shared singleton's in-memory map.
  factory HealthHistoryStore.testInstance() => HealthHistoryStore._internal();

  Future<String?> Function(String key) _read =
      (key) => EncryptedFileCache.instance.read(key);
  Future<void> Function(String key, String value) _write =
      (key, value) => EncryptedFileCache.instance.write(key, value);
  Future<void> Function(String key) _delete =
      (key) => EncryptedFileCache.instance.delete(key);

  /// Generation fence over the disk blob (Dec 25, 2026 hotfix v2):
  /// the fence of the blob this isolate last READ from disk,
  /// refreshed on every warm/adoption read and after every
  /// committed save. save() writes through [_writeFenced] with
  /// this fence, so if another engine (a background capture
  /// worker) committed — or a logout wipe deleted — the blob
  /// since our read, our save is refused instead of overwriting
  /// newer data or resurrecting the wipe, and the store adopts
  /// the disk truth. Warm/adoption take the payload and the fence
  /// from ONE cache snapshot ([_snapshotFor]) — a read followed
  /// by a separate fence query could pair a payload with another
  /// generation's fence. Injected test stores have no fence
  /// concept: debugSetStore nulls the seams and save() uses the
  /// plain write exactly as before.
  Future<CacheFence> Function(String key)? _fenceFor =
      (key) => EncryptedFileCache.instance.fenceFor(key);
  Future<CacheFence?> Function(String key, String value, CacheFence fence)?
      _writeFenced = (key, value, fence) =>
          EncryptedFileCache.instance.writeFenced(key, value, fence);
  Future<CacheFence?> Function(String key, CacheFence fence)? _deleteFenced =
      (key, fence) => EncryptedFileCache.instance.deleteFenced(key, fence);

  /// One consistent (value, fence) snapshot of the disk blob:
  /// warm and adoption read the payload and its generation from
  /// the SAME scan, never a read followed by a racing fence
  /// query. A null snapshot means the disk state could not be
  /// determined; warm treats it exactly like a storage READ
  /// failure (H1-04 part B — stays unwarmed, binds nothing,
  /// persist stays gated) and adoption rejects. An indeterminate
  /// fence is never treated as an absent one.
  Future<({String? value, CacheFence fence})?> Function(String key)?
      _snapshotFor =
      (key) => EncryptedFileCache.instance.readSnapshot(key);
  CacheFence _diskFence = const CacheFence.absent();

  Future<void> _refreshDiskFence() async {
    final s = _snapshotFor;
    if (s != null) {
      try {
        final snap = await s(storageKey);
        // With the snapshot seam wired, this refresh runs after
        // THIS store's own delete (the warm/adopt snapshot
        // branches take their fences directly). Adopt the fence
        // ONLY when the snapshot shows the post-delete state (no
        // value, or the empty record OwnerSlot.release can leave):
        // if another engine committed after our delete, that
        // commit's fence is NOT adopted — the stale fence stays,
        // and the next persist is refused until a validated read
        // reconciles.
        if (snap != null && (snap.value ?? '').isEmpty) {
          _diskFence = snap.fence;
        }
      } catch (_) {}
      return;
    }
    final f = _fenceFor;
    if (f == null) return;
    try {
      _diskFence = await f(storageKey);
    } catch (_) {}
  }

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
    Future<CacheFence> Function(String key)? fenceFor,
    Future<CacheFence?> Function(String key, String value, CacheFence fence)?
        writeFenced,
    Future<({String? value, CacheFence fence})?> Function(String key)?
        snapshotFor,
    Future<CacheFence?> Function(String key, CacheFence fence)? deleteFenced,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
    // Fence seams follow the storage seam: a test that wires a
    // real cache in also wires its fence API; a test that injects
    // plain functions gets the historical unfenced behavior.
    _fenceFor = fenceFor;
    _writeFenced = writeFenced;
    _snapshotFor = snapshotFor;
    _deleteFenced = deleteFenced;
    _slot.debugStorageReplaced();
    _receiptSlot.debugStorageReplaced();
    _settling = null;
  }

  OwnerSlotIo _slotIo() => (
        read: _read,
        write: _write,
        delete: _delete,
        snapshotFor: _snapshotFor,
        writeFenced: _writeFenced,
        deleteFenced: _deleteFenced,
      );

  /// The history blob and the capture receipt, kept per account.
  late final OwnerSlot _slot = OwnerSlot(storageKey, _slotIo);
  late final OwnerSlot _receiptSlot =
      OwnerSlot(_captureCompletionKey, _slotIo);

  /// The account change in progress, if any (see [_settle]).
  Future<void>? _settling;

  /// Whether memory holds an earlier build's blob that recorded no
  /// owner. The first known account adopts it.
  bool _unownedIsLegacy = false;

  /// [bindToAccount] changed the account but touched no storage, so the
  /// slot can still hold the previous account's only copy. Set until a
  /// claim for the bound account succeeds.
  bool _claimOwed = false;

  @visibleForTesting
  void debugReset() {
    _slot.debugReset();
    _receiptSlot.debugReset();
    _resetMemory();
  }

  void _resetMemory() {
    _ownerGeneration++;
    _settling = null;
    _unownedIsLegacy = false;
    _claimOwed = false;
    _clearSnapshot();
  }

  // Readings applied to memory but not yet confirmed durable; a
  // failed persist replays them after reloading the disk truth.
  final _pendingReadings = <({DailyBiometrics row, int? obtainedAtMs})>[];

  // Bumped when a failed persist reloads the disk truth into memory
  // (_reloadAfterFailure). A snapshot queued before that recovery was
  // built from the pre-recovery image and must not write afterwards:
  // the fence the recovery adopted belongs to the reconciled state,
  // never to a stale queued payload.
  int _recoveryEpoch = 0;

  void _clearSnapshot() {
    _pendingReadings.clear();
    _days.clear();
    _scoreMeta.clear();
    _valueObtainedAt.clear();
    _ownerEmail = null;
    _lastCaptureMs = null;
    _captureDiagnostics.clear();
    _wearPushSentDate = null;
    _wearPushSentSpikes = null;
    _sleepTotalsRuleVersion = 1;
    _hrvBackfillComplete = false;
    _spikeBackfillComplete = false;
    _spikeWalkTimeoutAtMs = null;
    _spikeWalkTimeoutCount = 0;
    _caloriesWideReadTimedOut = false;
    _warmed = false;
    _warmLoadedUnownedData = false;
    _diskFence = const CacheFence.absent();
  }

  final Map<String, DailyBiometrics> _days = {};

  /// RESUME round 4 (Dec 9, 2026 — VERA-RESUME3 finding 1): the
  /// per-(date, coverage type) VALUE WRITE-TIME — when the data
  /// underlying the value memory currently holds for that pair
  /// was obtained. In memory only: it lives and dies with the
  /// values it describes ([_resetMemory] clears both), so a
  /// value whose persist failed still carries its write-time.
  /// A warm-loaded value carries none (a cold foreground holds
  /// nothing to protect).
  ///
  /// Every write path stamps it:
  /// - [mergeRefresh] / [applyRefreshMergeNow] with the
  ///   caller's `obtainedAtMs` (the capture's read time, the
  ///   Home union's merge-time clock) for every type the
  ///   landed row carries; a merge given NO time clears the
  ///   stamp of every type whose value it changed (provenance
  ///   unknown — see [adoptFromDisk]);
  /// - [mergeFillGaps] and [applyHydratedScores] with the
  ///   store clock at the write for every type they fill;
  /// - [adoptFromDisk] with the disk mark the adopted or filled
  ///   value came from (cleared when the disk carries none).
  /// Score writes ([persistScore], [replaceScore], hydration's
  /// score half) change no biometric value and leave every
  /// stamp as it stands.
  final Map<String, Map<String, int>> _valueObtainedAt = {};

  /// The store clock for the fill paths' write-times.
  int Function() _nowMs = () => DateTime.now().millisecondsSinceEpoch;

  @visibleForTesting
  void debugSetClock(int Function() nowMs) => _nowMs = nowMs;

  /// The recorded write-time of the value held for ([date],
  /// [type]), or null when none is recorded (see
  /// [_valueObtainedAt]).
  @visibleForTesting
  int? valueObtainedAtFor(String date, String type) =>
      _valueObtainedAt[date]?[type];

  /// Coverage types whose fields [row] carries a value for.
  static Iterable<String> _typesCarried(DailyBiometrics row) =>
      kResumeFieldTypes.keys
          .where((t) => !_typeAgrees(t, row, null));

  /// Coverage types whose field values differ between [a] and [b].
  static Iterable<String> _typesChanged(
          DailyBiometrics? a, DailyBiometrics b) =>
      kResumeFieldTypes.keys.where((t) => !_typeAgrees(t, a, b));

  /// Stamps ([date], [type]) as obtained at [atMs]. A stamp
  /// never moves backwards.
  void _stampObtained(String date, String type, int atMs) {
    final byType = _valueObtainedAt.putIfAbsent(date, () => {});
    final prior = byType[type];
    if (prior == null || atMs > prior) byType[type] = atMs;
  }

  /// Sets ([date], [type])'s write-time to exactly [atMs]
  /// (null clears it) — the adoption's provenance transfer.
  void _setObtained(String date, String type, int? atMs) {
    if (atMs == null) {
      _valueObtainedAt[date]?.remove(type);
      return;
    }
    _valueObtainedAt.putIfAbsent(date, () => {})[type] = atMs;
  }

  /// Sidecar per-day Daily Score metadata (see [DailyScoreMeta]).
  /// Written only by the score write paths and by hydration;
  /// cleared with everything else by [_resetMemory] / [clear], so
  /// a sign-out / deletion / owner-mismatch wipe leaves no score
  /// metadata behind for hydration to resurrect from.
  final Map<String, DailyScoreMeta> _scoreMeta = {};

  /// The score metadata for [date], or null when the day is
  /// unscored or its score is a legacy record (see
  /// [DailyScoreMeta]).
  DailyScoreMeta? scoreMetaFor(String date) => _scoreMeta[date];

  /// All score metadata, keyed by date (unmodifiable).
  Map<String, DailyScoreMeta> get scoreMeta => Map.unmodifiable(_scoreMeta);
  bool _warmed = false;

  /// VERA-FENCE round 2 (Dec 9, 2026): every durable write
  /// and delete runs through this one chain, in submission
  /// order. Before the chain, a persist whose write was
  /// still in flight could land AFTER a clear's delete and
  /// resurrect the wiped blob on the next warm; chained, a
  /// pre-clear write always lands before the delete.
  Future<void> _diskChain = Future<void>.value();

  /// Ops submitted to [_diskChain] that have not finished yet.
  int _diskOpsPending = 0;

  Future<void> _chainDisk(Future<void> Function() op) {
    Future<void> body() async {
      try {
        await op();
      } catch (_) {
      } finally {
        _diskOpsPending--;
      }
    }

    // CI regressions fix (Dec 10, 2026): an IDLE chain starts the
    // op from a fresh microtask in the CALLER's zone instead of
    // hanging it off the retained, already-completed tail future.
    // A completed future delivers its listeners through the zone
    // it was created in, so a tail left behind by an earlier zone
    // (a previous widget test's fake clock, or setUp's real zone
    // seen from inside one) parked every later write and delete
    // forever. Ordering is unchanged: an op submitted while any
    // op is pending still waits behind it, in submission order;
    // an idle start runs one microtask later, as before.
    final run = _diskOpsPending == 0
        ? Future<void>.microtask(body)
        : _diskChain.then((_) => body());
    _diskOpsPending++;
    _diskChain = run;
    return run;
  }

  /// Whether the most recent completed disk warm adopted a
  /// populated blob whose owner could not be verified (the blob
  /// recorded no owner and no session account was known at warm
  /// time). Set at the end of the load path in [warmFromDisk];
  /// read through [warmLoadedUnownedData].
  bool _warmLoadedUnownedData = false;

  /// Whether a warm from disk has completed in this isolate. A
  /// transient storage read failure leaves this false (the warm
  /// retries on the next [_ensureWarmed]) — see [warmFromDisk].
  bool get isWarmed => _warmed;

  /// True when the disk warm adopted populated data with no
  /// verified owner and the store is still unbound with data.
  /// Any [persist] from this state re-stamps `ownerEmail: null`
  /// over that blob, and the next account-bound warm would drop
  /// it as unowned-with-data (fail-closed) — so a caller that
  /// cannot verify the owner (the background runner with an
  /// unreadable session) must treat this state as read-only.
  /// Binding an owner, or the data going away, clears it.
  bool get warmLoadedUnownedData =>
      _warmLoadedUnownedData && _ownerEmail == null && _days.isNotEmpty;

  int? _lastCaptureMs;

  /// Epoch ms of the last successful Health Connect capture
  /// (persisted in the blob; drives the capture throttle).
  int? get lastCaptureMs => _lastCaptureMs;

  /// In-memory day-row count — NO warm, NO disk read
  /// (sync-settings package, Nov 23, 2026). Meaningful once
  /// the store is warmed (startup and every capture warm it);
  /// read-only paths that must never block on I/O — the
  /// Settings connection-state probe path — use this instead
  /// of [dayCount], whose `_ensureWarmed()` disk read can
  /// stall a load outright where storage channels are faked
  /// or slow.
  int get warmedDayCount => _days.length;

  int _sleepTotalsRuleVersion = 1;

  /// The sleep-totals rule version the stored sleep values were
  /// computed under (see [currentSleepTotalsRuleVersion]).
  /// Version 1 is implicit for every blob written before the
  /// version key existed.
  int get sleepTotalsRuleVersion => _sleepTotalsRuleVersion;

  bool _hrvBackfillComplete = false;

  /// Whether the HRV 90-day backfill has completed (B-02): true
  /// only once a capture's HRV range read over the full window
  /// has completed CLEANLY (no error, no partial chunks). The
  /// capture keys its HRV window off this flag (90 days until
  /// complete, 31 after) instead of the day count: the old
  /// dayCount-derived `isFirst` collapsed the window to 31 as
  /// soon as ANY sibling metric merged data, so HRV in chunks
  /// that failed during the first capture (days 31–90) was never
  /// re-read. Persisted in the blob; a blob written before this
  /// key existed carries no flag and warms as NOT complete, so
  /// an existing install re-reads the 90-day window until its
  /// first clean HRV read lands.
  bool get hrvBackfillComplete => _hrvBackfillComplete;

  bool _spikeBackfillComplete = false;

  /// Whether the HR spike 180-day backfill has completed
  /// (VC 100132, Problem 4; amended perf-lag fix Nov 23, 2026):
  /// true once a capture's spike read over the full 180-day
  /// window has completed with NO error — clean OR partial
  /// (a partial walk's failed chunks keep their stored values;
  /// see HealthHistorySync.spikeBackfillShouldComplete). The
  /// capture keys its spike window
  /// off this flag (180 days until complete, 31 after) instead
  /// of the day count, for exactly the B-02 reason documented on
  /// [hrvBackfillComplete]: the old dayCount-derived `isFirst`
  /// collapsed the spike window to 31 days as soon as ANY
  /// sibling metric merged data (or the first spike read failed
  /// / timed out — the round-2 report bounds made a >30 s spike
  /// read a routine outcome on founder-scale data), so spike
  /// days older than the routine window were never re-read and
  /// never persisted, and the report's spike series shrank to
  /// whatever the fresh scan alone covered. Persisted in the
  /// blob; a blob written before this key existed carries no
  /// flag and warms as NOT complete, so an existing install
  /// re-reads the 180-day window until its first error-free
  /// (clean or partial) spike read lands.
  bool get spikeBackfillComplete => _spikeBackfillComplete;

  bool _caloriesWideReadTimedOut = false;

  /// Whether the calorie WHOLE-WINDOW read has run out of its
  /// bound (calorie salvage budget fix, Jan 1, 2027).
  ///
  /// The salvage walk (Dec 28, 2026) only runs AFTER the
  /// whole-window read comes back timed out, so on a device whose
  /// dataset is permanently too big for that read, every pass paid
  /// the full request bound to learn what the previous pass
  /// already knew — and the calorie leg's one-minute budget then
  /// had room for a single chunk. On the founder's device the leg
  /// reported 119/119 days failed on every pass for days and never
  /// salvaged a chunk at all.
  ///
  /// With this flag set, the capture skips the doomed whole-window
  /// read and spends the whole leg budget on chunks. It is CLEARED
  /// the moment the window lands cleanly again (a shrunken window,
  /// a thinned dataset, a faster device), so a device that recovers
  /// goes straight back to the single-call healthy path. Persisted
  /// in the blob; absent / invalid on a pre-flag blob → not timed
  /// out, which is the healthy default.
  bool get caloriesWideReadTimedOut => _caloriesWideReadTimedOut;

  // ── Spike counts-walk timeout backoff (Heart store-first fix,
  // Nov 24, 2026) ────────────────────────────────────────────────
  //
  // The diagnosis: a 180-day counts walk whose read TIMES OUT left
  // [spikeBackfillComplete] unset, so EVERY capture re-walked the
  // full 180 days and kept flooding the shared bridge. The fix is
  // a time-gated retry, NOT a permanent completion: after a
  // timed-out full-window walk the store stamps the attempt, and
  // captures inside the backoff window walk only the routine
  // 31 days; once the window expires the full 180-day walk runs
  // again, so eventual completeness is preserved. The backoff
  // doubles per consecutive timeout (1 h, 2 h, 4 h, … capped at
  // 24 h) and clears on the first full-window walk that returns
  // without a timeout.
  int? _spikeWalkTimeoutAtMs;
  int _spikeWalkTimeoutCount = 0;

  /// Epoch ms of the most recent timed-out full-window spike
  /// counts walk, or null when none is outstanding.
  int? get spikeWalkTimeoutAtMs => _spikeWalkTimeoutAtMs;

  /// Consecutive timed-out full-window walks (drives the backoff).
  int get spikeWalkTimeoutCount => _spikeWalkTimeoutCount;

  /// The backoff duration for the current consecutive-timeout
  /// count: 1 h doubling per timeout, capped at 24 h.
  Duration get spikeWalkBackoff {
    if (_spikeWalkTimeoutCount <= 0) return Duration.zero;
    var hours = 1 << (_spikeWalkTimeoutCount - 1);
    if (hours > 24) hours = 24;
    return Duration(hours: hours);
  }

  /// Epoch ms at which the next full-window spike walk may run,
  /// or null when no backoff is outstanding.
  int? get spikeBackfillRetryAfterMs {
    final at = _spikeWalkTimeoutAtMs;
    if (at == null || _spikeWalkTimeoutCount <= 0) return null;
    return at + spikeWalkBackoff.inMilliseconds;
  }

  /// True while [nowMs] is inside the backoff window of a
  /// timed-out full-window walk: the capture should walk only the
  /// routine window this time (see [HealthHistorySync]).
  bool isSpikeBackfillDeferred(int nowMs) {
    final retry = spikeBackfillRetryAfterMs;
    return retry != null && nowMs < retry;
  }

  /// Stamps a timed-out full-window spike counts walk and
  /// persists it (the backoff must survive a restart — a wedged
  /// device restarts the app and would otherwise re-walk at once).
  Future<void> recordSpikeWalkTimeout(int nowMs) async {
    await _ensureWarmed();
    _spikeWalkTimeoutAtMs = nowMs;
    _spikeWalkTimeoutCount++;
    await persist();
  }

  /// Clears the timeout backoff after a full-window walk returns
  /// without timing out. Persists only when something was set.
  Future<void> clearSpikeWalkTimeout() async {
    await _ensureWarmed();
    if (_spikeWalkTimeoutAtMs == null && _spikeWalkTimeoutCount == 0) {
      return;
    }
    _spikeWalkTimeoutAtMs = null;
    _spikeWalkTimeoutCount = 0;
    await persist();
  }

  final Map<String, CaptureDiagnostic> _captureDiagnostics = {};

  /// Per-metric capture outcomes from the most recent captures,
  /// keyed by metric name (`restingHr`, `calories`, `sleep`,
  /// `spikes`, `hrv` — the capture's own names). Persisted in the
  /// blob so a failed read leaves a trace that survives a restart:
  /// before this record existed, a capture whose HRV read failed
  /// looked exactly like a capture that found no HRV. Non-HRV
  /// entries exist only for failures (cleared by the next
  /// successful read); the HRV entry is written every capture and
  /// carries its outcome counts (see [CaptureDiagnostic]).
  Map<String, CaptureDiagnostic> get lastCaptureDiagnostics =>
      Map.unmodifiable(_captureDiagnostics);

  /// HOTFIX wear-push-spikes-regression (Dec 11, 2026): the
  /// no-regression floor — the (date, spike count) of the last
  /// wear payload that was SENT carrying a count, persisted in
  /// the blob (`wearPushLastSent`) alongside the outcome record
  /// so every isolate honors it. The watch's stored payload is
  /// replaced WHOLE by each send, so a later push whose sources
  /// all yield null for a floored date would erase a count the
  /// watch already holds; the push checks this floor and skips
  /// instead (see wear_companion_sync.dart pushToday). Written
  /// only by [recordWearPushOutcome] when a counted send lands;
  /// cleared with the rest of memory on an account rebind.
  String? _wearPushSentDate;
  int? _wearPushSentSpikes;

  /// The last sent (date, spikes) pair, or null when no counted
  /// payload has been sent (or the record was cleared).
  ({String date, int spikes})? get wearPushSentFloor {
    final date = _wearPushSentDate;
    final spikes = _wearPushSentSpikes;
    if (date == null || spikes == null) return null;
    return (date: date, spikes: spikes);
  }

  // ── Account binding (sibling-cache contract) ───────────────────

  String? _ownerEmail;
  String? get ownerEmail => _ownerEmail;

  /// Ownership generation for the session fence: bumped on
  /// every ownership transition (memory reset / wipe, and a
  /// bind that changes the account). See
  /// [HealthHistoryStoreStamp].
  int _ownerGeneration = 0;

  /// The store's current ownership stamp.
  HealthHistoryStoreStamp get ownerStamp =>
      (email: _ownerEmail, generation: _ownerGeneration);

  /// Whether [stamp] still names the store's current ownership.
  bool stampIsCurrent(HealthHistoryStoreStamp stamp) =>
      stamp.email == _ownerEmail &&
      stamp.generation == _ownerGeneration;

  /// VERA-COLDOPEN2 / VERA-VITALS2 revision (Dec 9, 2026):
  /// the REQUIRED owner. Set synchronously by
  /// [bindToAccount] and by [clearIfOwnerMismatch] before
  /// any await, and consulted by EVERY warm at decision
  /// time (after its read) — so once an account is known,
  /// no warm, bound or unbound, in flight or retried after
  /// a failed read, can adopt a different account's blob
  /// or rebind the store away from the required owner.
  /// Cleared only by [clear] (logout ends the session's
  /// requirement; the next bind sets the new one).
  String? _requiredOwner;

  /// Shared warm barrier: concurrent warm calls join the
  /// one in-flight read instead of racing separate reads
  /// (a claim's warm and a Home read could otherwise
  /// interleave adoption and enforcement).
  Future<void>? _warmInFlight;

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// Binds the store to [email]. Rows that name no account are kept and
  /// become [email]'s. Rows held for another account are never relabeled:
  /// they leave memory at once, and the next read or save parks that
  /// account's blob and brings [email]'s own history back.
  void bindToAccount(String? email) {
    final normalized = _normalizeEmail(email);
    if (normalized == null) return;
    // After a failed warm only the requirement names the rows' account.
    final holder = _ownerEmail ?? _requiredOwner;
    if (holder != null && holder != normalized) {
      final wasWarmed = _warmed;
      _dropForSwitch();
      // An unwarmed store stays unwarmed: its next warm reads the slot
      // and decides against the account bound here.
      _warmed = wasWarmed;
      _claimOwed = wasWarmed;
    } else if (normalized != _ownerEmail) {
      _ownerGeneration++;
    }
    _ownerEmail = normalized;
    _requiredOwner = normalized;
  }

  /// Empties memory for an account change. The fence is kept, unlike at
  /// sign-out: the previous account's queued saves name their own owner
  /// and must still land before its blob is parked.
  void _dropForSwitch() {
    final fence = _diskFence;
    _resetMemory();
    _diskFence = fence;
  }

  /// Ownership enforcement — same contract as HomeDataCache /
  /// HeartDataCache: data owned by a different account leaves
  /// memory as soon as a differing current account is known, its
  /// blob is parked on disk for its owner, and the current
  /// account's own history is loaded. A matching owner keeps
  /// everything; an earlier build's unowned history is adopted;
  /// unowned data written by this build is dropped (it may be a
  /// departed account's late write); no known account → no change.
  /// Returns true when memory was dropped. Never throws.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    // The requirement lands synchronously, before the
    // warm below (and any concurrent warm) can adopt.
    // VERA-OWNERATOMIC A2 (Dec 10, 2026): it also outlives the
    // drop below, so no warm deciding during or after it (a
    // failed delete leaves the foreign blob in the slot) can
    // adopt that blob unrequired.
    _requiredOwner = expected;
    if (!_warmed) await warmFromDisk();
    if (_ownerEmail == expected) {
      final pending = _pendingSettle();
      if (pending != null) await pending;
      return false;
    }
    final adoptsLegacy = _unownedIsLegacy && _days.isNotEmpty;
    if (_ownerEmail == null && (_days.isEmpty || adoptsLegacy)) {
      _ownerEmail = expected;
      _unownedIsLegacy = false;
      final settle = adoptsLegacy
          ? _settle(expected, load: false)
          : _pendingSettle();
      if (settle != null) await settle;
      return false;
    }
    _dropForSwitch();
    _ownerEmail = expected;
    _warmed = true;
    await _settle(expected);
    return true;
  }

  /// Makes [owner] the active account on disk and, with [load],
  /// brings its parked history into memory. Runs on the store's one
  /// disk chain, so the previous account's submitted writes land
  /// before its blob is parked. When the previous blob cannot be
  /// parked, nothing is replaced and [_pendingSettle] retries.
  /// [known] is the slot's content when the caller just read it.
  Future<void> _settle(String owner, {SlotRecord? known, bool load = true}) {
    late final Future<void> run;
    run = _settleNow(owner, known, load).whenComplete(() {
      if (identical(_settling, run)) _settling = null;
    });
    return _settling = run;
  }

  Future<void> _settleNow(String owner, SlotRecord? known, bool load) async {
    final generation = _ownerGeneration;
    // A write still queued makes the caller's read out of date.
    final current = _diskOpsPending == 0 ? known : null;
    SlotRecord? claimed;
    await _chainDisk(() async {
      claimed = await _slot.claim(owner, known: current);
      await _receiptSlot.claim(owner);
    });
    final record = claimed;
    bool superseded() =>
        generation != _ownerGeneration || _ownerEmail != owner;
    if (record == null || superseded()) return;
    _claimOwed = false;
    final fence = record.fence;
    if (fence != null) {
      // The fence we passed in, handed back, is no news: a refresh may
      // have replaced it meanwhile.
      if (!identical(fence, current?.fence)) _diskFence = fence;
    } else {
      await _refreshDiskFence();
      if (superseded()) return;
    }
    if (!load) return;
    final blob = OwnerSlot.decode(record.value);
    if (blob != null) _restoreBlob(blob);
  }

  /// The account change to wait for before reading or saving, or null
  /// when memory already holds the bound account's history. Callers
  /// await only a non-null result, so a settled store gains no hop.
  Future<void>? _pendingSettle() {
    final running = _settling;
    if (running != null) return running;
    final owner = _ownerEmail;
    if (!_warmed || owner == null) return null;
    if (_slot.unsettled || _claimOwed) return _settle(owner);
    if (!_slot.disposable) return null;
    // Our own fence, not a fresh one: if another engine committed since
    // this store last read the slot, its commit is not ours to replace.
    return _settle(owner,
        known: _snapshotFor == null
            ? null
            : (value: null, fence: _diskFence));
  }

  /// Loads the account's stored blob beneath whatever this session
  /// already wrote for it while the blob was being brought back.
  void _restoreBlob(Map<String, dynamic> blob) {
    final heldDays = Map.of(_days);
    final heldMeta = Map.of(_scoreMeta);
    final heldDiagnostics = Map.of(_captureDiagnostics);
    final heldCaptureMs = _lastCaptureMs;
    final heldTimes = {
      for (final e in _valueObtainedAt.entries) e.key: Map.of(e.value),
    };
    _loadBlob(blob);
    if (heldDays.isNotEmpty) {
      _applyRefreshMerge(heldDays.values);
      for (final held in heldDays.values) {
        final row = _days[held.date];
        if (held.dailyScore == null || row?.dailyScore != null) continue;
        _days[held.date] = (row ?? held).withScores(
          dailyScore: held.dailyScore,
          scoreSleep: held.scoreSleep,
          scoreHrv: held.scoreHrv,
          scoreRestingHr: held.scoreRestingHr,
        );
        final meta = heldMeta[held.date];
        if (meta != null) _scoreMeta[held.date] = meta;
      }
      // The merge carried no read times; the held values keep theirs.
      _valueObtainedAt
        ..clear()
        ..addAll(heldTimes);
    }
    _captureDiagnostics.addAll(heldDiagnostics);
    if (heldCaptureMs != null && heldCaptureMs > (_lastCaptureMs ?? 0)) {
      _lastCaptureMs = heldCaptureMs;
    }
  }

  /// Wipes memory and the active account's history on disk (logout /
  /// account-deletion hook). Other accounts' parked history stays.
  /// Never throws.
  Future<void> clear() async {
    final departing = _ownerEmail ?? _requiredOwner;
    // Without a completed warm, or with a claim still owed, nothing
    // proves whose blob the slot holds.
    final verify = !_warmed || _claimOwed;
    _resetMemory();
    _requiredOwner = null;
    _warmed = true; // memory is authoritative-empty until next write
    // Set before the queued delete, so an account bound meanwhile
    // still brings its own parked history back.
    _slot.disposable = true;
    await Future.wait([
      _chainDisk(() => _receiptSlot.release(departing)),
      _chainDisk(() => _slot.release(departing, verify: verify)),
    ]);
    // The wipe moved the disk fence (a delete bumps the cache's
    // generation floor): re-snapshot it, so this isolate's next
    // save — which legitimately follows its own wipe — carries
    // the post-delete fence instead of a stale absent one and is
    // not refused as a stranger's stale write.
    await _refreshDiskFence();
  }

  // ── Warm / persist ─────────────────────────────────────────────

  /// Cold-start warm from the disk blob. Never throws — a missing or
  /// corrupt blob starts empty. When [currentEmail] is known, a blob
  /// owned by a different account is parked for that account and never
  /// loaded; one an earlier build wrote without an owner is adopted.
  /// When there is no usable blob to adopt (missing, corrupt, or
  /// empty), the store instead binds to [currentEmail] — the
  /// session-resume path's only binding opportunity (R70 fix D).
  ///
  /// A storage READ failure is neither missing nor corrupt (H1-04
  /// part B): the warm does not complete — the store stays
  /// unwarmed, binds nothing, and [persist] stays gated off — so a
  /// transient failure can never be mistaken for an empty blob and
  /// overwritten. The next [_ensureWarmed] retries the read.
  ///
  /// VERA-OWNERATOMIC A1 (Dec 10, 2026): a BOUND call
  /// ([currentEmail] non-null) sets the required owner
  /// synchronously, before it starts or joins a warm, so an
  /// in-flight warm it joins decides against that account at
  /// its decision time (one shared read, nothing foreign
  /// adopted). A bound joiner then re-decides once the joined
  /// warm completes, covering a warm that had already decided
  /// before the join; the barrier never drops a bound
  /// caller's owner.
  Future<void> warmFromDisk({String? currentEmail}) {
    final bound = _normalizeEmail(currentEmail);
    if (bound != null) _requiredOwner = bound;
    final inFlight = _warmInFlight;
    if (inFlight != null) {
      if (bound == null) return inFlight;
      return _joinBound(inFlight, bound);
    }
    late final Future<void> future;
    future = _warmFromDiskImpl(currentEmail: currentEmail)
        .whenComplete(() {
      if (identical(_warmInFlight, future)) _warmInFlight = null;
    });
    _warmInFlight = future;
    return future;
  }

  Future<void> _joinBound(Future<void> inFlight, String bound) async {
    await inFlight;
    // A failed shared read leaves the store unwarmed with the
    // requirement set; the next warm decides against it, so
    // only a completed warm needs re-deciding (no extra read).
    if (_warmed) await clearIfOwnerMismatch(bound);
  }

  Future<void> _warmFromDiskImpl({String? currentEmail}) async {
    if (_warmed) {
      if (currentEmail != null) await clearIfOwnerMismatch(currentEmail);
      return;
    }
    String? raw;
    final snapshotFor = _snapshotFor;
    if (snapshotFor != null) {
      // Payload + fence from ONE snapshot. A null snapshot (the
      // disk state could not be determined) is a READ failure
      // for warm purposes — H1-04 part B below.
      ({String? value, CacheFence fence})? snap;
      try {
        snap = await snapshotFor(storageKey);
      } catch (_) {
        snap = null;
      }
      if (snap == null) return;
      raw = snap.value;
      _diskFence = snap.fence;
    } else {
      try {
        raw = await _read(storageKey);
      } catch (_) {
        // H1-04 part B — transient storage/transport failure. The
        // on-disk blob may be perfectly valid; treating this like a
        // corrupt blob (warmed, empty) would let the next capture's
        // persist overwrite it with only the new window, erasing
        // older history. Leave everything untouched and unwarmed.
        return;
      }
      await _refreshDiskFence();
    }
    // The effective expected owner is resolved NOW, at
    // decision time: a requirement set while this warm was
    // in flight (a restore claim, a bind) governs adoption.
    final expected = _normalizeEmail(currentEmail) ?? _requiredOwner;
    final SlotRecord known =
        (value: raw, fence: snapshotFor == null ? null : _diskFence);
    if (raw == null || raw.isEmpty) {
      // R70 fix D — no blob exists to adopt, so there is no
      // foreign-owned data to guard against: bind to the known
      // session account (matching the empty-blob branch below).
      // Without this, the session-resume path (which never calls
      // the login/register callbacks) persists its first session's
      // captures with ownerEmail: null, and the next cold start
      // drops that unowned-but-populated blob in full.
      if (expected != null) _ownerEmail = expected;
      _sleepTotalsRuleVersion = 1;
      _hrvBackfillComplete = false;
      _spikeBackfillComplete = false;
      _spikeWalkTimeoutAtMs = null;
      _spikeWalkTimeoutCount = 0;
      _caloriesWideReadTimedOut = false;
      _warmed = true;
      // The account may have history parked under its own key.
      _slot.disposable = true;
      if (expected != null) await _settle(expected, known: known);
      return;
    }
    Map<String, dynamic>? map;
    try {
      map = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      // R70 fix D — corrupt blob (undecodable, or not a JSON
      // object): same as missing. The blob is provably unusable,
      // so bind to the known session account instead of leaving
      // the store unowned for its writes.
      if (expected != null) _ownerEmail = expected;
      _sleepTotalsRuleVersion = 1;
      _hrvBackfillComplete = false;
      _spikeBackfillComplete = false;
      _spikeWalkTimeoutAtMs = null;
      _spikeWalkTimeoutCount = 0;
      _caloriesWideReadTimedOut = false;
      _warmed = true;
      _slot.disposable = true;
      if (expected != null) await _settle(expected, known: known);
      return;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    final daysRaw = map['days'];
    final hasData = daysRaw is Map && daysRaw.isNotEmpty;
    final unverified = map[unverifiedOwnerField] == true;
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || (hasData && unverified))) {
      _resetMemory();
      _warmed = true;
      _ownerEmail = expected;
      await _settle(expected, known: known);
      return;
    }
    _loadBlob(map);
    // R70 fix D — reaching here with a known session account means
    // nothing foreign was loaded (that blob was parked or dropped
    // above, before this point), so the store must end bound to that
    // account. This also covers a malformed blob (nothing loaded) and
    // a blob whose ownerEmail is an empty/blank string.
    if (expected != null) _ownerEmail = expected;
    // H1-04 part A — record whether this warm adopted populated
    // data with no verified owner (no session account known at
    // warm time and the blob itself recorded none), so an
    // owner-unverified caller can refuse to write over it (see
    // [warmLoadedUnownedData]).
    _warmLoadedUnownedData = _days.isNotEmpty && _ownerEmail == null;
    _warmed = true;
    if (blobOwner != null) return;
    if (!hasData) {
      if (!unverified) return;
      _slot.disposable = true;
      if (expected != null) await _settle(expected, known: known);
    } else if (expected == null) {
      _unownedIsLegacy = !unverified;
    } else {
      // Record the adoption on disk now, so no later account can
      // adopt the same history.
      await _settle(expected, known: known, load: false);
    }
  }

  /// Reads a stored blob's fields into memory.
  void _loadBlob(Map<String, dynamic> map) {
    try {
      final daysRaw = map['days'];
      if (daysRaw is Map) {
        for (final entry in daysRaw.entries) {
          final row = DailyBiometrics.fromJson(entry.value);
          if (row != null && row.hasAnyValue) _days[row.date] = row;
        }
      }
      final lc = map['lastCaptureMs'];
      if (lc is num) _lastCaptureMs = lc.toInt();
      // Sleep-totals rule version: a num is taken as-is
      // (int-truncated); absent / invalid / < 1 → version 1, the
      // implicit version of every pre-change blob.
      final srv = map['sleepTotalsRuleVersion'];
      _sleepTotalsRuleVersion =
          (srv is num && srv.toInt() >= 1) ? srv.toInt() : 1;
      // HRV backfill flag (B-02): only a literal `true` counts;
      // absent / invalid → NOT complete, the implicit state of
      // every pre-B-02 blob (see [hrvBackfillComplete]).
      _hrvBackfillComplete = map['hrvBackfillComplete'] == true;
      // Spike backfill flag (VC 100132): only a literal `true`
      // counts; absent / invalid → NOT complete, the implicit
      // state of every pre-flag blob (see [spikeBackfillComplete]).
      _spikeBackfillComplete = map['spikeBackfillComplete'] == true;
      // Calorie wide-read timeout (Jan 1, 2027): only a literal
      // `true` counts; absent / invalid → healthy, the implicit
      // state of every pre-flag blob.
      _caloriesWideReadTimedOut = map['caloriesWideReadTimedOut'] == true;
      // Spike-walk timeout backoff (Heart store-first fix):
      // absent / invalid on every pre-fix blob → no backoff.
      final swt = map['spikeWalkTimeoutAtMs'];
      _spikeWalkTimeoutAtMs = swt is num ? swt.toInt() : null;
      final swc = map['spikeWalkTimeoutCount'];
      _spikeWalkTimeoutCount =
          (swc is num && swc.toInt() > 0) ? swc.toInt() : 0;
      if (_spikeWalkTimeoutAtMs == null) _spikeWalkTimeoutCount = 0;
      final diag = map['lastCaptureDiagnostics'];
      if (diag is Map) {
        for (final entry in diag.entries) {
          final d = CaptureDiagnostic.fromJson(entry.value);
          if (d != null) _captureDiagnostics[entry.key.toString()] = d;
        }
      }
      // No-regression floor (HOTFIX wear-push-spikes-regression):
      // absent on every pre-fix blob → no floor, the implicit
      // state until the first counted send lands.
      final sentFloor = map['wearPushLastSent'];
      if (sentFloor is Map) {
        final fd = sentFloor['date'];
        final fs = sentFloor['spikes'];
        if (fd is String && fs is num) {
          _wearPushSentDate = fd;
          _wearPushSentSpikes = fs.toInt();
        }
      }
      // Score metadata sidecar: absent on every pre-sync blob
      // (those scores are legacy records — see [DailyScoreMeta]).
      // Entries for dates the blob does not hold are dropped: a
      // meta entry must never outlive its day in memory.
      final meta = map['scoreMeta'];
      if (meta is Map) {
        for (final entry in meta.entries) {
          final m = DailyScoreMeta.fromJson(entry.value);
          final date = entry.key.toString();
          if (m != null && _days.containsKey(date)) {
            _scoreMeta[date] = m;
          }
        }
      }
      final rawOwner = map['ownerEmail'];
      if (rawOwner is String) _ownerEmail = _normalizeEmail(rawOwner);
    } catch (_) {
      // Malformed blob: start empty.
      _days.clear();
    }
  }

  /// PACKAGE RESUME (Dec 9, 2026) — adopts the disk blob when
  /// another isolate moved it under the SAME owner while this
  /// isolate was backgrounded (the background capture writes
  /// the same blob from its own isolate; this isolate's warm
  /// memory otherwise never sees those days, and its stale
  /// [lastCaptureMs] makes the resume capture run again).
  ///
  /// Owner discipline is absolute — a foreign or unowned blob
  /// is never adopted here (the login/logout paths own those
  /// transitions), and a missing or corrupt blob leaves memory
  /// exactly as it stands. A same-owner adoption is NOT an
  /// ownership transition: the session fence's generation does
  /// not move, so in-flight readers' pins stay valid. Returns
  /// true when memory changed. Never throws.
  ///
  /// This entry point carries no coverage marks, so no disk
  /// field can prove itself newer: held fields always win
  /// (see [adoptFromDisk]). The resume path goes through
  /// [adoptBackgroundCaptureFromDisk], which supplies the marks.
  Future<bool> refreshFromDiskIfChanged() async =>
      (await adoptFromDisk()).changed;

  /// The adoption behind [refreshFromDiskIfChanged], with the
  /// per-field coverage-mark comparison (RESUME round 3,
  /// Dec 9, 2026 — VERA-RESUME2 finding 1).
  ///
  /// [diskMarkFor] answers the coverage mark the DISK coverage
  /// blob carries for a (day, type); [localMarkFor] answers
  /// this isolate's in-memory mark. A field's mark is the mark
  /// of the coverage type whose leg writes it
  /// ([kResumeFieldTypes]). Per field of a disk row:
  ///
  /// - the foreground lacks the field → the disk value FILLS it;
  /// - the disk field's mark is STRICTLY newer than the HELD
  ///   VALUE — the newer of its recorded write-time and its
  ///   foreground mark (RESUME round 4) → the disk value
  ///   REPLACES the held one (the background's later read
  ///   wins — VERA-RESUME2 V1);
  /// - otherwise (held value as new or newer, the disk mark
  ///   missing, or a held value of unknown age: no write-time
  ///   and no mark) → the held value is KEPT (the round-1
  ///   anti-rollback protection against OLDER disk snapshots,
  ///   VERA-RESUME3 finding 1).
  ///
  /// An adopted or filled value's write-time becomes the disk
  /// mark it came from.
  ///
  /// A disk field that is absent never deletes a held value.
  ///
  /// The returned [HistoryDiskAdoption.certifies] answers, per
  /// (day, type), whether memory now carries EXACTLY the disk
  /// row's values for every field of that type (adopted, filled
  /// or already agreed). Only such pairs may have their disk
  /// coverage marks adopted — a mark is never adopted for a
  /// field whose disk value was refused. Likewise the disk
  /// capture stamp is adopted only when no disk value was
  /// refused: a stamp that says "fresh" must not cover a value
  /// this isolate declined.
  ///
  /// The read is bounded (2 s), the blob is fully validated
  /// before any mutation (all-or-nothing), and the adoption is
  /// pinned to the ownership generation at entry. A rejected
  /// adoption reports [HistoryDiskAdoption.accepted] = false
  /// and certifies nothing.
  Future<HistoryDiskAdoption> adoptFromDisk({
    int? Function(String date, String type)? diskMarkFor,
    int? Function(String date, String type)? localMarkFor,
  }) async {
    if (!_warmed) return HistoryDiskAdoption.rejected;
    // VERA-RESUME revision (Dec 9, 2026): the adoption is
    // pinned to the session generation at entry — a read
    // that lands after a clear / rebind (even to the SAME
    // account) belongs to a dead generation and is dropped
    // whole, so cleared rows can never resurrect.
    final stampAtEntry = ownerStamp;
    final String? raw;
    // The snapshot's fence is adopted only after the blob's
    // owner validates AND the final stamp check passes (below):
    // adopting a fence on any rejected adoption — foreign blob,
    // or a session switch while the snapshot was in flight —
    // would hand this store's stale in-memory data a current
    // fence, and its next persist would commit over the new
    // owner's blob. A rejected adoption leaves _diskFence
    // exactly as it was, so that persist is refused instead.
    CacheFence? snapshotFence;
    final snapshotFor = _snapshotFor;
    if (snapshotFor != null) {
      // Payload + fence from ONE snapshot, bounded like the read
      // it replaces. A null snapshot (indeterminate disk state)
      // rejects the adoption whole, like a failed read.
      ({String? value, CacheFence fence})? snap;
      try {
        snap = await snapshotFor(storageKey)
            .timeout(const Duration(seconds: 2));
      } catch (_) {
        return HistoryDiskAdoption.rejected;
      }
      if (snap == null) return HistoryDiskAdoption.rejected;
      raw = snap.value;
      snapshotFence = snap.fence;
    } else {
      try {
        // Bounded: a wedged secure-storage read must never
        // stall the resume chain behind it.
        raw = await _read(storageKey)
            .timeout(const Duration(seconds: 2));
      } catch (_) {
        return HistoryDiskAdoption.rejected;
      }
      await _refreshDiskFence();
    }
    if (raw == null || raw.isEmpty) return HistoryDiskAdoption.rejected;
    // Decode and FULLY validate before any mutation: one
    // invalid row, a non-map days body, a non-numeric
    // capture stamp or invalid score metadata poisons the
    // whole blob (all-or-nothing — a partial adoption can
    // neither wipe nor half-replace history).
    final freshDays = <String, DailyBiometrics>{};
    final freshMeta = <String, DailyScoreMeta>{};
    int? blobCaptureMs;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return HistoryDiskAdoption.rejected;
      }
      final blobOwner = _normalizeEmail(decoded['ownerEmail']?.toString());
      if (blobOwner == null || blobOwner != stampAtEntry.email) {
        return HistoryDiskAdoption.rejected;
      }
      // The snapshot's fence is deliberately NOT assigned here:
      // the adoption can still be rejected by the final stamp
      // check below (the session switched while the snapshot was
      // in flight), and a rejected adoption must leave the fence
      // exactly as it was — otherwise the rejected blob's current
      // fence would arm this store's next persist to commit its
      // stale payload over the new session's state. The
      // assignment happens after the stamp check, in the atomic
      // apply section.
      final rawStamp = decoded['lastCaptureMs'];
      if (rawStamp != null && rawStamp is! num) {
        return HistoryDiskAdoption.rejected;
      }
      blobCaptureMs = (rawStamp as num?)?.toInt();
      final daysRaw = decoded['days'];
      if (daysRaw is! Map) return HistoryDiskAdoption.rejected;
      for (final entry in daysRaw.entries) {
        final row = DailyBiometrics.fromJson(entry.value);
        if (row == null) return HistoryDiskAdoption.rejected;
        if (row.hasAnyValue) freshDays[row.date] = row;
      }
      final metaRaw = decoded['scoreMeta'];
      if (metaRaw != null) {
        if (metaRaw is! Map) return HistoryDiskAdoption.rejected;
        for (final entry in metaRaw.entries) {
          final m = DailyScoreMeta.fromJson(entry.value);
          if (m == null) return HistoryDiskAdoption.rejected;
          freshMeta[entry.key.toString()] = m;
        }
      }
    } catch (_) {
      return HistoryDiskAdoption.rejected;
    }
    if (!stampIsCurrent(stampAtEntry)) return HistoryDiskAdoption.rejected;
    // The adoption is accepted and the stamp is current: the
    // snapshot's fence is ours now (see the note at the owner
    // check for why it is assigned only here).
    if (snapshotFence != null) _diskFence = snapshotFence;
    // Apply per field (see the doc above). (No awaits from
    // here to the end — the generation check above and the
    // mutation are atomic.)
    //
    // RESUME round 4 (VERA-RESUME3 finding 1): a disk value is
    // newer only when its mark is STRICTLY later than the HELD
    // VALUE — the newest of the value's recorded write-time
    // ([_valueObtainedAt]) and its coverage mark (the mark is
    // a floor: a read at the mark confirmed the field). A mark
    // alone never proves "newer" over a value written after it
    // (the Home union merges fresh reads without marking). A
    // held value with neither a write-time nor a mark has an
    // unknown age: it is kept, and the pair — memory then
    // differing from disk — is not certified.
    bool diskNewer(String date, String type) {
      final d = diskMarkFor?.call(date, type);
      if (d == null) return false;
      final w = _valueObtainedAt[date]?[type];
      final l = localMarkFor?.call(date, type);
      if (w == null && l == null) return false;
      final floor = (w == null || (l != null && l > w)) ? l! : w;
      return d > floor;
    }

    // Provenance transfer: every type the adoption changed
    // takes the disk mark its value came from as its
    // write-time (never moved backwards — a type only filled
    // beside held fields keeps the held fields' newer stamp).
    void stampAdopted(DailyBiometrics? before, DailyBiometrics after) {
      for (final t in _typesChanged(before, after)) {
        final d = diskMarkFor?.call(after.date, t);
        if (d != null) _stampObtained(after.date, t, d);
      }
    }

    var changed = false;
    var refused = false;
    final diskRows = <String, DailyBiometrics>{};
    for (final incoming in freshDays.values) {
      final clean = incoming.sanitized();
      if (!clean.hasAnyValue) continue;
      final date = clean.date;
      diskRows[date] = clean;
      final existing = _days[date];
      if (existing == null) {
        _days[date] = clean;
        stampAdopted(null, clean);
        changed = true;
        continue;
      }
      final restingHr = diskNewer(date, 'restingHr');
      final sleep = diskNewer(date, 'sleep');
      final hrv = diskNewer(date, 'hrv');
      final calories = diskNewer(date, 'calories');
      final spikeCounts = diskNewer(date, 'spikeCounts');
      final spikeSummary = diskNewer(date, 'spikeSummary');
      T? pick<T>(bool newer, T? held, T? disk) =>
          (disk != null && (held == null || newer)) ? disk : held;
      final merged = DailyBiometrics(
        date: date,
        restingHrBpm:
            pick(restingHr, existing.restingHrBpm, clean.restingHrBpm),
        sleepMinutes: pick(sleep, existing.sleepMinutes, clean.sleepMinutes),
        deepSleepMinutes:
            pick(sleep, existing.deepSleepMinutes, clean.deepSleepMinutes),
        spikeCount:
            pick(spikeCounts, existing.spikeCount, clean.spikeCount),
        caloriesKcal:
            pick(calories, existing.caloriesKcal, clean.caloriesKcal),
        hrvRmssdMs: pick(hrv, existing.hrvRmssdMs, clean.hrvRmssdMs),
        hrvSdnnMs: pick(hrv, existing.hrvSdnnMs, clean.hrvSdnnMs),
        maxHrBpm: pick(spikeSummary, existing.maxHrBpm, clean.maxHrBpm),
        maxHrAtMs: pick(spikeSummary, existing.maxHrAtMs, clean.maxHrAtMs),
        minutesOver100: pick(
            spikeSummary, existing.minutesOver100, clean.minutesOver100),
        minutesOver120: pick(
            spikeSummary, existing.minutesOver120, clean.minutesOver120),
        spikeEvents:
            pick(spikeSummary, existing.spikeEvents, clean.spikeEvents),
        dailyScore: existing.dailyScore,
        scoreSleep: existing.scoreSleep,
        scoreHrv: existing.scoreHrv,
        scoreRestingHr: existing.scoreRestingHr,
      );
      if (_refusesDiskValue(merged, clean)) refused = true;
      if (_fieldCountChanged(existing, merged) > 0) {
        stampAdopted(existing, merged);
        _days[date] = merged;
        changed = true;
      }
    }
    for (final e in freshMeta.entries) {
      if (_days.containsKey(e.key) && !_scoreMeta.containsKey(e.key)) {
        _scoreMeta[e.key] = e.value;
        changed = true;
      }
    }
    if (!refused &&
        blobCaptureMs != null &&
        blobCaptureMs > (_lastCaptureMs ?? 0)) {
      _lastCaptureMs = blobCaptureMs;
      changed = true;
    }
    return HistoryDiskAdoption._(
      accepted: true,
      changed: changed,
      stamp: stampAtEntry,
      diskRows: diskRows,
      memoryRows: Map.of(_days),
    );
  }

  /// The coverage type whose capture leg writes each biometric
  /// field (the resume adoption's field → mark map). Score
  /// fields carry no coverage and are never adopted onto an
  /// existing day. `workouts` is absent on purpose: workout
  /// rows live in another store that the resume path does not
  /// adopt, so its marks are never certified here.
  static const Map<String, List<String>> kResumeFieldTypes = {
    'restingHr': ['restingHrBpm'],
    'sleep': ['sleepMinutes', 'deepSleepMinutes'],
    'hrv': ['hrvRmssdMs', 'hrvSdnnMs'],
    'calories': ['caloriesKcal'],
    'spikeCounts': ['spikeCount'],
    'spikeSummary': [
      'maxHrBpm',
      'maxHrAtMs',
      'minutesOver100',
      'minutesOver120',
      'spikeEvents',
    ],
  };

  /// True when [disk] carries a value for some field that
  /// [memory] does not hold (a refused disk value).
  static bool _refusesDiskValue(DailyBiometrics memory, DailyBiometrics disk) {
    for (final type in kResumeFieldTypes.keys) {
      if (!_typeAgrees(type, memory, disk, diskMayLack: true)) return true;
    }
    return false;
  }

  /// Whether [memory] and [disk] agree on every field of
  /// coverage [type]. With [diskMayLack], a field the disk row
  /// lacks counts as agreeing (only disk-held values are
  /// compared). A null row has every field absent.
  static bool _typeAgrees(
    String type,
    DailyBiometrics? memory,
    DailyBiometrics? disk, {
    bool diskMayLack = false,
  }) {
    bool same(Object? m, Object? d) =>
        (diskMayLack && d == null) || m == d;
    switch (type) {
      case 'restingHr':
        return same(memory?.restingHrBpm, disk?.restingHrBpm);
      case 'sleep':
        return same(memory?.sleepMinutes, disk?.sleepMinutes) &&
            same(memory?.deepSleepMinutes, disk?.deepSleepMinutes);
      case 'hrv':
        return same(memory?.hrvRmssdMs, disk?.hrvRmssdMs) &&
            same(memory?.hrvSdnnMs, disk?.hrvSdnnMs);
      case 'calories':
        return same(memory?.caloriesKcal, disk?.caloriesKcal);
      case 'spikeCounts':
        return same(memory?.spikeCount, disk?.spikeCount);
      case 'spikeSummary':
        final dEvents = disk?.spikeEvents;
        final eventsSame = (diskMayLack && dEvents == null) ||
            listEquals(memory?.spikeEvents, dEvents);
        return same(memory?.maxHrBpm, disk?.maxHrBpm) &&
            same(memory?.maxHrAtMs, disk?.maxHrAtMs) &&
            same(memory?.minutesOver100, disk?.minutesOver100) &&
            same(memory?.minutesOver120, disk?.minutesOver120) &&
            eventsSame;
      default:
        return false;
    }
  }

  Future<void> _ensureWarmed() async {
    if (!_warmed) await warmFromDisk();
    final pending = _pendingSettle();
    if (pending != null) await pending;
  }

  /// Persists the current memory state. Never throws.
  ///
  /// H1-04 part B — a no-op until a warm has SUCCEEDED in this
  /// isolate: after a transient storage read failure the store
  /// holds an empty-looking memory image over a possibly valid
  /// on-disk blob, and writing it would erase the blob's older
  /// history. [clear] re-arms writes explicitly (it marks the
  /// store warmed over an authoritative-empty memory).
  Future<void> persist() async {
    await _persistSnapshot();
  }

  // Run inside the disk queue, before another payload can use the new
  // fence. Unlike resume adoption this replaces every row and scalar.
  Future<void> _reloadAfterFailure(HealthHistoryStoreStamp owner,
      {required bool refused}) async {
    String? raw;
    CacheFence fence = const CacheFence.absent();
    Map<String, dynamic>? blob;
    var readable = false;
    try {
      final snapshotFor = _snapshotFor;
      if (snapshotFor != null) {
        final snapshot = await snapshotFor(storageKey);
        if (snapshot == null) throw StateError('History unavailable');
        raw = snapshot.value;
        fence = snapshot.fence;
      } else {
        raw = await _read(storageKey);
        fence = await _fenceFor?.call(storageKey) ?? fence;
      }
      if (raw != null && raw.isNotEmpty) {
        blob = jsonDecode(raw) as Map<String, dynamic>;
      }
      readable = true;
    } catch (_) {
      // Leave writes gated until a successful warm.
    }
    if (!stampIsCurrent(owner)) return;
    final pending = _pendingReadings.toList();
    _clearSnapshot();
    _recoveryEpoch++;
    _ownerEmail = owner.email;
    if (!readable) return;
    _warmed = true;
    if (blob != null) {
      // A conflict must never delete another account's blob or adopt
      // its fence. Only a normal session warm can resolve that mismatch.
      if (_normalizeEmail(blob['ownerEmail']?.toString()) != owner.email ||
          blob['days'] is! Map) {
        return;
      }
      _loadBlob(blob);
      // The merged _loadBlob keeps main's one-argument shape; the
      // owner stamp and unowned-data record that task #67's two-arg
      // version applied at its tail happen here instead. The guard
      // above already verified the blob's owner is this owner.
      if (owner.email != null) _ownerEmail = owner.email;
      _warmLoadedUnownedData = _days.isNotEmpty && _ownerEmail == null;
    } else if (refused || !fence.isAbsent) {
      // Another engine wiped history. Never replay pre-wipe readings.
      _diskFence = fence;
      return;
    }
    _diskFence = fence;
    // Replay only sanitized refresh inputs, never whole speculative
    // days (which could bring back refused scores or gap fills).
    for (final reading in pending) {
      _applyRefreshMerge([reading.row],
          obtainedAtMs: reading.obtainedAtMs, trackUnchanged: true);
    }
  }

  Future<bool> _persistSnapshot() async {
    if (!_warmed) return false;
    final pending = _pendingSettle();
    if (pending != null) {
      final generation = _ownerGeneration;
      await pending;
      if (generation != _ownerGeneration || !_warmed) return false;
    }
    // The slot may still hold another account's only copy.
    if (_slot.unsettled || _claimOwed) return false;
    final owner = ownerStamp;
    final recoveryEpoch = _recoveryEpoch;
    final submitted = _pendingReadings.toSet();
    try {
      // Capture exactly the submission-time rows and scalar metadata.
      // Large JSON assembly happens on a worker inside the same ordered
      // disk op: a later logout/delete still runs after this write.
      final snapshot = (
        metadata: <String, Object?>{
          'ownerEmail': _ownerEmail,
          if (_ownerEmail == null && !_unownedIsLegacy)
            unverifiedOwnerField: true,
          'lastCaptureMs': _lastCaptureMs,
          'sleepTotalsRuleVersion': _sleepTotalsRuleVersion,
          'hrvBackfillComplete': _hrvBackfillComplete,
          'spikeBackfillComplete': _spikeBackfillComplete,
          if (_caloriesWideReadTimedOut) 'caloriesWideReadTimedOut': true,
          if (_spikeWalkTimeoutAtMs != null)
            'spikeWalkTimeoutAtMs': _spikeWalkTimeoutAtMs,
          if (_spikeWalkTimeoutCount > 0)
            'spikeWalkTimeoutCount': _spikeWalkTimeoutCount,
          if (_captureDiagnostics.isNotEmpty)
            'lastCaptureDiagnostics': {
              for (final e in _captureDiagnostics.entries)
                e.key: e.value.toJson(),
            },
          if (_wearPushSentDate != null && _wearPushSentSpikes != null)
            'wearPushLastSent': {
              'date': _wearPushSentDate,
              'spikes': _wearPushSentSpikes,
            },
        },
        days: <String, DailyBiometrics>{
          for (final entry in _days.entries)
            entry.key: entry.value.spikeEvents == null
                ? entry.value
                : entry.value.copyWith(
                    spikeEvents: List<HrSpikeEvent>.of(entry.value.spikeEvents!)),
        },
        scoreMeta: Map<String, DailyScoreMeta>.of(_scoreMeta),
      );
      var written = false;
      await _chainDisk(() async {
        // A snapshot queued before a recovery must not write: its
        // image predates the disk truth the recovery adopted. An
        // account switch is NOT a recovery — a save queued before a
        // switch must still land so the switch can park it under its
        // own owner (see _dropForSwitch, which keeps the fence for
        // exactly this), and the ordered chain gives a later
        // logout/delete the final say.
        if (recoveryEpoch != _recoveryEpoch) return;
        var refused = false;
        try {
          final payload = snapshot.days.length < 90
              ? _encodeHistorySnapshot(snapshot)
              : await compute(_encodeHistorySnapshot, snapshot,
                  debugLabel: 'encode-health-history');
          final wf = _writeFenced;
          if (wf != null) {
            final committed = await wf(storageKey, payload, _diskFence);
            if (committed == null) {
              refused = true;
              return;
            }
            _diskFence = committed;
          } else {
            await _slot.writeActive(payload);
          }
          written = true;
          if (written) {
            _pendingReadings.removeWhere(
                (reading) => submitted.contains(reading));
          }
        } finally {
          if (!written && stampIsCurrent(owner)) {
            await _reloadAfterFailure(owner, refused: refused);
          }
        }
      });
      return written;
    } catch (_) {
      return false;
    }
  }

  static String _encodeHistorySnapshot(({
    Map<String, Object?> metadata,
    Map<String, DailyBiometrics> days,
    Map<String, DailyScoreMeta> scoreMeta,
  }) snapshot) =>
      jsonEncode({
        ...snapshot.metadata,
        'days': {
          for (final date in (snapshot.days.keys.toList()..sort()))
            date: snapshot.days[date]!.toJson(),
        },
        if (snapshot.scoreMeta.isNotEmpty)
          'scoreMeta': {
            for (final date in (snapshot.scoreMeta.keys.toList()..sort()))
              if (snapshot.days.containsKey(date))
                date: snapshot.scoreMeta[date]!.toJson(),
          },
      });

  /// Stamps the last-successful-capture time and persists it. A production
  /// pass also records its intended day for the next capture claimant.
  Future<void> markCaptured(
    int epochMs, {
    HealthHistoryStoreStamp? stamp,
    String? captureDate,
  }) async {
    await _ensureWarmed();
    if (stamp != null && !stampIsCurrent(stamp)) return;
    final owner = ownerStamp;
    _lastCaptureMs = epochMs;
    final rowsDigest = captureDate == null ? null : _captureRowsDigest(_days);
    if (await _persistSnapshot() && captureDate != null) {
      await _writeCaptureCompletion(owner, (
        completedAtMs: epochMs,
        date: captureDate,
        postCode: null,
        rowsDigest: rowsDigest,
      ));
    }
  }

  static String _captureRowsDigest(Map<String, DailyBiometrics> rows) {
    final dates = rows.keys.toList()..sort();
    final json = jsonEncode([
      for (final date in dates) rows[date]!.toJson(),
    ]);
    return sha256.convert(utf8.encode(json)).toString();
  }

  /// Returns a detached series only when it matches the capture. A held
  /// conflict can prevent history adoption even when disk still has the
  /// capture's rows, so check that snapshot without changing the store.
  Future<List<DailyBiometrics>?> readCaptureRepairRows(
    HealthCaptureCompletion completion,
  ) async {
    final owner = ownerStamp;
    final digest = completion.rowsDigest;
    if (owner.email == null || digest == null) return null;
    final held = await readAll();
    if (!stampIsCurrent(owner)) return null;
    if (_captureRowsDigest(held) == digest) return held.values.toList();

    final raw = await _read(storageKey).timeout(const Duration(seconds: 2));
    if (raw == null || raw.isEmpty || !stampIsCurrent(owner)) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['ownerEmail'] != owner.email) return null;
    final days = decoded['days'];
    if (days is! Map) return null;
    final disk = <String, DailyBiometrics>{};
    for (final entry in days.entries) {
      final row = DailyBiometrics.fromJson(entry.value);
      if (row == null || row.date != entry.key) return null;
      disk[row.date] = row;
    }
    return _captureRowsDigest(disk) == digest ? disk.values.toList() : null;
  }

  /// Reads the shared completion under the capture claim. History snapshots
  /// can each retain different rows and can be persisted independently.
  /// Keep this record outside those snapshots so neither operation can
  /// change which pass completed or which POST belonged to it.
  Future<HealthCaptureCompletion?> readCaptureCompletion() =>
      _readCaptureCompletion(ownerStamp);

  Future<HealthCaptureCompletion?> _readCaptureCompletion(
    HealthHistoryStoreStamp owner,
  ) async {
    if (owner.email == null || !stampIsCurrent(owner)) return null;
    try {
      final raw = await _read(_captureCompletionKey)
          .timeout(const Duration(seconds: 2));
      if (raw == null || !stampIsCurrent(owner)) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['ownerEmail'] != owner.email) return null;
      final completedAtMs = decoded['completedAtMs'];
      final date = decoded['date'];
      final postCode = decoded['postCode'];
      final rowsDigest = decoded['rowsDigest'];
      if (completedAtMs is! int || date is! String) return null;
      return (
        completedAtMs: completedAtMs,
        date: date,
        postCode: postCode == watchRefreshPostSent ||
                postCode == watchRefreshPostFailed
            ? postCode as String
            : null,
        rowsDigest: rowsDigest is String ? rowsDigest : null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> _writeCaptureCompletion(
    HealthHistoryStoreStamp owner,
    HealthCaptureCompletion completion,
  ) async {
    if (owner.email == null) return false;
    var written = false;
    await _chainDisk(() async {
      if (!stampIsCurrent(owner)) return;
      await _receiptSlot.writeActive(jsonEncode({
        'ownerEmail': owner.email,
        'completedAtMs': completion.completedAtMs,
        'date': completion.date,
        if (completion.postCode != null) 'postCode': completion.postCode,
        if (completion.rowsDigest != null) 'rowsDigest': completion.rowsDigest,
      }));
      written = true;
    });
    return written;
  }

  Future<bool> _recordCompletionPost(
    HealthHistoryStoreStamp owner,
    int captureAtMs,
    String postCode, {
    HealthCaptureCompletion? repair,
  }) async {
    final completion = await _readCaptureCompletion(owner);
    if (completion == null || completion.completedAtMs != captureAtMs) {
      return false;
    }
    if (repair != null &&
        (completion.completedAtMs != repair.completedAtMs ||
            completion.date != repair.date ||
            completion.rowsDigest != repair.rowsDigest)) {
      return false;
    }
    return _writeCaptureCompletion(owner, (
      completedAtMs: completion.completedAtMs,
      date: completion.date,
      postCode: postCode,
      rowsDigest: completion.rowsDigest,
    ));
  }

  /// Stamps the sleep-totals rule version and persists it (see
  /// [currentSleepTotalsRuleVersion]). Only ever moves forward:
  /// a value at or below the current in-memory version is
  /// ignored, so a stale caller can never resurrect legacy
  /// single-bout semantics after the upgrade has landed.
  Future<void> markSleepTotalsRuleVersion(
    int version, {
    HealthHistoryStoreStamp? stamp,
  }) async {
    await _ensureWarmed();
    if (stamp != null && !stampIsCurrent(stamp)) return;
    if (version <= _sleepTotalsRuleVersion) return;
    _sleepTotalsRuleVersion = version;
    await persist();
  }

  /// Marks the HRV 90-day backfill complete and persists it
  /// (see [hrvBackfillComplete]). Only ever moves forward: once
  /// complete it stays complete, so a stale caller can never
  /// resurrect the full-window re-read after a clean backfill
  /// has landed.
  Future<void> markHrvBackfillComplete({HealthHistoryStoreStamp? stamp}) async {
    await _ensureWarmed();
    if (stamp != null && !stampIsCurrent(stamp)) return;
    if (_hrvBackfillComplete) return;
    _hrvBackfillComplete = true;
    await persist();
  }

  /// Marks the spike 180-day backfill complete and persists it
  /// (see [spikeBackfillComplete]). Only ever moves forward,
  /// exactly like [markHrvBackfillComplete].
  Future<void> markSpikeBackfillComplete({HealthHistoryStoreStamp? stamp}) async {
    await _ensureWarmed();
    if (stamp != null && !stampIsCurrent(stamp)) return;
    if (_spikeBackfillComplete) return;
    _spikeBackfillComplete = true;
    await persist();
  }

  /// Records whether the calorie whole-window read ran out of its
  /// bound (see [caloriesWideReadTimedOut]). Unlike the backfill
  /// marks this moves BOTH ways: the flag exists to skip a read
  /// that is currently hopeless, not to record history, so a
  /// window that lands cleanly clears it immediately.
  Future<void> setCaloriesWideReadTimedOut(bool timedOut,
      {HealthHistoryStoreStamp? stamp}) async {
    await _ensureWarmed();
    if (stamp != null && !stampIsCurrent(stamp)) return;
    if (_caloriesWideReadTimedOut == timedOut) return;
    _caloriesWideReadTimedOut = timedOut;
    await persist();
  }

  /// Records one capture's per-metric read outcomes (HRV capture
  /// visibility fix): every metric in [failures] gets a
  /// [CaptureDiagnostic] with its bridge error code + [atMs], and
  /// every metric in [succeeded] has any earlier entry cleared.
  /// Codes only — callers pass the read outcome's error code
  /// (Phase 2 §1; the capture path claimed it from the service's
  /// error slot until PR-3), never values or exception text.
  /// Persists only when something changed.
  /// Never throws (goes through [persist]).
  ///
  /// Defect 1b — the HRV outcome: when the capture ran its HRV leg
  /// it also passes [hrvPartialCode] (null unless the read came
  /// back partial), [hrvSampleCount] (raw samples the bridge
  /// returned) and [hrvDayCount] (days they attributed to). The
  /// `hrv` entry is then (re)written on EVERY capture — its
  /// errorCode comes from [failures] (absent = the read returned)
  /// — replacing, never stacking on, the previous capture's entry.
  ///
  /// MCP HR-spike fix (Nov 23, 2026) — the spike SUMMARY leg's
  /// outcome, the same every-capture shape under its OWN
  /// `spikeSummary` key (the `spikes` key stays owned by the
  /// counts read): the caller passes [spikeSummarySampleCount]
  /// (samples from the chunks it applied) and
  /// [spikeSummaryDayCount] (days whose summaries it filled this
  /// capture) on every capture; [spikeSummaryErrorCode] carries
  /// the first failing chunk's code when NO chunk was clean, and
  /// [spikeSummaryPartialCode] is set when some chunks failed but
  /// others filled. Passing a sample count (every capture does)
  /// (re)writes the entry; passing none leaves any prior entry
  /// untouched, exactly like the HRV rule above.
  Future<void> recordCaptureDiagnostics({
    required Map<String, String> failures,
    required Set<String> succeeded,
    required int atMs,
    String? hrvPartialCode,
    int? hrvSampleCount,
    int? hrvDayCount,
    String? spikeSummaryErrorCode,
    String? spikeSummaryPartialCode,
    int? spikeSummarySampleCount,
    int? spikeSummaryDayCount,
    String? heartReadErrorCode,
    int? heartReadSampleCount,
    String? heartReadPartialCode,
    int? heartReadWindowsTotal,
    int? heartReadWindowsLanded,
    int? heartReadWindowsMissing,
    int? heartReadElapsedMs,
    String? backgroundScheduleStateCode,
    Iterable<DailyBiometrics> captureRows = const [],
    HealthHistoryStoreStamp? stamp,
  }) async {
    await _ensureWarmed();
    if (stamp != null && !stampIsCurrent(stamp)) return;
    var changed = false;
    for (final metric in succeeded) {
      if (metric == 'hrv') continue; // rewritten below, not cleared
      if (_captureDiagnostics.remove(metric) != null) changed = true;
    }
    for (final entry in failures.entries) {
      if (entry.key == 'hrv') continue; // rewritten below
      if (entry.value.isEmpty) continue;
      final next = CaptureDiagnostic(errorCode: entry.value, atMs: atMs);
      if (_captureDiagnostics[entry.key] != next) {
        _captureDiagnostics[entry.key] = next;
        changed = true;
      }
    }
    if (hrvSampleCount != null || failures.containsKey('hrv')) {
      final next = CaptureDiagnostic(
        errorCode: failures['hrv'],
        partialCode: hrvPartialCode,
        sampleCount: hrvSampleCount,
        dayCount: hrvDayCount,
        atMs: atMs,
      );
      if (_captureDiagnostics['hrv'] != next) {
        _captureDiagnostics['hrv'] = next;
        changed = true;
      }
    } else if (succeeded.contains('hrv')) {
      // A successful HRV read with no outcome counts reported
      // clears the failure entry like every other metric.
      if (_captureDiagnostics.remove('hrv') != null) changed = true;
    }
    if (spikeSummarySampleCount != null || spikeSummaryErrorCode != null) {
      final next = CaptureDiagnostic(
        errorCode: spikeSummaryErrorCode,
        partialCode: spikeSummaryPartialCode,
        sampleCount: spikeSummarySampleCount,
        dayCount: spikeSummaryDayCount,
        atMs: atMs,
      );
      if (_captureDiagnostics['spikeSummary'] != next) {
        _captureDiagnostics['spikeSummary'] = next;
        changed = true;
      }
    }
    // Heart store-first fix (Nov 24, 2026) — the Heart screen's own
    // live read outcome, under its OWN `heartRead` key, written on
    // EVERY Heart load (the HRV every-capture shape): before this,
    // the Heart read wrote NO diagnostics anywhere, so a wedged
    // Heart screen coexisted with a healthy-looking capture record.
    // Passing a sample count (every Heart load does) (re)writes the
    // entry; passing none leaves any prior entry untouched.
    if (heartReadSampleCount != null ||
        heartReadErrorCode != null ||
        heartReadPartialCode != null ||
        heartReadWindowsTotal != null) {
      final next = CaptureDiagnostic(
        errorCode: heartReadErrorCode,
        partialCode: heartReadPartialCode,
        sampleCount: heartReadSampleCount,
        windowsTotal: heartReadWindowsTotal,
        windowsLanded: heartReadWindowsLanded,
        windowsMissing: heartReadWindowsMissing,
        elapsedMs: heartReadElapsedMs,
        atMs: atMs,
      );
      if (_captureDiagnostics['heartRead'] != next) {
        _captureDiagnostics['heartRead'] = next;
        changed = true;
      }
    }
    // HEART RIDER 3 (Dec 5, 2026, F5) — the Daily Score
    // background schedule's observed WorkManager state, under
    // its OWN `backgroundSchedule` key: a coarse code only
    // (ENQUEUED / RUNNING / BLOCKED / CANCELLED / FAILED /
    // NONE / UNKNOWN — the code rides in the entry's code slot,
    // the Juno §3.2 codes-only discipline), written by the
    // scheduler's app-start verify so the Developer Terminal
    // card can show whether the periodic work actually exists.
    // Passing a code (re)writes the entry; passing none leaves
    // any prior entry untouched.
    if (backgroundScheduleStateCode != null) {
      final next = CaptureDiagnostic(
        errorCode: backgroundScheduleStateCode,
        atMs: atMs,
      );
      if (_captureDiagnostics['backgroundSchedule'] != next) {
        _captureDiagnostics['backgroundSchedule'] = next;
        changed = true;
      }
    }
    // Submit rows and their diagnostic snapshot together.
    final merged = _applyRefreshMerge(captureRows);
    if (changed || merged.daysTouched > 0) await persist();
  }

  /// HOTFIX wear-push-spikes (Dec 10, 2026) — the wear companion
  /// push's own outcome record, under its OWN `wearPush` key in
  /// the same diagnostics map (the `backgroundSchedule`
  /// precedent: a coarse code in the entry's code slot, a count
  /// in its count slot — codes and counts only, Juno §3.2). The
  /// caller (wear_companion_sync.dart) passes the outcome code
  /// naming which spike source supplied the count — or the exact
  /// branch that yielded none — and the count itself when one
  /// was sent, so the Developer Terminal heart diagnostics card
  /// can convict the branch from a screenshot instead of the
  /// push failing silently by design, as every one of its
  /// failure paths did before this record existed. Rewritten on
  /// every push, never stacked. Persists only when the entry
  /// changed. Never throws (goes through [persist]).
  ///
  /// HOTFIX wear-push-spikes-regression (Dec 11, 2026): the
  /// record is ISOLATE-GLOBAL. The push runs in two isolates
  /// (foreground and the WorkManager background isolate), each
  /// holding its own store instance over the one on-disk blob;
  /// the shipped writer persisted this instance's whole
  /// diagnostics map from its own memory, so whichever isolate
  /// persisted last clobbered the other's record — and the
  /// foreground card, reading the foreground instance's memory,
  /// never saw a background push at all (FOUNDER-SPIKES-
  /// WATCHSIDE §1). The write is now read-modify-write: the
  /// on-disk wear-push state is adopted first (see
  /// [_adoptWearPushDiskState]), and the entry kept is the one
  /// with the LATER [atMs] — the record names the true last
  /// push, whichever isolate recorded it. A record stamped
  /// older than the disk's never regresses it.
  ///
  /// [sentDate]/[sentSpikes] carry the no-regression floor
  /// update: the caller passes them ONLY when a payload
  /// carrying a count actually landed, and the floor moves in
  /// the same persist as the outcome entry.
  Future<void> recordWearPushOutcome({
    required String outcomeCode,
    int? spikeCount,
    required int atMs,
    String? sentDate,
    int? sentSpikes,
  }) async {
    try {
      await _ensureWarmed();
      await _adoptWearPushDiskState();
      var changed = false;
      final next = CaptureDiagnostic(
        errorCode: outcomeCode,
        sampleCount: spikeCount,
        atMs: atMs,
      );
      final held = _captureDiagnostics['wearPush'];
      if (held == null || next.atMs >= held.atMs) {
        if (held != next) {
          _captureDiagnostics['wearPush'] = next;
          changed = true;
        }
      }
      if (sentDate != null && sentSpikes != null) {
        if (_wearPushSentDate != sentDate ||
            _wearPushSentSpikes != sentSpikes) {
          _wearPushSentDate = sentDate;
          _wearPushSentSpikes = sentSpikes;
          changed = true;
        }
      }
      if (changed) await persist();
    } catch (_) {
      // A diagnostics write must never fail the push it records.
    }
  }

  /// Watch-initiated refresh (Dec 11, 2026; DESIGN §2.1 step 5,
  /// §5 amendment): the ask run's record, under its OWN
  /// [watchRefreshDiagnosticsKey] entry in the same diagnostics
  /// map — the `wearPush` precedent: the run-outcome code in the
  /// entry's code slot, plus the capture leg's code and the
  /// biometrics post's code ([CaptureDiagnostic.captureCode] /
  /// [CaptureDiagnostic.postCode]). Codes only — no account
  /// identifier, no health value.
  ///
  /// A repair supplies the completion whose series it was asked to post.
  /// A full capture records its own receipt at the capture boundary.
  ///
  /// Isolate-global like [recordWearPushOutcome]: the on-disk
  /// entries are adopted first and the entry with the later atMs
  /// is kept. Persists only when an entry changed. Never throws.
  Future<void> recordWatchRefreshOutcome({
    required String outcomeCode,
    String? captureCode,
    String? postCode,
    int? captureAtMs,
    HealthCaptureCompletion? repair,
    required int atMs,
  }) async {
    try {
      await _ensureWarmed();
      final owner = ownerStamp;
      await _adoptWatchRefreshDiskState();
      if (!stampIsCurrent(owner)) return;
      var changed = false;
      void keep(String key, CaptureDiagnostic next) {
        final held = _captureDiagnostics[key];
        if (held == null || next.atMs >= held.atMs) {
          if (held != next) {
            _captureDiagnostics[key] = next;
            changed = true;
          }
        }
      }

      keep(
        watchRefreshDiagnosticsKey,
        CaptureDiagnostic(
          errorCode: outcomeCode,
          captureCode: captureCode,
          postCode: postCode,
          atMs: atMs,
        ),
      );
      if (captureAtMs != null &&
          (postCode == watchRefreshPostSent ||
              postCode == watchRefreshPostFailed)) {
        final recorded = await _recordCompletionPost(owner, captureAtMs, postCode!,
            repair: repair);
        if (!stampIsCurrent(owner)) return;
        // The run diagnosis describes the transport. Only a recorded
        // completion can certify the capture in the separate receipt.
        if (recorded) {
          keep(
            watchRefreshPostDiagnosticsKey,
            CaptureDiagnostic(
                errorCode: postCode, atMs: atMs, captureAtMs: captureAtMs),
          );
        }
      }
      if (changed) await persist();
    } catch (_) {
      // A diagnostics write must never fail the run it records.
    }
  }

  /// Watch freeze diagnosis (Dec 19, 2026): records the last
  /// daily-biometrics POST outcome under
  /// [biometricsPostDiagnosticsKey]. Adopts the on-disk entry
  /// first and keeps the later one, like the watch-refresh record.
  /// Persists only when the entry changed. Never throws.
  Future<void> recordBiometricsPostOutcome({
    required String code,
    String? reason,
    required int rows,
    required int atMs,
  }) async {
    try {
      await _ensureWarmed();
      await _adoptWatchRefreshDiskState();
      final next = CaptureDiagnostic(
        errorCode: code,
        partialCode: reason,
        sampleCount: rows,
        atMs: atMs,
      );
      final held = _captureDiagnostics[biometricsPostDiagnosticsKey];
      if (held != null && held.atMs > atMs) return;
      if (held == next) return;
      _captureDiagnostics[biometricsPostDiagnosticsKey] = next;
      await persist();
    } catch (_) {
      // A diagnostics write must never fail the send it records.
    }
  }

  /// Device diagnostics (Dec 19, 2026): records the last capture run
  /// under [captureRunDiagnosticsKey]. Same adopt-then-keep-later rule
  /// as [recordBiometricsPostOutcome]. Never throws.
  Future<void> recordCaptureRun({
    required String outcome,
    required String stage,
    required String door,
    required int startedAtMs,
    required int atMs,
  }) async {
    try {
      await _ensureWarmed();
      await _adoptWatchRefreshDiskState();
      final held = _captureDiagnostics[captureRunDiagnosticsKey];
      if (held != null && held.atMs > atMs) return;
      _captureDiagnostics[captureRunDiagnosticsKey] = CaptureDiagnostic(
        errorCode: outcome,
        partialCode: stage,
        captureCode: door,
        captureAtMs: startedAtMs,
        elapsedMs: atMs - startedAtMs,
        atMs: atMs,
      );
      await persist();
    } catch (_) {
      // A diagnostics write must never fail the capture it records.
    }
  }

  /// Device diagnostics (Dec 27, 2026): records the last automatic
  /// weekly-report check under [weeklyAutoDiagnosticsKey]. Same
  /// adopt-then-keep-later rule as [recordCaptureRun], so a run from
  /// the background isolate and one from the foreground never
  /// overwrite each other out of order. Never throws: a diagnostics
  /// write must never fail the check it records.
  Future<void> recordWeeklyAutoRun({
    required String outcome,
    required String engine,
    required int elapsedMs,
    required int atMs,
  }) async {
    try {
      await _ensureWarmed();
      await _adoptWatchRefreshDiskState();
      final held = _captureDiagnostics[weeklyAutoDiagnosticsKey];
      if (held != null && held.atMs > atMs) return;
      _captureDiagnostics[weeklyAutoDiagnosticsKey] = CaptureDiagnostic(
        errorCode: outcome,
        captureCode: engine,
        elapsedMs: elapsedMs,
        atMs: atMs,
      );
      await persist();
    } catch (_) {
      // Diagnostics only; the check's own outcome stands.
    }
  }

  /// Persists the receipt for the exact capture whose tail issued the POST.
  Future<void> recordCapturePost({
    required HealthHistoryStoreStamp stamp,
    required int captureAtMs,
    required bool sent,
    required int atMs,
  }) async {
    if (!stampIsCurrent(stamp) || _lastCaptureMs != captureAtMs) return;
    final code = sent ? watchRefreshPostSent : watchRefreshPostFailed;
    await _recordCompletionPost(stamp, captureAtMs, code);
    if (!stampIsCurrent(stamp) || _lastCaptureMs != captureAtMs) return;
    _captureDiagnostics[watchRefreshPostDiagnosticsKey] = CaptureDiagnostic(
      errorCode: code,
      captureAtMs: captureAtMs,
      atMs: atMs,
    );
    await persist();
  }

  /// The last capture-bound POST receipt. Older entries without a capture
  /// stamp cannot certify that this capture's POST landed.
  ({String code, int captureAtMs})? get watchRefreshLastPost {
    final entry = _captureDiagnostics[watchRefreshPostDiagnosticsKey];
    final code = entry?.errorCode;
    final captureAtMs = entry?.captureAtMs;
    if (code == null || captureAtMs == null) return null;
    return (code: code, captureAtMs: captureAtMs);
  }

  /// The [_adoptWearPushDiskState] merge, for the two
  /// watch-refresh entries: a disk entry with a later atMs than
  /// memory's is adopted. Same owner discipline, bounded, never
  /// throws.
  Future<void> _adoptWatchRefreshDiskState() async {
    try {
      final raw = await _read(storageKey)
          .timeout(const Duration(seconds: 2));
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final blobOwner = _normalizeEmail(decoded['ownerEmail']?.toString());
      if (blobOwner != null &&
          _ownerEmail != null &&
          blobOwner != _ownerEmail) {
        return;
      }
      final diag = decoded['lastCaptureDiagnostics'];
      if (diag is! Map) return;
      for (final key in const [
        watchRefreshDiagnosticsKey,
        watchRefreshPostDiagnosticsKey,
        biometricsPostDiagnosticsKey,
        captureRunDiagnosticsKey,
        weeklyAutoDiagnosticsKey,
      ]) {
        final entry = CaptureDiagnostic.fromJson(diag[key]);
        if (entry == null) continue;
        final held = _captureDiagnostics[key];
        if (held == null || entry.atMs > held.atMs) {
          _captureDiagnostics[key] = entry;
        }
      }
    } catch (_) {
      // Best-effort merge; memory stands as it was.
    }
  }

  /// HOTFIX wear-push-spikes-regression (Dec 11, 2026): adopt
  /// the on-disk wear-push outcome and last-sent floor into
  /// memory — the diagnostics card's read path, called when the
  /// card refreshes, so a push recorded by the BACKGROUND
  /// isolate renders on the foreground card. Memory-only: the
  /// disk already holds the record, and a later persist from
  /// this store carries the adopted state forward. Never
  /// throws.
  Future<void> adoptWearPushOutcomeFromDisk() async {
    try {
      await _ensureWarmed();
      await _adoptWearPushDiskState();
      // The watch-refresh and biometrics-post entries are written
      // by the background isolate too; the card shows them.
      await _adoptWatchRefreshDiskState();
    } catch (_) {
      // A diagnostics read must never fail the surface it feeds.
    }
  }

  /// The cross-isolate merge for the wear-push state: reads the
  /// on-disk blob's `wearPush` diagnostics entry and
  /// `wearPushLastSent` floor and adopts each into memory when
  /// the disk's state is the newer one — the entry with the
  /// later atMs wins; the floor is adopted when memory holds
  /// none or the disk's floor is for a later date (a same-date
  /// disk floor never overrides a floor this process set from
  /// its own landed send). Days and score metadata are NOT
  /// touched here — that adoption is [adoptFromDisk]'s separate,
  /// provenance-gated path. A blob owned by a different account
  /// yields nothing (the [adoptFromDisk] owner discipline).
  /// Bounded and never throws: any failure leaves memory as it
  /// stands.
  Future<void> _adoptWearPushDiskState() async {
    try {
      final raw = await _read(storageKey)
          .timeout(const Duration(seconds: 2));
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final blobOwner = _normalizeEmail(decoded['ownerEmail']?.toString());
      if (blobOwner != null &&
          _ownerEmail != null &&
          blobOwner != _ownerEmail) {
        return;
      }
      final diag = decoded['lastCaptureDiagnostics'];
      if (diag is Map) {
        final entry = CaptureDiagnostic.fromJson(diag['wearPush']);
        if (entry != null) {
          final held = _captureDiagnostics['wearPush'];
          if (held == null || entry.atMs > held.atMs) {
            _captureDiagnostics['wearPush'] = entry;
          }
        }
      }
      final floor = decoded['wearPushLastSent'];
      if (floor is Map) {
        final fd = floor['date'];
        final fs = floor['spikes'];
        if (fd is String && fs is num) {
          final heldDate = _wearPushSentDate;
          if (heldDate == null || fd.compareTo(heldDate) > 0) {
            _wearPushSentDate = fd;
            _wearPushSentSpikes = fs.toInt();
          }
        }
      }
    } catch (_) {
      // Best-effort merge; memory stands as it was.
    }
  }

  // ── Merges (merge-only, per-field, never-shrink) ───────────────

  /// Health Connect capture merge: a non-null incoming field
  /// overwrites the stored field; a null/absent incoming field
  /// NEVER erases a stored value; the stored date set NEVER
  /// shrinks. The zero rule is applied to incoming rows first.
  ///
  /// [obtainedAtMs] is when the incoming data was read from
  /// Health Connect (RESUME round 4): it stamps the value
  /// write-time of every (date, type) the landed rows carry, so
  /// a held value is protected against any disk value not
  /// proven newer than it (see [adoptFromDisk]). Every
  /// production caller supplies it; a merge without it leaves
  /// the changed values' provenance unknown.
  Future<HealthHistoryMergeResult> mergeRefresh(
      Iterable<DailyBiometrics> rows,
      {HealthHistoryStoreStamp? stamp,
      int? obtainedAtMs,
      DailyBiometrics Function(DailyBiometrics row,
              DailyBiometrics? current)?
          guardRow}) async {
    // Fresh rows land in memory at once, even while the account's
    // stored history is still coming back; [persist] waits for it.
    if (!_warmed) await warmFromDisk();
    // Session fence: a write pinned to a dead session is
    // dropped whole — no mutation, no persist.
    if (stamp != null && !stampIsCurrent(stamp)) {
      return HealthHistoryMergeResult.empty;
    }
    final result = _applyRefreshMerge(rows,
        obtainedAtMs: obtainedAtMs, guardRow: guardRow);
    if (result.daysTouched > 0) await persist();
    return result;
  }

  /// Applies one clean capture leg. Coverage may advance only after
  /// its rows have reached disk under the capture's pinned owner.
  Future<bool> mergeCaptureLeg(
    Iterable<DailyBiometrics> rows, {
    required HealthHistoryStoreStamp stamp,
    int? obtainedAtMs,
  }) async {
    await _ensureWarmed();
    if (!_warmed || !stampIsCurrent(stamp)) return false;
    if (rows.isEmpty) return true;
    _applyRefreshMerge(rows, obtainedAtMs: obtainedAtMs, trackUnchanged: true);
    // Even identical rows can still be awaiting a write, or have
    // survived a failed write in memory. Submit and await this snapshot.
    return await _persistSnapshot() && stampIsCurrent(stamp);
  }

  /// PACKAGE WSNAP (Dec 9, 2026): the memory half of
  /// [mergeRefresh], applied SYNCHRONOUSLY when the store is
  /// already warm, with the persist scheduled but never
  /// awaited - for paint-critical readers (the Weekly
  /// Snapshot) that must not gate their result on the
  /// whole-blob disk write, yet must still land the fresh
  /// rows in memory before they return. Returns false when
  /// the store is not warm (nothing applied); the caller
  /// then falls back to the async [mergeRefresh].
  bool applyRefreshMergeNow(Iterable<DailyBiometrics> rows,
      {HealthHistoryStoreStamp? stamp,
      int? obtainedAtMs,
      DailyBiometrics Function(DailyBiometrics row,
              DailyBiometrics? current)?
          guardRow}) {
    if (!_warmed) return false;
    // Session fence: a write pinned to a dead session is
    // dropped whole. Returns true (handled) — the caller must
    // NOT fall back to an async merge for a fenced write.
    if (stamp != null && !stampIsCurrent(stamp)) return true;
    final result = _applyRefreshMerge(rows,
        obtainedAtMs: obtainedAtMs, guardRow: guardRow);
    if (result.daysTouched > 0) {
      persist().then<void>((_) {}, onError: (Object e, StackTrace st) {});
    }
    return true;
  }

  HealthHistoryMergeResult _applyRefreshMerge(
      Iterable<DailyBiometrics> rows,
      {int? obtainedAtMs,
      bool trackUnchanged = false,
      DailyBiometrics Function(DailyBiometrics row,
              DailyBiometrics? current)?
          guardRow}) {
    // Keep the complete input of a submitted batch. A reading equal
    // to our cache may differ from the concurrent writer's value.
    final readings = <DailyBiometrics>[];
    var daysAdded = 0;
    var cellsFilled = 0;
    var daysTouched = 0;
    for (final raw in rows) {
      var incoming = raw.sanitized();
      // The guard runs HERE, at the mutation, against the
      // store's live rows — a caller-supplied finality guard
      // (VERA-FENCE round 2) sees the state as it is when
      // the write lands, not as it was when the reader
      // started.
      if (guardRow != null) {
        incoming = guardRow(incoming, _days[incoming.date]);
      }
      if (!incoming.hasAnyValue) continue;
      readings.add(incoming);
      final existing = _days[incoming.date];
      // Value write-times (RESUME round 4): a timed merge
      // stamps every type the LANDED row carries (after the
      // guard — a stripped field was not written); an untimed
      // merge clears the stamp of every type it changes.
      if (obtainedAtMs != null) {
        for (final t in _typesCarried(incoming)) {
          _stampObtained(incoming.date, t, obtainedAtMs);
        }
      }
      if (existing == null) {
        _days[incoming.date] = incoming;
        daysAdded++;
        daysTouched++;
        cellsFilled += _fieldCount(incoming);
        continue;
      }
      final merged = DailyBiometrics(
        date: incoming.date,
        restingHrBpm: incoming.restingHrBpm ?? existing.restingHrBpm,
        sleepMinutes: incoming.sleepMinutes ?? existing.sleepMinutes,
        deepSleepMinutes:
            incoming.deepSleepMinutes ?? existing.deepSleepMinutes,
        spikeCount: incoming.spikeCount ?? existing.spikeCount,
        caloriesKcal: incoming.caloriesKcal ?? existing.caloriesKcal,
        hrvRmssdMs: incoming.hrvRmssdMs ?? existing.hrvRmssdMs,
        hrvSdnnMs: incoming.hrvSdnnMs ?? existing.hrvSdnnMs,
        maxHrBpm: incoming.maxHrBpm ?? existing.maxHrBpm,
        maxHrAtMs: incoming.maxHrAtMs ?? existing.maxHrAtMs,
        minutesOver100: incoming.minutesOver100 ?? existing.minutesOver100,
        minutesOver120: incoming.minutesOver120 ?? existing.minutesOver120,
        spikeEvents: incoming.spikeEvents ?? existing.spikeEvents,
        // Score fields are NOT part of this merge's field set: the
        // existing day's scores are carried through untouched
        // (incoming rows carry none — see [DailyBiometrics.sanitized]).
        dailyScore: existing.dailyScore,
        scoreSleep: existing.scoreSleep,
        scoreHrv: existing.scoreHrv,
        scoreRestingHr: existing.scoreRestingHr,
      );
      final changed = _fieldCountChanged(existing, merged);
      if (changed > 0) {
        if (obtainedAtMs == null) {
          for (final t in _typesChanged(existing, merged)) {
            _setObtained(incoming.date, t, null);
          }
        }
        _days[incoming.date] = merged;
        cellsFilled += changed;
        daysTouched++;
      }
    }
    if (daysTouched > 0 || trackUnchanged || _diskOpsPending > 0) {
      for (final row in readings) {
        _pendingReadings.add((row: row, obtainedAtMs: obtainedAtMs));
      }
    }
    return HealthHistoryMergeResult(
        daysAdded: daysAdded,
        cellsFilled: cellsFilled,
        daysTouched: daysTouched);
  }

  /// Import merge: fills only fields that are currently null;
  /// existing stored values always win. The zero rule is applied
  /// to incoming rows first (a CSV "0" never fills anything).
  Future<HealthHistoryMergeResult> mergeFillGaps(
      Iterable<DailyBiometrics> rows) async {
    final generation = _ownerGeneration;
    await _ensureWarmed();
    const failed = HealthHistoryMergeResult(
        daysAdded: 0, cellsFilled: 0, daysTouched: 0, saved: false);
    if (!_warmed || generation != _ownerGeneration) return failed;
    var daysAdded = 0;
    var cellsFilled = 0;
    var daysTouched = 0;
    // Value write-times (RESUME round 4): a fill is stamped
    // with the store clock at the write — the import's data
    // carries no read time of its own, and the write itself is
    // the latest moment it can have been obtained.
    final fillAtMs = _nowMs();
    for (final raw in rows) {
      final incoming = raw.sanitized();
      if (!incoming.hasAnyValue) continue;
      final existing = _days[incoming.date];
      if (existing == null) {
        _days[incoming.date] = incoming;
        for (final t in _typesCarried(incoming)) {
          _stampObtained(incoming.date, t, fillAtMs);
        }
        daysAdded++;
        daysTouched++;
        cellsFilled += _fieldCount(incoming);
        continue;
      }
      final merged = DailyBiometrics(
        date: incoming.date,
        restingHrBpm: existing.restingHrBpm ?? incoming.restingHrBpm,
        sleepMinutes: existing.sleepMinutes ?? incoming.sleepMinutes,
        deepSleepMinutes:
            existing.deepSleepMinutes ?? incoming.deepSleepMinutes,
        spikeCount: existing.spikeCount ?? incoming.spikeCount,
        caloriesKcal: existing.caloriesKcal ?? incoming.caloriesKcal,
        hrvRmssdMs: existing.hrvRmssdMs ?? incoming.hrvRmssdMs,
        hrvSdnnMs: existing.hrvSdnnMs ?? incoming.hrvSdnnMs,
        maxHrBpm: existing.maxHrBpm ?? incoming.maxHrBpm,
        maxHrAtMs: existing.maxHrAtMs ?? incoming.maxHrAtMs,
        minutesOver100: existing.minutesOver100 ?? incoming.minutesOver100,
        minutesOver120: existing.minutesOver120 ?? incoming.minutesOver120,
        spikeEvents: existing.spikeEvents ?? incoming.spikeEvents,
        // Score fields are NOT part of this merge's field set: the
        // existing day's scores are carried through untouched
        // (incoming rows carry none — see [DailyBiometrics.sanitized]).
        dailyScore: existing.dailyScore,
        scoreSleep: existing.scoreSleep,
        scoreHrv: existing.scoreHrv,
        scoreRestingHr: existing.scoreRestingHr,
      );
      final changed = _fieldCountChanged(existing, merged);
      if (changed > 0) {
        for (final t in _typesChanged(existing, merged)) {
          _stampObtained(incoming.date, t, fillAtMs);
        }
        _days[incoming.date] = merged;
        cellsFilled += changed;
        daysTouched++;
      }
    }
    // A concurrent fill can make this look like a no-op before its
    // write has settled. Do not certify speculative values as saved.
    if (daysTouched > 0 || _diskOpsPending > 0 || _pendingReadings.isNotEmpty) {
      if (!await _persistSnapshot()) return failed;
    }
    return HealthHistoryMergeResult(
        daysAdded: daysAdded,
        cellsFilled: cellsFilled,
        daysTouched: daysTouched);
  }

  // ── Daily Score write paths ────────────────────────────────────
  //
  /// Writes the score fields on an existing day. With [allowScoreUpgrade],
  /// the engine can replace a legacy score or complete a two-leg score.
  /// The guard runs against the current row, including concurrent writes.
  /// The explicit refresh uses [replaceScore] instead.
  /// Returns true only after a successful commit.
  Future<bool> persistScore(
    String date, {
    required int dailyScore,
    int? scoreSleep,
    int? scoreHrv,
    int? scoreRestingHr,
    String? scoreSource,
    int? scoreComputedAt,
    int? scoreAlgorithmVersion,
    String? scoreHrvSeries,
    int? scorePullAtMs,
    bool scoreProvisional = false,
    bool allowScoreUpgrade = false,
  }) async {
    final generation = _ownerGeneration;
    await _ensureWarmed();
    if (!_warmed || generation != _ownerGeneration) return false;
    final existing = _days[date];
    if (existing == null) return false;
    if (allowScoreUpgrade) {
      final legs = dailyScoreLegCount(scoreSleep, scoreHrv, scoreRestingHr);
      if (legs < dailyScoreMinimumLegs ||
          (existing.hasMinimumScore && legs <= existing.scoreLegCount)) {
        return false;
      }
    } else if (existing.dailyScore != null) {
      return false;
    }
    _days[date] = existing.withScores(
      dailyScore: dailyScore,
      scoreSleep: scoreSleep,
      scoreHrv: scoreHrv,
      scoreRestingHr: scoreRestingHr,
    );
    // Score metadata (sync): recorded when the caller supplies
    // it (the engine always does). A caller that supplies none
    // leaves the day a legacy record — see [DailyScoreMeta].
    // The HRV series marker rides the same write: it describes
    // THIS score, so it is stamped with it and only with it.
    if (scoreSource != null && scoreComputedAt != null) {
      _scoreMeta[date] = DailyScoreMeta(
        source: scoreSource,
        computedAt: scoreComputedAt,
        algorithmVersion: scoreAlgorithmVersion ?? 1,
        hrvSeries: scoreHrvSeries,
        pulledAtMs: scorePullAtMs,
        provisional: scoreProvisional,
      );
    }
    return _persistSnapshot();
  }

  /// ⚠ USER-INITIATED REFRESH ONLY — the one score overwrite path.
  ///
  /// Replaces the four score fields on the stored day [date] with
  /// the values given (nulls included, exactly as [persistScore]
  /// writes them) and persists. Returns false if the day is absent
  /// or the replacement could not be committed.
  ///
  /// Founder direction (Oct 20, 2026): scores stay write-once for
  /// every automatic behavior, but the founder can tap Refresh on
  /// a day's detail screen to re-score THAT day from the data the
  /// store holds after a forced capture — the deliberate exception
  /// that lets him verify late-arriving HRV / resting HR / sleep
  /// actually lands. The Daily Score engine must NEVER call this
  /// method, and no capture, import, or background path may call
  /// it either: the only caller is the refresh orchestration
  /// (`DailyScoreRefresher`), invoked from the day detail's
  /// refresh button handler.
  Future<bool> replaceScore(
    String date, {
    required int dailyScore,
    int? scoreSleep,
    int? scoreHrv,
    int? scoreRestingHr,
    String? scoreSource,
    int? scoreComputedAt,
    int? scoreAlgorithmVersion,
    String? scoreHrvSeries,
    int? scorePullAtMs,
    bool scoreProvisional = false,
  }) async {
    final generation = _ownerGeneration;
    await _ensureWarmed();
    if (!_warmed || generation != _ownerGeneration) return false;
    final existing = _days[date];
    if (existing == null) return false;
    _days[date] = existing.withScores(
      dailyScore: dailyScore,
      scoreSleep: scoreSleep,
      scoreHrv: scoreHrv,
      scoreRestingHr: scoreRestingHr,
    );
    // Score metadata (sync) — F1 fix (Vera, Oct 28, 2026):
    // restamp UNCONDITIONALLY whenever the caller supplies
    // metadata, even when the recomputation yields the SAME
    // four score values. The local stamp is the comparison
    // operand of the hydration conflict rule in
    // [applyHydratedScores] (server wins iff server
    // manual_refresh && server.computedAt > local computedAt),
    // and the refresher passes ONE computedAt to both this
    // method and its queued sync payload — the sync layer's
    // invariant is that the payload stamp == the store
    // metadata stamp. Keeping the old stamp on an
    // unchanged-score refresh broke that invariant (local
    // still read auto @ T1 while the payload/server carried
    // manual_refresh @ T2), so a stale local stamp could
    // cause over-adoption of a server record in a
    // POST-fails/GET-succeeds window. Callers that supply
    // no metadata keep the previous behavior (no restamp).
    if (scoreSource != null && scoreComputedAt != null) {
      _scoreMeta[date] = DailyScoreMeta(
        source: scoreSource,
        computedAt: scoreComputedAt,
        algorithmVersion:
            scoreAlgorithmVersion ?? _scoreMeta[date]?.algorithmVersion ?? 1,
        // The marker describes the REPLACEMENT score, so it is
        // restamped with it (never carried over from the score
        // being replaced): the refresher passes the fresh
        // computation's series, null when its HRV component did
        // not contribute.
        hrvSeries: scoreHrvSeries,
        // Same restamp rule for the pull provenance (WATCH V2):
        // the stamp describes THIS computation's pull.
        pulledAtMs: scorePullAtMs,
        // A manual refresh score is final: the refresher passes
        // false (the default), so refreshing a provisional day
        // clears the flag by this restamp.
        provisional: scoreProvisional,
      );
    }
    return _persistSnapshot();
  }

  /// Scoped HRV clear (Daily Score morning fix, Dec 10, 2026):
  /// sets ONE HRV series field ([sdnn] selects `hrvSdnnMs`,
  /// otherwise `hrvRmssdMs`) to null — absent, never 0 — on
  /// exactly the given [dates], and persists. Every other field
  /// and date is untouched, and score fields are never touched.
  ///
  /// This is the becomes-empty half of the night-shaped HRV
  /// attribution migration: on a FULLY CLEAN HRV capture leg the
  /// leg re-derives its whole window from raw samples, and a
  /// window date whose samples all moved to a wake date derives
  /// no value — the never-shrink merge would keep its stale
  /// calendar-attributed value forever, double-counting the same
  /// samples in two days' values. The capture calls this ONLY
  /// for a fully clean leg of that series, with the leg's own
  /// window dates; no other caller and no non-clean read may
  /// clear. Ownership-fenced exactly like [mergeCaptureLeg]:
  /// a stale [stamp] clears nothing. Returns how many fields
  /// were actually cleared.
  Future<int> clearHrvFieldsForDates(
    Iterable<String> dates, {
    required bool sdnn,
    required HealthHistoryStoreStamp stamp,
  }) async {
    await _ensureWarmed();
    if (!_warmed || !stampIsCurrent(stamp)) return 0;
    var cleared = 0;
    for (final date in dates) {
      final existing = _days[date];
      if (existing == null) continue;
      if (sdnn ? existing.hrvSdnnMs == null : existing.hrvRmssdMs == null) {
        continue;
      }
      _days[date] = DailyBiometrics(
        date: existing.date,
        restingHrBpm: existing.restingHrBpm,
        sleepMinutes: existing.sleepMinutes,
        deepSleepMinutes: existing.deepSleepMinutes,
        spikeCount: existing.spikeCount,
        caloriesKcal: existing.caloriesKcal,
        hrvRmssdMs: sdnn ? existing.hrvRmssdMs : null,
        hrvSdnnMs: sdnn ? null : existing.hrvSdnnMs,
        maxHrBpm: existing.maxHrBpm,
        maxHrAtMs: existing.maxHrAtMs,
        minutesOver100: existing.minutesOver100,
        minutesOver120: existing.minutesOver120,
        spikeEvents: existing.spikeEvents,
        dailyScore: existing.dailyScore,
        scoreSleep: existing.scoreSleep,
        scoreHrv: existing.scoreHrv,
        scoreRestingHr: existing.scoreRestingHr,
      );
      cleared++;
    }
    if (cleared > 0) await persist();
    return cleared;
  }

  // ── Daily Score hydration (server sync) ────────────────────────
  //
  // The ONLY other score write path, used exclusively by
  // `DailyScoreSync.hydrate` to merge server records into this
  // store. The conflict rule is EXACTLY this (verbatim from the
  // sync spec, Oct 28, 2026):
  //
  //   * Local day missing a score → take the server record (fill).
  //   * Both present → take the server record ONLY IF
  //     server.source == 'manual_refresh' AND server.computedAt >
  //     local computedAt. In every other case the local record
  //     stands.
  //   * Hydration writes the persisted score + the three
  //     component subscores + source/computedAt/algorithmVersion
  //     metadata + the raw inputs (asleepMinutes → the row's
  //     sleep minutes, hrvMs → hrvRmssdMs or hrvSdnnMs per the
  //     record's series marker, restingHrBpm) ONLY into fields
  //     that are locally absent — it must NEVER overwrite
  //     a locally present biometric value (Health Connect is the
  //     source of truth for biometrics).
  //   * Hydration runs only against the store's bound owner; on
  //     owner mismatch it does nothing (the store's existing
  //     owner logic governs).
  //
  // A legacy local record (no [DailyScoreMeta]) has computedAt 0,
  // so a server manual_refresh with any computedAt wins over it.
  // The biometric fill applies in every case (fill-absent only);
  // score + metadata change only when the server record is taken.
  // Returns how many days changed in any way. Never throws (a
  // persist failure leaves memory updated, exactly as [persist]
  // behaves everywhere else in this store).

  Future<int> applyHydratedScores(List<HydratedScore> records) async {
    await _ensureWarmed();
    var changed = 0;
    // Value write-times (RESUME round 4): every biometric fill
    // below is stamped with the store clock at the write (see
    // [mergeFillGaps]); the score half changes no biometric
    // value and stamps nothing.
    final fillAtMs = _nowMs();
    void stampFills(DailyBiometrics? before, DailyBiometrics after) {
      for (final t in _typesChanged(before, after)) {
        _stampObtained(after.date, t, fillAtMs);
      }
    }

    for (final rec in records) {
      if (rec.date.isEmpty) continue;
      final existing = _days[rec.date];
      // Raw inputs, zero rule applied (≤ 0 = absent, never a fill).
      final fillSleep = (rec.asleepMinutes != null && rec.asleepMinutes! > 0)
          ? rec.asleepMinutes
          : null;
      final fillHrv =
          (rec.hrvMs != null && rec.hrvMs! > 0) ? rec.hrvMs : null;
      final fillRhr = (rec.restingHrBpm != null && rec.restingHrBpm! > 0)
          ? rec.restingHrBpm
          : null;

      // The HRV fill follows the record's series marker (sync
      // series marker package): the value lands ONLY in its own
      // series' field — an SDNN value in hrvRmssdMs would be
      // mislabeled AND would enter future RMSSD baseline pools.
      // A null marker routes to RMSSD, mirroring the sync
      // layer's effective-series rule (a value-carrying record
      // with no marker is an unmarked Android RMSSD record).
      // Fill-absent holds per field either way: a locally
      // present value in EITHER field is never overwritten.
      final fillIsSdnn = rec.hrvSeries == 'sdnn';
      DailyBiometrics withFills(DailyBiometrics base) => DailyBiometrics(
            date: base.date,
            restingHrBpm: base.restingHrBpm ?? fillRhr,
            sleepMinutes: base.sleepMinutes ?? fillSleep,
            deepSleepMinutes: base.deepSleepMinutes,
            spikeCount: base.spikeCount,
            caloriesKcal: base.caloriesKcal,
            hrvRmssdMs: base.hrvRmssdMs ?? (fillIsSdnn ? null : fillHrv),
            hrvSdnnMs: base.hrvSdnnMs ?? (fillIsSdnn ? fillHrv : null),
            // Spike summary fields are not part of the score
            // record: carried through untouched, exactly like
            // spikeCount above.
            maxHrBpm: base.maxHrBpm,
            maxHrAtMs: base.maxHrAtMs,
            minutesOver100: base.minutesOver100,
            minutesOver120: base.minutesOver120,
            spikeEvents: base.spikeEvents,
            dailyScore: base.dailyScore,
            scoreSleep: base.scoreSleep,
            scoreHrv: base.scoreHrv,
            scoreRestingHr: base.scoreRestingHr,
          );

      if (existing == null) {
        // Local day missing entirely → take the server record.
        final row = withFills(DailyBiometrics(date: rec.date)).withScores(
          dailyScore: rec.dailyScore,
          scoreSleep: rec.scoreSleep,
          scoreHrv: rec.scoreHrv,
          scoreRestingHr: rec.scoreRestingHr,
        );
        stampFills(null, row);
        _days[rec.date] = row;
        _scoreMeta[rec.date] = DailyScoreMeta(
          source: rec.source,
          computedAt: rec.computedAt,
          algorithmVersion: rec.algorithmVersion,
          hrvSeries: rec.hrvSeries,
        );
        changed++;
        continue;
      }

      final localComputedAt = _scoreMeta[rec.date]?.computedAt ?? 0;
      final takeServer = existing.dailyScore == null ||
          (rec.source == 'manual_refresh' &&
              rec.computedAt > localComputedAt);
      if (takeServer) {
        stampFills(existing, withFills(existing));
        _days[rec.date] = withFills(existing).withScores(
          dailyScore: rec.dailyScore,
          scoreSleep: rec.scoreSleep,
          scoreHrv: rec.scoreHrv,
          scoreRestingHr: rec.scoreRestingHr,
        );
        _scoreMeta[rec.date] = DailyScoreMeta(
          source: rec.source,
          computedAt: rec.computedAt,
          algorithmVersion: rec.algorithmVersion,
          hrvSeries: rec.hrvSeries,
        );
        changed++;
        continue;
      }

      // Local record stands (score + metadata untouched — the
      // meta HRV marker included, even though a biometric fill
      // may land below: the fill does not change which series
      // the STANDING local score used): fill
      // only locally absent biometrics from the server record.
      final filled = withFills(existing);
      if (filled != existing) {
        stampFills(existing, filled);
        _days[rec.date] = filled;
        changed++;
      }
    }
    if (changed > 0) await persist();
    return changed;
  }

  // NOTE: _fieldCount / _fieldCountChanged deliberately count the
  // biometric fields ONLY (hrvSdnnMs joined the set in chunk 4;
  // the five spike-summary fields joined in the MCP spike-data
  // package) — merges never gain or lose a day because of score
  // fields, and score writes go through [persistScore] /
  // [replaceScore], never through a merge.
  static int _fieldCount(DailyBiometrics d) =>
      (d.restingHrBpm != null ? 1 : 0) +
      (d.sleepMinutes != null ? 1 : 0) +
      (d.deepSleepMinutes != null ? 1 : 0) +
      (d.spikeCount != null ? 1 : 0) +
      (d.caloriesKcal != null ? 1 : 0) +
      (d.hrvRmssdMs != null ? 1 : 0) +
      (d.hrvSdnnMs != null ? 1 : 0) +
      (d.maxHrBpm != null ? 1 : 0) +
      (d.maxHrAtMs != null ? 1 : 0) +
      (d.minutesOver100 != null ? 1 : 0) +
      (d.minutesOver120 != null ? 1 : 0) +
      (d.spikeEvents != null ? 1 : 0);

  static int _fieldCountChanged(DailyBiometrics a, DailyBiometrics b) =>
      (a.restingHrBpm != b.restingHrBpm ? 1 : 0) +
      (a.sleepMinutes != b.sleepMinutes ? 1 : 0) +
      (a.deepSleepMinutes != b.deepSleepMinutes ? 1 : 0) +
      (a.spikeCount != b.spikeCount ? 1 : 0) +
      (a.caloriesKcal != b.caloriesKcal ? 1 : 0) +
      (a.hrvRmssdMs != b.hrvRmssdMs ? 1 : 0) +
      (a.hrvSdnnMs != b.hrvSdnnMs ? 1 : 0) +
      (a.maxHrBpm != b.maxHrBpm ? 1 : 0) +
      (a.maxHrAtMs != b.maxHrAtMs ? 1 : 0) +
      (a.minutesOver100 != b.minutesOver100 ? 1 : 0) +
      (a.minutesOver120 != b.minutesOver120 ? 1 : 0) +
      (listEquals(a.spikeEvents, b.spikeEvents) ? 0 : 1);

  // ── Query API (WS2 builds against exactly these names) ─────────

  /// Synchronous in-memory read of one day — NO warm, NO disk read
  /// (Heart store-first fix, Nov 24, 2026). Meaningful once the
  /// store is warmed (startup and every capture warm it); the Heart
  /// screen's first-frame seed uses it exactly like
  /// [warmedDayCount]: a surface that must paint immediately reads
  /// what memory already holds and warms async behind the paint.
  DailyBiometrics? peekDay(String date) => _days[date];

  /// One day's row, warming from disk first if needed. Null when
  /// the store holds no row for [date].
  Future<DailyBiometrics?> readDay(String date) async {
    await _ensureWarmed();
    return _days[date];
  }

  Future<Map<String, DailyBiometrics>> readAll() async {
    await _ensureWarmed();
    return _snapshotDays();
  }

  /// For derived caches that already captured an authenticated owner.
  /// Reject foreign or unverified rows without changing or deleting the
  /// backing history. An empty, successfully warmed store is safe to read.
  Future<Map<String, DailyBiometrics>?> readAllForOwner(String owner) async {
    await _ensureWarmed();
    if (!_warmed ||
        (_ownerEmail != owner && (_ownerEmail != null || _days.isNotEmpty))) {
      return null;
    }
    return _snapshotDays();
  }

  Map<String, DailyBiometrics> _snapshotDays() {
    final dates = _days.keys.toList()..sort();
    return {for (final d in dates) d: _days[d]!};
  }

  /// Inclusive range read, dates "YYYY-MM-DD" (lexicographic order
  /// is chronological for this format).
  Future<Map<String, DailyBiometrics>> readRange(
      String startDate, String endDate) async {
    await _ensureWarmed();
    final out = <String, DailyBiometrics>{};
    final dates = _days.keys.toList()..sort();
    for (final d in dates) {
      if (d.compareTo(startDate) >= 0 && d.compareTo(endDate) <= 0) {
        out[d] = _days[d]!;
      }
    }
    return out;
  }

  Future<int> dayCount() async {
    await _ensureWarmed();
    return _days.length;
  }

  Future<({String? earliest, String? latest})> coverage() async {
    await _ensureWarmed();
    if (_days.isEmpty) return (earliest: null, latest: null);
    final dates = _days.keys.toList()..sort();
    return (earliest: dates.first, latest: dates.last);
  }
}

/// The outcome of [HealthHistoryStore.adoptFromDisk] (RESUME
/// round 3, Dec 9, 2026).
class HistoryDiskAdoption {
  const HistoryDiskAdoption._({
    required this.accepted,
    required this.changed,
    required this.stamp,
    required this.diskRows,
    required this.memoryRows,
  });

  /// A rejected adoption: nothing changed, nothing certified.
  static const HistoryDiskAdoption rejected = HistoryDiskAdoption._(
    accepted: false,
    changed: false,
    stamp: null,
    diskRows: {},
    memoryRows: {},
  );

  /// True when the disk blob passed every gate (bounded read,
  /// owner, full validation, generation pin) and was applied.
  final bool accepted;

  /// True when memory changed.
  final bool changed;

  /// The ownership stamp the adoption was pinned to (null when
  /// rejected).
  final HealthHistoryStoreStamp? stamp;

  /// The disk rows the adoption read (sanitized), by date.
  final Map<String, DailyBiometrics> diskRows;

  /// Memory's rows right after the adoption, by date.
  final Map<String, DailyBiometrics> memoryRows;

  /// Whether the disk coverage mark for ([date], [type]) may be
  /// adopted: the adoption was accepted, [type] is a history
  /// coverage type, and right after the adoption memory held
  /// EXACTLY the disk row's values for every field of [type]
  /// (adopted, filled or already agreed — a day absent from
  /// both counts as agreeing). A pair whose disk value was
  /// refused is never certified.
  bool certifies(String date, String type) {
    if (!accepted) return false;
    if (!HealthHistoryStore.kResumeFieldTypes.containsKey(type)) return false;
    return HealthHistoryStore._typeAgrees(
        type, memoryRows[date], diskRows[date]);
  }
}

/// The resume stage's adoption chain (RESUME round 3, Dec 9,
/// 2026 — VERA-RESUME2 findings 1–3), in one place so the app
/// and the tests run the same order:
///
/// 1. Read the DISK coverage marks first, generation-pinned
///    ([HcCoverageStore.readMarksFromDisk]) — read BEFORE the
///    history blob because the capture persists a day's value
///    before it marks it, so every mark seen here has its value
///    (or a newer one) in the history read that follows.
/// 2. Adopt the history blob per field against those marks
///    ([HealthHistoryStore.adoptFromDisk]).
/// 3. Only when the history adoption was ACCEPTED and its pin
///    is still current, adopt the disk marks — and only for
///    the (day, type) pairs the history adoption certifies
///    ([HcCoverageStore.adoptMarks], itself generation-pinned).
///
/// Never throws. Each read is bounded at 2 s.
Future<ResumeDiskAdoption> adoptBackgroundCaptureFromDisk({
  required HealthHistoryStore history,
  required HcCoverageStore coverage,
}) async {
  try {
    final marks = await coverage.readMarksFromDisk();
    final adoption = await history.adoptFromDisk(
      diskMarkFor: marks?.markFor,
      localMarkFor: coverage.markFor,
    );
    var marksChanged = false;
    final pin = adoption.stamp;
    if (adoption.accepted &&
        marks != null &&
        pin != null &&
        history.stampIsCurrent(pin)) {
      marksChanged = coverage.adoptMarks(marks, certified: adoption.certifies);
    }
    return (
      historyAccepted: adoption.accepted,
      historyChanged: adoption.changed,
      marksChanged: marksChanged,
    );
  } catch (_) {
    return (historyAccepted: false, historyChanged: false, marksChanged: false);
  }
}

/// What [adoptBackgroundCaptureFromDisk] did.
typedef ResumeDiskAdoption = ({
  bool historyAccepted,
  bool historyChanged,
  bool marksChanged,
});
