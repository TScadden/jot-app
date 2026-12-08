/// Patterns surface copy (patterns-surface package, Dec 2026).
///
/// EVERY string in this file is PROPOSED copy, pending crew Juno's
/// binding ruling. Guardrails it was written to: association verbs
/// only ("showed up", "averaged", "logged"), never a causal verb;
/// no diagnosis, prediction, prevention or advice; every number
/// paired with its day count; counts, never a percentage. Ruled
/// strings reused on the surface stay in correlation_copy.dart and
/// are imported, never retyped here.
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
    'Tabs compares days with and without each thing you track.';

// ── States ─────────────────────────────────────────────────────────

const String patternNoSnapshotYet =
    'Patterns appear here once Tabs has enough days to compare. Keep logging and check back.';

const String patternTabEmpty =
    'Nothing to compare here yet. A pattern needs at least 5 days with something and 5 without, 14 days in all.';

const String patternPremiumLocked =
    'Your patterns by outcome are part of Premium.';

// ── Rows ───────────────────────────────────────────────────────────

/// The row's subject clause, per factor kind.
String patternFactorSubject(PatternFactorKind kind, String name) =>
    switch (kind) {
      PatternFactorKind.sleepShort => 'After nights under 6 hours of sleep',
      PatternFactorKind.spikeDay => 'On days with a heart-rate spike',
      PatternFactorKind.flare => 'On days you logged a flare',
      PatternFactorKind.migraine => 'On days you logged a migraine',
      PatternFactorKind.symptom => 'On days you logged $name',
      PatternFactorKind.medication => 'On days you logged taking $name',
      PatternFactorKind.habit => 'On days you logged $name',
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
      return '$subject, your feeling averaged ${_one(r.meanWith!)} out of 5 vs ${_one(r.meanWithout!)} on other days.';
    case PatternOutcome.sleep:
      return '$subject, your sleep that night averaged ${_compactSleep(r.meanWith!)} vs ${_compactSleep(r.meanWithout!)} on other days.';
    case PatternOutcome.spikes:
      return '$subject, heart-rate spikes averaged ${_one(r.meanWith!)} a day vs ${_one(r.meanWithout!)} on other days.';
    case PatternOutcome.symptoms:
      return '$subject, symptoms were logged on ${r.xWith} of ${r.nWith} days vs ${r.xWithout} of ${r.nWithout} other days.';
  }
}

/// The honesty-furniture line every row carries.
String patternRowDaysLine(PatternRow r) =>
    '${r.daysCompared} days compared · ${r.nWith} with, ${r.nWithout} without';

// ── Lead card ──────────────────────────────────────────────────────

const String patternHardDaysTitle = 'What your hard days have in common';

String patternHardDaysSubtitle(int hardDays, int ratedDays) =>
    'Hard days are days you rated your feeling 1 or 2 out of 5. You had $hardDays in the last 90 days, out of $ratedDays days rated.';

const String patternHardDaysBelowFloor =
    'Once you have at least 5 hard days and 5 other days logged, this card shows what your hard days have in common.';

const String patternHardDaysNoneShared =
    'No single thing showed up on your hard days more often than on your other days.';

String _hardPhrase(PatternFactorKind kind, String name) => switch (kind) {
  PatternFactorKind.sleepShort => 'came after under 6 hours of sleep',
  PatternFactorKind.spikeDay => 'had a heart-rate spike',
  PatternFactorKind.flare => 'had a flare logged',
  PatternFactorKind.migraine => 'had a migraine logged',
  PatternFactorKind.symptom => 'had $name logged',
  PatternFactorKind.medication => 'had a logged dose of $name',
  PatternFactorKind.habit => 'had $name logged',
};

/// `{x} of {n} hard days {phrase}`.
String patternHardDayFactorLine(HardDayFactor f) =>
    '${f.hardWith} of ${f.hardAssessable} hard days ${_hardPhrase(f.kind, f.name)}';

/// The paired base-rate line, always shown under the factor line.
String patternHardDayOtherLine(HardDayFactor f) =>
    '${f.otherWith} of ${f.otherAssessable} other days';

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
  patternHardDaysBelowFloor,
  patternHardDaysNoneShared,
];
