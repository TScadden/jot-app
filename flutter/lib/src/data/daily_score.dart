/// R70 Daily Score — one number 0–100 per day, computed from the
/// founder's OWN rolling baselines in the [HealthHistoryStore].
/// This revives the removed Body Load / Cup Load score properly:
/// that 2026 original failed because it had no grounded measurement
/// or calibration; this one has both, and the formula below is the
/// whole of it — transparent, deterministic, and documented here
/// as the single source of truth.
///
/// NO population norms are used anywhere in this feature. Every
/// component is measured against the founder's personal baseline:
/// the most recent [baselineWindowDays] days WITH DATA strictly
/// before the scored day (the same "windows count days with data"
/// convention as `sleep_need.dart`). A component is AVAILABLE for a
/// day only when at least [baselineMinDays] baseline days exist for
/// it; otherwise it contributes nothing that day.
///
/// COMPONENTS (exact values; the persisted record stores each
/// component and the daily score rounded to whole numbers):
///
/// - Sleep (weight [weightSleep] = 40): from
///   `evaluateSleepNightV2` for the night ending on the scored
///   day (algorithm v3; v1/v2 used R70's `evaluateSleepNight`) —
///   `score = 100 × c²`, where `c = clamp(asleepRatio, 0, 1)` and
///   asleepRatio = asleep ÷ that night's TonightNeed (Sleep Need
///   Estimator v2, itself built only from the nights before).
///   Squared below need, capped AT need: 100% of need scores 100, no
///   above-need / oversleep bonus. No floor/knee either — a night
///   at 50% of need scores 25; that is the honest read of the
///   squared fraction of personal need met. Unavailable when
///   the night has no sleep data or its prior history is too
///   sparse for a v2 estimate
///   (evaluateSleepNightV2's ≥14-prior-nights rule).
/// - HRV (weight [weightHrv] = 35): today's HRV value vs the
///   baseline MEDIAN, as a percent deviation
///   `dev = (today − median) / median × 100`, mapped piecewise-
///   linearly through the anchors
///       dev ≤ −40% → 0 · dev = 0% → 70 · dev ≥ +25% → 100
///   interpolating linearly between anchors, clamped outside.
///   Slopes: 1.75 points per % below baseline, 1.2 per % above.
///   Unavailable when today has no HRV value or the baseline has
///   fewer than [baselineMinDays] days.
///   SERIES (chunk 7, founder decision e-3 — Option 1): the input
///   series is the day's OWN, keyed off the data, never off a UI
///   or platform context: a day carrying `hrvRmssdMs` (Android /
///   Health Connect) scores from RMSSD against an RMSSD-only
///   baseline — the original computation, unchanged; a day
///   carrying ONLY `hrvSdnnMs` (iOS / HealthKit, which has no
///   RMSSD) scores from SDNN against an SDNN-only baseline, with
///   the SAME weight, anchors, baseline window and minimum —
///   the only difference is the input series. The two series are
///   NEVER mixed: no conversion factor exists or is applied, and
///   a baseline never borrows days from the other series, so
///   after a platform switch the HRV component stays unavailable
///   until [baselineMinDays] days of the new series exist
///   (baselines rebuild on switch). A day carrying BOTH series
///   scores from RMSSD (the Android precedence: the RMSSD path
///   is the proven one, and both-present can only arise from a
///   cross-platform merge of the same date).
/// - Resting HR (weight [weightRestingHr] = 25): today's
///   `restingHrBpm` vs the baseline median, INVERTED (below
///   baseline scores higher), same anchor style:
///       dev ≤ −10% → 100 · dev = 0% → 70 · dev ≥ +20% → 0
///   interpolating linearly between anchors, clamped outside.
///   Slopes: 3.0 points per % below baseline, 3.5 per % above.
///   The benefit SATURATES at −10%: for a POTS user on ivabradine,
///   an unusually low resting HR is not unboundedly "better" — the
///   cap keeps the score honest.
///
/// DAILY SCORE = weighted mean over the AVAILABLE components with
/// the weights renormalized to the available set (e.g. sleep alone
/// → the sleep score; sleep + HRV → (40·sleep + 35·hrv) / 75). If
/// NO component is available there is NO score (cold start — no
/// number is shown or persisted from nothing).
///
/// Scoring is deterministic given the store data ≤ the scored day:
/// the score for date D uses the sleep of the night ending on D,
/// D's HRV and resting HR, and baselines from days strictly
/// before D.
///
/// WRITE-ONCE (automatic paths): computed scores are persisted
/// through [HealthHistoryStore.persistScore] and are never
/// recomputed or rewritten by any automatic path — a day computed
/// from a partial component set stays as computed, and later
/// baseline drift never rewrites history. The ONE exception is
/// deliberate and user-initiated (founder direction, Oct 20,
/// 2026): tapping Refresh on a day's detail screen re-scores THAT
/// day through `DailyScoreRefresher`
/// ([HealthHistoryStore.replaceScore]), so the founder can verify
/// late-arriving data actually lands. Nothing automatic — no
/// capture, import, or engine run — ever takes that path. Which
/// components contributed is derived from which persisted
/// component fields are non-null.
///
/// SNAPSHOT-FIRST (founder amendment, Oct 20, 2026): a NEW score
/// is never computed from stale store state when a fresher Health
/// Connect capture is obtainable. Every compute trigger first
/// runs/awaits a capture (the snapshot) covering the days it is
/// about to score: the post-capture engine run has this shape by
/// construction, and the other triggers (Home, the history
/// screen) await a capture before their compute runs. Those
/// snapshot captures stay subject to the capture's normal rules
/// (the 6h throttle) — only the refresh button forces a capture.
/// When a snapshot is throttled/skipped, the trigger scores from
/// the store exactly as the last completed capture left it.
///
/// TODAY RULE (R70 fix pass Vera F2, amended Oct 20, 2026): the
/// CURRENT calendar day is scored ONLY by the post-capture engine
/// run in `health_history_sync.dart` — the one run that happens
/// after a Health Connect capture has merged the day's freshest
/// data — and, since the amendment, ONLY WHEN THE DAY IS COMPLETE:
/// all three components available (each component's value present
/// AND its counting rule satisfied — see
/// [DailyScoreComputation.hasAllComponents]). An incomplete today
/// is NOT scored: no number, no frozen partial; the day stays
/// pending and later captures retry, and the first capture that
/// finds the day complete scores it, once. Every OTHER compute
/// trigger (Home, the score history screen) must pass
/// `beforeDate:` = today to
/// [DailyScoreEngine.computeMissingScores] (after awaiting its
/// snapshot capture, whose own post-capture run is the today
/// scorer above), so an early trigger can never freeze today
/// itself. The refresh button is exempt from the gate by founder
/// direction: it scores the viewed day immediately from its
/// forced snapshot, complete or not. DAY-BOUNDARY FALLBACK: once
/// a day is no longer today, the gate no longer applies to it —
/// it scores with whatever the store holds at its first post-day
/// snapshot, partial components honestly absent. Triggers that
/// never run the engine (the Sleep screen's Sleep Need estimate,
/// the union reader in `health_history_queries.dart`) persist no
/// scores and need no cutoff.
///
/// PROVISIONAL CARVE-OUT (founder decision, Dec 10, 2026): the
/// TODAY RULE gains exactly one exception. At or past
/// [dailyScoreProvisionalCutoffHour] local on the gated date,
/// the post-capture run may score an incomplete today from the
/// components present (weights renormalized, as past days
/// renormalize), flagged PROVISIONAL in the score metadata.
/// A provisional today stays re-scorable by automatic runs —
/// through the store's provisional-only overwrite path, never
/// [HealthHistoryStore.replaceScore] — until a run finds it
/// complete (it finalizes and queues for sync) or the day ends
/// (the first post-day run finalizes it as it stands).
/// Provisional computations are never queued for sync. Every
/// other day's write-once protection is unchanged.
///
/// STARVATION FIX (founder direction, Dec 11, 2026): the
/// carve-out originally fired only inside the post-capture run,
/// which B-02 skips ENTIRELY on a capture with any partial leg —
/// and on a real device some leg (the spike walk, the HR
/// samples read) is partial on effectively every capture, so
/// the provisional starved past the cutoff indefinitely
/// (diagnosis: sync-speed-audit/
/// FOUNDER-SCORE-PROVISIONAL-STARVED.md). A partial capture now
/// still evaluates TODAY alone (the engine's `onlyDate`
/// restriction): B-02's skip keeps its full force for past
/// days, whose write-once rows must never lock from incomplete
/// chunks, while today — re-scorable by design — is created,
/// updated, or finalized from whatever the merged store holds.
library;

import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/sleep_need_v2.dart';
import 'package:tabs_lab/src/data/sleep_prior_source.dart';

/// Component weights (renormalized over the available set).
const int weightSleep = 40;
const int weightHrv = 35;
const int weightRestingHr = 25;

/// Baseline window: the most recent days WITH DATA strictly before
/// the scored day.
const int baselineWindowDays = 28;

/// Minimum baseline days before a component is available.
const int baselineMinDays = 7;

/// HRV anchors (percent deviation from the baseline median).
const double hrvAnchorLowDev = -40; // → score 0
const double hrvAnchorHighDev = 25; // → score 100

/// Resting-HR anchors (percent deviation from the baseline
/// median). Inverted: negative deviation (below baseline) scores
/// higher; benefit saturates at [rhrAnchorLowDev].
const double rhrAnchorLowDev = -10; // → score 100 (saturated)
const double rhrAnchorHighDev = 20; // → score 0

/// The score shared by both deviation-mapped components when the
/// day sits exactly at its baseline median.
const double baselineAnchorScore = 70;

/// Algorithm version stamped on every Daily Score record that
/// leaves the device (server sync, see `daily_score_sync.dart`)
/// and into the store's per-day score metadata.
///
/// 1 = the original scoring formula, whose sleep component is
/// the LINEAR curve (`100 × min(asleepRatio, 1.0)`), with the
/// HRV / resting-HR piecewise maps as documented in the file
/// header. Every build that ever ran v1 (through VC 100109, and
/// the server-sync branch itself) computed with the linear curve,
/// so v1-stamped records are genuinely linear-curve scores.
///
/// 2 = v1 with ONE change: the sleep component is the SQUARED
/// curve in [scoreSleepComponent] below (`100 × min(asleepRatio,
/// 1.0)²` — squared below need, capped at need). The squared
/// curve and this bump ship together in the VC 100110 combine:
/// no earlier build contained the squared curve (verified at
/// combine: the squared-curve branch carried no version marker
/// and no sync code, and no shipped build contained the curve),
/// so no v1-stamped squared-curve score was ever pushed.
///
/// 3 = v2 with ONE change: the sleep component's need is Sleep
/// Need Estimator v2's TonightNeed for that night
/// ([evaluateSleepNightV2] — satiation/prior-anchored baseline +
/// two-timescale debt ledger, `sleep_need_v2.dart`), replacing
/// R70's percentile-plus-capped-debt figure. Availability of the
/// sleep component follows v2's rule (a displayed baseline needs
/// ≥ [sleepNeedMinHistoryNights] prior nights). Records also
/// carry the snapshot companions from v3 on: the baseline in
/// force for the night (`sleepBaselineMinutes`) and its display
/// half-range (`sleepNeedHalfRangeMinutes`) — see the snapshot
/// contract in `sleep_need_v2.dart` and ACCEPTANCE S1. The score
/// curves, weights, and every other component are unchanged, so
/// a v2-era row and a v3-era row differ ONLY through the need
/// the sleep component divided by.
const int dailyScoreAlgorithmVersion = 3;

/// Morning cutoff for provisional today scoring (founder
/// decision, Dec 10, 2026 — founder-adjustable; moved 10 → 8
/// by founder direction, Dec 11, 2026: "score whatever we have
/// at 8am and then if we get the rest later it will rescore"):
/// at or past this LOCAL hour on the gated date, an incomplete
/// today may score from the components present, flagged
/// provisional (see [DailyScoreEngine.computeMissingScores]).
/// Before it, an incomplete today stays pending, exactly as
/// the TODAY RULE has always required.
const int dailyScoreProvisionalCutoffHour = 8;

/// The Daily Score's three components, in the fixed order the
/// vocabulary names them (sleep, HRV, resting heart rate).
enum DailyScoreComponent { sleep, hrv, restingHr }

/// The components [date]'s computation is still waiting on:
/// those whose component score is null in the day's computation
/// (a component whose value landed but whose counting rule is
/// not yet met is still waited on). When NO component is
/// available — including a day with no store row at all — all
/// three are missing. Pure over [days], like [computeDailyScore].
List<DailyScoreComponent> missingScoreComponents(
  Map<String, DailyBiometrics> days,
  String date,
) {
  final computation = computeDailyScore(days, date);
  if (computation == null) {
    return DailyScoreComponent.values;
  }
  return [
    if (computation.sleepScore == null) DailyScoreComponent.sleep,
    if (computation.hrvScore == null) DailyScoreComponent.hrv,
    if (computation.restingHrScore == null)
      DailyScoreComponent.restingHr,
  ];
}

/// Sync source for a score written by an automatic path (the
/// engine's write-once first scoring). Server contract value.
const String dailyScoreSourceAuto = 'auto';

/// Sync source for a score written by the founder's deliberate
/// refresh ([HealthHistoryStore.replaceScore] via the refresher).
/// Server contract value.
const String dailyScoreSourceManualRefresh = 'manual_refresh';

/// HRV series markers (sync series marker package): the values
/// of the sync record's `hrvSeries` field — which HRV series a
/// score's HRV component scored from, and therefore which series
/// its `hrvMs` / `hrvBaselineMs` are expressed in. A null marker
/// means the HRV component did not contribute, so there is no
/// series to describe: a record must never carry a marker with a
/// null `hrvMs`, nor a non-null `hrvMs` whose series is unknown
/// (see the effective-series rule in `daily_score_sync.dart`).
const String dailyScoreHrvSeriesRmssd = 'rmssd';
const String dailyScoreHrvSeriesSdnn = 'sdnn';

/// Sleep component from [asleepRatio] (asleep ÷ personal need):
/// squared below need, capped at need, never below 0.
double scoreSleepComponent(double asleepRatio) {
  final r = asleepRatio < 0 ? 0.0 : asleepRatio;
  final c = r > 1.0 ? 1.0 : r;
  return 100.0 * c * c;
}

/// HRV component: piecewise-linear on percent deviation from the
/// baseline median (anchors documented in the file header).
double scoreHrvComponent(double todayMs, double baselineMedianMs) {
  final dev = (todayMs - baselineMedianMs) / baselineMedianMs * 100;
  return _piecewise(
    dev,
    lowDev: hrvAnchorLowDev,
    lowScore: 0,
    highDev: hrvAnchorHighDev,
    highScore: 100,
  );
}

/// Resting-HR component: INVERTED piecewise-linear on percent
/// deviation from the baseline median — below baseline scores
/// higher, with the benefit saturating at [rhrAnchorLowDev].
double scoreRestingHrComponent(double todayBpm, double baselineMedianBpm) {
  final dev = (todayBpm - baselineMedianBpm) / baselineMedianBpm * 100;
  // Inverted: feed the negated deviation through the same shape —
  // dev −10% (below baseline) reads as +10 on the benefit side.
  return _piecewise(
    -dev,
    lowDev: -rhrAnchorHighDev, // dev +20% → score 0
    lowScore: 0,
    highDev: -rhrAnchorLowDev, // dev −10% → score 100
    highScore: 100,
  );
}

/// Piecewise-linear map through (lowDev, lowScore),
/// (0, [baselineAnchorScore]), (highDev, highScore), clamped
/// outside [lowDev, highDev]. Requires lowDev < 0 < highDev.
double _piecewise(
  double dev, {
  required double lowDev,
  required double lowScore,
  required double highDev,
  required double highScore,
}) {
  if (dev <= lowDev) return lowScore;
  if (dev >= highDev) return highScore;
  if (dev < 0) {
    final t = (dev - lowDev) / (0 - lowDev);
    return lowScore + t * (baselineAnchorScore - lowScore);
  }
  final t = dev / highDev;
  return baselineAnchorScore + t * (highScore - baselineAnchorScore);
}

/// Median of a non-empty list (mean of the two middle values for
/// an even count).
double medianOf(List<double> values) {
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  if (sorted.length.isOdd) return sorted[mid];
  return (sorted[mid - 1] + sorted[mid]) / 2;
}

/// The baseline values for one metric: the values from the most
/// recent [baselineWindowDays] days WITH DATA strictly before
/// [date], newest first. Null when fewer than [baselineMinDays]
/// baseline days exist (component unavailable).
List<double>? _baselineValues(
  Map<String, DailyBiometrics> days,
  String date,
  double? Function(DailyBiometrics) pick,
) {
  final dates = days.keys.where((d) => d.compareTo(date) < 0).toList()
    ..sort((a, b) => b.compareTo(a)); // newest first
  final values = <double>[];
  for (final d in dates) {
    final v = pick(days[d]!);
    if (v == null) continue;
    values.add(v);
    if (values.length >= baselineWindowDays) break;
  }
  if (values.length < baselineMinDays) return null;
  return values;
}

/// One day's Daily Score computation: the exact (unrounded)
/// component scores and daily score, plus the inputs and baselines
/// behind them — the detail screen renders actual-vs-baseline from
/// exactly these fields (recomputed deterministically from store
/// data ≤ the day; the PERSISTED score itself is what the record
/// shows and changes only through the write paths on the store —
/// the engine's write-once [HealthHistoryStore.persistScore], or
/// the founder's explicit refresh via
/// [HealthHistoryStore.replaceScore]).
class DailyScoreComputation {
  final String date;

  /// Exact component scores; null = component unavailable.
  final double? sleepScore;
  final double? hrvScore;
  final double? restingHrScore;

  /// Exact weighted mean over the available components.
  final double dailyExact;

  // Inputs vs baselines (null wherever the component is
  // unavailable or the input itself is absent).
  final int? asleepMinutes;
  final int? sleepNeedMinutes;

  /// Sleep Need v2 snapshot companions (algorithm v3+): the
  /// BASELINE in force for the scored night and its display
  /// half-range (30 calibrated / 60 provisional), rounded to
  /// whole minutes for the record. [sleepNeedMinutes] keeps its
  /// standing meaning — that night's TonightNeed. Null whenever
  /// the sleep component is unavailable.
  final int? sleepBaselineMinutes;
  final int? sleepNeedHalfRangeMinutes;
  final double? hrvMs;
  final double? hrvBaselineMs;

  /// True when [hrvMs] / [hrvBaselineMs] came from the SDNN
  /// series (chunk 7): the day carried only `hrvSdnnMs`, so the
  /// HRV component scored SDNN against the user's own SDNN
  /// baseline. False for RMSSD-sourced computations and whenever
  /// the HRV component is unavailable. Display surfaces key the
  /// "HRV (SDNN)" label off this (live computations) or off
  /// [scoreHrvCameFromSdnn] (persisted rows).
  final bool hrvFromSdnn;
  final int? restingHrBpm;
  final double? restingHrBaselineBpm;

  const DailyScoreComputation({
    required this.date,
    required this.sleepScore,
    required this.hrvScore,
    required this.restingHrScore,
    required this.dailyExact,
    this.asleepMinutes,
    this.sleepNeedMinutes,
    this.sleepBaselineMinutes,
    this.sleepNeedHalfRangeMinutes,
    this.hrvMs,
    this.hrvBaselineMs,
    this.hrvFromSdnn = false,
    this.restingHrBpm,
    this.restingHrBaselineBpm,
  });

  /// The rounded whole-number daily score that gets persisted.
  int get dailyScore => dailyExact.round();

  /// Completeness (founder amendment, Oct 20, 2026): ALL THREE
  /// component scores are non-null — each component's value is
  /// present for the day AND its counting rule is satisfied (the
  /// sleep night evaluated against a personal need, ≥
  /// [baselineMinDays] baseline days for HRV / resting HR). This
  /// is the gate automatic scoring applies to the current day.
  bool get hasAllComponents =>
      sleepScore != null && hrvScore != null && restingHrScore != null;

  int? get sleepScoreRounded => sleepScore?.round();
  int? get hrvScoreRounded => hrvScore?.round();
  int? get restingHrScoreRounded => restingHrScore?.round();

  /// The HRV series this computation's HRV component scored
  /// from, as the sync marker value: [dailyScoreHrvSeriesSdnn]
  /// when [hrvFromSdnn], else [dailyScoreHrvSeriesRmssd] — and
  /// null exactly when the HRV component did not contribute
  /// ([hrvMs] null). Derived from the computation's own fields,
  /// never stored or guessed, so a sync payload or a persisted
  /// score marker can only ever carry the series the computation
  /// actually used.
  String? get hrvSeries => hrvMs == null
      ? null
      : (hrvFromSdnn
          ? dailyScoreHrvSeriesSdnn
          : dailyScoreHrvSeriesRmssd);
}

/// Computes the Daily Score for [date] from [days] (the store's
/// full date → row map). Null when NO component is available —
/// the honest cold-start state, never a fabricated number.
///
/// Deterministic given [days] and the Sleep Need v2 age prior;
/// the engine below supplies the store's current contents.
/// [priorMinutes] is that prior. When omitted (every production
/// caller), it resolves through [currentSleepPriorMinutes]
/// (sleep_prior_source.dart): the user's profile age band prior
/// whenever a profile pull has landed in this process — the SAME
/// age → prior mapping the Sleep screen replays with — and the
/// unknown-age prior (480) only when the age is genuinely unknown
/// here (no pull yet, background isolate, failed pull, no age on
/// the profile). Score-prior reconciliation, Dec 7, 2026.
DailyScoreComputation? computeDailyScore(
  Map<String, DailyBiometrics> days,
  String date, {
  int? priorMinutes,
}) {
  final row = days[date];
  if (row == null) return null;

  // Sleep: the night ending on [date], via Sleep Need v2. The
  // replay is causal, so the prefix up to [date] decides the
  // row exactly. The store carries no nap split and no second
  // TST source, so naps and guard branch B1 simply never engage
  // on this path (B2 still applies); the veto reads the day's
  // OWN HRV series (RMSSD where present, else SDNN — the same
  // precedence as the HRV component below).
  double? sleepScore;
  int? asleepMinutes;
  int? sleepNeedMinutes;
  int? sleepBaselineMinutes;
  int? sleepNeedHalfRangeMinutes;
  final v2Nights = <SleepNeedV2Night>[
    for (final e in days.entries)
      if (e.key.compareTo(date) <= 0 &&
          e.value.sleepMinutes != null &&
          e.value.sleepMinutes! > 0)
        SleepNeedV2Night(
          date: e.key,
          tstMinutes: e.value.sleepMinutes!,
          hrvMs: e.value.hrvRmssdMs ?? e.value.hrvSdnnMs,
          restingHrBpm: e.value.restingHrBpm,
          caloriesKcal: e.value.caloriesKcal,
        ),
  ]..sort((a, b) => a.date.compareTo(b.date));
  final night = evaluateSleepNightV2(v2Nights, date,
      priorMinutes: priorMinutes ?? currentSleepPriorMinutes());
  if (night != null && night.needMinutes != null && row.sleepMinutes != null) {
    final ratio = row.sleepMinutes! / night.needMinutes!;
    sleepScore = scoreSleepComponent(ratio);
    asleepMinutes = row.sleepMinutes;
    sleepNeedMinutes = night.needMinutes!.round();
    sleepBaselineMinutes = night.baselineMinutes?.round();
    sleepNeedHalfRangeMinutes = night.halfRangeMinutes;
  }

  // HRV: today's value vs the baseline median, from the day's
  // OWN series (chunk 7 — see the SERIES note in the file
  // header). RMSSD present → the original computation, exactly
  // as before chunk 7. RMSSD absent and SDNN present → the same
  // computation over the SDNN series, with the baseline drawn
  // ONLY from SDNN days. The gate keys off the DATA (which
  // series the day and its history carry), so every caller —
  // foreground screens, the refresher, the post-capture engine,
  // and the Android WorkManager background runner (which has no
  // iOS counterpart; iOS scores are computed in-app through this
  // same entry) — gets the platform-correct series with no
  // platform context passed in.
  double? hrvScore;
  double? hrvBaseline;
  double? hrvValue;
  var hrvFromSdnn = false;
  if (row.hrvRmssdMs != null) {
    final baseline =
        _baselineValues(days, date, (d) => d.hrvRmssdMs);
    if (baseline != null) {
      hrvBaseline = medianOf(baseline);
      hrvValue = row.hrvRmssdMs;
      hrvScore = scoreHrvComponent(row.hrvRmssdMs!, hrvBaseline);
    }
  } else if (row.hrvSdnnMs != null) {
    final baseline =
        _baselineValues(days, date, (d) => d.hrvSdnnMs);
    if (baseline != null) {
      hrvBaseline = medianOf(baseline);
      hrvValue = row.hrvSdnnMs;
      hrvFromSdnn = true;
      hrvScore = scoreHrvComponent(row.hrvSdnnMs!, hrvBaseline);
    }
  }

  // Resting HR: today's value vs the baseline median, inverted.
  double? restingHrScore;
  double? restingHrBaseline;
  if (row.restingHrBpm != null) {
    final baseline = _baselineValues(
        days, date, (d) => d.restingHrBpm?.toDouble());
    if (baseline != null) {
      restingHrBaseline = medianOf(baseline);
      restingHrScore =
          scoreRestingHrComponent(row.restingHrBpm!.toDouble(), restingHrBaseline);
    }
  }

  var weightedSum = 0.0;
  var weightTotal = 0;
  if (sleepScore != null) {
    weightedSum += weightSleep * sleepScore;
    weightTotal += weightSleep;
  }
  if (hrvScore != null) {
    weightedSum += weightHrv * hrvScore;
    weightTotal += weightHrv;
  }
  if (restingHrScore != null) {
    weightedSum += weightRestingHr * restingHrScore;
    weightTotal += weightRestingHr;
  }
  if (weightTotal == 0) return null;

  return DailyScoreComputation(
    date: date,
    sleepScore: sleepScore,
    hrvScore: hrvScore,
    restingHrScore: restingHrScore,
    dailyExact: weightedSum / weightTotal,
    asleepMinutes: asleepMinutes,
    sleepNeedMinutes: sleepNeedMinutes,
    sleepBaselineMinutes: sleepBaselineMinutes,
    sleepNeedHalfRangeMinutes: sleepNeedHalfRangeMinutes,
    hrvMs: hrvScore == null ? null : hrvValue,
    hrvBaselineMs: hrvBaseline,
    hrvFromSdnn: hrvFromSdnn,
    restingHrBpm: restingHrScore == null ? null : row.restingHrBpm,
    restingHrBaselineBpm: restingHrBaseline,
  );
}

/// Whether a PERSISTED score's HRV component was SDNN-sourced
/// (chunk 7), derived from the row's own data: the HRV component
/// contributed ([DailyBiometrics.scoreHrv] non-null), the day
/// carries SDNN, and it carries NO RMSSD (an RMSSD-carrying day
/// always scores from RMSSD). Since the sync series marker
/// package, scores also persist their series in the
/// [DailyScoreMeta] sidecar and [persistedScoreHrvSeries] prefers
/// that record; this derivation remains the fallback for
/// pre-marker rows, where it is exact for locally computed
/// scores — the local scoring rule and this derivation are the
/// same rule. (It cannot be exact for a both-series day whose
/// score arrived by hydration from the other series — precisely
/// the case the persisted marker exists to cover.)
bool scoreHrvCameFromSdnn(DailyBiometrics row) =>
    row.scoreHrv != null && row.hrvRmssdMs == null && row.hrvSdnnMs != null;

/// The series a PERSISTED score's HRV component actually used,
/// as a marker value ([dailyScoreHrvSeriesRmssd] /
/// [dailyScoreHrvSeriesSdnn]), or null when the HRV component
/// did not contribute. The persisted marker in [meta] decides
/// when one exists — it is the only truth that survives a day
/// carrying BOTH series whose score was computed from just one
/// of them. A null marker (a legacy / pre-marker meta, or no
/// meta at all) falls back to the field derivation
/// ([scoreHrvCameFromSdnn]).
String? persistedScoreHrvSeries(DailyBiometrics row, DailyScoreMeta? meta) {
  if (row.scoreHrv == null) return null;
  final marked = meta?.hrvSeries;
  if (marked != null) return marked;
  return scoreHrvCameFromSdnn(row)
      ? dailyScoreHrvSeriesSdnn
      : dailyScoreHrvSeriesRmssd;
}

/// Drives score computation over a [HealthHistoryStore]: computes
/// every stored day that does not yet hold a score and whose
/// inputs now exist, skipping any day already scored — write-once
/// for automatic runs, enforced again inside
/// [HealthHistoryStore.persistScore]. The engine NEVER rewrites a
/// FINAL scored day and NEVER calls
/// [HealthHistoryStore.replaceScore]: re-scoring a final day is
/// the refresh button's job alone, via `DailyScoreRefresher`.
/// The one exception is a PROVISIONAL row (Dec 10, 2026
/// carve-out, see the file header): the engine updates or
/// finalizes it through
/// [HealthHistoryStore.replaceProvisionalScore], which refuses
/// any non-provisional row. Which days a run may score is bounded by
/// the caller's `beforeDate` cutoff (see the TODAY RULE in the
/// file header).
class DailyScoreEngine {
  final HealthHistoryStore store;

  /// Server-sync hook (Oct 28, 2026): when wired, every score this
  /// engine persists is queued for upload as an
  /// [dailyScoreSourceAuto] record — the queue/flush live in
  /// [DailyScoreSync], which the production call sites pass in
  /// (the post-capture run in `health_history_sync.dart`, Home,
  /// the score history screen, the background runner). Null in
  /// tests and in any caller that does not wire sync: scoring is
  /// then exactly the pre-sync behavior. Queueing is
  /// fire-and-forget from here — it never delays or fails a
  /// scoring run (the standing instant-paint rule).
  final DailyScoreSync? scoreSync;

  /// Clock for the persisted score's `computedAt` stamp (the same
  /// value the sync payload carries). Injectable for tests.
  final DateTime Function() _now;

  DailyScoreEngine({
    HealthHistoryStore? store,
    this.scoreSync,
    DateTime Function()? now,
  })  : store = store ?? HealthHistoryStore.instance,
        _now = now ?? DateTime.now;

  /// Computes and persists scores for all missing days, oldest
  /// first. Returns how many days were newly scored. Never throws —
  /// a scoring failure must never break a screen or a capture.
  ///
  /// [beforeDate] is an EXCLUSIVE cutoff ("YYYY-MM-DD"): days on
  /// or after it are never scored by this run. Per the TODAY RULE
  /// in the file header, every trigger except the post-capture run
  /// passes today here, so only the post-capture run scores today.
  ///
  /// [completeOnlyDate] is the completeness gate (founder
  /// amendment, Oct 20, 2026): the day named here — the current
  /// day, passed by the post-capture run — is scored ONLY when
  /// its computation [DailyScoreComputation.hasAllComponents]. An
  /// incomplete gated day is skipped (left pending for a later
  /// capture to retry); the gate applies to that one day only and
  /// never blocks any other day in the same run. Days after the
  /// gated day are past the day boundary by definition of the
  /// caller naming its own today, and score under the fallback:
  /// whatever the store holds.
  ///
  /// [onlyDate] restricts the run to that ONE day (Dec 11, 2026
  /// starvation fix): the post-capture run passes it — with
  /// [completeOnlyDate] naming the same day — on a capture where
  /// a partial leg bars the full run under B-02, so today alone
  /// is still evaluated (created, updated, or finalized through
  /// the provisional carve-out) while every past day keeps
  /// B-02's full protection.
  Future<int> computeMissingScores({
    String? beforeDate,
    String? completeOnlyDate,
    String? onlyDate,
  }) async {
    try {
      final days = await store.readAll();
      var written = 0;

      // Finalizes a PROVISIONAL row through
      // [HealthHistoryStore.replaceProvisionalScore] and queues
      // the final computation for sync. One computedAt stamps
      // both the store metadata and the sync payload, exactly
      // as the write-once path below has always done.
      Future<bool> finalizeProvisional(
        String date,
        DailyScoreComputation computation,
      ) async {
        final computedAt = _now().millisecondsSinceEpoch;
        final ok = await store.replaceProvisionalScore(
          date,
          dailyScore: computation.dailyScore,
          scoreSleep: computation.sleepScoreRounded,
          scoreHrv: computation.hrvScoreRounded,
          scoreRestingHr: computation.restingHrScoreRounded,
          scoreSource: dailyScoreSourceAuto,
          scoreComputedAt: computedAt,
          scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
          scoreHrvSeries: computation.hrvSeries,
          scoreProvisional: false,
        );
        if (!ok) return false;
        // Sync hook: queue the JUST-PERSISTED computation for
        // upload. Fire-and-forget by design (see [scoreSync]);
        // a queue/flush failure leaves the record queued for
        // the next trigger and never reaches this run.
        scoreSync?.queueComputation(
          computation,
          source: dailyScoreSourceAuto,
          computedAt: computedAt,
        );
        return true;
      }

      for (final date in days.keys) {
        if (onlyDate != null && date != onlyDate) {
          continue; // restricted run: this day only (Dec 11, 2026)
        }
        if (beforeDate != null && date.compareTo(beforeDate) >= 0) {
          continue; // cutoff: this run must not score these days
        }
        final row = days[date]!;
        final standingProvisional = row.dailyScore != null &&
            store.scoreMetaFor(date)?.provisional == true;
        if (row.dailyScore != null && !standingProvisional) {
          continue; // write-once: a FINAL score never rewrites
        }
        final computation = computeDailyScore(days, date);
        if (computation == null) continue;

        if (standingProvisional) {
          // Provisional rows are the ONE re-scorable shape
          // (founder decision, Dec 10, 2026), and only through
          // [HealthHistoryStore.replaceProvisionalScore], which
          // itself refuses any non-provisional row.
          if (date != completeOnlyDate) {
            // Past date: the day-boundary fallback applied to a
            // provisional row — the first post-day run finalizes
            // it from the store as it stands.
            if (await finalizeProvisional(date, computation)) {
              written++;
            }
            continue;
          }
          // Today, still provisional: a complete recompute
          // finalizes; an incomplete one updates the provisional
          // ONLY when the component set or a component value
          // changed. A provisional row is re-scorable at any
          // hour — the cutoff governs CREATING one, never
          // updating one.
          if (computation.hasAllComponents) {
            if (await finalizeProvisional(date, computation)) {
              written++;
            }
          } else if (computation.dailyScore != row.dailyScore ||
              computation.sleepScoreRounded != row.scoreSleep ||
              computation.hrvScoreRounded != row.scoreHrv ||
              computation.restingHrScoreRounded != row.scoreRestingHr) {
            final ok = await store.replaceProvisionalScore(
              date,
              dailyScore: computation.dailyScore,
              scoreSleep: computation.sleepScoreRounded,
              scoreHrv: computation.hrvScoreRounded,
              scoreRestingHr: computation.restingHrScoreRounded,
              scoreSource: dailyScoreSourceAuto,
              scoreComputedAt: _now().millisecondsSinceEpoch,
              scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
              scoreHrvSeries: computation.hrvSeries,
              scoreProvisional: true,
            );
            // Provisional computations are NOT queued for sync.
            if (ok) written++;
          }
          continue;
        }

        if (date == completeOnlyDate && !computation.hasAllComponents) {
          // The TODAY gate, with the Dec 10, 2026 cutoff
          // carve-out: before the cutoff the incomplete day
          // stays pending (unchanged); at or past it, today
          // scores provisionally from the components present
          // (the computation is non-null, so at least one
          // component is available — no number from nothing).
          // The cutoff is read on the gated date itself: the
          // engine clock's local date must BE the gated date
          // and its local hour at or past the cutoff hour.
          final now = _now();
          final gatedToday = '${now.year.toString().padLeft(4, '0')}-'
              '${now.month.toString().padLeft(2, '0')}-'
              '${now.day.toString().padLeft(2, '0')}';
          if (gatedToday != date ||
              now.hour < dailyScoreProvisionalCutoffHour) {
            continue; // gate: today stays pending until complete
          }
          final computedAt = _now().millisecondsSinceEpoch;
          final ok = await store.persistScore(
            date,
            dailyScore: computation.dailyScore,
            scoreSleep: computation.sleepScoreRounded,
            scoreHrv: computation.hrvScoreRounded,
            scoreRestingHr: computation.restingHrScoreRounded,
            scoreSource: dailyScoreSourceAuto,
            scoreComputedAt: computedAt,
            scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
            scoreHrvSeries: computation.hrvSeries,
            scoreProvisional: true,
          );
          // Provisional computations are NOT queued for sync:
          // a provisional never reaches the server, so no server
          // record can strand a provisional number as final.
          if (ok) written++;
          continue;
        }
        // One computedAt for the whole persist: the store's
        // score metadata and the sync payload must carry the
        // SAME stamp, or the hydration conflict rule would be
        // comparing two different clocks for one record.
        final computedAt = _now().millisecondsSinceEpoch;
        final ok = await store.persistScore(
          date,
          dailyScore: computation.dailyScore,
          scoreSleep: computation.sleepScoreRounded,
          scoreHrv: computation.hrvScoreRounded,
          scoreRestingHr: computation.restingHrScoreRounded,
          scoreSource: dailyScoreSourceAuto,
          scoreComputedAt: computedAt,
          scoreAlgorithmVersion: dailyScoreAlgorithmVersion,
          scoreHrvSeries: computation.hrvSeries,
          // WATCH V2 pull-before-score provenance (Dec 9, 2026):
          // the capture stamp in force at compute time — the pull
          // this computation followed (the post-capture run's own
          // capture, or the most recent successful capture whose
          // merged data the store holds). Null when no capture has
          // ever landed, in which case the wear gate treats the
          // score as unproven and does not carry it.
          scorePullAtMs: store.lastCaptureMs,
        );
        if (ok) {
          written++;
          // Sync hook: queue the JUST-PERSISTED computation for
          // upload. Fire-and-forget by design (see [scoreSync]);
          // a queue/flush failure leaves the record queued for
          // the next trigger and never reaches this run.
          scoreSync?.queueComputation(
            computation,
            source: dailyScoreSourceAuto,
            computedAt: computedAt,
          );
        }
      }
      return written;
    } catch (_) {
      return 0;
    }
  }
}
