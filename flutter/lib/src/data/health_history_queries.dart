import 'dart:async';

import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

/// R70 WS2 — the ONE union helper every historical reader goes
/// through. Local-first: a requested day range is served as
///
///   store range ∪ fresh Health Connect range reads
///
/// per field, with FRESH HC winning for the days it covers (HC is
/// the source of truth inside its retention window) and the store
/// filling everything older / everything HC no longer holds. Any
/// HC data fetched here is `mergeRefresh`ed into the store BEFORE
/// returning, so no reader can bypass the store's growth — every
/// read deepens the well.
///
/// Founder rules, enforced on the HC side exactly as the readers
/// they replace did it (see `health_data.dart`):
/// - a biometric 0 is a failed read: resting HR / sleep / deep /
///   calories / HRV values ≤ 0 never enter the returned maps and
///   never reach the store (the store re-applies the same rule on
///   merge). A spike count of 0 is REAL data and is kept.
/// - genuinely-absent dates stay absent — maps hold only real
///   values, never zero-filled placeholders.
///
/// Failure handling: the HC service fails closed (empty / null)
/// and each read's outcome object carries that read's OWN failure
/// or partial signal (Phase 2 §1 — `HcReadOutcome`); a PARTIAL read
/// (some chunks missing, real rows returned) is reported in
/// [HistoryUnion.partialMetrics] — never as a failure. Each loader
/// claims its signals from its own read's outcome object, so a
/// failed metric is reported in [HistoryUnion.failedMetrics] —
/// callers that must not mistake an outage for emptiness (the Key
/// Metrics CSV export, Vera F5) check it; everyone else just gets
/// the honest store-backed remainder. Attribution no longer rides
/// on the service's legacy slot fields at all: two concurrent
/// unions sharing one service instance cannot cross-talk, by
/// construction.
///
/// HC fetch depth is capped at [maxHealthConnectFetchDays]: HC
/// retention is a few weeks, so for a deeper request (a report's
/// 180 days is the deepest real one; Key Metrics "All Time" asks
/// for years) the store is the only possible source beyond the cap
/// and a giant bridge scan would buy nothing.
///
/// PACKAGE UNION (Dec 9, 2026) — the HC leg is coverage-bounded.
/// A finalized past day (a clean capture read landed >= 24 h after
/// its end, hc_coverage.dart) never changes: when the store holds
/// its row, the union serves it from the store alone and never asks
/// Health Connect for it again. Only DUE days (not final for the
/// metric's coverage type, or with no store row at all) are
/// requested, each read is bounded to the span reaching the oldest
/// due day, and returned rows are filtered to the due days before
/// merging. Unusable coverage (unwarmed / unowned / another
/// account's) makes every day due — the legacy full-window read.
/// The union never writes coverage marks; only the capture pass
/// (health_history_sync.dart) does.

/// One store-backed metric family. `sleep` covers both the sleep
/// total and deep sleep (one bridge read produces both).
enum HistoryMetric { restingHr, sleep, calories, spikes, hrv }

/// The union result for one range: per-metric date → value maps
/// (dates "YYYY-MM-DD"), plus the metrics whose fresh HC read
/// FAILED (an outage signal, distinct from a genuinely-empty read).
class HistoryUnion {
  final String startDate; // inclusive, "YYYY-MM-DD"
  final String endDate; // inclusive, "YYYY-MM-DD"

  /// Resting HR (bpm), values > 0 only.
  final Map<String, int> restingHr;

  /// Sleep minutes per night, values > 0 only.
  final Map<String, int> sleepMinutes;

  /// Deep-sleep minutes per night, values > 0 only.
  final Map<String, int> deepSleepMinutes;

  /// Calories (kcal) — the bridge's active-preferred figure, the
  /// same definition every reader has always used. Values > 0 only.
  final Map<String, int> calories;

  /// HR spike counts. 0 is a real sampled day and is kept.
  final Map<String, int> spikes;

  /// HRV RMSSD (ms), values > 0 only.
  final Map<String, double> hrv;

  /// Metrics whose fresh HC read failed during this load. A metric
  /// absent from the request is never in this set.
  final Set<HistoryMetric> failedMetrics;

  /// Metrics whose fresh HC read returned PARTIAL data during this
  /// load (some chunks missing — Vera F2): the rows ARE in the maps
  /// above and the metric is NOT in [failedMetrics]; this set is
  /// the warning signal for callers that surface completeness
  /// (e.g. the Key Metrics CSV export).
  final Set<HistoryMetric> partialMetrics;

  /// Per-metric failure evidence for the metrics in [failedMetrics]:
  /// the failing read's error detail from that read's OWN outcome
  /// object (the native exception CLASS only, e.g.
  /// `SecurityException`, never health values), or the thrown
  /// error's string form when a read throws instead of returning
  /// an outcome. A metric whose failure carried no detail is
  /// absent from this map. This is the ONLY stale-grant evidence
  /// the report collector uses: it comes from the metric's own
  /// read, never from a status/probe call.
  final Map<HistoryMetric, String> failureDetails;

  const HistoryUnion({
    required this.startDate,
    required this.endDate,
    this.restingHr = const {},
    this.sleepMinutes = const {},
    this.deepSleepMinutes = const {},
    this.calories = const {},
    this.spikes = const {},
    this.hrv = const {},
    this.failedMetrics = const {},
    this.partialMetrics = const {},
    this.failureDetails = const {},
  });

  bool failed(HistoryMetric metric) => failedMetrics.contains(metric);

  bool partial(HistoryMetric metric) => partialMetrics.contains(metric);

  /// True when [metric]'s own fresh read failed AND its recorded
  /// failure detail names a SecurityException — the stale/wedged
  /// grant signature (grant present, read blocked) for THAT metric.
  bool failedWithSecurityException(HistoryMetric metric) =>
      failed(metric) &&
      (failureDetails[metric]?.contains('SecurityException') ?? false);

  /// Every date that carries at least one metric in this union,
  /// sorted ascending — the export/report "actual depth" view.
  List<String> get dates {
    final all = <String>{
      ...restingHr.keys,
      ...sleepMinutes.keys,
      ...deepSleepMinutes.keys,
      ...calories.keys,
      ...spikes.keys,
      ...hrv.keys,
    }.toList()
      ..sort();
    return all;
  }
}

/// VC 100133 (Phase 5) — ONE metric loader's finished work,
/// returned (never thrown) by each union loader: the rows it
/// collected in its OWN map (absorbed into the union's shared
/// fresh map centrally, in canonical order, only if the loader
/// was not abandoned at the union budget), plus its failure /
/// partial signals claimed from its own read's outcome object.
class _UnionLoaderResult {
  final Map<String, DailyBiometrics> rows;
  final bool failed;
  final String? failureDetail;
  final bool partial;

  const _UnionLoaderResult({
    this.rows = const {},
    this.partial = false,
  })  : failed = false,
        failureDetail = null;

  const _UnionLoaderResult.failure(String? detail)
      : rows = const {},
        failed = true,
        failureDetail = detail,
        partial = false;
}

String historyDateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

class HealthHistoryQueries {
  /// Deepest fresh-HC scan the union will ever request (see the
  /// file header): beyond this, the store is the only source.
  static const int maxHealthConnectFetchDays = 180;

  final HealthConnectService hc;
  final HealthHistoryStore store;

  /// PACKAGE UNION (Dec 9, 2026): the per-day / per-type coverage
  /// marks that decide which days the HC leg may skip.
  final HcCoverageStore coverage;

  /// Injectable clock (tests); production is [DateTime.now].
  final DateTime Function() _clock;

  HealthHistoryQueries({
    HealthConnectService? hc,
    HealthHistoryStore? store,
    HcCoverageStore? coverage,
    DateTime Function()? clock,
  })  : hc = hc ?? HealthConnectService(),
        store = store ?? HealthHistoryStore.instance,
        coverage = coverage ?? HcCoverageStore.instance,
        _clock = clock ?? DateTime.now;

  /// Union for the [days]-day window ending at [end] (inclusive,
  /// device-local calendar days; defaults to today).
  ///
  /// The VC 100130 bounds ([readTimeout], [unionBudget],
  /// [maxFetchDays]) are opt-in and default to the historical
  /// unbounded behavior, so existing callers are unchanged; the
  /// report collector opts in (see progress_report.dart).
  Future<HistoryUnion> loadDays(
    int days, {
    DateTime? end,
    Set<HistoryMetric> metrics = const {
      HistoryMetric.restingHr,
      HistoryMetric.sleep,
      HistoryMetric.calories,
      HistoryMetric.spikes,
    },
    bool fetchFromHealthConnect = true,
    Duration? readTimeout,
    Duration? unionBudget,
    int? maxFetchDays,
  }) {
    final e = end ?? DateTime.now();
    final endDay = DateTime(e.year, e.month, e.day);
    final startDay =
        DateTime(endDay.year, endDay.month, endDay.day - (days - 1));
    return loadRange(
      startDate: historyDateStr(startDay),
      endDate: historyDateStr(endDay),
      metrics: metrics,
      fetchFromHealthConnect: fetchFromHealthConnect,
      readTimeout: readTimeout,
      unionBudget: unionBudget,
      maxFetchDays: maxFetchDays,
    );
  }

  /// Union for an explicit inclusive date range. Never throws:
  /// a failing source degrades to the other source's data, with
  /// HC failures named in [HistoryUnion.failedMetrics].
  ///
  /// VC 100130 bounds (all optional, null = unbounded / uncapped,
  /// preserving every existing caller — except [readTimeout], see
  /// below):
  /// - [readTimeout]: a per-read bound (PACKAGE UNION: null now
  ///   means the service bound [HealthConnectService.readTimeout],
  ///   never unbounded). Each loader's outcome
  ///   await is wrapped so a read that exceeds it fails THAT
  ///   metric only, recorded with the class-only detail
  ///   `TimeoutException` (the Juno J1 evidence convention — a
  ///   class-style token, never a message).
  /// - [unionBudget]: a soft budget for the whole union, tracked
  ///   from loadRange entry. VC 100133: the loaders run
  ///   concurrently, and the budget binds two ways — a loader
  ///   whose start is already past the budget never issues its
  ///   read, and a loader still in flight when the budget runs
  ///   out is abandoned (its late result is never merged); both
  ///   are noted failed with the class-style token
  ///   `UnionBudgetExhausted`. Skipped/abandoned metrics surface
  ///   through the callers' existing failed-metric derivation
  ///   (failed + store data → stored data; failed + no data →
  ///   the existing error/denied/stale logic) — there are no new
  ///   union states.
  /// - [maxFetchDays]: caps the fresh-HC scan depth for THIS call
  ///   only (default: [maxHealthConnectFetchDays]).
  ///
  /// PACKAGE WSNAP (Dec 9, 2026): [awaitStoreRefresh] false lets a
  /// paint-critical caller (the Weekly Snapshot) return as soon as
  /// the fresh rows are unioned, WITHOUT waiting on the store's
  /// `mergeRefresh` → whole-blob disk persist. The merge is still
  /// started before returning (every read still deepens the
  /// well); it is simply not awaited, and its memory update lands
  /// as soon as the (already warm) store's warm gate yields.
  /// Default true keeps every existing caller's contract.
  Future<HistoryUnion> loadRange({
    required String startDate,
    required String endDate,
    Set<HistoryMetric> metrics = const {
      HistoryMetric.restingHr,
      HistoryMetric.sleep,
      HistoryMetric.calories,
      HistoryMetric.spikes,
    },
    bool fetchFromHealthConnect = true,
    Duration? readTimeout,
    Duration? unionBudget,
    int? maxFetchDays,
    bool awaitStoreRefresh = true,
  }) async {
    // The union soft budget is tracked from loadRange entry.
    final unionWatch = Stopwatch()..start();
    // 1. The store's slice of the range (full stored depth).
    // VERA-FENCE round 2 (Dec 9, 2026): the session stamp is
    // pinned BEFORE the slice read, not after — pinning after
    // the await let a turnover during the read hand the dead
    // session's slice to the new session under the new
    // session's own stamp. If the stamp moved during the
    // read, the slice is re-read once under the live pin; a
    // second turnover leaves the union store-less rather
    // than serving the wrong account's rows.
    var sessionStamp = store.ownerStamp;
    Map<String, DailyBiometrics> stored = const {};
    try {
      stored = await store.readRange(startDate, endDate);
    } catch (_) {
      stored = const {};
    }
    if (!store.stampIsCurrent(sessionStamp)) {
      sessionStamp = store.ownerStamp;
      try {
        stored = await store.readRange(startDate, endDate);
      } catch (_) {
        stored = const {};
      }
      if (!store.stampIsCurrent(sessionStamp)) {
        stored = const {};
      }
    }
    final restingHr = <String, int>{
      for (final e in stored.entries)
        if (e.value.restingHrBpm != null) e.key: e.value.restingHrBpm!,
    };
    final sleepMinutes = <String, int>{
      for (final e in stored.entries)
        if (e.value.sleepMinutes != null) e.key: e.value.sleepMinutes!,
    };
    final deepSleepMinutes = <String, int>{
      for (final e in stored.entries)
        if (e.value.deepSleepMinutes != null) e.key: e.value.deepSleepMinutes!,
    };
    final calories = <String, int>{
      for (final e in stored.entries)
        if (e.value.caloriesKcal != null) e.key: e.value.caloriesKcal!,
    };
    final spikes = <String, int>{};
    int? verifiedSpikes(DailyBiometrics? row, DateTime basis) {
      if (row == null || store.ownerEmail == null ||
          store.warmLoadedUnownedData ||
          row.heartAggregate?.dateStr != row.date) return null;
      return row.heartAggregate?.summaryAt(basis)?.spikeCount;
    }
    final basis = _clock();
    for (final entry in stored.entries) {
      final count = verifiedSpikes(entry.value, basis);
      if (count != null) spikes[entry.key] = count;
    }
    final hrv = <String, double>{
      for (final e in stored.entries)
        if (e.value.hrvRmssdMs != null) e.key: e.value.hrvRmssdMs!,
    };

    final failed = <HistoryMetric>{};
    final partial = <HistoryMetric>{};
    final failureDetails = <HistoryMetric, String>{};
    if (!fetchFromHealthConnect) {
      return HistoryUnion(
        startDate: startDate,
        endDate: endDate,
        restingHr: restingHr,
        sleepMinutes: sleepMinutes,
        deepSleepMinutes: deepSleepMinutes,
        calories: calories,
        spikes: spikes,
        hrv: hrv,
      );
    }

    // 2. Fresh HC for the same window (capped — see header). HC
    //    range reads are anchored on today, so the fetch depth is
    //    the range length plus the range end's distance back from
    //    today, at most the cap.
    final rangeDays = _rangeDayCount(startDate, endDate);
    final endParsed = DateTime.tryParse(endDate);
    final now = _clock();
    final nowDay = now;
    var daysBack = 0;
    if (endParsed != null) {
      daysBack =
          DateTime.utc(nowDay.year, nowDay.month, nowDay.day)
              .difference(DateTime.utc(
                  endParsed.year, endParsed.month, endParsed.day))
              .inDays;
      if (daysBack < 0) daysBack = 0;
    }
    final wantedFetch = rangeDays + daysBack;
    final fetchCap = (maxFetchDays != null && maxFetchDays > 0)
        ? maxFetchDays
        : maxHealthConnectFetchDays;
    final fetchDays = wantedFetch > fetchCap ? fetchCap : wantedFetch;

    // 2a. PACKAGE UNION (Dec 9, 2026) — the coverage-bounded HC
    //     leg. A day is FINAL once a clean capture read landed
    //     >= 24 h after its end (hc_coverage.dart); a final day
    //     never changes, so when the store holds its row it is
    //     served from the store alone and never re-read. Per
    //     metric, the DUE days are the requested days (within the
    //     fetch cap, not in the future) that are not final per the
    //     metric's coverage type OR have no store row at all (a
    //     final mark over a missing row is a hole — re-fetched,
    //     never served empty). Null = coverage unusable (unwarmed,
    //     unowned, or owned by another account than the history
    //     store): every day is due and the HC leg is the legacy
    //     full-window read, byte-for-byte.
    final dueByMetric = _coverageUsable()
        ? _dueDaysByMetric(
            metrics: metrics,
            startDate: startDate,
            endDate: endDate,
            stored: stored,
            now: now,
            fetchCap: fetchCap,
          )
        : null;
    Set<String>? dueFor(HistoryMetric metric) => dueByMetric?[metric];

    // The HC readers for these metrics are all trailing-N-days
    // (window ending today) — none accepts explicit endpoints — so
    // the request is bounded to the span reaching back to the
    // OLDEST due day (hcDueSpanDays), capped at the fetch cap, and
    // the returned rows are FILTERED to the due days before they
    // are merged (see [isDue]): a stale-window row for a final day
    // can never overwrite that day's store row, in the returned
    // union or in the store. 0 = nothing due: no HC read at all.
    int fetchDaysFor(Set<String>? due) {
      if (due == null) return fetchDays; // legacy full window
      if (due.isEmpty) return 0;
      final span = hcDueSpanDays(dueDays: due.toList()..sort(), now: now);
      return span > fetchCap ? fetchCap : span;
    }

    bool isDue(Set<String>? due, String date) =>
        due == null || due.contains(date);

    // Fresh rows collected per date, merged into the store in
    // step 3 and overlaid on the returned maps in step 4.
    final fresh = <String, DailyBiometrics>{};
    void putFresh(
      String date, {
      int? hr,
      int? sleep,
      int? deep,
      int? kcal,
      int? spikeCount,
      double? hrvValue,
    }) {
      if (date.compareTo(startDate) < 0 || date.compareTo(endDate) > 0) {
        return; // bridge rows outside the requested range don't leak in
      }
      final prev = fresh[date];
      fresh[date] = DailyBiometrics(
        date: date,
        restingHrBpm: hr ?? prev?.restingHrBpm,
        sleepMinutes: sleep ?? prev?.sleepMinutes,
        deepSleepMinutes: deep ?? prev?.deepSleepMinutes,
        caloriesKcal: kcal ?? prev?.caloriesKcal,
        spikeCount: spikeCount ?? prev?.spikeCount,
        hrvRmssdMs: hrvValue ?? prev?.hrvRmssdMs,
      );
    }

    // 2b. Attribution by outcome (Phase 2 §1): each loader reads
    //     its metric through the outcome-carrying variant and
    //     claims the failure / partial signals from THAT read's
    //     own outcome object. The legacy slot protocol (the
    //     service-global error-slot reset-then-claim drain this
    //     step used to run) is DELETED from the union path — no
    //     code here reads the slots any more, so attribution cannot
    //     cross-talk: two concurrent unions sharing one service
    //     instance each hold their own reads' outcomes, for every
    //     record timing, record-then-yield included (the Phase 1
    //     Vera residual, closed by construction).
    //
    //     VC 100133 (Phase 5): the five loaders now run
    //     CONCURRENTLY within one union. That is safe by the same
    //     construction: attribution was already per-read (outcome
    //     objects, never the shared slots — the production cores
    //     carry their outcome through a per-call Zone box, so
    //     overlapping reads on one service instance attribute
    //     exactly), and each loader now builds its OWN row map
    //     and returns it in a [_UnionLoaderResult]; the shared
    //     [fresh] / [failed] / [partial] state is merged
    //     afterwards, in canonical metric order, on this one
    //     isolate. No loader mutates shared state while reads are
    //     in flight, so a loader abandoned at the union budget
    //     (below) can never write into a union that has already
    //     returned: its late result is simply never merged.
    //     Per-read error isolation is unchanged (the R60 Vera
    //     pattern: a loader that throws marks only its own metric
    //     failed and never fails the union) — every loader catches
    //     its own errors and RETURNS its result, so loader futures
    //     never complete with an error.
    //
    //     Platform concurrency, honestly stated: the five bridge
    //     calls are issued without waiting on each other. On the
    //     Kotlin side each call launches its own coroutine in the
    //     plugin's engineScope (SupervisorJob + Dispatchers.Main)
    //     against the shared HealthConnectClient (an IPC stub,
    //     safe for concurrent calls): the suspending Health
    //     Connect IPC waits overlap, while the CPU-bound record
    //     mapping inside each read still serializes on the main
    //     dispatcher. The win is therefore the overlapped IPC /
    //     pagination wait, not 5× CPU — measured wall-clocks are
    //     in the VC 100133 acceptance tests.
    void noteFailure(HistoryMetric metric, String? details) {
      failed.add(metric);
      if (details != null && details.isNotEmpty) {
        failureDetails[metric] = details;
      }
    }

    // VC 100130: the per-read bound. A timeout surfaces as a
    // thrown TimeoutException, which the loader's catch records
    // with the class-only detail token below (Juno J1) — never
    // the raw TimeoutException string, which carries a message.
    //
    // PACKAGE UNION: every union HC read is bounded — a caller
    // that passes no [readTimeout] gets the service read bound
    // ([HealthConnectService.readTimeout], 30 s) instead of an
    // unbounded wait.
    Future<T> bounded<T>(Future<T> read) =>
        read.timeout(readTimeout ?? HealthConnectService.readTimeout);

    String failureDetailOf(Object e) =>
        e is TimeoutException ? 'TimeoutException' : e.toString();

    // Row accumulation for ONE loader, in the loader's own map —
    // the parallel replacement for writing the shared [fresh]
    // map mid-read. Same range guard and per-field merge as
    // [putFresh]; the loader's finished map is absorbed into
    // [fresh] centrally (see [absorbRows]).
    void putRow(
      Map<String, DailyBiometrics> rows,
      String date, {
      int? hr,
      int? sleep,
      int? deep,
      int? kcal,
      int? spikeCount,
      double? hrvValue,
    }) {
      if (date.compareTo(startDate) < 0 || date.compareTo(endDate) > 0) {
        return; // bridge rows outside the requested range don't leak in
      }
      final prev = rows[date];
      rows[date] = DailyBiometrics(
        date: date,
        restingHrBpm: hr ?? prev?.restingHrBpm,
        sleepMinutes: sleep ?? prev?.sleepMinutes,
        deepSleepMinutes: deep ?? prev?.deepSleepMinutes,
        caloriesKcal: kcal ?? prev?.caloriesKcal,
        spikeCount: spikeCount ?? prev?.spikeCount,
        hrvRmssdMs: hrvValue ?? prev?.hrvRmssdMs,
      );
    }

    void absorbRows(Map<String, DailyBiometrics> rows) {
      for (final row in rows.values) {
        putFresh(
          row.date,
          hr: row.restingHrBpm,
          sleep: row.sleepMinutes,
          deep: row.deepSleepMinutes,
          kcal: row.caloriesKcal,
          spikeCount: row.spikeCount,
          hrvValue: row.hrvRmssdMs,
        );
      }
    }

    Future<_UnionLoaderResult> loadRestingHr() async {
      final rows = <String, DailyBiometrics>{};
      final due = dueFor(HistoryMetric.restingHr);
      final days = fetchDaysFor(due);
      if (days == 0) return const _UnionLoaderResult();
      try {
        final outcome =
            await bounded(hc.readRestingHrHistoryWithOutcome(days));
        if (outcome.failed) {
          return _UnionLoaderResult.failure(outcome.errorDetails);
        }
        for (final r in outcome.value) {
          if (!isDue(due, r.date)) continue; // final day: store wins
          // Zero rule, exactly as the readers it replaces.
          if (r.bpm > 0) putRow(rows, r.date, hr: r.bpm);
        }
        return _UnionLoaderResult(rows: rows);
      } catch (e) {
        return _UnionLoaderResult.failure(failureDetailOf(e));
      }
    }

    Future<_UnionLoaderResult> loadSleep() async {
      final rows = <String, DailyBiometrics>{};
      final due = dueFor(HistoryMetric.sleep);
      final days = fetchDaysFor(due);
      if (days == 0) return const _UnionLoaderResult();
      try {
        final outcome =
            await bounded(hc.readSleepHistoryWithOutcome(days));
        if (outcome.failed) {
          return _UnionLoaderResult.failure(outcome.errorDetails);
        }
        // Partial data is data (F2): rows are processed; the
        // partial signal rides along as a warning, never as a
        // failed metric.
        for (final r in outcome.value) {
          if (!isDue(due, r.date)) continue; // final day: store wins
          if (r.mins > 0) putRow(rows, r.date, sleep: r.mins);
          if (r.deep > 0) putRow(rows, r.date, deep: r.deep);
        }
        return _UnionLoaderResult(rows: rows, partial: outcome.partial);
      } catch (e) {
        return _UnionLoaderResult.failure(failureDetailOf(e));
      }
    }

    Future<_UnionLoaderResult> loadCalories() async {
      final rows = <String, DailyBiometrics>{};
      final due = dueFor(HistoryMetric.calories);
      final days = fetchDaysFor(due);
      if (days == 0) return const _UnionLoaderResult();
      try {
        final outcome =
            await bounded(hc.readCaloriesHistoryWithOutcome(days));
        if (outcome.failed) {
          return _UnionLoaderResult.failure(outcome.errorDetails);
        }
        for (final r in outcome.value) {
          if (!isDue(due, r.date)) continue; // final day: store wins
          if (r.kcal > 0) putRow(rows, r.date, kcal: r.kcal);
        }
        return _UnionLoaderResult(rows: rows);
      } catch (e) {
        return _UnionLoaderResult.failure(failureDetailOf(e));
      }
    }

    Future<_UnionLoaderResult> loadSpikes() async {
      // The native count-only range reader cannot attest to the
      // contiguous prefix used by its totals. The capture's bounded
      // raw-sample walk supplies the verified values instead.
      final due = dueFor(HistoryMetric.spikes);
      final needsProof = due == null
          ? _datesInRange(startDate, endDate)
          : due;
      return _UnionLoaderResult(partial: needsProof.any(
          (date) => verifiedSpikes(stored[date], _clock()) == null));
    }

    Future<_UnionLoaderResult> loadHrv() async {
      // R71 — ONE range read of raw HRV samples; day attribution +
      // the daily top-tier rule run in Dart (attributeDailyHrv).
      final rows = <String, DailyBiometrics>{};
      final due = dueFor(HistoryMetric.hrv);
      final days = fetchDaysFor(due);
      if (days == 0) return const _UnionLoaderResult();
      try {
        final outcome =
            await bounded(hc.readHrvSamplesWithOutcome(days));
        if (outcome.failed) {
          return _UnionLoaderResult.failure(outcome.errorDetails);
        }
        // Partial data is data (Defect 0): the surviving chunks'
        // samples are processed; the partial signal rides along
        // as a warning, exactly like sleep above.
        // Attribution only onto due days (all range days when
        // coverage is unusable): a final day's HRV stays the
        // store's.
        final dailyHrv = attributeDailyHrv(
            outcome.value, due ?? _datesInRange(startDate, endDate).toSet());
        for (final entry in dailyHrv.entries) {
          if (entry.value > 0) putRow(rows, entry.key, hrvValue: entry.value);
        }
        return _UnionLoaderResult(rows: rows, partial: outcome.partial);
      } catch (e) {
        return _UnionLoaderResult.failure(failureDetailOf(e));
      }
    }

    // VC 100130 union soft budget, VC 100133 parallel form. The
    // budget is tracked from loadRange entry (unionWatch) and
    // bounds the union two ways:
    // - launch gate (the VC 100130 semantics): a loader whose
    //   start would already be past the budget never issues its
    //   read and is noted failed 'UnionBudgetExhausted';
    // - completion cap: a loader still in flight when the budget
    //   runs out is ABANDONED — noted failed with the same token
    //   and never merged, even when its read later completes (its
    //   result object is dropped; the loader itself only ever
    //   wrote its own row map, so nothing leaks into the returned
    //   union or the store refresh below).
    // With the production wiring (30 s per-read bound inside a
    // 90 s budget) a wedged read still classifies by its OWN
    // timeout first ('TimeoutException', at 30 s); the cap is the
    // backstop that keeps the whole union inside the budget when
    // the per-read bound is the larger of the two. Either way the
    // metric surfaces over its store data through the normal
    // union below — no new union states.
    Future<_UnionLoaderResult> runLoader(
        Future<_UnionLoaderResult> Function() loader) async {
      final budget = unionBudget;
      if (budget != null && unionWatch.elapsed > budget) {
        return const _UnionLoaderResult.failure('UnionBudgetExhausted');
      }
      final result = loader();
      if (budget == null) return result;
      final remaining = budget - unionWatch.elapsed;
      if (remaining <= Duration.zero) {
        return const _UnionLoaderResult.failure('UnionBudgetExhausted');
      }
      return result.timeout(
        remaining,
        onTimeout: () =>
            const _UnionLoaderResult.failure('UnionBudgetExhausted'),
      );
    }

    // The launch plan, in the canonical (pre-Phase-5) read
    // order. Every requested loader is STARTED before any is
    // awaited — calling runLoader issues its bridge read
    // synchronously — then all results are awaited together and
    // merged in this same order, so the returned union is
    // identical in content to the sequential union's.
    final plan = <(HistoryMetric, Future<_UnionLoaderResult> Function())>[
      if (metrics.contains(HistoryMetric.restingHr))
        (HistoryMetric.restingHr, loadRestingHr),
      if (metrics.contains(HistoryMetric.sleep))
        (HistoryMetric.sleep, loadSleep),
      if (metrics.contains(HistoryMetric.calories))
        (HistoryMetric.calories, loadCalories),
      if (metrics.contains(HistoryMetric.spikes))
        (HistoryMetric.spikes, loadSpikes),
      if (metrics.contains(HistoryMetric.hrv)) (HistoryMetric.hrv, loadHrv),
    ];
    final pending = [for (final step in plan) runLoader(step.$2)];
    final results = await Future.wait(pending);
    final sessionLiveAfterReads = store.stampIsCurrent(sessionStamp);
    for (var i = 0; sessionLiveAfterReads && i < plan.length; i++) {
      final metric = plan[i].$1;
      final result = results[i];
      if (result.failed) {
        noteFailure(metric, result.failureDetail);
        continue;
      }
      if (result.partial) partial.add(metric);
      absorbRows(result.rows);
    }

    // VERA-UNION revision — finality is re-checked at merge
    //    time: a day the capture finalized (fresh coverage
    //    mark + a published store row carrying the field)
    //    while this union was in flight keeps the capture's
    //    value; the in-flight read's older row for that
    //    day/field is stripped before it can merge or overlay.
    final freshDates = fresh.keys.toList();
    var marksNow = coverage.marks;
    var checkNow = _clock();
    // Finality is claimed only from USABLE coverage (warmed,
    // same-account — see _coverageUsable): a foreign or
    // unowned mark must never protect a value in this
    // session's union.
    bool finalNow(HistoryMetric m, String date) =>
        _coverageUsable() &&
        !hcIsDue(
          date: date,
          markMs: marksNow[date]?[_coverageTypeOf[m]],
          now: checkNow,
        );
    // VERA-FENCE round 2: the recheck runs on EVERY path
    // (the round-1 code gated it on an entry-time due plan,
    // so the legacy fallback — coverage cold at entry —
    // merged with no finality protection at all).
    if (fresh.isNotEmpty) {
      for (final date in fresh.keys.toList()) {
        final row = fresh[date]!;
        final storedNow = store.peekDay(date);
        if (storedNow == null) continue;
        final stripped = DailyBiometrics(
          date: date,
          restingHrBpm: finalNow(HistoryMetric.restingHr, date) &&
                  storedNow.restingHrBpm != null
              ? null
              : row.restingHrBpm,
          sleepMinutes: finalNow(HistoryMetric.sleep, date) &&
                  storedNow.sleepMinutes != null
              ? null
              : row.sleepMinutes,
          deepSleepMinutes: finalNow(HistoryMetric.sleep, date) &&
                  storedNow.sleepMinutes != null
              ? null
              : row.deepSleepMinutes,
          caloriesKcal: finalNow(HistoryMetric.calories, date) &&
                  storedNow.caloriesKcal != null
              ? null
              : row.caloriesKcal,
          spikeCount: finalNow(HistoryMetric.spikes, date) &&
                  storedNow.spikeCount != null
              ? null
              : row.spikeCount,
          hrvRmssdMs:
              finalNow(HistoryMetric.hrv, date) && storedNow.hrvRmssdMs != null
                  ? null
                  : row.hrvRmssdMs,
        );
        // A stripped field serves the capture's published
        // value in the returned union (the maps still hold
        // the entry slice, which predates the publication).
        if (stripped.restingHrBpm == null && row.restingHrBpm != null) {
          restingHr[date] = storedNow.restingHrBpm!;
        }
        if (stripped.sleepMinutes == null && row.sleepMinutes != null) {
          sleepMinutes[date] = storedNow.sleepMinutes!;
        }
        if (stripped.deepSleepMinutes == null &&
            row.deepSleepMinutes != null &&
            storedNow.deepSleepMinutes != null) {
          deepSleepMinutes[date] = storedNow.deepSleepMinutes!;
        }
        if (stripped.caloriesKcal == null && row.caloriesKcal != null) {
          calories[date] = storedNow.caloriesKcal!;
        }
        if (stripped.spikeCount == null && row.spikeCount != null) {
          final count = verifiedSpikes(storedNow, _clock());
          if (count == null) { spikes.remove(date); } else { spikes[date] = count; }
        }
        if (stripped.hrvRmssdMs == null && row.hrvRmssdMs != null) {
          hrv[date] = storedNow.hrvRmssdMs!;
        }
        if (stripped.hasAnyValue) {
          fresh[date] = stripped;
        } else {
          fresh.remove(date);
        }
      }
    }

    // VERA-FENCE round 2 — the finality guard: evaluated
    // INSIDE the store's apply, at the moment of mutation,
    // against the coverage marks and store rows as they are
    // THEN. A field that is final-marked and already
    // published when the write lands is refused, on every
    // path (due-planned or legacy fallback, awaited or
    // synchronous) — the recheck above can only see what was
    // true before the merge's own awaits.
    DailyBiometrics finalityGuard(
        DailyBiometrics row, DailyBiometrics? current) {
      if (current == null) return row;
      if (!_coverageUsable()) return row;
      final marksLive = coverage.marks;
      final nowLive = _clock();
      bool prot(HistoryMetric m, bool published) =>
          published &&
          !hcIsDue(
            date: row.date,
            markMs: marksLive[row.date]?[_coverageTypeOf[m]],
            now: nowLive,
          );
      final pHr = prot(HistoryMetric.restingHr, current.restingHrBpm != null);
      final pSleep = prot(HistoryMetric.sleep, current.sleepMinutes != null);
      final pCal = prot(HistoryMetric.calories, current.caloriesKcal != null);
      final pSpk = prot(HistoryMetric.spikes, current.spikeCount != null);
      final pHrv = prot(HistoryMetric.hrv, current.hrvRmssdMs != null);
      if (!pHr && !pSleep && !pCal && !pSpk && !pHrv) return row;
      return DailyBiometrics(
        date: row.date,
        restingHrBpm: pHr ? null : row.restingHrBpm,
        sleepMinutes: pSleep ? null : row.sleepMinutes,
        deepSleepMinutes: pSleep ? null : row.deepSleepMinutes,
        caloriesKcal: pCal ? null : row.caloriesKcal,
        spikeCount: pSpk ? null : row.spikeCount,
        hrvRmssdMs: pHrv ? null : row.hrvRmssdMs,
      );
    }

    // 3. Everything fresh feeds the store BEFORE returning — no
    //    reader can bypass the store's growth. mergeRefresh
    //    re-applies the zero rule; a failed store write never
    //    breaks a reader (the store keeps memory regardless).
    if (fresh.isNotEmpty) {
      // RESUME round 4: the merge stamps each landed value's
      // write-time with the union's clock (taken after its HC
      // reads resolved), so the resume adoption can never
      // replace it with a disk read not proven newer.
      final obtainedAtMs = checkNow.millisecondsSinceEpoch;
      if (awaitStoreRefresh) {
        try {
          await store.mergeRefresh(fresh.values,
              stamp: sessionStamp,
              obtainedAtMs: obtainedAtMs,
              guardRow: finalityGuard);
        } catch (_) {}
      } else {
        // WSNAP: the memory merge lands synchronously when the
        // store is warm (persist scheduled, never awaited); on a
        // cold store it starts unawaited. Never thrown past here.
        if (!store.applyRefreshMergeNow(fresh.values,
            stamp: sessionStamp,
            obtainedAtMs: obtainedAtMs,
            guardRow: finalityGuard)) {
          unawaited(Future.sync(() => store.mergeRefresh(fresh.values,
                  stamp: sessionStamp,
                  obtainedAtMs: obtainedAtMs,
                  guardRow: finalityGuard))
              .then<void>((_) {}, onError: (Object _) {}));
        }
      }
    }

    // Persistence can yield across a session turnover.
    final sessionLive = store.stampIsCurrent(sessionStamp);
    if (!sessionLive) {
      failed.addAll(metrics);
      partial.clear();
      failureDetails.clear();
      fresh.clear();
    }

    // 4. Per-field union: fresh HC wins for the days/fields it
    //    covers; the store fills everything else in the range.
    for (final row in fresh.values) {
      if (row.restingHrBpm != null) restingHr[row.date] = row.restingHrBpm!;
      if (row.sleepMinutes != null) sleepMinutes[row.date] = row.sleepMinutes!;
      if (row.deepSleepMinutes != null) {
        deepSleepMinutes[row.date] = row.deepSleepMinutes!;
      }
      if (row.caloriesKcal != null) calories[row.date] = row.caloriesKcal!;
      final count = verifiedSpikes(row, _clock());
      if (count != null) spikes[row.date] = count;
      if (row.hrvRmssdMs != null) hrv[row.date] = row.hrvRmssdMs!;
    }

    // VERA-FENCE round 2 — post-merge re-point: a field the
    // guard refused at the mutation (final + published by
    // merge time) serves the store's published value in the
    // returned union, not the stale read the overlay applied.
    if (sessionLive && freshDates.isNotEmpty) {
      marksNow = coverage.marks;
      checkNow = _clock();
      for (final date in freshDates) {
        final storedNow = store.peekDay(date);
        if (storedNow == null) continue;
        if (finalNow(HistoryMetric.restingHr, date) &&
            storedNow.restingHrBpm != null) {
          restingHr[date] = storedNow.restingHrBpm!;
        }
        if (finalNow(HistoryMetric.sleep, date) &&
            storedNow.sleepMinutes != null) {
          sleepMinutes[date] = storedNow.sleepMinutes!;
          if (storedNow.deepSleepMinutes != null) {
            deepSleepMinutes[date] = storedNow.deepSleepMinutes!;
          } else {
            deepSleepMinutes.remove(date);
          }
        }
        if (finalNow(HistoryMetric.calories, date) &&
            storedNow.caloriesKcal != null) {
          calories[date] = storedNow.caloriesKcal!;
        }
        if (finalNow(HistoryMetric.spikes, date) &&
            storedNow.spikeCount != null) {
          final count = verifiedSpikes(storedNow, _clock());
          if (count == null) { spikes.remove(date); } else { spikes[date] = count; }
        }
        if (finalNow(HistoryMetric.hrv, date) &&
            storedNow.hrvRmssdMs != null) {
          hrv[date] = storedNow.hrvRmssdMs!;
        }
      }
    }
    if (!sessionLive) {
      // VERA-FENCE round 2 — the entry slice belonged to the
      // dead session: rebuild the returned maps from the
      // CURRENT store (the live session's rows) so no caller
      // can read the old account's values behind the failure
      // flags. The requested metrics stay marked failed.
      restingHr.clear();
      sleepMinutes.clear();
      deepSleepMinutes.clear();
      calories.clear();
      spikes.clear();
      hrv.clear();
      for (final ds in _datesInRange(startDate, endDate)) {
        final row = store.peekDay(ds);
        if (row != null) {
          if (row.restingHrBpm != null) restingHr[ds] = row.restingHrBpm!;
          if (row.sleepMinutes != null) sleepMinutes[ds] = row.sleepMinutes!;
          if (row.deepSleepMinutes != null) {
            deepSleepMinutes[ds] = row.deepSleepMinutes!;
          }
          if (row.caloriesKcal != null) calories[ds] = row.caloriesKcal!;
          final count = verifiedSpikes(row, _clock());
          if (count != null) spikes[ds] = count;
          if (row.hrvRmssdMs != null) hrv[ds] = row.hrvRmssdMs!;
        }
      }
    }

    // A snapshot can age while another metric's provider read is
    // pending. Re-evaluate exact proofs at the return boundary.
    spikes.clear();
    final returnAt = _clock();
    for (final date in _datesInRange(startDate, endDate)) {
      final value = verifiedSpikes(store.peekDay(date), returnAt);
      if (value != null) spikes[date] = value;
    }

    return HistoryUnion(
      startDate: startDate,
      endDate: endDate,
      restingHr: restingHr,
      sleepMinutes: sleepMinutes,
      deepSleepMinutes: deepSleepMinutes,
      calories: calories,
      spikes: spikes,
      hrv: hrv,
      failedMetrics: failed,
      partialMetrics: partial,
      failureDetails: failureDetails,
    );
  }

  /// HC coverage type for each union metric (hc_coverage.dart's
  /// capture-leg names).
  static const Map<HistoryMetric, String> _coverageTypeOf = {
    HistoryMetric.restingHr: 'restingHr',
    HistoryMetric.sleep: 'sleep',
    HistoryMetric.calories: 'calories',
    HistoryMetric.spikes: 'spikeCounts',
    HistoryMetric.hrv: 'hrv',
  };

  /// Whether the coverage marks may be trusted to skip days for
  /// THIS union: the coverage store has completed its warm, is not
  /// holding adopted-unowned data (H1-04), and is bound to the SAME
  /// account as the history store the union serves from. Anything
  /// else fails due (legacy full-window read) — marks from another
  /// account must never hide that account's holes.
  bool _coverageUsable() {
    if (!coverage.isWarmed || coverage.warmLoadedUnownedData) return false;
    final coverageOwner = coverage.ownerEmail;
    return coverageOwner != null && coverageOwner == store.ownerEmail;
  }

  /// The due days per requested metric for [startDate]..[endDate]
  /// (see step 2a of [loadRange]). Only dates the HC leg could
  /// cover are considered: not in the future, and within the
  /// [fetchCap]-day window ending today.
  Map<HistoryMetric, Set<String>> _dueDaysByMetric({
    required Set<HistoryMetric> metrics,
    required String startDate,
    required String endDate,
    required Map<String, DailyBiometrics> stored,
    required DateTime now,
    required int fetchCap,
  }) {
    final today = hcDateStr(now);
    final capFloor =
        hcDateStr(DateTime(now.year, now.month, now.day - (fetchCap - 1)));
    final candidates = [
      for (final d in _datesInRange(startDate, endDate))
        if (d.compareTo(today) <= 0 && d.compareTo(capFloor) >= 0) d,
    ];
    final marks = coverage.marks;
    return {
      for (final metric in metrics)
        metric: {
          for (final d in candidates)
            // VERA-UNION revision: due is per-FIELD — a day
            // whose store row lacks THIS metric's field is
            // due for this metric even under a final mark (a
            // sibling field can never stand in for it: the
            // mark may have landed while this metric's row
            // was still unpublished, and serving the hole as
            // examined-empty freezes it).
            if (!_metricFieldPresent(stored[d], metric, now) ||
                hcIsDue(
                  date: d,
                  markMs: marks[d]?[_coverageTypeOf[metric]],
                  now: now,
                ))
              d,
        },
    };
  }

  /// Whether [row] carries [metric]'s own field (the value the
  /// union's result maps would serve for it).
  static bool _metricFieldPresent(DailyBiometrics? row, HistoryMetric metric,
      DateTime now) {
    if (row == null) return false;
    return switch (metric) {
      HistoryMetric.restingHr => row.restingHrBpm != null,
      HistoryMetric.sleep => row.sleepMinutes != null,
      HistoryMetric.calories => row.caloriesKcal != null,
      HistoryMetric.spikes => row.heartAggregate?.summaryAt(now) != null,
      HistoryMetric.hrv => row.hrvRmssdMs != null,
    };
  }

  static int _rangeDayCount(String startDate, String endDate) {
    final s = DateTime.tryParse(startDate);
    final e = DateTime.tryParse(endDate);
    if (s == null || e == null) return 1;
    final days = DateTime.utc(e.year, e.month, e.day)
            .difference(DateTime.utc(s.year, s.month, s.day))
            .inDays +
        1;
    return days < 1 ? 1 : days;
  }

  static List<String> _datesInRange(String startDate, String endDate) {
    final s = DateTime.tryParse(startDate);
    final e = DateTime.tryParse(endDate);
    if (s == null || e == null) return const [];
    final out = <String>[];
    var d = DateTime(s.year, s.month, s.day);
    final last = DateTime(e.year, e.month, e.day);
    while (!d.isAfter(last)) {
      out.add(historyDateStr(d));
      // Calendar step (the hc_coverage pattern): a 24 h
      // Duration step across the fall-back transition
      // lands at 01:00 on the end date, which reads as
      // after `last` (00:00) and silently drops the
      // final day from the range.
      d = DateTime(d.year, d.month, d.day + 1);
    }
    return out;
  }
}
