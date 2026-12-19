import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// R70 Daily Score — ALL user-visible score vocabulary, centralized
/// in this one file for Juno's mandatory wording pass.
///
/// The starting vocabulary is FOUNDER-SEEN: Rusty showed the
/// founder the Daily Score concept mockup on Oct 17, 2026, and he
/// approved its direction. Concept words carried over verbatim:
/// the band chip "Good" (shown at a score of 78), the component
/// chips "Good" (Sleep), "Above" (HRV), "Normal" (Resting HR),
/// the "Daily Score" label, and the sleep line format
/// "7h29m of 8h27m need". Everything else here extends that
/// vocabulary as a proposal — status:
/// CONCEPT-APPROVED-PENDING-JUNO for every string in this file.
///
/// Rules that still bind (Juno): trend-vs-own-baseline framing
/// only, no diagnostic terms, no "stress"/"recovery" claims, no
/// vendor language, no accuracy claims. Bands and chips always
/// pair a TEXT label with color — never color alone.

/// One score band: range, plain state word, token color (the Home
/// arc + chip, chart and list accents).
class DailyScoreBand {
  final String label;
  final Color color;
  const DailyScoreBand(this.label, this.color);
}

/// Bands: 80+ / 60–79 / 40–59 / below 40. The 60–79 band is the
/// concept's green "Good" (the mockup's 78). The 80+ word extends
/// the concept vocabulary one step up; Juno rules on it.
DailyScoreBand bandForScore(int score) {
  if (score >= 80) return DailyScoreBand('Great', NotelColors.success);
  if (score >= 60) return DailyScoreBand('Good', NotelColors.success);
  if (score >= 40) return DailyScoreBand('Low', NotelColors.warning);
  return DailyScoreBand('Very low', NotelColors.error);
}

/// A component status chip: word + solid fill + ink, mirroring the
/// concept's solid chips (green "Good", blue "Above", purple
/// "Normal"). [foreground] is chosen per fill for measured
/// contrast: dark ink on the bright fills, and `onPrimary` ink on
/// `primary` — the token file's chip precedent (Round 49 audit S1:
/// onPrimary on primary = 5.21:1, passing for 11sp chip text;
/// white on primary = 3.80:1 is the §0.9 exception for primary
/// BUTTON labels/glyphs only and does not cover chips — Mira
/// design pass, Oct 17, 2026, measured from the token values).
class ScoreChip {
  final String label;
  final Color background;
  final Color foreground;
  const ScoreChip(this.label, this.background, this.foreground);
}

final ScoreChip _chipGood =
    ScoreChip('Good', NotelColors.success, NotelColors.defaultBackground);
final ScoreChip _chipNormal =
    ScoreChip('Normal', NotelColors.primary, NotelColors.onPrimary);
// Juno C2 — the sleep 60–79 tier is "Fair" (info fill), NOT
// "Normal": after this change "Normal" means only "within ±2% of
// your own baseline" (the direction chips below).
final ScoreChip _chipFair =
    ScoreChip('Fair', NotelColors.info, NotelColors.defaultBackground);
final ScoreChip _chipAbove =
    ScoreChip('Above', NotelColors.info, NotelColors.defaultBackground);
final ScoreChip _chipBelow =
    ScoreChip('Below', NotelColors.warning, NotelColors.defaultBackground);
// Juno C3 — resting-HR "Below" is direction-neutral (info fill,
// identical in color to "Above"): below-baseline resting HR
// RAISES that component's score, so the warning fill contradicted
// the scoring. HRV "Below" keeps _chipBelow's warning fill.
final ScoreChip _chipBelowInfo =
    ScoreChip('Below', NotelColors.info, NotelColors.defaultBackground);
final ScoreChip _chipLow =
    ScoreChip('Low', NotelColors.warning, NotelColors.defaultBackground);
final ScoreChip _chipVeryLow =
    ScoreChip('Very low', NotelColors.error, NotelColors.defaultBackground);

/// Sleep chip, from the day's sleep component score (100 × the
/// share of personal need met, capped): the quality-word system.
ScoreChip sleepChipForScore(int componentScore) {
  if (componentScore >= 80) return _chipGood;
  if (componentScore >= 60) return _chipFair;
  if (componentScore >= 40) return _chipLow;
  return _chipVeryLow;
}

/// Deviation deadband (±%) inside which a day reads "Normal"
/// against its baseline — presentation rounding so a fraction of
/// a percent never flips the word.
const double chipNormalDeadbandPercent = 2;

/// HRV chip, from the percent deviation of today's value vs the
/// baseline median: the direction-word system (the concept's HRV
/// chip is "Above"). Direction words describe the value vs the
/// baseline; they are not good/bad judgments.
ScoreChip hrvChipForDeviation(double devPercent) {
  if (devPercent > chipNormalDeadbandPercent) return _chipAbove;
  if (devPercent < -chipNormalDeadbandPercent) return _chipBelow;
  return _chipNormal;
}

/// Resting-HR chip, same direction-word system as HRV (the
/// concept's Resting HR chip is "Normal"). "Below" for resting HR
/// means below the baseline — the word stays descriptive.
ScoreChip restingHrChipForDeviation(double devPercent) {
  if (devPercent > chipNormalDeadbandPercent) return _chipAbove;
  if (devPercent < -chipNormalDeadbandPercent) return _chipBelowInfo;
  return _chipNormal;
}

// ── Named pending + provisional (Juno ruling, Dec 10, 2026) ────
//
// Byte-exact per ~/workspace/build-score-morning-fix/JUNO-RULING.md.
// The component names are the app's own, always in the fixed
// order sleep, HRV, resting heart rate; lists compose ONLY by
// Juno's joining rule: one missing = the name alone; two =
// "{A} and {B}"; three = "{A}, {B} and {C}". No short forms.

/// The app's name for one score component (Juno's fixed names).
String scoreComponentName(DailyScoreComponent component) =>
    switch (component) {
      DailyScoreComponent.sleep => 'sleep',
      DailyScoreComponent.hrv => 'HRV',
      DailyScoreComponent.restingHr => 'resting heart rate',
    };

/// Juno's joining rule for a missing-component list, composed
/// from [scoreComponentName] in the order given (callers pass
/// the fixed component order — see [missingScoreComponents]).
String joinMissingComponents(List<DailyScoreComponent> missing) {
  final names = [for (final c in missing) scoreComponentName(c)];
  if (names.length <= 1) return names.join();
  if (names.length == 2) return '${names[0]} and ${names[1]}';
  return '${names[0]}, ${names[1]} and ${names[2]}';
}

/// Home pending line (Juno strings 1–7): set under the score
/// face while today is pending; the face keeps `--`.
String homeWaitingOnLine(List<DailyScoreComponent> missing) =>
    'Waiting on ${joinMissingComponents(missing)}';

/// Score screen pending line (Juno strings 8–14).
String scoreScreenWaitingOnLine(List<DailyScoreComponent> missing) =>
    'The score for today is waiting on ${joinMissingComponents(missing)}.';

/// Provisional marker (Juno string 15): the score screen marker
/// and the line under the Home circle while today is provisional.
const String provisionalMarker = 'Provisional';

/// Score screen line set with the provisional marker
/// (Juno string 16).
const String provisionalChangeLine = 'This score can still change.';

/// Today's score status from a store read: the score (null until two
/// legs count), whether it is provisional (scored on the minimum
/// legs), the components it is still waiting on, and whether today
/// is pending at all. Same derivation as Home's score paint; the
/// Daily Score screen uses it for its today status card, since Home's
/// corner ring shows these only in its semantics label (founder
/// ruling, Dec 18, 2026).
({
  int? score,
  bool provisional,
  List<DailyScoreComponent> missing,
  bool pending,
}) todayScoreStatus(Map<String, DailyBiometrics> all, String today) {
  final row = all[today];
  final score = row?.hasMinimumScore == true ? row!.dailyScore : null;
  final provisional =
      score != null && row!.scoreLegCount == dailyScoreMinimumLegs;
  final missing = provisional
      ? [
          if (row.scoreSleep == null) DailyScoreComponent.sleep,
          if (row.scoreHrv == null) DailyScoreComponent.hrv,
          if (row.scoreRestingHr == null) DailyScoreComponent.restingHr,
        ]
      : score == null
          ? missingScoreComponents(all, today)
          : const <DailyScoreComponent>[];
  final pending = provisional ||
      (score == null &&
          (missing.length < DailyScoreComponent.values.length ||
              all.values.any((r) => r.hasMinimumScore)));
  return (
    score: score,
    provisional: provisional,
    missing: missing,
    pending: pending,
  );
}
