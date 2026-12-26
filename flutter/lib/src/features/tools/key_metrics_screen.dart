import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:tabs_lab/src/data/hc_availability.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/withings_health_connect_service.dart';
import 'package:tabs_lab/src/features/connections/withings_readings_screen.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/features/tools/tool_profile_read.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Key Metrics — Flutter port of the native `KeyMetricsScreen.kt`.
///
/// Round 48 — completed to full native parity. Native action surface:
/// - App-bar date line for the selected date.
/// - Last-7-days selector row (a day is tappable only when it has
///   data — native checks its historical HR / sleep / calories sets;
///   today is always tappable).
/// - Calendar picker (same selectability rule + never a future date)
///   → loads that date's metrics (`fetchMetricsForDate`).
/// - Export Biometrics CSV dialog: range radio (7 / 30 / 90 / 180
///   days / All Time), "Include Heart Rate Spikes" switch (forced off
///   and disabled for All Time, exactly like native), Export →
///   builds the native CSV and hands it to the bridge, which writes
///   it to Downloads and opens the share sheet (native
///   `exportMetricsCsvAsync`).
/// - The six native tiles, in native order: Heart Rate, Weight,
///   Breathing Rate, Blood Oxygen, Resting HR, HRV. (The round-18
///   port's extra "Active Calories" tile is NOT a native Key Metrics
///   tile and is removed; its placeholder "Not synced on this build"
///   tiles are now real reads.)
///
/// Data per date (Health Connect via the bridge, all guarded with
/// timeouts so a wedged channel can never hang the screen):
/// - Heart Rate: daytime (7am–11pm) average of the day's intraday
///   samples (founder rule); falls back to the profile's
///   `todayAvgHr` for today only.
/// - Weight: latest Health Connect weight, else the profile's
///   `weightKg` (native's profile-weight fallback), shown in lbs.
/// - Breathing Rate / Blood Oxygen / HRV: the Round 48 bridge reads
///   (ports of the native HealthConnectManager functions).
/// - Resting HR: the day's resting-HR record, with the resting-HR
///   history as fallback.
///
/// Founder's data rules: a biometric 0 is a failed read (never shown
/// or averaged), missing values render as "--"/"No Data Recorded",
/// and the native "calculated at night" note shows on today's tile
/// when Breathing Rate / Blood Oxygen / HRV have no reading yet.
class KeyMetricsScreen extends StatefulWidget {
  final TabsBackend? backend;
  final HealthConnectService? healthConnect;

  /// R70 WS2 — injectable union reader (store ∪ fresh HC). Null in
  /// production (built from [healthConnect]).
  final HealthHistoryQueries? historyQueries;

  /// Test seam for the already-warmed account-bound offline store. The
  /// metrics screen never reads or writes profile snapshots.
  final OfflineSyncSnapshot? snapshot;
  final SessionStore? withingsSessions;
  final WithingsHealthConnectService? withingsReadingsService;

  const KeyMetricsScreen(
      {super.key, this.backend, this.healthConnect, this.historyQueries, this.snapshot,
      this.withingsSessions, this.withingsReadingsService});

  @override
  State<KeyMetricsScreen> createState() => _KeyMetricsScreenState();
}

/// Keys for the six day reads, used by the per-metric load gate.
const String _mHr = 'hr';
const String _mWeight = 'weight';
const String _mBreathing = 'breathing';
const String _mOxygen = 'oxygen';
const String _mResting = 'resting';
const String _mHrv = 'hrv';
const List<String> _allMetrics = [
  _mHr, _mWeight, _mBreathing, _mOxygen, _mResting, _mHrv,
];

class _MetricsData {
  final int? avgHr;
  final double? weightLbs;
  final double? breathingRate;
  final double? bloodOxygen;
  final int? restingHr;
  final double? hrv;
  final bool hcConnected;
  final Set<String> unavailable;

  const _MetricsData({
    this.avgHr,
    this.weightLbs,
    this.breathingRate,
    this.bloodOxygen,
    this.restingHr,
    this.hrv,
    this.hcConnected = false,
    this.unavailable = const {},
  });

  bool get hasValue => avgHr != null || weightLbs != null ||
      breathingRate != null || bloodOxygen != null || restingHr != null || hrv != null;

  /// Compose only fresh profile fallbacks at render time. The per-date
  /// cache continues to store LOCAL measurements only, even if the
  /// profile arrives later or fails.
  _MetricsData withProfile(Map<String, dynamic>? profile, bool today) {
    final kg = profile?['weightKg'];
    return _MetricsData(
      avgHr: avgHr ?? (today ? nonZeroInt(profile?['todayAvgHr']) : null),
      weightLbs: weightLbs ?? (kg is num && kg > 0 ? kg.toDouble() * 2.20462 : null),
      breathingRate: breathingRate,
      bloodOxygen: bloodOxygen,
      restingHr: restingHr,
      hrv: hrv,
      hcConnected: hcConnected,
      unavailable: unavailable,
    );
  }
}

class _KeyMetricsScreenState extends State<KeyMetricsScreen>
    with WidgetsBindingObserver {
  late final TabsBackend _backend = widget.backend ?? TabsBackend();
  // Keep one bridge instance for the six-read batch's error-code claim
  // protocol; default construction must not replace it between reads.
  late final HealthConnectService _hc = widget.healthConnect ?? HealthConnectService();



  /// R70 WS2 — one union reader instance for the screen, so its
  /// per-metric failure tracking (the service's error code) always
  /// refers to the same HealthConnectService the union reads from.
  late final HealthHistoryQueries _queries = widget.historyQueries ??
      HealthHistoryQueries(hc: widget.healthConnect ?? HealthConnectService());

  /// Union analogue of [_readGuarded]: a timed-out / throwing load,
  /// or one whose result names failed metrics, reports failed —
  /// a failed history read must never masquerade as empty history.
  Future<({HistoryUnion? value, bool failed})> _unionGuarded(
      Future<HistoryUnion> Function() call,
      {Duration timeout = const Duration(seconds: 10)}) async {
    try {
      final value = await call().timeout(timeout);
      return (value: value, failed: value.failedMetrics.isNotEmpty);
    } catch (_) {
      return (value: null, failed: true);
    }
  }

  bool _profileLoading = true;

  /// Per-metric load gate. Tiles for metrics still in flight render
  /// their loading state; every other tile paints the moment its own
  /// read lands, so the screen is never held behind the slowest of
  /// the six reads (and never behind the whole batch).
  Set<String> _pending = _allMetrics.toSet();

  /// Partial paints are applied under an account fence, so two can
  /// resolve out of order. A stale snapshot must never overwrite a
  /// newer one.
  int _partialSeq = 0;
  bool _localBusy = true;
  bool _restingFallbackLoading = false;
  bool _exporting = false;
  int _loadTicket = 0;
  int _withingsEvidenceTicket = 0;
  bool _withingsDetected = false;
  bool _withingsForeground = true;
  late final _withingsSessions = widget.withingsSessions ?? SessionStore();
  ToolProfileRead? _scope;
  _MetricsData _data = const _MetricsData();
  String? _error;
  DateTime _selectedDate = DateTime.now();

  /// HC Grant Hardening §3.4 — the availability snapshot probed
  /// once per [_load]; every HC read on this screen gates on ITS
  /// OWN permission set against it (see [_attempted]), and date
  /// changes reuse the stored snapshot — no re-probe per date.
  HcAvailability? _grantSnapshot;

  /// Whether at least one of this screen's HC reads is attempted
  /// under the stored snapshot — the value [_MetricsData.hcConnected]
  /// carries now ("any HC read attempted", never the old global
  /// all-15 verdict).
  bool get _anyHcAttempt {
    final missing = _grantSnapshot?.missingIfKnown;
    return hcShouldAttemptRead(heartPermissions, missing) ||
        hcShouldAttemptRead(
            reportMetricPermissions[HistoryMetric.restingHr]!, missing) ||
        hcShouldAttemptRead(weightPermissions, missing) ||
        hcShouldAttemptRead(respiratoryRatePermissions, missing) ||
        hcShouldAttemptRead(oxygenSaturationPermissions, missing) ||
        hcShouldAttemptRead(hrvPermissions, missing);
  }

  /// Dates (yyyy-MM-dd) known to have data, from the history reads —
  /// drives the day-selector / calendar selectability like native.
  Set<String> _datesWithData = const {};
  Map<String, dynamic>? _profile;
  bool _usingSavedProfile = false;
  HistoryUnion? _storedUnion;
  Future<({HistoryUnion? value, bool failed})>? _storedHistory;
  Future<void>? _dateWorker;
  final Map<String, _MetricsData> _perDateCache = {};

  String get _selectedKey => _dateStr(_selectedDate);
  bool get _isTodaySelected => _selectedKey == _dateStr(DateTime.now());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    ++_withingsEvidenceTicket;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _withingsForeground = false;
      ++_withingsEvidenceTicket;
      if (_withingsDetected && mounted) {
        setState(() => _withingsDetected = false);
      }
      return;
    }
    _withingsForeground = true;
    final scope = _scope;
    if (scope != null) unawaited(_checkWithings(scope, _loadTicket));
  }

  /// The OS does not expose a Withings account/link status to Tabs.
  /// A bounded, source-attributed recent record is the same evidence
  /// used by the connection picker, not the generic HC permission grant.
  /// No persisted flag or selected-date reading is used as proof.
  Future<bool> _checkWithings(ToolProfileRead scope, int ticket) async {
    if (_hc.isIOS || !_withingsForeground) return false;
    final evidenceTicket = ++_withingsEvidenceTicket;
    bool stillChecking() => mounted && _withingsForeground &&
        ticket == _loadTicket && evidenceTicket == _withingsEvidenceTicket;
    if (!await _current(scope, ticket) || !stillChecking()) return false;
    final owner = await readWithingsOwner(_withingsSessions);
    if (!stillChecking()) return false;
    final evidence = owner == null ? RecentTrackerEvidence.unverified :
        await _hc.readRecentTrackerEvidence('withings');
    if (!stillChecking() || !await _current(scope, ticket)) return false;
    final currentOwner = await readWithingsOwner(_withingsSessions);
    if (!stillChecking()) return false;
    final detected = owner != null && currentOwner == owner &&
        evidence == RecentTrackerEvidence.detected;
    if (_withingsDetected != detected) {
      setState(() => _withingsDetected = detected);
    }
    return detected;
  }

  /// Vera F5 (fix round): a guarded Health Connect read that does
  /// NOT swallow the failure signal. The service fails closed
  /// (empty list / null) and records the failure in
  /// [HealthConnectService.lastReadErrorCode]; the old `_guarded`
  /// dropped that, so a timed-out or failed read was
  /// indistinguishable from a genuinely-empty day. This wrapper:
  /// - clears the recorded code before the call (the service keeps
  ///   it sticky across successes — the Heart screen's reset rule),
  /// - reports `failed: true` when the call throws / times out, or
  ///   when the service recorded an error code during the call,
  /// - reports `failed: false` for a clean return, INCLUDING a
  ///   genuinely-empty / null result.
  Future<({T? value, bool failed})> _readGuarded<T>(
      Future<T> Function() call) async {
    _hc.lastReadErrorCode = null;
    try {
      final value = await call().timeout(const Duration(seconds: 10));
      return (value: value, failed: _hc.lastReadErrorCode != null);
    } catch (_) {
      return (value: null, failed: true);
    }
  }

  /// Concurrent-batch analogue of [_readGuarded], used by
  /// [_loadDate]: the caller clears
  /// [HealthConnectService.lastReadErrorCode] (and, B-01,
  /// [HealthConnectService.lastPartialErrorCode]) ONCE before the
  /// batch starts, and each read CLAIMS the recorded code in its own
  /// completion continuation (reads it, then clears it) instead of
  /// clearing up front — clearing per read would erase a concurrent
  /// read's failure signal before its owner could see it. Platform
  /// replies are delivered one message at a time and Dart
  /// microtasks (these continuations) flush between messages, so
  /// the first continuation to run after a code is set belongs to
  /// the read that set it in the original injected service seam.
  /// Production requests now each own their diagnostic slots, so a
  /// late reply or a sibling cannot overwrite the failure signal.
  /// A throwing / timed-out read still reports failed via the
  /// catch, and only for itself.
  Future<({T? value, bool failed})> _readGuardedClaim<T>(
      HealthConnectService reader, Future<T> Function() call) async {
    if (widget.healthConnect == null) {
      reader.lastReadErrorCode = null;
      reader.lastPartialErrorCode = null;
    }
    try {
      final value = await call().timeout(const Duration(seconds: 10));
      final failed = reader.lastReadErrorCode != null;
      if (failed) reader.lastReadErrorCode = null;
      // B-01: a PARTIAL signal is claimed the same way and counts
      // as failed FOR CACHE ADMISSION — a partial HR read (some
      // chunks missing) must not let the assembled result enter
      // _perDateCache as if it were a clean read (mirrors the
      // health_repository.dart write-through gate, which requires
      // BOTH codes null). The value itself is still returned and
      // displayed exactly as before; only the session caching of
      // the result changes.
      final partial = reader.lastPartialErrorCode != null;
      if (partial) reader.lastPartialErrorCode = null;
      return (value: value, failed: failed || partial);
    } catch (_) {
      return (value: null, failed: true);
    }
  }

  /// HC Grant Hardening §3.4 — a per-read gate over
  /// [_readGuardedClaim]: when [permissions] is verified missing
  /// under the stored snapshot, the read never starts and reports
  /// its honest empty value as a clean (non-failed) result; an
  /// unknown grant layer attempts, exactly like the claim read.
  Future<({T? value, bool failed})> _attempted<T>(Set<String> permissions,
      Future<T> Function(HealthConnectService) call, T emptyValue,
      {bool anySufficient = false}) {
    if (!hcShouldAttemptRead(permissions, _grantSnapshot?.missingIfKnown,
        anySufficient: anySufficient)) {
      return Future.value((value: emptyValue, failed: false));
    }
    // Scalar bridge errors use instance-wide slots. A private reader per
    // production request prevents both parallel and timed-out predecessor
    // calls from misattributing errors. All readers use the same channel;
    // constructing one doesn't issue a provider request.
    final reader = widget.healthConnect ?? HealthConnectService();
    return _readGuardedClaim(reader, () => call(reader));
  }

  /// Soft budget for the screen's fresh history refresh, with the
  /// outer guard just past it. A union that runs over its budget
  /// returns the stored rows it already has; the outer guard throws
  /// the whole union away, so the guard must never be the shorter
  /// of the two (it was: a flat 10s outer guard over an unbounded
  /// union, which on a device whose Health Connect reads are slow
  /// discarded the stored history every time — no selectable days,
  /// no resting-HR fallback).
  static const _historyBudget = Duration(seconds: 25);

  /// The export's deeper read gets its own, longer pair.
  static const _exportBudget = Duration(seconds: 90);

  static const _unavailable =
      'Could not load your metrics. Check your connection and try again.';

  void _clearView(int ticket) {
    if (!mounted || ticket != _loadTicket) return;
    // Invalidate BOTH independent branches. A delayed profile or device
    // result from the departing account cannot repopulate this screen.
    _loadTicket++;
    ++_withingsEvidenceTicket;
    _withingsDetected = false;
    _scope = null;
    _perDateCache.clear();
    _storedUnion = null;
    _storedHistory = null;
    _dateWorker = null;
    _usingSavedProfile = false;
    setState(() {
      _data = const _MetricsData();
      _profile = null;
      _grantSnapshot = null;
      _datesWithData = const {};
      _profileLoading = false;
      _localBusy = false;
      _restingFallbackLoading = false;
      _pending = const {};
      _error = _unavailable;
    });
  }

  Future<bool> _current(ToolProfileRead scope, int ticket) async {
    if (!mounted || ticket != _loadTicket) return false;
    final current = await scope.isCurrent;
    if (!mounted || ticket != _loadTicket) return false;
    if (!current) _clearView(ticket);
    return current;
  }

  /// Profile fetch runs independently of the device bridge and only adds
  /// known fallback values. It can never clear the local measurement grid.
  Future<void> _refreshProfile(ToolProfileRead scope, int ticket,
      {bool invalidate = false}) async {
    Map<String, dynamic>? profile;
    try {
      if (invalidate) _backend.invalidateSyncPull();
      profile = await scope.fetch();
    } catch (_) {}
    if (!await _current(scope, ticket)) return;
    if (!mounted) return;
    setState(() {
      if (profile != null) {
        _profile = profile;
        _usingSavedProfile = false;
      }
      _profileLoading = false;
      _error = profile == null ? _unavailable : null;
    });
  }

  Future<void> _retryProfile() async {
    final scope = _scope;
    final ticket = _loadTicket;
    if (scope == null || _profileLoading) return;
    if (!await _current(scope, ticket)) return;
    if (!mounted) return;
    setState(() {
      _profileLoading = true;
      _error = null;
    });
    await _refreshProfile(scope, ticket, invalidate: true);
  }

  Future<void> _load() async {
    final ticket = ++_loadTicket;
    ++_withingsEvidenceTicket;
    _withingsDetected = false;
    _scope = null;
    _perDateCache.clear();
    _storedUnion = null;
    _storedHistory = null;
    _dateWorker = null;
    _usingSavedProfile = false;
    setState(() {
      _localBusy = true;
      _restingFallbackLoading = false;
      _profileLoading = true;
      _pending = _allMetrics.toSet();
      _profile = null;
      _data = const _MetricsData();
      _datesWithData = const {};
      _error = null;
    });
    ToolProfileRead scope;
    try {
      scope = await ToolProfileRead.start(_backend, snapshot: widget.snapshot);
    } catch (_) {
      _clearView(ticket);
      return;
    }
    if (!await _current(scope, ticket)) return;
    _scope = scope;
    if (scope.cached != null) {
      setState(() {
        _profile = scope.cached;
        _usingSavedProfile = true;
      });
    }

    // Dispatch both chains under the same account fence. Neither chain
    // waits for the other; local data is visible even on a stalled pull.
    unawaited(_refreshProfile(scope, ticket));
    final grant = await _guarded(() => _hc.probeGrantState());
    if (!await _current(scope, ticket)) return;
    _grantSnapshot = grant;
    final missing = grant?.missingIfKnown;

    // The 7-day history serves two consumers: the resting-HR
    // fallback for the selected day and the day-selector / calendar
    // availability set. It is read store-first — the stored slice
    // alone, which is local and immediate — and the fresh Health
    // Connect refresh runs behind it and only adds to what the
    // store already gave. The old single read waited on Health
    // Connect for both, so on a device whose reads are slow nothing
    // arrived at all: every past day stayed dimmed and Resting HR
    // fell through to "No Data Recorded".
    final unionMetrics = <HistoryMetric>{
      if (hcShouldAttemptRead(
          reportMetricPermissions[HistoryMetric.restingHr]!, missing))
        HistoryMetric.restingHr,
      if (hcShouldAttemptRead(sleepPermissions, missing)) HistoryMetric.sleep,
      if (hcShouldAttemptRead(vitalsCaloriesPermissions, missing,
          anySufficient: true))
        HistoryMetric.calories,
    };
    // HRV is already persisted by the generic history pipeline. Include
    // it in the local store slice only; the day-specific HRV read above
    // remains the single live provider request for the selected day.
    final storedMetrics = <HistoryMetric>{
      ...unionMetrics,
      if (hcShouldAttemptRead(hrvPermissions, missing)) HistoryMetric.hrv,
    };
    _storedHistory = storedMetrics.isEmpty
        ? null
        : _unionGuarded(() => _queries.loadDays(7,
            metrics: storedMetrics, fetchFromHealthConnect: false));
    final dayWork = _startDateWork(scope, ticket);
    // Keep optional source detection off the critical generic-read path.
    // This is a one-page-per-type, seven-day native evidence probe.
    unawaited(dayWork.then((_) async {
      if (await _current(scope, ticket) && !_withingsDetected) {
        await _checkWithings(scope, ticket);
      }
    }));
    final freshWork = dayWork.then((_) async {
      if (unionMetrics.isEmpty || !await _current(scope, ticket)) return null;
      return (await _unionGuarded(() => _queries.loadDays(7,
          metrics: unionMetrics,
          readTimeout: HealthConnectService.readTimeout,
          unionBudget: _historyBudget),
          timeout: _historyBudget + const Duration(seconds: 5))).value;
    });
    final stored = (await _storedHistory)?.value;
    if (!await _current(scope, ticket)) return;
    if (!mounted) return;
    setState(() {
      _storedUnion = stored;
      _datesWithData = _availableDates(stored);
      _localBusy = false;
      _applyStoredMetrics();
    });

    // Let direct date reads get through the provider before starting
    // the optional seven-day refresh. The immediate stored union and
    // date controls do not wait for this background work.
    final fresh = await freshWork;
    if (fresh == null || !await _current(scope, ticket)) return;
    if (!mounted) return;
    setState(() {
      _datesWithData = {..._datesWithData, ..._availableDates(fresh)};
      if (_data.restingHr == null) {
        final refreshed = fresh.restingHr[_selectedKey];
        if (refreshed != null && refreshed > 0) {
          _data = _mergeResolved(_data, _MetricsData(restingHr: refreshed),
              {_mResting});
          _pending = _pending.difference({_mResting});
        }
      }
    });
  }

  void _applyStoredMetrics() {
    final saved = _storedUnion?.restingHr[_selectedKey];
    if (_data.restingHr == null && saved != null && saved > 0) {
      _data = _mergeResolved(_data, _MetricsData(restingHr: saved), {_mResting});
      _pending = _pending.difference({_mResting});
    }
    final savedHrv = _storedUnion?.hrv[_selectedKey];
    if (_data.hrv == null && savedHrv != null && savedHrv > 0) {
      _data = _mergeResolved(_data, _MetricsData(hrv: savedHrv), {_mHrv});
      _pending = _pending.difference({_mHrv});
    }
  }

  static _MetricsData _mergeResolved(_MetricsData old, _MetricsData next,
      Set<String> resolved) => _MetricsData(
    avgHr: resolved.contains(_mHr) ? next.avgHr ?? old.avgHr : old.avgHr,
    weightLbs: resolved.contains(_mWeight) ? next.weightLbs ?? old.weightLbs : old.weightLbs,
    breathingRate: resolved.contains(_mBreathing) ? next.breathingRate ?? old.breathingRate : old.breathingRate,
    bloodOxygen: resolved.contains(_mOxygen) ? next.bloodOxygen ?? old.bloodOxygen : old.bloodOxygen,
    restingHr: resolved.contains(_mResting) ? next.restingHr ?? old.restingHr : old.restingHr,
    hrv: resolved.contains(_mHrv) ? next.hrv ?? old.hrv : old.hrv,
    hcConnected: next.hcConnected || old.hcConnected,
    unavailable: {...old.unavailable.difference(resolved), ...next.unavailable.intersection(resolved)},
  );

  // One active date batch per screen. A burst of date taps changes the
  // UI immediately but coalesces provider work to the latest selection.
  Future<void> _startDateWork(ToolProfileRead scope, int ticket) {
    final active = _dateWorker;
    if (active != null) return active;
    final work = _runDateWork(scope, ticket);
    _dateWorker = work;
    unawaited(work.whenComplete(() {
      if (identical(_dateWorker, work)) _dateWorker = null;
    }));
    return work;
  }

  Future<void> _runDateWork(ToolProfileRead scope, int ticket) async {
    while (await _current(scope, ticket)) {
      final date = _selectedDate;
      final seq = _partialSeq;
      final data = await _loadDate(date, hcConnected: _anyHcAttempt,
          history: _storedHistory,
          onPartial: (partial, resolved) =>
              _paintPartial(partial, resolved, scope, ticket, seq));
      if (!await _current(scope, ticket) || !mounted) return;
      if (seq != _partialSeq) continue;
      setState(() {
        _data = _mergeResolved(_data, data, _allMetrics.toSet());
        _applyStoredMetrics();
        _pending = const {};
        _restingFallbackLoading = false;
      });
      return;
    }
  }

  static Set<String> _availableDates(HistoryUnion? union) => {
    ...?union?.restingHr.keys,
    ...?union?.sleepMinutes.keys,
    ...?union?.calories.keys,
    ...?union?.hrv.keys,
  };

  /// Paints the metrics that have already landed, leaving the rest on
  /// their own loading state. [seq] fences a slow partial from an
  /// earlier load against a newer snapshot.
  Future<void> _paintPartial(_MetricsData partial, Set<String> resolved,
      ToolProfileRead scope, int ticket, int seq) async {
    if (seq != _partialSeq) return;
    if (!await _current(scope, ticket)) return;
    if (!mounted || seq != _partialSeq) return;
    setState(() {
      _data = _mergeResolved(_data, partial, resolved);
      _pending = _pending.difference(resolved);
      _restingFallbackLoading = _pending.contains(_mResting) && _data.restingHr == null;
    });
  }

  /// [hcConnected] — HC Grant Hardening §3.4: "any HC read
  /// attempted" under the stored grant snapshot (never the old
  /// global verdict); the individual reads gate per type inside.
  Future<_MetricsData> _loadDate(DateTime date,
      {required bool hcConnected,
        required Future<void> Function(_MetricsData, Set<String>) onPartial,
        Future<({HistoryUnion? value, bool failed})>? history}) async {
    final scope = _scope;
    final ticket = _loadTicket;
    final key = _dateStr(date);
    final cached = _perDateCache[key];
    if (cached != null) return cached;

    int? avgHr;
    double? weightLbs;
    double? breathing;
    double? oxygen;
    int? restingHr;
    double? hrv;

    // Vera F5(b): if ANY read for this date failed / timed out, the
    // assembled result is incomplete — it must NOT enter
    // _perDateCache, or the fake-empty values would be served for
    // the whole session. Genuinely-empty results (clean reads, no
    // data) cache exactly as before.
    var anyReadFailed = false;
    final unavailable = <String>{};
    if (hcConnected) {
      // Perf fix: the six day reads are independent bridge calls —
      // they used to run one after another (up to six 10s-bounded
      // round-trips in series). Starting every guarded read before
      // awaiting any of them runs them concurrently; the results
      // are then applied in the original precedence order below, so
      // values and fallbacks are unchanged. Each read keeps its own
      // error isolation via _readGuardedClaim: one failed read
      // still only marks this date load failed (F5b), never throws.
      _hc.lastReadErrorCode = null;
      // B-01: the partial code is part of the claim protocol too —
      // clear it once with the error code so a stale partial from an
      // earlier load can neither be mis-claimed by this batch nor
      // mask this batch's own signals.
      _hc.lastPartialErrorCode = null;
      // HC Grant Hardening §3.4 — each read starts only behind
      // ITS OWN permission gate (against the snapshot stored by
      // [_load]); a gated-off read reports its honest empty value
      // and never touches the bridge.
      final hrFuture = _attempted( heartPermissions,
          (reader) => reader.readHeartRateSamples(key), const <HrSample>[]);
      final restingFuture = _attempted( restingHeartRatePermissions,
          (reader) => reader.readRestingHeartRate(key), null);
      final weightFuture = _attempted(
          weightPermissions, (reader) => reader.readLatestWeightKg(), null);
      final respFuture = _attempted( respiratoryRatePermissions,
          (reader) => reader.readRespiratoryRate(key), null);
      final oxyFuture = _attempted( oxygenSaturationPermissions,
          (reader) => reader.readOxygenSaturation(key), null);
      final hrvFuture =
          _attempted( hrvPermissions, (reader) => reader.readHrvRmssd(key), null);

      _MetricsData snapshot() => _MetricsData(
        avgHr: avgHr,
        weightLbs: weightLbs,
        breathingRate: breathing,
        bloodOxygen: oxygen,
        restingHr: restingHr,
        hrv: hrv,
        hcConnected: hcConnected,
        unavailable: Set.of(unavailable),
      );

      // Handlers run as each independent result lands, not in the
      // order in which the requests were issued. A slow HR request
      // cannot keep a fast oxygen/HRV/weight tile on a skeleton.
      // Production readers can resolve a clean null independently.
      // An injected legacy service sharing diagnostic slots leaves
      // nulls pending until failure status for the batch is known.
      // Real values always paint immediately.
      final results = <Future<void>>[
        hrFuture.then((hr) async {
          anyReadFailed = anyReadFailed || hr.failed;
          if (hr.failed) unavailable.add(_mHr);
          final samples = hr.value ?? const <HrSample>[];
          final daytime = samples.length > 2048
              ? await compute(daytimeHeartRateAvg, samples)
              : daytimeHeartRateAvg(samples);
          if (daytime != null) avgHr = daytime;
          await onPartial(snapshot(), avgHr != null || hr.failed || widget.healthConnect == null ? {_mHr} : const {});
        }),
        restingFuture.then((resting) async {
          anyReadFailed = anyReadFailed || resting.failed;
          if (resting.failed) unavailable.add(_mResting);
          restingHr = nonZeroInt(resting.value);
          final fallbackWanted = restingHr == null &&
              hcShouldAttemptRead(
                  reportMetricPermissions[HistoryMetric.restingHr]!,
                  _grantSnapshot?.missingIfKnown);
          if (fallbackWanted && scope != null && await _current(scope, ticket)) {
            await onPartial(snapshot(), const {});
            final hist = await (history ??
                _unionGuarded(() => _queries.loadDays(7,
                    metrics: {HistoryMetric.restingHr},
                    fetchFromHealthConnect: false)));
            anyReadFailed = anyReadFailed || hist.failed;
            if (hist.failed) unavailable.add(_mResting);
            restingHr = hist.value?.restingHr[key];
          }
          await onPartial(snapshot(), restingHr != null || resting.failed || widget.healthConnect == null ? {_mResting} : const {});
        }),
        weightFuture.then((weight) async {
          anyReadFailed = anyReadFailed || weight.failed;
          if (weight.failed) unavailable.add(_mWeight);
          final weightKg = weight.value;
          if (weightKg != null && weightKg > 0) weightLbs = weightKg * 2.20462;
          await onPartial(snapshot(), weightLbs != null || weight.failed || widget.healthConnect == null ? {_mWeight} : const {});
        }),
        respFuture.then((resp) async {
          anyReadFailed = anyReadFailed || resp.failed;
          if (resp.failed) unavailable.add(_mBreathing);
          breathing = nonZeroDouble(resp.value);
          await onPartial(snapshot(), breathing != null || resp.failed || widget.healthConnect == null ? {_mBreathing} : const {});
        }),
        oxyFuture.then((oxy) async {
          anyReadFailed = anyReadFailed || oxy.failed;
          if (oxy.failed) unavailable.add(_mOxygen);
          oxygen = nonZeroDouble(oxy.value);
          await onPartial(snapshot(), oxygen != null || oxy.failed || widget.healthConnect == null ? {_mOxygen} : const {});
        }),
        hrvFuture.then((hrvRes) async {
          anyReadFailed = anyReadFailed || hrvRes.failed;
          if (hrvRes.failed) unavailable.add(_mHrv);
          hrv = nonZeroDouble(hrvRes.value);
          await onPartial(snapshot(), hrv != null || hrvRes.failed || widget.healthConnect == null ? {_mHrv} : const {});
        }),
      ];
      await Future.wait(results);
      if (anyReadFailed && widget.healthConnect != null) {
        // Fail closed for missing readings only; no cached real
        // value is discarded just because another metric failed.
        if (avgHr == null) unavailable.add(_mHr);
        if (weightLbs == null) unavailable.add(_mWeight);
        if (breathing == null) unavailable.add(_mBreathing);
        if (oxygen == null) unavailable.add(_mOxygen);
        if (restingHr == null) unavailable.add(_mResting);
        if (hrv == null) unavailable.add(_mHrv);
      }

    }

    _MetricsData result() => _MetricsData(
      avgHr: avgHr,
      weightLbs: weightLbs,
      breathingRate: breathing,
      bloodOxygen: oxygen,
      restingHr: restingHr,
      hrv: hrv,
      hcConnected: hcConnected,
      unavailable: Set.of(unavailable),
    );
    final data = result();
    if (!anyReadFailed && scope != null && await _current(scope, ticket)) {
      _perDateCache[key] = data;
    }
    return data;
  }

  Future<void> _selectDate(DateTime date) async {
    if (_exporting || _dateStr(date) == _selectedKey) return;
    final scope = _scope;
    final ticket = _loadTicket;
    if (scope == null || !await _current(scope, ticket)) return;
    if (!mounted) return;
    final cached = _perDateCache[_dateStr(date)];
    ++_partialSeq;
    setState(() {
      _selectedDate = date;
      _restingFallbackLoading = false;
      _pending = cached != null ? const {} : _allMetrics.toSet();
      _data = cached ?? const _MetricsData();
      _applyStoredMetrics();
    });
    await _startDateWork(scope, ticket);
  }

  bool _dateHasData(DateTime date) {
    final key = _dateStr(date);
    return key == _dateStr(DateTime.now()) || _datesWithData.contains(key);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
      selectableDayPredicate: _dateHasData,
    );
    if (picked == null || !mounted) return;
    await _selectDate(picked);
  }

  // ── CSV export (native exportMetricsCsv + dialog) ────────────────

  Future<void> _exportCsv(int days, bool includeSpikes) async {
    final scope = _scope;
    final ticket = _loadTicket;
    if (_localBusy || _pending.isNotEmpty || _exporting || scope == null || !await _current(scope, ticket)) return;
    if (!mounted) return;
    setState(() => _exporting = true);
    try {
      final resolvedDays = days == -1 ? 3650 : days;
      // Vera F5(a): a failed / timed-out history read ABORTS the
      // export. The old guarded reads failed closed to empty lists,
      // so an outage produced an authoritative-looking CSV full of
      // "No data" and a success report. Genuinely-empty history
      // (clean reads, no error code) still exports "No data" rows
      // exactly as before.
      //
      // R70 WS2: the export reads through the union helper, so the
      // CSV now reflects the store's full depth (the founder-facing
      // payoff of WS1/WS2) — for "All Time" the store IS the range.
      // The F5(a) discipline is preserved through the union's
      // per-metric failure flags: any failed fresh read among the
      // exported metrics aborts, exactly as before.
      // The export reads far deeper than the screen does, so it
      // carries its own budget with the outer guard just past it.
      // Under the old flat 10s guard a deep range on a device with
      // slow Health Connect reads could only ever report failure.
      final unionRes = await _unionGuarded(
        () => _queries.loadDays(
          resolvedDays,
          metrics: {
            HistoryMetric.restingHr,
            HistoryMetric.sleep,
            if (includeSpikes && days != -1) HistoryMetric.spikes,
          },
          readTimeout: HealthConnectService.readTimeout,
          unionBudget: _exportBudget,
        ),
        timeout: _exportBudget + const Duration(seconds: 5),
      );
      if (!await _current(scope, ticket)) return;
      if (unionRes.failed || unionRes.value == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text(
                'Export failed. Your history could not be read, so nothing was exported. Please try again.'),
          ),
        );
        return;
      }
      final union = unionRes.value!;
      // The union maps are already zero-filtered (a 0 biometric is
      // a failed read); buildMetricsCsv renders missing as
      // "No data", and a spike count of 0 stays real.
      final avgHrByDate = union.restingHr;
      final sleepByDate = union.sleepMinutes;
      final deepByDate = union.deepSleepMinutes;
      final spikesByDate = union.spikes;

      final List<String> dates;
      if (days == -1) {
        final allKeys = <String>{
          ...avgHrByDate.keys,
          ...sleepByDate.keys,
          ...deepByDate.keys,
          ...spikesByDate.keys,
        }..removeWhere((d) => d.isEmpty);
        if (allKeys.isEmpty) {
          dates = const [];
        } else {
          final earliest = allKeys.reduce((a, b) => a.compareTo(b) < 0 ? a : b);
          final start = DateTime.tryParse(earliest) ?? DateTime.now();
          final today = DateTime.now();
          // Calendar dates, not elapsed days (A1): UTC-built count
          // and calendar stepping stay exact across DST changes.
          final count = DateTime.utc(today.year, today.month, today.day)
              .difference(DateTime.utc(start.year, start.month, start.day))
              .inDays;
          dates = [
            for (var i = 0; i <= count; i++)
              _dateStr(DateTime(today.year, today.month, today.day - i)),
          ];
        }
      } else {
        final now = DateTime.now();
        dates = [
          for (var i = 0; i < days; i++)
            _dateStr(DateTime(now.year, now.month, now.day - i)),
        ];
      }

      final csv = buildMetricsCsv(
        datesDesc: dates,
        avgHrByDate: avgHrByDate,
        sleepByDate: sleepByDate,
        deepByDate: deepByDate,
        spikesByDate: spikesByDate,
      );
      final fileName =
          days == -1 ? 'jot_metrics_alltime.csv' : 'jot_metrics_${days}d.csv';
      if (!await _current(scope, ticket)) return;
      final bool ok;
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        // iOS: `exportCsvFile` is an Android-only bridge method
        // (MediaStore Downloads + intent chooser) — the iOS bridge
        // does not implement it. Hand the same CSV to the system
        // share sheet instead (no read timeout: the sheet stays up
        // as long as the user needs).
        ok = await _shareCsvIos(fileName, csv);
      } else {
        final exportRes = await _readGuarded(
          () => _hc.exportCsvFile(fileName: fileName, content: csv),
        );
        ok = !exportRes.failed && (exportRes.value ?? false);
      }
      if (!mounted) return;
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text(
                'Export failed. The CSV could not be shared. Please try again.'),
          ),
        );
      } else if (union.partialMetrics.isNotEmpty) {
        // Partial history (Vera F2): the export went out with the
        // data that could be read — it is NOT aborted — but the
        // user is told some history may be missing.
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text(
                'Exported with a warning: some history could not be read and may be missing from the CSV.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// iOS CSV hand-off: writes [csv] to the temp directory and opens
  /// the system share sheet on it. True when the sheet was shown.
  Future<bool> _shareCsvIos(String fileName, String csv) async {
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}${Platform.pathSeparator}$fileName');
      await file.writeAsString(csv, flush: true);
      if (!mounted) return false;
      // iPad presents the sheet as a popover and needs an anchor.
      final box = context.findRenderObject() as RenderBox?;
      final origin = box != null && box.hasSize
          ? box.localToGlobal(Offset.zero) & box.size
          : null;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/csv')],
          sharePositionOrigin: origin,
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  void _showExportDialog() {
    var selectedDays = 30;
    var includeSpikes = true;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: NotelColors.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            'Export Biometrics CSV',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          content: RadioGroup<int>(
            groupValue: selectedDays,
            onChanged: (v) => setDialogState(() {
              selectedDays = v ?? selectedDays;
              if (selectedDays == -1) includeSpikes = false;
            }),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Select how far back you want the download to go:',
                    style: TextStyle(
                      fontSize: 14,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final (days, label) in const [
                    (7, 'Last 7 Days'),
                    (30, 'Last 30 Days'),
                    (90, 'Last 90 Days'),
                    (180, 'Last 180 Days'),
                    (-1, 'All Time'),
                  ])
                    InkWell(
                      onTap: () => setDialogState(() {
                        selectedDays = days;
                        if (days == -1) includeSpikes = false;
                      }),
                      child: Row(
                        children: [
                          Radio<int>(
                            value: days,
                            activeColor: NotelColors.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 16,
                              color: NotelColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                  const Divider(),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Include Heart Rate Spikes',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: selectedDays == -1
                                    ? NotelColors.textSecondary
                                        .withValues(alpha: 0.5)
                                    : NotelColors.textPrimary,
                              ),
                            ),
                            Text(
                              selectedDays == -1
                                  ? 'you can not toggle it on when you are on all time'
                                  : 'Calculates POTS spikes. Turning off makes export instant.',
                              style: TextStyle(
                                fontSize: 12,
                                color: selectedDays == -1
                                    ? NotelColors.primary
                                    : NotelColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: includeSpikes,
                        onChanged: selectedDays == -1
                            ? null
                            : (v) => setDialogState(() => includeSpikes = v),
                        activeTrackColor: NotelColors.primary,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed:
                  _exporting ? null : () => Navigator.of(dialogContext).pop(),
              child: Text('Cancel',
                  style: TextStyle(color: NotelColors.textSecondary)),
            ),
            FilledButton(
              onPressed: _exporting
                  ? null
                  : () {
                      Navigator.of(dialogContext).pop();
                      _exportCsv(selectedDays, includeSpikes);
                    },
              style: FilledButton.styleFrom(
                backgroundColor: NotelColors.primary,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: _exporting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2),
                    )
                  : const Text('Export',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    // The stacked date/title may wrap at accessibility font sizes.
    // Leave the original toolbar untouched at the regular text scale.
    final titleSize = scaler.scale(20);
    final toolbarHeight = titleSize > 25
        ? (titleSize * 2.6 + scaler.scale(12) * 2.4 + 12)
            .clamp(56.0, 200.0)
            .toDouble()
        : 56.0;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        toolbarHeight: toolbarHeight,
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back,
              color: NotelColors.textSecondary, semanticLabel: 'Back'),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Key Metrics',
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: NotelColors.textPrimary),
            ),
            Text(
              formatMetricDate(_selectedDate),
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.primary),
            ),
          ],
        ),
        actions: [
          if (_exporting)
            const Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                    color: NotelColors.primary, strokeWidth: 2),
              ),
            )
          else
            IconButton(
              icon: Icon(Icons.download,
                  color: NotelColors.textSecondary,
                  semanticLabel: 'Export CSV'),
              onPressed: _localBusy || _pending.isNotEmpty || _scope == null ? null : _showExportDialog,
            ),
          IconButton(
            icon: Icon(Icons.calendar_month,
                color: NotelColors.textSecondary,
                semanticLabel: 'Select Date'),
            onPressed: _exporting || _scope == null || _localBusy ? null : _pickDate,
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget? _buildWithingsSection() {
    final scope = _scope;
    final ticket = _loadTicket;
    if (_hc.isIOS || scope == null || !_withingsDetected) return null;
    return _WithingsKeyMetricsSection(
      key: ValueKey('withings_$ticket'),
      selectedDate: _selectedDate,
      sessions: _withingsSessions,
      sourceCurrent: () => _checkWithings(scope, ticket),
      service: widget.withingsReadingsService,
      healthConnect: _hc,
      scopeCurrent: () => _current(scope, ticket),
    );
  }

  Widget _buildBody() {
    // No full-screen skeleton gate: the day selector and the six
    // tiles are laid out straight away and each tile fills in as its
    // own read lands. The screen used to hold a blank placeholder
    // until the account scope, the grant probe and all six reads had
    // finished — the whole wait, every time.
    final d = _data.withProfile(_profile, _isTodaySelected);
    if (_error != null && !d.hasValue && _pending.isEmpty &&
        !_restingFallbackLoading) {
      final errorCard = Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_outlined,
                  size: 56, color: NotelColors.textSecondary),
              const SizedBox(height: 16),
              Text(_error!,
                  style: TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      color: NotelColors.textSecondary),
                  textAlign: TextAlign.center),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _localBusy ? null : () {
                  _backend.invalidateSyncPull();
                  _load();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: NotelColors.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
      final withings = _buildWithingsSection();
      // Generic profile/metrics may all be unavailable while owner-scoped
      // local Withings records remain readable. Preserve the original retry
      // and allow explicit read only under the validated current scope.
      if (withings == null) return errorCard;
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 110),
        children: [errorCard, const SizedBox(height: 24), withings],
      );
    }

    String? getProfileNote(Object? value) => value != null ? null :
        _profileLoading ? 'Waiting for synced profile' :
        _error != null ? 'Synced profile unavailable' : null;
    final isToday = _isTodaySelected;
    // A metric still being read is not a metric with no reading: the
    // "calculated at night" note waits until its own read has landed.
    String? failedNote(String metric, Object? value) =>
        value == null && d.unavailable.contains(metric) ? 'Reading unavailable' : null;
    String? nightNote(String name, Object? value, String metric) =>
        failedNote(metric, value) ??
        ((isToday && value == null && !_pending.contains(metric))
            ? '$name is calculated at night. Check back tomorrow.'
            : null);

    return Column(
      children: [
        if (_profileLoading || _error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(Icons.cloud_outlined, size: 18, color: NotelColors.textSecondary),
                const SizedBox(width: 8),
                Expanded(child: Text(
                  _usingSavedProfile ? (_profileLoading ? 'Showing saved profile · updating…' : 'Showing saved profile · reconnect to refresh') : _profileLoading ? (d.hasValue ? 'Loading synced profile · device readings shown' : 'Loading synced profile') :
                      (d.hasValue ? 'Synced profile unavailable · showing device readings' : 'Synced profile unavailable'),
                  style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
                )),
                if (!_profileLoading)
                  TextButton(onPressed: _retryProfile, child: const Text('Try again')),
              ],
            ),
          ),
        _daySelector(),
        const SizedBox(height: 8),
        Expanded(
          child: _metricGrid([
              MetricTile(
                title: 'Heart Rate',
                value: d.avgHr == null ? null : '${d.avgHr}',
                unit: 'bpm',
                icon: Icons.favorite,
                color: NotelColors.primary,
                isLoading: _pending.contains(_mHr),
                subtitle: 'Daytime average (7am–11pm)',
                customNote: failedNote(_mHr, d.avgHr) ?? (isToday ? getProfileNote(d.avgHr) : null),
              ),
              MetricTile(
                title: 'Weight',
                value: d.weightLbs == null ? null : '${d.weightLbs!.round()}',
                unit: 'lbs',
                icon: Icons.monitor_weight,
                color: NotelColors.info,
                isLoading: _pending.contains(_mWeight),
                customNote: failedNote(_mWeight, d.weightLbs) ?? getProfileNote(d.weightLbs),
              ),
              MetricTile(
                title: 'Breathing Rate',
                value: d.breathingRate?.toStringAsFixed(1),
                unit: 'brpm',
                icon: Icons.air,
                color: const Color(0xFF81C784),
                isLoading: _pending.contains(_mBreathing),
                subtitle: 'Last daily reading',
                customNote:
                    nightNote('Breathing Rate', d.breathingRate, _mBreathing),
              ),
              MetricTile(
                title: 'Blood Oxygen',
                value: d.bloodOxygen?.toStringAsFixed(1),
                unit: '%',
                icon: Icons.opacity,
                color: const Color(0xFFFF8A65),
                isLoading: _pending.contains(_mOxygen),
                subtitle: 'Last daily reading',
                customNote:
                    nightNote('Blood Oxygen', d.bloodOxygen, _mOxygen),
              ),
              MetricTile(
                title: 'Resting HR',
                value: d.restingHr == null ? null : '${d.restingHr}',
                unit: 'bpm',
                icon: Icons.bedtime,
                color: const Color(0xFFBA68C8),
                isLoading: _pending.contains(_mResting),
                subtitle: 'Last daily reading',
                customNote: _restingFallbackLoading
                    ? 'Loading resting HR history'
                    : failedNote(_mResting, d.restingHr),
              ),
              MetricTile(
                title: 'HRV',
                value: d.hrv?.toStringAsFixed(0),
                unit: 'ms',
                icon: Icons.timeline,
                color: const Color(0xFF4DB6AC),
                isLoading: _pending.contains(_mHrv),
                customNote: nightNote('HRV', d.hrv, _mHrv),
              ),
            ],
            footer: _buildWithingsSection(),
            status: (_pending.isNotEmpty || _restingFallbackLoading) && d.hasValue
                ? 'Showing available readings · syncing…'
                : null,
          ),
        ),
      ],
    );
  }

  // Use the same compact cards for each metric family. Rows grow to
  // their longest label/note instead of forcing text into an aspect ratio.
  Widget _metricGrid(List<Widget> tiles, {Widget? footer, String? status}) {
    return LayoutBuilder(builder: (context, constraints) {
      final columns = _metricColumns(context, constraints.maxWidth - 32);
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
        children: [
          if (status != null) ...[
            Text(status,
                style: TextStyle(
                    fontSize: 12, color: NotelColors.textSecondary)),
            const SizedBox(height: 10),
          ],
          _MetricTileRows(tiles: tiles, columns: columns),
          if (footer != null) ...[const SizedBox(height: 24), footer],
        ],
      );
    });
  }

  /// Native last-7-days selector: weekday label + circled day number;
  /// days without data are dimmed and not tappable.
  Widget _daySelector() {
    final today = DateTime.now();
    final days = [
      for (var i = 6; i >= 0; i--)
        DateTime(today.year, today.month, today.day - i),
    ];
    const weekdayLabels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final date in days)
            Expanded(child: Builder(builder: (context) {
              final hasData = _dateHasData(date);
              final isSelected = _dateStr(date) == _selectedKey;
              return Opacity(
                opacity: hasData ? 1 : 0.3,
                child: InkWell(
                  onTap: hasData && _scope != null && !_localBusy && !_exporting ? () => _selectDate(date) : null,
                  borderRadius: BorderRadius.circular(24),
                  child: SizedBox(
                    width: 44,
                    child: Column(
                      children: [
                        Text(
                          weekdayLabels[date.weekday - 1],
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight:
                                isSelected ? FontWeight.bold : FontWeight.normal,
                            color: isSelected
                                ? NotelColors.primary
                                : NotelColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isSelected
                                ? NotelColors.primary.withValues(alpha: 0.2)
                                : Colors.transparent,
                            border: Border.all(
                              width: isSelected ? 2 : 1,
                              color: isSelected
                                  ? NotelColors.primary
                                  : NotelColors.surfaceHigh
                                      .withValues(alpha: 0.5),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${date.day}',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: isSelected
                                  ? NotelColors.textPrimary
                                  : NotelColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            })),
        ],
      ),
    );
  }
}

/// Owner-only foreground view; not part of generic metric caches, CSV,
/// profile fallback, sync, AI or any existing biometric pipeline.
class _WithingsKeyMetricsSection extends StatefulWidget {
  const _WithingsKeyMetricsSection({super.key, required this.selectedDate,
    required this.scopeCurrent, required this.sourceCurrent,
    this.sessions, this.service, required this.healthConnect});
  final DateTime selectedDate;
  final Future<bool> Function() scopeCurrent;
  final Future<bool> Function() sourceCurrent;
  final SessionStore? sessions;
  final WithingsHealthConnectService? service;
  final HealthConnectService healthConnect;

  @override
  State<_WithingsKeyMetricsSection> createState() => _WithingsKeyMetricsSectionState();
}

class _WithingsKeyMetricsSectionState extends State<_WithingsKeyMetricsSection>
    with WidgetsBindingObserver {
  late final _sessions = widget.sessions ?? SessionStore();
  late final _service = widget.service ?? WithingsHealthConnectService();
  final _results = <WithingsMetric, WithingsReadResult>{};
  final _latestByDate = <WithingsMetric, Map<String, WithingsReading>>{};
  WithingsOwnerStamp? _owner;
  int _ticket = 0;
  bool _busy = false;
  DateTime? _checkedAt;
  int? _checkedDays;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    ++_ticket;
    _results.clear();
    _latestByDate.clear();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) _clear();
  }

  void _clear({String? notice}) {
    if (!mounted) return;
    setState(() {
      ++_ticket;
      _busy = false;
      _checkedAt = null;
      _checkedDays = null;
      _results.clear();
      _latestByDate.clear();
      _notice = notice;
    });
  }

  Future<WithingsOwnerStamp?> _verify(int ticket) async {
    final currentScope = await widget.scopeCurrent();
    if (!mounted || ticket != _ticket) return null;
    final owner = currentScope ? await readWithingsOwner(_sessions) : null;
    if (!mounted || ticket != _ticket) return null;
    if (owner == null || (_owner != null && _owner != owner)) {
      _clear(notice: 'Account changed or unavailable. Reopen Key Metrics.');
      return null;
    }
    _owner = owner;
    return owner;
  }

  int _daysFor(DateTime date) {
    final now = DateTime.now();
    final start = DateTime(date.year, date.month, date.day);
    final elapsed = now.difference(start);
    return elapsed < const Duration(days: 7) ? 7 : 30;
  }

  Future<void> _refresh() async {
    if (_busy) return;
    final ticket = ++_ticket;
    final days = _daysFor(widget.selectedDate);
    final started = DateTime.now();
    setState(() {
      _busy = true;
      _notice = null;
      _results.clear();
      _latestByDate.clear();
      _checkedAt = started;
      _checkedDays = days;
    });
    final owner = await _verify(ticket);
    if (owner == null) return;
    if (!await widget.sourceCurrent() || await _verify(ticket) != owner) {
      if (mounted && ticket == _ticket) _clear();
      return;
    }
    var nextMetric = 0;
    Future<void> worker() async {
      while (nextMetric < withingsAdditionalMetrics.length &&
          mounted && ticket == _ticket) {
        final metric = withingsAdditionalMetrics[nextMetric++];
        final result = await _service.read(metric, days, latestPerDay: true);
        if (await _verify(ticket) != owner || !mounted) return;
        final index = <String, WithingsReading>{};
        if (result.status == WithingsReadStatus.ready) {
          // Results are sorted newest-first. Index once off the build
          // path; selecting another date is an O(1) lookup per tile.
          for (final point in result.readings) {
            final date = _dateStr(DateTime.fromMillisecondsSinceEpoch(point.timeMs));
            index.putIfAbsent(date, () => point);
          }
        }
        setState(() {
          _results[metric] = result;
          _latestByDate[metric] = index;
        });
      }
    }
    // At most two provider calls, instead of five serial deadlines or
    // five concurrent bursts. No polling, retries or background sync.
    await Future.wait([worker(), worker()]);
    if (await _verify(ticket) != owner || !mounted) return;
    setState(() => _busy = false);
  }

  Future<void> _open(WithingsMetric metric) async {
    if (_busy) return;
    final ticket = _ticket;
    final owner = await _verify(ticket);
    if (owner == null || !mounted) return;
    if (!await widget.sourceCurrent() || await _verify(ticket) != owner ||
        !mounted) {
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => WithingsMetricDetailScreen(
        metric: metric, owner: owner, sessions: _sessions,
        readingsService: _service, healthConnectService: widget.healthConnect,
      ),
    ));
    if (!mounted) return;
    if (await _verify(_ticket) != owner || !mounted) return;
    // Detail may have requested one optional permission; update the
    // current day only after the explicitly opened detail closes.
    await _refresh();
  }

  String _dateNote(WithingsReading reading) {
    final t = DateTime.fromMillisecondsSinceEpoch(reading.timeMs);
    final l = MaterialLocalizations.of(context);
    return 'Withings · ${l.formatMediumDate(t)} · ${l.formatTimeOfDay(TimeOfDay.fromDateTime(t))}';
  }

  Widget _tile(WithingsMetric metric) {
    final result = _results[metric];
    final point = _latestByDate[metric]?[_dateStr(widget.selectedDate)];
    final day = widget.selectedDate;
    final dayStart = DateTime(day.year, day.month, day.day);
    // A partially covered boundary day cannot prove an empty day.
    final outside = _checkedAt != null && _checkedDays != null &&
        dayStart.isBefore(_checkedAt!.subtract(Duration(days: _checkedDays!)));
    final note = result == null ? (_busy ? 'Checking…' : 'Not checked') : switch (result.status) {
      WithingsReadStatus.permission => 'Tap to check access',
      WithingsReadStatus.unavailable => 'Read unavailable',
      WithingsReadStatus.limit => 'Range too large',
      WithingsReadStatus.ready => outside ? 'Outside checked range' : 'No Withings reading for this date',
    };
    final icon = switch (metric) {
      WithingsMetric.bodyFat => Icons.percent,
      WithingsMetric.leanBodyMass => Icons.fitness_center,
      WithingsMetric.boneMass => Icons.accessibility_new,
      WithingsMetric.bodyTemperature => Icons.thermostat,
      _ => Icons.local_fire_department_outlined,
    };
    return KeyedSubtree(
      key: ValueKey('key_metrics_withings_${metric.name}'),
      child: MetricTile(
        onTap: _busy ? null : () => _open(metric),
        title: metric.label,
        value: point == null ? null : withingsNumber(withingsDisplayValue(point.value, metric)),
        unit: withingsDisplayUnit(metric),
        icon: icon,
        color: NotelColors.primary,
        subtitle: point == null ? null : _dateNote(point),
        customNote: point != null ? null : note,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final columns = _metricColumns(context, constraints.maxWidth);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text('Withings · Health Connect', style: TextStyle(
          fontSize: 16, fontWeight: FontWeight.w700, color: NotelColors.textPrimary))),
        TextButton.icon(
          key: const ValueKey('key_metrics_withings_refresh'),
          onPressed: _busy ? null : _refresh,
          icon: const Icon(Icons.refresh),
          label: Text(_busy ? 'Checking…' : 'Refresh'),
        ),
      ]),
      Text('On-device readings for the selected date. Tap a card for history.',
          style: TextStyle(fontSize: 12, color: NotelColors.textSecondary)),
      if (_notice != null) Text(_notice!),
      const SizedBox(height: 12),
      _MetricTileRows(
        columns: columns,
        tiles: [for (final metric in withingsAdditionalMetrics) _tile(metric)],
      ),
    ]);
  });
}

// The 10dp spacing and 18dp radius match Home's small Logs/Battery
// tiles. Keep the same order and full-size touch targets. A single
// column at very narrow widths or larger font sizes leaves room for
// long labels, units and the explanatory missing-data/source notes.
int _metricColumns(BuildContext context, double width) =>
    width < 288 || MediaQuery.textScalerOf(context).scale(14) > 18 ? 1 : 2;

class _MetricTileRows extends StatelessWidget {
  const _MetricTileRows({required this.tiles, required this.columns});
  final List<Widget> tiles;
  final int columns;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < tiles.length; i += columns) ...[
            if (i != 0) const SizedBox(height: 10),
            if (columns == 1)
              tiles[i]
            else
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: tiles[i]),
                    const SizedBox(width: 10),
                    Expanded(
                      child: i + 1 < tiles.length
                          ? tiles[i + 1]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
          ],
        ],
      );
}

/// Compact Key Metrics card using the same glass finish and tinted icon
/// well as HomeMiniTile. Unlike Home's fixed-height tile, this card lets
/// labels/notes wrap and rows grow at accessibility font sizes. The
/// data contract is unchanged: only null means missing; loading never
/// hides a supplied value.
class MetricTile extends StatelessWidget {
  final String title;
  final String? value;
  final String unit;
  final IconData icon;
  final Color color;
  final bool isLoading;
  final String? subtitle;
  final String? customNote;
  final VoidCallback? onTap;

  const MetricTile({
    super.key,
    required this.title,
    required this.value,
    required this.unit,
    required this.icon,
    required this.color,
    this.isLoading = false,
    this.subtitle,
    this.customNote,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    const radius = 18.0;
    final hasValue = value != null;
    final noteStyle = TextStyle(
        fontSize: 11, height: 1.35, color: NotelColors.textSecondary);
    return Container(
      constraints: const BoxConstraints(minHeight: 80),
      decoration: NotelGlass.decoration(
        radius: radius,
        lightFallback: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: NotelColors.legacyDarkDivider),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          child: CustomPaint(
            foregroundPainter: NotelGlass.rimPainter(radius),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      alignment: Alignment.center,
                      child: Icon(icon, size: 22, color: color),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title.toUpperCase(),
                          semanticsLabel: title,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.4,
                            color: NotelColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        if (hasValue)
                          Wrap(
                            spacing: unit == '%' ? 0 : 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(value!,
                                  style: TextStyle(
                                      fontSize: 22,
                                      height: 1.15,
                                      fontWeight: FontWeight.w700,
                                      color: NotelColors.textPrimary)),
                              if (unit.isNotEmpty)
                                Text(unit,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: NotelColors.textSecondary)),
                            ],
                          )
                        else if (customNote == null && isLoading)
                          // An unobtrusive status replaces the blank value
                          // skeleton. Keep the app's reduced-motion-aware
                          // pulse only while this actual read is pending.
                          SkeletonGroup(
                            child: Text('Syncing…', style: noteStyle),
                          )
                        else
                          Text(customNote ?? 'No Data Recorded', style: noteStyle),
                        if (subtitle != null && hasValue && customNote == null)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(subtitle!, style: noteStyle),
                          ),
                        if (hasValue && isLoading)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text('Syncing…', style: noteStyle),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Pure helpers (unit-tested) ──────────────────────────────────────────────

/// Runs a Health Connect read with a timeout so a stuck MethodChannel
/// (unmocked in tests, wedged natively) can never hang the screen.
/// Null on any failure — the UI renders the honest empty state.
Future<T?> _guarded<T>(Future<T> Function() call) async {
  try {
    return await call().timeout(const Duration(seconds: 10));
  } catch (_) {
    return null;
  }
}

/// Biometric zero rule: 0 is a failed read, never a value.
int? nonZeroInt(dynamic v) {
  if (v is num && v > 0) return v.toInt();
  if (v is String) {
    final n = int.tryParse(v);
    if (n != null && n > 0) return n;
  }
  return null;
}

/// Biometric zero rule for doubles (server numbers may be strings).
double? nonZeroDouble(dynamic v) {
  if (v is num && v > 0) return v.toDouble();
  if (v is String) {
    final n = double.tryParse(v);
    if (n != null && n > 0) return n;
  }
  return null;
}

/// "YYYY-MM-DD" in device-local time.
String _dateStr(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}-'
    '${dt.month.toString().padLeft(2, '0')}-'
    '${dt.day.toString().padLeft(2, '0')}';

const _metricMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
];

/// "Oct 11, 2026" — app-bar date line.
String formatMetricDate(DateTime dt) =>
    '${_metricMonths[dt.month - 1]} ${dt.day}, ${dt.year}';

// ── CSV export (native FitbitViewModel.exportMetricsCsv port) ─────────────

/// Native `centerPad`: centers [text] in [width] with spaces.
String centerPadCsv(String text, int width) {
  if (text.length >= width) return text;
  final total = width - text.length;
  final left = total ~/ 2;
  final right = total - left;
  return '${' ' * left}$text${' ' * right}';
}

/// R61 — CSV sleep/deep-sleep durations use the single shared compact
/// formatter (founder ruling, Oct 15, 2026: `7h6m` everywhere).
String _csvMins(int mins) => formatSleepMinutes(mins);

/// Builds the native biometrics CSV: header
/// `Date,Average HR (BPM),Sleep Duration,Deep Sleep,Spikes (count)`,
/// one center-padded row per date in [datesDesc] (newest first).
/// Missing or zero biometrics render "No data" (native rule — a 0 is
/// a failed read); a spike count of 0 is real and prints "0".
String buildMetricsCsv({
  required List<String> datesDesc,
  required Map<String, int> avgHrByDate,
  required Map<String, int> sleepByDate,
  required Map<String, int> deepByDate,
  required Map<String, int> spikesByDate,
}) {
  final csv = StringBuffer()
    ..writeln('Date,Average HR (BPM),Sleep Duration,Deep Sleep,Spikes (count)');
  String value(String? v) => v ?? 'No data';
  for (final date in datesDesc) {
    final avg = avgHrByDate[date];
    final sleep = sleepByDate[date];
    final deep = deepByDate[date];
    final spikes = spikesByDate[date];
    csv.writeln(
      '${centerPadCsv(date, 10)},'
      '${centerPadCsv(value(avg != null && avg > 0 ? '$avg' : null), 18)},'
      '${centerPadCsv(value(sleep != null && sleep > 0 ? _csvMins(sleep) : null), 14)},'
      '${centerPadCsv(value(deep != null && deep > 0 ? _csvMins(deep) : null), 10)},'
      '${centerPadCsv(value(spikes?.toString()), 14)}',
    );
  }
  return csv.toString();
}
