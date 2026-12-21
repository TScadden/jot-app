import 'dart:async';

import 'package:tabs_lab/src/data/correlation_engine.dart'
    show deriveFeelingByDay;
import 'package:tabs_lab/src/data/hc_availability.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';

/// Round 13 — combines the Health Connect reads and the Tabs backend into
/// the home screen's data: today's vitals, the 7-day snapshot metrics,
/// and the streak pair.
///
/// Founder data rules enforced throughout:
/// - Biometric 0 = failed read → excluded before aggregating, never
///   charted/averaged/cached (see `health_data.dart`).
/// - HR is daytime-only (7am–11pm, device-local hour 7..22) everywhere.
/// - Missing → null → the UI's "--"/empty states. Nothing invented.
/// - Nothing here ever throws: every source is caught into its honest
///   empty outcome.
class TodayVitals {
  /// Daytime-only HR average; null when no usable samples.
  final int? heartRate;

  /// Active calories today; null when missing or 0.
  final int? activeCalories;

  /// Sleep minutes last night; null when missing or 0.
  final int? sleepMinutes;

  /// Raw log count for today — 0 is real (native shows the raw count).
  final int logCountToday;
  /// A failed fetch is not 0; consumers preserve a confirmed same-day count.
  final bool logCountKnown;

  /// HC Grant Hardening §3.2 — wedge evidence from THIS load's own
  /// reads: a core read failed with a SecurityException while its
  /// permission was granted. Deliberately conservative: the three
  /// vitals reads run in parallel over the service's shared
  /// diagnostic slots, so a security failure is attributed to the
  /// load (not to a single type) and only counts when EVERY
  /// attempted core type's grant state was full — a failure under
  /// a partial grant may belong to the missing leg, which is a
  /// missing permission, not a wedge. False on every load that did
  /// not run or did not fail that way.
  final bool coreReadWedged;

  const TodayVitals({
    this.heartRate,
    this.activeCalories,
    this.sleepMinutes,
    this.logCountToday = 0,
    this.logCountKnown = true,
    this.coreReadWedged = false,
  });
}

class HealthRepository {
  final HealthConnectService hc;
  final TabsBackend backend;

  /// R70 WS1b — history capture hook (injectable for tests).
  final HealthHistorySync historySync;

  /// R70 WS2 — the local-first union reader (store ∪ fresh HC).
  final HealthHistoryQueries historyQueries;

  /// PACKAGE WSNAP (Dec 9, 2026) — the per-day / per-type coverage
  /// marks the Weekly Snapshot refresh scopes its HC read by (the
  /// SAME marks the background due-days pass writes; no parallel
  /// coverage system). Injectable for tests.
  final HcCoverageStore coverage;

  /// Soft budget for one Weekly Snapshot union (WSNAP): a backstop
  /// over the per-read [HealthConnectService.readTimeout], so the
  /// snapshot refresh can never run unbounded (AUDIT-MILES F1).
  static const Duration snapshotUnionBudget = Duration(seconds: 45);

  HealthRepository({
    HealthConnectService? hc,
    TabsBackend? backend,
    HealthHistorySync? historySync,
    HealthHistoryQueries? historyQueries,
    HcCoverageStore? coverage,
    HeartDayDetailStore? heartDetailStore,
    HeartDaySeriesStore? heartSeriesStore,
    String? Function()? spikeOwner,
  }) : this._internal(
          hc ?? HealthConnectService(),
          backend ?? TabsBackend(),
          historySync ?? HealthHistorySync.instance,
          historyQueries,
          coverage ?? HcCoverageStore.instance,
          heartDetailStore ?? HeartDayDetailStore.instance,
          heartSeriesStore ?? HeartDaySeriesStore.instance,
          spikeOwner ?? (() => HealthHistoryStore.instance.ownerEmail),
        );

  HealthRepository._internal(
    this.hc,
    this.backend,
    this.historySync,
    HealthHistoryQueries? queries,
    this.coverage,
    this._heartDetailStore,
    this._heartSeriesStore,
    this._spikeOwner,
  ) : historyQueries = queries ?? HealthHistoryQueries(hc: hc);

  /// The Heart screen's own stores, read so a spike count shown on
  /// Home (rings, Weekly Snapshot) is the count Heart shows.
  final HeartDayDetailStore _heartDetailStore;
  final HeartDaySeriesStore _heartSeriesStore;

  /// The session account the spike overlay may read for (the
  /// history store's owner). Null means no overlay.
  final String? Function() _spikeOwner;

  /// Heart's spike count per date, for the dates Heart has examined
  /// on this phone, using the same precedence as the watch payload
  /// (wear_companion_sync): a detail bundle's card, else the count
  /// derived from the persisted day series with Heart's own rule
  /// ([HeartDayData.fromSamples]). Both stores are read only while
  /// bound to the session account. Any failure yields no entry, so
  /// the capture walk's stored count stands.
  Future<Map<String, int>> _heartSpikeCounts(List<String> dateStrs) async {
    final out = <String, int>{};
    final owner = _spikeOwner()?.trim().toLowerCase();
    if (owner == null || owner.isEmpty) return out;
    try {
      await _heartDetailStore
          .warmFromDisk(currentEmail: owner)
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
    try {
      await _heartSeriesStore
          .warmFromDisk(currentEmail: owner)
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
    for (final d in dateStrs) {
      try {
        final detail = await _heartDetailStore
            .readDay(d, forOwner: owner)
            .timeout(const Duration(seconds: 2));
        if (detail != null && detail.isDetail) {
          out[d] = detail.spikesCard.spikeCount;
          continue;
        }
        if (_heartSeriesStore.ownerEmail != owner ||
            !_heartSeriesStore.hasDay(d)) {
          continue;
        }
        final series = await _heartSeriesStore
            .readDay(d)
            .timeout(const Duration(seconds: 2));
        if (series != null && series.samples.isNotEmpty) {
          out[d] = HeartDayData.fromSamples(series.samples)
              .spikesCard
              .spikeCount;
        }
      } catch (_) {}
    }
    return out;
  }

  final _homeDayReads = <
      ({String date, String? owner, int generation}),
      ({DateTime started, Future<HcReadOutcome<List<HrSample>>> result})>{};

  ({DateTime started, Future<HcReadOutcome<List<HrSample>>> result}) _readHomeDay(
      String date, String? owner, int generation) {
    final key = (
      date: date,
      owner: owner?.trim().toLowerCase(),
      generation: generation,
    );
    return _homeDayReads.putIfAbsent(key, () {
      final started = DateTime.now();
      final result = _hrOutcomeOrEmpty(date).whenComplete(() {
        _homeDayReads.remove(key);
      });
      return (started: started, result: result);
    });
  }

  int? peekTodayHeartSpikes(String date, String? owner) {
    final email = owner?.trim().toLowerCase();
    final heart = HeartDataCache.instance;
    if (email == null || email.isEmpty || heart.ownerEmail != email) return null;
    final day = heart.snapshot(date);
    return day != null && day.samples.isNotEmpty ? day.spikesCard.spikeCount : null;
  }

  /// Only the ring's day, using the same series Heart actually paints.
  /// A confirmed loss of access clears; incomplete reads do not erase a
  /// displayed canonical value.
  Future<({int? value, bool canonical})> readTodayHomeSpikes(
      String date, String? owner) async {
    final grants = await hc.probeGrantState();
    if (grants.bridgeErrorCode != null && !grants.grantKnown) {
      return (value: null, canonical: false);
    }
    if (!hcShouldAttemptRead(heartPermissions, _missingForGates(grants))) {
      return (value: null, canonical: true);
    }
    final email = owner?.trim().toLowerCase();
    final heartCache = HeartDataCache.instance;
    if (email != null &&
        heartCache.ownerEmail == email &&
        !heartCache.isFresh(date)) {
      final generation = heartCache.homeReadGeneration;
      final ticket = _readHomeDay(date, email, generation);
      final fresh = await ticket.result;
      if (fresh.failedWithSecurityException) return (value: null, canonical: true);
      if (fresh.errorCode == null && fresh.partialCode == null) {
        heartCache.applyHomeRead(date, fresh.value, ticket.started,
            owner: email, generation: generation);
      }
    }
    final heart = peekTodayHeartSpikes(date, owner);
    if (heart != null) return (value: heart, canonical: true);
    if (email != null && email == _spikeOwner()?.trim().toLowerCase()) {
      final fromStore = (await _heartSpikeCounts([date]))[date];
      final latest = peekTodayHeartSpikes(date, owner) ?? fromStore;
      if (latest != null) return (value: latest, canonical: true);
    }
    final outcome = await hc.readSpikeCountsWithOutcome(1);
    if (outcome.failedWithSecurityException) return (value: null, canonical: true);
    final latest = peekTodayHeartSpikes(date, owner);
    if (latest != null) return (value: latest, canonical: true);
    if (outcome.errorCode != null || outcome.partialCode != null) {
      return (value: null, canonical: false);
    }
    return (
      value: outcome.value.where((row) => row.date == date).firstOrNull?.count,
      canonical: false,
    );
  }

  /// Fire-and-forget history capture after a successful connected
  /// load. Behind the sync's 6h throttle, unawaited, and never
  /// throws — home load latency and behavior are unchanged.
  void _triggerHistoryCapture() {
    try {
      unawaited(historySync.capture());
    } catch (_) {}
  }

  /// The missing set the per-type gates consume for [snapshot]:
  /// a confirmed-UNAVAILABLE service is a known state in which
  /// every type is effectively missing (no read can succeed), so
  /// the gates see the full required set as missing instead of
  /// the unknown-layer null — the pre-hardening fast path (an
  /// unavailable device resolves its loads immediately, with no
  /// doomed bridge reads).
  Set<String>? _missingForGates(HcAvailability snapshot) =>
      snapshot.status == HealthConnectStatus.unavailable
          ? HealthConnectService.requiredPermissions
          : snapshot.missingIfKnown;

  Future<bool> _loggedIn() async {
    try {
      final token = await backend.readToken();
      return token != null && token.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Today's vitals for the [VitalsStrip].
  ///
  /// HC Grant Hardening §3.4 — the reads are gated PER TYPE off
  /// the caller's availability [snapshot] (Home probes once and
  /// shares it): each type is attempted unless ITS permission set
  /// is verified missing, and an unknown grant layer attempts
  /// (reads fail closed to honest empty values). A type that is
  /// not attempted keeps its null (the native empty state); the
  /// log count still comes from the backend when logged in.
  /// Never throws.
  ///
  /// [sessionEmail] is the session account the caller holds
  /// (null when the session's account is unresolved). It
  /// owner-qualifies the history-store sleep fallback below.
  Future<TodayVitals> loadTodayVitals(
      {required HcAvailability snapshot, String? sessionEmail}) async {
    // Round 60 — every source here is independent, so they run in
    // PARALLEL (measured at base: the log-count pull, then the HR,
    // calories, and sleep bridge reads ran one after another —
    // 4 × 150ms fakes = ~658ms; parallel lands at the max, ~150ms).
    // The log-count future starts FIRST and is awaited LAST so it
    // overlaps the Health Connect reads instead of gating them.
    final logCountFuture = _todayLogCount();
    final missing = _missingForGates(snapshot);
    final hrAttempt = hcShouldAttemptRead(heartPermissions, missing);
    final calAttempt = hcShouldAttemptRead(vitalsCaloriesPermissions,
        missing,
        anySufficient: true);
    final sleepAttempt = hcShouldAttemptRead(sleepPermissions, missing);
    if (!hrAttempt && !calAttempt && !sleepAttempt) {
      final count = await logCountFuture;
      return TodayVitals(logCountToday: count ?? 0, logCountKnown: count != null);
    }

    int? heartRate;
    int? activeCalories;
    int? sleepMinutes;
    var coreReadWedged = false;
    try {
      // The service keeps its read error codes without clearing
      // them on success; reset them so the write-through gate
      // below judges THIS load's reads, not a stale earlier one
      // (mirrors heart_screen._load's reset before its read).
      hc.lastReadErrorCode = null;
      hc.lastPartialErrorCode = null;
      hc.lastReadErrorDetails = null;
      final today = _dateStr(DateTime.now());
      // Round 60 fix (Vera blocker) — each read enters the wait
      // through its OWN error-isolating wrapper, so the wait itself
      // cannot fail: a read that THROWS (not a null failure — a
      // parse/type error in the bridge's sample loop, an
      // invokeMethod type mismatch, a throwing HC implementation)
      // degrades to its honest empty value ([] / null) and the
      // other two reads still land, exactly as the sequential base
      // assigned each value as it arrived. Without the wrappers,
      // one throw poisoned all three assignments after the await.
      // A type whose gate closed never enters the wait at all —
      // its slot in the results is its honest empty value.
      //
      // Heart store-first fix (Nov 24, 2026): the HR read runs
      // FIRST and completes before the cal/sleep wait starts. It
      // now enters through the outcome bridge, whose slot gate
      // (for subclass-override reads) clears the shared diagnostic
      // slots when its frame runs — if that frame straddled the
      // parallel bundle, its clear could land AFTER a sibling's
      // synchronous slot write and wipe this load's wedge
      // evidence before the coreReadWedged derivation below reads
      // it. HR is the long pole of the three reads and the other
      // two are single aggregate queries, so the overlap given up
      // is the two fast reads only; their own parallelism is
      // unchanged.
      final heartGeneration = HeartDataCache.instance.homeReadGeneration;
      final hrTicket =
          hrAttempt ? _readHomeDay(today, sessionEmail, heartGeneration) : null;
      final hrOutcome = hrTicket == null
          ? HcReadOutcome<List<HrSample>>(value: const <HrSample>[])
          : await hrTicket.result;
      final reads = await Future.wait<Object?>([
        calAttempt ? _caloriesOrNull(today) : Future<Object?>.value(null),
        sleepAttempt ? _sleepOrNull(today) : Future<Object?>.value(null),
      ]);
      final hrSamples = hrOutcome.value;
      // Perf package (Nov 2, 2026) — write-through: this load just
      // paid the full raw-day HR read; share the series with the
      // Heart screen through its cache (memory only here — the
      // Heart screen persists its own loads, so this path never
      // writes an ownerless disk blob). A Heart open within the
      // cache's fresh window then needs NO Health Connect read at
      // all. Only a clean read writes through: a failure code on
      // the read, or a PARTIAL code (deliberately kept apart from
      // the failure code per the F2 rule, so partial data is never
      // discarded as an outage), blocks it — a partial series has
      // chunks missing, so it must never become the cache's
      // "fresh" data or be painted as complete (the cache itself
      // also refuses to stamp failed applies). The zero rule is
      // re-applied inside the cache's apply.
      //
      // Heart store-first fix (Nov 24, 2026): the gate now claims
      // the HR read's OWN outcome object instead of the shared
      // slot fields (lastReadErrorCode / lastPartialErrorCode).
      // All three reads share one service instance and every
      // sibling read writes those same slots, so any sibling
      // failure or partial landing after the HR read silently
      // skipped this write-through while Home still rendered HR
      // from the samples it held — Home showed HR 64 the same
      // morning the Heart cache stayed empty. The outcome travels
      // with its own read and cannot be dirtied by a sibling.
      if (hrTicket != null &&
          hrOutcome.errorCode == null &&
          hrOutcome.partialCode == null) {
        try {
          HeartDataCache.instance.applyHomeRead(today, hrSamples, hrTicket.started,
              owner: sessionEmail, generation: heartGeneration);
        } catch (_) {
          // Cache write-through is an optimization; never fail vitals.
        }
      }
      // HC Grant Hardening §3.2 — this load's wedge evidence (see
      // [TodayVitals.coreReadWedged] for the conservative rule).
      final attemptedStates = <HcGrantState>[
        if (hrAttempt) hcGrantStateFor(heartPermissions, missing),
        if (calAttempt)
          hcGrantStateFor(vitalsCaloriesPermissions, missing),
        if (sleepAttempt) hcGrantStateFor(sleepPermissions, missing),
      ];
      coreReadWedged = snapshot.grantKnown &&
          hc.lastReadErrorCode != null &&
          (hc.lastReadErrorDetails?.contains('SecurityException') ??
              false) &&
          attemptedStates.every((s) => s == HcGrantState.full);
      heartRate = daytimeHeartRateAvg(hrSamples);
      final cal = reads[0] as int?;
      // Biometric 0 = failed read → null, never shown/averaged.
      activeCalories = (cal != null && cal > 0) ? cal : null;
      final sleep = reads[1] as int?;
      sleepMinutes = (sleep != null && sleep > 0) ? sleep : null;
      // PACKAGE VITALS (Dec 9, 2026) — store fallback: last
      // night's sleep is settled data the history store already
      // holds (the capture wrote it). When the live read failed
      // or timed out, the store value fills the pill instead of
      // blanking it; a live value always wins. The zero rule
      // applies to the store value too (0 = failed read).
      // VITALS scope revision (VERA-VITALS): the fallback
      // answers an ATTEMPTED read only — when the sleep gate
      // was closed the slot was prefilled null without any
      // read, and serving the retained value there would
      // present retained sleep with the sleep grant closed.
      // VERA-OWNERATOMIC V2 (Dec 10, 2026): the fallback is
      // owner-qualified exactly as Home's first-paint seed is —
      // it serves only an unowned store (the standing H1-04
      // contract) or one owned by the caller's session account.
      // A store bound to a different account, or to any account
      // when the session's account is unresolved, never fills
      // the pill: a failed read must not copy another account's
      // sleep into the strip and HomeDataCache.
      if (sleepMinutes == null && sleepAttempt) {
        final store = HealthHistoryStore.instance;
        final storeOwner = store.ownerEmail;
        final session = sessionEmail?.trim().toLowerCase();
        final fallbackAllowed = storeOwner == null ||
            (session != null && session.isNotEmpty && storeOwner == session);
        final stored =
            fallbackAllowed ? store.peekDay(today)?.sleepMinutes : null;
        if (stored != null && stored > 0) sleepMinutes = stored;
      }
    } catch (_) {
      // Nulls stand — the UI shows "--".
    }
    final count = await logCountFuture;
    final vitals = TodayVitals(
      heartRate: heartRate,
      activeCalories: activeCalories,
      sleepMinutes: sleepMinutes,
      logCountToday: count ?? 0,
      logCountKnown: count != null,
      coreReadWedged: coreReadWedged,
    );
    // R70 WS1b — values are computed; capture history behind the
    // throttle without blocking the return. HC Grant Hardening
    // §1.3 — the capture fires when at least one of its core
    // inputs (HR, sleep) was attempted-or-readable; the capture
    // and the Daily Score engine already suppress per-metric, so
    // a partial grant no longer starves the score of the metrics
    // it does have.
    if (hrAttempt || sleepAttempt) _triggerHistoryCapture();
    return vitals;
  }

  /// Round 60 fix (Vera blocker) — per-read error isolation for the
  /// parallel vitals reads: a throwing read becomes its honest
  /// empty value instead of failing the whole [Future.wait].
  ///
  /// Heart store-first fix: the HR leg reads through the
  /// outcome-carrying variant so its caller claims the read's OWN
  /// outcome (see the write-through gate in [loadTodayVitals]). A
  /// throwing read degrades to a failed outcome carrying no
  /// samples — never a clean outcome — so the gate stays closed
  /// exactly as a thrown legacy read kept it closed.
  Future<HcReadOutcome<List<HrSample>>> _hrOutcomeOrEmpty(
      String today) async {
    try {
      return await hc.readHeartRateSamplesWithOutcome(today);
    } catch (_) {
      return HcReadOutcome<List<HrSample>>(
          value: const [], errorCode: 'HR_SAMPLES_READ_FAILED');
    }
  }

  Future<int?> _caloriesOrNull(String today) async {
    try {
      return await hc.readActiveCalories(today);
    } catch (_) {
      return null;
    }
  }

  Future<int?> _sleepOrNull(String today) async {
    try {
      return await hc.readSleepMinutes(today);
    } catch (_) {
      return null;
    }
  }

  /// Count only confirmed logs (or the last confirmed same-account list)
  /// with the local durable outbox overlay. Null means the count is unknown.
  Future<int?> _todayLogCount() async {
    try {
      final today = _dateStr(DateTime.now());
      // A signed-out device has no authenticated log count. Do not start
      // the credentials lock or touch account storage when no token exists.
      if ((await backend.readToken())?.trim().isNotEmpty != true) return null;
      final session = await backend.captureCoachActionSession();
      if (session == null) return null;
      final owner = session.owner;
      final pull = await backend.fetchSyncPull();
      if (await backend.captureCoachActionSession() != session) return null;
      final raw = pull?['entries'];
      final outbox = LogEntryOutbox.instance;
      final canMerge = outbox.ownerEmail == owner.trim().toLowerCase() &&
          outbox.isLoaded && outbox.hasPending;
      if (raw is List && !canMerge) {
        return OfflineSyncSnapshot.logTimestamps(raw)
            .where((t) => _dateStr(DateTime.fromMillisecondsSinceEpoch(t)) == today).length;
      }
      final entries = raw is List
          ? OfflineSyncSnapshot.decodeMorningScoreSources(raw, const []).entries
          : await OfflineSyncSnapshot.instance.entries(owner: owner);
      if (entries == null || await backend.captureCoachActionSession() != session) return null;
      final merged = canMerge ? outbox.merge(entries) : entries;
      final count = merged.where((e) => _dateStr(DateTime.fromMillisecondsSinceEpoch(e.timestamp)) == today).length;
      final savedAt = OfflineSyncSnapshot.instance.savedAt;
      if (raw is! List && count == 0 && (savedAt == null || _dateStr(savedAt) != today)) return null;
      return count;
    } catch (_) {
      return null;
    }
  }

  /// 7-day snapshot for one metric, oldest → today, device-local dates.
  ///
  /// HC Grant Hardening §3.4 — each Health Connect metric loads
  /// behind the gate for ITS OWN permission set (the report map's
  /// sets for the union metrics; READ_BLOOD_PRESSURE for the BP
  /// half): a metric whose set is verified missing renders the
  /// native empty state for THAT metric only, and an unknown grant
  /// layer attempts (the union fails closed per metric). Logs/
  /// habits/manual-BP and the Morning Score (Daily Ranking
  /// entries) come from the backend when a session token exists.
  /// Logs reports a failed pull to the card so it can keep its saved week.
  Future<WeeklySnapshotMetricData> loadSnapshot(SnapshotMetric metric) async {
    final window = sevenDayWindow();
    final dateStrs = [for (final w in window) w.dateStr];
    final labels = [for (final w in window) w.dayLabel];
    // Logs is server data and never depends on Health Connect.
    if (metric == SnapshotMetric.logs) {
      final pull = await backend.fetchSyncPull();
      final entries = pull?['entries'];
      if (entries is! List) throw StateError('Logs sync unavailable');
      return buildLogsMetric(
          dateStrs, labels, OfflineSyncSnapshot.logTimestamps(entries));
    }
    if (metric == SnapshotMetric.habitCompletion) {
      final habits = await backend.fetchHabitsOrNull();
      if (habits == null) throw StateError('Habit sync unavailable');
      return buildHabitsMetric(dateStrs, labels, habits, true);
    }
    if (metric == SnapshotMetric.morningScore) {
      if (!await _loggedIn()) {
        return buildMorningScoreMetric(dateStrs, labels, const {});
      }
      final pull = await backend.fetchSyncPull();
      final entries = pull?['entries'];
      final categories = pull?['categories'];
      if (entries is! List || categories is! List) {
        throw StateError('Morning Score sync unavailable');
      }
      final sources = OfflineSyncSnapshot.decodeMorningScoreSources(entries, categories);
      return buildMorningScoreMetric(dateStrs, labels,
          deriveFeelingByDay(sources.entries, sources.categories));
    }
    if (metric == SnapshotMetric.bloodPressure ||
        metric == SnapshotMetric.calories) {
      return loadHomeSnapshot(metric);
    }
    final snapshot = await hc.probeAvailability();
    final missing = _missingForGates(snapshot);
    // The HC attempt verdict for THIS metric's load (BP decides
    // its own below — only its HC half is gated).
    final bool hcAttempt = switch (metric) {
      SnapshotMetric.sleepHours =>
        hcShouldAttemptRead(sleepPermissions, missing),
      SnapshotMetric.restingHeartRate => hcShouldAttemptRead(
          reportMetricPermissions[HistoryMetric.restingHr]!, missing),
      SnapshotMetric.hrSpikes =>
        hcShouldAttemptRead(heartPermissions, missing),
      SnapshotMetric.calories => false, // handled above by exact total read
      _ => false,
    };
    if (!hcAttempt) return emptyMetricData(metric);
    // R70 WS1b — a snapshot load that attempts an HC metric also
    // feeds the history store (throttled, fire-and-forget; the
    // load below is fail-soft and never throws past its honest
    // empty states). HC Grant Hardening §3.4: the trigger follows
    // the attempt, not a global verdict.
    if (hcAttempt) _triggerHistoryCapture();
    try {
      switch (metric) {
        case SnapshotMetric.sleepHours:
          // R70 WS2 — local-first union (store ∪ fresh HC range
          // read) instead of 7 per-day bridge reads; the builder
          // and its zero rule are unchanged, so identical inputs
          // render identical output.
          final union =
              await _snapshotUnion(HistoryMetric.sleep, dateStrs);
          return buildSleepMetric(dateStrs, labels, union.sleepMinutes);
        case SnapshotMetric.restingHeartRate:
          final union =
              await _snapshotUnion(HistoryMetric.restingHr, dateStrs);
          return buildRestingHrMetric(dateStrs, labels, union.restingHr);
        case SnapshotMetric.hrSpikes:
          // R70 WS2 — spike counts come from the union (the store's
          // counts are the readSpikeCounts bridge rule, the same
          // computation WS1's capture stores). Only an examined
          // day can supply a zero; missing dates stay unknown.
          final union =
              await _snapshotUnion(HistoryMetric.spikes, dateStrs);
          // Founder, Dec 18 2026: Home's spikes must be the spikes
          // the Heart screen shows. Heart's examined count wins over
          // the capture walk's for every day Heart has one.
          final spikes = <String, int>{
            ...union.spikes,
            ...await _heartSpikeCounts(dateStrs),
          };
          return buildSpikesMetric(dateStrs, labels, spikes,
              preserveUnknownDays: true);
        case SnapshotMetric.calories:
        case SnapshotMetric.logs:
        case SnapshotMetric.habitCompletion:
        case SnapshotMetric.bloodPressure:
        case SnapshotMetric.morningScore:
          throw StateError('Metric is handled before the shared Health Connect probe');
      }
    } catch (_) {
      return emptyMetricData(metric);
    }
  }

  /// Home's explicit owner binds its persisted total-calorie and BP weeks.
  Future<WeeklySnapshotMetricData> loadHomeSnapshot(
      SnapshotMetric metric, {String? owner}) async {
    if (metric == SnapshotMetric.calories) {
      final window = sevenDayWindow();
      final dates = [for (final day in window) day.dateStr];
      final labels = [for (final day in window) day.dayLabel];
      final store = OfflineSyncSnapshot.instance;
      final ticket = store.beginSnapshotTotalCalories(owner);
      Map<String, int>? cached() => store.peekSnapshotTotalCalories(owner, dates);
      try {
        final snapshot = await hc.probeAvailability();
        if (!hcShouldAttemptRead(const {
          'android.permission.health.READ_TOTAL_CALORIES_BURNED'
        }, _missingForGates(snapshot))) {
          return emptyMetricData(metric);
        }
        // Same total-energy aggregate as the exact Home ring.
        // Today is capped at now by the native bridge, rather than
        // including future BMR. Do not fall back to active calories.
        final result = await hc.readTotalCaloriesHistoryWithOutcome(7)
            .timeout(HealthConnectService.readTimeout);
        if (result.errorCode != null || result.partialCode != null) {
          final saved = cached();
          return saved == null ? emptyMetricData(metric) :
              buildCaloriesMetric(dates, labels, saved);
        }
        final values = <String, int>{
          for (final row in result.value)
            if (dates.contains(row.date) && row.kcal > 0) row.date: row.kcal,
        };
        if (ticket != null && !store.isSnapshotTotalCaloriesCurrent(owner, ticket)) {
          return emptyMetricData(metric);
        }
        unawaited(store.saveSnapshotTotalCalories(owner, ticket, values, dates));
        return buildCaloriesMetric(dates, labels, values);
      } catch (_) {
        final saved = cached();
        return saved == null ? emptyMetricData(metric) :
            buildCaloriesMetric(dates, labels, saved);
      }
    }
    if (metric != SnapshotMetric.bloodPressure) return loadSnapshot(metric);
    final store = OfflineSyncSnapshot.instance;
    final ticket = store.beginSnapshotBloodPressure(owner);
    final now = DateTime.now();
    final window = sevenDayWindow();
    Future<List<BpRecord>?> phone() async {
      final snapshot = await hc.probeAvailability();
      if (!hcShouldAttemptRead(bloodPressurePermissions, _missingForGates(snapshot))) {
        return const [];
      }
      return hc.readConfirmedBloodPressure(7);
    }
    Future<List<BpRecord>?> manual() async {
      if (!await _loggedIn()) return null;
      return backend.fetchConfirmedManualBpLogs();
    }
    Future<List<BpRecord>?> safely(Future<List<BpRecord>?> Function() work) async {
      try {
        return await work().timeout(HealthConnectService.readTimeout);
      } catch (_) {
        return null;
      }
    }
    final (hcRecords, manualRecords) = await (safely(phone), safely(manual)).wait;
    final records = [...?hcRecords, ...?manualRecords];
    if (hcRecords == null || manualRecords == null) {
      // Keep an existing complete chart if one source briefly fails.
      if (store.peekSnapshotBloodPressure(owner, now) != null || records.isEmpty) {
        throw StateError('Full blood pressure refresh unavailable');
      }
      // Real partial readings may paint, but never overwrite the saved week.
    } else {
      unawaited(store.saveSnapshotBloodPressure(owner, ticket, records, now));
    }
    return buildBpMetric([for (final day in window) day.dateStr],
        [for (final day in window) day.dayLabel], records);
  }

  /// PACKAGE WSNAP (Dec 9, 2026) — the coverage type each
  /// store-backed snapshot metric's capture leg marks.
  static String _coverageTypeFor(HistoryMetric metric) => switch (metric) {
        HistoryMetric.sleep => 'sleep',
        HistoryMetric.restingHr => 'restingHr',
        HistoryMetric.spikes => 'spikeCounts',
        HistoryMetric.calories => 'calories',
        HistoryMetric.hrv => 'hrv',
      };

  /// The store-backed union metric behind [metric], or null for the
  /// backend-sourced metrics (logs, habits, BP, Morning Score).
  static HistoryMetric? _historyMetricFor(SnapshotMetric metric) =>
      switch (metric) {
        SnapshotMetric.sleepHours => HistoryMetric.sleep,
        SnapshotMetric.restingHeartRate => HistoryMetric.restingHr,
        SnapshotMetric.hrSpikes => HistoryMetric.spikes,
        _ => null,
      };

  /// Whether a store row carries [metric]'s own field (the
  /// union's per-field due rule, shared with snapshotFetchDays).
  static bool _storeRowHasMetric(DailyBiometrics? row, HistoryMetric metric) {
    if (row == null) return false;
    return switch (metric) {
      HistoryMetric.restingHr => row.restingHrBpm != null,
      HistoryMetric.sleep => row.sleepMinutes != null,
      HistoryMetric.calories => row.caloriesKcal != null,
      HistoryMetric.spikes => row.spikeCount != null,
      HistoryMetric.hrv => row.hrvRmssdMs != null,
    };
  }

  /// PACKAGE WSNAP — the HC fetch window (days ending today) the
  /// snapshot refresh needs for [metric] over the 7-day [dateStrs]:
  /// the span to the oldest DUE day, where a day is due when the
  /// shared due rule ([hcDueDays] over [coverage]'s marks — today is
  /// always due; a past day is due until a clean read lands ≥ 24 h
  /// after its end) says so, OR when the store holds no row for it
  /// at all. The window-shaped HC range APIs cannot address single
  /// days, so the span to the oldest due day is the scoping the API
  /// allows (the same rule the background pass applies). With no
  /// marks (cold coverage store) every day is due → the full 7.
  int snapshotFetchDays(HistoryMetric metric, List<String> dateStrs,
      {DateTime? now}) {
    final at = now ?? DateTime.now();
    final due = <String>{
      ...hcDueDays(
        marks: coverage.marks,
        type: _coverageTypeFor(metric),
        now: at,
        sweepDays: dateStrs.length,
      ),
      // VERA-WSNAP revision (Dec 9, 2026): the missing test is
      // per-FIELD, matching the union's due rule — a day whose
      // store row lacks this metric's field is due for this
      // metric (a sibling-only row cannot satisfy it), so the
      // fetch window never undershoots the union's due span.
      for (final d in dateStrs)
        if (!_storeRowHasMetric(historyQueries.store.peekDay(d), metric)) d,
    }.toList()
      ..sort();
    final span = hcDueSpanDays(dueDays: due, now: at);
    // Today is always due, so the span is ≥ 1; clamp defensively.
    return span.clamp(1, dateStrs.length);
  }

  /// PACKAGE WSNAP — the bounded, due-scoped snapshot union: reads
  /// HC only back to the oldest due day ([snapshotFetchDays]), under
  /// the per-read [HealthConnectService.readTimeout] and the
  /// [snapshotUnionBudget], and returns without awaiting the
  /// store's merge → disk persist (the merge still runs).
  Future<HistoryUnion> _snapshotUnion(
      HistoryMetric metric, List<String> dateStrs) {
    // loadRange over the SAME 7-day window loadDays(7) used (the
    // window's own oldest/newest dates), so the opt-in
    // [awaitStoreRefresh] stays off loadDays' override surface.
    return historyQueries.loadRange(
      startDate: dateStrs.first,
      endDate: dateStrs.last,
      metrics: {metric},
      readTimeout: HealthConnectService.readTimeout,
      unionBudget: snapshotUnionBudget,
      maxFetchDays: snapshotFetchDays(metric, dateStrs),
      awaitStoreRefresh: false,
    );
  }

  /// PACKAGE WSNAP — store-first paint: the 7-day snapshot for
  /// [metric] built SYNCHRONOUSLY from what [HealthHistoryStore]
  /// already holds in memory ([HealthHistoryStore.peekDay] — no
  /// warm, no disk read, no Health Connect call), through the SAME
  /// builders [loadSnapshot] uses. The store is warmed pre-frame by
  /// main.dart's bootstrap and is persisted, so this paints a cold
  /// open's week from disk-backed data.
  ///
  /// Null — the caller runs its normal loading flow — when the
  /// metric is backend-sourced, the store is not warmed yet, or the
  /// store holds no value for this metric on any of the 7 days (so
  /// nothing here ever paints a fabricated week).
  WeeklySnapshotMetricData? peekLocalSnapshot(SnapshotMetric metric,
      {String? owner}) {
    if (metric == SnapshotMetric.calories) {
      final window = sevenDayWindow();
      final dates = [for (final day in window) day.dateStr];
      final labels = [for (final day in window) day.dayLabel];
      final totals = OfflineSyncSnapshot.instance.peekSnapshotTotalCalories(owner, dates);
      return totals == null ? null : buildCaloriesMetric(dates, labels, totals);
    }
    if (metric == SnapshotMetric.logs) {
      final local = OfflineSyncSnapshot.instance.peekLogWeek(owner);
      if (local == null) return null;
      final window = sevenDayWindow();
      return buildLogsMetric(
        [for (final day in window) day.dateStr],
        [for (final day in window) day.dayLabel],
        local.timestamps,
        lastSyncedAt: local.syncedAt,
      );
    }
    if (metric == SnapshotMetric.habitCompletion ||
        metric == SnapshotMetric.morningScore ||
        metric == SnapshotMetric.bloodPressure) {
      final local = OfflineSyncSnapshot.instance;
      final window = sevenDayWindow();
      final dates = [for (final day in window) day.dateStr];
      final labels = [for (final day in window) day.dayLabel];
      if (metric == SnapshotMetric.habitCompletion) {
        final habits = local.peekSnapshotHabits(owner);
        return habits == null ? null : buildHabitsMetric(dates, labels, habits, true);
      }
      if (metric == SnapshotMetric.bloodPressure) {
        final records = local.peekSnapshotBloodPressure(owner, DateTime.now());
        return records == null ? null : buildBpMetric(dates, labels, records);
      }
      final sources = local.peekSnapshotMorningScore(owner);
      if (sources == null) return null;
      return buildMorningScoreMetric(dates, labels,
          deriveFeelingByDay(sources.entries, sources.categories));
    }
    final hm = _historyMetricFor(metric);
    if (hm == null) return null;
    final store = historyQueries.store;
    final requestedOwner = owner?.trim().toLowerCase();
    if (!store.isWarmed ||
        (requestedOwner != null && requestedOwner.isNotEmpty &&
            store.ownerStamp.email != requestedOwner)) {
      return null;
    }
    try {
      final window = sevenDayWindow();
      final dateStrs = [for (final w in window) w.dateStr];
      final labels = [for (final w in window) w.dayLabel];
      int? valueOf(DailyBiometrics row) => switch (hm) {
            HistoryMetric.sleep => row.sleepMinutes,
            HistoryMetric.restingHr => row.restingHrBpm,
            HistoryMetric.spikes => row.spikeCount,
            HistoryMetric.calories => row.caloriesKcal,
            HistoryMetric.hrv => null,
          };
      final values = <String, int>{};
      for (final d in dateStrs) {
        final row = store.peekDay(d);
        final v = row == null ? null : valueOf(row);
        // The store's zero rule already holds (biometric 0 never
        // stored; a spike count of 0 is real) — re-applied here.
        if (v == null) continue;
        if (hm != HistoryMetric.spikes && v <= 0) continue;
        values[d] = v;
      }
      if (values.isEmpty) return null;
      final data = switch (hm) {
        HistoryMetric.sleep => buildSleepMetric(dateStrs, labels, values),
        HistoryMetric.restingHr =>
          buildRestingHrMetric(dateStrs, labels, values),
        HistoryMetric.spikes => buildSpikesMetric(dateStrs, labels, values,
            preserveUnknownDays: true),
        HistoryMetric.calories =>
          buildCaloriesMetric(dateStrs, labels, values),
        HistoryMetric.hrv => null,
      };
      if (data == null || data.isEmpty) return null;
      return data;
    } catch (_) {
      return null;
    }
  }

  /// Streak pair from the backend; nulls when logged out or on any
  /// failure — the streak row renders "--".
  ///
  /// C-02 — the result carries the success bit (the same distinction
  /// [loadStreakRecord] already makes via `fetchStreakRecord`): a
  /// failed pull reports `succeeded: false` with null counters,
  /// while a successful pull of a profile with no streak fields is
  /// a confirmed-empty streak (`succeeded: true`, nulls). Callers
  /// that CACHE the pair must skip the cache write on failure —
  /// nulls produced by a failure are not data and must never
  /// overwrite the last known streak.
  Future<({bool succeeded, int? current, int? best})> loadStreak() async {
    try {
      final rec = await backend.fetchStreakRecord();
      return (
        succeeded: rec.succeeded,
        current: rec.current,
        best: rec.best
      );
    } catch (_) {
      return (succeeded: false, current: null, best: null);
    }
  }

  /// The full authoritative streak record (VC 100115); a failed
  /// pull reports `succeeded: false` so the streak store never
  /// fabricates a run from silence.
  Future<
      ({
        bool succeeded,
        int? current,
        int? best,
        String? stateJson,
        int? purchasedFreezes
      })> loadStreakRecord() async {
    try {
      // Field-mapped (not returned directly): fetchStreakRecord's
      // record also carries gemBalance, which this pinned shape
      // deliberately omits — existing test fakes construct it.
      final rec = await backend.fetchStreakRecord();
      return (
        succeeded: rec.succeeded,
        current: rec.current,
        best: rec.best,
        stateJson: rec.stateJson,
        purchasedFreezes: rec.purchasedFreezes,
      );
    } catch (_) {
      return (
        succeeded: false,
        current: null,
        best: null,
        stateJson: null,
        purchasedFreezes: null
      );
    }
  }

  /// The server gem balance from the same sync pull
  /// (jot-server PR #41: profile `gem_balance`). Null on any
  /// failure — callers keep the last server value, never a guess.
  Future<int?> loadGemBalance() async {
    try {
      final rec = await backend.fetchStreakRecord();
      return rec.succeeded ? rec.gemBalance : null;
    } catch (_) {
      return null;
    }
  }

  /// Push one settled streak record back to the profile
  /// (VC 100115). False on any failure — the local record stays
  /// strictly newer and re-pushes on the next settle.
  /// [purchasedFreezes] rides along only when the settle consumed
  /// a purchased freeze (streak upgrade A2).
  Future<bool> pushStreakRecord(int current, int best, String stateJson,
      {int? purchasedFreezes}) async {
    try {
      return await backend.pushStreakRecord(current, best, stateJson,
          purchasedFreezes: purchasedFreezes);
    } catch (_) {
      return false;
    }
  }
}

String _dateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
