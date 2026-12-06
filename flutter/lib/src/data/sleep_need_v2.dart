/// Sleep Need Estimator v2 (build package Dec 2026; design +
/// backtest: ~/workspace/build-sleep-need-v2/SPEC.md, BACKTEST.md).
///
/// Replaces the R70 estimator (sleep_need.dart) with the
/// research-supported shape: a satiation-anchored BASELINE need
/// `N` (slow-moving, weekly updates, ±10 min/week) kept strictly
/// separate from TONIGHT'S TARGET (baseline + a capped spread of
/// a persistent debt ledger + strain − today's naps). R70 mixed
/// the two into one number; the report-fixes diagnosis showed the
/// cost (three surfaces printing three different "Sleep Needs"
/// from one series).
///
/// THE TWO NUMBERS (founder decision Dec 5, 2026 — ONE number):
/// the user sees ONE number, tonight's target. The baseline stays
/// internal: it feeds the math and is stored as its own snapshot
/// column, but no user surface presents it as a second Sleep Need
/// figure. `sleep_need_minutes` keeps meaning TonightNeed
/// everywhere (snapshot contract, SPEC §1).
///
/// TIERS (SPEC §3): Tier 1 satiation (weight 1.0) — ships
/// DORMANT: it activates per-user only when alarm/context inputs
/// (alarmFree / timeInBed / efficiency) are supplied; no caller
/// supplies them yet, so the tier contributes nothing in
/// production today. Tier 2 function plateau — ships DARK and
/// has NO input in this API at all (AMENDMENT B: Daily Score is
/// barred as the function input; no stored proxy may be wired
/// in). Tier 3 (weight 0.25): max(P90 of TST over the trailing
/// 90 CALENDAR days, age prior), prior entering as a pseudo-tier
/// with weight 30/(30+n).
///
/// LEDGERS (SPEC §4): two timescales, D_fast (decay 0.35/day,
/// sleepiness messaging) and D_slow (decay 0.90/day, the
/// displayed debt + TonightNeed input); surplus credit 0.6;
/// internal clamp 1,800 min (AMENDMENT A — the research's 600
/// clamp saturates for the most-indebted users); display caps
/// the debt at "10h or more" past 600.
///
/// OUTLIER GUARD (AMENDMENT C): a night is excluded from tiers
/// and ledgers when (B1) two stored sources disagree by >60 min,
/// or (B2) its TST is <50% of the trailing 28-night median while
/// the next night rebounds >150% of it. Exclusion is DERIVED on
/// every replay from the current inputs, never stored — so a
/// night whose sources later agree within 60 min re-enters
/// automatically (D5), and already-written snapshots are never
/// rewritten (scores are write-once; corrections flow through
/// the weekly update like any new evidence).
///
/// HRV / RHR (SPEC §6): veto only, never arithmetic. Two
/// consecutive off-baseline mornings (HRV >1 SD below, or
/// resting HR >1 SD above, the trailing-30-day personal
/// baseline) whose nights both met their target exclude those
/// nights from tier windows, block baseline step-DOWNS while
/// fresh, and hold "debt cleared" false. HRV/RHR values never
/// enter a minute computation.
///
/// NAPS (founder decision Dec 5, 2026): a sleep session starting
/// in the 10:00–19:00 local window is a nap (see
/// classifyNapSessions in health_connect_service.dart). Nap
/// minutes credit tonight's target 1:1 and pay the ledgers down
/// (the nap portion of a surplus credits D_fast in full, D_slow
/// at the standard 0.6). Tonight's target never drops below
/// 390 min (the SPEC §5/§7 display floor) no matter how long the
/// nap; without naps the target never goes below the baseline
/// (spread and strain are ≥ 0). A nap ending at or after 17:00
/// raises the late-nap warning banner by tonight's target — the
/// credit stands regardless.
///
/// TONIGHT CAP reconciliation: SPEC §5 adds strain on top of
/// the spread, while ACCEPTANCE N1 caps TonightNeed − N at +90;
/// the build caps the SUM (spread + strain) at +90 so both hold.
///
/// This file is pure: inputs are plain per-night values, output
/// is plain values. The replay is causal — the outputs for a
/// night derive only from nights before it (the outlier guard's
/// B2 branch and the veto use the night itself and, for B2, the
/// next night, exactly as the stored-snapshot convention allows:
/// a night's OWN snapshot is written the morning after, and
/// corrections flow forward, never backward).
library;

import 'dart:math' as math;

/// Age-band population priors (SPEC §3; centres evidence-informed,
/// exact values ENGINEERING JUDGMENT). Under 18 uses the 18–25
/// band (the SPEC is silent; closest band, documented here).
int sleepNeedPriorForAge(int ageYears) {
  if (ageYears >= 65) return 450;
  if (ageYears >= 26) return 480;
  return 495;
}

/// Prior used when the user's age is unknown to the caller: the
/// 26–64 band centre. Documented fallback, never a per-user
/// claim.
const int sleepNeedPriorUnknownAge = 480;

/// Display bounds for the baseline (SPEC §3): [6.5h, 10.5h].
const int sleepNeedBoundLowMinutes = 390;
const int sleepNeedBoundHighMinutes = 630;

/// Below 7h requires Tier-1 satiation evidence at that level
/// PLUS plateau-level function evidence (SPEC §3). Tier 2 ships
/// dark, so function evidence cannot exist in this build and the
/// floor binds whenever the combination falls below it.
const int sleepNeedFloorMinutes = 420;

/// First personalised display after this many nights of history.
const int sleepNeedMinHistoryNights = 14;

/// Shipped-binary marker for this estimator: the value is
/// consumed on a live path (the Sleep screen's definition-change
/// notice keys its dismissal storage off it), so its presence in
/// the shipped binary's strings proves the v2 path shipped — the
/// batch ship gate checks for it per ABI, with the previous
/// build as the zero-hit control.
const String sleepNeedV2Marker = 'sleep_need_v2';

/// Internal ledger clamp (AMENDMENT A).
const double sleepNeedLedgerClampMinutes = 1800;

/// Displayed debt caps at "10h or more" past this ledger value
/// (SPEC §8.6).
const int sleepNeedDebtDisplayCapMinutes = 600;

/// Ledger constants (SPEC §4; decay shape evidence-backed, exact
/// constants ENGINEERING JUDGMENT — no literature values exist).
const double sleepNeedDecayFast = 0.35;
const double sleepNeedDecaySlow = 0.90;
const double sleepNeedSurplusCredit = 0.6;

/// TonightNeed spread of D_slow and the total above-baseline cap.
const double sleepNeedSpreadFactor = 0.33;
const int sleepNeedTonightCapMinutes = 90;

/// Strain adjustment range (SPEC §5; JUDGMENT — no published
/// dose exists). 0 when no activity data.
const int sleepNeedStrainMaxMinutes = 30;

/// Tier weights (SPEC §3; JUDGMENT).
const double sleepNeedTier1Weight = 1.0;
const double sleepNeedTier3Weight = 0.25;

/// Prior pseudo-count (SPEC §3 shrinkage shape; the constant is
/// the backtest operationalization).
const double sleepNeedPriorPseudoCount = 30;

/// Weekly displayed-baseline movement cap (SPEC §3).
const double sleepNeedWeeklyStepCapMinutes = 10;

/// Tier-3 window: trailing 90 CALENDAR days (SPEC §3 pin).
const int sleepNeedTier3WindowDays = 90;

/// Tier-1 satiation lookback (SPEC §3).
const int sleepNeedTier1WindowDays = 180;

/// One night of estimator input. [date] is the row/wake date
/// ("YYYY-MM-DD"): the night that ENDED that morning.
class SleepNeedV2Night {
  final String date;

  /// Total asleep minutes attributed to this date (all sessions
  /// by wake date, as the store carries them). Must be > 0 — a 0
  /// is a failed read (founder zero rule) and callers exclude
  /// such nights before replay, exactly as R70 did.
  final int tstMinutes;

  /// A second source's TST for the same night, when one exists
  /// (outlier guard branch B1). Null = single-source night.
  final int? altTstMinutes;

  /// Asleep minutes from sessions STARTING in the nap window
  /// (10:00–19:00 local) on this calendar date. These minutes
  /// are already inside [tstMinutes] (their wake date is this
  /// date); the estimator re-attributes them to this date's
  /// 24h cycle (see the cycle rule in [replaySleepNeedV2]).
  final int napMinutes;

  /// Any nap starting on this date ends at or after 17:00 local
  /// (the late-nap banner condition for that evening's target).
  final bool napEndsLate;

  /// Overnight HRV (RMSSD ms) and resting HR for this morning,
  /// when present (veto inputs only — never arithmetic).
  final double? hrvMs;
  final int? restingHrBpm;

  /// This calendar day's activity (kcal), the strain input for
  /// the FOLLOWING night's target. Null = no activity data.
  final int? caloriesKcal;

  /// Illness / travel / schedule-change tag: the night is
  /// excluded from all tiers and ledgers, and a weekly update
  /// falling on it does not move the baseline (SPEC §3).
  final bool tagged;

  /// Tier-1 context (dormant until capture exists): the night
  /// was alarm-free with no obligation wake.
  final bool? alarmFree;

  /// Tier-1 context: time in bed (minutes) and sleep efficiency
  /// (0..1) for the night.
  final int? timeInBedMinutes;
  final double? efficiency;

  const SleepNeedV2Night({
    required this.date,
    required this.tstMinutes,
    this.altTstMinutes,
    this.napMinutes = 0,
    this.napEndsLate = false,
    this.hrvMs,
    this.restingHrBpm,
    this.caloriesKcal,
    this.tagged = false,
    this.alarmFree,
    this.timeInBedMinutes,
    this.efficiency,
  });

  /// The night's 24h-cycle sleep once naps are re-attributed:
  /// this date's naps belong to the NEXT cycle (they happen
  /// after this morning), and yesterday's naps belong to this
  /// one. [yesterdayNapMinutes] is the previous calendar day's
  /// [napMinutes] (0 when that day has no record).
  int cycleTst(int yesterdayNapMinutes) =>
      tstMinutes - napMinutes + yesterdayNapMinutes;
}

/// The estimator's outputs for one night, computed from the
/// nights BEFORE it (plus its own row for the ledger/veto state
/// after it).
class SleepNeedV2NightResult {
  final String date;

  /// Displayed baseline N in force for this night (minutes,
  /// unrounded); null before the first personalised display.
  final double? baselineMinutes;

  /// Tonight's target for this night (SPEC §5 as reconciled in
  /// the file header); null when [baselineMinutes] is null.
  final double? tonightNeedMinutes;

  /// Raw (pre-weekly-clamp) combined target for this night.
  final double? rawTargetMinutes;

  /// Ledger state AFTER this night (unchanged when the night
  /// was excluded or tagged).
  final double debtFastMinutes;
  final double debtSlowMinutes;

  /// True when Tier 1 is present and calibrated (≥7 qualifying
  /// nights across ≥2 runs); false = PROVISIONAL (SPEC §7).
  final bool calibrated;

  /// ± half-range in force: 30 calibrated / 60 provisional;
  /// null before the first display.
  final int? halfRangeMinutes;

  /// Outlier-guard exclusion for this night (AMENDMENT C).
  final bool excluded;
  final String? exclusionBranch; // 'sourceMismatch' | 'partialNight'

  /// The HRV/RHR veto is fresh as of this morning (SPEC §6).
  final bool vetoActive;

  /// Debt reads as cleared (ledger at zero and no fresh veto).
  final bool debtCleared;

  /// Consecutive nights, ending with this one, on which the
  /// tonight cap bound (AMENDMENT D disclosure counter).
  final int capBindingStreak;

  /// Running count of excluded nights up to and including this
  /// one (provenance).
  final int excludedNightsSoFar;

  const SleepNeedV2NightResult({
    required this.date,
    required this.baselineMinutes,
    required this.tonightNeedMinutes,
    required this.rawTargetMinutes,
    required this.debtFastMinutes,
    required this.debtSlowMinutes,
    required this.calibrated,
    required this.halfRangeMinutes,
    required this.excluded,
    required this.exclusionBranch,
    required this.vetoActive,
    required this.debtCleared,
    required this.capBindingStreak,
    required this.excludedNightsSoFar,
  });
}

/// The current (live) estimate: tonight's target for the night
/// that starts this evening, from all recorded nights plus
/// today's naps / activity.
class SleepNeedV2Current {
  /// Displayed baseline in force (null = still calibrating).
  final double? baselineMinutes;
  final double? tonightNeedMinutes;
  final double debtFastMinutes;
  final double debtSlowMinutes;
  final bool calibrated;
  final int? halfRangeMinutes;
  final bool vetoActive;
  final bool debtCleared;
  final int capBindingStreak;

  /// A nap today ends at or after 17:00 — show the late-nap
  /// warning banner by tonight's target (founder decision).
  final bool lateNapToday;

  /// Excluded nights in the replay so far (provenance).
  final int excludedNights;

  const SleepNeedV2Current({
    required this.baselineMinutes,
    required this.tonightNeedMinutes,
    required this.debtFastMinutes,
    required this.debtSlowMinutes,
    required this.calibrated,
    required this.halfRangeMinutes,
    required this.vetoActive,
    required this.debtCleared,
    required this.capBindingStreak,
    required this.lateNapToday,
    required this.excludedNights,
  });
}

/// A full causal replay plus the live current estimate.
class SleepNeedV2Replay {
  final List<SleepNeedV2NightResult> nights;
  final SleepNeedV2Current current;
  const SleepNeedV2Replay({required this.nights, required this.current});
}

/// Parses a "YYYY-MM-DD" date key to a UTC midnight. Every date in
/// this estimator is a calendar date, never an instant: doing the
/// arithmetic on UTC midnights makes difference/window/cadence math
/// exact calendar math in any host time zone. Local midnights would
/// step by epoch duration across DST transitions (a 90-day window
/// ending Dec 4 would start Sep 5 01:00 across the Nov 1 fall-back
/// and drop the Sep 5 night), which made the replay disagree with
/// the build harness on DST-crossing windows under
/// TZ=America/Denver (batch gate finding, Dec 6, 2026).
DateTime _parseDate(String s) {
  final datePart = s.split('T').first.split(' ').first;
  final p = datePart.split('-');
  return DateTime.utc(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
}

String _dateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Linear-interpolation percentile (the backtest harness's
/// method; R70 used nearest-rank — v2 does not).
double _percentile(List<int> values, double q) {
  final s = [...values]..sort();
  final k = (s.length - 1) * q;
  final lo = k.floor();
  final hi = k.ceil();
  if (lo == hi) return s[lo].toDouble();
  return s[lo] * (hi - k) + s[hi] * (k - lo);
}

double _median(List<int> values) {
  final s = [...values]..sort();
  final mid = s.length ~/ 2;
  if (s.length.isOdd) return s[mid].toDouble();
  return (s[mid - 1] + s[mid]) / 2;
}

double _mean(List<double> values) =>
    values.reduce((a, b) => a + b) / values.length;

/// Population standard deviation (the build harness's pstdev).
double _pstdev(List<double> values, double mean) {
  var acc = 0.0;
  for (final v in values) {
    final d = v - mean;
    acc += d * d;
  }
  return math.sqrt(acc / values.length);
}

/// Outlier-guard exclusions over the whole series (AMENDMENT C).
/// Derived fresh on every replay from the current inputs — a
/// night whose sources later agree re-enters on its own (D5).
Map<String, String> _computeExclusions(List<SleepNeedV2Night> nights) {
  final out = <String, String>{};
  for (var i = 0; i < nights.length; i++) {
    final n = nights[i];
    final alt = n.altTstMinutes;
    if (alt != null && (n.tstMinutes - alt).abs() > 60) {
      out[n.date] = 'sourceMismatch';
      continue;
    }
    if (i >= 7) {
      final prev = [
        for (var j = (i - 28 < 0 ? 0 : i - 28); j < i; j++) nights[j].tstMinutes,
      ];
      final med = _median(prev);
      if (n.tstMinutes < 0.5 * med &&
          i + 1 < nights.length &&
          nights[i + 1].tstMinutes > 1.5 * n.tstMinutes) {
        out[n.date] = 'partialNight';
      }
    }
  }
  return out;
}

/// Tier-1 satiation estimate from nights strictly before index
/// [beforeIdx]: runs of ≥3 calendar-consecutive qualifying
/// nights (alarm-free, TIB ≥ 600, efficiency ≥ 0.80, untagged,
/// not excluded); nights 3+ of each run inside the trailing 180
/// days pool into the median. Returns null when no night
/// qualifies (the production state until context capture
/// exists — the tier is dormant, not absent).
({double estimate, bool calibrated})? _tier1(
  List<SleepNeedV2Night> nights,
  int beforeIdx,
  Map<String, String> exclusions,
  Map<String, int> napByDate,
  DateTime referenceDate,
) {
  final cutoff =
      referenceDate.subtract(const Duration(days: sleepNeedTier1WindowDays));
  bool qualifies(SleepNeedV2Night n) =>
      n.alarmFree == true &&
      !n.tagged &&
      !exclusions.containsKey(n.date) &&
      (n.timeInBedMinutes ?? 0) >= 600 &&
      (n.efficiency ?? 0) >= 0.80;
  final pool = <int>[];
  var runsContributing = 0;
  var run = <SleepNeedV2Night>[];
  void flush() {
    if (run.length >= 3) {
      var contributed = false;
      for (var k = 2; k < run.length; k++) {
        final n = run[k];
        if (_parseDate(n.date).isBefore(cutoff)) continue;
        final yesterday =
            _dateKey(_parseDate(n.date).subtract(const Duration(days: 1)));
        pool.add(n.cycleTst(napByDate[yesterday] ?? 0));
        contributed = true;
      }
      if (contributed) runsContributing++;
    }
    run = <SleepNeedV2Night>[];
  }

  for (var i = 0; i < beforeIdx; i++) {
    final n = nights[i];
    if (qualifies(n)) {
      if (run.isNotEmpty &&
          _parseDate(n.date).difference(_parseDate(run.last.date)).inDays !=
              1) {
        flush();
      }
      run.add(n);
    } else {
      flush();
    }
  }
  flush();
  if (pool.isEmpty) return null;
  return (
    estimate: _median(pool),
    calibrated: pool.length >= 7 && runsContributing >= 2,
  );
}

/// Strain adjustment for a night whose preceding day carried
/// [caloriesKcal] kcal, scaled from the person's own activity
/// distribution (calories on the [windowDays] calendar days
/// before that day; SPEC §5). 0 when data is insufficient or the
/// distribution has no spread.
double _strainAdjustment(
  List<SleepNeedV2Night> nights,
  int dayIdx,
  int? caloriesKcal,
) {
  if (caloriesKcal == null || dayIdx < 0) return 0;
  final day = _parseDate(nights[dayIdx].date);
  final vals = <int>[];
  for (var i = 0; i < dayIdx; i++) {
    final c = nights[i].caloriesKcal;
    if (c != null && day.difference(_parseDate(nights[i].date)).inDays <= 90) {
      vals.add(c);
    }
  }
  if (vals.length < 14) return 0;
  final med = _percentile(vals, 0.5);
  final p90 = _percentile(vals, 0.9);
  if (p90 <= med) return 0;
  final t = (caloriesKcal - med) / (p90 - med);
  final clamped = t < 0 ? 0.0 : (t > 1 ? 1.0 : t);
  return sleepNeedStrainMaxMinutes * clamped;
}

/// The full v2 replay. [nights] must be ascending by date with
/// real data only (callers apply the founder zero rule: a night
/// with no record is absent, never a 0). [priorMinutes] is the
/// age-band prior (see [sleepNeedPriorForAge]).
///
/// [asOfDate] ("YYYY-MM-DD", defaults to the last night's date)
/// is the current day for the live estimate; [todayNapMinutes],
/// [todayNapEndsLate] and [todayCaloriesKcal] describe today so
/// far. The live TonightNeed credits today's naps and strain
/// exactly as a recorded night's target credits yesterday's.
SleepNeedV2Replay replaySleepNeedV2(
  List<SleepNeedV2Night> nights, {
  required int priorMinutes,
  String? asOfDate,
  int todayNapMinutes = 0,
  bool todayNapEndsLate = false,
  int? todayCaloriesKcal,
}) {
  final sorted = [...nights]..sort((a, b) => a.date.compareTo(b.date));
  final exclusions = _computeExclusions(sorted);
  final napByDate = {for (final n in sorted) n.date: n.napMinutes};
  int napOn(String date) => napByDate[date] ?? 0;
  int napDayBefore(String date) =>
      napOn(_dateKey(_parseDate(date).subtract(const Duration(days: 1))));

  final results = <SleepNeedV2NightResult>[];
  var dFast = 0.0;
  var dSlow = 0.0;
  double? dispN;
  DateTime? lastUpdate;
  final vetoExcluded = <String>{};
  DateTime? vetoFreshUntil;
  var offStreak = <({String date, int tst, double? tonight})>[];
  var capStreak = 0;
  var excludedSoFar = 0;
  var calibratedNow = false;

  for (var i = 0; i < sorted.length; i++) {
    final night = sorted[i];
    final d = _parseDate(night.date);
    final vetoFreshAtStart =
        vetoFreshUntil != null && !d.isAfter(vetoFreshUntil);

    // --- raw combined target from nights strictly before i ---
    double? raw;
    var tier1Calibrated = false;
    if (i >= sleepNeedMinHistoryNights) {
      final winLo = d.subtract(const Duration(days: sleepNeedTier3WindowDays));
      final win = <int>[];
      for (var j = 0; j < i; j++) {
        final h = sorted[j];
        if (_parseDate(h.date).isBefore(winLo)) continue;
        if (h.tagged || exclusions.containsKey(h.date)) continue;
        if (vetoExcluded.contains(h.date)) continue;
        win.add(h.tstMinutes);
      }
      final t1 = _tier1(sorted, i, exclusions, napByDate, d);
      var weighted = 0.0;
      var weights = 0.0;
      if (t1 != null) {
        weighted += sleepNeedTier1Weight * t1.estimate;
        weights += sleepNeedTier1Weight;
        tier1Calibrated = t1.calibrated;
      }
      if (win.isNotEmpty) {
        final npct = _percentile(win, 0.90);
        final tier3 = npct > priorMinutes ? npct : priorMinutes.toDouble();
        weighted += sleepNeedTier3Weight * tier3;
        weights += sleepNeedTier3Weight;
      }
      final wPrior = sleepNeedPriorPseudoCount / (sleepNeedPriorPseudoCount + i);
      weighted += wPrior * priorMinutes;
      weights += wPrior;
      raw = weighted / weights;
      if (raw < sleepNeedBoundLowMinutes) raw = sleepNeedBoundLowMinutes.toDouble();
      if (raw > sleepNeedBoundHighMinutes) {
        raw = sleepNeedBoundHighMinutes.toDouble();
      }
      // Sub-7h floor (SPEC §3): Tier-1 evidence at that level
      // PLUS plateau function evidence is required; Tier 2 ships
      // dark, so no function evidence can exist in this build
      // and the floor binds.
      if (raw < sleepNeedFloorMinutes) raw = sleepNeedFloorMinutes.toDouble();
    }
    calibratedNow = tier1Calibrated;

    // --- weekly displayed-baseline update (date-anchored) ---
    if (raw != null) {
      if (dispN == null) {
        dispN = raw;
        lastUpdate = d;
      } else if (lastUpdate != null &&
          d.difference(lastUpdate).inDays >= 7) {
        if (night.tagged) {
          // Tagged week: the baseline does not move; the week
          // is consumed (SPEC §3 / ACCEPTANCE T5).
          lastUpdate = d;
        } else {
          var step = raw - dispN;
          if (step > sleepNeedWeeklyStepCapMinutes) {
            step = sleepNeedWeeklyStepCapMinutes;
          }
          if (step < -sleepNeedWeeklyStepCapMinutes) {
            step = -sleepNeedWeeklyStepCapMinutes;
          }
          if (step < 0 && vetoFreshAtStart) step = 0;
          dispN = dispN + step;
          lastUpdate = d;
        }
      }
    }

    // --- tonight's target for this night ---
    double? tonight;
    var capBound = false;
    if (dispN != null) {
      final spread = sleepNeedSpreadFactor * dSlow;
      final strain = _strainAdjustment(sorted, i - 1,
          i - 1 >= 0 ? sorted[i - 1].caloriesKcal : null);
      var above = spread + strain;
      if (above > sleepNeedTonightCapMinutes) {
        above = sleepNeedTonightCapMinutes.toDouble();
      }
      capBound = above >= sleepNeedTonightCapMinutes;
      tonight = dispN + above - napDayBefore(night.date);
      if (tonight < sleepNeedBoundLowMinutes) {
        tonight = sleepNeedBoundLowMinutes.toDouble();
      }
    }
    capStreak = capBound ? capStreak + 1 : 0;

    final excluded = exclusions.containsKey(night.date);
    if (excluded) excludedSoFar++;

    // --- ledger update (skipped for excluded / tagged nights) ---
    if (dispN != null && !excluded && !night.tagged) {
      final cycle = night.cycleTst(napDayBefore(night.date));
      final shortfall = dispN - cycle;
      final sf = shortfall > 0 ? shortfall : 0.0;
      var creditFast = 0.0;
      var creditSlow = 0.0;
      if (shortfall < 0) {
        final surplus = -shortfall;
        final napPortion =
            surplus < napDayBefore(night.date) ? surplus : napDayBefore(night.date).toDouble();
        creditFast = napPortion +
            sleepNeedSurplusCredit * (surplus - napPortion);
        creditSlow = sleepNeedSurplusCredit * surplus;
      }
      dFast = sleepNeedDecayFast * dFast + sf - creditFast;
      if (dFast < 0) dFast = 0;
      if (dFast > sleepNeedLedgerClampMinutes) dFast = sleepNeedLedgerClampMinutes;
      dSlow = sleepNeedDecaySlow * dSlow + sf - creditSlow;
      if (dSlow < 0) dSlow = 0;
      if (dSlow > sleepNeedLedgerClampMinutes) dSlow = sleepNeedLedgerClampMinutes;
    }

    // --- veto determination for this morning (affects future
    // rows' windows and updates; the flags on THIS result are
    // as of this morning). Pairing: each morning's TST against
    // the TonightNeed that applied to its own night. ---
    bool offMorning() {
      bool off = false;
      final hrvVals = <double>[];
      final rhrVals = <double>[];
      for (var j = 0; j < i; j++) {
        final h = sorted[j];
        if (d.difference(_parseDate(h.date)).inDays > 30) continue;
        if (h.hrvMs != null) hrvVals.add(h.hrvMs!);
        if (h.restingHrBpm != null) rhrVals.add(h.restingHrBpm!.toDouble());
      }
      if (night.hrvMs != null && hrvVals.length >= 7) {
        final m = _mean(hrvVals);
        if (night.hrvMs! < m - _pstdev(hrvVals, m)) off = true;
      }
      if (night.restingHrBpm != null && rhrVals.length >= 7) {
        final m = _mean(rhrVals);
        if (night.restingHrBpm! > m + _pstdev(rhrVals, m)) off = true;
      }
      return off;
    }

    if (offMorning()) {
      offStreak = [...offStreak, (date: night.date, tst: night.tstMinutes, tonight: tonight)];
    } else {
      offStreak = const [];
    }
    if (offStreak.length >= 2) {
      final a = offStreak[offStreak.length - 2];
      final b = offStreak[offStreak.length - 1];
      if (a.tonight != null &&
          b.tonight != null &&
          a.tst >= a.tonight! &&
          b.tst >= b.tonight!) {
        vetoExcluded.add(a.date);
        vetoExcluded.add(b.date);
        vetoFreshUntil = _parseDate(b.date).add(const Duration(days: 2));
      }
    }
    final vetoNow =
        vetoFreshUntil != null && !d.isAfter(vetoFreshUntil);

    results.add(SleepNeedV2NightResult(
      date: night.date,
      baselineMinutes: dispN,
      tonightNeedMinutes: tonight,
      rawTargetMinutes: raw,
      debtFastMinutes: dFast,
      debtSlowMinutes: dSlow,
      calibrated: calibratedNow,
      halfRangeMinutes:
          dispN == null ? null : (calibratedNow ? 30 : 60),
      excluded: excluded,
      exclusionBranch: exclusions[night.date],
      vetoActive: vetoNow,
      debtCleared: dispN != null && dSlow <= 0 && !vetoNow,
      capBindingStreak: capStreak,
      excludedNightsSoFar: excludedSoFar,
    ));
  }

  // --- live current estimate for the night starting this
  // evening (asOf) ---
  final asOf = asOfDate ?? (sorted.isEmpty ? null : sorted.last.date);
  double? curTonight;
  var curCapBound = false;
  if (asOf != null && sorted.isNotEmpty) {
    final asOfD = _parseDate(asOf);
    // A weekly update may be due as of today: recompute the raw
    // target from all recorded nights and step if due.
    var curN = dispN;
    if (curN != null &&
        lastUpdate != null &&
        asOfD.difference(lastUpdate).inDays >= 7) {
      // Raw as of today, same construction as a row's.
      final winLo = asOfD.subtract(const Duration(days: sleepNeedTier3WindowDays));
      final win = <int>[];
      for (final h in sorted) {
        if (!_parseDate(h.date).isBefore(asOfD)) continue;
        if (_parseDate(h.date).isBefore(winLo)) continue;
        if (h.tagged || exclusions.containsKey(h.date)) continue;
        if (vetoExcluded.contains(h.date)) continue;
        win.add(h.tstMinutes);
      }
      final t1 = _tier1(sorted, sorted.length, exclusions, napByDate, asOfD);
      var weighted = 0.0;
      var weights = 0.0;
      if (t1 != null) {
        weighted += sleepNeedTier1Weight * t1.estimate;
        weights += sleepNeedTier1Weight;
      }
      if (win.isNotEmpty) {
        final npct = _percentile(win, 0.90);
        final tier3 = npct > priorMinutes ? npct : priorMinutes.toDouble();
        weighted += sleepNeedTier3Weight * tier3;
        weights += sleepNeedTier3Weight;
      }
      final n = sorted.length;
      final wPrior = sleepNeedPriorPseudoCount / (sleepNeedPriorPseudoCount + n);
      weighted += wPrior * priorMinutes;
      weights += wPrior;
      var rawNow = weighted / weights;
      if (rawNow < sleepNeedBoundLowMinutes) {
        rawNow = sleepNeedBoundLowMinutes.toDouble();
      }
      if (rawNow > sleepNeedBoundHighMinutes) {
        rawNow = sleepNeedBoundHighMinutes.toDouble();
      }
      if (rawNow < sleepNeedFloorMinutes) rawNow = sleepNeedFloorMinutes.toDouble();
      var step = rawNow - curN;
      if (step > sleepNeedWeeklyStepCapMinutes) {
        step = sleepNeedWeeklyStepCapMinutes;
      }
      if (step < -sleepNeedWeeklyStepCapMinutes) {
        step = -sleepNeedWeeklyStepCapMinutes;
      }
      final vetoFreshNow =
          vetoFreshUntil != null && !asOfD.isAfter(vetoFreshUntil);
      if (step < 0 && vetoFreshNow) step = 0;
      curN = curN + step;
    }
    if (curN != null) {
      final spread = sleepNeedSpreadFactor * dSlow;
      // Strain for tonight comes from TODAY's activity so far.
      var strainToday = 0.0;
      if (todayCaloriesKcal != null) {
        final vals = <int>[];
        for (final h in sorted) {
          final c = h.caloriesKcal;
          if (c != null &&
              asOfD.difference(_parseDate(h.date)).inDays <= 90 &&
              _parseDate(h.date).isBefore(asOfD)) {
            vals.add(c);
          }
        }
        if (vals.length >= 14) {
          final med = _percentile(vals, 0.5);
          final p90 = _percentile(vals, 0.9);
          if (p90 > med) {
            final t = (todayCaloriesKcal - med) / (p90 - med);
            strainToday = sleepNeedStrainMaxMinutes *
                (t < 0 ? 0.0 : (t > 1 ? 1.0 : t));
          }
        }
      }
      var above = spread + strainToday;
      if (above > sleepNeedTonightCapMinutes) {
        above = sleepNeedTonightCapMinutes.toDouble();
      }
      curCapBound = above >= sleepNeedTonightCapMinutes;
      curTonight = curN + above - todayNapMinutes;
      if (curTonight < sleepNeedBoundLowMinutes) {
        curTonight = sleepNeedBoundLowMinutes.toDouble();
      }
    }
    final vetoNowCurrent =
        vetoFreshUntil != null && !asOfD.isAfter(vetoFreshUntil);
    return SleepNeedV2Replay(
      nights: results,
      current: SleepNeedV2Current(
        baselineMinutes: curN,
        tonightNeedMinutes: curTonight,
        debtFastMinutes: dFast,
        debtSlowMinutes: dSlow,
        calibrated: calibratedNow,
        halfRangeMinutes: curN == null ? null : (calibratedNow ? 30 : 60),
        vetoActive: vetoNowCurrent,
        debtCleared: curN != null && dSlow <= 0 && !vetoNowCurrent,
        capBindingStreak: curCapBound ? capStreak + 1 : 0,
        lateNapToday: todayNapEndsLate,
        excludedNights: excludedSoFar,
      ),
    );
  }
  return SleepNeedV2Replay(
    nights: results,
    current: SleepNeedV2Current(
      baselineMinutes: dispN,
      tonightNeedMinutes: null,
      debtFastMinutes: dFast,
      debtSlowMinutes: dSlow,
      calibrated: calibratedNow,
      halfRangeMinutes: dispN == null ? null : (calibratedNow ? 30 : 60),
      vetoActive: false,
      debtCleared: false,
      capBindingStreak: capStreak,
      lateNapToday: todayNapEndsLate,
      excludedNights: excludedSoFar,
    ),
  );
}

/// The v2 evaluation of one night for the Daily Score path:
/// the need that applied TO [date] (from the nights before it),
/// plus the snapshot companions (baseline + half-range) for
/// that same row. Null when [date] has no recorded night.
({double? needMinutes, double? baselineMinutes, int? halfRangeMinutes})?
    evaluateSleepNightV2(
  List<SleepNeedV2Night> nights,
  String date, {
  required int priorMinutes,
}) {
  final replay = replaySleepNeedV2(nights, priorMinutes: priorMinutes);
  for (final r in replay.nights) {
    if (r.date == date) {
      return (
        needMinutes: r.tonightNeedMinutes,
        baselineMinutes: r.baselineMinutes,
        halfRangeMinutes: r.halfRangeMinutes,
      );
    }
  }
  return null;
}
