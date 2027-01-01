import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'package:tabs_lab/src/data/battery_depletion_notification.dart';
import 'package:tabs_lab/src/data/crash_reporting.dart';
import 'package:tabs_lab/src/data/device_diagnostics_upload.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/energy_battery.dart'
    show
        BatteryHold,
        BatteryHrSample,
        EnergyBatteryConfig,
        aggregateBatteryEu,
        batteryCalendarDate,
        batteryDateKey,
        batteryFreshWindowStart,
        isBatteryCalibrationDayEligible,
        isBatteryCalibrationValid,
        isDateInBatteryTrailingWindow;
import 'package:tabs_lab/src/data/energy_battery_store.dart'
    show BatteryDaySummary, BatterySessionFence, EnergyBatteryStore;
import 'package:tabs_lab/src/data/health_data.dart'
    show HrSample, HrSpikeEvent, computeDailyHrSpikeSummary;
import 'package:tabs_lab/src/data/hc_availability.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_capture_claim.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart'
    show HistoryMetric;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/heart_history_backfill.dart';
import 'package:tabs_lab/src/data/spike_input.dart' show extractSpikeHighMs;
import 'package:tabs_lab/src/data/spike_capture_timing_store.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/progress_report.dart'
    show DataSourceStatus, deriveMetricStatus;

/// R70 WS1b — Health Connect → [HealthHistoryStore] capture.
///
/// Every capture merges through `mergeRefresh`: Health Connect is
/// the source of truth inside its retention window, and everything
/// older than the window survives untouched (the store never
/// shrinks — the Sep 30, 2026 lesson).
///
/// Throttle: captures are skipped when the last successful capture
/// was < [throttle] ago, unless forced — or unless the capture is
/// an app-open capture ([captureOnAppOpen], founder directive,
/// Oct 22, 2026: "we sync every time the app is opened and every
/// 30 minutes in the background"). The throttle relaxation is
/// SCOPED to that foreground entry point: every other non-forced
/// caller — the background runner included — stays governed by
/// the shared [throttle] stamp exactly as before (Juno ruling,
/// Oct 22, 2026, C1/C2). The first-ever capture (empty store) is
/// a forced full backfill. Capture NEVER throws — a failure must
/// never break a screen.
///
/// Perf-lag fix (Nov 23, 2026): the app-open relaxation now has
/// its own freshness floor, [appOpenMinInterval] — an app-open
/// capture whose last successful capture stamp is younger than
/// that floor is skipped, so every home landing / app resume no
/// longer pays a full capture. Opens after a real gap (>= the
/// floor) still capture, preserving the founder's
/// freshness-on-open intent.
///
/// Background Health Connect Sync (Dec 1, 2026, DESIGN §§2–3):
/// every non-forced run of [captureFromHealthConnect] is a
/// DUE-DAYS PASS (marker `HC_DUE_PASS`). Per-day / per-type
/// coverage watermarks ([HcCoverageStore], key `hc-coverage-v1`)
/// decide what is owed: a leg reads a window covering its oldest
/// due day (never narrower than its legacy window), a clean leg
/// success marks every day its read covered, and a failed or
/// partial leg marks nothing — its days stay due and are
/// retried by the next pass. One pass implementation serves
/// every door; the doors differ only in their entry gate:
/// - app-open ([captureOnAppOpen]): the 30-min freshness floor
///   above — unchanged;
/// - background ([captureInBackground]): NO 6h throttle and no
///   freshness floor — the coordinator ruling (DESIGN §3) is
///   that coverage makes the blunt 6h throttle unnecessary for
///   the background door (due work is by construction unfinished
///   work), and the WorkManager 30-minute cadence bounds its
///   frequency. It is neither the app-open bypass nor a force:
///   Juno's no-bypass / no-force discipline for the background
///   is preserved as its own distinct intent;
/// - plain ([capture]): the shared 6h [throttle] — unchanged
///   (Juno ruling, Oct 22, 2026, C2: the relaxation was scoped
///   to the open entry point; Home / repository callers keep
///   the throttle the cadence tests pin);
/// - forced: no entry gate and no due scoping — full legacy
///   windows, exactly as before (post-grant + refresh
///   semantics).
///
/// Per-metric read failures are never swallowed either: each
/// read's outcome object (Phase 2 §1 — `HcReadOutcome`) carries
/// its own failure code, which is persisted to the store's
/// capture diagnostics (see
/// [HealthHistoryStore.recordCaptureDiagnostics]) — a failed HRV
/// read leaves a visible trace instead of looking like no HRV.
/// The HRV leg also records its outcome numbers there (partial
/// code, raw sample count, attributed day count). Since PR-3 the
/// capture path claims NOTHING from the service's legacy
/// error-slot fields: attribution rides on the outcome objects
/// alone, exactly as the union's does.
/// Phase 2 PR-3 — one capture leg's read evidence, claimed from
/// THAT leg's own `HcReadOutcome` object (never from the service's
/// legacy slot fields). This is the capture path's input surface
/// for the ONE shared per-metric derivation
/// ([deriveMetricStatus]): the booleans below are exactly that
/// function's `readFailed` / `partialRead` /
/// `readSecurityException` inputs, recorded per capture metric
/// (`restingHr`, `sleep`, `hrv`, `calories`, `spikes` — the
/// capture's own names) so the P2 identity fixtures can derive
/// the capture path's per-metric availability states from the
/// capture's OWN recorded evidence and assert them identical to
/// the report collector's, instead of restaging the reads.
class CaptureMetricEvidence {
  /// The leg's outcome carried a non-empty failure code.
  final bool readFailed;

  /// The leg's outcome carried a non-empty partial code (real
  /// data, some chunks missing — not a failure).
  final bool partialRead;

  /// The leg failed AND its outcome's detail names a
  /// SecurityException — the stale/wedged grant signature for
  /// that metric (mirrors `HcReadOutcome.failedWithSecurityException`).
  final bool readSecurityException;

  /// The leg's failure code (null unless [readFailed]).
  final String? errorCode;

  /// The leg's partial code (null unless [partialRead]).
  final String? partialCode;

  const CaptureMetricEvidence({
    required this.readFailed,
    required this.partialRead,
    required this.readSecurityException,
    this.errorCode,
    this.partialCode,
  });
}

/// Sync-settings package (Nov 23, 2026) — the honest end state
/// of the FIRST capture after a new Health Connect grant, for
/// the Settings Connected Apps card and the Connections row
/// (Juno's binding show conditions, JUNO-COPY.md Part 2):
/// - [dataCameThrough]: the capture finished and data of a
///   newly granted kind actually came through;
/// - [noDataYet]: the capture's reads succeeded but Health
///   Connect held no data of that kind;
/// - [readFailed]: the capture's relevant reads failed.
enum PostGrantCaptureOutcome { dataCameThrough, noDataYet, readFailed }

/// Lifecycle of a post-grant capture (see
/// [HealthHistorySync.captureAfterGrant]).
enum PostGrantCapturePhase { idle, running, settled }

/// The shared post-grant capture status: written by whichever
/// host ran the post-grant capture, read by the Settings
/// Connected Apps card and the Connections row so both surfaces
/// tell the same story about the same run.
class PostGrantCaptureStatus {
  final PostGrantCapturePhase phase;

  /// Non-null only when [phase] is settled.
  final PostGrantCaptureOutcome? outcome;

  /// The permissions the capture was run for (the newly granted
  /// set's relevant subset, as passed by the host).
  final Set<String> relevantPermissions;

  const PostGrantCaptureStatus({
    required this.phase,
    this.outcome,
    this.relevantPermissions = const {},
  });
}

class HealthHistorySync {
  static const Duration throttle = Duration(hours: 6);

  /// Perf-lag fix (Nov 23, 2026) — the app-open path's own
  /// freshness floor: [captureOnAppOpen] (the `bypassThrottle`
  /// path) skips a run when the last successful capture stamp —
  /// the SAME stamp the 6h [throttle] uses — is younger than
  /// this. The first-ever capture (no stamp / empty store)
  /// still runs. Plain [capture] and forced captures are
  /// unaffected.
  static const Duration appOpenMinInterval = Duration(minutes: 30);

  /// Pure gate decision for the app-open path (testable form of
  /// the check in [captureFromHealthConnect]): true when an
  /// app-open capture should be SKIPPED because the last
  /// successful capture is younger than [appOpenMinInterval].
  /// A missing stamp or a first-ever capture never skips, and a
  /// negative age (clock moved backwards) never skips — exactly
  /// the shared throttle's age handling.
  static bool shouldSkipAppOpenCapture({
    required int nowMs,
    required int? lastCaptureMs,
    required bool isFirst,
  }) {
    if (isFirst || lastCaptureMs == null) return false;
    final age = nowMs - lastCaptureMs;
    return age >= 0 && age < appOpenMinInterval.inMilliseconds;
  }

  /// Pure flag decision for the spike backfill (perf-lag fix,
  /// Nov 23, 2026): the persisted spike-backfill flag sets when
  /// the counts walk covered the full 180-day window with NO
  /// error (`errorCode == null`). A partial walk (some 30-day
  /// chunks failed, their days keep their stored values — the
  /// summary leg's existing contract) no longer blocks the
  /// flag: the successful chunks DID cover their part of the
  /// window, and keeping the flag unset re-walked all 180 days
  /// on every capture forever. [partialCode] is accepted so
  /// callers/tests state it explicitly; it deliberately does
  /// not affect the decision.
  ///
  /// HEART RIDER 3 (Dec 5, 2026, F2): the capture no longer
  /// consults this decision — the flag is now set by the
  /// no-spike-days-due rule at the end of the pass (see
  /// [captureFromHealthConnect]). The function stays as the
  /// pinned record of the retired counts-walk rule.
  static bool spikeBackfillShouldComplete({
    required String? errorCode,
    required String? partialCode,
    required int windowDays,
  }) =>
      errorCode == null && windowDays == 180;

  /// Coverage cleanliness of one leg's outcome (DESIGN §1):
  /// a leg marks its days ONLY on a fully clean read — no
  /// failure code and no partial code (the [noteRead] empty-
  /// string convention: an empty code is no code). A partial
  /// read returned real data, but it did not succeed for every
  /// day in its window, so it marks nothing and its due days
  /// are retried whole.
  static bool _outcomeClean(HcReadOutcome<dynamic> outcome) =>
      (outcome.errorCode == null || outcome.errorCode!.isEmpty) &&
      _capturePartialCode(outcome) == null;

  /// The calorie salvage's trigger (Dec 28, 2026): the leg's
  /// whole-window read ran out of its bound rather than failing
  /// for a reason of its own.
  static bool _calorieReadTimedOut(HcReadOutcome<dynamic> outcome) {
    final code = outcome.errorCode;
    return code != null && code.contains('TIMEOUT');
  }

  /// The marker the leg substitutes for a whole-window read it
  /// skipped because [HealthHistoryStore.caloriesWideReadTimedOut]
  /// says that read is currently hopeless (Jan 1, 2027). It
  /// contains TIMEOUT so [_calorieReadTimedOut] routes it into the
  /// salvage walk, which is the entire point of skipping.
  static const String calorieWideReadSkippedCode =
      'CALORIES_HISTORY_TIMEOUT_SKIPPED';

  static String? _capturePartialCode(HcReadOutcome<dynamic> outcome) {
    final code = outcome.partialCode;
    if (code != null && code.isNotEmpty) return code;
    return (outcome.windowsMissing ?? 0) > 0 ? 'READ_WINDOWS_MISSING' : null;
  }

  /// The spike walk's PER-DAY clean gate (intraday heart-read
  /// fix, Dec 4, 2026): a chunked day read is clean only when
  /// every window landed — no error, no partial, and the window
  /// ledger shows zero missing. The capture's spike walk writes a
  /// day's summary/count only behind this gate; the S2 light
  /// today-only Spikes input send ([sendTodaySpikeInput]) sends
  /// only behind the SAME function, so it can never ship an
  /// input from a partially landed day.
  static bool hrDayReadClean(HcReadOutcome<List<HrSample>> outcome) =>
      _outcomeClean(outcome) && (outcome.windowsMissing ?? 0) == 0;

  /// Intraday heart-read fix (Dec 4, 2026) — the spike-summary
  /// leg's budgets. The leg now walks due days ONE at a time
  /// through the chunked day-reader (concurrency 1 — the old
  /// chunk-concurrency cap, `spikeSummaryMaxConcurrentChunks`,
  /// is retired with the 7-day chunk shape it governed): each
  /// day gets at most [spikeSummaryDayBudget] (a day that
  /// exhausts it defers and stays due), and the leg stops
  /// starting new days after [spikeSummaryPassBudget] (unstarted
  /// days stay due; persisted per-day progress means the
  /// backlog drains across successive captures).
  static const Duration spikeSummaryDayBudget = Duration(seconds: 45);

  /// Chunk width of the calorie salvage walk (Dec 28, 2026;
  /// narrowed Jan 1, 2027): when the whole-window calorie read
  /// comes back unclean, the window is re-read in chunks this
  /// wide, each under its own read bound.
  ///
  /// It was 31 days, to match the routine gap-aware window floor.
  /// On the founder's device a 31-day chunk ALSO exceeded the
  /// bound — the native calorie request cancels at 20 s — so the
  /// salvage landed nothing and calories never reached the store
  /// at all. A chunk that is too wide to land is worth no more
  /// than the wide read it is salvaging, so the width is now 14
  /// days: three reads for a routine window instead of one, and a
  /// walk that actually drains on a dense dataset.
  @visibleForTesting
  static const int caloriesChunkDays = 14;

  /// How many chunk reads in a row may run out of their bound
  /// before the calorie salvage walk gives up for this pass
  /// (Jan 1, 2027). Chunking mends a call that asked for too many
  /// days, not a bridge that answers nothing — and with a narrow
  /// chunk there are a lot of chunks to waste a bound on. Two in
  /// a row is the signal: one can be a slow chunk, two is the
  /// bridge. The days stay due and the next pass takes them.
  @visibleForTesting
  static const int calorieSalvageMaxConsecutiveTimeouts = 2;

  /// Native calorie requests cancel at 20s; allow five seconds for
  /// bridge delivery, cap the calorie leg at one minute, and reserve
  /// time for today's Heart walk and its persistence. Score-critical
  /// scalar reads retain their own timeout.
  static const Duration calorieRequestLimit = Duration(seconds: 25);
  static const Duration calorieLegLimit = Duration(minutes: 1);
  static const Duration calorieHeartReserve = Duration(minutes: 1);
  static const Duration spikeSummaryPassBudget = Duration(minutes: 4);

  /// Largest daily HRV the server accepts; a larger one is out of
  /// range and does not count as coverage evidence.
  static const double _maxDailyHrvMs = 500;

  /// WHOLE-PASS DEADLINE (Dec 26, 2026 — founder report: "it's
  /// almost 2pm why don't I have a score").
  ///
  /// Every leg in the pass was individually bounded, and the pass
  /// as a whole was not. On a dense device the bounds stack: the
  /// resting-HR read times out (3 min), calories times out (3
  /// min), the spike walk takes its full 4-minute budget, and the
  /// battery backfill and tail follow. The pass then runs past
  /// every ceiling Android gives it (the WorkManager worker stops
  /// at 10 minutes, [captureStallLimit] abandons the flight at 10,
  /// the native claim expires at 12), so it is killed BEFORE
  /// `record-pass` — the one step in the pass that is not
  /// best-effort.
  ///
  /// What that cost: `markCaptured` never ran, so
  /// `lastCaptureMs` froze (founder's device: Dec 24, 2:12 PM,
  /// for two and a half days). The post-capture score run is the
  /// ONLY trigger allowed to score TODAY (the TODAY RULE in
  /// daily_score.dart), and it sits after the walk, so today was
  /// never scored: the Daily Score screen read "Today's score has
  /// not been calculated yet" and the Battery sat at "Waiting for
  /// today's Daily Score". A stale `lastCaptureMs` also fails the
  /// watch's score-provenance gate, so the tile read "--" too.
  /// Nothing was wrong with the data — the phone had the sleep and
  /// HRV for the day in hand, inside a pass that never reached the
  /// step that uses them.
  ///
  /// So the pass now has one deadline of its own. Past it, the
  /// remaining BEST-EFFORT work is skipped — the calories read,
  /// unstarted spike days, the battery history backfill, the
  /// tail — and the pass goes to its end: diagnostics, score,
  /// today's battery, `record-pass`, post. Skipped days are
  /// deferred, never failed: they stay due and the next pass
  /// takes them, which is the same contract the spike walk's own
  /// budget has always had. The score-critical legs (resting HR,
  /// sleep, HRV) run critical-first, before any of this, so the
  /// deadline can never cost the score its inputs.
  ///
  /// Six minutes: longer than the three score legs can take
  /// (3 min + 3 min + their merges, worst case, and only one of
  /// them may time out for the day to still score), and far
  /// enough inside the 10-minute ceilings to leave the tail of
  /// the pass room to land.
  @visibleForTesting
  static Duration passDeadline = const Duration(minutes: 6);

  /// How close to the clock the Battery's catch-up read tries to
  /// bring today's heart coverage, and how long one pass may
  /// spend getting it there (founder report, Dec 27, 2026: "this
  /// hasn't really updated all day").
  ///
  /// The zone minutes are a sum over the COVERED part of today,
  /// and coverage used to be advanced only by the spike walk's
  /// full re-read of the day. On a dense day that read times out
  /// (Dec 27 diagnostics: `spikeSummary` READ_TIMEOUT, 0 days, 0
  /// samples, on the only pass of the morning that completed),
  /// and when it does, coverage does not move at all — the
  /// Battery sat on 2h49m of counted time fourteen hours into the
  /// day while the Heart tab, which paints whatever samples are
  /// already stored, showed the whole day.
  ///
  /// So the catch-up read is no longer one hour per pass on one
  /// door. It walks forward an hour at a time, from wherever
  /// coverage stands to the clock, until it reaches the target or
  /// spends its budget, and stops the moment a window returns no
  /// progress. Each window is cheap next to a whole-day read, the
  /// budget bounds the leg the way every other leg is bounded,
  /// and the samples it reads are merged into the day the Heart
  /// screen and the watch push already read from.
  @visibleForTesting
  static Duration batteryCatchUpTarget = const Duration(minutes: 5);

  /// The budget for the catch-up walk above on a pass that is
  /// still inside [passDeadline]. An overdue pass gets
  /// [batteryCatchUpOverdueBudget] instead: one window, so the
  /// Battery still gains an hour of coverage on a pass that has
  /// nothing else left to give, without stretching a pass that
  /// Android is already close to stopping.
  @visibleForTesting
  static Duration batteryCatchUpBudget = const Duration(minutes: 2);

  @visibleForTesting
  static Duration batteryCatchUpOverdueBudget = const Duration(seconds: 25);

  static final HealthHistorySync instance = HealthHistorySync._internal();
  HealthHistorySync._internal()
      : _hc = HealthConnectService(),
        _store = HealthHistoryStore.instance,
        _now = DateTime.now,
        _scoreSync = DailyScoreSync.instance,
        _biometricsSync = DailyBiometricsSync.instance,
        _workoutSync = WorkoutSyncService.instance,
        _coverage = HcCoverageStore.instance,
        _seriesStore = HeartDaySeriesStore.instance,
        _durableSeriesCapture = true,
        _detailStore = HeartDayDetailStore.instance,
        _batteryStore = EnergyBatteryStore.instance,
        _batteryDepletionNotifier = LocalBatteryDepletionNotifier(),
        _timingStore = SpikeCaptureTimingStore.instance,
        _readTimeout = HealthConnectService.readTimeout;

  /// Injectable for tests / WS2 wiring. [readTimeoutOverride]
  /// shortens the per-read bound (see [captureFromHealthConnect])
  /// so a wedged-read test does not wait the production 30 s —
  /// the same pattern as the HC service's probe timeout override.
  /// [scoreSync] wires the post-capture engine's Daily Score
  /// server-sync hook (Oct 28, 2026): the shared [instance] and
  /// the screens' explicit wiring pass it; test constructions
  /// leave it null and scoring stays exactly pre-sync.
  /// [biometricsSync] wires the post-capture daily-biometrics
  /// server sync (MCP spike-data package, Nov 23, 2026) the same
  /// way: [instance] passes it, test constructions leave it null
  /// and captures stay exactly pre-sync.
  /// [workoutSync] wires the post-capture workout sync (Nov 27,
  /// 2026) the same way again: [instance] passes it, test
  /// constructions leave it null.
  factory HealthHistorySync.withDeps({
    HealthConnectService? hc,
    HealthHistoryStore? store,
    DateTime Function()? now,
    Duration? readTimeoutOverride,
    DailyScoreSync? scoreSync,
    DailyBiometricsSync? biometricsSync,
    WorkoutSyncService? workoutSync,
    HcCoverageStore? coverageStore,
    HeartDaySeriesStore? seriesStore,
    HeartDayDetailStore? detailStore,
    EnergyBatteryStore? batteryStore,
    BatteryDepletionNotifier? batteryDepletionNotifier,
    SpikeCaptureTimingStore? timingStore,
  }) =>
      HealthHistorySync._(
          hc ?? HealthConnectService(),
          store ?? HealthHistoryStore.instance,
          now ?? DateTime.now,
          readTimeoutOverride ?? HealthConnectService.readTimeout,
          scoreSync,
          biometricsSync,
          workoutSync,
          coverageStore ?? HcCoverageStore.instance,
          seriesStore ?? HeartDaySeriesStore.instance,
          // A synthetic history-only rig has no raw-series persistence
          // backend. All production wiring and explicit series rigs do.
          seriesStore != null || hc == null,
          detailStore,
          batteryStore,
          batteryDepletionNotifier ??
              (identical(batteryStore, EnergyBatteryStore.instance)
                  ? LocalBatteryDepletionNotifier()
                  : null),
          timingStore ?? (store == null || identical(store, HealthHistoryStore.instance)
              ? SpikeCaptureTimingStore.instance : null));

  HealthHistorySync._(
      this._hc,
      this._store,
      this._now,
      this._readTimeout,
      this._scoreSync,
      this._biometricsSync,
      this._workoutSync,
      this._coverage,
      this._seriesStore,
      this._durableSeriesCapture,
      this._detailStore,
      this._batteryStore,
      this._batteryDepletionNotifier,
      this._timingStore);

  HealthConnectService _hc;
  HealthHistoryStore _store;
  DateTime Function() _now;

  /// The per-day / per-type coverage store the due-days pass
  /// reads and marks (DESIGN §1). Injectable like the other
  /// deps; the shared instance and production wiring use
  /// [HcCoverageStore.instance].
  HcCoverageStore _coverage;

  /// The per-day raw-series store (Heart Instant Load,
  /// Dec 6, 2026): the spike walk persists every CLEAN day's
  /// series here as it lands, so the Heart screen's common
  /// open is a pure local read. Injectable like the other
  /// deps; production uses [HeartDaySeriesStore.instance].
  HeartDaySeriesStore _seriesStore;
  final bool _durableSeriesCapture;

  /// The finalized-day detail store (Heart History Cache,
  /// Dec 6, 2026): the capture tail runs the backfill against
  /// it (see the tail leg in [captureFromHealthConnect]).
  /// Injectable like the other deps; [instance] passes it,
  /// test constructions that leave it null run no backfill —
  /// the workout-leg pattern.
  final HeartDayDetailStore? _detailStore;

  /// Energy Battery v1 — on-phone battery store updated on the capture write
  /// path as each heart day's HR samples land. Injectable like [_detailStore];
  /// [instance] passes [EnergyBatteryStore.instance].
  final EnergyBatteryStore? _batteryStore;
  final BatteryDepletionNotifier? _batteryDepletionNotifier;

  final SpikeCaptureTimingStore? _timingStore;
  @visibleForTesting
  Future<void> debugPendingSpikeTimingWrite = Future.value();

  /// The Daily Score server-sync hook handed to the post-capture
  /// engine run (see the factory doc). Null = sync off.
  final DailyScoreSync? _scoreSync;

  /// The daily-biometrics server-sync hook fired after a capture
  /// (see the factory doc). Null = sync off.
  final DailyBiometricsSync? _biometricsSync;

  /// The workout-sync hook fired after a capture (see the
  /// factory doc). Null = sync off.
  final WorkoutSyncService? _workoutSync;

  /// STATIC — shared across ALL instances, like the flight
  /// state below (Vera Condition 1, sync-settings package):
  /// production constructs fresh [HealthHistorySync.withDeps]
  /// instances per call while the single flight is shared, so
  /// a caller that JOINS another instance's flight (e.g.
  /// [captureAfterGrant] joining DailyScoreRefresher's forced
  /// run) must read the evidence THAT run wrote — as an
  /// instance field it read its own stale/empty map and
  /// settled on the wrong run's outcome. Replaced leg-by-leg
  /// as each capture runs; every capture writes every leg, and
  /// [lastCaptureRowCounts] is replaced whole at run end, so a
  /// completed run's evidence never mixes with a prior run's.
  static final Map<String, CaptureMetricEvidence>
      _lastCaptureEvidence = {};

  /// Phase 2 PR-3 — the most recent capture run's per-metric
  /// read evidence (see [CaptureMetricEvidence]), keyed by the
  /// capture's metric names. In-memory only: the PERSISTED trace
  /// of a capture stays the store's capture diagnostics (codes +
  /// HRV counts); this map additionally carries the
  /// SecurityException flag the diagnostics deliberately do not
  /// persist, so the shared derivation can run over the capture's
  /// own evidence. Replaced leg-by-leg as each capture runs.
  Map<String, CaptureMetricEvidence> get lastCaptureEvidence =>
      Map.unmodifiable(_lastCaptureEvidence);

  /// Phase 2 PR-3 — THE capture path's per-metric availability
  /// state for [metric]: the shared derivation
  /// ([deriveMetricStatus]) over the capture's recorded
  /// [evidence] for that leg, the metric's grant state, and
  /// whether the store holds data for the metric after the
  /// capture (the capture-side analogue of the report union's
  /// data presence: capture is merge-only, so a failed leg's
  /// surviving store data is exactly what a later union would
  /// surface from the store).
  ///
  /// Capture's own bookkeeping (the failures map, the succeeded
  /// set, partial suppression of the post-capture score compute)
  /// is NOT an availability derivation and does not go through
  /// this function: it answers a different question — did THIS
  /// run's read fail, partially return, or succeed — with no
  /// grant or data-presence inputs, and its rules (an HRV partial
  /// is recorded via the diagnostics' partial code, never as a
  /// failure; any partial leg suppresses scoring) are
  /// capture-local by design (design §5). What IS shared is the
  /// availability STATE vocabulary: any per-metric state claimed
  /// ABOUT a capture is derived here, through the same function
  /// the report collector uses, from the same-named inputs.
  static DataSourceStatus deriveCaptureMetricStatus({
    required HcMetricGrantState grant,
    required CaptureMetricEvidence evidence,
    required bool storeHasData,
  }) =>
      deriveMetricStatus(
        grant: grant,
        partialRead: evidence.partialRead,
        readFailed: evidence.readFailed,
        readSecurityException: evidence.readSecurityException,
        unionHasData: storeHasData,
      );

  /// The [HistoryMetric] a capture metric name feeds, for grant
  /// derivation via [hcMetricGrantState] (the capture's names are
  /// its diagnostics names; `sleep` covers deep sleep exactly as
  /// the report's deepSleep section mirrors its sleep section).
  static HistoryMetric? historyMetricForCaptureMetric(String metric) =>
      switch (metric) {
        'restingHr' => HistoryMetric.restingHr,
        'sleep' => HistoryMetric.sleep,
        'hrv' => HistoryMetric.hrv,
        'calories' => HistoryMetric.calories,
        'spikes' => HistoryMetric.spikes,
        _ => null,
      };

  /// The bound applied to every Health Connect read inside a
  /// capture (V-2): [HealthConnectService.readTimeout] in
  /// production.
  final Duration _readTimeout;

  /// Test hook: swap the dependencies of the shared instance.
  void debugSetDeps({
    HealthConnectService? hc,
    HealthHistoryStore? store,
    DateTime Function()? now,
    HcCoverageStore? coverageStore,
  }) {
    if (hc != null) _hc = hc;
    if (store != null) _store = store;
    if (now != null) _now = now;
    if (coverageStore != null) _coverage = coverageStore;
  }

  /// The most recent completed due-days pass's diagnostics
  /// (DESIGN §5: per-type due / read / failed counts — counts
  /// only, no health values), or null when no pass has
  /// completed in this isolate. STATIC / shared across
  /// instances for the same reason as [_lastCaptureEvidence]:
  /// the pass runs on the shared single flight, so its record
  /// describes the flight's run, not any one instance. The
  /// durable copy lives in the coverage store
  /// ([HcCoverageStore.lastPass]).
  static HcPassDiagnostics? _lastPassDiagnostics;
  HcPassDiagnostics? get lastPassDiagnostics => _lastPassDiagnostics;

  /// Test hook (the [debugResetFlight] pattern): clear the
  /// shared last-pass diagnostics so a test cannot inherit a
  /// prior run's record.
  static void debugResetPassDiagnostics() {
    _lastPassDiagnostics = null;
  }

  // ── Single-flight (V-2 correction, delta-2) ─────────────────
  //
  // Repeated snapshot triggers (Home's _loadDailyScore fires from
  // several lifecycle points) used to stack CONCURRENT captures:
  // the throttle stamps only at the END of a run, so parallel
  // callers all passed the check and all read Health Connect.
  // Now one run is shared:
  // - a non-forced call while a run is in flight JOINS that run
  //   (same future, no second read);
  // - an app-open call ([captureOnAppOpen]) while a run is in
  //   flight joins it too — it never chains;
  // - a forced call while a FORCED run is in flight joins it;
  // - a forced call while a NON-forced run is in flight waits for
  //   that run to finish, then starts its own forced run (the
  //   refresh button's semantics are preserved: its capture is
  //   never silently downgraded to the in-flight throttled run).
  //
  // The flight state is STATIC — shared across ALL instances in
  // the isolate (delta-2): production defaults construct a FRESH
  // [HealthHistorySync.withDeps] per call (Home's
  // _loadDailyScore, DailyScoreScreen, DailyScoreRefresher),
  // while HealthRepository and the background runner use
  // [instance] — as instance fields those were four separate
  // flight domains and the dedupe never engaged in production.
  // Shared state makes any instance's in-flight run the one run
  // every other instance joins or chains behind. The chained
  // forced run is started by the instance that received the
  // forced call, exactly as before.
  static Future<bool>? _inFlightCapture;
  static Future<bool>? _inFlightCapturePost;
  static Future<bool>? _inFlightScalarLegs;
  static bool _inFlightForced = false;

  /// Test hook (the [debugSetDeps] pattern): clear the shared
  /// single-flight state so tests that pend a capture cannot
  /// leak an in-flight run into the next test. Production code
  /// never calls this — a live run's own identity cleanup in
  /// [_startCapture] clears the milestones when the flight ends.
  static void debugResetFlight() {
    _inFlightStartedAt = null;
    _abandonInFlight = null;
    _inFlightCapture = null;
    _inFlightCapturePost = null;
    _inFlightScalarLegs = null;
    _inFlightForced = false;
  }

  /// Sync-settings package (Nov 23, 2026) — the in-flight
  /// capture future, exposed so surfaces can show a truthful
  /// working state while a capture runs (the flight itself was
  /// previously private, so no surface could observe it).
  /// Null when no capture is running.
  Future<bool>? get inFlightCapture => _inFlightCapture;

  /// Whether a capture is running right now (any entry point).
  bool get captureInFlight => _liveInFlight() != null;

  // ── Post-grant capture (sync-settings package) ────────────
  //
  // After a NEW permission grant, the data the user just
  // approved must actually be read — promptly, and visibly.
  // The pre-package app had no such trigger: hosts stopped at
  // re-probing grant state, and the only follow-on capture was
  // the repository's throttled plain capture, which a fresh
  // stamp from a pre-grant run could suppress for 6h.
  //
  // Entry design (verified against PR #161, 0e2a5119): the
  // post-grant capture is `capture(force: true)`. In
  // [captureFromHealthConnect] BOTH skip gates — the 6h
  // throttle and #161's 30-min app-open floor
  // ([shouldSkipAppOpenCapture]) — are conditioned on
  // `!force`, so a forced run is guaranteed against both,
  // including a successful capture 10 minutes before the
  // grant. `captureOnAppOpen()` is NOT sufficient for this
  // (it is the floor's subject). Single-flight semantics are
  // force's own: join an in-flight forced run, or chain a
  // fresh forced run behind an in-flight non-forced run — the
  // post-grant run is never silently downgraded to a run that
  // started before the grant.
  static PostGrantCaptureStatus _postGrantStatus =
      const PostGrantCaptureStatus(phase: PostGrantCapturePhase.idle);

  /// The shared post-grant capture status (static, like the
  /// flight state: hosts and surfaces construct different
  /// [HealthHistorySync] instances, and the status must be the
  /// same object of truth for all of them).
  PostGrantCaptureStatus get postGrantStatus => _postGrantStatus;

  /// Test hook: reset the shared post-grant status. Also
  /// clears the shared capture evidence the status derives
  /// from (see [debugResetCaptureEvidence]) — resetting one
  /// without the other would leave a test's settled outcome
  /// readable from a prior test's run.
  static void debugResetPostGrantStatus() {
    _postGrantStatus =
        const PostGrantCaptureStatus(phase: PostGrantCapturePhase.idle);
    debugResetCaptureEvidence();
  }

  /// Test hook (the [debugResetFlight] pattern): clear the
  /// shared capture evidence + row counts so a test that
  /// constructs multiple instances cannot inherit a prior
  /// run's outcome evidence. Production code never calls
  /// this — a capture run's own writes are the only clearing
  /// path there (each run replaces the row counts whole and
  /// rewrites every leg's evidence).
  static void debugResetCaptureEvidence() {
    _lastCaptureEvidence.clear();
    _lastCaptureRowCounts = const {};
  }

  /// The most recent completed capture's per-metric row counts
  /// (how many day-rows each leg's read returned THIS run),
  /// keyed by the capture's metric names. This is the "data
  /// came through" evidence for the post-grant end states: a
  /// clean read that returned zero rows is the no-data state,
  /// not a success-with-data. STATIC/shared across instances
  /// for the same reason as [_lastCaptureEvidence] (Vera
  /// Condition 1): it describes the shared flight's run, not
  /// any one instance.
  Map<String, int> get lastCaptureRowCounts =>
      Map.unmodifiable(_lastCaptureRowCounts);
  static Map<String, int> _lastCaptureRowCounts = const {};

  /// Pure mapping: the capture metric names a permission set
  /// is relevant to, via [reportMetricPermissions] (the ONE
  /// metric→permissions map). Permissions no capture leg reads
  /// (Steps, Weight, …) map to nothing.
  static Set<String> captureMetricsForPermissions(
      Set<String> permissions) {
    final out = <String>{};
    for (final name
        in const ['restingHr', 'sleep', 'hrv', 'calories', 'spikes']) {
      final metric = historyMetricForCaptureMetric(name);
      if (metric == null) continue;
      final perms = reportMetricPermissions[metric] ?? const {};
      if (perms.intersection(permissions).isNotEmpty) out.add(name);
    }
    return out;
  }

  /// Pure end-state derivation for a post-grant capture
  /// (Juno's binding conditions):
  /// - if the run did not complete → read failed (checked
  ///   FIRST: a run that did not complete produced no evidence
  ///   of its own, so no row count can belong to it — the
  ///   row-count map is only reassigned at the end of a capture
  ///   body that completes, and an incomplete run must never
  ///   settle on a prior completed run's counts; Vera
  ///   Condition 1 remainder);
  /// - else, any relevant leg returned rows → data came
  ///   through;
  /// - else, if EVERY relevant leg failed → read failed;
  /// - else (at least one relevant leg read cleanly or
  ///   partially, none returned rows) → no data yet.
  /// A partial leg (real data, some chunks missing — e.g.
  /// #161's SPIKE_COUNTS_PARTIAL) is NOT a failure here.
  /// [relevantMetrics] empty means every capture metric is
  /// relevant (a grant of a kind no leg reads still gets an
  /// honest verdict from the capture as a whole).
  static PostGrantCaptureOutcome derivePostGrantOutcome({
    required bool ran,
    required Map<String, CaptureMetricEvidence> evidence,
    required Map<String, int> rowCounts,
    required Set<String> relevantMetrics,
  }) {
    final relevant = relevantMetrics.isEmpty
        ? const {'restingHr', 'sleep', 'hrv', 'calories', 'spikes'}
        : relevantMetrics;
    if (!ran) return PostGrantCaptureOutcome.readFailed;
    for (final m in relevant) {
      if ((rowCounts[m] ?? 0) > 0) {
        return PostGrantCaptureOutcome.dataCameThrough;
      }
    }
    var anyRelevant = false;
    var allFailed = true;
    for (final m in relevant) {
      final e = evidence[m];
      if (e == null) continue;
      anyRelevant = true;
      if (!e.readFailed) allFailed = false;
    }
    if (!anyRelevant || allFailed) {
      return PostGrantCaptureOutcome.readFailed;
    }
    return PostGrantCaptureOutcome.noDataYet;
  }

  /// Runs the post-grant capture for a grant that newly
  /// included [relevantPermissions] and records the shared
  /// [postGrantStatus] (running → settled with the derived
  /// outcome). Never throws. Hosts call this fire-and-forget
  /// or awaited, as their surface requires; surfaces read the
  /// status and [inFlightCapture] to render the working state.
  Future<PostGrantCaptureOutcome> captureAfterGrant({
    Set<String> relevantPermissions = const {},
  }) async {
    _postGrantStatus = PostGrantCaptureStatus(
      phase: PostGrantCapturePhase.running,
      relevantPermissions: relevantPermissions,
    );
    var ran = false;
    try {
      ran = await capture(force: true);
    } catch (_) {
      ran = false;
    }
    final outcome = derivePostGrantOutcome(
      ran: ran,
      evidence: _lastCaptureEvidence,
      rowCounts: _lastCaptureRowCounts,
      relevantMetrics: captureMetricsForPermissions(relevantPermissions),
    );
    _postGrantStatus = PostGrantCaptureStatus(
      phase: PostGrantCapturePhase.settled,
      outcome: outcome,
      relevantPermissions: relevantPermissions,
    );
    return outcome;
  }

  /// The WS2-facing entry point: fire-and-forget safe, never throws.
  /// Returns true when a capture actually ran.
  Future<bool> capture({bool force = false}) {
    final inFlight = _liveInFlight();
    if (inFlight != null) {
      if (!force || _inFlightForced) return inFlight;
      // Forced call arriving mid-flight of a non-forced run:
      // chain a fresh forced run behind it.
      return _startCapture(force: true, after: inFlight);
    }
    return _startCapture(force: force);
  }

  /// Starts or joins a normal capture and returns both milestones from
  /// that flight. The scalar future reports whether the scalar phase reached
  /// its merge boundary, including when individual reads failed. It is
  /// false if the run skipped or exited before that boundary.
  ({Future<bool> scalarLegs, Future<bool> complete}) captureForScoreRepaint() {
    final complete = capture();
    return (scalarLegs: _inFlightScalarLegs!, complete: complete);
  }

  /// The app-open entry point (founder directive, Oct 22, 2026):
  /// every app open — cold start and return-from-background —
  /// syncs, so an open-triggered capture is NOT skipped by the
  /// [throttle]. Perf-lag fix (Nov 23, 2026): it IS skipped when
  /// the last successful capture is younger than
  /// [appOpenMinInterval] (30 min) — see [shouldSkipAppOpenCapture].
  /// It is deliberately a DISTINCT intent from
  /// `force`:
  /// - it runs the identical capture (same five reads, same
  ///   merge-only store writes, same post-capture engine run,
  ///   same TODAY RULE, same diagnostics, same end-of-run stamp);
  /// - while ANY run is in flight it JOINS that run — it never
  ///   chains a second run behind it (force's chain-a-second-run
  ///   behavior belongs to the day-detail refresh button alone),
  ///   so one app open produces exactly one capture attempt even
  ///   when Home, the score history, and the health repository
  ///   all attempt one in the same open (they use the plain
  ///   throttled [capture]: they join this run in flight, or are
  ///   throttled by the stamp this run leaves behind);
  /// - an open run counts as NON-forced for flight purposes: a
  ///   forced refresh arriving during it still chains behind it,
  ///   exactly as it does behind any non-forced run.
  ///
  /// FOREGROUND (Juno ruling, Oct 22, 2026, F1/F2): callers invoke
  /// this synchronously at cold start / resume in the foreground
  /// window. Apple Push Phase 2 also routes live HealthKit observer
  /// wakes here for the active Home session. Scheduled background
  /// work uses [captureInBackground].
  Future<bool> captureOnAppOpen() {
    final inFlight = _liveInFlight();
    if (inFlight != null) return inFlight;
    return _startCapture(force: false, bypassThrottle: true);
  }

  /// The SCORE door (Dec 26, 2026 — founder: "is there a way we
  /// can force a sync when daily score needs something?").
  ///
  /// A pass for the Daily Score and nothing else. The score has
  /// exactly three inputs — resting HR, sleep, HRV — and the
  /// capture already reads them critical-first, ahead of every
  /// leg that has nothing to do with the score. This door runs
  /// with the whole-pass deadline already spent (see
  /// [passDeadline]), so each piece of best-effort work the pass
  /// holds declines itself at its own gate: calories defers, the
  /// spike walk starts no day, the battery history catch-up is
  /// skipped. What is left is the three reads, the merge, the
  /// score, today's battery, `record-pass` and the post — minutes
  /// on a device whose full pass takes 7 to 21 and keeps being
  /// killed before it can write anything down.
  ///
  /// Nothing is lost by the skipping: every day those legs did
  /// not read stays due, and the next full pass takes them.
  ///
  /// Both throttles are bypassed (like a forced run) because the
  /// callers only open this door when today has NO score — the
  /// state in which a throttle has nothing to protect and the
  /// user is looking at an empty card. Unlike a forced run it
  /// keeps due-day scoping, so it asks Health Connect for the
  /// days it is missing rather than the full legacy windows.
  ///
  /// An in-flight capture is joined rather than raced: a second
  /// pass reading the same bridge is the contention this file
  /// has spent months removing, and with the deadline in place
  /// the run already going will reach the score itself.
  Future<bool> captureForScore() {
    final inFlight = _liveInFlight();
    if (inFlight != null) return inFlight;
    return _startCapture(force: false, scoreDoor: true);
  }

  /// The BACKGROUND entry point (Background Health Connect
  /// Sync, Dec 1, 2026, DESIGN §§3–4): the due-days pass as the
  /// background runner's door. Its entry gate is due-ness
  /// itself — it is NOT subject to the shared 6h [throttle]
  /// (coordinator ruling, DESIGN §3: coverage makes the blunt
  /// throttle unnecessary for this door; the WorkManager
  /// 30-minute cadence is its frequency bound) and NOT subject
  /// to the app-open freshness floor (a foreground concept).
  /// It is a DISTINCT intent from both [captureOnAppOpen] and
  /// `force`: the background never borrows the app-open bypass
  /// and never forces (Juno's no-bypass / no-force discipline,
  /// preserved) — this door simply has its own gate. Inside the
  /// pass it additionally runs the workout leg FIRST and
  /// AWAITED (DESIGN §4), so a background wake cannot end
  /// before its workout sync settles.
  ///
  /// BACKGROUND ONLY: the sole production caller is the Daily
  /// Score background runner's production capture wiring,
  /// itself gated on the verified background grant. Like the
  /// app-open entry, it joins any in-flight run and never
  /// chains; it counts as NON-forced for flight purposes.
  Future<bool> captureInBackground() => captureInBackgroundWithPost().capture;

  /// The caller holds the shared background claim. Keep both futures from
  /// the same flight even after its tail POST or capture has settled.
  ({Future<bool> capture, Future<bool> post}) captureInBackgroundWithPost(
      {bool scoreDoor = false}) {
    final inFlight = _liveInFlight();
    final capture = inFlight ??
        _startCapture(
            force: false, backgroundDoor: true, scoreDoor: scoreDoor);
    return (capture: capture, post: _inFlightCapturePost!);
  }

  /// Whether a background wake should take the SCORE DOOR rather
  /// than the full due-days pass (morning score latency, Jan 1,
  /// 2027 — founder: "why are we waiting for sleep and HRV when
  /// Google health already has it").
  ///
  /// Google Health publishes a night's sleep and HRV to Health
  /// Connect well after its own screens show them — about an hour,
  /// on the founder's device on Jan 1 2027. So the morning is
  /// exactly the window where the wake that matters is the one
  /// that reads those three values, and exactly the window where
  /// the full pass is at its most expensive: calories time out,
  /// the spike walk grinds through tens of thousands of samples,
  /// the pass takes 5 to 6 minutes, and Android killed the app
  /// for low memory five times in one morning. A wake that costs
  /// six minutes and gets killed reads nothing at all.
  ///
  /// So while today has no score, the background wake reads the
  /// three score inputs and writes them down — about a minute —
  /// and the full pass resumes on the next wake after the score
  /// lands. Nothing is skipped permanently: every day those legs
  /// did not read stays due, exactly as [captureForScore]
  /// documents.
  static bool backgroundShouldTakeScoreDoor({
    required bool todayHasScore,
  }) =>
      !todayHasScore;

  /// S2 — the LIGHTWEIGHT TODAY-ONLY Spikes input send (DESIGN
  /// §4.1 trigger 2), fired on app open/resume and on the
  /// background sync tick: read TODAY's HR samples only (one day,
  /// one data type, the walk's own chunked day-reader and budget),
  /// compute both Spikes fields from that read, and POST the single-day row
  /// through [DailyBiometricsSync.sendSpikeInputFor].
  ///
  /// - CLEAN GATE (DESIGN §8): inherited, not re-invented — it
  ///   sends only when [hrDayReadClean] passes, the exact per-day
  ///   gate behind which the capture's walk writes the count.
  /// - No contention: it first awaits [after] (the trigger's
  ///   capture run) or else any in-flight capture, so its read
  ///   never overlaps a capture's reads. If that capture's walk
  ///   already recorded a clean today input since this call, the
  ///   read is skipped (the post-capture POST carries it).
  /// - Failure tolerance / owner discipline: the POST is
  ///   [DailyBiometricsSync]'s (merge-upsert, refused under owner
  ///   conflict); a failed run leaves nothing to retry — the next
  ///   trigger reads and sends again.
  /// - No biometrics sync wired → no read, no send.
  ///
  /// Never throws. True only when an input POST landed.
  Future<bool> sendTodaySpikeInput({Future<bool>? after}) async {
    final biometrics = _biometricsSync;
    if (biometrics == null) return false;
    try {
      final startedAtMs = _now().millisecondsSinceEpoch;
      final waitFor = after ?? _liveInFlight();
      if (waitFor != null) {
        try {
          await waitFor;
        } catch (_) {}
      }
      final now = _now();
      final todayStr = _historyDateStr(now);
      final stamp = _store.ownerStamp;
      final recordedAt = biometrics.spikeInputs.recordedAtMs(todayStr);
      if (recordedAt != null &&
          recordedAt >= startedAtMs &&
          biometrics.spikeInputs.isForOwner(todayStr, stamp)) {
        return false;
      }
      final outcome = await _hc.readHrDayChunked(
        day: DateTime(now.year, now.month, now.day),
        budget: spikeSummaryDayBudget,
        clock: _now,
        windowTimeout: _readTimeout < HealthConnectService.chunkedWindowTimeout
            ? _readTimeout
            : HealthConnectService.chunkedWindowTimeout,
      );
      if (!hrDayReadClean(outcome)) return false;
      final highMs = extractSpikeHighMs(outcome.value);
      if (highMs == null) return false;
      return await biometrics.sendSpikeInputFor(
        todayStr,
        highMs: highMs,
        spikeCount: computeDailyHrSpikeSummary(outcome.value)!.spikeCount,
        stamp: stamp,
      );
    } catch (_) {
      return false;
    }
  }

  /// A foreground Battery retry uses the due-days pass, not a forced scan.
  /// Its Home caller owns the consent check and bounded backoff.
  Future<bool> captureForBatteryHistory({required bool Function() canStart}) {
    if (!canStart()) return Future.value(false);
    // Do not wait behind unrelated historical provider reads when today's
    // owner-bound Heart cache already satisfies Battery's coverage checks.
    final inFlight = _liveInFlight();
    if (inFlight != null) {
      unawaited(recoverTodayBatteryFromSavedHeart());
      return inFlight;
    }
    return _startCapture(
      force: false,
      batteryRetryDoor: true,
      canStart: canStart,
    );
  }

  Future<bool> _startCapture({
    required bool force,
    bool bypassThrottle = false,
    bool backgroundDoor = false,
    bool batteryRetryDoor = false,
    bool scoreDoor = false,
    bool Function()? canStart,
    Future<bool>? after,
  }) {
    final scalarLegs = Completer<bool>();
    final capture = Completer<bool>();
    final post = Completer<bool>();
    final coordinate = !backgroundDoor && usesAndroidHealthCaptureClaim;
    void finishNotRun() {
      if (!post.isCompleted) post.complete(false);
      if (!capture.isCompleted) capture.complete(false);
    }
    Future<void> start() async {
      if (canStart?.call() == false) {
        finishNotRun();
        return;
      }
      if (coordinate) {
        await adoptBackgroundCaptureFromDisk(history: _store, coverage: _coverage);
      }
      if (canStart?.call() == false) {
        finishNotRun();
        return;
      }
      final ran = await _captureFromHealthConnect(
        force: force,
        bypassThrottle: bypassThrottle,
        backgroundDoor: backgroundDoor,
        batteryRetryDoor: batteryRetryDoor,
        scoreDoor: scoreDoor,
        coordinated: coordinate,
        onScalarLegsComplete: () {
          if (!scalarLegs.isCompleted) scalarLegs.complete(true);
        },
        onPost: (sent) {
          if (!post.isCompleted) post.complete(sent);
        },
      );
      if (!post.isCompleted) post.complete(false);
      if (!capture.isCompleted) capture.complete(ran);
      if (coordinate) await post.future;
    }

    Future<void> execute() async {
      try {
        if (after != null) await after;
        if (coordinate) {
          await withHealthCaptureClaim(start);
        } else {
          await start();
        }
      } catch (_) {
        finishNotRun();
      }
    }

    final run = capture.future;

    _inFlightCapture = run;
    _inFlightCapturePost = post.future;
    _inFlightScalarLegs = scalarLegs.future;
    _inFlightForced = force;
    void finish() {
      if (!scalarLegs.isCompleted) scalarLegs.complete(false);
      if (identical(_inFlightCapture, run)) {
        _inFlightStartedAt = null;
        _abandonInFlight = null;
        _inFlightCapture = null;
        _inFlightCapturePost = null;
        _inFlightScalarLegs = null;
        _inFlightForced = false;
      }
    }

    // Watch freeze fix (Dec 19, 2026): see [_liveInFlight].
    _inFlightStartedAt = DateTime.now();
    _abandonInFlight = () {
      if (!post.isCompleted) post.complete(false);
      if (!capture.isCompleted) capture.complete(false);
    };
    unawaited(run.then<void>((_) => finish()));
    unawaited(execute());
    return run;
  }

  /// How long one capture flight may stay unsettled before it is
  /// abandoned. Longer than any honest capture (a single Health
  /// Connect request times out at 4m30s); shorter than the native
  /// claim's 12-minute expiry, so a stalled foreground flight
  /// clears first.
  @visibleForTesting
  static Duration captureStallLimit = const Duration(minutes: 10);

  static DateTime? _inFlightStartedAt;
  static void Function()? _abandonInFlight;

  /// Drops the in-flight capture's start time while leaving the flight
  /// itself in place. Test seam only, for the guard in [_liveInFlight]:
  /// no production path is known to reach this state, so what the test
  /// pins is the recovery, not a cause.
  @visibleForTesting
  static void debugDropFlightStartedAt() => _inFlightStartedAt = null;

  /// The in-flight capture to join, unless it has stalled.
  ///
  /// Watch freeze fix (Dec 19, 2026): a capture that stalls (a Health
  /// Connect read that never returns, or a claim that never arrives)
  /// used to stay in flight for the life of the isolate. Every app open
  /// joined it, so nothing was read or posted again until the app was
  /// killed. A flight older than [captureStallLimit] is settled as
  /// not-run and dropped here, so the caller starts a fresh one; the
  /// stalled work's late results are discarded. Checked on join rather
  /// than with a timer, so no timer outlives a capture.
  static Future<bool>? _liveInFlight() {
    final inFlight = _inFlightCapture;
    if (inFlight == null) return null;
    final startedAt = _inFlightStartedAt;
    // A flight with no start time used to be returned unchecked, so
    // the stall limit below never applied to it and it stayed in
    // flight for the life of the isolate — every app open joined a
    // future that would never settle, and nothing was captured,
    // scored or pushed to the watch again until the app was killed.
    // No production path is known to reach that state — the start
    // time is stamped a few synchronous statements after the flight
    // is set. (A device snapshot showing inFlight true with a null
    // startedAtMs is NOT this: that field is the wrapper's own
    // _captureStartedAtMs, and the run is simply waiting on the
    // native claim.) But a flight we cannot time is a flight we
    // cannot vouch for, and the cost of being wrong is an app that
    // needs killing, so it is abandoned like a stalled one.
    if (startedAt != null &&
        DateTime.now().difference(startedAt) < captureStallLimit) {
      return inFlight;
    }
    _abandonInFlight?.call();
    debugResetFlight();
    return null;
  }

  /// Reads the Health Connect windows and merge-refreshes them into
  /// the history store. The reads run CRITICAL-FIRST — resting HR,
  /// sleep, HRV, then the sibling reads (calories, spikes) — so the
  /// score-critical reads are never delayed behind the siblings,
  /// and never contend with zombie native reads a sibling's Dart
  /// timeout left behind (a Dart timeout does not cancel the
  /// native read):
  /// - resting HR: full window 180 days (`readRestingHrHistory`)
  /// - sleep + deep: full window 90 days (`readSleepHistory`)
  /// - HRV: ONE range read (`readHrvSamples`) over 90 days until
  ///   the backfill completes, 31 days after (iOS instead runs the
  ///   SDNN leg — `readHrvSdnnSamples` into `hrvSdnnMs` only,
  ///   scored by the chunk-7 SDNN adaptation in `daily_score.dart`;
  ///   see the platform-split HRV leg in the method body)
  ///   (see
  ///   [HealthHistoryStore.hrvBackfillComplete]: the window is
  ///   keyed off that persisted flag — set only by a CLEAN HRV
  ///   read — not off the day count, B-02); raw samples
  ///   are attributed to local calendar days and reduced to the
  ///   daily top-tier average in Dart (`attributeDailyHrv`). The
  ///   range window retro-fills HRV for days the store already
  ///   holds from other metrics (merge-only: stored values are
  ///   never erased, only refreshed/filled).
  /// - calories: full window 180 days (`readCaloriesHistory`)
  /// - spikes: the chunked day-walk over the raw HR samples
  ///   (HEART RIDER 3, Dec 5, 2026: the SOLE spike-count writer
  ///   — the monolithic `readSpikeCounts` window read is retired
  ///   from the capture, see the leg in the method body) over
  ///   180 days until the spike backfill completes, 31 days on
  ///   routine captures after that; each due day's spike summary
  ///   (count, max + when, minutes over 100/120, top-5 events)
  ///   is computed in Dart and applied per fully clean day, with
  ///   the leg's outcome recorded in the capture diagnostics
  ///   under its own `spikeSummary` entry and the `spikes`
  ///   entry fed from the same walk. VC 100132: the
  ///   window is keyed off the store's persisted
  ///   spikeBackfillComplete flag — set, since HEART RIDER 3,
  ///   by a pass that finds no spike days due inside the full
  ///   180-day sweep (F2) — not off the
  ///   dayCount-derived first-capture test, which collapsed the
  ///   window to 31 days as soon as any sibling metric merged
  ///   data or the first spike read failed, so older spike days
  ///   were never persisted (the B-02 defect shape, spikes
  ///   edition).
  ///
  /// Resting HR / calories / sleep windows are GAP-AWARE on
  /// routine captures: the full window above applies on the
  /// first-ever capture and whenever the store carries no
  /// last-capture stamp; a routine capture instead reads
  /// `clamp(ceil(gapDays) + 2, 31, fullCap)` days, where gapDays
  /// is the time since the last capture — only the gap plus
  /// margin needs re-reading, floored at 31 days so the score's
  /// 28-day baseline window is always fully re-read. The spikes
  /// and HRV windows are not gap-aware (fixed windows, above:
  /// spikes first/routine, HRV keyed off the backfill flag).
  ///
  /// Sleep-totals upgrade (Oct 28, 2026): when the store's
  /// sleep-totals rule version is stale (see
  /// [HealthHistoryStore.currentSleepTotalsRuleVersion]), the
  /// sleep read ignores the gap-aware window and re-reads the
  /// FULL 90 days once — stored nights inside Health Connect's
  /// window were computed under the legacy single-best-bout rule
  /// and would otherwise keep those stale totals indefinitely,
  /// since routine captures only re-read the gap-aware window.
  /// The store is stamped to the current version only when that
  /// full sleep read completes cleanly (no error, no partial);
  /// a failed or partial sleep read leaves the version stale so
  /// the next capture retries the full window.
  /// [bypassThrottle] is the app-open intent (see
  /// [captureOnAppOpen]): it skips ONLY the 6h throttle check
  /// below, subject to its own [appOpenMinInterval] freshness
  /// floor — nothing else about the run changes. Direct callers
  /// outside the sync's own entry points should not pass it;
  /// [force] keeps its exact prior meaning for its existing
  /// callers.
  /// [backgroundDoor] is the background intent (see
  /// [captureInBackground]): it skips BOTH the 6h throttle and
  /// the freshness floor (its gate is due-ness + the caller's
  /// grant gate + the WorkManager cadence), runs the workout
  /// leg first and awaited, and is never combined with [force]
  /// or [bypassThrottle] by any caller.
  ///
  /// Due-days pass (DESIGN §§2–3): on every NON-forced run the
  /// legs' read windows and coverage marks are driven by the
  /// per-day / per-type coverage watermarks (see the class
  /// doc). A forced run bypasses due scoping entirely — full
  /// legacy windows for every leg — but its successful reads
  /// still MARK coverage (a read that landed is a read that
  /// landed, whatever door opened it).
  Future<bool> captureFromHealthConnect({
    bool force = false,
    bool bypassThrottle = false,
    bool backgroundDoor = false,
  }) =>
      _captureFromHealthConnect(
        force: force,
        bypassThrottle: bypassThrottle,
        backgroundDoor: backgroundDoor,
      );

  /// Device diagnostics (Dec 19, 2026): the step the running capture
  /// has reached, and the error type that stopped the last one. Codes
  /// only. Read by [DeviceDiagnosticsUpload] and recorded per run under
  /// the store's `captureRun` entry, so a capture that dies or hangs
  /// partway shows where.
  static String _captureStage = 'idle';
  static String? _captureErrorType;
  static int? _captureStartedAtMs;
  static String get captureStage => _captureStage;
  static int? get captureStartedAtMs => _captureStartedAtMs;

  Future<bool> _captureFromHealthConnect({
    required bool force,
    required bool bypassThrottle,
    required bool backgroundDoor,
    bool batteryRetryDoor = false,
    bool scoreDoor = false,
    bool coordinated = false,
    void Function()? onScalarLegsComplete,
    void Function(Future<bool>)? onPost,
  }) async {
    final startedAt = DateTime.now().millisecondsSinceEpoch;
    _captureStage = 'started';
    _captureErrorType = null;
    _captureStartedAtMs = startedAt;
    final door = backgroundDoor ? 'background' : (force ? 'forced' : 'foreground');
    var ran = false;
    try {
      ran = await _captureFromHealthConnectRun(
        force: force,
        bypassThrottle: bypassThrottle,
        backgroundDoor: backgroundDoor,
        batteryRetryDoor: batteryRetryDoor,
        scoreDoor: scoreDoor,
        coordinated: coordinated,
        onScalarLegsComplete: onScalarLegsComplete,
        onPost: onPost,
      );
      return ran;
    } finally {
      final stage = _captureStage;
      final error = _captureErrorType;
      final outcome = ran
          ? 'completed'
          : error != null
              ? 'error:$error'
              : 'stopped';
      _captureStage = 'idle';
      _captureStartedAtMs = null;
      await _store.recordCaptureRun(
        outcome: outcome,
        stage: stage,
        door: door,
        startedAtMs: startedAt,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      unawaited(DeviceDiagnosticsUpload.instance.send('capture-$outcome'));
    }
  }

  Future<bool> _captureFromHealthConnectRun({
    required bool force,
    required bool bypassThrottle,
    required bool backgroundDoor,
    bool batteryRetryDoor = false,
    bool scoreDoor = false,
    bool coordinated = false,
    void Function()? onScalarLegsComplete,
    void Function(Future<bool>)? onPost,
  }) async {
    // Battery session authority at admission, taken before this capture's
    // first await and carried through every battery warm and mutation below.
    final batteryAdmission = EnergyBatteryStore.sessionFence;
    try {
      await _store.warmFromDisk();
      final stamp = _store.ownerStamp;
      final sleepRuleUpgradePending = _store.sleepTotalsRuleVersion <
          HealthHistoryStore.currentSleepTotalsRuleVersion;
      final now = _now();
      final nowMs = now.millisecondsSinceEpoch;
      final completion =
          coordinated ? await _store.readCaptureCompletion() : null;
      if (!_store.stampIsCurrent(stamp)) return false;
      final isFirst = (await _store.dayCount()) == 0;
      final last = _store.lastCaptureMs;
      final lastForThrottle = completion == null
          ? last
          : completion.date == _historyDateStr(now)
              ? completion.completedAtMs
              : null;
      if (!force && !scoreDoor && bypassThrottle &&
          shouldSkipAppOpenCapture(
              nowMs: now.millisecondsSinceEpoch,
              lastCaptureMs: lastForThrottle,
              isFirst: isFirst)) {
        return false;
      }
      if (!force &&
          !bypassThrottle &&
          !backgroundDoor &&
          !batteryRetryDoor &&
          !scoreDoor &&
          !isFirst &&
          lastForThrottle != null) {
        final age = now.millisecondsSinceEpoch - lastForThrottle;
        if (age >= 0 && age < throttle.inMilliseconds) return false;
      }

      // Whole-pass deadline (Dec 26, 2026): see [passDeadline].
      // Measured from here — after the throttle gates, so a
      // skipped run never burns any of it — on the injectable
      // clock the rest of the pass uses.
      final passStartedAtWall = _now();
      // The SCORE door (Dec 26, 2026) runs with the deadline
      // already spent: see [captureForScore]. Every best-effort
      // leg then declines at the gate it already has, and the
      // pass is the three score reads and the writing down.
      final deadline = scoreDoor ? Duration.zero : passDeadline;
      Duration passElapsed() => _now().difference(passStartedAtWall);
      bool passOverdue() => passElapsed() >= deadline;

      _captureStage = 'due-setup';
      // ── Due-days pass setup (DESIGN §§1–2) ──────────────────
      final historyOwner = stamp.email;
      // A calibrated Battery may already have a usable day in Heart's
      // owner-bound cache, even when the long history walk never finished.
      // Recover it before starting expensive unrelated legs.
      if (batteryRetryDoor) {
        await _recoverTodayBattery(
          now: now, historyStamp: stamp, admission: batteryAdmission,
          catchUp: true, catchUpBudget: batteryCatchUpBudget,
        );
        if (!_store.stampIsCurrent(stamp)) return false;
      }
      final timingEpoch = _timingStore != null && historyOwner != null
          ? SpikeCaptureTimingStore.captureForOwner(historyOwner)
          : null;
      final timingRows = <SpikeCaptureTimingDay>[];
      final timingFloor = timingDayKey(DateTime(now.year, now.month, now.day - 29));
      var coverageReady = true;
      try {
        await _coverage
            .warmFromDisk(currentEmail: historyOwner)
            .timeout(_readTimeout);
      } on TimeoutException {
        // Leave coverage due if its storage channel is wedged.
        coverageReady = false;
      }
      if (!_store.stampIsCurrent(stamp)) return false;

      // A verified coverage owner can already be available while the
      // history store is still unbound. Keep that store's marks usable
      // for this pass, provided neither store changes owner.
      final coverageOwner = _coverage.ownerEmail;
      bool canMarkCoverage() =>
          coverageReady &&
          _coverage.isWarmed &&
          _store.stampIsCurrent(stamp) &&
          _coverage.ownerEmail == coverageOwner &&
          (historyOwner == null || coverageOwner == historyOwner);

      // Heart Instant Load (Dec 6, 2026): the day-series store
      // warms and owner-guards alongside the coverage store —
      // the walk below persists clean days' series into it.
      final seriesOwner = _seriesStore.ownerEmail;
      if (seriesOwner != null &&
          historyOwner != null &&
          seriesOwner != historyOwner) {
        try {
          await _seriesStore.clearIfOwnerMismatch(historyOwner);
        } catch (_) {}
      }
      unawaited(
          _seriesStore.warmFromDisk(currentEmail: historyOwner));
      final coverageMarks = canMarkCoverage()
          ? _coverage.marks
          : const <String, Map<String, int>>{};
      int sweepFor(String type) => hcCoverageSweepDays(
            type,
            hrvBackfillComplete: _store.hrvBackfillComplete,
            spikeBackfillComplete: _store.spikeBackfillComplete,
            // HEART RIDER 3 (Dec 5, 2026, F2): the counts-walk
            // timeout backoff no longer shrinks any window — the
            // mechanism retired with the monolithic counts walk
            // it fed. The store's persisted deferred fields stay
            // in the tree (and in old blobs) but are never
            // consulted again; the sweep is keyed off the
            // backfill flag alone.
            spikeBackfillDeferred: false,
          );
      final dueByType = <String, List<String>>{
        for (final type in kHcCoverageTypes)
          type: force
              ? hcWindowDates(
                  windowDays: hcCoverageFullWindowDays(type), now: now)
              : hcDueDays(
                  marks: coverageMarks,
                  type: type,
                  now: now,
                  sweepDays: sweepFor(type)),
      };
      int dueSpanFor(String type) =>
          hcDueSpanDays(dueDays: dueByType[type] ?? const [], now: now);
      // The window a leg actually reads: its legacy window,
      // widened (never narrowed) to cover its oldest due day,
      // capped at the type's full window. Forced runs keep the
      // legacy window exactly. The window-shaped HC APIs cannot
      // address individual days, so the span to the oldest due
      // day is the scoping the API allows; days inside the
      // window that were already final ride along and are
      // re-marked by the clean read that covered them.
      // The widening is STEPPED (see [kHcWidenStepDays]): a leg
      // whose read keeps failing used to ask for the full window
      // every pass, which is the one depth already proved too
      // expensive to serve, so its days stayed due forever.
      int scopedWindow(String type, int legacyWindow) {
        if (force) return legacyWindow;
        return hcScopedWindowDays(
          legacyWindow: legacyWindow,
          dueSpan: dueSpanFor(type),
          fullWindow: hcCoverageFullWindowDays(type),
        );
      }

      // Per-type pass bookkeeping for the DESIGN §5 diagnostics
      // (counts only): how many of each type's due days this run
      // read (marked) vs left failed. Filled as each leg lands;
      // recorded whole at the end of the pass.
      final passReadDue = <String, int>{};
      final passFailedDue = <String, int>{};
      // HEART RIDER 3 (F3): due days a budget-bounded leg never
      // STARTED — reported separately from attempted-and-failed,
      // so a backlogged pass no longer reads as mass failure.
      final passDeferredDue = <String, int>{};
      void settleLeg(String type,
          {required bool clean,
          required int windowDays,
          Set<String> rejected = const {}}) {
        final due = dueByType[type] ?? const [];
        if (clean) {
          final covered =
              hcWindowDates(windowDays: windowDays, now: now).toSet();
          passReadDue[type] = due
              .where((d) => covered.contains(d) && !rejected.contains(d))
              .length;
          passFailedDue[type] = due.where(rejected.contains).length;
        } else {
          passReadDue[type] = 0;
          passFailedDue[type] = due.length;
        }
      }

      // Whole-pass deadline (Dec 26, 2026): a leg the deadline
      // skipped was never attempted, so it settles as DEFERRED —
      // the spike walk's F3 accounting applied to a scalar leg.
      // Its due days stay due (no coverage marked, no diagnostics
      // entry written, no evidence touched), so the next pass
      // reads them and nothing downstream reads the skip as a
      // read failure.
      void deferLeg(String type) {
        passReadDue[type] = 0;
        passFailedDue[type] = 0;
        passDeferredDue[type] = (dueByType[type] ?? const []).length;
      }

      Future<void> markCoverage(String type, Iterable<String> dates,
          {bool receivedData = false}) async {
        if (!canMarkCoverage()) return;
        try {
          await _coverage.markRead(
            dates: dates,
            type: type,
            readAtMs: nowMs,
            now: now,
            importedAtMs: receivedData && historyOwner != null
                ? _now().millisecondsSinceEpoch
                : null,
          );
        } catch (_) {}
      }

      Future<void> markLeg(String type, int windowDays,
              {bool receivedData = false}) =>
          markCoverage(type, hcWindowDates(windowDays: windowDays, now: now),
              receivedData: receivedData);

      Future<void> markSpikeCoverage(Iterable<String> dates,
          {bool receivedData = false}) async {
        await markCoverage('spikeSummary', dates, receivedData: receivedData);
        await markCoverage('spikeCounts', dates);
      }

      // Background door (DESIGN §4): the workout leg runs
      // FIRST and AWAITED, under the runner's existing grant
      // gate + owner-bound warming (both already done by the
      // caller / the capture head). Other doors keep the
      // historical tail placement (see the capture tail below).
      var backgroundWorkoutsSettled = false;
      if (backgroundDoor && !force) {
        final workoutSync = _workoutSync;
        if (workoutSync != null &&
            (dueByType['workouts'] ?? const []).isNotEmpty) {
          var ok = false;
          try {
            ok = await workoutSync.syncAfterCapture();
          } catch (_) {
            ok = false;
          }
          backgroundWorkoutsSettled = true;
          settleLeg('workouts',
              clean: ok, windowDays: WorkoutSyncService.readWindowDays);
          if (ok) {
            await markLeg('workouts', WorkoutSyncService.readWindowDays);
          }
        }
      }

      // Gap-aware routine windows (resting HR / calories /
      // sleep only — spikes and HRV keep their fixed
      // first/routine windows): routine captures only need to
      // cover the gap since the last capture plus margin,
      // floored at 31 days so the score's 28-day baseline window
      // is always fully re-read; first/absent-stamp captures
      // keep the full backfill.
      int windowDays(int fullCap) {
        final lastCaptureMs = last;
        if (isFirst || lastCaptureMs == null) return fullCap;
        final gapDays =
            ((now.millisecondsSinceEpoch - lastCaptureMs) / 86400000)
                .ceil();
        final days = gapDays + 2;
        if (days < 31) return 31;
        if (days > fullCap) return fullCap;
        return days;
      }

      // Due-days scoping (DESIGN §3): each window is its legacy
      // window widened to cover the leg's oldest due day — a
      // leg whose days stayed due while the shared stamp
      // advanced (a failed leg beside successful siblings)
      // re-reads deep enough to retry them, instead of the
      // gap-aware window stranding them forever (gap 2).
      final restingHrWindowDays =
          scopedWindow('restingHr', windowDays(180));
      final caloriesWindowDays =
          scopedWindow('calories', windowDays(180));
      // A stale sleep-totals rule version forces the full
      // 90-day sleep backfill (like a first capture) regardless
      // of the gap-aware window; the other windows are unchanged.
      final sleepWindowDays = scopedWindow(
          'sleep', sleepRuleUpgradePending ? 90 : windowDays(90));

      final byDate = <String, DailyBiometrics>{};
      void put(String date,
          {int? hr,
          int? sleep,
          int? deep,
          int? spikes,
          int? kcal,
          double? hrv,
          double? sdnn,
          int? maxHr,
          int? maxHrAt,
          int? over100,
          int? over120,
          List<HrSpikeEvent>? spikeEvents}) {
        final prev = byDate[date];
        byDate[date] = DailyBiometrics(
          date: date,
          restingHrBpm: hr ?? prev?.restingHrBpm,
          sleepMinutes: sleep ?? prev?.sleepMinutes,
          deepSleepMinutes: deep ?? prev?.deepSleepMinutes,
          spikeCount: spikes ?? prev?.spikeCount,
          caloriesKcal: kcal ?? prev?.caloriesKcal,
          hrvRmssdMs: hrv ?? prev?.hrvRmssdMs,
          hrvSdnnMs: sdnn ?? prev?.hrvSdnnMs,
          maxHrBpm: maxHr ?? prev?.maxHrBpm,
          maxHrAtMs: maxHrAt ?? prev?.maxHrAtMs,
          minutesOver100: over100 ?? prev?.minutesOver100,
          minutesOver120: over120 ?? prev?.minutesOver120,
          spikeEvents: spikeEvents ?? prev?.spikeEvents,
        );
      }

      // Keep the scalar rows for the terminal merge so capture wins
      // over overlapping snapshot writes that land during the walk.
      final scalarRows = <DailyBiometrics>[];
      // Coverage correctness gate: the days this leg's response
      // answered (the rows in [byDate], plus [alsoSeen] for samples
      // that never reduced to a row) without one valid value. A day
      // the clean response never mentioned is explicitly empty and
      // is not in this set.
      Set<String> rejectedDates(String type,
          [Iterable<String> alsoSeen = const []]) {
        bool hrvInRange(double? v) =>
            v != null && v > 0 && v <= _maxDailyHrvMs;
        final valid = <String>{
          for (final raw in byDate.values)
            if (switch (type) {
              'sleep' => (raw.sleepMinutes ?? 0) > 0,
              'restingHr' => (raw.restingHrBpm ?? 0) > 0,
              'hrv' => hrvInRange(raw.hrvRmssdMs) || hrvInRange(raw.hrvSdnnMs),
              'calories' => (raw.caloriesKcal ?? 0) > 0,
              _ => false,
            })
              raw.date,
        };
        return {...byDate.keys, ...alsoSeen}.difference(valid);
      }

      Future<void> finishScalarLeg(
        String type,
        int windowDays, {
        required bool clean,
        required Set<String> rejected,
      }) async {
        scalarRows.addAll(byDate.values);
        if (clean &&
            await _store.mergeCaptureLeg(byDate.values,
                stamp: stamp, obtainedAtMs: nowMs)) {
          final receivedData = byDate.values.any((raw) {
            final row = raw.sanitized();
            return switch (type) {
              'sleep' => row.sleepMinutes != null || row.deepSleepMinutes != null,
              'restingHr' => row.restingHrBpm != null,
              'hrv' => row.hrvRmssdMs != null || row.hrvSdnnMs != null,
              'calories' => row.caloriesKcal != null,
              _ => false,
            };
          });
          await markCoverage(
              type,
              hcWindowDates(windowDays: windowDays, now: now)
                  .where((d) => !rejected.contains(d)),
              receivedData: receivedData);
        }
        byDate.clear();
      }

      // Capture diagnostics (HRV visibility fix): the HC service
      // fails closed — a failed read returns [] — and the capture
      // used to never look, so e.g. an HRV read blocked by a
      // missing grant (HRV_SAMPLES_READ_FAILED) vanished without
      // a trace while markCaptured still stamped success. Since
      // PR-3 each leg is read through its outcome-carrying
      // variant (Phase 2 §1) and the leg's bookkeeping claims its
      // signals from THAT read's outcome object alone — the
      // reset-then-snapshot protocol over the service's legacy
      // slot fields is DELETED from the capture path, so no code
      // here reads the slots any more and attribution cannot
      // cross-talk with any other reader of the shared service
      // instance. The per-metric outcome is persisted to the
      // store (failures recorded, successes clear their metric's
      // entry), exactly as the slot protocol's snapshots were.
      final captureFailures = <String, String>{};
      final captureSucceeded = <String>{};
      // Sync-settings package: per-leg row counts for THIS run
      // (the post-grant end states' data evidence — see
      // [lastCaptureRowCounts]). Filled as each leg lands.
      final captureRowCounts = <String, int>{};
      // B-02 — set when ANY leg of this capture came back
      // partial (real data, some chunks missing). A partial
      // capture is not a clean capture: it must not complete
      // the HRV backfill, must not clear the affected metric's
      // recorded failure, and must not run the post-capture
      // score compute for PAST days (write-once scores would
      // lock them without the components the failed chunks
      // held). Since Dec 11, 2026 it no longer bars the
      // today-only evaluation — today is re-scorable by
      // design; see the compute trigger at the capture tail.
      var captureHadPartial = false;
      void noteRead(String metric, HcReadOutcome<dynamic> outcome) {
        // PR-3: the leg's evidence for the shared derivation is
        // recorded from the outcome object, in the derivation's
        // own input vocabulary (see [CaptureMetricEvidence]).
        final code = outcome.errorCode;
        final failed = code != null && code.isNotEmpty;
        final partialCode = _capturePartialCode(outcome);
        final partial = partialCode != null && partialCode.isNotEmpty;
        _lastCaptureEvidence[metric] = CaptureMetricEvidence(
          readFailed: failed,
          partialRead: !failed && partial,
          readSecurityException:
              failed && outcome.failedWithSecurityException,
          errorCode: failed ? code : null,
          partialCode: partial ? partialCode : null,
        );
        if (partial) captureHadPartial = true;
        if (failed) {
          captureFailures[metric] = code;
          return;
        }
        if (partial) {
          if (metric == 'hrv') {
            // The HRV partial is already durably recorded via
            // the hrvPartialCode passed to
            // recordCaptureDiagnostics below (its entry is
            // rewritten with the partial code, never cleared) —
            // adding it to captureFailures here would rewrite
            // that entry's errorCode with the partial code and
            // regress that contract. It is in NEITHER set.
          } else {
            // A partial read is NOT a success for its metric:
            // recording the partial code as the metric's failure
            // keeps its earlier failure entry on record instead
            // of the succeeded-loop clearing it (B-02: a partial
            // sleep read used to clear sleep's recorded failure).
            captureFailures[metric] = partialCode;
          }
          return;
        }
        captureSucceeded.add(metric);
      }

      // V-2 — every read is bounded by the HC service's
      // readTimeout, per that service's contract ("callers bound
      // reads with readTimeout"): the sync is a caller and now
      // bounds its own reads. A timeout degrades EXACTLY like a
      // failed read — empty result, a `READ_TIMEOUT` outcome
      // recorded in the metric's diagnostics via noteRead below,
      // the capture completes, and the screens score from store
      // truth and render. Without the bound, one wedged bridge
      // read stalled the snapshot-first loads (Home face, score
      // history) indefinitely.
      Future<HcReadOutcome<List<T>>> boundedRead<T>(
          Future<HcReadOutcome<List<T>>> read, {Duration? limit}) async {
        try {
          return await read.timeout(limit ?? _readTimeout);
        } on TimeoutException {
          return HcReadOutcome<List<T>>(
              value: <T>[], errorCode: 'READ_TIMEOUT');
        }
      }

      // Critical-first order: resting HR → sleep → HRV, then
      // the sibling reads (calories, spikes). Each read's block
      // keeps its outcome and coverage bookkeeping before the merge.
      _captureStage = 'read-restingHr';
      final hrOutcome = await boundedRead(
          _hc.readRestingHrHistoryWithOutcome(restingHrWindowDays));
      noteRead('restingHr', hrOutcome);
      captureRowCounts['restingHr'] = hrOutcome.value.length;
      // Coverage (DESIGN §1): a clean read marks every day its
      // window covered; a failed/partial read marks nothing.
      final hrClean = _outcomeClean(hrOutcome);
      for (final r in hrOutcome.value) {
        put(r.date, hr: r.bpm);
      }
      final hrRejected = rejectedDates('restingHr');
      settleLeg('restingHr',
          clean: hrClean,
          windowDays: restingHrWindowDays,
          rejected: hrRejected);
      await finishScalarLeg('restingHr', restingHrWindowDays,
          clean: hrClean, rejected: hrRejected);
      // Daily Score morning fix (Dec 10, 2026): the sleep leg
      // keeps its ONE totals read (identical call, identical
      // behavior), and the read's outcome now also carries the
      // parsed sleep SESSIONS as a sidecar
      // ([HcReadOutcome.sleepSessions]) — the totals core is
      // expressed on the sessions core over the same bridge
      // payload, so the sessions are the very sessions the
      // totals were summarized from. The HRV legs below consume
      // them for night-shaped attribution. An outcome without
      // the sidecar (a failed read, or a totals read supplied
      // by an override that never runs the core) yields no
      // sessions and attribution degrades to pure calendar for
      // this capture — safe, and the next clean capture
      // re-derives the window.
      _captureStage = 'read-sleep';
      final sleepOutcome = await boundedRead(
          _hc.readSleepHistoryWithOutcome(sleepWindowDays));
      final List<SleepSessionRaw> sleepSessions =
          sleepOutcome.sleepSessions ?? const [];
      noteRead('sleep', sleepOutcome);
      captureRowCounts['sleep'] = sleepOutcome.value.length;
      // Snapshot the sleep leg's cleanliness NOW, from its own
      // outcome: the upgrade stamp below requires the sleep read
      // to have completed with NO error and NO partial. (Strict
      // null checks, exactly as the slot snapshot read them: an
      // empty-string code counted as not-clean for the stamp
      // even though noteRead treats it as no failure.)
      final sleepReadClean =
          sleepOutcome.errorCode == null && sleepOutcome.partialCode == null &&
          (sleepOutcome.windowsMissing ?? 0) == 0;
      // Coverage (DESIGN §1): clean sleep read marks its window.
      final sleepClean = _outcomeClean(sleepOutcome);
      for (final r in sleepOutcome.value) {
        put(r.date, sleep: r.mins, deep: r.deep);
      }
      final sleepRejected = rejectedDates('sleep');
      settleLeg('sleep',
          clean: sleepClean,
          windowDays: sleepWindowDays,
          rejected: sleepRejected);
      await finishScalarLeg('sleep', sleepWindowDays,
          clean: sleepClean, rejected: sleepRejected);

      // HRV — the platform-split leg (chunk 4, design §5).
      //
      // The diagnostics locals are lifted out of the branches:
      // the RMSSD branch fills them exactly as the pre-split code
      // did; the iOS branch leaves them null, so the persisted
      // `hrv` diagnostics entry and the RMSSD backfill flag keep
      // their RMSSD-only meaning on iOS (an SDNN read is not an
      // HRV-RMSSD read and must not rewrite either).
      String? hrvPartialCode;
      int? hrvSampleCount;
      int? hrvDayCount;
      var hrvReadClean = false;
      if (_hc.isIOS) {
        // ── iOS: SDNN (design §5, BINDING) ──────────────────────
        //
        // SETTLED DECISION (chunk 7): the Daily Score's iOS HRV
        // component is scored from SDNN against the user's own
        // personal baselines (series never mixed with RMSSD,
        // baselines rebuilt on platform switch).
        // SDNN SCORING WIRED (chunk 7): `daily_score.dart` reads
        // `hrvSdnnMs` for SDNN-only days, against a baseline
        // drawn only from SDNN days — so an SDNN-only day WITH
        // ≥7 earlier SDNN days scores its HRV component, and one
        // without an SDNN baseline has no HRV component (exactly
        // like an Android day with no RMSSD baseline). Capture
        // itself is unchanged from chunk 4: SDNN days write into
        // `hrvSdnnMs` ONLY and `hrvRmssdMs` stays null on iOS.
        // No SDNN↔RMSSD conversion factor exists or is applied.
        //
        // Bookkeeping deliberately does NOT go through noteRead:
        // the RMSSD backfill flag / `hrv` diagnostics belong to
        // the RMSSD leg alone, and the SDNN leg records its own
        // evidence and its own `sdnn` diagnostics entry instead.
        // One chunk-7 change: an SDNN PARTIAL now sets
        // captureHadPartial (below) — SDNN feeds the score now,
        // so a partial SDNN read gets the same B-02 protection
        // as every other score-feeding leg (a partial capture
        // must not write-once-lock past days missing the HRV
        // component their failed chunks held).
        const sdnnWindowDays = 90;
        final sdnnToday = DateTime(now.year, now.month, now.day);
        final sdnnDates = <String>{
          for (var i = 0; i < sdnnWindowDays; i++)
            _historyDateStr(DateTime(
                sdnnToday.year, sdnnToday.month, sdnnToday.day - i)),
        };
        final sdnnOutcome = await boundedRead(
            _hc.readHrvSdnnSamplesWithOutcome(sdnnWindowDays));
        final sdnnCode = sdnnOutcome.errorCode;
        final sdnnPartialCode = _capturePartialCode(sdnnOutcome);
        // Coverage (DESIGN §1): the SDNN leg fills the `hrv`
        // coverage slot on iOS — clean marks, failed/partial
        // marks nothing, exactly like the RMSSD branch below.
        final sdnnClean = _outcomeClean(sdnnOutcome);
        if (sdnnCode != null && sdnnCode.isNotEmpty) {
          captureFailures['sdnn'] = sdnnCode;
          _lastCaptureEvidence['sdnn'] = CaptureMetricEvidence(
            readFailed: true,
            partialRead: false,
            readSecurityException: sdnnOutcome.failedWithSecurityException,
            errorCode: sdnnCode,
          );
        } else {
          if (sdnnPartialCode == null || sdnnPartialCode.isEmpty) {
            captureSucceeded.add('sdnn');
          } else {
            captureFailures['sdnn'] = sdnnPartialCode;
          }
          _lastCaptureEvidence['sdnn'] = CaptureMetricEvidence(
            readFailed: false,
            partialRead:
                sdnnPartialCode != null && sdnnPartialCode.isNotEmpty,
            readSecurityException: false,
            partialCode: sdnnPartialCode,
          );
          // Chunk 7: SDNN feeds the Daily Score now, so a
          // partial SDNN read suppresses this capture's
          // post-capture score compute like any other partial
          // score-feeding leg (B-02 write-once protection).
          if (sdnnPartialCode != null && sdnnPartialCode.isNotEmpty) {
            captureHadPartial = true;
          }
        }
        final dailySdnn = attributeDailySdnn(sdnnOutcome.value, sdnnDates,
            sessions: sleepSessions);
        captureRowCounts['hrv'] = dailySdnn.length;
        for (final entry in dailySdnn.entries) {
          put(entry.key, sdnn: entry.value);
        }
        // Zero samples never reduce to a daily value, so their days
        // are found by attributing them on their own.
        final sdnnRejected = rejectedDates(
            'hrv',
            attributeDailySdnn(
              [
                for (final s in sdnnOutcome.value)
                  if (!(s.ms > 0)) HrvSdnnSample(t: s.t, ms: 1),
              ],
              sdnnDates,
              sessions: sleepSessions,
            ).keys);
        settleLeg('hrv',
            clean: sdnnClean,
            windowDays: sdnnWindowDays,
            rejected: sdnnRejected);
        await finishScalarLeg('hrv', sdnnWindowDays,
            clean: sdnnClean, rejected: sdnnRejected);
        // Becomes-empty clear (morning fix, Dec 10, 2026): on a
        // FULLY CLEAN SDNN leg, a window date whose samples ALL
        // MOVE to a wake date under the new attribution derives
        // no entry, and the never-shrink merge would keep its
        // stale calendar value forever — the same samples
        // double-counted in two days' values. Clear exactly
        // those fields (see
        // [HealthHistoryStore.clearHrvFieldsForDates]). A date
        // is "moved" only when THIS leg's samples under calendar
        // attribution derive a value for it but under session
        // attribution derive none: a date whose samples simply
        // were not returned (aged out of Health Connect
        // retention) derives under NEITHER rule and is never
        // cleared — its stored value is the only copy, and
        // erasing it is exactly what the never-shrink store
        // exists to prevent.
        if (sdnnClean && _store.stampIsCurrent(stamp)) {
          final calendarSdnn =
              attributeDailySdnn(sdnnOutcome.value, sdnnDates);
          final stored = await _store.readAll();
          final emptied = <String>{
            for (final d in sdnnDates)
              if (stored[d]?.hrvSdnnMs != null &&
                  calendarSdnn.containsKey(d) &&
                  !dailySdnn.containsKey(d))
                d,
          };
          if (emptied.isNotEmpty) {
            await _store.clearHrvFieldsForDates(emptied,
                sdnn: true, stamp: stamp);
          }
        }
      } else {
        // ── Android: RMSSD (unchanged) ──────────────────────────
        // ONE range read of raw samples; day attribution + the
        // daily top-tier rule run in Dart (attributeDailyHrv).
        // The window retro-fills HRV onto days already in the
        // store from other metrics: it reaches back 90 days UNTIL
        // the backfill completes and 31 days after. B-02: the
        // window is keyed off the store's persisted
        // backfill-complete flag — NOT the dayCount-derived
        // isFirst, which collapsed to "routine" the moment any
        // sibling metric merged data, so HRV in chunks that
        // failed during the first capture (days 31–90) was never
        // re-read.
        // Due-days scoping (DESIGN §3): the backfill-flag
        // window widened to the HRV due span, capped at 90.
        final hrvWindowDays = scopedWindow(
            'hrv', _store.hrvBackfillComplete ? 31 : 90);
        final today = DateTime(now.year, now.month, now.day);
        final hrvDates = <String>{
          for (var i = 0; i < hrvWindowDays; i++)
            _historyDateStr(
                DateTime(today.year, today.month, today.day - i)),
        };
        final hrvOutcome =
            await boundedRead(_hc.readHrvSamplesWithOutcome(hrvWindowDays));
        noteRead('hrv', hrvOutcome);
        // Coverage (DESIGN §1): a clean HRV read marks its
        // window; a failed/partial read marks nothing.
        final hrvClean = _outcomeClean(hrvOutcome);
        final hrvSamples = hrvOutcome.value;
        // Defect 1b — HRV outcome numbers: the partial code (the
        // read returned data with chunks missing — Defect 0's new
        // contract), the raw sample count the bridge returned, and
        // the attributed day count are recorded alongside any error
        // code, so a recurrence is diagnosable from the diagnostics
        // record alone. Counts are operational metadata, not values.
        hrvPartialCode = _capturePartialCode(hrvOutcome);
        // Snapshot the HRV leg's cleanliness NOW, from its own
        // outcome: the backfill flag below may be set only by a
        // clean read (no error, no partial — strict null checks,
        // exactly as the slot snapshot read them).
        hrvReadClean =
            hrvOutcome.errorCode == null && hrvOutcome.partialCode == null &&
            (hrvOutcome.windowsMissing ?? 0) == 0;
        hrvSampleCount = hrvSamples.length;
        final dailyHrv =
            attributeDailyHrv(hrvSamples, hrvDates, sessions: sleepSessions);
        captureRowCounts['hrv'] = dailyHrv.length;
        hrvDayCount = dailyHrv.length;
        for (final entry in dailyHrv.entries) {
          put(entry.key, hrv: entry.value);
        }
        final hrvRejected = rejectedDates(
            'hrv',
            attributeDailyHrv(
              [
                for (final s in hrvSamples)
                  if (!(s.ms > 0)) (t: s.t, ms: 1.0, tier: s.tier),
              ],
              hrvDates,
              sessions: sleepSessions,
            ).keys);
        settleLeg('hrv',
            clean: hrvClean,
            windowDays: hrvWindowDays,
            rejected: hrvRejected);
        await finishScalarLeg('hrv', hrvWindowDays,
            clean: hrvClean, rejected: hrvRejected);
        // Becomes-empty clear (morning fix, Dec 10, 2026): on a
        // FULLY CLEAN RMSSD leg (hrvReadClean — no error, no
        // partial, no missing windows), a window date whose
        // samples ALL MOVE to a wake date under the new
        // attribution derives no entry, and the never-shrink
        // merge would keep its stale calendar-attributed value
        // forever — the same samples double-counted in two days'
        // values. Clear exactly those fields (see
        // [HealthHistoryStore.clearHrvFieldsForDates]). No
        // non-clean read may clear. A date counts as "moved"
        // only when THIS leg's samples under calendar
        // attribution derive a value for it but under session
        // attribution derive none: a date whose samples simply
        // were not returned (aged out of Health Connect
        // retention) derives under NEITHER rule and is never
        // cleared — its stored value is the only copy, and
        // erasing it is exactly what the never-shrink store
        // exists to prevent.
        if (hrvReadClean && _store.stampIsCurrent(stamp)) {
          final calendarHrv = attributeDailyHrv(hrvSamples, hrvDates);
          final stored = await _store.readAll();
          final emptied = <String>{
            for (final d in hrvDates)
              if (stored[d]?.hrvRmssdMs != null &&
                  calendarHrv.containsKey(d) &&
                  !dailyHrv.containsKey(d))
                d,
          };
          if (emptied.isNotEmpty) {
            await _store.clearHrvFieldsForDates(emptied,
                sdnn: false, stamp: stamp);
          }
        }
      }

      _captureStage = 'read-calories';
      // Whole-pass deadline (Dec 26, 2026): calories is the first
      // leg past the score-critical three and feeds no score, so
      // it is the first thing the deadline drops. On the founder's
      // device this read times out in full (180/180 days failed)
      // on every pass — three minutes spent to learn nothing, in
      // front of the walk and the tail that the pass then never
      // reaches.
      final calorieStartedAt = _now();
      final calorieRequestBudget = _readTimeout < calorieRequestLimit
          ? _readTimeout
          : calorieRequestLimit;
      // Check before starting each native request, reserving time
      // for today's bounded Heart walk rather than spending the
      // entire pass on a sibling metric.
      bool canStartCalorieRequest() =>
          _now().difference(calorieStartedAt) + calorieRequestBudget <=
              calorieLegLimit &&
          passElapsed() + calorieRequestBudget + calorieHeartReserve <=
              deadline;
      if (!canStartCalorieRequest()) {
        deferLeg('calories');
      } else {
        // SKIP THE KNOWN-HOPELESS WIDE READ (Jan 1, 2027): once
        // the whole-window read has run out of its bound, paying
        // that bound again every pass buys nothing and leaves the
        // one-minute leg budget with room for a single chunk. With
        // the flag set the leg goes straight to the chunk walk and
        // spends the whole budget on reads that can land. The flag
        // is cleared below the moment a window lands cleanly, so a
        // device whose dataset shrinks returns to the single call.
        // A window no wider than one chunk is never skipped: there
        // is nothing to salvage it with — and that is also the way
        // back. As the walk marks days the gap-aware window
        // shrinks, and at one chunk wide the single call runs
        // again and clears the flag. A device whose window stays
        // full-width keeps skipping, which is right: there the
        // wide read genuinely cannot finish.
        final skipWideRead = _store.caloriesWideReadTimedOut &&
            caloriesWindowDays > caloriesChunkDays;
        var calOutcome = skipWideRead
            ? const HcReadOutcome<List<({String date, int kcal})>>(
                value: [], errorCode: calorieWideReadSkippedCode)
            : await boundedRead(
                _hc.readCaloriesHistoryWithOutcome(caloriesWindowDays),
                limit: calorieRequestBudget);
        // The WIDE read's own verdict, taken before the salvage
        // rewrites [calOutcome]. The flag describes that read
        // alone: a salvage walk that covers the whole window
        // makes the LEG clean while saying nothing about whether
        // the one wide call would have finished in time.
        final wideReadTimedOut =
            !skipWideRead && _calorieReadTimedOut(calOutcome);
        final wideReadLanded = !skipWideRead && _outcomeClean(calOutcome);
        var calClean = _outcomeClean(calOutcome);
        // CALORIE SALVAGE (Dec 28, 2026) — the whole-window read is
        // one aggregate call over up to 180 days, and on a large
        // Health Connect dataset it exceeds the read bound and
        // returns NOTHING: on the founder's device every pass
        // reported 180/180 days failed, so calories never reached
        // the store at all and his reports were short of days. When
        // that read TIMES OUT and the window is wider than
        // one chunk, walk the SAME window backwards in
        // [caloriesChunkDays]-day chunks, each under its own read
        // bound. A chunk that lands cleanly is a clean read of its
        // own days: it merges and marks exactly those days, the
        // spike walk's per-day rule applied to a scalar leg. A
        // chunk that fails costs only its own bound and leaves its
        // days due. Nothing here runs when the whole-window read
        // succeeds, so the healthy path is byte-for-byte unchanged.
        var calSalvagePartial = false;
        var calSalvagedDates = <String>{};
        // Only a timeout is salvaged: a read that came back with a
        // failure code failed for a reason chunking cannot mend (a
        // missing grant, a dead bridge), and re-reading the same
        // window five more times would only spend the pass. The
        // bound running out is the one failure that says the call
        // was too wide.
        if (_calorieReadTimedOut(calOutcome) &&
            caloriesWindowDays > caloriesChunkDays) {
          final salvaged = <({String date, int kcal})>[];
          final landedDates = <String>{};
          var attempted = 0;
          var landed = 0;
          var consecutiveTimeouts = 0;
          String? firstFailure;
          String? firstFailureDetails;
          for (var offset = 0;
              offset < caloriesWindowDays;
              offset += caloriesChunkDays) {
            final chunkDays =
                math.min(caloriesChunkDays, caloriesWindowDays - offset);
            final chunkDates =
                hcWindowDates(windowDays: offset + chunkDays, now: now).toSet();
            if (offset > 0) {
              chunkDates.removeAll(hcWindowDates(windowDays: offset, now: now));
            }
            // On routine retries, don't spend the finite chunk budget
            // revisiting final days while older due chunks starve.
            if (!force &&
                !(dueByType['calories'] ?? const []).any(chunkDates.contains)) {
              continue;
            }
            if (!canStartCalorieRequest()) break;
            attempted++;
            // A chunk read is best-effort in every sense: the
            // service fails closed, but a bridge that throws
            // outright (no channel at all) must cost this chunk
            // and nothing more — the capture past this leg still
            // has to run.
            HcReadOutcome<List<({String date, int kcal})>> chunk;
            try {
              chunk = await boundedRead(
                  _hc.readCaloriesHistoryWindowWithOutcome(chunkDays,
                      endOffsetDays: offset),
                  limit: calorieRequestBudget);
            } catch (_) {
              chunk = const HcReadOutcome(
                  value: [], errorCode: 'CALORIES_CHUNK_THREW');
            }
            if (!_outcomeClean(chunk)) {
              firstFailure ??= chunk.errorCode;
              firstFailureDetails ??= chunk.errorDetails;
              // A WEDGED BRIDGE, not a too-wide call (Jan 1,
              // 2027). Chunking mends a read that asked for too
              // many days; it cannot mend a bridge that answers
              // nothing. Once [calorieSalvageMaxConsecutiveTimeouts]
              // chunks in a row have run out of their bound, every
              // further chunk costs another full bound to learn
              // the same thing, and the narrower the chunk the
              // more of them there are. Stop and leave those days
              // due: the next pass takes them.
              if (_calorieReadTimedOut(chunk)) {
                consecutiveTimeouts++;
                if (consecutiveTimeouts >=
                    calorieSalvageMaxConsecutiveTimeouts) {
                  break;
                }
              } else {
                consecutiveTimeouts = 0;
              }
              continue;
            }
            consecutiveTimeouts = 0;
            landed++;
            salvaged.addAll(chunk.value);
            landedDates.addAll(chunkDates);
          }
          if (landed > 0) {
            final wholeWindowSalvaged =
                landed == attempted && landedDates.length == caloriesWindowDays;
            calOutcome = HcReadOutcome<List<({String date, int kcal})>>(
              value: salvaged,
              partialCode: wholeWindowSalvaged
                  ? null
                  : (firstFailure != null && firstFailure.isNotEmpty
                      ? 'CALORIES_WINDOW_PARTIAL'
                      : 'CALORIES_WINDOW_DEADLINE'),
              errorDetails: wholeWindowSalvaged ? null : firstFailureDetails,
            );
            calClean = _outcomeClean(calOutcome);
            calSalvagePartial = !calClean;
            calSalvagedDates = landedDates;
          }
        }
        // Record the WIDE read's verdict for the next pass. Only
        // that read's own outcome may move the flag: a read that
        // landed clears it (the dataset or the window shrank, so
        // the single call is worth making again), a read that ran
        // out of its bound sets it. A skipped read says nothing
        // and leaves it alone, and so does any other failure — a
        // missing grant or a dead bridge is not about width.
        if (wideReadLanded) {
          await _store.setCaloriesWideReadTimedOut(false, stamp: stamp);
        } else if (wideReadTimedOut) {
          await _store.setCaloriesWideReadTimedOut(true, stamp: stamp);
        }
        noteRead('calories', calOutcome);
        captureRowCounts['calories'] = calOutcome.value.length;
        // Coverage (DESIGN §1): clean calories read marks its window.
        for (final r in calOutcome.value) {
          put(r.date, kcal: r.kcal);
        }
        final calRejected = rejectedDates('calories');
        settleLeg('calories',
            clean: calClean,
            windowDays: caloriesWindowDays,
            rejected: calRejected);
        if (calSalvagePartial) {
          // The salvage's clean chunks are clean reads of their own
          // days: persist them and mark exactly those days, instead
          // of throwing the landed history away because a sibling
          // chunk failed.
          final rows = byDate.values.toList();
          scalarRows.addAll(rows);
          if (await _store.mergeCaptureLeg(rows,
              stamp: stamp, obtainedAtMs: nowMs)) {
            await markCoverage(
                'calories', calSalvagedDates.difference(calRejected),
                receivedData: rows.any((r) => r.sanitized().caloriesKcal != null));
          }
          byDate.clear();
        } else {
          await finishScalarLeg('calories', caloriesWindowDays,
              clean: calClean, rejected: calRejected);
        }
      }
      if (!_store.stampIsCurrent(stamp)) return false;
      onScalarLegsComplete?.call();

      // HEART RIDER 3 (Dec 5, 2026, F1) — the monolithic counts
      // read is RETIRED from the capture. The convicted shape
      // (STAGE-LOG Q1): one window call for the whole due span
      // (up to 180 days, ~1M+ samples per native 30-day chunk)
      // under one 30 s Dart bound — structurally incapable of
      // succeeding on the founder's dataset, it timed out on
      // EVERY pass, counted all due days failed, and its
      // abandoned native pagination kept running underneath the
      // summary walk and foreground reads (zombie contention).
      // The chunked summary walk below is now the SOLE
      // spike-count writer: its day set is the union of the
      // spikeSummary and spikeCounts due sets, and a fully clean
      // day settles BOTH coverage types and stores its computed
      // count (the F6 write). The native `readSpikeCounts`
      // bridge method and the Dart service wrapper stay in the
      // tree as a dormant probe surface (ACCEPTANCE A7) — the
      // capture never calls them on any path.
      //
      // Window scoping is unchanged (VC 100132 + DESIGN §3):
      // the backfill-flag window widened to each spike type's
      // own due span, capped at 180; the walk reaches as far as
      // the wider of the two, since it now serves both. The
      // Nov 24 timeout backoff that used to shrink this window
      // is retired with the walk that fed it (F2) — the flag
      // alone keys the window now.
      final spikeWindowDays = scopedWindow(
          'spikeCounts', _store.spikeBackfillComplete ? 31 : 180);
      _captureStage = 'spike-walk';
      final spikeSummaryWindowDays = scopedWindow(
          'spikeSummary', _store.spikeBackfillComplete ? 31 : 180);
      final spikeWalkWindowDays = spikeWindowDays > spikeSummaryWindowDays
          ? spikeWindowDays
          : spikeSummaryWindowDays;

      // MCP spike-data package (Nov 23, 2026) — the spike SUMMARY
      // leg, inside the same pass and over the same window as the
      // counts above: range reads of the raw HR samples, then one
      // Dart walk per day (computeDailyHrSpikeSummary) that
      // produces max + when, minutes over 100/120, and the top-5
      // events from the count's own segmentation.
      //
      // Heart fix F6 (Dec 2, 2026) — DUAL-WRITER contract for the
      // stored spikeCount: this leg now also writes the count its
      // walk computes (summary.spikeCount, the uncapped event
      // count), alongside the bridge counts leg above. Both walks
      // run the identical segmentation over the identical
      // (nonMock, zero-filtered) sample set and agree by
      // construction (health_data.dart; the bridge plugin asserts
      // the same agreement), and the store merge is merge-only, so
      // the redundant writes are safe. Before F6 the bridge count
      // was the ONLY writer — a single monolithic window read
      // under one 30 s bound — and under the background-sync
      // capture regime (PR #215) that read yields nothing while
      // this leg's chunked reads land, which left Nov 30 – Dec 2
      // rows with summary fields present and spikeCount null.
      // This leg's per-day clean gate applies to the count
      // exactly as to the other fields: a count is written only
      // for days whose read landed fully clean, never an
      // understatement from a partial day.
      //
      // HEART RIDER 3 (Dec 5, 2026, F1) — the dual-writer
      // contract is over: the bridge counts leg is retired from
      // the capture (see the window-scoping comment above), so
      // this walk is the SOLE spike-count writer, and it now
      // also owns the `spikes` diagnostics/coverage contract the
      // counts leg used to own — fed from the walk's aggregate
      // outcome below, so every existing consumer of the
      // `spikes` evidence / row counts / diagnostics entry (the
      // post-grant end states, DailyScoreRefresher's new-failure
      // scan, the Daily Score screen's failure labels, the
      // Phase-2 identity derivation) reads the same-named data,
      // now sourced from the only read that can succeed.
      //
      // MCP HR-spike FIX (Nov 23, 2026): the shipped leg made ONE
      // readHrSamples call over the WHOLE window (up to 180 days
      // of raw samples as a single MethodChannel list) under the
      // shared 30 s bound and applied summaries only when that
      // single read was fully clean — one bad/slow stretch meant
      // partial → nothing filled, on every capture, forever (the
      // founder's VC 100167 store: summary fields NULL on every
      // row). The Nov 23 fix walked the window in 7-day chunks
      // with a per-chunk clean gate.
      //
      // Intraday heart-read fix (Dec 4, 2026): the 7-day chunk
      // shape failed wholesale on the founder's dense dataset
      // (Dec 4 probe: due=180, read=0, failed=180 — every chunk
      // a single paginated read over 7 dense days under one 25 s
      // native deadline, 13 of them flooding the bridge at
      // once). The leg now walks DUE DAYS day-granularly through
      // the chunked day-reader — see the walk below. The clean
      // gate survives at day granularity: a day's summary is
      // written only when every window of that day landed, never
      // an understatement from a partial day (a partial day's
      // surviving samples would UNDERSTATE its max/minutes, and
      // mergeRefresh would overwrite the stored summary with
      // that understatement — the shipped rationale, now per
      // day).
      //
      // The leg's OWN `spikeSummary` diagnostics entry is
      // recorded from its aggregate outcome below — success, the
      // first failing day's code when no day was clean,
      // SPIKE_SUMMARY_PARTIAL when some days failed, plus how
      // many samples were applied and how many days were filled
      // this capture — so the Developer Terminal evidence can say
      // WHY summaries did not fill on a given capture.
      //
      // HEART RIDER 3 (F1): the walk ALSO feeds noteRead for the
      // `spikes` metric, from the same aggregate (all attempted
      // days failed → the first failure code; some attempted days
      // failed → SPIKE_SUMMARY_PARTIAL; none failed → clean).
      // Historically the counts read owned that evidence and the
      // summary leg deliberately stayed out of noteRead so its
      // failures could not disturb the counts leg's contract;
      // with the counts read retired there is one leg and one
      // contract, and the `spikes` evidence keeps the counts
      // leg's exact semantics (a partial walk sets
      // captureHadPartial exactly as SPIKE_COUNTS_PARTIAL did).
      // The leg is additive, so it is wrapped to be incapable of
      // failing the capture: the outcome cores convert channel
      // failures to outcomes, but a read that still throws (a
      // channel that cannot be reached at all, e.g. no platform
      // binding) degrades here to a failed day — never a
      // capture failure, never a counts disturbance.
      var spikeSummarySamplesApplied = 0;
      var spikeSummaryDaysFilled = 0;
      var spikeSummaryDaysClean = 0;
      var spikeSummaryDaysFailed = 0;
      // TODAY SALVAGE (Dec 23, 2026): days whose read was partial
      // but whose samples were published anyway (today only, see
      // the clean gate below). Counted separately from clean days
      // so the diagnostics never claim a partial day as clean.
      var spikeSummaryDaysSalvaged = 0;
      String? spikeSummaryFirstFailureCode;
      // HEART RIDER 3: the first failing day's outcome DETAILS
      // ride along too — the `spikes` evidence's
      // SecurityException signature (the stale-wedge marker)
      // derives from them, exactly as it did from the counts
      // outcome's details.
      String? spikeSummaryFirstFailureDetails;
      // Coverage (DESIGN §1): the dates that read fully clean —
      // the summary leg marks per DAY now, so one failed day
      // leaves only itself due.
      final spikeSummaryCleanDates = <String>{};
      final spikeSummaryDurableDates = <String>{};
      // Days whose clean read held samples but not one valid reading:
      // never marked, so they stay due.
      final spikeZeroOnlyDates = <String>{};
      // HEART RIDER 3 (F3): the dates the walk actually STARTED,
      // split by outcome — the pass accounting's attempted set.
      // Due days outside this set were deferred (budget), never
      // failed.
      final spikeWalkAttemptedDates = <String>{};
      final spikeWalkFailedDates = <String>{};
      // Crash fix (Dec 26, 2026): the staged days carry their
      // DATE, never their samples. This list used to hold every
      // clean day's full raw sample list for the whole pass — up
      // to 180 days on a backfill — alongside the series store's
      // own copy, so one pass over a dataset with tens of
      // thousands of samples a day marched hundreds of megabytes
      // of live objects into RAM and Android killed the process.
      // Each day's series is written to the series store as it
      // lands (just above), so the battery phase reads the one
      // day it is working on back and holds nothing else.
      final batteryWalkDays = <({String dateStr, int? spikeCount})>[];
      {
        // Intraday heart-read fix (Dec 4, 2026) — the leg is
        // DAY-GRANULAR: each due day is read with the chunked
        // day-reader (2-hour windows, per-window retry as 1-hour
        // halves), ONE day at a time, under a per-day budget.
        // The 7-day chunk and its all-or-nothing clean gate are
        // retired for this leg: the clean gate is preserved at
        // DAY granularity (anti-understatement doctrine
        // unchanged — a day's summary is written ONLY when every
        // window of that day landed; a day with any missing
        // window contributes nothing and stays due, but it now
        // holds back only itself, never six neighbouring days).
        // The 13-way concurrent range reads are gone, so this
        // leg no longer floods the shared bridge (the contention
        // accelerant behind the Heart screen's own failures).
        //
        // Walk set: the leg's due days inside its read window
        // (the window still scopes how far back a pass may
        // reach; forced runs make every window day due). Walk
        // order: today first (always due, founder-visible),
        // then the remaining due days oldest → newest, so the
        // backlog drains chronologically across passes. Each
        // clean day's summary is written and its coverage
        // recorded AS IT LANDS, so a pass that is interrupted,
        // killed, or hits the pass budget keeps every day it
        // completed. A day that exhausts its per-day budget
        // defers — stays due, pass moves on; one slow day can
        // no longer fail, stall, or poison the pass. The leg
        // stops starting new days after the pass budget;
        // unstarted days stay due for the next pass.
        //
        // HEART RIDER 3 (F1, A2/A4): the walk set is the UNION
        // of the spikeSummary and spikeCounts due sets inside
        // the walk window — a day due only for its count
        // (summary already read) is walked and counted exactly
        // like a summary-due day, and a clean day settles both
        // coverage types (below).
        final todayStr = _historyDateStr(now);
        final windowStart = DateTime(now.year, now.month,
            now.day - (spikeWalkWindowDays - 1));
        final windowStartStr = _historyDateStr(windowStart);
        final dueInWindow = <String>{
          ...(dueByType['spikeSummary'] ?? const []),
          ...(dueByType['spikeCounts'] ?? const []),
        }
            .where((d) =>
                d.compareTo(windowStartStr) >= 0 &&
                d.compareTo(todayStr) <= 0)
            .toSet();
        final freshFloor = batteryFreshWindowStart(todayStr);
        final prioritizeBattery = _batteryStore != null &&
            historyOwner != null &&
            _batteryStore.recentHistoryCompleteFor(todayStr) != true;
        final remaining = dueInWindow.where((d) => d != todayStr &&
            (!batteryRetryDoor || d.compareTo(freshFloor) >= 0)).toList()
          ..sort((a, b) {
            if (prioritizeBattery) {
              final aRecent = a.compareTo(freshFloor) >= 0;
              final bRecent = b.compareTo(freshFloor) >= 0;
              if (aRecent != bRecent) return aRecent ? -1 : 1;
            }
            return a.compareTo(b);
          });
        final walkDates = <String>[
          if (dueInWindow.contains(todayStr)) todayStr,
          ...remaining,
        ];
        final passStartedAt = _now();
        // Whole-pass deadline (Dec 26, 2026): the walk keeps its
        // own budget, bounded by whatever is left of the pass's.
        // The walk is the longest best-effort leg, so letting it
        // start its full four minutes at minute five is what used
        // to push the pass past the point where Android stops it.
        // A walk with no time left starts no day: every due day
        // defers, exactly as the walk's own budget defers them.
        final legBudget = batteryRetryDoor
            ? const Duration(minutes: 1)
            : spikeSummaryPassBudget;
        final passLeft = deadline - passElapsed();
        final passBudget = passLeft < legBudget
            ? (passLeft.isNegative ? Duration.zero : passLeft)
            : legBudget;
        for (final dateStr in walkDates) {
          if (_now().difference(passStartedAt) >= passBudget) {
            break; // unstarted days stay due for the next pass
          }
          spikeWalkAttemptedDates.add(dateStr);
          final parts = dateStr.split('-');
          final day = DateTime(int.parse(parts[0]),
              int.parse(parts[1]), int.parse(parts[2]));
          HcReadOutcome<List<HrSample>> dayOutcome;
          final isToday = dateStr == todayStr;
          final durable = _durableSeriesCapture && historyOwner != null;
          final startMs = day.millisecondsSinceEpoch;
          final endMs = DateTime(day.year, day.month, day.day + 1)
              .millisecondsSinceEpoch;
          final targetMs = isToday ? math.min(endMs, _now().millisecondsSinceEpoch) : endMs;
          int? resumeFrom;
          var checkpointed = false;
          var checkpointFailed = false;
          Future<void> checkpoint(List<HrSample> samples, int windowStart,
              int coveredThrough) async {
            if (!_store.stampIsCurrent(stamp)) {
              throw StateError('Capture owner changed');
            }
            final through = math.min(coveredThrough, targetMs);
            final readFrom = through > windowStart ? windowStart : null;
            if (samples.isEmpty && readFrom == null) return;
            try {
              // Direct atomic checkpoint is the merge path; no journal
              // dependency or fallback that can silently discard samples.
              await _seriesStore.mergeDay(
                dateStr: dateStr, samples: samples,
                coveredThroughMs: readFrom == null ? null : through,
                verifiedReadFromMs: readFrom, ownerEmail: historyOwner,
                durable: true,
              ).timeout(const Duration(seconds: 12));
              checkpointed = true;
            } catch (_) {
              checkpointFailed = true;
              rethrow;
            }
          }
          try {
            if (durable && isToday && !force && _seriesStore.captureStorageReady) {
              // Only a persisted, owner-stamped prefix can skip old reads.
              // Re-examine the last 15 minutes for late-arriving samples.
              final saved = await _seriesStore.readSavedDayForSync(dateStr, historyOwner)
                  .timeout(const Duration(seconds: 5), onTimeout: () => null);
              final savedThrough = saved?.verifiedThroughMs;
              if (saved?.hasVerifiedPrefix == true &&
                  savedThrough != null && savedThrough <= targetMs) {
                resumeFrom = math.max(startMs, savedThrough -
                    const Duration(minutes: 15).inMilliseconds);
              }
            }
            dayOutcome = await _hc.readHrDayChunked(
              day: day,
              fromMs: resumeFrom,
              untilMs: durable && isToday ? targetMs : null,
              onCaptureWindow: durable && isToday && _seriesStore.captureStorageReady
                  ? checkpoint : null,
              budget: spikeSummaryDayBudget,
              clock: _now,
              // The per-window bound is the reader's 30 s in
              // production (aligned past the native deadline,
              // Dec 8, 2026); a test's injected shorter read
              // bound wins so a wedged-window test does not
              // wait the production 30 s per window (the old
              // leg's boundedRead contract, carried over).
              windowTimeout: _readTimeout <
                      HealthConnectService.chunkedWindowTimeout
                  ? _readTimeout
                  : HealthConnectService.chunkedWindowTimeout,
            );
          } catch (error) {
            dayOutcome = HcReadOutcome<List<HrSample>>(
                value: const [],
                errorCode: checkpointFailed ? 'HR_SERIES_PERSIST_FAILED' :
                    'HR_SAMPLES_READ_FAILED',
                errorDetails: error.runtimeType.toString());
          }
          if (resumeFrom != null && !checkpointed &&
              dayOutcome.errorCode == null) {
            // Fallback for a provider that returned the terminal result
            // without window callbacks.
            try {
              await checkpoint(dayOutcome.value, resumeFrom,
                  dayOutcome.coveredThroughMs ?? resumeFrom);
            } catch (_) {
              checkpointFailed = true;
            }
          }
          if (checkpointFailed) {
            // A timed-out writer may still settle. Stop this walk instead
            // of stacking further full-day allocations behind it. No
            // coverage or summary for this uncommitted attempt advances.
            spikeSummaryDaysFailed++;
            spikeWalkFailedDates.add(dateStr);
            spikeSummaryFirstFailureCode ??= 'HR_SERIES_PERSIST_FAILED';
            spikeSummaryFirstFailureDetails ??= dayOutcome.errorDetails;
            break;
          }
          if (resumeFrom != null && resumeFrom > startMs &&
              checkpointed && dayOutcome.errorCode == null) {
            // A delta is not a day's count. Recompute from the merged
            // exact checkpoint, never from only the newly read interval.
            final merged = await _seriesStore.readDay(dateStr);
            if (!_store.stampIsCurrent(stamp)) return false;
            final full = merged?.hasVerifiedPrefix == true &&
                merged!.verifiedThroughMs! >= targetMs;
            // Peak-memory note (Jan 1, 2027): on the founder's
            // device a day holds 27k-51k samples, and Android
            // killed the app for low memory five times in one
            // morning. `where().toList()` builds a SECOND full-day
            // list that lives alongside the merged one, so it is
            // built only when it would actually drop a sample —
            // which, for a past day and for the ordinary today,
            // it never does, because the store holds nothing read
            // beyond the target.
            final mergedSamples = merged?.samples;
            final needsTrim = mergedSamples != null &&
                mergedSamples.isNotEmpty &&
                mergedSamples.last.timeMs >= targetMs;
            dayOutcome = HcReadOutcome<List<HrSample>>(
              value: mergedSamples == null
                  ? const []
                  : needsTrim
                      ? mergedSamples
                          .where((sample) => sample.timeMs < targetMs)
                          .toList()
                      : mergedSamples,
              partialCode: full ? dayOutcome.partialCode : 'HR_SAMPLES_PARTIAL',
              errorDetails: dayOutcome.errorDetails,
              windowsTotal: dayOutcome.windowsTotal,
              windowsLanded: dayOutcome.windowsLanded,
              windowsMissing: dayOutcome.windowsMissing,
              coveredThroughMs: merged?.verifiedThroughMs,
              elapsedMs: dayOutcome.elapsedMs,
              budgetExhausted: dayOutcome.budgetExhausted,
              windowUnanswered: dayOutcome.windowUnanswered,
            );
          }
          // Clean gate, per day: every window landed (no error,
          // no partial, ledger shows zero missing).
          if (!_store.stampIsCurrent(stamp)) return false;
          // A provider override without a checkpoint/explicit examined
          // bound cannot turn a resumed delta into a complete day.
          if (resumeFrom != null && resumeFrom > startMs &&
              !checkpointed && dayOutcome.errorCode == null) {
            dayOutcome = HcReadOutcome<List<HrSample>>(
                value: dayOutcome.value, partialCode: 'HR_SAMPLES_PARTIAL');
          }
          final dayClean = hrDayReadClean(dayOutcome);
          // An unavailable raw directory is not a usable checkpoint.
          // A true empty provider response may still settle coverage, but
          // real samples must not be silently discarded or certified.
          final storageUnavailable = durable && !_seriesStore.captureStorageReady;
          if (storageUnavailable && dayOutcome.value.isNotEmpty) {
            spikeSummaryDaysFailed++;
            spikeWalkFailedDates.add(dateStr);
            spikeSummaryFirstFailureCode ??= 'HR_SERIES_STORAGE_UNAVAILABLE';
            break;
          }
          // Backpressure on raw storage comes before publishing the
          // aggregate or marking coverage. No unbounded queue of dense
          // day lists, and a failed checkpoint leaves the day due.
          if (!storageUnavailable && (!checkpointed || (force && dayClean)) &&
              (dayClean || (isToday && dayOutcome.value.isNotEmpty))) {
            try {
              final reported = dayOutcome.coveredThroughMs;
              final through = reported == null
                  ? (dayClean ? targetMs : null)
                  : math.min(reported, targetMs);
              final verifiedFrom = reported != null && through != null &&
                  through > startMs && reported <= endMs &&
                  (isToday || reported == endMs) &&
                  dayOutcome.errorCode == null ? startMs : null;
              if (dayClean) {
                final write = _seriesStore.writeDay(
                  dateStr: dateStr, samples: dayOutcome.value,
                  coveredThroughMs: through ?? targetMs, complete: !isToday,
                  ownerEmail: historyOwner, verifiedFromMs: verifiedFrom,
                  durable: durable,
                );
                if (durable) {
                  await write.timeout(const Duration(seconds: 12));
                } else {
                  await write;
                }
              } else {
                final write = _seriesStore.mergeDay(
                  dateStr: dateStr, samples: dayOutcome.value,
                  coveredThroughMs: through, complete: false,
                  ownerEmail: historyOwner, verifiedReadFromMs: verifiedFrom,
                  durable: durable,
                );
                if (durable) {
                  await write.timeout(const Duration(seconds: 12));
                } else {
                  await write;
                }
              }
            } catch (error) {
              if (durable) {
                spikeSummaryDaysFailed++;
                spikeWalkFailedDates.add(dateStr);
                spikeSummaryFirstFailureCode ??= 'HR_SERIES_PERSIST_FAILED';
                spikeSummaryFirstFailureDetails ??= error.runtimeType.toString();
                break;
              }
            }
          }
          if (!dayClean) {
            spikeSummaryDaysFailed++;
            spikeWalkFailedDates.add(dateStr);
            spikeSummaryFirstFailureCode ??=
                dayOutcome.errorCode ??
                    dayOutcome.partialCode ??
                    'HR_SAMPLES_READ_FAILED';
            spikeSummaryFirstFailureDetails ??= dayOutcome.errorDetails;
            // TODAY SALVAGE (Dec 23, 2026): a partial read of
            // TODAY still publishes what it read. Before this,
            // the clean gate discarded every sample a partial
            // day returned, so on a device whose day holds tens
            // of thousands of readings — where today's read is
            // partial on EVERY pass — the walk never once wrote
            // today's spike count. The watch tile then read
            // "Spikes ––" while the phone's own screens, which
            // compute from samples in hand, showed the day's
            // count, and the server's freshness stamp froze at
            // the last pass that happened to read clean
            // (founder report, Dec 23: tile "--", phone 40,
            // "Data as of 1:26 PM" six hours stale).
            //
            // A partial read can only UNDERCOUNT — it is a
            // subset of the day's samples, never a superset —
            // so publishing it is strictly better than
            // publishing nothing, and the watch's own
            // no-regression floor keeps a smaller count from
            // erasing a larger one already sent. The day is
            // NOT marked covered and still counts as failed
            // above: it stays due, and the next pass replaces
            // this provisional count with a cleaner one.
            //
            // Past days are not salvaged: their count is
            // durable evidence that later legs and the score
            // read back, and a partial past day would freeze an
            // undercount that nothing re-reads once coverage
            // settles. Today is re-read every pass by design.
            if (dateStr == todayStr && dayOutcome.value.isNotEmpty) {
              final salvaged =
                  computeDailyHrSpikeSummary(dayOutcome.value);
              if (salvaged != null) {
                spikeSummaryDaysSalvaged++;
                // The salvaged day IS a filled summary and IS
                // applied samples: both tallies count it, so the
                // pass earns the Heart stamp (see earnedStamp
                // below) instead of leaving "Synced N hr ago"
                // frozen while real data landed.
                spikeSummaryDaysFilled++;
                spikeSummarySamplesApplied += dayOutcome.value.length;
                put(
                  dateStr,
                  maxHr: salvaged.maxBpm,
                  maxHrAt: salvaged.maxAtMs,
                  over100: salvaged.minutesOver100,
                  over120: salvaged.minutesOver120,
                  spikeEvents: salvaged.spikeEvents,
                  spikes: salvaged.spikeCount,
                );
                final salvagedRow = byDate[dateStr];
                await _store.mergeCaptureLeg(
                  salvagedRow == null ? const [] : [salvagedRow],
                  stamp: stamp,
                  obtainedAtMs: nowMs,
                );
                if (!_store.stampIsCurrent(stamp)) return false;
                // The raw checkpoint has already landed above.
                final salvagedHighMs = extractSpikeHighMs(dayOutcome.value);
                final salvagedReadAtMs = _now().millisecondsSinceEpoch;
                _biometricsSync?.spikeInputs.record(
                  dateStr, salvagedHighMs, atMs: salvagedReadAtMs,
                  count: salvaged.spikeCount, owner: stamp,
                );
                final salvageSync = _biometricsSync;
                if (salvageSync?.supportsLiveWatchDelivery == true) {
                  unawaited(salvageSync!.sendFreshTodaySpikes(
                    dateStr, spikeCount: salvaged.spikeCount,
                    highMs: salvagedHighMs,
                    stamp: stamp, readAtMs: salvagedReadAtMs,
                  ));
                }
              }
            }
            continue; // the day stays due; the pass moves on
          }
          spikeSummaryDaysClean++;
          spikeSummaryCleanDates.add(dateStr);
          spikeSummarySamplesApplied += dayOutcome.value.length;
          // S2 (Spikes input send, DESIGN §4.1): the day's
          // `spikeHighMs` — a FILTER over the samples already in
          // hand (no new read), behind the clean gate above, keyed
          // by the walked date. It rides this day's row on the
          // post-capture biometrics POST; a day with no valid ≥100
          // reading records absence. The count and summary below
          // are computed exactly as before.
          final summary =
              computeDailyHrSpikeSummary(dayOutcome.value);
          if (summary != null) {
            spikeSummaryDaysFilled++;
            put(
              dateStr,
              maxHr: summary.maxBpm,
              maxHrAt: summary.maxAtMs,
              over100: summary.minutesOver100,
              over120: summary.minutesOver120,
              spikeEvents: summary.spikeEvents,
              // Heart fix F6: the summary leg also writes the
              // count it already computes (dual-writer contract
              // at the leg's design comment above).
              spikes: summary.spikeCount,
            );
          }
          final row = byDate[dateStr];
          if (await _store.mergeCaptureLeg(
            row == null ? const [] : [row],
            stamp: stamp,
            obtainedAtMs: nowMs,
          )) {
            // An empty day is explicitly empty; samples with no
            // summary mean every reading was a failed (zero) one.
            if (summary == null && dayOutcome.value.isNotEmpty) {
              spikeZeroOnlyDates.add(dateStr);
            } else {
              spikeSummaryDurableDates.add(dateStr);
              await markSpikeCoverage({dateStr},
                  receivedData: summary != null);
            }
            // No extra Health Connect call: the same clean detection already
            // segmented every event before ranking its top five. Only recent
            // aggregate hour counts, not raw readings or starts, are retained
            // in a separate owner-fenced local cache.
            if (timingEpoch != null && summary != null &&
                dateStr.compareTo(timingFloor) >= 0) {
              final capturedAt = _now().millisecondsSinceEpoch;
              final end = DateTime(day.year, day.month, day.day + 1)
                  .millisecondsSinceEpoch;
              final reported = dayOutcome.coveredThroughMs ?? end;
              final through = [reported, end, capturedAt]
                  .reduce((a, b) => a < b ? a : b);
              final timing = SpikeCaptureTimingDay.fromStarts(
                day: day, throughMs: through, capturedAtMs: capturedAt,
                starts: summary.allEventStarts,
              );
              if (timing != null) timingRows.add(timing);
            }
          }
          if (!_store.stampIsCurrent(stamp)) return false;
          final spikeHighMs = extractSpikeHighMs(dayOutcome.value);
          final spikeReadAtMs = _now().millisecondsSinceEpoch;
          _biometricsSync?.spikeInputs.record(
            dateStr, spikeHighMs, atMs: spikeReadAtMs,
            count: summary?.spikeCount, owner: stamp,
          );
          // Today's clean count is ready now; don't wait for the remaining
          // historical-day walk before the signed-in watch can fetch it.
          final todaySync = _biometricsSync;
          if (dateStr == todayStr && summary != null &&
              todaySync?.supportsLiveWatchDelivery == true) {
            unawaited(todaySync!.sendFreshTodaySpikes(
              dateStr, spikeCount: summary.spikeCount, highMs: spikeHighMs,
              stamp: stamp, readAtMs: spikeReadAtMs,
            ));
          }
          // Energy Battery v1 capture seam: stage each clean heart day's
          // samples here so battery start evaluation runs after the
          // score-write phase of this same pass.
          batteryWalkDays.add((
            dateStr: dateStr,
            spikeCount: summary?.spikeCount,
          ));
        }
      }
      if (timingEpoch != null && timingRows.isNotEmpty) {
        // Optional derived data never holds the capture, score, or UI path.
        final write = () async {
          final session = await timingEpoch;
          if (session == null || !_store.stampIsCurrent(stamp)) return;
          await _timingStore!.recordBatch(session, timingRows, now: now);
        }();
        debugPendingSpikeTimingWrite = write;
        unawaited(write);
      }
      // A salvaged today (see the clean gate above) counts as
      // data landed for this verdict: a pass that published
      // today's partial count reports PARTIAL, not a hard
      // failure, so the diagnostics distinguish "read nothing"
      // from "read today only, partially".
      final bool spikeSummaryAnyData =
          spikeSummaryDaysClean > 0 || spikeSummaryDaysSalvaged > 0;
      final String? spikeSummaryErrorCode =
          spikeSummaryDaysFailed > 0 && !spikeSummaryAnyData
              ? (spikeSummaryFirstFailureCode ?? 'HR_SAMPLES_READ_FAILED')
              : null;
      final String? spikeSummaryPartialCode =
          spikeSummaryDaysFailed > 0 && spikeSummaryAnyData
              ? 'SPIKE_SUMMARY_PARTIAL'
              : null;
      // Coverage (DESIGN §1): the summary leg settles per
      // chunk — due days inside clean chunks are read, due
      // days inside failed/partial chunks stay due.
      //
      // HEART RIDER 3 (F1 + F3): the walk settles BOTH spike
      // types from the same per-day outcomes, and the pass
      // accounting splits three ways per type — read (due ∩
      // clean), failed (due ∩ attempted-and-unclean), deferred
      // (due but never started: the pass budget stopped the
      // walk first). Before F3, failed was due − clean, which
      // counted every budget deferral as a failure.
      {
        for (final type in const ['spikeSummary', 'spikeCounts']) {
          final due = (dueByType[type] ?? const []).toSet();
          passReadDue[type] = due
              .intersection(spikeSummaryCleanDates)
              .difference(spikeZeroOnlyDates)
              .length;
          passFailedDue[type] = due
              .intersection({...spikeWalkFailedDates, ...spikeZeroOnlyDates})
              .length;
          passDeferredDue[type] =
              due.difference(spikeWalkAttemptedDates).length;
        }
        if (spikeSummaryDurableDates.isNotEmpty) {
          await markSpikeCoverage(spikeSummaryDurableDates);
        }
      }
      // HEART RIDER 3 (F1): the `spikes` metric's evidence, row
      // counts and diagnostics entry — formerly the counts
      // read's — are fed from the walk's aggregate (see the
      // leg's design comment): every attempted day failed → the
      // first failure code; some attempted days failed →
      // SPIKE_SUMMARY_PARTIAL (the walk's own partial code);
      // none failed → clean. The row count is the days the walk
      // filled this pass (the post-grant "data came through"
      // evidence for the metric).
      noteRead(
        'spikes',
        HcReadOutcome<dynamic>(
          value: null,
          errorCode: spikeWalkFailedDates.isNotEmpty &&
                  spikeSummaryCleanDates.isEmpty
              ? (spikeSummaryFirstFailureCode ?? 'HR_SAMPLES_READ_FAILED')
              : null,
          partialCode: spikeWalkFailedDates.isNotEmpty &&
                  spikeSummaryCleanDates.isNotEmpty
              ? 'SPIKE_SUMMARY_PARTIAL'
              : null,
          errorDetails: spikeSummaryFirstFailureDetails,
        ),
      );
      captureRowCounts['spikes'] = spikeSummaryDaysFilled;

      // A failed read leaves a visible trace even though the
      // capture itself still completes: the diagnostics record is on the store.
      _captureStage = 'record-diagnostics';
      await _store.recordCaptureDiagnostics(
        captureRows: [...scalarRows, ...byDate.values],
        stamp: stamp,
        failures: captureFailures,
        succeeded: captureSucceeded,
        atMs: now.millisecondsSinceEpoch,
        hrvPartialCode: hrvPartialCode,
        hrvSampleCount: hrvSampleCount,
        hrvDayCount: hrvDayCount,
        spikeSummaryErrorCode: spikeSummaryErrorCode,
        spikeSummaryPartialCode: spikeSummaryPartialCode,
        spikeSummarySampleCount: spikeSummarySamplesApplied,
        spikeSummaryDayCount: spikeSummaryDaysFilled,
      );
      if (!_store.stampIsCurrent(stamp)) return false;
      // Sleep-totals upgrade: stamp the current rule version
      // only when the pending full-window sleep re-read above
      // completed cleanly. A failed or partial sleep read does
      // NOT stamp — the version stays stale and the next
      // capture retries the full 90-day window.
      if (sleepRuleUpgradePending && sleepReadClean) {
        await _store.markSleepTotalsRuleVersion(
            HealthHistoryStore.currentSleepTotalsRuleVersion, stamp: stamp);
      }
      // HRV backfill (B-02): the persisted flag is set ONLY by a
      // clean HRV read — a partial or failed read leaves it
      // unset, so the next capture still spans the full 90 days
      // and the chunks that failed get re-read.
      if (hrvReadClean) {
        await _store.markHrvBackfillComplete(stamp: stamp);
      }
      // Spike backfill (HEART RIDER 3, Dec 5, 2026, F2 —
      // supersedes the VC 100132 / Nov 23 rule): the persisted
      // flag is set when a pass finds NO spike days due inside
      // the full 180-day sweep, and by nothing else (ACCEPTANCE
      // A6). The due computation is re-run here, after this
      // pass's marks have landed, over the coverage store's
      // current marks. One scoping note, forced by the coverage
      // rule itself: today is ALWAYS due and yesterday always
      // owes its PAST_DAY_FINAL re-read (its final threshold is
      // tomorrow), so a literal zero-due sweep can never occur
      // — the flag's operative meaning is the one it has always
      // carried (the window may shrink 180 → 31): no due days
      // DEEPER than the routine 31-day window, for either spike
      // type. An unwarmed coverage store reads as all-due, so
      // the flag can never be set from an empty snapshot. The
      // retired rule (a full-window counts read with no error)
      // and the Nov 24 counts-walk timeout backoff
      // (recordSpikeWalkTimeout / clearSpikeWalkTimeout /
      // isSpikeBackfillDeferred) are no longer consulted
      // anywhere in the capture — the mechanism retired with
      // the monolithic walk, Dec 5, 2026; the store fields and
      // their persistence stay intact for old blobs.
      if (canMarkCoverage() && !_store.spikeBackfillComplete) {
        final marksNow = _coverage.marks;
        final routineFloor = _historyDateStr(
            DateTime(now.year, now.month, now.day - 30));
        bool noDeepSpikeDaysDue(String type) => hcDueDays(
              marks: marksNow,
              type: type,
              now: now,
              sweepDays: 180,
            ).every((d) => d.compareTo(routineFloor) >= 0);
        if (noDeepSpikeDaysDue('spikeSummary') &&
            noDeepSpikeDaysDue('spikeCounts')) {
          await _store.markSpikeBackfillComplete(stamp: stamp);
        }
      }
      _lastCaptureRowCounts = captureRowCounts;
      // Throttle-poison hardening (sync-settings package,
      // Nov 23, 2026): the stamp this writes is read by BOTH
      // the 6h throttle and #161's 30-min app-open floor as
      // "the last SUCCESSFUL capture". A run whose core reads
      // ALL failed — or which ran with an empty grant (every
      // leg permission-blocked) — is not a successful capture
      // and must not stamp: before this, a pre-grant app-open
      // run stamped unconditionally and poisoned the follow-on
      // post-grant capture for up to 6h. The stamp is earned
      // by at least one core metric reading successfully —
      // cleanly (in [captureSucceeded]) or partially (a partial
      // leg returned real data; [captureHadPartial] — #161's
      // SPIKE_COUNTS_PARTIAL included: a partial spike
      // envelope is NOT a core-read failure). A clean-but-empty
      // run stamps exactly as before.
      // HEART RIDER 3 (F4, C1): a pass whose summary walk
      // filled ≥1 day ALSO earns the stamp, on the same terms —
      // the summary leg is additive and used to feed NEITHER
      // set, so a pass that demonstrably landed data (the
      // founder's 10:08 pass: 11 days, 381k samples) left the
      // Heart stamp stale by design when its core legs failed.
      final earnedStamp = captureSucceeded.isNotEmpty ||
          captureHadPartial ||
          spikeSummaryDaysFilled > 0;
      // R70 Daily Score — after-capture compute trigger: any day
      // whose inputs now exist gets its (write-once) score. The
      // engine never throws and never rewrites a scored day.
      // TODAY RULE (see daily_score.dart header, amended Oct 20,
      // 2026): this post-capture run is the ONLY trigger allowed
      // to score the current day — it runs after the capture merge
      // (the snapshot), on the day's freshest data — so it
      // deliberately passes NO beforeDate cutoff; every other
      // trigger passes beforeDate: today. But it now names today
      // as the completeness-gated date: today is scored only when
      // ALL THREE components are available, otherwise it stays
      // pending for a later capture to retry. Past days in the
      // same run score under the day-boundary fallback.
      //
      // B-02: the full run is skipped on a capture where any
      // leg was partial. Past days carry no completeness gate
      // (only today does), so scoring after a partial capture
      // would write-once-lock past days whose sleep/HRV is
      // missing BECAUSE a chunk failed. The merged partial data
      // stays in the store; the next clean capture scores those
      // days exactly as a clean capture always did.
      //
      // Dec 11, 2026 (founder; diagnosis FOUNDER-SCORE-
      // PROVISIONAL-STARVED): the skip starved the provisional
      // carve-out — some leg (the spike walk, the HR samples
      // read) is partial on effectively every real capture, so
      // the gated run never fired and today sat at "--" hours
      // past the cutoff. Today is re-scorable by design (a
      // provisional cannot freeze), so a partial capture now
      // runs a TODAY-ONLY evaluation instead of none: past days
      // keep B-02's full protection, and today is created,
      // updated, or finalized from whatever the merged store
      // holds. The engine takes the capture's own clock, so the
      // gated-date comparison reads the same time the capture
      // merged under (production: DateTime.now, unchanged).
      if (!_store.stampIsCurrent(stamp)) return false;
      _captureStage = 'score';
      if (!captureHadPartial) {
        await DailyScoreEngine(store: _store, scoreSync: _scoreSync, now: _now)
            .computeMissingScores(
          completeOnlyDate: _historyDateStr(now),
          pullAtMs: nowMs,
        );
      } else {
        await DailyScoreEngine(store: _store, scoreSync: _scoreSync, now: _now)
            .computeMissingScores(
          completeOnlyDate: _historyDateStr(now),
          onlyDate: _historyDateStr(now),
          pullAtMs: nowMs,
        );
      }
      if (!_store.stampIsCurrent(stamp)) return false;
      _captureStage = 'battery';
      if (_batteryStore != null) {
        final todayStr = _historyDateStr(now);
        for (final walked in batteryWalkDays) {
          if (walked.dateStr == todayStr) continue;
          final samples = await _walkedDaySamples(walked.dateStr);
          if (samples == null) continue;
          await _updateBatteryForDay(
            dateStr: walked.dateStr,
            todayStr: todayStr,
            samples: samples,
            nowMs: nowMs,
            historyStamp: stamp,
            admission: batteryAdmission,
            spikeCount: walked.spikeCount,
          );
        }
        // Whole-pass deadline (Dec 26, 2026): the PAST-day
        // battery work — the history backfill, the pending-day
        // finalize, and the recent-history completeness scan
        // that reports on them — is best-effort catch-up and is
        // skipped when the pass is out of time. TODAY's battery
        // is not: `_recoverTodayBattery` and today's own update
        // below always run, so the screen the founder was
        // looking at ("Waiting for today's Daily Score") is
        // served by the same pass that writes the score.
        // Skipping the scan leaves the store's last completeness
        // verdict in place rather than writing a false one — an
        // unrun assessment is not an incomplete assessment.
        final batteryCatchUp = !passOverdue();
        final assessmentComplete = batteryCatchUp
            ? await _backfillBatteryFromHistory(
                todayStr: todayStr,
                nowMs: nowMs,
                historyStamp: stamp,
                admission: batteryAdmission,
              )
            : false;
        if (batteryCatchUp) {
          await _finalizePendingBatteryDays(
            todayStr: todayStr,
            historyStamp: stamp,
            admission: batteryAdmission,
          );
        }
        if (batteryCatchUp &&
            historyOwner != null &&
            _store.stampIsCurrent(stamp)) {
          final batteryStamp = await _batteryStore.admitCapture(
            owner: historyOwner,
            admission: batteryAdmission,
          );
          if (batteryStamp != null && _store.stampIsCurrent(stamp)) {
            final marks = canMarkCoverage() && coverageOwner == historyOwner
                ? _coverage.marks
                : const <String, Map<String, int>>{};
            final freshFloor = batteryCalendarDate(
                batteryFreshWindowStart(todayStr));
            final today = batteryCalendarDate(todayStr);
            var complete = assessmentComplete;
            for (var day = freshFloor;
                day.isBefore(today);
                day = day.add(const Duration(days: 1))) {
              final date = batteryDateKey(day);
              if (!spikeSummaryDurableDates.contains(date) &&
                  marks[date]?['spikeSummary'] == null) {
                complete = false;
                break;
              }
            }
            _batteryStore.noteRecentHistoryCheck(
                stamp: batteryStamp, date: todayStr, complete: complete);
          }
        }
        // The Battery's own catch-up read (founder report,
        // Dec 27, 2026). This used to run only on the battery
        // retry door, so an ordinary pass advanced today's
        // coverage only as a side effect of the spike walk's
        // whole-day re-read — and on a day where that read times
        // out, coverage never moved and the zone minutes stood
        // still for hours. It runs on every pass now, bounded,
        // because it is the only lane that can move coverage
        // forward an hour at a time.
        await _recoverTodayBattery(
          now: now, historyStamp: stamp, admission: batteryAdmission,
          catchUp: true,
          catchUpBudget: passOverdue()
              ? batteryCatchUpOverdueBudget
              : batteryCatchUpBudget,
        );
        for (final walked in batteryWalkDays) {
          if (walked.dateStr != todayStr) continue;
          final samples = await _walkedDaySamples(walked.dateStr);
          if (samples == null) continue;
          await _updateBatteryForDay(
            dateStr: walked.dateStr,
            todayStr: todayStr,
            samples: samples,
            nowMs: nowMs,
            historyStamp: stamp,
            admission: batteryAdmission,
            spikeCount: walked.spikeCount,
            observeDepletion: true,
          );
        }
      }
      // ── Pass diagnostics (DESIGN §5) ────────────────────────
      // Per-type due / read / failed counts for THIS pass —
      // counts only, no health values, no session content, no
      // exception text (Juno ruling §3.2) — recorded in the
      // coverage store beside the marks and mirrored in the
      // shared [lastPassDiagnostics]. The `HC_DUE_PASS` marker
      // names the pass in the log line (counts only there too).
      HcPassDiagnostics? thisPassRecord;
      Future<void> recordPassDiagnostics() async {
        final record = HcPassDiagnostics(
          atMs: nowMs,
          perType: {
            for (final type in kHcCoverageTypes)
              type: HcPassTypeCounts(
                due: (dueByType[type] ?? const []).length,
                read: passReadDue[type] ?? 0,
                failed: passFailedDue[type] ?? 0,
                deferred: passDeferredDue[type] ?? 0,
              ),
          },
        );
        thisPassRecord = record;
        _lastPassDiagnostics = record;
        debugPrint('${HcPassDiagnostics.marker} '
            '${HealthConnectService.heartRider3Marker} at=$nowMs '
            '${record.perType.entries.map((e) => '${e.key}:${e.value.due}/${e.value.read}/${e.value.failed}').join(' ')}');
        if (!canMarkCoverage()) return;
        try {
          await _coverage.recordPass(record);
        } catch (_) {}
      }

      // Workout sync (Nov 27, 2026, DESIGN §3.1): fire-and-forget
      // at the same capture tail, so the one hook covers
      // foreground, post-grant, manual refresh, and background
      // captures and inherits the capture's throttles — workout
      // sync can never run more often than the biometrics
      // capture already does. The service is fail-closed and
      // never throws into the capture.
      //
      // Background Health Sync (Dec 1, 2026, DESIGN §§3–4): the
      // tail now fires only when workout (day, type) pairs are
      // DUE, and a completed run marks the workout window's
      // coverage (an aborted run marks nothing — its days stay
      // due). The BACKGROUND door already ran this leg first
      // and awaited at the pass head, so it never re-fires here.
      _captureStage = 'tail';
      final workoutSync = _workoutSync;
      if (workoutSync != null && !backgroundWorkoutsSettled) {
        if ((dueByType['workouts'] ?? const []).isNotEmpty) {
          final workoutFuture = workoutSync.syncAfterCapture();
          unawaited(workoutFuture.then((ok) async {
            settleLeg('workouts',
                clean: ok, windowDays: WorkoutSyncService.readWindowDays);
            if (ok) {
              await markLeg(
                  'workouts', WorkoutSyncService.readWindowDays);
            }
            // Refresh this pass's diagnostics record with the
            // workout leg's settled counts — only while this
            // pass is still the latest recorded one, so a slow
            // workout leg can never overwrite a newer pass's
            // record with its own stale counts.
            if (identical(_lastPassDiagnostics, thisPassRecord)) {
              await recordPassDiagnostics();
            }
          }, onError: (_) {}));
        } else {
          // Nothing due: the leg does not run (its window is
          // fully covered), and the diagnostics settle at zero.
          settleLeg('workouts',
              clean: true, windowDays: WorkoutSyncService.readWindowDays);
        }
      }
      // Heart History Cache backfill (Dec 6, 2026) — a tail leg
      // on the same terms as the workout leg above: its failure
      // never fails the capture. It walks past days lacking a
      // finalized detail verdict (oldest gap first, bounded per
      // run) and stores what Health Connect returns, so a past
      // day the user has never opened still paints instantly the
      // first time they do. It inherits every capture door —
      // app-open, background, manual — and adds no scheduler,
      // no permission, and no always-on machinery.
      //
      // Door difference (Periodic Background Sync, Dec 8, 2026,
      // FIX B): on the FOREGROUND doors the tail stays
      // fire-and-forget — the capture's own result never waits
      // on it, and the process lives on so the fills land. On
      // the BACKGROUND door the isolate's lifetime IS this
      // pass: a fire-and-forget tail could be cut when the
      // WorkManager wake completes, so the pass awaits the
      // fills before returning — the workout leg's background
      // treatment (first + awaited) applied to the tail. The
      // fills keep every bound (≤7/run, oldest first, per-day
      // verdict writes, a hard-failed read stops the run), so
      // an interrupted wake loses nothing: written verdicts
      // persist and unwritten days stay gaps for the next wake.
      // BACKGROUND DOOR ORDERING (Dec 23, 2026). The awaited fill
      // below used to sit HERE, in front of `record-pass`, so the
      // most expensive best-effort work in the pass stood between
      // the pass and the one thing in it that is not best-effort:
      // `markCaptured`. Android stops the WorkManager worker that
      // runs background captures at 10 minutes. On a device whose
      // passes run 7-21 minutes (a watch writing a heart rate every
      // second: tens of thousands of samples a day, up to 7 chunked
      // day reads here) the worker was killed inside the fill, every
      // pass, so the pass never recorded, `lastCaptureMs` stayed
      // frozen, and the watch's Daily Score was withheld for want of
      // a capture to vouch for it — while the pass started over and
      // paid for all of it again. Nothing after `record-pass`
      // depends on the fill, and the fill's own contract is that an
      // interrupted run loses nothing (written verdicts persist,
      // unwritten days stay gaps), so the pass now records first and
      // fills afterwards, still awaited so the isolate stays alive
      // for it.
      Future<void> Function()? backgroundFill;
      final detailStore = _detailStore;
      if (detailStore != null) {
        Future<void> fill() async {
          try {
            await detailStore.warmFromDisk(
                currentEmail: _store.ownerEmail);
            await HeartHistoryBackfill(
              hc: _hc,
              detailStore: detailStore,
              seriesStore: _seriesStore,
              historyStore: _store,
              now: _now,
            ).fillMissing();
          } catch (_) {
            // Best-effort by design (the backfill itself also
            // never throws): a failed fill leaves the gaps
            // for the next capture.
          }
        }

        if (backgroundDoor) {
          backgroundFill = fill;
        } else {
          unawaited(fill());
        }
      }
      _captureStage = 'record-pass';
      await recordPassDiagnostics();
      if (!_store.stampIsCurrent(stamp)) return false;
      final completedAt = _now().millisecondsSinceEpoch;
      if (earnedStamp) {
        await _store.markCaptured(completedAt,
            stamp: stamp, captureDate: _historyDateStr(now));
      }
      if (!_store.stampIsCurrent(stamp)) return false;
      // Start the full-series POST once, after the snapshot and completion
      // stamp have landed. The runner keeps this future through its own tail.
      _captureStage = 'post';
      final post = _biometricsSync?.syncAfterCapture();
      if (post != null) {
        final receipt = post.then((sent) async {
          if (earnedStamp) {
            await _store.recordCapturePost(
              stamp: stamp,
              captureAtMs: completedAt,
              sent: sent,
              atMs: _now().millisecondsSinceEpoch,
            );
          }
          return sent;
        });
        onPost?.call(receipt);
      }
      if (backgroundFill != null) {
        _captureStage = 'tail-fill';
        await backgroundFill();
      }
      return true;
    } catch (e, st) {
      _captureErrorType = e.runtimeType.toString();
      // Capture failure must never break a screen. C7 allowlisted
      // call site (CRASH_REPORTING_CALLSITES.md #3): type + static
      // message only — a Health Connect read error can embed health
      // values, which never leave the device.
      CrashReporting.captureError(e,
          stackTrace: st, staticMessage: 'health history capture failed');
      return false;
    }
  }

  /// Energy Battery v1 capture seam: converts app [HrSample]s to engine
  /// [BatteryHrSample]s and updates [EnergyBatteryStore] through its write
  /// path only. Today accrues incrementally; past days finalize once and
  /// accept late batches through the same write path.
  /// Reuse Heart's verified contiguous current-day cache, but never samples
  /// beyond its watermark. A bounded retry advances only a proven prefix;
  /// disconnected/missing windows cannot be turned into an active Battery.
  // Cache-only recovery is independent of the full history native flight.
  // Home, detail and repeated retry taps share one recovery per owner/day.
  static final _savedBatteryRecoveries = <({
    HealthHistoryStore store, EnergyBatteryStore? battery,
    HealthHistoryStoreStamp stamp, String day,
  }), Future<void>>{};

  Future<void> recoverTodayBatteryFromSavedHeart() {
    final admission = EnergyBatteryStore.sessionFence;
    final stamp = _store.ownerStamp;
    final now = _now();
    final key = (store: _store, battery: _batteryStore, stamp: stamp,
        day: _historyDateStr(now));
    final existing = _savedBatteryRecoveries[key];
    if (existing != null) return existing;
    final recovery = _recoverTodayBattery(
      now: now, historyStamp: stamp, admission: admission,
    );
    _savedBatteryRecoveries[key] = recovery;
    return recovery.whenComplete(() {
      if (identical(_savedBatteryRecoveries[key], recovery)) {
        _savedBatteryRecoveries.remove(key);
      }
    });
  }

  Future<void> _recoverTodayBattery({
    required DateTime now,
    required HealthHistoryStoreStamp historyStamp,
    required BatterySessionFence admission,
    bool catchUp = false,
    Duration? catchUpBudget,
  }) async {
    final battery = _batteryStore;
    final owner = historyStamp.email;
    if (battery == null || owner == null ||
        !_store.stampIsCurrent(historyStamp)) {
      return;
    }
    try {
      final stamp = await battery.admitCapture(owner: owner, admission: admission);
      if (stamp == null) return;
      bool current() => _store.stampIsCurrent(historyStamp) &&
          battery.stampIsCurrent(stamp);
      await battery.adoptCommitted(stamp);
      if (!current() || battery.calibration == null) return;
      final date = _historyDateStr(now);
      // Do not evaluate today's morning start ahead of the normal rollover
      // finalization. In particular, an unclosed Over yesterday must block
      // upward refinement and the new day's start.
      if (battery.unfinalizedPastDates(date).isNotEmpty) return;
      final inputs = await battery.readScoreInputs(date, history: _store);
      if (!current() || inputs == null || inputs.rhrBaseline == null ||
          inputs.scoreValue == null || inputs.legsPresent < 2) {
        return;
      }
      final start = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
      final cutoff = now.millisecondsSinceEpoch;
      // Memory first (founder report, Dec 27, 2026 — the Battery
      // still showed the same 2h49m seven hours later, on the build
      // that was meant to fix it).
      //
      // `readSavedDayForSync` always goes to disk and JSON-decodes
      // the whole day. Today's file on this device holds tens of
      // thousands of readings, so that decode is handed to a worker
      // isolate — and it was bounded here at ONE SECOND. When it
      // timed out, `saved` came back null and today's coverage was
      // read as midnight: every pass threw away the coverage it
      // already had, asked the catch-up walk to re-read the entire
      // day an hour at a time, got nowhere near the clock inside
      // its budget, and so failed the freshness gate and wrote
      // nothing. The worse the day's density — the exact case this
      // all exists for — the more certain the timeout.
      //
      // The capture has just written today's series, so it is
      // resident in memory. Reading it from there costs nothing and
      // cannot time out. The disk read stays as the fallback for a
      // day that is not resident; the store is owner-bound, so the
      // owner check that `readSavedDayForSync` does on the file is
      // done here against the binding.
      final resident = _seriesStore.ownerEmail == null ||
              _seriesStore.ownerEmail == owner
          ? _seriesStore.peekDay(date)
          : null;
      final saved = resident ??
          await _seriesStore.readSavedDayForSync(date, owner)
              .timeout(const Duration(seconds: 1), onTimeout: () => null);
      if (!current()) return;
      var through = saved?.coveredThroughMs ?? start;
      if (through < start || through > cutoff) through = start;
      // Every reading Heart already holds for today, not only the part
      // under the coverage watermark (founder report, Dec 30, 2026).
      // A partial spike pass stores the day's readings but does not
      // advance `coveredThroughMs`, so the watermark can sit hours
      // behind the readings themselves. Clipping to it made Battery
      // count a fraction of a day Heart was painting in full. The
      // accrual caps each gap at [EnergyBatteryConfig.segmentCapMinutes],
      // so readings from beyond the watermark can only add the minutes
      // they actually evidence.
      var samples = (saved?.samples ?? const <HrSample>[])
          .where((s) => s.timeMs >= start && s.timeMs < cutoff).toList();
      // Bound provider work to a single one-hour span to avoid repeatedly
      // exhausting the whole-day budget on a tracker with dense samples.
      // This branch runs only inside the existing capture single flight.
      final catchUpTargetMs = cutoff - batteryCatchUpTarget.inMilliseconds;
      if (catchUp && through < catchUpTargetMs) {
        // Do not write into an in-memory Heart store bound to another owner.
        if (_seriesStore.ownerEmail != null &&
            _seriesStore.ownerEmail != owner) {
          return;
        }
        final budget = catchUpBudget ?? batteryCatchUpOverdueBudget;
        final catchUpStartedAt = _now();
        // One hour of wall time per window, walked forward until
        // coverage reaches the target, the budget runs out, or a
        // window returns no progress. Bounding the window rather
        // than the day is the whole point: a provider that cannot
        // hand over fourteen dense hours under one deadline can
        // still hand over one hour at a time.
        while (through < catchUpTargetMs) {
          if (_now().difference(catchUpStartedAt) >= budget) break;
          final end = math.min(
              cutoff, through + const Duration(hours: 1).inMilliseconds);
          final outcome = await _hc.readHrDayChunked(
            day: DateTime(now.year, now.month, now.day),
            fromMs: through, untilMs: end, clock: _now,
            windowTimeout: _readTimeout < HealthConnectService.chunkedWindowTimeout
                ? _readTimeout : HealthConnectService.chunkedWindowTimeout,
            budget: const Duration(seconds: 30),
          );
          if (!current()) return;
          final cleanThrough = outcome.coveredThroughMs ??
              (hrDayReadClean(outcome) ? end : through);
          // No forward progress: the provider is not going to
          // give this window up on this pass. Keep what earlier
          // windows landed and stop paying for the same hour.
          if (cleanThrough <= through || cleanThrough > end) break;
          samples = [...samples, ...outcome.value.where((s) =>
              s.timeMs >= through && s.timeMs < cleanThrough)];
          through = cleanThrough;
          if (!current() || (_seriesStore.ownerEmail != null &&
              _seriesStore.ownerEmail != owner)) {
            return;
          }
          await _seriesStore.mergeDay(
            dateStr: date, samples: samples, coveredThroughMs: through,
            ownerEmail: owner,
          );
        }
      }
      // Coverage freshness (founder report, Dec 27, 2026: "why is
      // it waiting for heart if it's already in the heart tab").
      //
      // This used to demand coverage within FIVE minutes of now,
      // and on the founder's phone that can essentially never be
      // true: a Pixel Watch reaches Health Connect through Google
      // Health on its own schedule, so the newest reading is
      // routinely fifteen to twenty-five minutes old (his 7:02 PM
      // screenshot: last reading 6:42 PM). The Battery threw away
      // a whole day of readings for being twenty minutes behind
      // and showed 0m in every zone, while the Heart tab — which
      // has no freshness rule at all — painted the same day in
      // full. The one screen that refused the data was the one
      // that looked broken.
      //
      // The zone minutes are a sum over a COVERED window, and the
      // window ends at [through], which is also the clock the
      // update is given. A window that ends twenty minutes ago is
      // not wrong, it is twenty minutes short, and the next pass
      // extends it. So the gate now asks only that the coverage
      // be from this part of the day rather than this minute of
      // it: counting the time we can account for beats counting
      // none of it. The catch-up read above still aims at the
      // five-minute mark, so coverage keeps being pushed forward
      // whenever the provider has more to give.
      //
      // Dec 30, 2026 — the gate is gone. A 45-minute lag is still a
      // lag the device can sit behind all day: on a phone whose
      // captures stop short, the app-open recovery (which does no
      // provider read at all) could only ever write when coverage
      // happened to be fresh, so the founder's 6:16 PM Battery read
      // 0m in every zone while Home counted 34 spikes for the same
      // day. Stale coverage is not absent coverage. The only thing
      // worth refusing is an empty day.
      if (!current() || samples.isEmpty) return;
      // The readings themselves are the evidence this update rests
      // on, so the update is stamped at the last one, not at a
      // watermark that may lag behind them.
      final evidenceThrough = math.min(
        cutoff,
        math.max(through, samples.map((s) => s.timeMs).reduce(math.max) + 1),
      );
      final previous = battery.peekDay(date);
      if (previous != null && previous.computedAtMs >= evidenceThrough &&
          previous.rhrBaselineUsed != null &&
          previous.zoneMinutesRest + previous.zoneMinutesSteady +
              previous.zoneMinutesHigh + previous.zoneMinutesPeak > 0) {
        return;
      }
      await _updateBatteryForDay(
        dateStr: date, todayStr: date, samples: samples,
        nowMs: evidenceThrough,
        historyStamp: historyStamp, admission: admission,
        allowCalibrationUpdates: false,
        // Cache-only recovery on opening Home must not create an alert.
        // A real capture pass can observe fresh current-day evidence.
        observeDepletion: catchUp,
      );
    } catch (_) {
      // Optional recovery must not fail capture or block Home.
    }
  }

  /// The samples of a day the spike walk just wrote, read back
  /// from the series store for the battery phase (crash fix,
  /// Dec 26, 2026 — the walk no longer carries them in memory).
  ///
  /// Null when the day cannot be read back: the battery update
  /// for that day is skipped and the day stays as it was, which
  /// is what happened before this pass ran. The walk writes
  /// every clean day it stages, so a null here means the write
  /// or the read failed, not that the data was never had.
  Future<List<HrSample>?> _walkedDaySamples(String dateStr) async {
    try {
      final day = await _seriesStore.readDay(dateStr);
      return day?.samples;
    } catch (_) {
      return null;
    }
  }

  Future<void> _updateBatteryForDay({
    required String dateStr,
    required String todayStr,
    required List<HrSample> samples,
    required int nowMs,
    required HealthHistoryStoreStamp historyStamp,
    required BatterySessionFence admission,
    int? spikeCount,
    bool allowCalibrationUpdates = true,
    bool observeDepletion = false,
  }) async {
    final batteryStore = _batteryStore;
    if (batteryStore == null) return;
    final owner = _store.ownerEmail;
    if (owner == null || !_store.stampIsCurrent(historyStamp)) return;
    try {
      // The stamp is bound under the session authority this capture was
      // admitted with; revoked work gets no stamp and stops here.
      final batteryStamp = await batteryStore.admitCapture(
        owner: owner,
        admission: admission,
      );
      if (batteryStamp == null || !_store.stampIsCurrent(historyStamp)) {
        return;
      }

      final scoreInputs = await batteryStore.readScoreInputs(
        dateStr,
        history: _store,
      );
      if (scoreInputs == null ||
          !_store.stampIsCurrent(historyStamp) ||
          !batteryStore.stampIsCurrent(batteryStamp)) {
        return;
      }

      final morning = batteryStore.morningStartFor(dateStr, scoreInputs);
      // A foreground/cache-only recovery uses the already-established B0.
      // The ordinary capture finalizes older days and performs refinement.
      if (allowCalibrationUpdates) {
        await batteryStore.updateCalibration(
          asOfDate: dateStr,
          stamp: batteryStamp,
          crashHold:
              morning.hold == BatteryHold.crash ||
              batteryStore.previousDayCrashed(dateStr),
        );
      } else if (batteryStore.calibration == null ||
          batteryStore.unfinalizedPastDates(todayStr).isNotEmpty) {
        return;
      }
      if (!_store.stampIsCurrent(historyStamp) ||
          !batteryStore.stampIsCurrent(batteryStamp)) {
        return;
      }

      final existing = batteryStore.peekDay(dateStr);
      final closedSummary = await batteryStore.readSummary(dateStr);
      final isToday = dateStr == todayStr;
      final startTimestampMs = morning.startPercent == null
          ? null
          : (existing?.startTimestampMs ?? nowMs);

      final daySeed = BatteryDaySummary(
        date: dateStr,
        rhrBaselineUsed: scoreInputs.rhrBaseline,
        tHigh: null,
        tPeak: null,
        b0InForce: batteryStore.calibration?.b0,
        startPercent: morning.startPercent,
        hold: morning.hold,
        scoreValue: scoreInputs.scoreValue,
        legsPresent: scoreInputs.legsPresent,
        startTimestampMs: startTimestampMs,
        euSpent: 0,
        zoneMinutesRest: 0,
        zoneMinutesSteady: 0,
        zoneMinutesHigh: 0,
        zoneMinutesPeak: 0,
        endRemainingPercent: null,
        crashFlag: false,
        calibrationValidFlag: false,
        computedAtMs: nowMs,
      );

      // Convert app HrSample values to the engine's own sample type at this
      // wiring layer (the engine imports nothing from the data layer).
      final engineSamples = <BatteryHrSample>[
        for (final s in samples)
          if (s.bpm > 0) BatteryHrSample(timeMs: s.timeMs, bpm: s.bpm),
      ];

      final notifier = _batteryDepletionNotifier;
      bool stillCurrent() => _store.stampIsCurrent(historyStamp) &&
          batteryStore.stampIsCurrent(batteryStamp) &&
          _historyDateStr(_now()) == dateStr;
      await batteryStore.writeBatterySamples(
        daySeed: daySeed,
        samples: engineSamples,
        computedAtMs: nowMs,
        stamp: batteryStamp,
        samplesAreComplete: !isToday,
        spikeCount: spikeCount,
        depletionObservationClock: isToday && observeDepletion &&
            notifier != null && stillCurrent() ? _now() : null,
        onDepleted: notifier == null ? null : () async {
          await notifier.show(isCurrent: stillCurrent);
        },
      );

      if (!isToday && closedSummary == null) {
        final computed = batteryStore.peekDay(dateStr);
        if (computed != null) {
          await batteryStore.finalizeDay(
            computed,
            stamp: batteryStamp,
            spikeCount: spikeCount,
          );
        }
      } else if (isToday &&
          scoreInputs.scoreValue != null &&
          scoreInputs.legsPresent >= 2) {
        await batteryStore.recordMorningScore(
          dateStr,
          (
            scoreValue: scoreInputs.scoreValue,
            legsPresent: scoreInputs.legsPresent,
          ),
          stamp: batteryStamp,
        );
      }
    } catch (_) {
      // Best-effort by design: battery persistence must never fail a Health
      // Connect capture pass.
    }
  }

  /// Seeds aggregate-derived battery summaries from sanitized Health History
  /// aggregates for covered, calibration-eligible trailing-window dates that
  /// have no battery summary and no stored sample pairs. Evaluates waking
  /// validity from Health Connect's waking-window minute aggregates, with
  /// coverage measured by the engine's capped-gap rule (480-minute
  /// threshold).
  Future<bool> _backfillBatteryFromHistory({
    required String todayStr,
    required int nowMs,
    required HealthHistoryStoreStamp historyStamp,
    required BatterySessionFence admission,
  }) async {
    final batteryStore = _batteryStore;
    if (batteryStore == null) return false;
    final owner = _store.ownerEmail;
    if (owner == null || !_store.stampIsCurrent(historyStamp)) return false;
    try {
      // The stamp is bound under the session authority this capture was
      // admitted with; revoked work gets no stamp and stops here.
      final batteryStamp = await batteryStore.admitCapture(
        owner: owner,
        admission: admission,
      );
      if (batteryStamp == null || !_store.stampIsCurrent(historyStamp)) {
        return false;
      }

      final rows = await _store.readAll();
      if (!_store.stampIsCurrent(historyStamp) ||
          !batteryStore.stampIsCurrent(batteryStamp)) {
        return false;
      }

      // A Heart history read may already be marked complete even though
      // its Battery summary was lost or never landed. Reuse the same
      // owner's finalized day files before asking Health Connect for
      // aggregates. A partial or mismatched file never qualifies.
      if (batteryStore.calibration == null) {
        final today = batteryCalendarDate(todayStr);
        final floor = batteryCalendarDate(batteryFreshWindowStart(todayStr));
        for (var day = floor;
            day.isBefore(today);
            day = DateTime(day.year, day.month, day.day + 1)) {
          final date = batteryDateKey(day);
          if (batteryStore.peekDay(date) != null ||
              batteryStore.hasStoredSamples(date) ||
              EnergyBatteryStore.scoreInputsFromHistory(rows, date)
                      .rhrBaseline ==
                  null) {
            continue;
          }
          final saved = await _seriesStore
              .readSavedDayForSync(date, owner)
              .timeout(const Duration(seconds: 1), onTimeout: () => null);
          if (!_store.stampIsCurrent(historyStamp) ||
              !batteryStore.stampIsCurrent(batteryStamp)) {
            return false;
          }
          final localDay = DateTime(day.year, day.month, day.day);
          final nextMidnight =
              DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch;
          if (saved == null ||
              !saved.complete ||
              saved.coveredThroughMs < nextMidnight) {
            continue;
          }
          final from = localDay.millisecondsSinceEpoch;
          final samples = saved.samples
              .where((sample) =>
                  sample.timeMs >= from && sample.timeMs < nextMidnight)
              .toList();
          if (samples.isEmpty) continue;
          await _updateBatteryForDay(
            dateStr: date,
            todayStr: todayStr,
            samples: samples,
            nowMs: nowMs,
            historyStamp: historyStamp,
            admission: admission,
            spikeCount: rows[date]?.spikeCount,
          );
          if (!_store.stampIsCurrent(historyStamp) ||
              !batteryStore.stampIsCurrent(batteryStamp)) {
            return false;
          }
        }
      }

      // Only calibration-eligible dates are seeded (Tyson's ruling,
      // Dec 17, 2026): fresh history inside the last calibrationFreshDays
      // days, or days counted forward from the account's first-bound
      // date. Stale pre-account history is never seeded, so it can never
      // count.
      final boundDate = batteryStore.firstBoundDate;
      final candidateDates = rows.keys
          .where(
            (date) =>
                isDateInBatteryTrailingWindow(date, todayStr) &&
                isBatteryCalibrationDayEligible(
                  date: date,
                  asOfDate: todayStr,
                  firstBoundDate: boundDate,
                ),
          )
          .toList()
        ..sort();
      if (candidateDates.isEmpty) return true;

      var complete = true;
      final seeded = <BatteryDaySummary>[];
      for (final dateStr in candidateDates) {
        if (batteryStore.peekDay(dateStr) != null ||
            batteryStore.hasStoredSamples(dateStr)) {
          continue;
        }
        final row = rows[dateStr];
        if (row == null) continue;
        final m100 = row.minutesOver100;
        final m120 = row.minutesOver120;
        final spikes = row.spikeCount;
        if (m100 == null || m120 == null || spikes == null) continue;
        if (m100 < 0 || m120 < 0 || spikes < 0 || m120 > m100) continue;

        final eu = aggregateBatteryEu(
          minutesOver100: m100,
          minutesOver120: m120,
          spikeCount: spikes,
        );
        if (!eu.isFinite || eu < 0) continue;

        final day = DateTime.parse(dateStr);
        final wakingStartMs = DateTime(
          day.year,
          day.month,
          day.day,
          7,
        ).millisecondsSinceEpoch;
        final wakingEndMs = DateTime(
          day.year,
          day.month,
          day.day,
          23,
        ).millisecondsSinceEpoch;

        final aggOutcome = await _hc.readHrMinuteAggregates(
          startMs: wakingStartMs,
          endMs: wakingEndMs,
        ).timeout(_readTimeout, onTimeout: () =>
            const HcReadOutcome(value: [], errorCode: 'BATTERY_AGG_TIMEOUT'));
        if (!_store.stampIsCurrent(historyStamp) ||
            !batteryStore.stampIsCurrent(batteryStamp)) {
          return false;
        }
        if (aggOutcome.errorCode != null || aggOutcome.partialCode != null) {
          complete = false;
          continue;
        }

        // Waking coverage is measured with the engine's own rule, the
        // one accrueBatteryDay applies to walked days: an occupied
        // bucket covers its minute plus the gap to the next occupied
        // bucket, capped at the config's segment cap. Counting distinct
        // buckets instead would demand a reading every single minute —
        // a density no real watch produces outside a workout — and a
        // backfilled day could never be valid while the same day walked
        // from samples is.
        final occupiedMinutes = <int>{
          for (final b in aggOutcome.value)
            if (b.avgBpm > 0 &&
                b.timeMs >= wakingStartMs &&
                b.timeMs < wakingEndMs)
              b.timeMs ~/ Duration.millisecondsPerMinute,
        }.toList()..sort();
        final capMinutes = EnergyBatteryConfig.defaults.segmentCapMinutes;
        var coveredMinutes = 0.0;
        int? previousMinute;
        for (final minute in occupiedMinutes) {
          final gap = previousMinute == null
              ? 1
              : minute - previousMinute;
          coveredMinutes += gap > capMinutes ? capMinutes : gap;
          previousMinute = minute;
        }
        final wakingMinutes = coveredMinutes;
        final legsPresent = row.dailyScore == null
            ? 0
            : [
                row.scoreSleep,
                row.scoreHrv,
                row.scoreRestingHr,
              ].nonNulls.length;

        seeded.add(
          BatteryDaySummary(
            date: dateStr,
            rhrBaselineUsed: null,
            tHigh: null,
            tPeak: null,
            b0InForce: null,
            startPercent: null,
            hold: BatteryHold.none,
            scoreValue: row.dailyScore,
            legsPresent: legsPresent,
            startTimestampMs: null,
            euSpent: eu,
            zoneMinutesRest: 0,
            zoneMinutesSteady: 0,
            zoneMinutesHigh: 0,
            zoneMinutesPeak: 0,
            endRemainingPercent: null,
            crashFlag: false,
            calibrationValidFlag: isBatteryCalibrationValid(
              hasData: true,
              wakingCoverageMinutes: wakingMinutes,
            ),
            computedAtMs: nowMs,
            aggregateDerived: true,
          ),
        );
      }

      if (seeded.isNotEmpty) {
        await batteryStore.seedAggregateSummaries(seeded, stamp: batteryStamp);
      }
      return complete && batteryStore.stampIsCurrent(batteryStamp);
    } catch (_) {
      // Failed assessment is retryable, not evidence of missing data.
      return false;
    }
  }

  /// Finalizes any past live battery days that rolled over midnight without
  /// being re-walked in this pass, then refreshes calibration as of [todayStr].
  Future<void> _finalizePendingBatteryDays({
    required String todayStr,
    required HealthHistoryStoreStamp historyStamp,
    required BatterySessionFence admission,
  }) async {
    final batteryStore = _batteryStore;
    if (batteryStore == null) return;
    final owner = _store.ownerEmail;
    if (owner == null || !_store.stampIsCurrent(historyStamp)) return;
    try {
      // The stamp is bound under the session authority this capture was
      // admitted with; revoked work gets no stamp and stops here.
      final batteryStamp = await batteryStore.admitCapture(
        owner: owner,
        admission: admission,
      );
      if (batteryStamp == null || !_store.stampIsCurrent(historyStamp)) {
        return;
      }

      for (final pastDate in batteryStore.unfinalizedPastDates(todayStr)) {
        final live = batteryStore.peekDay(pastDate);
        if (live != null) {
          await batteryStore.finalizeDay(live, stamp: batteryStamp);
        }
      }

      final todayInputs = await batteryStore.readScoreInputs(
        todayStr,
        history: _store,
      );
      if (todayInputs != null &&
          _store.stampIsCurrent(historyStamp) &&
          batteryStore.stampIsCurrent(batteryStamp)) {
        final todayMorning = batteryStore.morningStartFor(
          todayStr,
          todayInputs,
        );
        await batteryStore.updateCalibration(
          asOfDate: todayStr,
          stamp: batteryStamp,
          crashHold:
              todayMorning.hold == BatteryHold.crash ||
              batteryStore.previousDayCrashed(todayStr),
        );
      }
    } catch (_) {
      // Best-effort by design.
    }
  }
}

String _historyDateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
