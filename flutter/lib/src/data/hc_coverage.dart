/// Background Health Connect Sync (Dec 1, 2026, DESIGN §§1–2) —
/// per-day / per-type coverage watermarks and the pure due-days
/// computation shared by every capture door.
///
/// The discipline is Cusp's (CUSP-DESIGN.md), adapted to Tabs'
/// window-shaped Health Connect reads:
///
/// - A capture type is marked for a day ONLY when its read for
///   that day succeeded (the mark-read rule) AND either a valid
///   (non-zero, in-range) value came back for that day, or the
///   clean response carried nothing at all for it (explicit empty:
///   a failed read arrives as an error / partial code instead). A
///   day answered only with zero / invalid values is a failed read
///   of that day: it is not marked. A failed or partial read marks
///   NOTHING for its type — failure never advances a watermark, so
///   the day stays due and is retried.
/// - A (day, type) pair is DUE when it has no mark, when it is
///   today (today is always due, subject to the pass entry gates
///   — the app-open 30-minute freshness floor, the background
///   WorkManager cadence), or when it is a past day whose last
///   successful read landed < 24 h after that day's end and no
///   final read has landed since (the PAST_DAY_FINAL rule: one
///   final re-read ≥ 24 h after day end, then the day closes).
///
/// This file is PURE: no I/O, no platform, no clock of its own —
/// every function takes `now` explicitly so the due rule is
/// unit-testable in isolation (DESIGN §2: "shared, pure,
/// unit-tested"). Persistence lives in hc_coverage_store.dart;
/// the pass that consumes this lives in health_history_sync.dart.
library;

/// The capture legs that carry coverage, by their capture /
/// diagnostics names (DESIGN §1: "Types = the existing capture
/// legs — Bram maps to the real leg set").
///
/// - `workouts`: the WorkoutSyncService rich read (400-day
///   window).
/// - `restingHr`, `sleep`, `hrv`, `calories`, `spikeCounts`:
///   the five biometrics legs of `captureFromHealthConnect`
///   (`hrv` covers the platform-split leg: RMSSD on Android,
///   SDNN on iOS — one leg slot, one coverage type).
/// - `spikeSummary`: the additive raw-HR summary leg, tracked
///   separately because it succeeds/fails per 7-day chunk
///   independently of the counts read (its own diagnostics
///   entry, pre-existing).
const List<String> kHcCoverageTypes = [
  'workouts',
  'restingHr',
  'sleep',
  'hrv',
  'calories',
  'spikeCounts',
  'spikeSummary',
];

/// The PAST_DAY_FINAL horizon: a past day closes only once a
/// successful read for it has landed at or after day end + this.
const Duration kHcPastDayFinalAfter = Duration(hours: 24);

/// The widest capture window (workouts, 400 days). Coverage is
/// pruned beyond it (DESIGN §2: "Prune coverage older than the
/// widest window").
const int kHcWidestWindowDays = 400;

/// The full (backfill) window for a coverage type — the cap a
/// due-scoped read may grow to, and the sweep a first-ever pass
/// considers. Mirrors the capture's existing full windows
/// (DESIGN §2: "biometrics keep their existing capture
/// windows").
int hcCoverageFullWindowDays(String type) => switch (type) {
      'workouts' => 400,
      'restingHr' => 180,
      'calories' => 180,
      'sleep' => 90,
      'hrv' => 90,
      'spikeCounts' => 180,
      'spikeSummary' => 180,
      _ => 31,
    };

/// The due-sweep window for a type on THIS pass: how far back
/// due-ness is evaluated. This is the type's existing capture
/// window (DESIGN §2): the HRV and spike legs keep their
/// persisted backfill-flag windows (90/180 until the backfill
/// completes, 31 after; a deferred spike walk also sweeps 31),
/// every other type sweeps its full window.
int hcCoverageSweepDays(
  String type, {
  required bool hrvBackfillComplete,
  required bool spikeBackfillComplete,
  required bool spikeBackfillDeferred,
}) =>
    switch (type) {
      'hrv' => hrvBackfillComplete ? 31 : 90,
      'spikeCounts' || 'spikeSummary' =>
        (spikeBackfillComplete || spikeBackfillDeferred) ? 31 : 180,
      _ => hcCoverageFullWindowDays(type),
    };

/// "YYYY-MM-DD" for [d]'s calendar fields (the store's date
/// format; the caller passes local dates — `now` in production
/// is local time).
String hcDateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Local-midnight start of the calendar day named by [date]
/// ("YYYY-MM-DD"), in the same clock basis as [basis] (UTC iff
/// [basis] is UTC — test clocks are explicit about their basis;
/// production `now` is local). Null for a malformed date.
DateTime? _dayStart(String date, DateTime basis) {
  final parts = date.split('-');
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  return basis.isUtc ? DateTime.utc(y, m, d) : DateTime(y, m, d);
}

/// The epoch ms at which a successful read of [date] becomes
/// FINAL: the start of the next calendar day + 24 h (the
/// PAST_DAY_FINAL threshold). Null for a malformed date.
int? hcFinalThresholdMs(String date, DateTime basis) {
  final start = _dayStart(date, basis);
  if (start == null) return null;
  final next = basis.isUtc
      ? DateTime.utc(start.year, start.month, start.day + 1)
      : DateTime(start.year, start.month, start.day + 1);
  return next.millisecondsSinceEpoch + kHcPastDayFinalAfter.inMilliseconds;
}

/// The due rule for one (day, type) pair (DESIGN §2), given the
/// pair's coverage [markMs] (null = never successfully read):
///
/// - a future day is never due (it has not happened yet);
/// - today is ALWAYS due (subject to the pass entry gates,
///   which live in the pass, not here);
/// - a past day with no mark is due;
/// - a past day whose mark is at/after its final threshold is
///   CLOSED — not due, ever again;
/// - any other past day (marked, but only before its final
///   threshold) is due: it still owes its one final re-read.
bool hcIsDue({
  required String date,
  required int? markMs,
  required DateTime now,
}) {
  final today = hcDateStr(now);
  if (date.compareTo(today) > 0) return false;
  if (date == today) return true;
  if (markMs == null) return true;
  final threshold = hcFinalThresholdMs(date, now);
  if (threshold == null) return true; // malformed date: fail due
  return markMs < threshold;
}

/// Every due date for [type] inside its sweep window
/// ([sweepDays] ending today, inclusive), ascending. [marks] is
/// the coverage map (date → type → last successful read ms).
List<String> hcDueDays({
  required Map<String, Map<String, int>> marks,
  required String type,
  required DateTime now,
  required int sweepDays,
}) {
  final out = <String>[];
  for (var i = sweepDays - 1; i >= 0; i--) {
    // Calendar construction, not epoch subtraction: across a DST
    // spring-forward, `subtract(Duration(days: i))` lands at
    // 23:00 on the day before and skips the transition day
    // entirely (Vera C-V1). The constructor normalizes month/
    // year overflow and stays wall-clock correct.
    final date = hcDateStr(DateTime(now.year, now.month, now.day - i));
    if (hcIsDue(date: date, markMs: marks[date]?[type], now: now)) {
      out.add(date);
    }
  }
  return out;
}

/// The read-window size (in days, ending today) that covers
/// every date in [dueDays]: 0 when nothing is due, otherwise
/// today − oldest due date + 1. The pass reads with
/// max(legacy window, this span) capped at the type's full
/// window — the window-shaped HC APIs cannot address individual
/// days, so the span to the oldest due day is the scoping the
/// API allows (see health_history_sync.dart's pass doc).
int hcDueSpanDays({
  required List<String> dueDays,
  required DateTime now,
}) {
  if (dueDays.isEmpty) return 0;
  final oldest = _dayStart(dueDays.first, now);
  if (oldest == null) return 0;
  // Span in calendar days: difference on UTC-normalized calendar
  // copies, so a DST transition between the two dates cannot make
  // the span undercount by a day (Vera C-V1).
  final todayUtc = DateTime.utc(now.year, now.month, now.day);
  final oldestUtc = DateTime.utc(oldest.year, oldest.month, oldest.day);
  return todayUtc.difference(oldestUtc).inDays + 1;
}

/// How much deeper than its legacy window ONE routine pass may ask a
/// leg to read when its due days run further back than that.
///
/// Dec 23, 2026. Due-day scoping widens a leg's window to its oldest
/// due day so a leg that failed beside successful siblings re-reads
/// deep enough to retry those days. On a device where the read keeps
/// failing that turned into a trap: the days stayed due, so every pass
/// asked for the FULL window again, and the full window is the one
/// depth that had already proved too expensive to serve. The founder's
/// device reported `calories: due=180, read=0, failed=180` with
/// `READ_TIMEOUT` on every pass for days — the same 180-day read, the
/// same timeout, no day ever marked.
///
/// Stepping the widening works the backlog off instead: a clean read
/// marks the days it covered, which moves the oldest due day forward,
/// so the next pass reaches further back. A leg with no backlog is
/// untouched, and so is a first/forced capture, which still reads its
/// full backfill window.
const int kHcWidenStepDays = 30;

/// The window a routine pass reads for a leg: its legacy window,
/// widened to cover its oldest due day but by at most
/// [kHcWidenStepDays] in one pass, and capped at the type's full
/// window. Never narrower than the legacy window.
int hcScopedWindowDays({
  required int legacyWindow,
  required int dueSpan,
  required int fullWindow,
}) {
  final widened = dueSpan > legacyWindow ? dueSpan : legacyWindow;
  final stepCap = legacyWindow + kHcWidenStepDays;
  final stepped = widened > stepCap ? stepCap : widened;
  return stepped > fullWindow ? fullWindow : stepped;
}

/// The dates a successful read of [windowDays] (ending today,
/// inclusive) covered — the dates a clean leg success marks.
List<String> hcWindowDates({
  required int windowDays,
  required DateTime now,
}) {
  return [
    for (var i = windowDays - 1; i >= 0; i--)
      // Calendar construction (see hcDueDays): epoch subtraction
      // skips the DST spring-forward day.
      hcDateStr(DateTime(now.year, now.month, now.day - i)),
  ];
}

/// The oldest date coverage is retained for: today −
/// ([kHcWidestWindowDays] − 1). Anything older is pruned
/// (DESIGN §2).
String hcPruneFloor({required DateTime now}) {
  // Calendar construction (see hcDueDays): epoch subtraction
  // skips the DST spring-forward day.
  return hcDateStr(
      DateTime(now.year, now.month, now.day - (kHcWidestWindowDays - 1)));
}

/// Per-type counts for ONE due-days pass (DESIGN §5 diagnostics):
/// how many (day, type) pairs were due, how many of those were
/// successfully read, and how many of those failed (failed or
/// partial — a partial read marks nothing, so its due days are
/// un-read and counted failed here). Counts only — no health
/// values, no session content, no exception text (Juno ruling
/// §3.2).
///
/// HEART RIDER 3 (Dec 5, 2026, F3): [deferred] separates the
/// spike legs' budget deferrals from real failures — due days
/// the walk never STARTED because the pass budget stopped it.
/// Before this split, `failed = due − clean` counted every
/// unstarted day as a failure, so a healthy-but-backlogged pass
/// read as mass failure (the founder's due=24 read=11 failed=13,
/// at least half of it deferrals). For window-shaped legs that
/// either read their whole window or fail it, deferred stays 0.
/// Persisted records written before this field existed decode
/// with deferred 0 (backward-compatible).
class HcPassTypeCounts {
  final int due;
  final int read;
  final int failed;

  /// Due days never attempted because the pass budget stopped
  /// the walk before reaching them (HEART RIDER 3, F3). Always
  /// 0 for the window-shaped legs.
  final int deferred;

  const HcPassTypeCounts({
    required this.due,
    required this.read,
    required this.failed,
    this.deferred = 0,
  });

  static const zero = HcPassTypeCounts(due: 0, read: 0, failed: 0);

  Map<String, dynamic> toJson() =>
      {'due': due, 'read': read, 'failed': failed, 'deferred': deferred};

  static HcPassTypeCounts? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    int count(String key) {
      final v = raw[key];
      return v is num ? v.toInt() : 0;
    }

    return HcPassTypeCounts(
      due: count('due'),
      read: count('read'),
      failed: count('failed'),
      deferred: count('deferred'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HcPassTypeCounts &&
      other.due == due &&
      other.read == read &&
      other.failed == failed &&
      other.deferred == deferred;

  @override
  int get hashCode => Object.hash(due, read, failed, deferred);

  @override
  String toString() => 'HcPassTypeCounts(due=$due, read=$read, '
      'failed=$failed, deferred=$deferred)';
}

/// One completed due-days pass's diagnostics record (DESIGN §5):
/// the pass marker, when it ran, and the per-type counts. This
/// is the record persisted in the coverage store and surfaced on
/// the dev-gated diagnostics surfaces in the existing style
/// (counts / stages / codes only — Juno ruling §3.2). The marker
/// string is `HC_DUE_PASS` (DESIGN "Markers"): it names the pass
/// in logs and in this record, and — like `hc-coverage-v1` — it
/// is a binary/log marker only, never user-visible copy.
class HcPassDiagnostics {
  static const String marker = 'HC_DUE_PASS';

  final int atMs;
  final Map<String, HcPassTypeCounts> perType;

  const HcPassDiagnostics({required this.atMs, required this.perType});

  Map<String, dynamic> toJson() => {
        'marker': marker,
        'atMs': atMs,
        'perType': {
          for (final e in perType.entries) e.key: e.value.toJson(),
        },
      };

  static HcPassDiagnostics? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final at = raw['atMs'];
    if (at is! num) return null;
    final perType = <String, HcPassTypeCounts>{};
    final rawTypes = raw['perType'];
    if (rawTypes is Map) {
      for (final entry in rawTypes.entries) {
        final counts = HcPassTypeCounts.fromJson(entry.value);
        if (counts != null &&
            kHcCoverageTypes.contains(entry.key.toString())) {
          perType[entry.key.toString()] = counts;
        }
      }
    }
    return HcPassDiagnostics(atMs: at.toInt(), perType: perType);
  }

  @override
  String toString() => 'HcPassDiagnostics($marker @ $atMs, $perType)';
}
