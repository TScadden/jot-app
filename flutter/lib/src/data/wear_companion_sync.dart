import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'daily_biometrics_sync.dart';
import 'health_capture_claim.dart';
import 'hc_coverage.dart';
import 'hc_coverage_store.dart';
import 'health_history_store.dart';
import 'heart_aggregate.dart';
import 'heart_data.dart';
import 'heart_day_detail_store.dart';
import 'heart_day_series_store.dart';
import 'session_store.dart';
import 'log_entry_outbox.dart';
import 'quick_log_cache.dart';
import 'quick_log_models.dart';
import 'tabs_backend.dart';
import 'tabs_day.dart';

/// Day-state values (payload schema v2, WATCH V2, Dec 9, 2026) —
/// the `dayState` JSON/DataMap strings. The watch reads v1 and v2
/// payloads during the transition; v1 payloads carry no dayState.
const String wearDayStatePending = 'pending';
const String wearDayStateFinalData = 'finalData';
const String wearDayStateFinalNoData = 'finalNoData';

/// The coverage types a Daily Score is computed from — the pull
/// for a day is complete only when every one of these legs has a
/// successful-read mark for that day (hc_coverage.dart's
/// mark-read rule: a failed or partial read marks nothing).
const List<String> _scoreCoverageTypes = ['sleep', 'hrv', 'restingHr'];

/// Push outcome codes (HOTFIX wear-push-spikes, Dec 10, 2026) —
/// recorded on the history store's capture diagnostics under
/// the `wearPush` key after every push (see
/// [HealthHistoryStore.recordWearPushOutcome]) and rendered by
/// the Developer Terminal heart diagnostics card. The first
/// three name the source that supplied the spike count; the
/// rest name the exact branch that yielded none, so a founder
/// screenshot convicts the branch instead of the push failing
/// silently, as every one of its failure paths did before this
/// record existed. Codes only — no account identifier ever
/// rides in the record.
const String wearPushOutcomeDetail = 'detail';
const String wearPushOutcomeSeries = 'series';
const String wearPushOutcomeCapture = 'capture';
const String wearPushOutcomeNoneSession = 'none-session';
const String wearPushOutcomeNoneOwner = 'none-owner';
const String wearPushOutcomeNoneUnserved = 'none-unserved';
const String wearPushOutcomeNonePartial = 'none-partial';
const String wearPushOutcomeNoData = 'none-nodata';
const String wearPushOutcomeNoneRegression = 'none-regression';
const String wearPushOutcomePutFailed = 'put-failed';

/// Watch-initiated refresh ("the watch asks the phone", DESIGN.md
/// §2, Dec 11, 2026). The watch sends an ask on
/// `/tabs/refresh-today`; the phone's WatchRefreshListener enqueues
/// a one-off WorkManager run of [watchRefreshTaskName] carrying the
/// ask's `version` / `date` and the asking `sourceNodeId` (String
/// values — the binding verdict's shape); the background
/// dispatcher routes it to [WearCompanionSync.answerWatchRefresh],
/// which answers on [watchRefreshAckPath].
const String watchRefreshTaskName = 'watchRefreshToday';
const String watchRefreshAckPath = '/tabs/refresh-ack';

/// The freshness floor (DESIGN §2.3): an ask landing within this
/// long of today's last completed capture is answered without
/// re-running the capture leg — provided that capture's post is
/// recorded sent (§5 amendment; otherwise the post is repaired).
const Duration watchRefreshFreshnessFloor = Duration(minutes: 5);

/// Run-outcome codes, recorded under the `watchRefresh` key
/// ([watchRefreshDiagnosticsKey]) — codes only, the wearPush
/// precedent. Session/owner refusals record the push's own
/// [wearPushOutcomeNoneSession] / [wearPushOutcomeNoneOwner].
///
/// - full: capture ran AND its post was sent — complete.
/// - incomplete-post: capture ran, the post FAILED — the run is
///   not complete, and says which step failed (§5 amendment).
/// - answer-only: inside the floor, last capture's post recorded
///   sent — no capture, no post.
/// - post-repair: inside the floor, last capture's post missing
///   or failed — the post re-issued (no capture), and sent.
/// - incomplete-repair: the repair post failed.
/// - capture-failed: the capture leg did not run — nothing pushed,
///   nothing acked (DESIGN §2.3 no-answer behavior).
/// - ignored: the ask failed validation (never recorded).
const String watchRefreshOutcomeFull = 'full';
const String watchRefreshOutcomeIncompletePost = 'incomplete-post';
const String watchRefreshOutcomeAnswerOnly = 'answer-only';
const String watchRefreshOutcomePostRepair = 'post-repair';
const String watchRefreshOutcomeIncompleteRepair = 'incomplete-repair';
const String watchRefreshOutcomeCaptureFailed = 'capture-failed';
const String watchRefreshOutcomeIgnored = 'ignored';

/// Capture-leg codes on the `watchRefresh` record.
const String watchRefreshCaptureRan = 'ran';
const String watchRefreshCaptureFailed = 'failed';
const String watchRefreshCaptureSkipped = 'skipped';

/// Which path an ask takes (see [decideWatchRefreshPath]).
enum WatchRefreshPath { full, answerOnly, postRepair }

/// The freshness-floor decision uses the claimed [completion].
/// FULL unless the pass targeted today and completed within
/// [watchRefreshFreshnessFloor]. Inside the floor,
/// ANSWER-ONLY only when that capture's post settled SENT;
/// otherwise POST-REPAIR — the capture computed fresh
/// data whose post is missing or failed: the Dec 11 11:30 PM shape,
/// where compute and post came apart.
WatchRefreshPath decideWatchRefreshPath({
  required HealthCaptureCompletion? completion,
  required DateTime now,
}) {
  if (!isWatchRefreshCaptureFresh(completion, now)) {
    return WatchRefreshPath.full;
  }
  if (completion?.postCode == watchRefreshPostSent) {
    return WatchRefreshPath.answerOnly;
  }
  return WatchRefreshPath.postRepair;
}

bool isWatchRefreshCaptureFresh(
    HealthCaptureCompletion? completion, DateTime now) {
  if (completion == null) return false;
  final age = now.millisecondsSinceEpoch - completion.completedAtMs;
  return age >= 0 &&
      age < watchRefreshFreshnessFloor.inMilliseconds &&
      completion.date == tabsDayFormat(now.toLocal());
}

/// A validated ask: the phone-local [date] it asked for and the
/// asking watch's [sourceNodeId].
@immutable
class WatchRefreshAsk {
  final String date;
  final String sourceNodeId;

  const WatchRefreshAsk._(this.date, this.sourceNodeId);

  /// Parses the WorkManager input data. Anything other than
  /// version "1", date == phone-local today, and a non-empty node
  /// id yields null — a stale or malformed ask must never run
  /// capture for the wrong day (DESIGN §2.1 step 1).
  static WatchRefreshAsk? fromInputData(
      Map<String, dynamic>? data, DateTime now) {
    if (data == null) return null;
    final version = data['version'];
    final date = data['date'];
    final node = data['sourceNodeId'];
    if (version is! String || date is! String || node is! String) {
      return null;
    }
    if (version != '1') return null;
    if (node.isEmpty) return null;
    if (date != tabsDayFormat(now.toLocal())) return null;
    return WatchRefreshAsk._(date, node);
  }
}

/// What one ask run did. Never thrown — a value.
@immutable
class WatchRefreshResult {
  /// One of the watchRefreshOutcome* codes, or the push's
  /// none-session / none-owner code.
  final String outcome;
  final bool ranCapture;

  /// The post step's code for THIS run ([watchRefreshPostSent] /
  /// [watchRefreshPostFailed] / [watchRefreshPostNotRun]).
  final String postCode;
  final bool acked;

  const WatchRefreshResult({
    required this.outcome,
    this.ranCapture = false,
    this.postCode = watchRefreshPostNotRun,
    this.acked = false,
  });

  /// Complete = answered with every required step done: a full
  /// run whose post was sent, an answer-only, or a repair whose
  /// post was sent. An incomplete run is never reported as one.
  bool get complete =>
      outcome == watchRefreshOutcomeFull ||
      outcome == watchRefreshOutcomeAnswerOnly ||
      outcome == watchRefreshOutcomePostRepair;
}

/// Epoch ms of the local start of [date] ("yyyy-mm-dd"), in the
/// clock basis of [basis] (UTC iff [basis] is UTC — the
/// hc_coverage.dart `_dayStart` convention). Null when malformed.
int? _wearDayStartMs(String date, DateTime basis) {
  final parts = date.split('-');
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  return (basis.isUtc ? DateTime.utc(y, m, d) : DateTime(y, m, d))
      .millisecondsSinceEpoch;
}

/// PULL-BEFORE-SCORE GATE (founder data rule, Dec 9, 2026 — hard
/// requirement): a day's Daily Score may be carried only when the
/// phone-side record proves the score was computed AFTER a Health
/// Connect pull of that day. The proof is the provenance stamp
/// the local compute paths record in [DailyScoreMeta.pulledAtMs]
/// (the capture stamp in force at compute time — see
/// health_history_store.dart): the pull must exist, must not
/// postdate the computation, and must have landed on or after the
/// scored day's start (a pull from before the day began cannot
/// have pulled that day's data). Legacy scores (no meta, or a
/// meta with no pull stamp — including every hydrated/server
/// record, whose computation followed no local pull) fail the
/// gate: their score ships as null, never as a vouched number.
bool wearScoreProvenanceOk({
  required String date,
  required DailyScoreMeta? meta,
  required DateTime basis,
}) {
  if (meta == null) return false;
  final pull = meta.pulledAtMs;
  if (pull == null) return false;
  if (pull > meta.computedAt) return false;
  final start = _wearDayStartMs(date, basis);
  if (start != null && pull < start) return false;
  return true;
}

/// DAY-STATE derivation (payload schema v2) — pure, from
/// phone-side evidence only:
///
/// - PENDING: the day's inputs are still arriving or not yet
///   pulled. No completed pull covers the day (any score-relevant
///   coverage type unmarked), or — for a past day — its final
///   re-read has not landed (the hc_coverage PAST_DAY_FINAL rule:
///   a successful read at/after day end + 24 h), or today has data
///   but its score is not yet complete.
/// - FINAL_WITH_DATA: the day's pull is complete and the day has
///   data. For TODAY this requires the complete score to stand:
///   all three component subscores present behind a
///   provenance-proven score. That is exactly the provisionally
///   scored today case — a manual refresh after a real (forced)
///   pull, before day close: the refresh's score STANDS under
///   write-once (automatic paths never rewrite it), so once it is
///   complete it maps here; a partial provisional score (a
///   component still missing) stays PENDING. For a PAST day,
///   finality is the coverage closure above and data presence is
///   enough (a past day may legitimately hold data with no score
///   — e.g. too little baseline history).
/// - FINAL_NO_DATA: the pull is complete (past day: closed; today:
///   every score-relevant type marked by a pull that ran today)
///   and the day genuinely has nothing recorded — settled empty,
///   never to be rendered as still-waiting.
String deriveWearDayState({
  required String date,
  required DailyBiometrics? scoreRow,
  required bool hasGatedScore,
  required HeartDayDetail? dayDetail,
  Map<String, int>? coverageMarks,
  required DateTime now,
}) {
  final basis = now.toLocal();
  final today = tabsDayFormat(basis);
  final hasData = (scoreRow?.hasAnyValue ?? false) ||
      (dayDetail?.isDetail ?? false);
  if (date.compareTo(today) > 0) return wearDayStatePending;
  if (date.compareTo(today) < 0) {
    // Past day: the app's existing finalization semantics — the
    // coverage PAST_DAY_FINAL closure (hc_coverage.dart). The
    // heart detail's isFinal is heart-only evidence and does not
    // close the score's day on its own.
    final threshold = hcFinalThresholdMs(date, basis);
    final closed = threshold != null &&
        _scoreCoverageTypes
            .every((t) => (coverageMarks?[t] ?? -1) >= threshold);
    if (!closed) return wearDayStatePending;
    return hasData ? wearDayStateFinalData : wearDayStateFinalNoData;
  }
  // Today: coverage marks for today's date are only ever written
  // by pulls that ran today (capture windows end at the pull's
  // own today), so a full mark set IS today's completed pull.
  final pullComplete =
      _scoreCoverageTypes.every((t) => coverageMarks?[t] != null);
  if (!pullComplete) return wearDayStatePending;
  final completeScore = hasGatedScore &&
      scoreRow != null &&
      scoreRow.scoreSleep != null &&
      scoreRow.scoreHrv != null &&
      scoreRow.scoreRestingHr != null;
  if (completeScore) return wearDayStateFinalData;
  if (!hasData) return wearDayStateFinalNoData;
  return wearDayStatePending;
}

@immutable
class WearTodayPayload {
  final int v = 2;
  final String date;
  final int? score;
  final int? scoreComputedAtMs;
  final int? spikes;
  final int generatedAtMs;
  final int? generatedUtcOffsetMinutes;

  /// Schema v2 addition: [wearDayStatePending] /
  /// [wearDayStateFinalData] / [wearDayStateFinalNoData]. Every
  /// v1 key above is unchanged in name, type, and meaning.
  final String dayState;

  const WearTodayPayload({
    required this.date,
    required this.score,
    required this.scoreComputedAtMs,
    required this.spikes,
    required this.generatedAtMs,
    required this.dayState,
    this.generatedUtcOffsetMinutes,
  });

  Map<String, Object?> toJson() => {
    'v': v,
    'date': date,
    'score': score,
    'scoreComputedAtMs': scoreComputedAtMs,
    'spikes': spikes,
    'generatedAtMs': generatedAtMs,
    if (generatedUtcOffsetMinutes != null)
      'generatedUtcOffsetMinutes': generatedUtcOffsetMinutes,
    'dayState': dayState,
  };
}

/// [scoreRow], [scoreMeta], and [dayDetail] belong to the local date of [now].
/// [coverageMarks] is that day's per-type coverage map from
/// [HcCoverageStore] (type → last successful read ms), when the
/// caller could read it.
///
/// [seriesSpikes] is the FOUNDER-WATCH-SPIKES fallback (Dec 10,
/// 2026): the spike count derived from today's persisted day
/// series, consulted only when [dayDetail] carries no detail
/// verdict. No code path writes a detail bundle for the CURRENT
/// day (the Heart screen finalizes past days only; the backfill
/// walks past days only), so without the fallback today's spikes
/// shipped null on every push and the face always read "––".
/// A detail verdict's stored card always wins — it is the day's
/// examined verdict, computed from the same derivation at
/// finalize time.
///
/// [captureSpikes] is the HOTFIX wear-push-spikes third source
/// (Dec 10, 2026): today's spike count as stored on the history
/// row by the capture walk's spike-summary leg, which computes
/// it from the walk's own samples (computeDailyHrSpikeSummary —
/// the same ≥100 bpm / 5-minute segmentation the Heart card's
/// derivation runs). Consulted only when neither the detail
/// verdict nor the series supplied a count: the series store
/// can yield nothing on a device whose phone demonstrably holds
/// the day (a binding wedged under another account, a day file
/// the store will not serve), and the captured count is the
/// phone's own landed evidence for the day.
WearTodayPayload buildWearTodayPayload({
  required DailyBiometrics? scoreRow,
  DailyScoreMeta? scoreMeta,
  required HeartDayDetail? dayDetail,
  Map<String, int>? coverageMarks,
  int? seriesSpikes,
  int? captureSpikes,
  HeartAggregate? heart,
  required DateTime now,
}) {
  // Pull-before-score gate (founder data rule, Dec 9, 2026): an
  // unproven score ships as null WITH its stamp nulled — the
  // watch must never see a score/stamp pair the phone cannot
  // vouch was computed from that day's pull.
  // A legacy < 2-leg row is unscored (Daily Score minimum legs).
  final rawScore =
      scoreRow?.hasMinimumScore == true ? scoreRow!.dailyScore : null;
  final proven = rawScore != null &&
      wearScoreProvenanceOk(
        date: scoreRow!.date,
        meta: scoreMeta,
        basis: now,
      );
  final score = proven ? rawScore : null;
  final date = tabsDayFormat(now.toLocal());
  // A detail verdict's card is the examined count; anything else
  // (no bundle, or a summary-only verdict, which carries no
  // spikes card) falls back to the series-derived count, then
  // the capture walk's stored count. A summary-only verdict's
  // numeric placeholder is NOT examined evidence and must never
  // become a real zero on the watch.
  final validDetail = dayDetail != null && dayDetail.dateStr == date && dayDetail.isDetail;
  // Fail closed: when today's coverage trails the clock, no source's
  // count is today's total.
  final partial = heart != null && heart.isPartialAt(now);
  final spikes = partial
      ? null
      : validDetail
          ? dayDetail.spikesCard.spikeCount
          : (seriesSpikes ?? captureSpikes);
  return WearTodayPayload(
    date: date,
    score: score,
    scoreComputedAtMs: proven ? scoreMeta?.computedAt : null,
    spikes: spikes,
    generatedAtMs: now.millisecondsSinceEpoch,
    generatedUtcOffsetMinutes: now.toLocal().timeZoneOffset.inMinutes,
    dayState: deriveWearDayState(
      date: date,
      scoreRow: scoreRow,
      hasGatedScore: proven,
      dayDetail: dayDetail,
      coverageMarks: coverageMarks,
      now: now,
    ),
  );
}

class WearCompanionSync {
  static const _channel = MethodChannel(
    'com.notel.notel.playground.flutter/wear',
  );

  static final instance = WearCompanionSync(
    HealthHistoryStore.instance,
    HeartDayDetailStore.instance,
    SessionStore(),
  );

  final HealthHistoryStore _historyStore;
  final HeartDayDetailStore _detailStore;
  final SessionStore _sessionStore;
  final DateTime Function() _now;
  final HcCoverageStore? _coverageStoreOverride;
  final HeartDaySeriesStore? _seriesStoreOverride;

  WearCompanionSync(
    this._historyStore,
    this._detailStore,
    this._sessionStore, [
    this._now = DateTime.now,
    this._coverageStoreOverride,
    this._seriesStoreOverride,
  ]);

  HcCoverageStore get _coverage =>
      _coverageStoreOverride ?? HcCoverageStore.instance;

  HeartDaySeriesStore get _seriesStore =>
      _seriesStoreOverride ?? HeartDaySeriesStore.instance;

  Future<void> pushToday() async {
    await _pushToday();
  }

  /// [pushToday]'s body. Returns the landed payload's generation
  /// stamp (`generatedAtMs`) when the put succeeded, else null —
  /// the watch-refresh ack carries it as `payloadStampMs`. Never
  /// throws.
  Future<int?> _pushToday() async {
    // HOTFIX wear-push-spikes (Dec 10, 2026): every push records
    // its outcome (the wearPushOutcome* codes) on the history
    // store's diagnostics, in the finally below — including the
    // branches that send nothing. Before this record existed,
    // every failure path in this method was silent by design,
    // and a founder-visible defect (the watch reading "Spikes
    // ––" while the phone held the day) could not be convicted
    // from the device.
    var outcome = wearPushOutcomeNoData;
    int? outcomeSpikes;
    // HOTFIX wear-push-spikes-regression (Dec 11, 2026): the
    // no-regression floor update, set only when a payload
    // carrying a count actually lands (below) and passed to
    // the outcome record in the finally.
    String? sentFloorDate;
    int? sentFloorSpikes;
    try {
      final now = _now().toLocal();
      final date = tabsDayFormat(now);
      final email = await _currentEmail();
      if (email == null || email.isEmpty) {
        // The session email is unreadable (the cold-start push
        // can fire before the session restore lands): a push
        // that cannot establish whose data it would send SKIPS
        // the send entirely. The shipped behavior sent a fresh
        // all-null payload anyway, overwriting the watch's last
        // good payload and resetting its freshness clock with
        // empties. Skipping leaves the watch its previous
        // payload, which stales honestly; the next trigger
        // (the app-open capture settling, a resume, the
        // background run) sends the real one.
        outcome = wearPushOutcomeNoneSession;
        return null;
      }
      DailyBiometrics? scoreRow;
      DailyScoreMeta? scoreMeta;
      HeartDayDetail? dayDetail;
      Map<String, int>? coverageMarks;
      int? seriesSpikes;
      String? seriesBlockedBy;
      int? captureSpikes;
      dayDetail = await _detailStore.readDay(date, forOwner: email);
      // FOUNDER-WATCH-SPIKES fallback (Dec 10, 2026): when no
      // detail bundle exists for today, derive the spike count
      // from the persisted day series instead (see
      // _todaySeriesSpikes). A detail verdict needs no fallback
      // — its stored card is the examined count.
      final series = await _todaySeriesSpikes(date, email);
      if (dayDetail == null || !dayDetail.isDetail) {
        seriesSpikes = series.count;
        seriesBlockedBy = series.blockedBy;
      }
      final saved = series.series;
      final heart = saved == null
          ? null
          : HeartAggregate.of(saved, dateStr: date, now: now);
      final row = await _historyStore.readDay(date);
      if (_historyStore.ownerEmail == email) {
        scoreRow = row;
        scoreMeta = _historyStore.scoreMetaFor(date);
        // HOTFIX third source: the capture walk's stored count
        // for today, under the same owner check as the score —
        // the phone's landed capture evidence for the day when
        // both heart stores yielded nothing.
        // The history row carries no coverage, so it counts only
        // alongside a series that proves today is current.
        captureSpikes = heart == null || heart.partial
            ? null
            : row?.spikeCount;
      }
      // Day-state evidence (schema v2): today's per-type
      // coverage marks, read only when the coverage store is
      // bound to this same account — a foreign or unowned
      // snapshot must never settle the day. An unwarmed store
      // yields an empty snapshot, which honestly reads as
      // "not yet pulled" (PENDING).
      if (_coverage.ownerEmail == email) {
        coverageMarks = _coverage.marks[date];
      }
      if (await _currentEmail() != email) {
        // The session changed under the push: nothing this push
        // gathered may land on the watch.
        outcome = wearPushOutcomeNoneSession;
        return null;
      }
      final payload = buildWearTodayPayload(
        scoreRow: scoreRow,
        scoreMeta: scoreMeta,
        dayDetail: dayDetail,
        coverageMarks: coverageMarks,
        seriesSpikes: seriesSpikes,
        captureSpikes: captureSpikes,
        heart: heart,
        now: now,
      );
      if (payload.spikes != null) {
        outcome = (dayDetail != null && dayDetail.dateStr == date && dayDetail.isDetail)
            ? wearPushOutcomeDetail
            : (seriesSpikes != null
                ? wearPushOutcomeSeries
                : wearPushOutcomeCapture);
        outcomeSpikes = payload.spikes;
      } else {
        outcome = seriesBlockedBy ??
            ((heart?.partial ?? row?.spikeCount != null)
                ? wearPushOutcomeNonePartial
                : wearPushOutcomeNoData);
      }
      if (payload.spikes == null) {
        // HOTFIX wear-push-spikes-regression (Dec 11, 2026):
        // the no-regression floor. Every source yielded nothing
        // for today — but if the last payload SENT for this same
        // date carried a count, sending this one would erase
        // that count on the watch: each put replaces the watch's
        // stored item whole, spikes key and all (the bridge's
        // absent-key rule). That is the Dec 11 founder defect: a
        // background push built null in its own isolate hours
        // after the foreground's counted send and wiped the
        // face. The send is SKIPPED whole (the none-session
        // precedent — the watch keeps its last good payload and
        // stales honestly) and the branch records its own
        // outcome. A counted send for the date proceeds normally
        // and re-floors; a new date starts with no floor.
        final floor = _historyStore.wearPushSentFloor;
        if (floor != null && floor.date == date) {
          outcome = wearPushOutcomeNoneRegression;
          outcomeSpikes = null;
          return null;
        }
      }
      try {
        await _channel.invokeMethod<void>('putToday', jsonEncode(payload));
      } catch (_) {
        // The bridge put failed: nothing landed on the watch.
        // The swallow stays (a push must never crash the app);
        // the outcome record below is what makes it visible.
        outcome = wearPushOutcomePutFailed;
        outcomeSpikes = null;
        rethrow;
      }
      if (payload.spikes != null) {
        // The counted send landed: it becomes the date's floor.
        sentFloorDate = date;
        sentFloorSpikes = payload.spikes;
      }
      return payload.generatedAtMs;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Wear companion sync failed (${error.runtimeType})');
      }
      return null;
    } finally {
      try {
        await _historyStore.recordWearPushOutcome(
          outcomeCode: outcome,
          spikeCount: outcomeSpikes,
          atMs: _now().millisecondsSinceEpoch,
          sentDate: sentFloorDate,
          sentSpikes: sentFloorSpikes,
        );
      } catch (_) {
        // The record is best-effort; it never fails the push.
      }
    }
  }

  /// FOUNDER-WATCH-SPIKES fallback (Dec 10, 2026): the spike
  /// count for [date] derived from the day-series store's
  /// persisted series — the series the Heart screen persists on
  /// every landed load, including today's. The derivation is the
  /// bundle writer's own: [HeartDayDetail.fromSamples] stores
  /// `HeartDayData.fromSamples(samples).spikesCard`, and this
  /// reads the same value from the same samples, so the fallback
  /// count is exactly the count a bundle computed from this
  /// series would carry.
  ///
  /// Owner discipline matches the detail store's: the series
  /// store is first warmed OWNER-BOUND with the session account
  /// (its B3 rule wipes a foreign account's files, never serves
  /// them), and the count is read only when the store stands
  /// bound to that same account. Any failure — no series, a
  /// wedged store — yields null: the face keeps its honest "––"
  /// rather than a count the phone cannot vouch for.
  ///
  /// HOTFIX wear-push-spikes (Dec 10, 2026): the warm above is a
  /// no-op once the store stands warmed, so a store warmed
  /// earlier in the process under a DIFFERENT account's context
  /// (an early warm before the session settled, an account
  /// switch) stood bound to that account for the life of the
  /// process and this read yielded null forever — even for a
  /// series this same process's Heart screen had just persisted.
  /// The binding is now RE-DECIDED against the session account
  /// through the store's own B3 API ([HeartDaySeriesStore
  /// .clearIfOwnerMismatch]): foreign data is wiped, never
  /// served, and the binding heals, so the next capture or Heart
  /// load re-persists under the session account and later pushes
  /// read it. The branch that blocked the read is reported back
  /// (`blockedBy`) for the push outcome record: `none-owner`
  /// when the binding had to be re-decided, `none-unserved`
  /// when the store claims the day (index or memory) but does
  /// not serve it (a day file stamped for another account is
  /// deleted on read, per B3).
  Future<({int? count, String? blockedBy, HeartDaySeries? series})>
      _todaySeriesSpikes(String date, String email) async {
    try {
      await _seriesStore.warmFromDisk(currentEmail: email);
      String? blockedBy;
      if (_seriesStore.ownerEmail != email) {
        await _seriesStore.clearIfOwnerMismatch(email);
        blockedBy = wearPushOutcomeNoneOwner;
      }
      if (_seriesStore.ownerEmail != email) {
        return (count: null, blockedBy: blockedBy, series: null);
      }
      final claimed = _seriesStore.hasDay(date);
      final series = await _seriesStore.readDay(date);
      if (series == null) {
        return (
          count: null,
          series: null,
          blockedBy: blockedBy ??
              (claimed ? wearPushOutcomeNoneUnserved : null),
        );
      }
      return (
        count: HeartDayData.fromSamples(series.samples).spikesCard.spikeCount,
        blockedBy: null,
        series: series,
      );
    } catch (_) {
      return (count: null, blockedBy: null, series: null);
    }
  }

  /// Background-isolate push (WATCH V2, WS1): the entry the
  /// daily-score background dispatcher piggybacks after a run
  /// settles. The background isolate starts with FRESH store
  /// instances, so — mirroring the background runner's warming
  /// discipline — every store [pushToday] reads is first warmed
  /// OWNER-BOUND in this isolate: the history store (score +
  /// score meta), the heart day detail store (today's spikes —
  /// its readDay serves from disk, but the warm binds the owner
  /// so the in-memory path is account-checked too), the day
  /// series store (the FOUNDER-WATCH-SPIKES fallback source),
  /// and the coverage store (the day-state marks). Each warm is
  /// individually guarded, and [pushToday]'s own failure
  /// isolation is preserved untouched: a channel error in the
  /// background engine is swallowed exactly as in the foreground,
  /// and nothing here ever throws or surfaces a user-facing error.
  Future<void> pushTodayFromBackground() async {
    try {
      final email = await _currentEmail();
      if (email != null && email.isNotEmpty) {
        await _warmOwnerBound(email);
      }
    } catch (_) {}
    await pushToday();
  }

  /// The owner-bound warms [pushTodayFromBackground] runs (shared
  /// with [answerWatchRefresh]): each individually guarded.
  Future<void> _warmOwnerBound(String email) async {
    try {
      await _historyStore.warmFromDisk(currentEmail: email);
    } catch (_) {}
    try {
      await _detailStore.warmFromDisk(currentEmail: email);
    } catch (_) {}
    try {
      await _seriesStore.warmFromDisk(currentEmail: email);
    } catch (_) {}
    try {
      await _coverage.warmFromDisk(currentEmail: email);
    } catch (_) {}
  }

  /// WATCH-INITIATED REFRESH (DESIGN.md §2.1, Dec 11, 2026; §5
  /// amendment, Dec 11, 11:47 PM CST): answers one watch ask, in
  /// the background isolate the WorkManager one-off run starts
  /// (routed by the dispatcher's [watchRefreshTaskName] branch).
  /// Sits beside [pushTodayFromBackground] and inherits its
  /// discipline:
  ///
  /// 1. VALIDATE the ask ([WatchRefreshAsk.fromInputData]) —
  ///    invalid → [watchRefreshOutcomeIgnored]: no run, no push,
  ///    no ack, no record.
  /// 2. OWNER/SESSION: no session email → answer nothing, record
  ///    [wearPushOutcomeNoneSession]; warm every store the push
  ///    reads OWNER-BOUND (the pushTodayFromBackground warms);
  ///    the history store bound to another account → answer
  ///    nothing, record [wearPushOutcomeNoneOwner]. A watch ask
  ///    can never make the phone compute or send under the wrong
  ///    account.
  /// 3. FLOOR ([decideWatchRefreshPath]) from the store's
  ///    last-capture stamp and the last recorded post.
  /// 4. FULL: [runCapture] — the existing capture-then-score path
  ///    (production: the background runner). A capture that did not
  ///    run answers nothing ([watchRefreshOutcomeCaptureFailed]).
  ///    Then await the exact POST receipt returned by that capture.
  ///    A failed or absent post makes the run
  ///    [watchRefreshOutcomeIncompletePost], never a plain success.
  ///    ANSWER-ONLY: no capture, no post. POST-REPAIR: the post
  ///    alone, no capture re-run.
  /// 5. PUSH ([pushToday], from the stores as they now stand) and
  ///    ACK on [watchRefreshAckPath] to the asking node:
  ///    `{v: 1, date, ranCapture, payloadStampMs}` (the stamp is
  ///    null when the push sent nothing — its own outcome record
  ///    names why).
  /// 6. RECORD the run under the `watchRefresh` diagnostics key.
  ///
  /// Every leg is guarded: this never throws, and nothing here
  /// surfaces a user-facing error.
  Future<WatchRefreshResult> answerWatchRefresh({
    required Map<String, dynamic>? inputData,
    required Future<({bool ran, Future<bool>? post})> Function() runCapture,
    Future<bool> Function({HealthCaptureCompletion? repair})? postBiometrics,
  }) async {
    const ignored = WatchRefreshResult(outcome: watchRefreshOutcomeIgnored);
    if (WatchRefreshAsk.fromInputData(inputData, _now()) == null) return ignored;
    try {
      return await withHealthCaptureClaim(() async {
        final ask = WatchRefreshAsk.fromInputData(inputData, _now());
        if (ask == null) return ignored;
        return _answerClaimed(
          ask,
          runCapture,
          postBiometrics ?? DailyBiometricsSync.instance.syncAfterCapture,
        );
      });
    } catch (_) {
      return const WatchRefreshResult(outcome: watchRefreshOutcomeCaptureFailed);
    }
  }

  Future<WatchRefreshResult> _answerClaimed(
    WatchRefreshAsk ask,
    Future<({bool ran, Future<bool>? post})> Function() runCapture,
    Future<bool> Function({HealthCaptureCompletion? repair}) repairPost,
  ) async {
    WatchRefreshResult? result;
    var captureCode = watchRefreshCaptureSkipped;
    var postCode = watchRefreshPostNotRun;
    HealthCaptureCompletion? repair;
    HealthHistoryStoreStamp? repairOwner;
    try {
      final email = await _currentEmail();
      if (email == null || email.isEmpty) {
        return result =
            const WatchRefreshResult(outcome: wearPushOutcomeNoneSession);
      }
      await _warmOwnerBound(email);
      if (_historyStore.ownerEmail != email ||
          _historyStore.warmLoadedUnownedData) {
        // The warm could not bind the store to this account (an
        // unreadable blob, an unowned populated blob): nothing may
        // be captured, posted, or pushed under an unproven owner.
        return result =
            const WatchRefreshResult(outcome: wearPushOutcomeNoneOwner);
      }

      final owner = _historyStore.ownerStamp;
      await _historyStore.refreshFromDiskIfChanged();
      final completion = await _historyStore.readCaptureCompletion();
      if (!_historyStore.stampIsCurrent(owner)) {
        return result =
            const WatchRefreshResult(outcome: wearPushOutcomeNoneOwner);
      }
      final path = decideWatchRefreshPath(
        completion: completion,
        now: _now(),
      );

      String outcome;
      switch (path) {
        case WatchRefreshPath.full:
          captureCode = watchRefreshCaptureFailed;
          final capture = await runCapture();
          if (!capture.ran) {
            return result = const WatchRefreshResult(
                outcome: watchRefreshOutcomeCaptureFailed);
          }
          captureCode = watchRefreshCaptureRan;
          postCode = await _namedPost(() async => await capture.post ?? false);
          outcome = postCode == watchRefreshPostSent
              ? watchRefreshOutcomeFull
              : watchRefreshOutcomeIncompletePost;
        case WatchRefreshPath.answerOnly:
          outcome = watchRefreshOutcomeAnswerOnly;
        case WatchRefreshPath.postRepair:
          repair = completion!;
          repairOwner = owner;
          postCode = await _namedPost(() => repairPost(repair: repair));
          outcome = postCode == watchRefreshPostSent
              ? watchRefreshOutcomePostRepair
              : watchRefreshOutcomeIncompleteRepair;
      }

      final ranCapture = captureCode == watchRefreshCaptureRan;
      String? currentEmail;
      try {
        currentEmail = await _currentEmail();
      } catch (_) {}
      if (currentEmail != email) {
        // The session changed under the run: nothing it gathered
        // may land on the watch (the push re-checks too).
        return result = WatchRefreshResult(
          outcome: wearPushOutcomeNoneSession,
          ranCapture: ranCapture,
          postCode: postCode,
        );
      }
      final stamp = await _pushToday();
      final acked = await _sendAck(ask, ranCapture: ranCapture, stamp: stamp);
      return result = WatchRefreshResult(
        outcome: outcome,
        ranCapture: ranCapture,
        postCode: postCode,
        acked: acked,
      );
    } catch (_) {
      return result = WatchRefreshResult(
        outcome: watchRefreshOutcomeCaptureFailed,
        ranCapture: captureCode == watchRefreshCaptureRan,
        postCode: postCode,
      );
    } finally {
      final recorded = result;
      if (recorded != null) {
        try {
          final currentRepair =
              repairOwner != null && _historyStore.stampIsCurrent(repairOwner)
                  ? repair
                  : null;
          await _historyStore.recordWatchRefreshOutcome(
            outcomeCode: recorded.outcome,
            captureCode: captureCode,
            postCode: recorded.postCode,
            captureAtMs: currentRepair?.completedAtMs,
            repair: currentRepair,
            atMs: _now().millisecondsSinceEpoch,
          );
        } catch (_) {
          // The record is best-effort; it never fails the run.
        }
      }
    }
  }

  /// The named post step: awaits [post], maps its bool (or a
  /// throw) to [watchRefreshPostSent] / [watchRefreshPostFailed].
  Future<String> _namedPost(Future<bool> Function() post) async {
    try {
      return await post() ? watchRefreshPostSent : watchRefreshPostFailed;
    } catch (_) {
      return watchRefreshPostFailed;
    }
  }

  /// Sends the ack to the asking node through the wear bridge's
  /// `sendWatchMessage` (MessageClient). True when Play services
  /// accepted the message — nothing more. Never throws.
  Future<bool> _sendAck(
    WatchRefreshAsk ask, {
    required bool ranCapture,
    required int? stamp,
  }) async {
    try {
      final sent = await _channel.invokeMethod<bool>('sendWatchMessage', {
        'nodeId': ask.sourceNodeId,
        'path': watchRefreshAckPath,
        'payload': jsonEncode({
          'v': 1,
          'date': ask.date,
          'ranCapture': ranCapture,
          'payloadStampMs': stamp,
        }),
      });
      return sent == true;
    } catch (_) {
      return false;
    }
  }

  Future<void>? _noteDrain;

  Future<void> drainPendingWatchNotes(TabsBackend backend) {
    return _noteDrain ??= _drainWatchNotes(backend).whenComplete(() {
      _noteDrain = null;
    });
  }

  Future<void> _drainWatchNotes(TabsBackend backend) async {
    try {
      final pending = await _channel.invokeListMethod<String>(
        'pendingWatchNotes',
      );
      if (pending == null || pending.isEmpty) return;
      final owner = await backend.readEmail();
      final normalizedOwner = LogEntryOutbox.normalizeEmail(owner);
      if (normalizedOwner == null) return;
      final cached = QuickLogCache.instance.snapshot;
      final categories =
          await backend.fetchLogCategoriesOrNull() ??
          (cached.ownerEmail == normalizedOwner ? cached.categories : const []);
      final category =
          categories
              .where((c) => c.name.trim().toLowerCase() == 'general')
              .firstOrNull ??
          categories.firstOrNull;
      if (category == null) return;
      final outbox = LogEntryOutbox.instance;
      for (final raw in pending) {
        final note = jsonDecode(raw) as Map<String, dynamic>;
        if (await backend.readEmail() != owner) break;
        final text = note['text'] as String;
        final entry = QuickLogEntry(
          id: note['id'] as String,
          categoryId: category.id,
          body: text,
          chips: '',
          manualText: text,
          timestamp: note['spokenAtMs'] as int,
        );
        if (!await outbox.stage(
          entry,
          ownerEmail: owner,
          serverKnown: false,
          fromWatch: true,
        )) {
          break;
        }
        final completed = await _channel.invokeMethod<bool>(
          'completeWatchNote',
          entry.id,
        );
        if (completed != true) break;
      }
      unawaited(outbox.flush(backend));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Watch note drain failed (${error.runtimeType})');
      }
    }
  }

  Future<String?> _currentEmail() async =>
      (await _sessionStore.readEmail())?.trim().toLowerCase();
}
