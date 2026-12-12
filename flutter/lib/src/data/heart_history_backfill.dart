import 'health_connect_service.dart';
import 'health_data.dart';
import 'health_history_store.dart';
import 'heart_data.dart';
import 'heart_day_detail_store.dart';
import 'heart_day_series_store.dart';

/// Heart History Cache package (Dec 6, 2026) — the backfill
/// that walks past days lacking a finalized detail verdict
/// and fills them, oldest gap first, so a past day the user
/// has never opened still loads instantly the first time
/// they do (ACCEPTANCE C).
///
/// A day is a GAP when it has no verdict in
/// [HeartDayDetailStore] and no COMPLETE raw series in
/// [HeartDaySeriesStore] (ACCEPTANCE C1).
///
/// Past-Day Heart Read Truncation Fix (Dec 7, 2026): the
/// gap definition is no FINAL verdict (truncation-fix
/// ACCEPTANCE C2/D1) — a refillable detail verdict (its
/// source read was stopped early by its budget) is a gap
/// like any other, and the fill below is a COMPLETION
/// read, so the verdict it writes is the day's examined
/// truth rather than another reader-chosen subset. A stored heart
/// summary row does NOT close a gap — the founder's Dec 5
/// day (summary facts present, detail never landed) is the
/// shape this walk exists to heal — it only serves as the
/// finalize evidence for an empty landing below. Each fill
/// is ONE full chunked read of the day (the existing reader,
/// its own bounds), merged over any local raw series,
/// finalized under the same discipline as the Heart
/// screen's terminal load (ACCEPTANCE B1):
///
/// - any samples landed (clean or partial) → a detail
///   verdict computed from the merged series, with the
///   partial flag set when the read was partial;
/// - a clean read landing nothing → a summary-only verdict
///   (an examined-empty day);
/// - a partial read landing nothing, WITH a stored summary
///   behind the day → a summary-only verdict carrying the
///   partial flag (the summary stands as the day's truth);
/// - a partial read landing nothing, with no summary behind
///   the day → NOT a verdict (its unread windows may hold
///   the day's data); the day stays a gap for a later run;
/// - a hard-failed read STOPS the run: the failure would
///   repeat for every remaining day, and a failure is never
///   recorded as a verdict.
///
/// Bounded and resumable by construction: at most
/// [maxDaysPerRun] fills per run, and the verdicts
/// themselves are the resume state — a filled day is skipped
/// by every later run, so repeated runs on the capture
/// cadence converge with no bookkeeping files.
class HeartHistoryBackfill {
  HeartHistoryBackfill({
    required HealthConnectService hc,
    required HeartDayDetailStore detailStore,
    required HeartDaySeriesStore seriesStore,
    required HealthHistoryStore historyStore,
    DateTime Function()? now,
  }) : this._(hc, detailStore, seriesStore, historyStore, now ?? DateTime.now);

  const HeartHistoryBackfill._(
    this._hc,
    this._detailStore,
    this._seriesStore,
    this._historyStore,
    this._now,
  );

  final HealthConnectService _hc;
  final HeartDayDetailStore _detailStore;
  final HeartDaySeriesStore _seriesStore;
  final HealthHistoryStore _historyStore;
  final DateTime Function() _now;

  /// The per-run fill bound (ACCEPTANCE C2).
  static const int maxDaysPerRun = 7;

  static String _fmtDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Fills up to [maxDays] gap days, oldest first. Returns
  /// the number of days finalized by this run. Never throws:
  /// a backfill failure must never fail its caller (it runs
  /// as a fire-and-forget capture tail leg).
  Future<int> fillMissing({int maxDays = maxDaysPerRun}) async {
    var filled = 0;
    try {
      final now = _now();
      final today = DateTime(now.year, now.month, now.day);
      for (
        var back = HeartDayDetailStore.retentionDays;
        back >= 1 && filled < maxDays;
        back--
      ) {
        // Calendar construction, never epoch stepping
        // (ruling book §6).
        final day = DateTime(today.year, today.month, today.day - back);
        final dateStr = _fmtDate(day);
        // Gap test (cache ACCEPTANCE C1 as amended by the
        // truncation fix, Dec 7, 2026, ACCEPTANCE D1): a
        // day is a gap when it has no FINAL verdict — none
        // at all, or a refillable detail whose source read
        // was stopped early. The verdict probe mirrors the
        // series probe's proven-IO discipline below:
        // memory first, disk only when the store is warmed
        // and the date is index-known.
        HeartDayDetail? verdict = _detailStore.peekDay(dateStr);
        if (verdict == null &&
            _detailStore.isWarmed &&
            _detailStore.hasVerdict(dateStr)) {
          try {
            verdict = await _detailStore.readDay(dateStr);
          } catch (_) {
            verdict = null;
          }
        }
        if (verdict != null && verdict.isFinal) continue;
        // The series probe reads MEMORY first, then disk —
        // but only on proven IO (the store is warmed and the
        // date is index-known), the Heart screen resolution's
        // own discipline: a disk-resident complete series
        // closes the gap without a read, and a disk-resident
        // partial series joins the merge below, so a fill can
        // never finalize a bundle missing samples the device
        // already holds (Vera C1 discharge, Dec 6, 2026).
        HeartDaySeries? series = _seriesStore.peekDay(dateStr);
        if (series == null &&
            _seriesStore.isWarmed &&
            _seriesStore.hasDay(dateStr)) {
          try {
            series = await _seriesStore.readDay(dateStr);
          } catch (_) {
            series = null;
          }
        }
        if (series != null && series.complete) continue;
        HcReadOutcome<List<HrSample>> outcome;
        try {
          // A fill is a COMPLETION read (truncation fix
          // ACCEPTANCE B1/D1): every window is attempted,
          // however long the day takes — a budget-cut fill
          // is the very defect this package repairs.
          outcome = await _hc.readHrDayChunked(
              day: day, runToCompletion: true);
        } catch (_) {
          break; // a thrown read is a hard failure: stop.
        }
        if (outcome.errorCode != null) break;
        final partial =
            outcome.partialCode != null || (outcome.windowsMissing ?? 0) > 0;
        // Merge over the day's local series, per timestamp,
        // the read winning — the screen terminal apply's own
        // merge discipline.
        final byTime = <int, HrSample>{
          if (series != null)
            for (final s in series.samples) s.timeMs: s,
          for (final s in outcome.value) s.timeMs: s,
        };
        final merged = byTime.values.toList()
          ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
        // VERA-HEART2 (Dec 9, 2026): a merged series carrying
        // no VALID sample (every bpm 0 — a failed read by the
        // zero rule) never earns a verdict of either kind,
        // exactly like the screen's zeroOnly discipline: the
        // day stays a gap and a later run retries it, instead
        // of a final bundle of zeros (or a clean-empty
        // summaryOnly the zeros never earned) freezing it.
        final zeroOnly =
            merged.isNotEmpty && validHrSamples(merged).isEmpty;
        if (merged.isNotEmpty && !zeroOnly) {
          await _detailStore.writeDetail(
            HeartDayDetail.fromSamples(
              dateStr: dateStr,
              samples: merged,
              partial: partial,
              readComplete: outcome.attemptedWholeRange,
            ),
            ownerEmail: _historyStore.ownerEmail,
          );
          filled++;
        } else if (!partial && !zeroOnly &&
            !(verdict != null && verdict.needsRefill)) {
          // Diagnosis 2 (Dec 7, 2026): the second condition
          // is the screen finalize's own guard — an empty
          // fill never replaces a refillable DETAIL verdict
          // with a summaryOnly. The summaryOnly would
          // discard the stored bundle and is final by rule,
          // ending the repair for a day this fill did not
          // examine. The day stays a gap and a later run
          // retries it.
          // Clean-empty only (an examined-empty day): the
          // summary-only verdict (ACCEPTANCE B1).
          // VERA-HEART2 (Dec 9, 2026): a PARTIAL-empty fill
          // records nothing even when a summary row stands
          // behind the day — under the corrected finality a
          // partial summaryOnly would be final by the old
          // seed rule's exception and freeze the gap; the
          // day stays refillable and a later run retries it.
          await _detailStore.writeDetail(
            HeartDayDetail.summaryOnly(
              dateStr: dateStr,
              partial: partial,
              readComplete: outcome.attemptedWholeRange,
            ),
            ownerEmail: _historyStore.ownerEmail,
          );
          filled++;
        }
        // A partial-empty fill with nothing behind the day
        // records nothing (ACCEPTANCE B1) — the day stays a
        // gap and a later run retries it.
      }
    } catch (_) {
      // Best-effort by design: the fills that landed stand,
      // the rest stay gaps for the next run.
    }
    return filled;
  }
}
