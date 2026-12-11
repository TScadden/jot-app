import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'hc_coverage.dart';
import 'hc_coverage_store.dart';
import 'health_history_store.dart';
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
const String wearPushOutcomeNoData = 'none-nodata';
const String wearPushOutcomeNoneRegression = 'none-regression';
const String wearPushOutcomePutFailed = 'put-failed';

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
  required DateTime now,
}) {
  // Pull-before-score gate (founder data rule, Dec 9, 2026): an
  // unproven score ships as null WITH its stamp nulled — the
  // watch must never see a score/stamp pair the phone cannot
  // vouch was computed from that day's pull.
  final rawScore = scoreRow?.dailyScore;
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
  // to the capture walk's stored count, and then to whatever
  // the bundle holds (the summary-only zero default) exactly as
  // before the fallback existed.
  final spikes = (dayDetail != null && dayDetail.isDetail)
      ? dayDetail.spikesCard.spikeCount
      : (seriesSpikes ??
          captureSpikes ??
          dayDetail?.spikesCard.spikeCount);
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
        return;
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
      if (dayDetail == null || !dayDetail.isDetail) {
        final series = await _todaySeriesSpikes(date, email);
        seriesSpikes = series.count;
        seriesBlockedBy = series.blockedBy;
      }
      final row = await _historyStore.readDay(date);
      if (_historyStore.ownerEmail == email) {
        scoreRow = row;
        scoreMeta = _historyStore.scoreMetaFor(date);
        // HOTFIX third source: the capture walk's stored count
        // for today, under the same owner check as the score —
        // the phone's landed capture evidence for the day when
        // both heart stores yielded nothing.
        captureSpikes = row?.spikeCount;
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
        return;
      }
      final payload = buildWearTodayPayload(
        scoreRow: scoreRow,
        scoreMeta: scoreMeta,
        dayDetail: dayDetail,
        coverageMarks: coverageMarks,
        seriesSpikes: seriesSpikes,
        captureSpikes: captureSpikes,
        now: now,
      );
      if (payload.spikes != null) {
        outcome = (dayDetail != null && dayDetail.isDetail)
            ? wearPushOutcomeDetail
            : (seriesSpikes != null
                ? wearPushOutcomeSeries
                : wearPushOutcomeCapture);
        outcomeSpikes = payload.spikes;
      } else {
        outcome = seriesBlockedBy ?? wearPushOutcomeNoData;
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
          return;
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
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Wear companion sync failed (${error.runtimeType})');
      }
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
  Future<({int? count, String? blockedBy})> _todaySeriesSpikes(
      String date, String email) async {
    try {
      await _seriesStore.warmFromDisk(currentEmail: email);
      String? blockedBy;
      if (_seriesStore.ownerEmail != email) {
        await _seriesStore.clearIfOwnerMismatch(email);
        blockedBy = wearPushOutcomeNoneOwner;
      }
      if (_seriesStore.ownerEmail != email) {
        return (count: null, blockedBy: blockedBy);
      }
      final claimed = _seriesStore.hasDay(date);
      final series = await _seriesStore.readDay(date);
      if (series == null) {
        return (
          count: null,
          blockedBy: blockedBy ??
              (claimed ? wearPushOutcomeNoneUnserved : null),
        );
      }
      return (
        count: HeartDayData.fromSamples(series.samples).spikesCard.spikeCount,
        blockedBy: null,
      );
    } catch (_) {
      return (count: null, blockedBy: null);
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
    } catch (_) {}
    await pushToday();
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
