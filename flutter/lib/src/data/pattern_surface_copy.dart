/// Patterns surface copy (patterns-surface package, Dec 2026).
///
/// RULED copy: Juno's binding Patterns surface ruling of Dec 11,
/// 2026 (JUNO-RULING-PATTERNS.md). Every string here is byte-exact
/// to that ruling's numbered final string set; any delta goes back
/// to Juno. Guardrails: association verbs only ("showed up",
/// "averaged", "logged"), never a causal verb; no diagnosis,
/// prediction, prevention or advice; every number paired with its
/// day count; counts, never a percentage; no dash of any kind.
/// User-entered names (symptom chips, habit titles) render inside
/// straight double quotes. Medication factors are withheld from
/// this surface (C9). Ruled strings reused on the surface stay in
/// correlation_copy.dart and are imported, never retyped here.
library;

import 'pattern_surface.dart';

// ── Tabs ───────────────────────────────────────────────────────────

const String patternTabFeeling = 'Feeling';
const String patternTabSleep = 'Sleep';
const String patternTabSpikes = 'Spikes';
const String patternTabSymptoms = 'Symptoms';
const String patternTabDailyScore = 'Daily Score';

String patternTabLabel(PatternOutcome o) => switch (o) {
  PatternOutcome.feeling => patternTabFeeling,
  PatternOutcome.sleep => patternTabSleep,
  PatternOutcome.spikes => patternTabSpikes,
  PatternOutcome.symptoms => patternTabSymptoms,
};

/// Outcome-tab intro, followed on screen by the ruled
/// correlationCaption.
const String patternOutcomeIntro =
    'Tabs compares days with and without some of the things you track.';

// ── States ─────────────────────────────────────────────────────────

const String patternNoSnapshotYet = 'Tabs has not compared your days yet.';

const String patternTabEmpty =
    'Nothing to compare on this tab yet. Each comparison needs at least 5 days with a thing and 5 days without it, and 14 days in total.';

const String patternPremiumLocked =
    'The comparisons on this tab are part of Premium.';

// ── Rows ───────────────────────────────────────────────────────────

/// The row's subject clause, per factor kind.
String patternFactorSubject(PatternFactorKind kind, String name) =>
    switch (kind) {
      PatternFactorKind.sleepShort => 'After nights under 6 hours of sleep',
      PatternFactorKind.spikeDay => 'On days with a heart-rate spike',
      PatternFactorKind.flare => 'On days you logged a flare',
      PatternFactorKind.migraine => 'On days you logged a migraine',
      PatternFactorKind.symptom => 'On days you logged "$name"',
      PatternFactorKind.habit => 'On days you checked off "$name"',
    };

String _one(double v) => v.toStringAsFixed(1);

/// Compact sleep duration (founder's standing house rule, as the
/// Daily Score cards render it): 352 minutes -> `5h52m`.
String _compactSleep(double minutes) {
  final total = minutes.round();
  return '${total ~/ 60}h${total % 60}m';
}

/// The comparison sentence for one row.
String patternRowSentence(PatternOutcome o, PatternRow r) {
  final subject = patternFactorSubject(r.kind, r.name);
  switch (o) {
    case PatternOutcome.feeling:
      return '$subject, your feeling rating averaged ${_one(r.meanWith!)} out of 5, compared with ${_one(r.meanWithout!)} on other days.';
    case PatternOutcome.sleep:
      return '$subject, your sleep the night after averaged ${_compactSleep(r.meanWith!)}, compared with ${_compactSleep(r.meanWithout!)} after other days.';
    case PatternOutcome.spikes:
      return '$subject, heart-rate spikes averaged ${_one(r.meanWith!)} a day, compared with ${_one(r.meanWithout!)} on other days.';
    case PatternOutcome.symptoms:
      return '$subject, symptoms were logged on ${r.xWith} of ${r.nWith} days, compared with ${r.xWithout} of ${r.nWithout} other days.';
  }
}

/// The honesty-furniture line every row carries.
String patternRowDaysLine(PatternRow r) =>
    '${r.daysCompared} days compared · ${r.nWith} with, ${r.nWithout} without';

// ── Lead card ──────────────────────────────────────────────────────

const String patternHardDaysTitle =
    'What showed up more often on your hard days';

String patternHardDaysSubtitle(int hardDays, int ratedDays) =>
    'Hard days are days you rated your feeling 1 or 2 out of 5. You had $hardDays in the last 90 days, out of $ratedDays days rated.';

/// Below the card floor (5 hard, 5 other, 14 rated in total), with
/// the real counts so far.
String patternHardDaysBelowFloor(int hardDays, int otherDays) =>
    'Hard days are days you rated your feeling 1 or 2 out of 5. This card needs at least 5 hard days and 5 other rated days in the last 90 days, and 14 rated days in total. Hard days so far: $hardDays. Other rated days so far: $otherDays.';

/// Renders under the subtitle only when the card lists factors: it
/// discloses the card's ranking basis and cap (Juno S1) and why a
/// line's hard-day total can be lower than the subtitle's (C12).
const String patternHardDaysListNote =
    'This card shows up to 3 things, listed by how many hard days each was on. Each line counts only the days that thing could be counted on.';

const String patternHardDaysNoneShared =
    'None of the things Tabs compared showed up more often on your hard days than on your other days.';

String _hardPhrase(PatternFactorKind kind, String name) => switch (kind) {
  PatternFactorKind.sleepShort => 'came after under 6 hours of sleep',
  PatternFactorKind.spikeDay => 'had a heart-rate spike',
  PatternFactorKind.flare => 'had a flare logged',
  PatternFactorKind.migraine => 'had a migraine logged',
  PatternFactorKind.symptom => 'had "$name" logged',
  PatternFactorKind.habit => 'had "$name" checked off',
};

/// `{x} of {n} hard days {phrase}`.
String patternHardDayFactorLine(HardDayFactor f) =>
    '${f.hardWith} of ${f.hardAssessable} hard days ${_hardPhrase(f.kind, f.name)}';

/// The paired base-rate line, always shown under the factor line.
String patternHardDayOtherLine(HardDayFactor f) =>
    'compared with ${f.otherWith} of ${f.otherAssessable} other days';

/// Static strings, for copy-lint sweeps (formatters are linted
/// through their outputs in tests).
const List<String> patternSurfaceStaticStrings = [
  patternTabFeeling,
  patternTabSleep,
  patternTabSpikes,
  patternTabSymptoms,
  patternTabDailyScore,
  patternOutcomeIntro,
  patternNoSnapshotYet,
  patternTabEmpty,
  patternPremiumLocked,
  patternHardDaysTitle,
  patternHardDaysListNote,
  patternHardDaysNoneShared,
];
