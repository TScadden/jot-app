/// Blood pressure against published norms: where a reading sits in the
/// standard adult categories, and what is typical for people of the
/// same age and sex.
///
/// Two different questions live here, and the UI must never blur them:
///
/// - **Healthy range** — the adult categories (Normal / Elevated /
///   Stage 1 / Stage 2 / very high), which do NOT change with age.
///   Source: American Heart Association / ACC 2017 guideline
///   categories, as published at heart.org "Understanding blood
///   pressure readings".
/// - **Typical for your age** — the measured population average for
///   the person's age band and sex. Source: CDC/NCHS National Health
///   Statistics Reports No. 35 (March 2011), tables 3, 4, 6 and 7,
///   pooled NHANES 2001-2008, all adults regardless of hypertension
///   status.
///
/// Average is not the same as healthy, and at older ages it is not
/// even close: the published average for US women aged 60+ is
/// 139/68, which the categories call stage 1 hypertension. Anything
/// that shows the age average has to show the category beside it, or
/// it tells an older user their hypertension is fine.
library;

/// The sexes the published table reports. The source has two columns;
/// it cannot answer for anyone else, and guessing would be worse than
/// saying nothing.
enum BpNormSex { male, female }

/// Reads the profile's free-text gender field. Null for anything the
/// published table cannot speak to, including an empty field — the UI
/// then shows the categories alone.
BpNormSex? bpNormSexFrom(String? gender) {
  final g = (gender ?? '').trim().toLowerCase();
  if (g.isEmpty) return null;
  const male = {'m', 'male', 'man', 'men', 'boy'};
  const female = {'f', 'female', 'woman', 'women', 'girl'};
  if (male.contains(g)) return BpNormSex.male;
  if (female.contains(g)) return BpNormSex.female;
  return null;
}

/// One published average, with the band and group it belongs to.
class BpAgeNorm {
  final int systolic;
  final int diastolic;

  /// "18-39", "40-59", "60 and over".
  final String ageBand;

  /// "men", "women".
  final String group;

  const BpAgeNorm({
    required this.systolic,
    required this.diastolic,
    required this.ageBand,
    required this.group,
  });

  /// "men 40-59".
  String get label => '$group $ageBand';
}

/// The published averages, exactly as the source reports them — the
/// bands are the source's own, and are not subdivided here. The
/// 18-and-over rows of that report are age-adjusted and so are not
/// usable as an age norm; they are left out.
const Map<BpNormSex, List<({int minAge, int? maxAge, int sys, int dia})>>
    _normTable = {
  BpNormSex.male: [
    (minAge: 18, maxAge: 39, sys: 119, dia: 70),
    (minAge: 40, maxAge: 59, sys: 124, dia: 77),
    (minAge: 60, maxAge: null, sys: 133, dia: 69),
  ],
  BpNormSex.female: [
    (minAge: 18, maxAge: 39, sys: 110, dia: 68),
    (minAge: 40, maxAge: 59, sys: 122, dia: 74),
    (minAge: 60, maxAge: null, sys: 139, dia: 68),
  ],
};

String _bandLabel(int minAge, int? maxAge) =>
    maxAge == null ? '$minAge and over' : '$minAge-$maxAge';

/// The published average for this age and sex, or null when the
/// source cannot answer: no age, no recognised sex, or an age under
/// 18 (the report covers adults only, and children's blood pressure
/// is read against height-and-age percentiles, not an adult average).
BpAgeNorm? bpAgeNorm(int? age, BpNormSex? sex) {
  if (age == null || sex == null) return null;
  if (age < 18 || age > 120) return null;
  for (final row in _normTable[sex]!) {
    final maxAge = row.maxAge;
    if (age >= row.minAge && (maxAge == null || age <= maxAge)) {
      return BpAgeNorm(
        systolic: row.sys,
        diastolic: row.dia,
        ageBand: _bandLabel(row.minAge, row.maxAge),
        group: sex == BpNormSex.male ? 'men' : 'women',
      );
    }
  }
  return null;
}

/// Where a reading sits against its age norm.
enum BpNormStanding { above, below, typical }

/// The band a reading must leave before it counts as above or below
/// a reference pair, in mmHg. Day-to-day blood pressure moves a few
/// points on its own, so a tighter band would call noise a change.
/// One constant: the personal-average indicator on the screen and
/// the age comparison here must never judge off different bands.
const int bpTrendBandMmHg = 5;

/// How far the two numbers may move in OPPOSITE directions and still
/// be called typical. Opposite moves of about the same size usually
/// mean nothing ("+8 / -8"), but a wide gap between systolic and
/// diastolic is itself a finding: 160/46 against a 124/77 average is
/// +36 / -31, which balances out on paper and is not remotely
/// typical. Past this, the bigger move decides as usual.
const int bpOpposedCapMmHg = 15;

/// Above / below / about a reference pair. Both numbers count, and
/// the one that moved further decides; opposite moves of about the
/// same size, while both stay inside [bpOpposedCapMmHg], read as
/// typical, because calling "+8 / -8" above would contradict its own
/// numbers.
BpNormStanding bpStandingAgainst(
    int systolic, int diastolic, int refSystolic, int refDiastolic) {
  final dSys = systolic - refSystolic;
  final dDia = diastolic - refDiastolic;
  if (dSys.abs() <= bpTrendBandMmHg && dDia.abs() <= bpTrendBandMmHg) {
    return BpNormStanding.typical;
  }
  final opposed = (dSys > 0 && dDia < 0) || (dSys < 0 && dDia > 0);
  if (opposed &&
      dSys.abs() <= bpOpposedCapMmHg &&
      dDia.abs() <= bpOpposedCapMmHg &&
      (dSys.abs() - dDia.abs()).abs() <= bpTrendBandMmHg) {
    return BpNormStanding.typical;
  }
  final lead = dSys.abs() >= dDia.abs() ? dSys : dDia;
  return lead >= 0 ? BpNormStanding.above : BpNormStanding.below;
}

/// Where a reading sits against the published average for its group.
BpNormStanding bpNormStanding(int systolic, int diastolic, BpAgeNorm norm) =>
    bpStandingAgainst(systolic, diastolic, norm.systolic, norm.diastolic);

/// "Above average for men 40-59" / "Below …" / "About average for …".
String bpNormStandingLine(BpNormStanding standing, BpAgeNorm norm) =>
    switch (standing) {
      BpNormStanding.above => 'Above average for ${norm.label}',
      BpNormStanding.below => 'Below average for ${norm.label}',
      BpNormStanding.typical => 'About average for ${norm.label}',
    };

/// The adult categories. Age plays no part in them.
///
/// [low] is not one of the guideline's own categories — the
/// guideline names no low band — but under 90 / 60 is the commonly
/// published threshold for low blood pressure, and leaving it out
/// would have the card call 85/50 "the standard adult range". Low
/// readings are the direction that affects the POTS and
/// dysautonomia users this app is largely for, so they are named.
enum BpCategory { low, normal, elevated, stage1, stage2, veryHigh }

/// The category a reading falls in, by the published cutoffs. The
/// higher of the two numbers decides, which is how the categories are
/// written ("or", not "and", from stage 1 up).
BpCategory bpCategoryFor(int systolic, int diastolic) {
  if (systolic > 180 || diastolic > 120) return BpCategory.veryHigh;
  if (systolic >= 140 || diastolic >= 90) return BpCategory.stage2;
  if (systolic >= 130 || diastolic >= 80) return BpCategory.stage1;
  if (systolic >= 120) return BpCategory.elevated;
  // Checked after the high bands: a reading like 145/55 is a high
  // one, and naming it low would bury that.
  if (systolic < 90 || diastolic < 60) return BpCategory.low;
  return BpCategory.normal;
}

/// The short name shown on the card.
String bpCategoryLabel(BpCategory c) => switch (c) {
      BpCategory.low => 'Low',
      BpCategory.normal => 'Normal range',
      BpCategory.elevated => 'Elevated',
      BpCategory.stage1 => 'High — stage 1',
      BpCategory.stage2 => 'High — stage 2',
      BpCategory.veryHigh => 'Very high',
    };

/// The one line under the category. Describes where the numbers fall
/// and what the usual next step is; it never tells the user what they
/// have, because a reading is not a diagnosis.
String bpCategoryDetail(BpCategory c) => switch (c) {
      BpCategory.low =>
        'Under 90 / 60. Worth mentioning to a doctor, especially with '
            'dizziness or fainting.',
      BpCategory.normal => 'Under 120 / 80, the standard adult range.',
      BpCategory.elevated =>
        'Systolic 120-129. Worth keeping an eye on; nothing to treat yet.',
      BpCategory.stage1 =>
        '130-139 or 80-89. Readings here are worth raising with a doctor.',
      BpCategory.stage2 =>
        '140 / 90 or higher. Worth raising with a doctor.',
      BpCategory.veryHigh =>
        'Over 180 / 120. If a repeat reading agrees, seek medical care now.',
    };

/// Shown wherever a category or an average appears.
const String bpNormDisclaimer =
    'General ranges, not a diagnosis. One reading on its own says little — '
    'talk to a doctor about your numbers.';

/// Shown in place of the average when the profile holds no age or
/// sex at all, so the user can do something about it.
const String bpNormMissingProfile =
    'Add your age and sex in Settings to see what is average for people '
    'your age.';

/// Shown instead when the profile DOES carry both and the published
/// table still cannot answer — an age under 18, or a sex its two
/// columns do not cover. Asking those users to "add your age" would
/// send them after something they have already entered.
const String bpNormNoMatchingGroup =
    'The published averages cover men and women aged 18 and over, so '
    'there is no group here to compare with.';

/// Why the average sits beside the category and never replaces it.
const String bpNormAverageCaveat =
    'Average is not the same as healthy — blood pressure rises with age '
    'across the population.';
