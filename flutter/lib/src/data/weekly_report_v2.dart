/// Weekly Report v2 — the in-app mirror of the server report
/// (SPEC.md §5.6, package build-weekly-report-v2).
///
/// The app renders the page-1 snapshot sections (Verdict,
/// Scorecard, What changed, Notable days) plus Questions for Brad
/// and the Day by day grid from the SERVER's single
/// `computedMetrics` object (SPEC §1) carried in the
/// `/api/ai/report` response — it does NOT recompute any report
/// number on-device. Every printed number is the server builder's
/// `display` string, verbatim, so the app, the server PDF, and the
/// MCP report can never disagree (SPEC §1.2 / §1.4 invariant 2).
/// On-device aggregates in progress_report.dart no longer feed
/// report numbers for a v2 report; they remain for other features.
///
/// All reader-facing strings in this file are byte-exact per
/// JUNO-RULINGS-V2.md (16 rulings, FINAL, Nov 26, 2026) including
/// the P3 addendum (day-count normal cell form; BP single-reading
/// normal cell form) and the fix-round addendum (A.2 per-measure
/// verdict templates, A.4 tally agreement). The local fallback
/// builders for server-rendered strings are byte-aligned with
/// the server builder (reportV2.js) — Vera's Phase 2 app-review
/// fix round F-1–F-4: where a fallback cannot produce the ruled
/// form from the object's carried shape, the element is omitted
/// rather than manufactured. No improvised copy: where a ruled
/// template has slots, the slots are filled only from the
/// object's fields.
library;

// ── Ruled constants (Juno, byte-exact) ───────────────────────────

/// Ruling 16.1 section titles, in report order (page-1 mirror
/// renders the first four plus Questions and Day by day; Charts
/// and Appendix remain server-PDF surfaces in this package,
/// SPEC §5.6 — the PDF parity path renders their data lines).
/// Strips trailing parenthetical groups from a display
/// string ('57 (89-day avg)' → '57').
String stripTrailingParens(String display) {
  final s =
      display.replaceAll(RegExp(r'(\s*\([^()]*\))+\s*$'), '').trim();
  return s.isEmpty ? display : s;
}

/// Spec §4 cell cleanup, mirroring the server renderer's
/// cleanCellDisplay: scorecard cells print plain values —
/// trailing parentheticals move to the in-card footnotes.
/// Sleep keeps its form: duration + percent for period
/// cells, the need itself for His normal.
String cleanCellDisplay(
  ComputedScorecardRow row,
  ComputedCell cell, {
  required bool isNormal,
}) {
  if (row.key == 'sleepVsNeed') {
    if (isNormal) return stripTrailingParens(cell.display);
    final pct = cell.pct;
    if (pct != null) {
      final duration = cell.display.split(' (').first;
      return '$duration (${pct.round()}%)';
    }
  }
  return stripTrailingParens(cell.display);
}

/// Spec §4 improvement-line cleanup, mirroring the server
/// renderer's cleanImprovementDisplay: nested parentheticals
/// inside the '(his normal: …)' tail are stripped.
String cleanImprovementLine(String line) {
  final sep = line.indexOf(': ');
  final head = sep >= 0 ? line.substring(0, sep + 2) : '';
  final display = sep >= 0 ? line.substring(sep + 2) : line;
  final m =
      RegExp(r'^(.*?)\s*\(his normal:\s*(.*)\)$').firstMatch(display);
  if (m == null) return '$head${stripTrailingParens(display)}';
  return '$head${stripTrailingParens(m.group(1)!)} '
      '(his normal: ${stripTrailingParens(m.group(2)!)})';
}

const weeklyV2SectionTitles = <String>[
  'Verdict',
  'Scorecard',
  'What medication changed',
  'Notable days',
  'Questions for Brad',
  'Charts',
  'Day by day',
  'Appendix',
];

/// Ruling 1.4 disclaimer, verbatim, exactly once per report,
/// directly under the verdict block.
const weeklyV2Disclaimer =
    "This report is built from Tyson's self-tracked data in Tabs. "
    'It is not a diagnosis. A dash (—) means the value was not available.';

/// Ruling 15.2 default-window note, verbatim, directly under the
/// scorecard.
const weeklyV2NormalNote =
    'His normal is his trailing 30-day average before this week, '
    'unless a row says otherwise in its cell.';

/// Ruling 16.1 range-type label.
const weeklyV2RangeLabel = 'Weekly (7 Days)';

/// Ruling 2.1 scorecard column headers.
const weeklyV2ScorecardHeaders = <String>[
  'Metric',
  'This week',
  'Last week',
  'His normal',
  'Trend',
];

/// Ruling 13.2 + Ruling 10 grid legend, verbatim (two sentences in
/// one legend block).
const weeklyV2GridLegend =
    '— means nothing was logged for that day. '
    'n/a means the value is not in the source data for that day.\n'
    "Feeling is Tyson's Daily Summary check-in: a 1–5 rating of "
    'the day as a whole. It is not a rating of sleep.';

/// Long-term trends in-card footnote, verbatim (server
/// pdfReport.js prints the identical sentence; Vera app C3 /
/// Juno app R3 — the Dart object carries no such string, so the
/// renderers print this constant, exactly as the server renderer
/// composes its own renderer-side).
const weeklyV2LongTermNote =
    'Earlier figures cover the 90 days before the last 30 days; '
    'recent figures cover the last 30 days.';

/// Feeling gloss for the rollup grid's footnotes, verbatim (the
/// server prints gridRollup.legend, coverageNote, then the
/// payload's feelingGloss — reportV2.js FEELING_GLOSS).
const weeklyV2FeelingGloss =
    "Feeling is Tyson's Daily Summary check-in: a 1–5 rating of "
    'the day as a whole. It is not a rating of sleep.';

/// Ruling 6.3 no-changes cell, verbatim.
const weeklyV2NoChangesText = 'No medication changes this week.';

/// Ruling 8.1 questions framing line, verbatim.
const weeklyV2QuestionsForLine = 'For Brad Richards, PA-C.';

/// One scorecard row definition (Ruling 2.2): stable key, exact
/// label, exact better-when line, in ruled order.
class WeeklyScorecardRowDef {
  final String key;
  final String label;
  final String betterWhen;
  const WeeklyScorecardRowDef(this.key, this.label, this.betterWhen);
}

/// Ruling 2.2 rows 1–10, in order, none merged, none dropped.
const weeklyV2ScorecardRows = <WeeklyScorecardRowDef>[
  WeeklyScorecardRowDef('dailyScore', 'Daily Score (avg)', 'Better when: higher'),
  WeeklyScorecardRowDef('flareDays', 'Flare days', 'Better when: fewer'),
  WeeklyScorecardRowDef('headacheDays', 'Headache days', 'Better when: fewer'),
  WeeklyScorecardRowDef(
      'restingHr', 'Resting heart rate', 'Better when: lower'),
  WeeklyScorecardRowDef('hrv', 'HRV (RMSSD)', 'Better when: higher'),
  WeeklyScorecardRowDef(
      'sleepVsNeed', 'Sleep vs his need', 'Better when: higher (% of his need)'),
  WeeklyScorecardRowDef('minutesOver100', 'Minutes over 100 bpm (avg per day)',
      'Better when: lower'),
  WeeklyScorecardRowDef('minutesOver120', 'Minutes over 120 bpm (avg per day)',
      'Better when: lower'),
  WeeklyScorecardRowDef(
      'peakHr', 'Peak heart rate (weekly high)', 'Better when: lower'),
  WeeklyScorecardRowDef(
      'bloodPressure', 'Blood pressure', 'Better when: lower (both numbers)'),
];

/// Ruling 13.1 grid rows, in order: (object key, exact label).
/// Unified Report (Juno §3c): the `HR spikes (count)` row is
/// RETIRED at every range — the grid has 9 rows; minutes over
/// threshold and peak HR carry the HR story (minutes-first rule).
const weeklyV2GridRows = <(String, String)>[
  ('score', 'Daily Score'),
  ('flare', 'Flare'),
  ('headache', 'Headache'),
  ('palpitations', 'Palpitations'),
  ('feeling', 'Feeling (daily check-in, 1–5)'),
  ('minutesOver100', 'Minutes over 100 bpm'),
  ('peakHr', 'Peak HR'),
  ('pt', 'PT'),
  ('coldExposure', 'Cold exposure'),
];

/// Unified Report (Juno §3a): the weekly-rollup grid rows — the
/// server's `gridRollup` bucket cell keys mapped to the same row
/// labels as the daily grid (Daily Score key differs: the rollup
/// names it `dailyScore`).
const weeklyRollupGridRows = <(String, String)>[
  ('dailyScore', 'Daily Score'),
  ('flare', 'Flare'),
  ('headache', 'Headache'),
  ('palpitations', 'Palpitations'),
  ('feeling', 'Feeling (daily check-in, 1–5)'),
  ('minutesOver100', 'Minutes over 100 bpm'),
  ('peakHr', 'Peak HR'),
  ('pt', 'PT'),
  ('coldExposure', 'Cold exposure'),
];

/// Unified Report (Juno §4.2): the Patterns section's ruled
/// strings — title, intro line (prints in every non-failed
/// rendering), the empty line (layer ran, nothing stood out),
/// and the unavailable line (layer failed; the intro line does
/// NOT print in that rendering).
const patternsSectionTitle = 'Patterns and avenues';
const patternsIntroLine =
    'Each finding lists what changed, what it lines up with, and '
    'an avenue to discuss with the care team.';
const patternsEmptyLine =
    'No patterns stood out in the computed data for this period.';
const patternsUnavailableLine =
    'Patterns and avenues are unavailable in this report. '
    'The computed sections above are complete.';

// ── P3 cell-form helpers (Juno P3 addendum, FINAL) ───────────────
//
// These format the two His-normal cell forms Ruling 15.3 did not
// enumerate. They are FORMAT helpers for the server builder's
// values; the renderer below always prefers the server's own
// `display` string when one is carried (SPEC §1.4 invariant 2).

/// P3(a), confirmed byte-exact: a day-count row's His-normal cell
/// is the per-week rate over the 30-day window, one decimal
/// always, `days` plural at every value (including 1.0). The
/// Trend computation uses the unrounded rate (server-side).
String formatDayCountNormalCell(double daysPerWeek) =>
    '${daysPerWeek.toStringAsFixed(1)} days (30-day avg, per week)';

/// P3(b), as CORRECTED by the addendum: a BP His-normal cell with
/// n ≥ 2 readings is the plain mean; with exactly n = 1 it must
/// carry the single-reading form — the plain form for n = 1 is
/// rejected (it would mislabel a single reading as an average).
/// This governs the His normal cell ONLY; this-week / last-week
/// BP cells print plainly. No readings → the dash (Ruling 2.4).
String formatBpNormalCell({
  required int? systolic,
  required int? diastolic,
  required int readingCount,
  String? singleReadingShortDate,
}) {
  if (systolic == null || diastolic == null || readingCount == 0) {
    return '—';
  }
  if (readingCount == 1 && singleReadingShortDate != null) {
    return '$systolic/$diastolic mmHg (single reading, $singleReadingShortDate)';
  }
  return '$systolic/$diastolic mmHg';
}

// ── The computedMetrics model (SPEC §1.3) ────────────────────────

Map<String, dynamic>? _asMap(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

List<dynamic> _asList(Object? v) => v is List ? v : const [];

String _asString(Object? v) => v?.toString() ?? '';

/// Loose boolean read, mirroring the server's `looseBool`
/// (dailySummary.js precedent, ACCEPTANCE §1): booleans pass
/// through, the strings 'true'/'false' (any case) parse, numbers
/// are true when non-zero, everything else is null (absent).
bool? reportLooseBool(Object? v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final t = v.trim().toLowerCase();
    if (t == 'true') return true;
    if (t == 'false') return false;
  }
  return null;
}

/// Compact sleep duration (standing format rule): whole hours
/// and minutes with no padding or spaces — `7h6m`. Zero hours
/// prints minutes only (`45m`); zero minutes prints `7h0m`.
String formatSleepCompact(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return h == 0 ? '${m}m' : '${h}h${m}m';
}

/// One scorecard cell: the server's value + n + its `display`
/// string. Renderers print [display] verbatim and never re-round.
class ComputedCell {
  final Object? value;
  final int n;
  final String display;
  final String? statistic;
  final int? windowDays;

  /// The sleep row's percent-of-need, carried as a cell-level
  /// extra by the server builder (reportV2.js sleepCell); the
  /// verdict fallback's |Δ vs normal| for sleep is |pct − 100|
  /// (the server's verdictDelta rule).
  final double? pct;
  const ComputedCell(
      {this.value,
      this.n = 0,
      this.display = '—',
      this.statistic,
      this.windowDays,
      this.pct});

  factory ComputedCell.fromJson(Map<String, dynamic> j) => ComputedCell(
        value: j['value'],
        n: (j['n'] as num?)?.toInt() ?? 0,
        display: _asString(j['display']).isEmpty ? '—' : _asString(j['display']),
        statistic: j['statistic'] as String?,
        windowDays: (j['windowDays'] as num?)?.toInt(),
        pct: (j['pct'] as num?)?.toDouble(),
      );
}

/// One scorecard row (SPEC §1.3 row shape; reconciled against
/// Mason's landed server builder, reportV2.js: rows also carry a
/// server `label` and a `displayNormal` cell — the cell the His
/// normal column PRINTS, which for Daily Score is the 89-day
/// normalLong (decision D1) while `normal` keeps the 30-day value).
class ComputedScorecardRow {
  final String key;
  final String? serverLabel;
  final ComputedCell thisWeek;
  final ComputedCell lastWeek;
  final ComputedCell normal;
  final ComputedCell? displayNormalCell;
  final ComputedCell? normalLong;
  final String trend;
  const ComputedScorecardRow({
    required this.key,
    this.serverLabel,
    required this.thisWeek,
    required this.lastWeek,
    required this.normal,
    this.displayNormalCell,
    this.normalLong,
    required this.trend,
  });

  factory ComputedScorecardRow.fromJson(Map<String, dynamic> j) =>
      ComputedScorecardRow(
        key: _asString(j['key']),
        serverLabel: j['label'] as String?,
        // Unified objects name the cells thisPeriod/priorPeriod
        // (the shipped thisWeek/lastWeek keys ride as aliases to
        // the same cells); accept either, preferring the unified
        // names.
        thisWeek: ComputedCell.fromJson(
            _asMap(j['thisPeriod']) ?? _asMap(j['thisWeek']) ?? const {}),
        lastWeek: ComputedCell.fromJson(
            _asMap(j['priorPeriod']) ?? _asMap(j['lastWeek']) ?? const {}),
        normal: ComputedCell.fromJson(_asMap(j['normal']) ?? const {}),
        displayNormalCell: _asMap(j['displayNormal']) == null
            ? null
            : ComputedCell.fromJson(_asMap(j['displayNormal'])!),
        normalLong: _asMap(j['normalLong']) == null
            ? null
            : ComputedCell.fromJson(_asMap(j['normalLong'])!),
        trend: _asString(j['trend']),
      );

  /// Unified names for the period / prior-period cells (the
  /// fields keep their shipped names; these are the same cells).
  ComputedCell get period => thisWeek;
  ComputedCell get prior => lastWeek;

  WeeklyScorecardRowDef? get def {
    for (final d in weeklyV2ScorecardRows) {
      if (d.key == key) return d;
    }
    return null;
  }

  String get label => serverLabel ?? def?.label ?? key;
  String get betterWhen => def?.betterWhen ?? '';

  /// The His-normal cell as printed: the server's displayNormal
  /// when carried, else the normal cell.
  ComputedCell get displayNormal => displayNormalCell ?? normal;
}

/// One medication change (SPEC §1.3 medChanges entry shape).
class ComputedMedChange {
  final String drugKey;
  final String drugName;
  final String kind; // doseChange|frequencyChange|start|stop
  final String fromDose;
  final String toDose;
  final String fromFrequency;
  final String toFrequency;
  final String changeDate; // yyyy-MM-dd or month-precision string
  final String? display; // server-rendered phrase, when carried

  /// Mason's server builder names the pre-rendered phrase
  /// `phrasing` (reportV2.js changePhrasing) — preferred verbatim
  /// over the local template fill.
  final String? phrasing;

  /// Whether this change pairs a stop record with a start record
  /// for the same drug (reportV2.js buildMedChanges `paired`).
  /// MC-5 ranks PAIRED dose changes first (Vera F-3).
  final bool paired;

  /// The change event's recorded-at timestamp (server
  /// `recordedAt`); MC-5's tie-break is earliest recorded first.
  final int recordedAt;
  const ComputedMedChange({
    this.drugKey = '',
    this.drugName = '',
    this.kind = '',
    this.fromDose = '',
    this.toDose = '',
    this.fromFrequency = '',
    this.toFrequency = '',
    this.changeDate = '',
    this.display,
    this.phrasing,
    this.paired = false,
    this.recordedAt = 0,
  });

  factory ComputedMedChange.fromJson(Map<String, dynamic> j) =>
      ComputedMedChange(
        drugKey: _asString(j['drugKey']),
        drugName: _asString(j['drugName']),
        kind: _asString(j['kind']),
        fromDose: _asString(j['fromDose']),
        toDose: _asString(j['toDose']),
        fromFrequency: _asString(j['fromFrequency']),
        toFrequency: _asString(j['toFrequency']),
        changeDate: _asString(j['changeDate']),
        display: j['display'] as String?,
        phrasing: j['phrasing'] as String?,
        paired: j['paired'] == true,
        recordedAt: (j['recordedAt'] as num?)?.toInt() ?? 0,
      );
}

/// Ruling 6.2's table form for a dose: dose + space + unit
/// (`50mg` → `50 mg`), exactly the server's `doseWithSpace`
/// (reportV2.js). A dose with no unit letters is unchanged.
String doseWithSpace(String dose) {
  final t = dose.trim();
  return t.replaceFirstMapped(
    RegExp(r'^(\d+(?:\.\d+)?)\s*([a-zA-Z]+.*)$'),
    (m) => '${m[1]} ${m[2]}',
  );
}

/// Ruling 6.2 change phrasing for one change — byte-aligned with
/// the server's `changePhrasing` (reportV2.js), Vera F-3. A
/// server-carried [ComputedMedChange.display] /
/// [ComputedMedChange.phrasing] wins verbatim; the fallback fill
/// applies [doseWithSpace] to every dose slot and prints
/// `frequency not recorded` for an empty frequency side (Ruling
/// 3's recorded-frequency discipline).
String medChangePhrase(ComputedMedChange c) {
  if (c.display != null && c.display!.isNotEmpty) return c.display!;
  if (c.phrasing != null && c.phrasing!.isNotEmpty) return c.phrasing!;
  switch (c.kind) {
    case 'doseChange':
      final increased = _doseNumber(c.toDose) >= _doseNumber(c.fromDose);
      return '${c.drugName}: dose ${increased ? 'increased' : 'decreased'}, '
          '${doseWithSpace(c.fromDose)} → ${doseWithSpace(c.toDose)}';
    case 'frequencyChange':
      final from = c.fromFrequency.isEmpty
          ? 'frequency not recorded'
          : c.fromFrequency;
      final to =
          c.toFrequency.isEmpty ? 'frequency not recorded' : c.toFrequency;
      return '${c.drugName}: frequency changed, $from → $to';
    case 'stop':
      return '${'${c.drugName} ${doseWithSpace(c.fromDose.isNotEmpty ? c.fromDose : c.toDose)}'.trim()}: stopped';
    case 'start':
    default:
      // The server's fallthrough: any non-dose/frequency/stop
      // kind phrases as a start, from the to-dose only.
      return '${'${c.drugName} ${doseWithSpace(c.toDose)}'.trim()}: started';
  }
}

double _doseNumber(String dose) =>
    double.tryParse(RegExp(r'[0-9]+(?:\.[0-9]+)?').firstMatch(dose)?.group(0) ?? '') ??
    0;

/// MC-5 precedence for the single "Most recent change" line,
/// exactly the server's ranking (reportV2.js buildMedChanges,
/// Vera F-3): a PAIRED dose change ranks first, then any
/// dose/frequency change, then start, then stop; ties break by
/// earliest recordedAt, then list order (SPEC §3.2 MC-5).
ComputedMedChange? selectLatestPriorChange(List<ComputedMedChange> latestPrior) {
  if (latestPrior.isEmpty) return null;
  int rank(ComputedMedChange c) {
    if (c.kind == 'doseChange' && c.paired) return 0;
    if (c.kind == 'doseChange' || c.kind == 'frequencyChange') return 1;
    if (c.kind == 'start') return 2;
    return 3;
  }

  var best = latestPrior.first;
  for (final c in latestPrior.skip(1)) {
    final r = rank(c);
    final br = rank(best);
    if (r < br || (r == br && c.recordedAt < best.recordedAt)) best = c;
  }
  return best;
}

/// One current-medication appendix entry (SPEC §1.3): name/dose
/// exactly as recorded; frequency verbatim or ABSENT — never
/// inferred (Ruling 7.4: ivabradine prints dose with no frequency
/// segment when the record's frequency is blank).
///
/// Designed-report package (ACCEPTANCE §1): the entry now also
/// carries [isPresent] and [endDate] (plus the deleted/archived
/// flags and [updatedAt]) so the app can apply the SAME
/// current-medications filter the server applies at emit —
/// protecting device-cached payloads generated before the server
/// fix from printing discontinued medications as current.
class ComputedMedication {
  final String name;
  final String dose;
  final String frequency;
  final bool? isPresent;
  final String endDate;
  final String startDate;
  final bool isDeleted;
  final bool isArchived;
  final int updatedAt;
  const ComputedMedication({
    required this.name,
    required this.dose,
    required this.frequency,
    this.isPresent,
    this.endDate = '',
    this.startDate = '',
    this.isDeleted = false,
    this.isArchived = false,
    this.updatedAt = 0,
  });

  factory ComputedMedication.fromJson(Map<String, dynamic> j) =>
      ComputedMedication(
        name: _asString(j['name']),
        dose: _asString(j['dose']),
        frequency: _asString(j['frequency']),
        isPresent: reportLooseBool(j['isPresent']),
        endDate: _asString(j['endDate']),
        startDate: _asString(j['startDate']),
        isDeleted: reportLooseBool(j['isDeleted']) == true ||
            reportLooseBool(j['deleted']) == true,
        isArchived: reportLooseBool(j['isArchived']) == true ||
            reportLooseBool(j['archived']) == true,
        updatedAt: (j['updatedAt'] as num?)?.toInt() ??
            DateTime.tryParse(_asString(j['updatedAt']))
                    ?.millisecondsSinceEpoch ??
            0,
      );

  /// The appendix list line: the ONE ruled current-med form,
  /// identical to [designedLine] — `Name dose · frequency`, blank
  /// frequency prints nothing extra (Juno delta ruling, Dec 1,
  /// 2026: the appendix paren form `(frequency)` is retired, so
  /// every current-med list — Patient summary, Med analysis top
  /// list, Appendix — prints the same A2 form on every surface).
  String get listLine => designedLine;

  /// The designed-report line: `Name dose · frequency` — the
  /// frequency prints EXACTLY as stored; a blank frequency prints
  /// nothing extra (no separator, no placeholder).
  String get designedLine => frequency.trim().isEmpty
      ? '$name $dose'.trim()
      : '${'$name $dose'.trim()} · ${frequency.trim()}';

  /// The Medication analysis header form (mock p4): `Name dose
  /// (frequency)` with the frequency's first letter lowered —
  /// `Ivabradine 7.5mg (twice daily)`; a blank frequency prints
  /// the bare `Name dose`.
  String get parenLine {
    final head = '$name $dose'.trim();
    final f = frequency.trim();
    if (f.isEmpty) return head;
    return '$head (${f[0].toLowerCase()}${f.substring(1)})';
  }

  /// The Medication ANALYSIS section's paren form (Juno app
  /// R4f): same shape as [parenLine] but with the dose spaced
  /// (`Ivabradine 7.5 mg (twice daily)`), matching the server's
  /// analysis list, which applies doseWithSpace there only.
  String get analysisParenLine {
    final head = '$name ${doseWithSpace(dose)}'.trim();
    final f = frequency.trim();
    if (f.isEmpty) return head;
    return '$head (${f[0].toLowerCase()}${f.substring(1)})';
  }

  /// Whether this entry is a CURRENT medication at [asOf]
  /// (ACCEPTANCE §1 semantics, the dailySummary.js precedent):
  /// deleted/archived entries are out; `isPresent == false` is
  /// out; a past [endDate] is out regardless; when [isPresent]
  /// is absent, a non-empty endDate other than 'present' that
  /// has passed is out.
  bool isCurrentAt(DateTime asOf) {
    if (isDeleted || isArchived) return false;
    if (isPresent == false) return false;
    final end = endDate.trim();
    if (end.isNotEmpty && end.toLowerCase() != 'present') {
      final endDay = parseMedEndDate(end);
      if (endDay != null) {
        final endDateOnly = DateTime(endDay.year, endDay.month, endDay.day);
        final asOfDay = DateTime(asOf.year, asOf.month, asOf.day);
        if (endDateOnly.isBefore(asOfDay)) return false;
      } else if (isPresent == null) {
        return false;
      }
    }
    return true;
  }
}

/// Parses a medication endDate in any shape production carries:
/// ISO (`2026-11-16`), or the display form (`Nov 16, 2026` —
/// Mason's server lane confirmed production rows carry display
/// dates). 'present' and empty are handled by the caller as
/// no-end; an unparseable value returns null.
DateTime? parseMedEndDate(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return null;
  final iso = DateTime.tryParse(t);
  if (iso != null) return iso;
  final m = RegExp(r'^([A-Za-z]+)\.?\s+(\d{1,2}),\s*(\d{4})$').firstMatch(t);
  if (m == null) return null;
  final name = m.group(1)!.toLowerCase();
  var month = _monthShort.indexWhere((e) => e.toLowerCase() == name) + 1;
  if (month == 0) {
    month = _monthFull.indexWhere((e) => e.toLowerCase() == name) + 1;
  }
  if (month == 0) return null;
  return DateTime(int.parse(m.group(3)!), month, int.parse(m.group(2)!));
}

/// The dedupe key, mirroring the server's medDedupeKey
/// (reportV2.js) EXACTLY (Vera C8): the name is trimmed,
/// lower-cased, and its internal whitespace collapsed; the dose
/// is trimmed, lower-cased, stripped of ALL spaces ('10mg' and
/// '10 mg' collide), and a leading decimal point gains its zero
/// ('.05' and '0.05' collide — the server's /^(\d*\.)/ → '0.'
/// rewrite, mirrored verbatim).
String _medDedupeKey(String name, String dose) {
  final n = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  final d = dose
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), '')
      .replaceFirst(RegExp(r'^\d*\.'), '0.');
  return '$n|$d';
}

/// The ACCEPTANCE §1 current-medications filter, applied to a
/// parsed list: drops non-current entries (see
/// [ComputedMedication.isCurrentAt]), then collapses same-drug
/// duplicates (name+dose, normalized) keeping the entry with the
/// latest [ComputedMedication.updatedAt]. Survivors keep their
/// original list order.
List<ComputedMedication> filterCurrentMedications(
  List<ComputedMedication> meds, {
  DateTime? asOf,
}) {
  final now = asOf ?? DateTime.now();
  final survivors = [for (final m in meds) if (m.isCurrentAt(now)) m];
  final bestByKey = <String, int>{};
  for (var i = 0; i < survivors.length; i++) {
    final m = survivors[i];
    final key = _medDedupeKey(m.name, m.dose);
    final prev = bestByKey[key];
    if (prev == null || m.updatedAt >= survivors[prev].updatedAt) {
      bestByKey[key] = i;
    }
  }
  final keep = bestByKey.values.toSet();
  return [
    for (var i = 0; i < survivors.length; i++)
      if (keep.contains(i)) survivors[i],
  ];
}

/// One notable day (SPEC §1.3): date, selecting slots, grid facts.
class ComputedNotableDay {
  final String date; // yyyy-MM-dd
  final List<String> slots;
  final Map<String, dynamic> facts;
  final String? display; // server-rendered line, when carried
  const ComputedNotableDay(
      {required this.date, this.slots = const [], this.facts = const {}, this.display});

  factory ComputedNotableDay.fromJson(Map<String, dynamic> j) =>
      ComputedNotableDay(
        date: _asString(j['date']),
        slots: [for (final s in _asList(j['slots'])) _asString(s)],
        facts: _asMap(j['facts']) ?? const {},
        display: j['display'] as String?,
      );

  /// Ruling 13.3 line: `[Short date] — [fact]; [fact]; … .` Facts
  /// in the ruled fixed order, only those the day carries. A
  /// server-carried [display] line wins verbatim.
  String get line {
    if (display != null && display!.isNotEmpty) return display!;
    final parts = <String>[];
    final f = facts;
    if (f['score'] != null) parts.add('score ${_numText(f['score'])}');
    if (f['minutesOver100'] != null) {
      parts.add('${_numText(f['minutesOver100'])} min over 100 bpm');
    }
    if (f['minutesOver120'] != null) {
      parts.add('${_numText(f['minutesOver120'])} min over 120 bpm');
    }
    if (f['peakHr'] != null) parts.add('peak HR ${_numText(f['peakHr'])} bpm');
    if (f['hrv'] != null) parts.add('HRV ${_numText(f['hrv'])} ms');
    if (f['rhr'] != null) {
      parts.add('resting HR ${_numText(f['rhr'])} bpm');
    }
    final palp = f['palpitationsText'];
    if (palp is String && palp.isNotEmpty) {
      // The server object carries the day's palpitations entry
      // text; the ruled symptom fact form (mirroring the server
      // renderer's notableDayLine) is `strong palpitations
      // logged` / `palpitations logged`.
      parts.add(RegExp(r'strong', caseSensitive: false).hasMatch(palp)
          ? 'strong palpitations logged'
          : 'palpitations logged');
    }
    return '${shortDateLabel(date)} — ${parts.join('; ')}.';
  }

  /// The designed surfaces' entry head score (mock p4): `Score
  /// 40`, printed at the entry's right on the date line; null
  /// when the day carries no score.
  String? get scoreText =>
      facts['score'] == null ? null : 'Score ${_numText(facts['score'])}';

  /// The designed surfaces' stats prose (mock p4): ONE wrapped
  /// line of ` · `-separated stats in the SERVER's exact stat
  /// set (pdfReport.js statsOf) — minutes over 100, minutes
  /// over 120, Peak HR, HRV, Resting HR, plus the palpitations
  /// note when logged. Sleep is deliberately NOT in the stat
  /// line (fix round: the app previously added a Sleep value
  /// the server set omits).
  String get statsProse {
    final f = facts;
    final parts = <String>[];
    if (f['minutesOver100'] != null) {
      parts.add('${_numText(f['minutesOver100'])} min over 100');
    }
    if (f['minutesOver120'] != null) {
      parts.add('${_numText(f['minutesOver120'])} min over 120');
    }
    if (f['peakHr'] != null) parts.add('Peak HR ${_numText(f['peakHr'])}');
    if (f['hrv'] != null) parts.add('HRV ${_numText(f['hrv'])}');
    if (f['rhr'] != null) parts.add('Resting HR ${_numText(f['rhr'])}');
    final palp = f['palpitationsText'];
    if (palp is String && palp.isNotEmpty) {
      parts.add('Palpitations logged');
    }
    return parts.join(' · ');
  }
}

String _numText(Object? v) {
  if (v is num && v == v.roundToDouble()) return v.toInt().toString();
  return v?.toString() ?? '';
}

const _monthShort = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
const _monthFull = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July',
  'August', 'September', 'October', 'November', 'December',
];

/// `Nov 17` from `2026-11-17` (input returned unchanged when it is
/// not an ISO date — month-precision dates render as recorded).
String shortDateLabel(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null || !iso.contains('-')) return iso;
  return '${_monthShort[d.month - 1]} ${d.day}';
}

/// Strips the legacy `Tyson · ` patient prefix from a snapshot
/// title (re-furniture spec: the title block is unprefixed).
String stripPatientPrefix(String title) =>
    title.startsWith('Tyson · ') ? title.substring('Tyson · '.length) : title;

/// `November 11, 2026` from `2026-11-11` (Ruling 6.3 full form).
String fullDateLabel(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null || !iso.contains('-')) return iso;
  return '${_monthFull[d.month - 1]} ${d.day}, ${d.year}';
}

/// One day-by-day grid cell (SPEC §1.3): the two non-value states
/// are DISTINCT (Ruling 13.2).
class ComputedGridCell {
  final String state; // value|noneLogged|noSource
  final Object? value;
  const ComputedGridCell({this.state = 'noneLogged', this.value});

  factory ComputedGridCell.fromJson(Object? j) {
    if (j is Map) {
      final m = j.cast<String, dynamic>();
      return ComputedGridCell(
          state: _asString(m['state']).isEmpty
              ? 'noneLogged'
              : _asString(m['state']),
          value: m['value']);
    }
    if (j == null) return const ComputedGridCell();
    return ComputedGridCell(state: 'value', value: j);
  }
}

/// One grid day: date plus the row-keyed cells.
class ComputedGridDay {
  final String date;
  final Map<String, ComputedGridCell> cells;
  const ComputedGridDay({required this.date, required this.cells});

  factory ComputedGridDay.fromJson(Map<String, dynamic> j) {
    final cells = <String, ComputedGridCell>{};
    for (final (key, _) in weeklyV2GridRows) {
      if (j.containsKey(key)) cells[key] = ComputedGridCell.fromJson(j[key]);
    }
    return ComputedGridDay(date: _asString(j['date']), cells: cells);
  }
}

/// Grid cell text for one row (Ruling 13.1 vocabulary): symptom
/// rows print `Yes`, behavior rows `Done`, numeric rows the value;
/// `—` = nothing logged, `n/a` = not in the source data.
String gridCellText(String rowKey, ComputedGridCell cell) {
  if (cell.state == 'noSource') return 'n/a';
  if (cell.state != 'value' || cell.value == null) return '—';
  final v = cell.value;
  if (v is bool) {
    if (!v) return '—';
    return (rowKey == 'pt' || rowKey == 'coldExposure') ? 'Done' : 'Yes';
  }
  return _numText(v);
}

/// `[rangeShort]` for an ISO start/end pair (Juno Slot
/// Glossary): same month `Nov 16–22, 2026`, same year
/// `Nov 30–Dec 6, 2026`, cross-year `Dec 28, 2026–Jan 3, 2027`.
/// En dash, no spaces around it. Non-ISO input renders as the
/// raw pair.
String rangeShortLabel(String startIso, String endIso) {
  final s = DateTime.tryParse(startIso);
  final e = DateTime.tryParse(endIso);
  if (s == null || e == null) return '$startIso–$endIso';
  if (s.year == e.year && s.month == e.month) {
    return '${_monthShort[s.month - 1]} ${s.day}–${e.day}, ${e.year}';
  }
  if (s.year == e.year) {
    return '${_monthShort[s.month - 1]} ${s.day}–'
        '${_monthShort[e.month - 1]} ${e.day}, ${e.year}';
  }
  return '${_monthShort[s.month - 1]} ${s.day}, ${s.year}–'
      '${_monthShort[e.month - 1]} ${e.day}, ${e.year}';
}

/// One question anchor (SPEC §1.3): kind + the exact values its
/// ruled question shape must cite.
class ComputedQuestionAnchor {
  final String kind;
  final String? scorecardKey;
  final String? date;
  final Map<String, dynamic> values;
  final String? text; // server-rendered question, when carried

  /// Unified range context for the local fallback templates
  /// (Juno §1.12): the report's inclusive day count and its
  /// `[rangeShort]` label. Set by [ComputedMetrics.tryParse];
  /// the shipped 7-day defaults keep legacy objects byte-exact.
  final int rangeDays;
  final String rangeShort;
  final bool isAllTime;
  const ComputedQuestionAnchor({
    required this.kind,
    this.scorecardKey,
    this.date,
    this.values = const {},
    this.text,
    this.rangeDays = 7,
    this.rangeShort = '',
    this.isAllTime = false,
  });

  ComputedQuestionAnchor withRangeContext(int days, String short,
          {bool allTime = false}) =>
      ComputedQuestionAnchor(
        kind: kind,
        scorecardKey: scorecardKey,
        date: date,
        values: values,
        text: text,
        rangeDays: days,
        rangeShort: short,
        isAllTime: allTime,
      );

  factory ComputedQuestionAnchor.fromJson(Map<String, dynamic> j) =>
      ComputedQuestionAnchor(
        kind: _asString(j['kind']),
        scorecardKey: j['scorecardKey'] as String?,
        date: j['date'] as String?,
        values: _asMap(j['values']) ?? const {},
        text: j['text'] as String?,
      );

  /// The question rendered through its Ruling 8/9.3 shape. A
  /// server-carried [text] wins verbatim. Candidate frequencies
  /// appear ONLY inside the blank-frequency question, as a
  /// question (Ruling 8.3) — never as a stated fact anywhere.
  String get question {
    if (text != null && text!.isNotEmpty) return text!;
    final v = values;
    String s(String k) => _asString(v[k]);
    switch (kind) {
      case 'blankFrequency':
        final base = 'Can you confirm how often Tyson should take '
            '${s('drugName')} ${s('dose')}? His medication record '
            'lists the dose with no frequency.';
        final candidate = s('candidateFrequency');
        return candidate.isEmpty ? base : '$base Is it $candidate?';
      case 'motsCStatus':
        final dose = s('dose');
        return 'Tyson is taking ${s('itemName')}'
            '${dose.isEmpty ? '' : ' $dose'}. It appears in his '
            'current medications and supplements with no prescriber '
            'recorded. Do you approve of him taking it, and should '
            'it stay on his list?';
      case 'medChangeDelta':
        // Juno §1.12 anchor 2: R7 keeps `In the week of …`; every
        // other range uses `In [rangeShort], …`.
        final inPhrase = rangeDays == 7
            ? 'In the week of ${s('rangeLabel')}'
            : 'In ${rangeShort.isNotEmpty ? rangeShort : s('rangeLabel')}';
        return '${s('drugName')} was ${s('direction')} from '
            '${s('fromDose')} to ${s('toDose')} on '
            '${fullDateLabel(s('changeDate'))}. $inPhrase, his '
            '${s('metricLabel')} averaged '
            '${s('value')}, against his normal of ${s('normal')}. '
            'Is any change needed, or should this dose continue?';
      case 'extremeDay':
        // Vera F-4: the server's extreme-day anchor carries NO
        // symptom slot — its values are {minutesOver100, peakHr}
        // only, and the symptom lives in the anchor's rendered
        // text and in the matching notable day's
        // facts.palpitationsText (the parser resolves that into
        // `palpitationsText` here, see ComputedMetrics.tryParse).
        // A legacy `symptom` slot is still honoured when present.
        // When no symptom can be sourced from either shape — or
        // the carried numbers are absent — the question is
        // OMITTED (empty string; the section renderer drops it)
        // rather than rendered with an empty symptom.
        var symptom = s('symptom');
        if (symptom.isEmpty) symptom = s('palpitationsText');
        final minutes = s('minutesOver100');
        final peak = s('peakHr');
        if (symptom.isEmpty || minutes.isEmpty || peak.isEmpty) return '';
        return 'On ${fullDateLabel(date ?? s('date'))}, Tyson logged '
            '$symptom and his heart rate was over 100 bpm for '
            '$minutes minutes, with a peak of '
            '$peak bpm. Should an ECG or any other check be '
            'done for an event like that?';
      case 'sleepVsNeed':
        // Juno §1.12 anchor 5: R7 `this week`; RF `in this
        // period`; RA (a range longer than a year can only be
        // all-time on the unified surfaces) `over all time on
        // record`.
        final spanPhrase = rangeDays == 7
            ? 'this week'
            : (isAllTime
                ? 'over all time on record'
                : 'in this period');
        final averaged = spanPhrase == 'this week'
            ? 'Tyson averaged ${s('duration')} of sleep this week'
            : spanPhrase == 'in this period'
                ? 'Tyson averaged ${s('duration')} of sleep in this period'
                : 'Tyson averaged ${s('duration')} of sleep over all time on record';
        return '$averaged, '
            '${s('pct')}% of his Sleep Need of ${s('need')} — '
            '${s('shortfall')} short per night on average. Is there '
            'anything you would change or check about his sleep?';
      default:
        return s('question');
    }
  }
}

/// One pattern finding (Juno §4.3): exactly three rendered
/// lines — label, `Evidence: …`, `Avenue: …` — assembled from
/// the model's structured slots by the server.
class ComputedPatternFinding {
  final String label;
  final String evidence;
  final String avenue;
  const ComputedPatternFinding(
      {this.label = '', this.evidence = '', this.avenue = ''});

  factory ComputedPatternFinding.fromJson(Map<String, dynamic> j) =>
      ComputedPatternFinding(
        label: _asString(j['label']),
        evidence: _asString(j['evidence']),
        avenue: _asString(j['avenue']),
      );

  List<String> get lines => [
        label,
        'Evidence: $evidence',
        'Avenue: $avenue',
      ];
}

/// The pattern layer's outcome on the object (Juno §4): status
/// `completed` (findings may be empty) or `unavailable` (the
/// report is complete; the layer failed). A legacy object with
/// no patterns block parses to null — the mirror then renders
/// no Patterns section (pre-unification objects only).
class ComputedPatterns {
  final String status;
  final List<ComputedPatternFinding> findings;
  const ComputedPatterns({required this.status, this.findings = const []});

  bool get isUnavailable => status == 'unavailable';

  factory ComputedPatterns.fromJson(Map<String, dynamic> j) =>
      ComputedPatterns(
        status: _asString(j['status']),
        findings: [
          for (final r in _asList(j['findings']))
            if (_asMap(r) != null) ComputedPatternFinding.fromJson(_asMap(r)!),
        ],
      );

  /// The section's lines in ruled form (Juno §4.2/§4.6/§4.7):
  /// unavailable → the single unavailable line (no intro);
  /// otherwise the intro line, then each finding's three lines,
  /// or the empty line when no finding survived.
  List<String> get sectionLines {
    if (isUnavailable) return const [patternsUnavailableLine];
    return [
      patternsIntroLine,
      if (findings.isEmpty) patternsEmptyLine,
      for (final f in findings) ...f.lines,
    ];
  }
}

/// One labs result row inside a [ComputedLabsDraw] (Labs AI
/// Integration, SPEC §3b): the §3 display projection — every
/// string is the stored parse verbatim, rendered exactly as
/// reported. Nothing here derives a flag, a range, or any
/// interpretation.
class ComputedLabsResult {
  final String resultId;
  final String analyteName;
  final String resultLiteral;
  final Object? resultNumeric;
  final String units;
  final String flag;
  final String referenceInterval;
  final String panelName;
  const ComputedLabsResult({
    this.resultId = '',
    this.analyteName = '',
    this.resultLiteral = '',
    this.resultNumeric,
    this.units = '',
    this.flag = '',
    this.referenceInterval = '',
    this.panelName = '',
  });

  factory ComputedLabsResult.fromJson(Map<String, dynamic> j) =>
      ComputedLabsResult(
        resultId: _asString(j['result_id']),
        analyteName: _asString(j['analyte_name']),
        resultLiteral: _asString(j['result_literal']),
        resultNumeric: j['result_numeric'],
        units: _asString(j['units']),
        flag: _asString(j['flag']),
        referenceInterval: _asString(j['reference_interval']),
        panelName: _asString(j['panel_name']),
      );

  /// The section row line, mirroring the server renderer
  /// (pdfReport.js §14b): stored strings verbatim; the units,
  /// flag, and range segments print only when the stored row
  /// carries them.
  String get rowLine =>
      '$analyteName: $resultLiteral'
      '${units.isNotEmpty ? ' $units' : ''}'
      '${flag.isNotEmpty ? ' · Flag: $flag' : ''}'
      '${referenceInterval.isNotEmpty ? ' · Reference range: $referenceInterval' : ''}';
}

/// One draw inside the labs section: its header facts plus its
/// result rows in printed order.
class ComputedLabsDraw {
  final String reportId;
  final String drawDate;
  final String reportedDate;
  final String source;
  final List<ComputedLabsResult> results;
  const ComputedLabsDraw({
    this.reportId = '',
    this.drawDate = '',
    this.reportedDate = '',
    this.source = '',
    this.results = const [],
  });

  factory ComputedLabsDraw.fromJson(Map<String, dynamic> j) =>
      ComputedLabsDraw(
        reportId: _asString(j['report_id']),
        drawDate: _asString(j['draw_date']),
        reportedDate: _asString(j['reported_date']),
        source: _asString(j['source']),
        results: [
          for (final r in _asList(j['results']))
            if (_asMap(r) != null) ComputedLabsResult.fromJson(_asMap(r)!),
        ],
      );

  /// The bold draw header, mirroring the server renderer: the
  /// draw date in full-date form (the stored string when it is
  /// not a parseable date), the source segment only when the
  /// report carries a source.
  String get headerLine =>
      'Drawn ${drawDate.isEmpty ? 'date not printed on the report' : fullDateLabel(drawDate)}'
      '${source.isNotEmpty ? ' · Source: $source' : ''}';
}

/// The report's labs section object (`computedMetrics.labs`,
/// SPEC §3b): ABSENT from the object when labs were not
/// requested for the generation; otherwise exactly one of
/// `included` (draws + server-rendered callouts), `empty`
/// (authorized, no eligible labs in span — I-08), or `failed`
/// (the labs read failed — I-11's retry-or-choose flow).
class ComputedLabs {
  final String status; // included | empty | failed
  final List<ComputedLabsDraw> draws;
  final List<String> callouts;
  const ComputedLabs({
    required this.status,
    this.draws = const [],
    this.callouts = const [],
  });

  bool get isIncluded => status == 'included';
  bool get isEmpty => status == 'empty';
  bool get isFailed => status == 'failed';

  factory ComputedLabs.fromJson(Map<String, dynamic> j) => ComputedLabs(
        status: _asString(j['status']),
        draws: [
          for (final r in _asList(j['draws']))
            if (_asMap(r) != null) ComputedLabsDraw.fromJson(_asMap(r)!),
        ],
        callouts: [
          for (final s in _asList(j['callouts'])) _asString(s),
        ]..removeWhere((s) => s.isEmpty),
      );

  /// The section's rendered pieces in the server renderer's
  /// order (pdfReport.js §14b), each flagged bold or body:
  /// callouts first, then per draw the bold header, the I-09
  /// provenance line (stored source + stored draw-date string,
  /// verbatim), panel subheads, and the result rows; then the
  /// I-10 generation line and the I-13 closing line.
  /// [generatedDateLabel] is the generation date in full-date
  /// form. Empty unless [isIncluded].
  List<({String text, bool bold})> sectionPieces(String generatedDateLabel) {
    if (!isIncluded) return const [];
    final out = <({String text, bool bold})>[];
    for (final c in callouts) {
      out.add((text: c, bold: false));
    }
    for (final d in draws) {
      out.add((text: d.headerLine, bold: true));
      if (d.source.isNotEmpty && d.drawDate.isNotEmpty) {
        out.add((
          text: 'Shown exactly as reported by ${d.source} '
              'for the draw on ${d.drawDate}.',
          bold: false,
        ));
      }
      String? lastPanel;
      for (final r in d.results) {
        if (r.panelName.isNotEmpty && r.panelName != lastPanel) {
          lastPanel = r.panelName;
          out.add((text: r.panelName, bold: true));
        }
        out.add((text: r.rowLine, bold: false));
      }
    }
    out.add((
      text: 'Generated at your direction on $generatedDateLabel.',
      bold: false,
    ));
    out.add((
      text: 'Tabs displays results exactly as reported by your '
          'laboratory. Tabs does not interpret results or provide '
          'medical advice, diagnosis, or treatment.',
      bold: false,
    ));
    return out;
  }
}

/// One entry in the medication history section: the recorded
/// name, its status word, and the Juno-templated `line` the
/// server composed for it (JUNO-RULING.md Item 3). Renderers
/// print [line] verbatim — the entry's dates never re-derive
/// app-side.
class ComputedMedHistoryEntry {
  final String name;
  final String status; // current | stopped
  final String line;
  const ComputedMedHistoryEntry({
    required this.name,
    required this.status,
    required this.line,
  });

  factory ComputedMedHistoryEntry.fromJson(Map<String, dynamic> j) =>
      ComputedMedHistoryEntry(
        name: _asString(j['name']),
        status: _asString(j['status']),
        line: _asString(j['line']),
      );
}

/// The report's medication history section object
/// (`computedMetrics.medHistory`, server package
/// build-report-med-history, PR #121): ABSENT from the object
/// when the server did not carry the block (payloads from
/// before the section shipped); otherwise the Juno-ruled
/// strings (title / framing / emptyLine, JUNO-RULING.md) and
/// one entry per distinct medication on the record. Every
/// string prints FROM THE BLOCK in every renderer (Juno C6) —
/// nothing here is re-authored app-side.
class ComputedMedHistory {
  final String title;
  final String framing;
  final String emptyLine;
  final List<ComputedMedHistoryEntry> entries;
  final int currentCount;
  final int stoppedCount;
  const ComputedMedHistory({
    required this.title,
    required this.framing,
    required this.emptyLine,
    this.entries = const [],
    this.currentCount = 0,
    this.stoppedCount = 0,
  });

  factory ComputedMedHistory.fromJson(Map<String, dynamic> j) =>
      ComputedMedHistory(
        title: _asString(j['title']),
        framing: _asString(j['framing']),
        emptyLine: _asString(j['emptyLine']),
        entries: [
          for (final r in _asList(j['entries']))
            if (_asMap(r) != null) ComputedMedHistoryEntry.fromJson(_asMap(r)!),
        ],
        currentCount: (j['currentCount'] as num?)?.toInt() ?? 0,
        stoppedCount: (j['stoppedCount'] as num?)?.toInt() ?? 0,
      );

  /// The section's rendered lines in the server renderer's
  /// order (pdfReport.js): the framing first — it prints
  /// immediately under the heading in every case (Juno C1) —
  /// then the ruled empty line when there are no entries, else
  /// each entry's templated line in block order.
  List<String> get sectionLines => [
        framing,
        if (entries.isEmpty) emptyLine,
        for (final e in entries) e.line,
      ];
}

/// One weekly-rollup bucket (Juno §3a): a 7-day block (the final
/// block may be partial) with its row-keyed cells in the same
/// {state, value, display} shape as the daily grid.
class ComputedRollupBucket {
  final String start;
  final String end;
  final int days;
  final Map<String, ComputedGridCell> cells;
  final Map<String, String> displays;
  const ComputedRollupBucket({
    required this.start,
    required this.end,
    required this.days,
    required this.cells,
    required this.displays,
  });

  factory ComputedRollupBucket.fromJson(Map<String, dynamic> j) {
    final rawCells = _asMap(j['cells']) ?? const {};
    final cells = <String, ComputedGridCell>{};
    final displays = <String, String>{};
    for (final (key, _) in weeklyRollupGridRows) {
      if (!rawCells.containsKey(key)) continue;
      cells[key] = ComputedGridCell.fromJson(rawCells[key]);
      final cm = _asMap(rawCells[key]);
      final d = cm == null ? '' : _asString(cm['display']);
      if (d.isNotEmpty) displays[key] = d;
    }
    return ComputedRollupBucket(
      start: _asString(j['start']),
      end: _asString(j['end']),
      days: (j['days'] as num?)?.toInt() ?? 0,
      cells: cells,
      displays: displays,
    );
  }

  /// The bucket's column header: its `[rangeShort]` form
  /// (Juno §3a — the block's shortRangeLabel, year shown once).
  String get header {
    final s = DateTime.tryParse(start);
    final e = DateTime.tryParse(end);
    if (s == null || e == null) return '$start–$end';
    if (s.year == e.year && s.month == e.month) {
      return '${_monthShort[s.month - 1]} ${s.day}–${e.day}';
    }
    if (s.year == e.year) {
      return '${_monthShort[s.month - 1]} ${s.day}–'
          '${_monthShort[e.month - 1]} ${e.day}';
    }
    return '${_monthShort[s.month - 1]} ${s.day}, ${s.year}–'
        '${_monthShort[e.month - 1]} ${e.day}, ${e.year}';
  }

  /// Cell text for the rollup grid: the server's own `display`
  /// string when carried (counts print `—` at zero, HR rows
  /// `n/a` with no source days — Juno §3a semantics are already
  /// encoded in those displays), else the daily vocabulary.
  String cellText(String rowKey) {
    final d = displays[rowKey];
    if (d != null && d.isNotEmpty) return d;
    final cell = cells[rowKey];
    if (cell == null) return '—';
    if (rowKey == 'feeling' && cell.state == 'value' && cell.value is num) {
      return (cell.value as num).toStringAsFixed(1);
    }
    return gridCellText(rowKey, cell);
  }
}


// ── Designed-report computed sections (ACCEPTANCE §4/§5) ────────
//
// Models for the sections the designed renderer (PDF + in-app)
// consumes directly from computedMetrics. All parse tolerantly:
// the server (Mason's lane) emits these blocks; older objects
// without them parse to empty and the sections drop out.

/// The report's resolved focus (ACCEPTANCE §5): the labels it
/// used, the exact line it prints, and where the focus came from
/// ('inferred' | 'saved').
class ComputedFocus {
  final List<String> labels;
  final String printedLine;
  final String source;
  const ComputedFocus(
      {this.labels = const [], this.printedLine = '', this.source = ''});

  bool get isPresent => printedLine.isNotEmpty || labels.isNotEmpty;

  factory ComputedFocus.fromJson(Map<String, dynamic> j) => ComputedFocus(
        labels: [for (final v in _asList(j['labels'])) _asString(v)]
          ..removeWhere((v) => v.isEmpty),
        printedLine: _asString(j['printedLine']),
        source: _asString(j['source']),
      );
}

/// Improvements and areas of concern (ACCEPTANCE §4): two plain
/// lists derived from the scorecard trends. Entries may arrive as
/// strings or as maps carrying a label/text line.
class ComputedImprovementsConcerns {
  final List<String> better;
  final List<String> worse;
  const ComputedImprovementsConcerns(
      {this.better = const [], this.worse = const []});

  bool get isEmpty => better.isEmpty && worse.isEmpty;

  static List<String> _lines(Object? v) => [
        for (final e in _asList(v))
          if (e is String && e.trim().isNotEmpty)
            e.trim()
          else if (_asMap(e) != null && _lineOf(_asMap(e)!).isNotEmpty)
            _lineOf(_asMap(e)!),
      ];

  /// One server improvements/concerns item: `{label, display}`
  /// (reportV2.js buildImprovementsConcerns) prints in the
  /// server's own line form `label: display` — the values ride
  /// along, never dropped (Vera C2). Bare label/display/text
  /// shapes degrade to whichever field they carry.
  static String _lineOf(Map<String, dynamic> m) {
    final label = _asString(m['label']);
    final display = _asString(m['display'] ?? m['text']);
    if (label.isNotEmpty && display.isNotEmpty) return '$label: $display';
    return display.isNotEmpty ? display : label;
  }

  factory ComputedImprovementsConcerns.fromJson(
          Map<String, dynamic> j) =>
      ComputedImprovementsConcerns(
        better: _lines(j['better'] ?? j['improvements']),
        worse: _lines(j['worse'] ?? j['concerns']),
      );
}

/// One long-term trends row (ACCEPTANCE §4): an earlier ~90-day
/// window against the last 30 days, as display strings.
class ComputedTrendRow {
  final String metric;
  final String earlier;
  final String recent;
  final String direction;
  const ComputedTrendRow(
      {this.metric = '',
      this.earlier = '',
      this.recent = '',
      this.direction = ''});

  factory ComputedTrendRow.fromJson(Map<String, dynamic> j) =>
      ComputedTrendRow(
        metric: _asString(j['metric'] ?? j['label']),
        // The server's emitted names are earlierDisplay /
        // recentDisplay (reportV2.js buildLongTermTrends) — they
        // win; the earlier invented aliases stay as fallbacks
        // (Vera C2).
        earlier: _asString(
            j['earlierDisplay'] ?? j['earlier'] ?? j['prior'] ?? j['before']),
        recent: _asString(
            j['recentDisplay'] ?? j['recent'] ?? j['current'] ?? j['after']),
        direction: _asString(j['direction'] ?? j['trend']),
      );
}

/// One medication-and-intervention analysis row (ACCEPTANCE §4):
/// one per CURRENT medication — when it started/changed and the
/// before/after picture, plus the same-day overlap statement
/// where the server carries one.
class ComputedMedAnalysisRow {
  final String name;
  final String dose;
  final String frequency;
  final String startedOrChanged;
  final String picture;
  final String overlap;
  final String changeDate;

  /// The server's raw before/after display strings
  /// (`Daily Score 61 (14 days before)`), carried for the
  /// composer's Daily Score extraction (fix round C4/R4).
  final String beforeDisplay;
  final String afterDisplay;
  const ComputedMedAnalysisRow(
      {this.name = '',
      this.dose = '',
      this.frequency = '',
      this.startedOrChanged = '',
      this.picture = '',
      this.overlap = '',
      this.changeDate = '',
      this.beforeDisplay = '',
      this.afterDisplay = ''});

  String get titleLine {
    final head = '$name $dose'.trim();
    return frequency.trim().isEmpty ? head : '$head · ${frequency.trim()}';
  }

  /// The designed surfaces' bold subhead (mock p4): `Name dose`.
  String get designedSubhead => '$name $dose'.trim();

  /// The ANALYSIS section's bold subhead (Juno app R4f): the
  /// server normalizes doses in this section only
  /// (`Ivabradine 7.5 mg`, `Desvenlafaxine Succinate ER 100 mg`)
  /// via doseWithSpace; the Patient summary forms stay as stored.
  String get analysisSubhead => '$name ${doseWithSpace(dose)}'.trim();

  /// The designed surfaces' narrative paragraph — a faithful
  /// port of the server composer (pdfReport.js
  /// medAnalysisParagraph; Vera app C4 / Juno app R4): the
  /// name prefix is stripped, dose/frequency changes compose
  /// with their change date and the matching noun (`the
  /// decrease` / `the increase` / `the change`), a start with a
  /// changeDate composes `Started <date>.`, a start date carried
  /// in the string with NO changeDate composes the `No change.
  /// Taking it since …` form, and a row with no composable
  /// change and no changeDate prints bare `No change.`.
  /// Unrecognized legacy prose shapes (no server pattern, no
  /// changeDate, no no-change wording) keep the prior fallback:
  /// the carried sentence plus the picture sentence, so no
  /// carried content is silently dropped.
  String get narrativeParagraph {
    final s = startedOrChanged.trim();
    final rest = s.contains(': ') ? s.substring(s.indexOf(': ') + 2) : s;
    final dateStr =
        changeDate.isNotEmpty ? fullDateLabel(changeDate) : null;
    String? lead;
    var noun = 'the change';
    Match? m;
    if ((m = RegExp(r'^dose (increased|decreased), (.+?) → (.+)$')
            .firstMatch(rest)) !=
        null) {
      noun = m!.group(1) == 'increased' ? 'the increase' : 'the decrease';
      lead = 'Dose ${m.group(1)} from ${m.group(2)} to ${m.group(3)}'
          '${dateStr != null ? ' on $dateStr' : ''}.';
    } else if ((m = RegExp(r'^frequency changed, (.+?) → (.+)$')
            .firstMatch(rest)) !=
        null) {
      lead = 'Frequency changed from ${m!.group(1)} to ${m.group(2)}'
          '${dateStr != null ? ' on $dateStr' : ''}.';
    } else if ((m = RegExp(r'^started (.+)$').firstMatch(rest)) != null) {
      if (changeDate.isNotEmpty) {
        lead = 'Started $dateStr.';
        noun = '';
      } else {
        // Start date carried in the string itself, no change
        // window: the server's "No change." + since-line form.
        return 'No change. Taking it since ${m!.group(1)}.';
      }
    } else if (rest == 'started') {
      lead = dateStr != null ? 'Started $dateStr.' : null;
      noun = '';
    } else if (rest.contains('stopped')) {
      lead = '${rest[0].toUpperCase()}${rest.substring(1)}'
          '${dateStr != null ? ' on $dateStr' : ''}.';
    }
    if (lead == null) {
      if (changeDate.isEmpty) {
        if (rest.isEmpty || rest.contains('no change')) {
          return 'No change.';
        }
        // Legacy prose shape the server composer has no pattern
        // for: keep the carried sentence + picture sentence.
        final head = rest.endsWith('.') ? rest : '$rest.';
        final pic = _pictureSentence(picture);
        return pic.isEmpty ? head : '$head $pic';
      }
      lead = '${rest[0].toUpperCase()}${rest.substring(1)}'
          '${dateStr != null ? ' on $dateStr' : ''}.';
    }
    // The Before/After sentence: Daily Score numbers extracted
    // from the row's own display strings, exactly as the server
    // extracts them (hardcoded 14-day windows, matching noun).
    final bNum = RegExp(r'Daily Score (\d+)').firstMatch(
        beforeDisplay.isNotEmpty ? beforeDisplay : picture);
    final aNum = RegExp(r'Daily Score (\d+)').firstMatch(
        afterDisplay.isNotEmpty ? afterDisplay : picture);
    if (bNum != null && aNum != null) {
      return noun.isNotEmpty
          ? '$lead Daily Score averaged ${bNum.group(1)} in the '
              '14 days before $noun and ${aNum.group(1)} in the '
              '14 days after.'
          : '$lead Daily Score averaged ${bNum.group(1)} in the '
              '14 days before and ${aNum.group(1)} in the '
              '14 days after.';
    }
    // No Daily Score pair (e.g. an all-dash picture adds
    // nothing; a legacy prose picture still prints).
    final pic = _pictureSentence(picture);
    return pic.isEmpty ? lead : '$lead $pic';
  }

  static String _pictureSentence(String picture) {
    final p = picture.trim();
    if (p.isEmpty) return '';
    final m = RegExp(
            r'^Before: (.+?) \((\d+) days? before\) · After: (.+?) \((\d+) days? after\)$')
        .firstMatch(p);
    if (m == null) {
      // Not the display pair (e.g. a legacy prose picture): an
      // all-dash pair in another dress still adds nothing.
      if (p == 'Before: — · After: —') return '';
      return p.endsWith('.') ? p : '$p.';
    }
    String metricOf(String s) =>
        s.trim().split(' ').sublist(0, s.trim().split(' ').length - 1).join(' ');
    String valueOf(String s) => s.trim().split(' ').last;
    final beforeMetric = metricOf(m.group(1)!);
    final afterMetric = metricOf(m.group(3)!);
    if (beforeMetric == afterMetric) {
      return '$beforeMetric averaged ${valueOf(m.group(1)!)} in the '
          '${m.group(2)} days before and ${valueOf(m.group(3)!)} in the '
          '${m.group(4)} days after.';
    }
    return '$beforeMetric averaged ${valueOf(m.group(1)!)} in the '
        '${m.group(2)} days before; $afterMetric averaged '
        '${valueOf(m.group(3)!)} in the ${m.group(4)} days after.';
  }

  factory ComputedMedAnalysisRow.fromJson(Map<String, dynamic> j) =>
      ComputedMedAnalysisRow(
        name: _asString(j['name'] ?? j['drugName']),
        dose: _asString(j['dose']),
        frequency: _asString(j['frequency']),
        startedOrChanged:
            _asString(j['startedOrChanged'] ?? j['change'] ?? j['when']),
        picture: _pictureOf(j),
        overlap: _asString(j['overlap'] ?? j['overlapStatement']),
        changeDate: _asString(j['changeDate']),
        beforeDisplay: _asString(j['beforeDisplay']),
        afterDisplay: _asString(j['afterDisplay']),
      );

  /// The before/after picture line. The server emits the pair as
  /// beforeDisplay / afterDisplay (reportV2.js buildMedAnalysis)
  /// and its PDF prints `Before: X · After: Y` — the app composes
  /// the identical line from the pair (Vera C2). A legacy
  /// single-string picture, when carried, wins verbatim.
  static String _pictureOf(Map<String, dynamic> j) {
    final legacy =
        _asString(j['picture'] ?? j['beforeAfter'] ?? j['summary'] ?? j['text']);
    if (legacy.isNotEmpty) return legacy;
    final before = j['beforeDisplay'];
    final after = j['afterDisplay'];
    if (before == null && after == null) return '';
    return 'Before: ${_asString(before)} · After: ${_asString(after)}';
  }
}

/// One finding-card item (Patterns and Log data share this shape):
/// a label, its evidence, and an avenue where one applies.
class ComputedFindingItem {
  final String label;
  final String evidence;
  final String avenue;
  const ComputedFindingItem(
      {this.label = '', this.evidence = '', this.avenue = ''});

  factory ComputedFindingItem.fromJson(Map<String, dynamic> j) =>
      ComputedFindingItem(
        label: _asString(j['label'] ?? j['title']),
        evidence: _asString(j['evidence'] ?? j['detail'] ?? j['text']),
        avenue: _asString(j['avenue']),
      );
}

/// One Appendix entry in the mock's structured form: an
/// optional bold title plus one or two stat lines (before/after
/// stats split at their seam for the two-column setting).
class ComputedAppendixEntry {
  final String? title;
  final List<String> stats;
  const ComputedAppendixEntry({this.title, required this.stats});

  factory ComputedAppendixEntry.parse(String line) {
    final seam = line.indexOf(': Average');
    if (seam <= 0) return ComputedAppendixEntry(stats: [line]);
    final title = line.substring(0, seam).trim();
    final rest = line.substring(seam + 2).trim();
    final parts = rest.split(RegExp(r'\. (?=Average)'));
    return ComputedAppendixEntry(
      title: title,
      stats: [
        for (var i = 0; i < parts.length; i++)
          i < parts.length - 1 && !parts[i].endsWith('.')
              ? '${parts[i]}.'
              : parts[i],
      ],
    );
  }
}

/// One data-availability entry (ACCEPTANCE §4): a source, its
/// status line, and its freshness — the latest date it carries.
class ComputedAvailabilityEntry {
  final String source;
  final String status;
  final String latestDate;
  const ComputedAvailabilityEntry(
      {this.source = '', this.status = '', this.latestDate = ''});

  factory ComputedAvailabilityEntry.fromJson(Map<String, dynamic> j) =>
      ComputedAvailabilityEntry(
        // The server emits {key, statusText, latestDate} under
        // the top-level `availability` key (reportService.js) —
        // the key is labeled with the server's availabilityPdfLabel
        // rule (Vera C2). Legacy {source, status} shapes still
        // parse.
        source: _asString(j['source'] ??
            _availabilityLabel(j['key']) ??
            j['label'] ??
            j['name']),
        status: _asString(j['statusText'] ?? j['status'] ?? j['display']),
        latestDate: _asString(j['latestDate'] ?? j['latest']),
      );

  /// The server's availabilityPdfLabel (pdfReport.js), mirrored:
  /// EVERY availability key gets a human label — the raw keys
  /// (`DeepSleep`, `HeartRate`, `Hrv`, `HRSpikes`) never print.
  /// Unmapped keys fall back to a camelCase humanizer, never the
  /// raw key itself.
  static const _availabilityLabels = <String, String>{
    'logs': 'Logs',
    'dailyScore': 'Daily Score',
    'conditions': 'Conditions',
    'medications': 'Medications',
    'documents': 'Documents',
    'bloodPressure': 'Blood pressure',
    'sleep': 'Sleep',
    'deepSleep': 'Deep sleep',
    'heartRate': 'Heart rate',
    'hrv': 'HRV',
    'hrSpikes': 'HR spikes',
    'calories': 'Calories',
  };

  static String? _availabilityLabel(Object? key) {
    final k = _asString(key);
    if (k.isEmpty) return null;
    final mapped = _availabilityLabels[k];
    if (mapped != null) return mapped;
    final spaced = k
        .replaceAllMapped(
            RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll('_', ' ');
    return spaced[0].toUpperCase() + spaced.substring(1);
  }

  /// The humanized display label for a raw availability key —
  /// the designed surfaces' label (never the raw key itself).
  static String humanizedSourceLabel(String key) =>
      _availabilityLabel(key) ?? key;

  /// The server's printed line form (pdfReport.js §15):
  /// `Source: status · Latest: {full date}` — the §4 freshness
  /// date rides every entry that carries one.
  String get line {
    final head = status.isEmpty
        ? source
        : (source.isEmpty ? status : '$source: $status');
    if (latestDate.isEmpty) return head;
    final fresh = 'Latest: ${fullDateLabel(latestDate)}';
    return head.isEmpty ? fresh : '$head · $fresh';
  }

  /// The re-furniture compact line (mock Data availability form,
  /// mirroring the server renderer's §15 compacting): humanized
  /// source, record count, latest short date — `Logs · 70
  /// records, latest Nov 30`. Unavailable prints `· Unavailable`;
  /// a status with no countable records and no availability
  /// prints `· No data recorded`.
  String get compactLine {
    final counted = RegExp(r'\((\d+) records?\)').firstMatch(status);
    if (counted != null) {
      final n = counted.group(1)!;
      final noun = n == '1' ? 'record' : 'records';
      return latestDate.isEmpty
          ? '$source · $n $noun'
          : '$source · $n $noun, latest ${shortDateLabel(latestDate)}';
    }
    if (status.startsWith('Unavailable')) return '$source · Unavailable';
    if (status == 'Available') {
      return latestDate.isEmpty
          ? '$source · Available'
          : '$source · Available, latest ${shortDateLabel(latestDate)}';
    }
    if (status.isEmpty) return source;
    return '$source · No data recorded';
  }
}

/// One chart point: a date plus a value, or a blood-pressure pair.
class ComputedChartPoint {
  final String date;
  final double? value;
  final double? systolic;
  final double? diastolic;
  const ComputedChartPoint(
      {this.date = '', this.value, this.systolic, this.diastolic});

  bool get hasValue => value != null || systolic != null;

  factory ComputedChartPoint.fromJson(Object? raw) {
    final m = _asMap(raw);
    if (m == null) {
      return ComputedChartPoint(
          value: raw is num ? raw.toDouble() : null);
    }
    final v = m['value'];
    final vm = _asMap(v);
    double? numOf(Object? x) => x is num ? x.toDouble() : null;
    return ComputedChartPoint(
      date: _asString(m['date']),
      value: vm == null ? numOf(v) : null,
      systolic: numOf(m['systolic'] ?? vm?['systolic'] ?? vm?['sys']),
      diastolic: numOf(m['diastolic'] ?? vm?['diastolic'] ?? vm?['dia']),
    );
  }
}

/// One drawn-chart series (ACCEPTANCE §3): the unified six plus
/// spikeCount, calories, and bloodPressure where data supports.
/// Values are display-rounded at parse (whole numbers for the
/// biometric series) so no renderer can print a raw float.
class ComputedChartSeries {
  final String key;
  final String title;
  final List<ComputedChartPoint> points;
  final double? normalRef;
  final String normalDisplay;
  const ComputedChartSeries(
      {required this.key,
      required this.title,
      required this.points,
      this.normalRef,
      this.normalDisplay = ''});

  bool get isBloodPressure => key == 'bloodPressure';
  bool get isBars => key == 'spikeCount';

  /// Non-null plotted values (BP counts a point when either
  /// component exists).
  int get plottedCount => points.where((p) => p.hasValue).length;

  static const titles = <String, String>{
    'dailyScore': 'Daily Score',
    'restingHr': 'Resting heart rate',
    // Round-2 parity audit: the server composer and the mock
    // print the RMSSD suffix; the app title did not.
    'hrv': 'HRV (RMSSD)',
    'sleepMinutes': 'Sleep',
    'minutesOver100': 'Minutes over 100 bpm',
    'peakHr': 'Peak heart rate',
    'spikeCount': 'HR spikes (count)',
    'calories': 'Calories',
    'bloodPressure': 'Blood pressure',
  };

  /// Display form for one value of this series: sleep renders in
  /// the compact standing format; everything else is whole.
  String formatValue(double v) =>
      key == 'sleepMinutes' ? formatSleepCompact(v.round()) : '${v.round()}';

  /// The series' unit suffix in the his-usual note, mirroring
  /// the server's chart defs (pdfReport.js buildChartDefs):
  /// minutes over 100 ` min`, resting HR / peak HR ` bpm`,
  /// HRV ` ms`. Sleep and Daily Score carry no unit (their
  /// formatted values already read complete).
  String get usualUnit => switch (key) {
        'minutesOver100' => ' min',
        'restingHr' || 'peakHr' => ' bpm',
        'hrv' => ' ms',
        _ => '',
      };

  /// The his-usual display for the dashed-line note (Juno app
  /// R5a): the carried display string wins; otherwise the
  /// formatted value WITH its unit — `104 min`, `62 bpm`,
  /// `53 ms`, `199 bpm` (Daily Score `57` and Sleep `10h42m`
  /// carry no unit, as on the server).
  String get usualDisplay {
    if (normalDisplay.isNotEmpty) return normalDisplay;
    if (normalRef == null) return '';
    return '${formatValue(normalRef!)}$usualUnit';
  }

  /// The chart's note line, byte-equal to the server's
  /// (pdfReport.js buildChartDefs + usualNote; Juno app R5):
  /// fixed sub-notes for HR spikes, combined Blood pressure
  /// (with its readings count), and Calories; the dashed-line
  /// usual note for every other series with a usual; '' when
  /// the server prints no note.
  String get chartNote {
    if (key == 'spikeCount') return 'Spikes over 100 bpm per day';
    if (key == 'bloodPressure') {
      final n = plottedCount;
      return 'Systolic and diastolic, $n '
          '${n == 1 ? 'reading' : 'readings'} on record';
    }
    if (key == 'calories') return 'Daily calories as recorded (kcal)';
    if (normalRef != null) return 'Dashed line: his usual ($usualDisplay)';
    return '';
  }
}

/// The server computed-metrics object (SPEC §1.3), parsed
/// tolerantly: unknown/missing sub-objects degrade to empty, a
/// missing object parses to null (legacy reports keep their v1
/// rendering — the v2 mirror engages only when the server sends
/// the object).
class ComputedMetrics {
  final String rangeStart;
  final String rangeEnd;
  final List<ComputedScorecardRow> scorecard;
  final Map<String, int> tally;
  final List<String> noDataRowLabels;
  final int headlineKey;
  final List<ComputedNotableDay> notableDays;
  final List<ComputedMedChange> medChangesInWindow;
  final List<ComputedMedChange> medChangesLatestPrior;

  /// The server's MC-5 selection (medChanges.latestPriorNamed),
  /// when carried — preferred over the local precedence fill.
  final ComputedMedChange? medChangesLatestPriorNamed;
  final List<ComputedMedication> currentMedications;
  final List<ComputedGridDay> grid;
  final List<ComputedQuestionAnchor> questionAnchors;
  final Map<String, dynamic> charts;
  final Map<String, dynamic> correlations;
  final Map<String, dynamic> raw;

  /// Unified fields (server deploy A+): the resolved `labels`
  /// block every surface prints verbatim (Juno P-2 — no surface
  /// paraphrases a ruled string), the object's own normal note
  /// and all-time note, the pattern layer outcome, and the
  /// weekly rollup for ranges over 14 days. All null/absent on
  /// legacy (pre-unification) objects, whose renderers fall back
  /// to the shipped 7-day forms.
  final Map<String, dynamic> labels;

  /// Designed-report blocks (ACCEPTANCE §4/§5), parsed tolerantly
  /// — empty on objects that predate them.
  final ComputedFocus focus;
  final ComputedImprovementsConcerns improvementsConcerns;
  final List<ComputedTrendRow> longTermTrends;

  /// The long-term trends column headers the server carries
  /// (`earlierLabel` / `recentLabel` on its longTermTrends
  /// object); the shipped forms are the fallbacks.
  final String longTermEarlierLabel;
  final String longTermRecentLabel;
  final List<ComputedMedAnalysisRow> medAnalysis;

  /// The medAnalysis object's top-level same-day overlap
  /// statement (reportV2.js buildMedAnalysis), printed once
  /// after the analysis rows; '' when the server carries none.
  final String medAnalysisOverlap;
  final List<ComputedFindingItem> logData;
  final List<ComputedAvailabilityEntry> dataAvailability;
  final Map<String, dynamic> patientSummary;
  final String? normalNoteText;
  final String? allTimeNoteText;
  final ComputedPatterns? patterns;

  /// The labs section object (SPEC §3b): null when the
  /// generation did not request labs (the server omits the key
  /// entirely — no Labs read occurs), else the section's
  /// status/draws/callouts.
  final ComputedLabs? labs;

  /// The medication history section object: null when the
  /// payload carries no `medHistory` block (server payloads
  /// from before the section shipped — no section renders),
  /// else the block with its Juno-ruled strings and entries.
  final ComputedMedHistory? medHistory;
  final List<ComputedRollupBucket> gridRollupBuckets;
  final String? gridRollupLegend;
  final String? gridRollupCoverageNote;

  const ComputedMetrics({
    required this.rangeStart,
    required this.rangeEnd,
    required this.scorecard,
    required this.tally,
    required this.noDataRowLabels,
    required this.headlineKey,
    required this.notableDays,
    required this.medChangesInWindow,
    required this.medChangesLatestPrior,
    this.medChangesLatestPriorNamed,
    required this.currentMedications,
    required this.grid,
    required this.questionAnchors,
    required this.charts,
    required this.correlations,
    required this.raw,
    this.labels = const {},
    this.focus = const ComputedFocus(),
    this.improvementsConcerns = const ComputedImprovementsConcerns(),
    this.longTermTrends = const [],
    this.longTermEarlierLabel = 'Earlier',
    this.longTermRecentLabel = 'Last 30 days',
    this.medAnalysis = const [],
    this.medAnalysisOverlap = '',
    this.logData = const [],
    this.dataAvailability = const [],
    this.patientSummary = const {},
    this.normalNoteText,
    this.allTimeNoteText,
    this.patterns,
    this.labs,
    this.medHistory,
    this.gridRollupBuckets = const [],
    this.gridRollupLegend,
    this.gridRollupCoverageNote,
  });

  static ComputedMetrics? tryParse(Object? json) {
    final j = _asMap(json);
    if (j == null) return null;
    final range = _asMap(j['range']) ?? const {};
    final tallyRaw = _asMap(j['tally']) ?? const {};
    int t(String k) => (tallyRaw[k] as num?)?.toInt() ?? 0;
    final med = _asMap(j['medChanges']) ?? const {};
    // Vera F-4: resolve the extreme-day anchor's symptom from the
    // shape the server actually emits — the notable day on the
    // anchor's date carries facts.palpitationsText. Anchors whose
    // own values already carry a symptom are left untouched.
    final parsedNotableDays = <ComputedNotableDay>[
      for (final r in _asList(j['notableDays']))
        if (_asMap(r) != null) ComputedNotableDay.fromJson(_asMap(r)!),
    ];
    ComputedQuestionAnchor enrichAnchor(ComputedQuestionAnchor a) {
      if (a.kind != 'extremeDay') return a;
      if (_asString(a.values['symptom']).isNotEmpty ||
          _asString(a.values['palpitationsText']).isNotEmpty) {
        return a;
      }
      for (final d in parsedNotableDays) {
        if (d.date != (a.date ?? _asString(a.values['date']))) continue;
        final text = d.facts['palpitationsText'];
        if (text is String && text.isNotEmpty) {
          return ComputedQuestionAnchor(
            kind: a.kind,
            scorecardKey: a.scorecardKey,
            date: a.date,
            values: {...a.values, 'palpitationsText': text},
            text: a.text,
          );
        }
      }
      return a;
    }

    final rangeDays = (range['days'] as num?)?.toInt() ??
        (() {
          final s = DateTime.tryParse(_asString(range['start']));
          final e = DateTime.tryParse(_asString(range['end']));
          if (s == null || e == null) return 7;
          return _calendarDaysInclusive(s, e);
        })();
    final rangeCls = _asString(j['rangeClass']);
    final isAllTime = rangeCls == 'RA' || range['preset'] == 'all_time';
    final rollup = _asMap(j['gridRollup']);
    return ComputedMetrics(
      rangeStart: _asString(range['start']),
      rangeEnd: _asString(range['end']),
      scorecard: [
        for (final r in _asList(j['scorecard']))
          if (_asMap(r) != null) ComputedScorecardRow.fromJson(_asMap(r)!),
      ],
      tally: {
        'worse': t('worse'),
        'better': t('better'),
        'same': t('same'),
        'mixed': t('mixed'),
        'noData': t('noData'),
        'total': t('total') == 0 ? 10 : t('total'),
      },
      noDataRowLabels: [
        for (final s in _asList(tallyRaw['noDataRowLabels'])) _asString(s),
      ],
      headlineKey: (j['headlineKey'] as num?)?.toInt() ?? 0,
      notableDays: parsedNotableDays,
      medChangesInWindow: [
        for (final r in _asList(med['inWindow']))
          if (_asMap(r) != null) ComputedMedChange.fromJson(_asMap(r)!),
      ],
      medChangesLatestPrior: [
        for (final r in _asList(med['latestPrior']))
          if (_asMap(r) != null) ComputedMedChange.fromJson(_asMap(r)!),
      ],
      medChangesLatestPriorNamed: _asMap(med['latestPriorNamed']) == null
          ? null
          : ComputedMedChange.fromJson(_asMap(med['latestPriorNamed'])!),
      currentMedications: filterCurrentMedications(
        [
          for (final r in _asList(med['currentMedications']))
            if (_asMap(r) != null) ComputedMedication.fromJson(_asMap(r)!),
          // Mason's medAnalysis object carries the filtered
          // current-med list at its top; it is the fallback source
          // when medChanges carries none.
          if (_asList(med['currentMedications']).isEmpty)
            for (final r in _asList(
                _asMap(j['medAnalysis'])?['currentMedications']))
              if (_asMap(r) != null) ComputedMedication.fromJson(_asMap(r)!),
        ],
        // Vera C8: the defensive filter's asOf is the report's
        // own range end (the server's rule), never device-now —
        // a past-range report must judge currency as of its end.
        asOf: DateTime.tryParse(_asString(range['end'])),
      ),
      grid: [
        for (final r in _asList(j['grid']))
          if (_asMap(r) != null) ComputedGridDay.fromJson(_asMap(r)!),
      ],
      questionAnchors: [
        for (final r in _asList(j['questionAnchors']))
          if (_asMap(r) != null)
            enrichAnchor(ComputedQuestionAnchor.fromJson(_asMap(r)!))
                .withRangeContext(
                  rangeDays,
                  rangeShortLabel(
                      _asString(range['start']), _asString(range['end'])),
                  allTime: isAllTime,
                ),
      ],
      charts: _asMap(j['charts']) ?? const {},
      correlations: _asMap(j['correlations']) ?? const {},
      raw: j,
      labels: _asMap(j['labels']) ?? const {},
      normalNoteText: j['normalNote'] is String && (j['normalNote'] as String).isNotEmpty
          ? j['normalNote'] as String
          : null,
      allTimeNoteText: j['allTimeNote'] is String && (j['allTimeNote'] as String).isNotEmpty
          ? j['allTimeNote'] as String
          : null,
      patterns: _asMap(j['patterns']) == null
          ? null
          : ComputedPatterns.fromJson(_asMap(j['patterns'])!),
      labs: _asMap(j['labs']) == null
          ? null
          : ComputedLabs.fromJson(_asMap(j['labs'])!),
      medHistory: _asMap(j['medHistory']) == null
          ? null
          : ComputedMedHistory.fromJson(_asMap(j['medHistory'])!),
      gridRollupBuckets: [
        if (rollup != null)
          for (final r in _asList(rollup['buckets']))
            if (_asMap(r) != null) ComputedRollupBucket.fromJson(_asMap(r)!),
      ],
      gridRollupLegend: rollup == null ? null : rollup['legend'] as String?,
      gridRollupCoverageNote:
          rollup == null ? null : rollup['coverageNote'] as String?,
      focus: _asMap(j['focus']) == null
          ? const ComputedFocus()
          : ComputedFocus.fromJson(_asMap(j['focus'])!),
      improvementsConcerns: _asMap(j['improvementsConcerns']) == null
          ? const ComputedImprovementsConcerns()
          : ComputedImprovementsConcerns.fromJson(
              _asMap(j['improvementsConcerns'])!),
      longTermTrends: [
        for (final r in _asList(_asMap(j['longTermTrends'])?['rows'] ??
            j['longTermTrends']))
          if (_asMap(r) != null) ComputedTrendRow.fromJson(_asMap(r)!),
      ],
      longTermEarlierLabel:
          _asString(_asMap(j['longTermTrends'])?['earlierLabel']).isNotEmpty
              ? _asString(_asMap(j['longTermTrends'])?['earlierLabel'])
              : 'Earlier',
      longTermRecentLabel:
          _asString(_asMap(j['longTermTrends'])?['recentLabel']).isNotEmpty
              ? _asString(_asMap(j['longTermTrends'])?['recentLabel'])
              : 'Last 30 days',
      medAnalysis: [
        for (final r in _asList(
            _asMap(j['medAnalysis'])?['rows'] ?? j['medAnalysis']))
          if (_asMap(r) != null) ComputedMedAnalysisRow.fromJson(_asMap(r)!),
      ],
      medAnalysisOverlap:
          _asString(_asMap(j['medAnalysis'])?['overlapStatement']),
      logData: [
        for (final r in _asList(
            _asMap(j['logData'])?['items'] ?? j['logData']))
          if (_asMap(r) != null) ComputedFindingItem.fromJson(_asMap(r)!)
          else if (r is String && r.trim().isNotEmpty)
            ComputedFindingItem(label: r.trim()),
      ],
      dataAvailability: [
        // The server's key is `availability` (reportService.js);
        // the invented `dataAvailability` key stays as a fallback
        // for cached objects (Vera C2).
        for (final r in _asList(j['availability'] ?? j['dataAvailability']))
          if (_asMap(r) != null)
            ComputedAvailabilityEntry.fromJson(_asMap(r)!),
      ],
      patientSummary:
          _asMap(j['patientSummary']) ?? _asMap(j['summary']) ?? const {},
    );
  }

  /// The drawn-chart series in ruled order (ACCEPTANCE §3): the
  /// unified six, then spikeCount, calories, bloodPressure —
  /// only series with at least two plotted points survive (an
  /// absent or thin series drops out; never an empty chart).
  List<ComputedChartSeries> get chartSeriesList {
    final series = _asMap(charts['series']) ?? const {};
    final normalRef = _asMap(charts['normalRef']) ?? const {};
    const order = [
      'dailyScore', 'restingHr', 'hrv', 'sleepMinutes',
      'minutesOver100', 'peakHr', 'spikeCount', 'calories',
      'bloodPressure',
    ];
    final out = <ComputedChartSeries>[];
    for (final key in order) {
      final rawPoints = _asList(series[key]);
      if (rawPoints.isEmpty) continue;
      final points = [
        for (final p in rawPoints) ComputedChartPoint.fromJson(p),
      ];
      final refRaw = normalRef[key];
      final refMap = _asMap(refRaw);
      final normalRefValue = refMap != null
          ? (refMap['value'] as num?)?.toDouble()
          : (refRaw as num?)?.toDouble();
      final normalDisplay =
          refMap == null ? '' : _asString(refMap['display']);
      if (key == 'bloodPressure') {
        // Mason's server PDF renders BP as TWO charts (Systolic
        // and Diastolic); the app mirrors that. Server points
        // carry value = systolic plus systolic/diastolic fields.
        for (final (suffix, title, pick) in <(String, String, double? Function(ComputedChartPoint))>[
          ('Systolic', 'Blood pressure (systolic)', (pt) => pt.systolic ?? pt.value),
          ('Diastolic', 'Blood pressure (diastolic)', (pt) => pt.diastolic),
        ]) {
          final split = ComputedChartSeries(
            key: 'bloodPressure$suffix',
            title: title,
            points: [
              for (final pt in points)
                ComputedChartPoint(date: pt.date, value: pick(pt)),
            ],
          );
          if (split.plottedCount >= 2) out.add(split);
        }
        continue;
      }
      final built = ComputedChartSeries(
        key: key,
        title: ComputedChartSeries.titles[key] ?? key,
        points: points,
        normalRef: normalRefValue,
        normalDisplay: normalDisplay,
      );
      if (built.plottedCount >= 2) out.add(built);
    }
    return out;
  }

  /// Grid granularity (ACCEPTANCE §6): the server's carried
  /// value wins; otherwise derived from the range length —
  /// day (≤14d) | week (15–98d) | month (>98d).
  String get gridGranularity {
    // Mason's server lane emits the top-level `gridGranularity`
    // (mirrored in labels) — it wins over every other source.
    final top = raw['gridGranularity'];
    if (top is String && top.isNotEmpty) return top;
    final fromLabels = _label('gridGranularity');
    if (fromLabels != null) return fromLabels;
    final carried = _asMap(raw['gridRollup'])?['granularity'];
    if (carried is String && carried.isNotEmpty) return carried;
    if (rangeDays <= 14) return 'day';
    if (rangeDays <= 98) return 'week';
    return 'month';
  }

  /// The grid section's title for the active granularity.
  String get designedGridTitle => switch (gridGranularity) {
        'month' => 'Month by month',
        'week' => 'Week by week',
        _ => gridSectionTitle,
      };

  /// The report's rendered care-team questions (server-carried
  /// strings win; anchors fill otherwise) — the single list both
  /// designed surfaces number and print.
  List<String> get renderedQuestions {
    final fromAnchors = <String>[
      for (final a in questionAnchors)
        if (a.question.isNotEmpty) a.question,
    ];
    if (fromAnchors.isNotEmpty) return fromAnchors;
    return [
      for (final q in _asList(raw['questions']))
        if (_asString(q).isNotEmpty) _asString(q),
    ];
  }

  /// Patient-summary lines the object carries (conditions, key
  /// facts) as (label, text) pairs, tolerantly read.
  List<(String, String)> get patientSummaryFacts {
    final out = <(String, String)>[];
    void add(String label, Object? v) {
      if (v is List && v.isNotEmpty) {
        out.add((label, [for (final e in v) _asString(e)].join(' · ')));
      } else if (v is String && v.trim().isNotEmpty) {
        out.add((label, v.trim()));
      }
    }

    add('Conditions', patientSummary['conditions'] ?? raw['conditions']);
    add('Key facts', patientSummary['keyFacts']);
    return out;
  }

  ComputedScorecardRow? rowByKey(String key) {
    for (final r in scorecard) {
      if (r.key == key) return r;
    }
    return null;
  }

  /// The designed surfaces' chart series (re-furniture spec §6):
  /// the mock's small-multiple order — Daily Score, Minutes over
  /// 100 bpm, HR spikes, Resting heart rate, then HRV, Sleep,
  /// Peak heart rate, Blood pressure COMBINED (systolic +
  /// diastolic on one plot), Calories. The combined BP series
  /// carries no usual line: the object's single BP normalRef
  /// cannot be attributed to one component honestly.
  ///
  /// Fix round C1 (Major): the combined BP series is built from
  /// the RAW `bloodPressure` points and included at ≥1 plotted
  /// reading — the server's rule (pdfReport.js buildChartDefs
  /// bypasses the ≥2 filter for BP). The previous build zipped
  /// the split systolic/diastolic series back together, but the
  /// splits are gated at ≥2 points in chartSeriesList, so at
  /// exactly 1 reading (the founder's 7-day payload) both splits
  /// died and the combined chart silently dropped.
  List<ComputedChartSeries> get designedChartSeries {
    final byKey = {for (final s in chartSeriesList) s.key: s};
    final out = <ComputedChartSeries>[];
    void add(String key) {
      final s = byKey[key];
      if (s != null) out.add(s);
    }

    add('dailyScore');
    add('minutesOver100');
    add('spikeCount');
    add('restingHr');
    add('hrv');
    add('sleepMinutes');
    add('peakHr');
    final rawSeries = _asMap(charts['series']) ?? const {};
    final bpPoints = [
      for (final p in _asList(rawSeries['bloodPressure']))
        ComputedChartPoint.fromJson(p),
    ];
    final combined = ComputedChartSeries(
      key: 'bloodPressure',
      title: 'Blood pressure',
      points: [
        for (final p in bpPoints)
          ComputedChartPoint(
            date: p.date,
            value: p.value,
            systolic: p.systolic ?? p.value,
            diastolic: p.diastolic,
          ),
      ],
    );
    if (combined.plottedCount >= 1) out.add(combined);
    add('calories');
    return out;
  }

  /// Log data in the designed narrative form (re-furniture
  /// addendum §6 item 9 — the one content-form change).
  ///
  /// Fix round C2 (Major): carried items pass through VERBATIM —
  /// the production payload's items ARE the server builder's
  /// narrative items (period overview with busiest days,
  /// per-category narrative with days spanned and top words,
  /// corrections with dates), and the previous build degraded
  /// them two ways: it never excluded a carried `Period
  /// overview`, so its own composed overview duplicated the
  /// server's richer one, and for every counted item it
  /// discarded the carried evidence for a count wrap. Now: a
  /// carried `Period overview` prints as-is and suppresses the
  /// composed one; every other carried evidence string prints
  /// unchanged. The composed overview and the count wrap remain
  /// ONLY as fallbacks for payloads that carry no narrative
  /// (the stale-fixture form: an overview composed from the
  /// carried totals, and count prose where an item carries a
  /// count but no evidence at all).
  List<ComputedFindingItem> get designedLogData {
    // Both carried shapes: the production object form
    // {totalEntries, daysLogged, items[]} and the bare list
    // form the parser also accepts for logData.
    final rawLogValue = raw['logData'];
    final rawLog = _asMap(rawLogValue) ?? const {};
    final rawItems = rawLogValue is List
        ? rawLogValue
        : _asList(rawLog['items']);
    int? countOf(String label) {
      for (final r in rawItems) {
        final m = _asMap(r);
        if (m != null && _asString(m['label']) == label) {
          return (m['count'] as num?)?.toInt();
        }
      }
      return null;
    }

    final out = <ComputedFindingItem>[];
    var carriedOverview = false;
    for (final r in rawItems) {
      final m = _asMap(r);
      if (m == null) {
        if (r is String && r.trim().isNotEmpty) {
          out.add(ComputedFindingItem(label: r.trim()));
        }
        continue;
      }
      final item = ComputedFindingItem.fromJson(m);
      if (item.label == 'Period overview') carriedOverview = true;
      if (item.evidence.isNotEmpty) {
        // Carried narrative evidence passes through verbatim.
        out.add(item);
        continue;
      }
      final n = (m['count'] as num?)?.toInt();
      out.add(ComputedFindingItem(
        label: item.label,
        evidence: n == null
            ? item.evidence
            : 'Tyson logged $n ${n == 1 ? 'entry' : 'entries'} under '
                '${item.label} in this period.',
      ));
    }
    if (!carriedOverview) {
      final total = (rawLog['totalEntries'] as num?)?.toInt();
      final daysLogged = (rawLog['daysLogged'] as num?)?.toInt();
      if (total != null && total > 0) {
        final categories = [
          for (final item in logData)
            if (!item.label.startsWith('Recurring term') &&
                item.label != 'Corrections' &&
                item.label != 'Period overview')
              item,
        ];
        final span = daysLogged == null
            ? 'in this period ($rangeShort)'
            : 'across $daysLogged ${daysLogged == 1 ? 'day' : 'days'} '
                'in this period ($rangeShort)';
        final byCategory = [
          for (final item in categories)
            if (countOf(item.label) != null)
              '${item.label} ${countOf(item.label)}',
        ];
        out.insert(
            0,
            ComputedFindingItem(
              label: 'Period overview',
              evidence: 'Tyson logged $total '
                  '${total == 1 ? 'entry' : 'entries'} $span.'
                  '${byCategory.isEmpty ? '' : ' By category: ${byCategory.join(', ')}.'}',
            ));
      }
    }
    return out;
  }

  /// Appendix scope line: the correlations text's first
  /// paragraph when the entry lines ride separately (the founder
  /// shape); '' when the text IS the only entry.
  String get appendixScope {
    final ct = correlations['text'];
    if (ct is! String || !ct.contains('\n')) return '';
    final lines = correlations['lines'];
    if (lines is! List || lines.isEmpty) return '';
    return ct.split('\n').first.trim();
  }

  /// Appendix entries in the mock's structured form: a bold
  /// title (the lead before `: Average …` where the line carries
  /// one) plus its stat lines, split at the before/after seam so
  /// the renderers can set them in two columns. Pure-prose lines
  /// keep a null title and a single stat (the line itself).
  List<ComputedAppendixEntry> get appendixEntries {
    final rawLines = <String>[];
    final lines = correlations['lines'];
    if (lines is List) {
      for (final e in lines) {
        if (e is String && e.trim().isNotEmpty) rawLines.add(e.trim());
      }
    }
    if (rawLines.isEmpty) {
      final ct = correlations['text'];
      if (ct is String && ct.trim().isNotEmpty) rawLines.add(ct.trim());
    }
    return [for (final line in rawLines) ComputedAppendixEntry.parse(line)];
  }

  /// Appendix caveat line, when the object carries one.
  String get appendixCaveat => _asString(correlations['caveat']);

  /// The report's inclusive day count (from the object's own
  /// range block; derived from the endpoints when absent).
  int get rangeDays {
    final d = (rawRange['days'] as num?)?.toInt();
    if (d != null && d > 0) return d;
    final s = DateTime.tryParse(rangeStart);
    final e = DateTime.tryParse(rangeEnd);
    if (s == null || e == null) return 7;
    return _calendarDaysInclusive(s, e);
  }

  Map<String, dynamic> get rawRange =>
      _asMap(raw['range']) ?? const {};

  /// The object's range class (R7 / RF / RA), '' when absent.
  String get rangeClass => _asString(raw['rangeClass']);

  /// Whether this object is an all-time report (Juno RA class).
  bool get isAllTime =>
      _asString(raw['rangeClass']) == 'RA' ||
      rawRange['preset'] == 'all_time';

  String? _label(String key) {
    final v = labels[key];
    return v is String && v.isNotEmpty ? v : null;
  }

  /// Juno §1.2 meta label (`Weekly (7 Days)` / `30 Days` / …
  /// / `All Time`), from the object's labels block; legacy
  /// objects fall back to the shipped weekly label.
  String get rangeLabelText => _label('rangeLabel') ?? weeklyV2RangeLabel;

  /// Juno §1.3 scorecard column headers, from the labels block.
  /// The fallback is the range-neutral pair the server itself
  /// emits ('This period' / 'Prior period'), NOT the weekly
  /// headers ('This week' / 'Last week'): a labels-less payload
  /// for a 30-day or all-time range must not print its values
  /// under weekly headings.
  String get periodColumnHeader =>
      _label('periodColumnHeader') ?? 'This period';
  String get priorColumnHeader =>
      _label('priorColumnHeader') ?? 'Prior period';

  /// Changed-section title (re-furniture spec): exactly
  /// `What medication changed` for EVERY range class — the mock
  /// carries no range suffix in the label, so the labels block's
  /// range-varying title no longer prints on designed surfaces.
  String get changedSectionTitle => 'What medication changed';

  /// Juno §1.7 no-changes line, from the labels block.
  String get noChangesText => _label('noChangesLine') ?? weeklyV2NoChangesText;

  /// The report's disclaimer text: the server-carried string
  /// wins, the ruled verbatim fallback otherwise. Printed
  /// exactly once, inside the Verdict block (Ruling 1.4 — Juno
  /// F1); no renderer prints a standalone Disclaimer section.
  String get disclaimerText =>
      (raw['disclaimer'] is String &&
              (raw['disclaimer'] as String).isNotEmpty)
          ? raw['disclaimer'] as String
          : weeklyV2Disclaimer;

  /// Juno §3a grid section title (`Day by day` ≤14 days,
  /// `Week by week` past it), from the labels block when carried.
  String get gridSectionTitle =>
      _label('gridSectionTitle') ??
      (gridRollupBuckets.isNotEmpty ? 'Week by week' : 'Day by day');

  /// The object's `[rangeShort]` for this report's range.
  String get rangeShort => rangeShortLabel(rangeStart, rangeEnd);

  /// Snapshot title (re-furniture spec): the mock's title block
  /// carries NO `Tyson · ` prefix — the patient is named in the
  /// `Tyson Scadden · Prepared for Brad Richards` subtitle the
  /// renderers print under the title. A labels-carried title has
  /// the prefix stripped; the local fallbacks never had it added.
  String get snapshotTitle {
    final fromLabels = _label('snapshotTitle');
    if (fromLabels != null) return stripPatientPrefix(fromLabels);
    if (isAllTime) return 'Snapshot, all time ($rangeShort)';
    if (rangeDays != 7) return 'Snapshot, $rangeShort';
    return 'Weekly snapshot, $rangeShort';
  }

  /// The server's pre-rendered verdict block (reportV2.js
  /// buildVerdict), when carried: {headline, supporting,
  /// tallySentence, text}. Preferred verbatim everywhere below —
  /// the local deterministic builders are the fallback for
  /// spec-shaped objects without it.
  Map<String, dynamic>? get serverVerdict => _asMap(raw['verdict']);

  /// Ruling 1.1 headline cascade over the tally (deterministic;
  /// the headline string is rendered from the ruling's closed
  /// set, never stored free-text — SPEC §1.3 headlineKey is the
  /// audit key for which rule fired).
  String get headline {
    final server = serverVerdict?['headline'] ?? raw['headline'];
    if (server is String && server.isNotEmpty) return server;
    final w = tally['worse'] ?? 0;
    final b = tally['better'] ?? 0;
    final s = tally['same'] ?? 0;
    final m = tally['mixed'] ?? 0;
    final n = tally['noData'] ?? 0;
    // Juno §1.9 headline forms: the 7-day strings stay
    // byte-identical; other ranges use the period-neutral forms
    // (key 1 differs at all-time).
    final r7 = rangeDays == 7 && !isAllTime;
    if (n == (tally['total'] ?? 10)) {
      if (r7) return 'Not enough data this week to compare with his usual.';
      return isAllTime
          ? 'Not enough data on record to compare with his usual.'
          : 'Not enough data in this period to compare with his usual.';
    }
    int largest(int a, int bb, int c, int d) =>
        [a, bb, c, d].reduce((x, y) => x > y ? x : y);
    final maxCount = largest(w, b, s, m);
    if (w == maxCount && w > b) {
      return r7 ? 'Harder week than his usual.' : 'Harder than his usual.';
    }
    if (b == maxCount && b > w) {
      return r7 ? 'Easier week than his usual.' : 'Easier than his usual.';
    }
    if (s == maxCount && s > w && s > b && s > m) {
      return r7
          ? 'About the same as his usual week.'
          : 'About the same as his usual.';
    }
    return r7
        ? 'A mixed week against his usual.'
        : 'Mixed against his usual.';
  }

  /// Ruling 4.2 tally sentence, as amended by Juno's fix-round
  /// addendum A.4 — the LAST sentence of the verdict block and
  /// byte-aligned with the server's `buildTallySentence`
  /// (reportV2.js), Vera F-1: EVERY category agrees in number
  /// (singular at count 1: `1 is worse / is better / is the same /
  /// is mixed / has no data this week`; plural otherwise),
  /// categories in fixed order, zero counts omitted, the no-data
  /// clause names the no-data rows lowercased.
  String get tallySentence {
    final server = serverVerdict?['tallySentence'] ?? raw['tallySentence'];
    if (server is String && server.isNotEmpty) return server;
    String cat(int n, String singular, String plural) =>
        '$n ${n == 1 ? singular : plural}';
    final parts = <String>[];
    final w = tally['worse'] ?? 0;
    final b = tally['better'] ?? 0;
    final s = tally['same'] ?? 0;
    final m = tally['mixed'] ?? 0;
    final n = tally['noData'] ?? 0;
    if (w > 0) parts.add(cat(w, 'is worse', 'are worse'));
    if (b > 0) parts.add(cat(b, 'is better', 'are better'));
    if (s > 0) parts.add(cat(s, 'is the same', 'are the same'));
    if (m > 0) parts.add(cat(m, 'is mixed', 'are mixed'));
    var sentence = 'Of the 10 measures on the scorecard, ${parts.join(', ')}';
    if (n > 0) {
      final names = noDataRowLabels.isNotEmpty
          ? noDataRowLabels
          : [
              for (final r in scorecard)
                if (r.trend == 'No data') r.label.toLowerCase(),
            ];
      final joined = names.length <= 2
          ? names.join(' and ')
          : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
      // Juno §1.10: only the no-data clause's time phrase varies.
      final phrase = rangeDays == 7 && !isAllTime
          ? 'no data this week'
          : (isAllTime ? 'no data on record' : 'no data in this period');
      final clause = '$n ${n == 1 ? 'has' : 'have'} $phrase ($joined)';
      sentence += parts.isNotEmpty ? ', and $clause' : clause;
    }
    return '$sentence.';
  }

  /// Ruling 1.2 supporting passage, as amended by Juno's fix-round
  /// addendum A — byte-aligned with the server's `buildVerdict`
  /// (reportV2.js), Vera F-2:
  /// * each cited measure's sentence comes from the A.2
  ///   per-measure template table, keyed by measure (see
  ///   [_verdictSentence]); the A.1-banned generic template
  ///   (`His [label] averaged …`) does not exist in any branch —
  ///   an unknown measure key is omitted, never templated;
  /// * A.1 rule 4 eligibility on every branch: a measure is cited
  ///   only when BOTH its displays exist (neither is `—`, neither
  ///   value null) and its Trend is not `No data` — a no-data
  ///   measure is never cited;
  /// * selection: harder headlines cite worse measures, easier
  ///   headlines cite better measures (scorecard order, at most
  ///   four); same/mixed headlines cite the eligible measures
  ///   with the largest |Δ vs normal| (Ruling 1.2, the server's
  ///   `verdictDelta`), presented in scorecard order;
  /// * the closing day sentence follows the server: hardest days
  ///   on harder/mixed headlines, best days on easier, none on a
  ///   same headline. No banned causal word appears in any
  ///   template here.
  String get supportingPassage {
    final server = serverVerdict?['supporting'];
    if (server is String && server.isNotEmpty) return server;
    final head = headline;
    final harder = head == 'Harder week than his usual.' ||
        head == 'Harder than his usual.';
    final easier = head == 'Easier week than his usual.' ||
        head == 'Easier than his usual.';
    final mixed = head == 'A mixed week against his usual.' ||
        head == 'Mixed against his usual.';
    final same = head == 'About the same as his usual week.' ||
        head == 'About the same as his usual.';
    final cited = <ComputedScorecardRow>[];
    if (harder || easier) {
      final wanted = harder ? 'Worse' : 'Better';
      for (final row in scorecard) {
        if (cited.length >= 4) break;
        if (row.trend == wanted && _verdictEligible(row)) cited.add(row);
      }
    } else if (same || mixed) {
      final ranked = <(int, ComputedScorecardRow, double)>[];
      for (var i = 0; i < scorecard.length; i++) {
        final row = scorecard[i];
        if (!_verdictEligible(row)) continue;
        final d = _verdictDelta(row);
        if (d == null) continue;
        ranked.add((i, row, d));
      }
      ranked.sort((a, b) {
        final byDelta = b.$3.compareTo(a.$3);
        return byDelta != 0 ? byDelta : a.$1.compareTo(b.$1);
      });
      final picked = ranked.take(4).toList()
        ..sort((a, b) => a.$1.compareTo(b.$1));
      cited.addAll([for (final e in picked) e.$2]);
    }
    final sentences = <String>[];
    for (final row in cited) {
      final sentence = _verdictSentence(row);
      if (sentence != null) sentences.add(sentence);
    }
    if (notableDays.isNotEmpty && (harder || easier || mixed)) {
      final days = notableDays.take(2).toList();
      final label = easier ? 'best' : 'hardest';
      if (days.length == 1) {
        sentences.add('The $label day was ${shortDateLabel(days.first.date)}.');
      } else {
        sentences.add('The $label days were '
            '${shortDateLabel(days[0].date)} and ${shortDateLabel(days[1].date)}.');
      }
    }
    return sentences.join(' ');
  }

  /// Ruling 6.3 most-recent line, or null when no prior change
  /// exists at all.
  String? get mostRecentChangeLine {
    final change = medChangesLatestPriorNamed ??
        selectLatestPriorChange(medChangesLatestPrior);
    if (change == null) return null;
    // Juno §1.8: the prefix comes from the labels block; at
    // all-time the slot is null and the line never prints.
    if (labels.containsKey('priorChangeLinePrefix') &&
        labels['priorChangeLinePrefix'] == null) {
      return null;
    }
    final prefix = _label('priorChangeLinePrefix') ??
        (rangeDays == 7
            ? 'Most recent change before this week'
            : 'Most recent change before this period');
    return '$prefix: '
        '${medChangePhrase(change)}, ${fullDateLabel(change.changeDate)}.';
  }

  /// The designed surfaces' prior-change detail WITHOUT the
  /// prefix (mock p4): the renderers bold the `Most recent
  /// change:` lead themselves and flow this after it. Null under
  /// exactly the conditions [mostRecentChangeLine] is null.
  String? get mostRecentChangeSummary {
    final change = medChangesLatestPriorNamed ??
        selectLatestPriorChange(medChangesLatestPrior);
    if (change == null) return null;
    if (labels.containsKey('priorChangeLinePrefix') &&
        labels['priorChangeLinePrefix'] == null) {
      return null;
    }
    return '${medChangePhrase(change)}, ${fullDateLabel(change.changeDate)}.';
  }

  /// The Medication analysis header line (mock p4): every current
  /// medication in its paren form on ONE line.
  String get currentMedicationsParenLine =>
      [for (final med in currentMedications) med.parenLine].join(' · ');

  /// The analysis section's header line (Juno app R4f): the
  /// dose-spaced paren forms, as the server prints them in this
  /// section only.
  String get currentMedicationsAnalysisLine => [
        for (final med in currentMedications) med.analysisParenLine
      ].join(' · ');

  /// The payload's feeling gloss for the grid footnotes (the
  /// server prints it after the rollup legend + coverage note);
  /// the ruled constant is the fallback.
  String get feelingGlossText {
    final carried = _asString(raw['feelingGloss']);
    return carried.isNotEmpty ? carried : weeklyV2FeelingGloss;
  }

  /// Patient summary CONDITIONS column text: the carried
  /// conditions list, dot-separated; '' when the object carries
  /// none (founder payloads carry no conditions block — the
  /// renderers print `None listed`, the server's empty form,
  /// never a guess; Vera app C5 / Juno app R2).
  String get conditionsText {
    final v = patientSummary['conditions'] ?? raw['conditions'];
    if (v is List && v.isNotEmpty) {
      return [for (final e in v) _asString(e)].join(' · ');
    }
    return v is String ? v.trim() : '';
  }

  /// Patient summary KEY FACTS column lines (`label: value`):
  /// the carried keyFacts when present; otherwise composed ONLY
  /// from the scorecard's own display strings (Sleep Need from
  /// the sleep row's normal display, Usual Daily Score from the
  /// Daily Score normal display) plus the ruled care-team line.
  List<String> get keyFactLines {
    final v = patientSummary['keyFacts'];
    if (v is List && v.isNotEmpty) {
      return [for (final e in v) _asString(e)]
        ..removeWhere((s) => s.isEmpty);
    }
    if (v is String && v.trim().isNotEmpty) {
      return [
        for (final s in v.split('\n'))
          if (s.trim().isNotEmpty) s.trim(),
      ];
    }
    final out = <String>[];
    final sleep = rowByKey('sleepVsNeed');
    if (sleep != null) {
      final need = sleep.displayNormal.display
          .replaceFirst(RegExp(r' \(his Sleep Need\)$'), '');
      if (need.isNotEmpty && need != '—') out.add('Sleep Need: $need');
    }
    final score = rowByKey('dailyScore');
    if (score != null) {
      final usual = score.displayNormal.display.split(' (').first;
      if (usual.isNotEmpty && usual != '—') {
        out.add('Usual Daily Score: $usual');
      }
    }
    out.add('Care team: Brad Richards, PA-C');
    return out;
  }

  /// Ruling 6.5 care-team facts line — rendered ONLY when the
  /// object carries a next-appointment record; never carried over
  /// from a prior report.
  String? get nextAppointmentLine {
    final appt = _asMap(raw['nextAppointment']);
    if (appt == null) return null;
    // Shape as carried by the server builder's input
    // ({name, credential, dateLabel} — dateLabel pre-rendered in
    // full form); the {clinicianName, date} ISO form is also
    // accepted.
    final name = _asString(appt['clinicianName']).isNotEmpty
        ? _asString(appt['clinicianName'])
        : _asString(appt['name']);
    final cred = _asString(appt['credential']);
    final dateText = _asString(appt['dateLabel']).isNotEmpty
        ? _asString(appt['dateLabel'])
        : fullDateLabel(_asString(appt['date']));
    if (name.isEmpty || dateText.isEmpty) return null;
    return 'Next appointment: $name${cred.isEmpty ? '' : ', $cred'}, '
        '$dateText.';
  }
}

/// Juno fix-round addendum A.1 rule 4 eligibility (the server's
/// `verdictEligible`): a measure may be cited in the supporting
/// passage only when both its displays exist (neither value null,
/// neither display the dash) and its Trend is not `No data`.
bool _verdictEligible(ComputedScorecardRow r) =>
    r.trend != 'No data' &&
    r.thisWeek.value != null &&
    r.displayNormal.value != null &&
    r.thisWeek.display != '—' &&
    r.displayNormal.display != '—';

/// |Δ vs His normal| in the row's own printed comparison terms
/// (the server's `verdictDelta`): sleep compares its
/// percent-of-need against 100% (its normal is the need itself);
/// blood pressure takes the larger component delta; every other
/// measure takes the numeric difference of the carried values.
double? _verdictDelta(ComputedScorecardRow r) {
  if (r.key == 'sleepVsNeed') {
    final pct = r.thisWeek.pct;
    return pct == null ? null : (pct - 100).abs();
  }
  if (r.key == 'bloodPressure') {
    final a = r.thisWeek.value;
    final b = r.displayNormal.value;
    if (a is Map && b is Map) {
      final aSys = a['systolic'];
      final aDia = a['diastolic'];
      final bSys = b['systolic'];
      final bDia = b['diastolic'];
      if (aSys is num && aDia is num && bSys is num && bDia is num) {
        final dSys = (aSys - bSys).abs().toDouble();
        final dDia = (aDia - bDia).abs().toDouble();
        return dSys > dDia ? dSys : dDia;
      }
    }
    return null;
  }
  final a = r.thisWeek.value;
  final b = r.displayNormal.value;
  if (a is num && b is num) return (a - b).abs().toDouble();
  return null;
}

/// Juno fix-round addendum A.2 per-measure verdict templates,
/// keyed by measure — byte-exact, direction-neutral. Slots are
/// the scorecard's own display strings exactly as printed; sleep's
/// need slot is its His-normal display with the trailing
/// ` (his Sleep Need)` removed. An unknown measure key returns
/// null and is omitted: the A.1-banned generic template
/// (`His [row label] averaged …`) exists in NO branch (Vera F-2).
String? _verdictSentence(ComputedScorecardRow r) {
  final tw = r.thisWeek.display;
  final n = r.displayNormal.display;
  switch (r.key) {
    case 'dailyScore':
      return 'His Daily Score averaged $tw, against his normal of $n.';
    case 'flareDays':
      return 'He logged flares on $tw, against his normal of $n.';
    case 'headacheDays':
      return 'He logged headaches on $tw, against his normal of $n.';
    case 'restingHr':
      return 'His resting heart rate averaged $tw, against his normal of $n.';
    case 'hrv':
      return 'His HRV averaged $tw, against his normal of $n.';
    case 'sleepVsNeed':
      final need = n.replaceFirst(RegExp(r' \(his Sleep Need\)$'), '');
      return 'His sleep averaged $tw; his Sleep Need is $need.';
    case 'minutesOver100':
      return 'His heart rate was over 100 bpm for an average of $tw a day, '
          'against his normal of $n.';
    case 'minutesOver120':
      return 'His heart rate was over 120 bpm for an average of $tw a day, '
          'against his normal of $n.';
    case 'peakHr':
      return 'His peak heart rate reached $tw, against his normal of $n.';
    case 'bloodPressure':
      return 'His blood pressure was $tw, against his normal of $n.';
    default:
      return null;
  }
}

// ── Section rendering (shared by the in-app mirror + PDF) ───────

/// One rendered v2 section: ruled title + its plain-text lines.
/// The in-app mirror and the PDF parity renderer both consume
/// this single rendering, so they cannot diverge.
class WeeklyV2Section {
  final String title;
  final List<String> lines;
  const WeeklyV2Section(this.title, this.lines);
}

/// Renders the mirror sections in ruled order: Verdict, Scorecard,
/// What changed, Notable days, Patterns and avenues, Questions
/// for Brad, Day by day / Week by week. (Charts and Appendix data
/// lines are rendered by [weeklyV2AppendixSections] for the PDF
/// parity path; SPEC §5.6 keeps those as server-PDF surfaces for
/// the in-app mirror.)
///
/// ── Featured-card copy (Juno §6.1/§6.3) ────────────────────────
///
/// The eyebrow range forms of the Progress Reports screen's
/// "Latest report" card: same-month `[Mon] [D]–[D]`, cross-month
/// `[Mon] [D]–[Mon] [D]`, cross-year the full rangeShort, and
/// all-time exactly `All time`.
String eyebrowRangeLabel(ComputedMetrics m) {
  if (m.isAllTime) return 'All time';
  final start = DateTime.tryParse(m.rangeStart);
  final end = DateTime.tryParse(m.rangeEnd);
  if (start == null || end == null) return m.rangeShort;
  if (start.year != end.year) return m.rangeShort;
  if (start.month == end.month) {
    return '${_monthShort[start.month - 1]} ${start.day}–${end.day}';
  }
  return '${_monthShort[start.month - 1]} ${start.day}–'
      '${_monthShort[end.month - 1]} ${end.day}';
}

/// Juno §6.1 eyebrow template: `Last report · [eyebrowRange]
/// averages`.
String lastReportEyebrow(ComputedMetrics m) =>
    'Last report · ${eyebrowRangeLabel(m)} averages';

/// Juno §6.1 range chip: WEEKLY (R7), 30 DAYS, 90 DAYS, 180 DAYS,
/// ALL TIME (RA), CUSTOM (other RF).
String rangeChipText(ComputedMetrics m) {
  if (m.rangeClass == 'RA') return 'ALL TIME';
  if (m.rangeClass == 'R7') return 'WEEKLY';
  switch (m.rangeDays) {
    case 30:
      return '30 DAYS';
    case 90:
      return '90 DAYS';
    case 180:
      return '180 DAYS';
  }
  return 'CUSTOM';
}

/// Juno §6.3 "All reports" kind sublabels.
String reportKindSublabel(ComputedMetrics m) {
  if (m.rangeClass == 'RA') return 'All-time report';
  if (m.rangeClass == 'R7') return 'Weekly report';
  switch (m.rangeDays) {
    case 30:
      return '30-day report';
    case 90:
      return '90-day report';
    case 180:
      return '180-day report';
  }
  return 'Custom report';
}

/// The featured card's four stat tiles (Juno §6): (label, value)
/// pairs read from the report's OWN scorecard display strings —
/// the spikes tile is relabeled "Over 120 bpm" (minutes, not a
/// spike count).
List<(String, String)> featuredStatTiles(ComputedMetrics m) {
  String cell(String key) {
    for (final row in m.scorecard) {
      if (row.key == key) return row.period.display;
    }
    return '—';
  }

  return [
    ('Daily Score', cell('dailyScore')),
    ('Sleep', cell('sleepVsNeed')),
    ('Over 120 bpm', cell('minutesOver120')),
    ('HRV', cell('hrv')),
  ];
}

/// Unified Report: every range-varying label comes from the
/// object's own labels block / note fields (Juno P-2) — the
/// shipped 7-day constants are only the fallback for legacy
/// objects that carry no labels. The Patterns section renders
/// in PDF order (after Notable days, before Questions) whenever
/// the object carries a patterns block (Juno §4.2); legacy
/// objects without one render no Patterns section.
List<WeeklyV2Section> weeklyV2MirrorSections(ComputedMetrics m) {
  final verdict = WeeklyV2Section('Verdict', [
    m.headline,
    if (m.supportingPassage.isNotEmpty) m.supportingPassage,
    m.tallySentence,
    // The object's own disclaimer when carried (unified server
    // objects carry the ruled DISCLAIMER verbatim).
    (m.raw['disclaimer'] is String &&
            (m.raw['disclaimer'] as String).isNotEmpty)
        ? m.raw['disclaimer'] as String
        : weeklyV2Disclaimer,
  ]);

  final headers = <String>[
    weeklyV2ScorecardHeaders[0],
    m.periodColumnHeader,
    m.priorColumnHeader,
    weeklyV2ScorecardHeaders[3],
    weeklyV2ScorecardHeaders[4],
  ];
  final scorecardLines = <String>[
    headers.join(' | '),
    for (final def in weeklyV2ScorecardRows)
      if (m.rowByKey(def.key) case final row?)
        '${row.label} (${def.betterWhen}) | ${row.period.display} | '
            '${row.prior.display} | ${row.displayNormal.display} | ${row.trend}',
    m.normalNoteText ?? weeklyV2NormalNote,
    if (m.allTimeNoteText != null) m.allTimeNoteText!,
  ];
  final scorecard = WeeklyV2Section('Scorecard', scorecardLines);

  final changedLines = <String>['Date | Change | Status'];
  if (m.medChangesInWindow.isEmpty) {
    changedLines.add('— | ${m.noChangesText} | —');
    final recent = m.mostRecentChangeLine;
    if (recent != null) changedLines.add(recent);
  } else {
    // Juno §3f: at most the 12 most recent changes print, with
    // the ruled overflow line after the table.
    final shown = m.medChangesInWindow.length > 12
        ? m.medChangesInWindow.sublist(m.medChangesInWindow.length - 12)
        : m.medChangesInWindow;
    for (final c in shown) {
      changedLines.add('${shortDateLabel(c.changeDate)} | '
          '${medChangePhrase(c)} | ${c.kind == 'stop' ? 'Stopped' : 'Current'}');
    }
    final unlisted = m.medChangesInWindow.length - shown.length;
    if (unlisted > 0) {
      final where = m.isAllTime ? 'on record' : 'in this period';
      changedLines.add(unlisted == 1
          ? 'And 1 earlier change $where is not listed here.'
          : 'And $unlisted earlier changes $where are not listed here.');
    }
  }
  final appt = m.nextAppointmentLine;
  if (appt != null) changedLines.add(appt);
  final changed = WeeklyV2Section(m.changedSectionTitle, changedLines);

  final notable = WeeklyV2Section('Notable days', [
    for (final d in m.notableDays) d.line,
  ]);

  // A question whose fallback cannot be built from the anchor's
  // carried shape renders as '' and is OMITTED here (no
  // placeholder copy, remaining questions renumbered) — Vera F-4.
  final renderedQuestions = <String>[
    for (final a in m.questionAnchors)
      if (a.question.isNotEmpty) a.question,
  ];
  // Server objects also carry the rendered question strings
  // directly (`questions`); they win when anchors are absent.
  if (renderedQuestions.isEmpty) {
    renderedQuestions.addAll([
      for (final q in _asList(m.raw['questions'])) _asString(q),
    ]..removeWhere((q) => q.isEmpty));
  }
  final questions = WeeklyV2Section('Questions for Brad', [
    weeklyV2QuestionsForLine,
    for (var i = 0; i < renderedQuestions.length; i++)
      '${i + 1}. ${renderedQuestions[i]}',
  ]);

  // Grid: the daily grid at ≤14 days; past that the server's
  // gridRollup "Week by week" data (Juno §3a) — weekly legend,
  // coverage note, then the feeling gloss (unchanged).
  final WeeklyV2Section grid;
  if (m.gridRollupBuckets.isNotEmpty) {
    grid = WeeklyV2Section(m.gridSectionTitle, [
      'Week | ${[for (final b in m.gridRollupBuckets) b.header].join(' | ')}',
      for (final (key, label) in weeklyRollupGridRows)
        '$label | ${[for (final b in m.gridRollupBuckets) b.cellText(key)].join(' | ')}',
      m.gridRollupLegend ??
          '— means nothing was logged for that week. '
              'n/a means the value is not in the source data for that week.',
      if (m.gridRollupCoverageNote != null) m.gridRollupCoverageNote!,
      "Feeling is Tyson's Daily Summary check-in: a 1–5 rating of "
          'the day as a whole. It is not a rating of sleep.',
    ]);
  } else {
    grid = WeeklyV2Section(m.gridSectionTitle, [
      'Day | ${[for (final d in m.grid) shortDateLabel(d.date)].join(' | ')}',
      for (final (key, label) in weeklyV2GridRows)
        '$label | ${[for (final d in m.grid) gridCellText(key, d.cells[key] ?? const ComputedGridCell())].join(' | ')}',
      weeklyV2GridLegend,
    ]);
  }

  return [
    verdict,
    scorecard,
    changed,
    notable,
    if (m.patterns != null)
      WeeklyV2Section(patternsSectionTitle, m.patterns!.sectionLines),
    questions,
    grid,
  ];
}

/// Charts + Appendix data lines for the PDF parity path: chart
/// series values with their `His usual` legend (Ruling 14.1),
/// medication-change markers (Ruling 14.2 labels as carried), the
/// appendix medication list (Ruling 7) and correlations text as
/// carried — all from the same object, nothing recomputed.
List<WeeklyV2Section> weeklyV2AppendixSections(ComputedMetrics m) {
  final chartLines = <String>[];
  final series = _asMap(m.charts['series']) ?? const {};
  final normalRef = _asMap(m.charts['normalRef']) ?? const {};
  for (final e in series.entries) {
    final vals = _asList(e.value);
    if (vals.isEmpty) continue;
    // Server series points are {date, value} objects (reportV2.js
    // charts.series); scalar points are also accepted.
    final points = [
      for (final v in vals)
        if (_asMap(v) != null) _numText(_asMap(v)!['value']) else _numText(v),
    ];
    chartLines.add('${e.key}: ${points.join(', ')}');
    // Server normalRef values are raw numbers (rowVal) or a cell
    // map with a display string.
    final refRaw = normalRef[e.key];
    final refMap = _asMap(refRaw);
    if (refMap != null && refMap['display'] != null) {
      chartLines.add('His usual: ${refMap['display']}');
    } else if (refRaw is num) {
      chartLines.add('His usual: ${_numText(refRaw)}');
    }
  }
  // Grouped same-date marker labels (Ruling 14.2) when carried;
  // otherwise the per-change marker labels.
  final grouped = _asList(m.charts['medMarkerLabels']);
  if (grouped.isNotEmpty) {
    for (final marker in grouped) {
      final mm = _asMap(marker);
      if (mm != null && mm['label'] != null) {
        chartLines.add(_asString(mm['label']));
      }
    }
  } else {
    for (final marker in _asList(m.charts['medMarkers'])) {
      final mm = _asMap(marker);
      if (mm != null && mm['label'] != null) {
        chartLines.add(_asString(mm['label']));
      }
    }
  }
  final appendixLines = <String>[
    'Current Medications and Supplements',
    for (final med in m.currentMedications) med.listLine,
  ];
  final corrText = m.correlations['text'];
  if (corrText is String && corrText.isNotEmpty) {
    appendixLines.add('Correlations');
    appendixLines.add(corrText);
  }
  return [
    if (chartLines.isNotEmpty) WeeklyV2Section('Charts', chartLines),
    WeeklyV2Section('Appendix', appendixLines),
  ];
}

/// The full v2 report as plain text (title, range label, mirror
/// sections, then charts/appendix sections) — the single text the
/// PDF parity renderer flows and the tests assert against.
String buildWeeklyReportV2Text(ComputedMetrics m) {
  final b = StringBuffer()
    ..writeln(m.snapshotTitle)
    ..writeln(m.rangeLabelText);
  for (final s in [...weeklyV2MirrorSections(m), ...weeklyV2AppendixSections(m)]) {
    b
      ..writeln()
      ..writeln(s.title);
    for (final line in s.lines) {
      b.writeln(line);
    }
  }
  return b.toString();
}

/// The improvements/concerns block the designed surfaces print:
/// the server's computed block when carried, else a deterministic
/// derivation from the scorecard trends (ACCEPTANCE §4 — Better
/// rows list under Improvements, Worse rows under Areas of
/// concern, each as `Label: this period (normal …)`).
ComputedImprovementsConcerns designedImprovements(ComputedMetrics m) {
  // Spec §4: designed surfaces print the cleaned line form
  // (cleanImprovementLine), for carried and derived lines
  // alike — the model object itself stays untouched.
  if (!m.improvementsConcerns.isEmpty) {
    return ComputedImprovementsConcerns(
      better: [
        for (final l in m.improvementsConcerns.better)
          cleanImprovementLine(l),
      ],
      worse: [
        for (final l in m.improvementsConcerns.worse)
          cleanImprovementLine(l),
      ],
    );
  }
  String line(ComputedScorecardRow r) => cleanImprovementLine(
      '${r.label}: ${r.period.display} '
      '(his normal: ${r.displayNormal.display})');
  return ComputedImprovementsConcerns(
    better: [
      for (final r in m.scorecard)
        if (r.trend == 'Better') line(r),
    ],
    worse: [
      for (final r in m.scorecard)
        if (r.trend == 'Worse') line(r),
    ],
  );
}

/// Inclusive calendar-day count of [s]..[e] by calendar date, on
/// UTC-built dates (A1 M3): a local-midnight `.inDays` across a
/// spring-forward is one day short.
int _calendarDaysInclusive(DateTime s, DateTime e) =>
    DateTime.utc(e.year, e.month, e.day)
        .difference(DateTime.utc(s.year, s.month, s.day))
        .inDays +
    1;
