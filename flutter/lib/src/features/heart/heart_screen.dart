import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/hc_availability.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_aggregate.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/spike_input.dart' show extractSpikeHighMs;
import 'package:tabs_lab/src/features/connections/connections_screen.dart';
import 'package:tabs_lab/src/features/connections/health_connect_disclosure.dart';
import 'package:tabs_lab/src/features/home/hc_repair_card.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';
import 'package:tabs_lab/src/widgets/image_decode_bounds.dart';

/// Ink on the Connect CTAs' primary fill (Heart fix F2). The
/// full-width Connect buttons are LARGE bold primary buttons, and
/// the NotelColors.onPrimary doc reserves its dark ink for "chips,
/// pills, and small labels" — "large bold primary button labels
/// keep white per the founder exception". These buttons previously
/// used the chip ink and rendered near-black on Tabs purple (the
/// founder's blank-button screenshot, Dec 2, 2026).
const _connectCtaInk = Colors.white;

// ── Juno copy ruling (JUNO-COPY.md, BINDING, Nov 24, 2026) ──────
// Every new user-facing string in this package is a named constant
// here (or in heart_spike_review_screen.dart for §4), verbatim from
// the ruling — no paraphrase. JUNO-COPY.md is the source of truth.

/// §1 — stale-data state: the live read for the selected date
/// finished and failed/timed out AND stored data for that date is
/// on screen. Renders above the summary card, in place of the
/// "Updating sync data..." strip, only after the load finished.
const heartStaleDataMessage = "Couldn't update — showing last saved data";

/// §2 — no-data failure state title: the live read finished and
/// failed/timed out AND no stored data exists for the date. In
/// this state the screen must NOT render "-- bpm", an empty chart,
/// or "0 spikes" as if they were data.
const heartNoDataTitle = "Couldn't load heart data for this day.";

/// §2 — no-data failure state body (the refresh icon at the top of
/// the screen is the real control it names).
const heartNoDataBody = 'Tap refresh at the top to try again.';

/// §3 — chart stored-summary-only marker: a stored summary renders
/// for the date but no intraday series is on the phone, so the
/// chart itself has nothing to draw.
const heartChartSummaryOnlyMessage =
    "Saved summary only — chart detail isn't available for this day";

/// §1b.2 (Juno addendum — Vera Condition 1b ruling, Nov 24, 2026) —
/// the spikes card's successful-but-empty state: the live read for
/// the selected date finished successfully and returned zero
/// samples, and no other examined data backs the card (no valid or
/// cached series, no non-null stored spike count / stored
/// summary). That is an UNEXAMINED day: these two lines render in
/// place of the spike count and the load level, with no count
/// number, no load-level label, and no zero claim alongside. This
/// is NOT §2 — the load did not fail, so §2's wording is never
/// reused here.
const heartNoReadingsTitle = 'No readings were returned for this day.';

/// §1b.2 line 2 — see [heartNoReadingsTitle].
const heartNoReadingsBody = "Spikes can't be checked without readings.";

/// Intraday heart-read fix — Juno Ruling 1 (Dec 4, 2026, BINDING):
/// the loading state for a load in flight with ZERO landed windows
/// and NO seed data on screen. This string is the state's sole
/// user-visible copy: the data cards are suppressed (never
/// placeholder-filled) while it renders, and the state ends the
/// moment the first window lands. "Updating sync data..." stands
/// ONLY for the with-data stale-while-revalidate strip — it is
/// never used for this zero-data state.
const heartLoadingMessage = 'Loading heart data...';

/// Intraday heart-read fix — Juno Ruling 2 (Dec 4, 2026, BINDING):
/// the partial banner, REPLACING the former "Some heart rate data
/// could not be read and may be missing." line everywhere that
/// line applied (terminal partial with landed samples; a
/// partial-empty read's error line under Condition 1c; the
/// in-flight partial line once partial data has landed). A missing
/// window is a known fact, so the copy states it plainly — no
/// window counts, hour ranges, or mechanics language, ever.
const heartPartialMessage = "Some of this day's heart data is missing.";

/// Round 25 — the Heart tab, port of native `FitbitScreen.kt`
/// (legacy filename; it IS the native Heart screen).
///
/// Layout, traced from the Kotlin source (dp/sp/colors are native
/// values, dark palette — the Flutter Lab is dark-only):
/// - TopAppBar: "Heart" (28sp, FontWeight Black), and when connected a
///   date pill (surfaceHigh, radius 20, "Today"/"MMM d" 13sp SemiBold
///   + 16dp chevron-down) and a refresh icon button.
/// - The date pill opens a date picker (native: Material3
///   DatePickerDialog, selectable range = today minus 180 days
///   through today). Picking a date reloads that date's series.
/// - Refresh = native `viewModel.sync(force = true)`: bypasses the
///   native 5-minute sync throttle; here it simply re-reads Health
///   Connect for the selected date (the Dart bridge has no throttle).
/// - While a load runs AND data is already on screen, native's inline
///   "Updating sync data..." strip shows (14dp spinner + 12sp text)
///   — values are never wiped for a spinner (stale-while-revalidate
///   via [HeartDataCache]: cached values render on the first frame,
///   the refresh swaps in quietly).
/// - Not connected: native's full-screen "Connect Vital Signs" state.
///   Its Link button launches the HC permission flow directly in
///   native; here the house compliance rule (Juno MF-3, round 12)
///   puts the prominent disclosure BEFORE the system dialog, exactly
///   like the Connections screen. Flagged in the round report.
///
/// Data definitions live in heart_data.dart with file/line traces.
/// Awake window unified in Round 26 (founder decision Oct 12, 2026):
/// hours 7..22 everywhere — the Heart VM and the snapshot code agree.
class HeartScreen extends StatefulWidget {
  final String? email;

  /// Injectable for tests; defaults to a real HealthConnectService.
  final HealthConnectService? healthConnectService;

  /// Injectable for tests; defaults to the shared [HeartDataCache].
  final HeartDataCache? cache;

  /// Injectable for tests; defaults to the shared
  /// [HealthHistoryStore] — the store-first source this screen now
  /// seeds its first paint from (Heart store-first fix).
  final HealthHistoryStore? historyStore;

  /// Injectable for tests; defaults to the shared
  /// [HeartDaySeriesStore] — the per-day local raw-series store
  /// the instant-load paint and delta reads key off (Heart
  /// Instant Load, Dec 6, 2026).
  final HeartDaySeriesStore? seriesStore;

  /// Injectable for tests; defaults to the shared
  /// [HeartDayDetailStore] — the finalized-day detail store a
  /// past day paints from with zero Health Connect reads
  /// (Heart History Cache, Dec 6, 2026).
  final HeartDayDetailStore? detailStore;

  /// Test seam: the date the screen opens on. Production leaves it
  /// null and the screen opens on today, exactly as before.
  final DateTime? initialDate;

  /// Heart/Sleep toggle (founder, Nov 23, 2026) — supplied by the
  /// shell, which owns the heart slot's mode. The moon button in
  /// the AppBar calls it to switch the slot to the Sleep screen.
  final VoidCallback? onShowSleep;

  /// HEART RIDER 3 (Dec 5, 2026, F6) — test seam for the
  /// stale-stamp capture trigger: production leaves it null and
  /// the screen calls the SAME foreground capture entry Home's
  /// app-open path uses (`HealthHistorySync.captureOnAppOpen`,
  /// main.dart) — identical throttle/floor/single-flight
  /// semantics, no second capture stack.
  final Future<bool> Function()? staleCaptureTrigger;

  /// A2 test health (Dec 2026) — clock seam for the screen's
  /// calendar reads ("today", the initial selected date, the date
  /// picker's range). Production leaves it null: [DateTime.now],
  /// behavior unchanged. Tests pin it so a date-picker test cannot
  /// depend on the real calendar day. Elapsed-time reads (the stale
  /// stamp age, synced-ago, diagnostic timestamps) stay on the real
  /// clock by design — they measure real time, not a date key.
  final DateTime Function()? now;

  /// Keep-alive tabs (Dec 22, 2026) - fires when the shell shows
  /// this already-mounted screen again, so the open-time loads
  /// re-run behind the painted (cached) UI. Null outside the shell.
  final Listenable? reentry;

  const HeartScreen({
    super.key,
    this.reentry,
    this.email,
    this.healthConnectService,
    this.cache,
    this.historyStore,
    this.seriesStore,
    this.detailStore,
    this.initialDate,
    this.onShowSleep,
    this.staleCaptureTrigger,
    this.now,
  });

  @override
  State<HeartScreen> createState() => _HeartScreenState();
}

class _HeartScreenState extends State<HeartScreen> {
  late final HealthConnectService _service;
  late final HeartDataCache _cache;
  late final HealthHistoryStore _store;
  late final HeartDaySeriesStore _seriesStore;
  late final HeartDayDetailStore _detailStore;

  /// Heart Instant Load (Dec 6, 2026) — the overlap a delta
  /// read re-reads behind the day's watermark: small enough to
  /// keep the delta tiny, large enough to catch the samples a
  /// Fitbit sync lands slightly out of order at the seam.
  static const Duration deltaOverlap = Duration(minutes: 15);

  /// Per-date Health Connect minute aggregates fetched for the
  /// pattern chart while the date has no local raw series
  /// (ACCEPTANCE D). Chart-only: never a card value. An entry
  /// is dropped the moment real samples for the date land —
  /// the series replaces the buckets in the same painter.
  final Map<String, List<HrMinuteBucket>> _chartBucketsByDate = {};

  bool? _connected; // null = first check not landed yet
  bool _requesting = false;
  String? _error;
  late DateTime _selectedDate;
  HeartDayData? _data;
  DateTime? _lastSyncAt;

  /// Heart store-first fix — per-date in-flight load tracking,
  /// replacing the single `_loading` flag whose `if (_loading)
  /// return` guard DROPPED a date pick made during a pending load
  /// (and the finishing load then applied its result under the NEW
  /// date's key). A picked date now starts its own load; a
  /// same-date duplicate still joins the in-flight one.
  final Set<String> _inFlightDates = <String>{};

  /// Intraday heart-read fix — the dates whose IN-FLIGHT chunked
  /// load has landed at least one window (progress callback).
  /// Drives the Juno Ruling 1 loading state: a selected date in
  /// flight, NOT in this set, and with no seed data on screen
  /// renders `Loading heart data...` with the data cards
  /// suppressed; the moment a window lands the date enters this
  /// set and the progressive fill paints. Entries are removed
  /// when the date's load finishes.
  final Set<String> _landedLoadDates = <String>{};

  /// Whether a load for the SELECTED date is in flight — the
  /// spinner strip and the refresh button key off this, exactly as
  /// they keyed off the old single flag.
  bool get _loading => _inFlightDates.contains(_dateStr);

  /// The date whose most recent finished load FAILED (any read
  /// error, including READ_TIMEOUT), or null. Juno §1/§2: the
  /// failure states render only for the selected date, only after
  /// its load finished (spinner cleared — [_loading] false), and a
  /// successful refresh for the date clears the flag in the same
  /// update that swaps the fresh data in.
  String? _failedDateStr;

  /// The date whose most recent finished load SUCCEEDED with zero
  /// samples (no error, no partial), or null. Juno §1b.1/§1b.2: a
  /// successful-but-empty read is an UNEXAMINED day — the spikes
  /// card renders the two ruled no-readings lines for it when no
  /// examined data backs the card. Set/cleared in the same update
  /// that resolves the date's load, exactly like [_failedDateStr].
  String? _noReadingsDateStr;

  /// The history-store row for the selected date, when one exists
  /// — the store-first seed's source and Spike Review's stored
  /// count. Kept beside [_data] because a series-derived [_data]
  /// carries no stored fields.
  DailyBiometrics? _storeRow;

  /// HC Grant Hardening §3.4 — the availability snapshot the last
  /// connection check probed; the wedge derivation and the repair
  /// card read from it (plus [_hrReadBlocked]).
  HcAvailability? _lastSnapshot;

  /// iOS surface truth (Juno Heart/Home addendum, 2026-11-22) — on
  /// iOS this screen's gate derives from [probeIosAvailability]
  /// ONLY: the Android grant snapshot, the Android persisted-grant
  /// key, and the Android status pipeline never paint this screen
  /// on iOS. Null until the first iOS probe lands.
  IosHealthAvailability? _iosAvailability;

  /// This screen's HR-read wedge evidence from the most recent
  /// load: true when the HR read failed with a SecurityException,
  /// false when it completed (data or honest empty), null when no
  /// load has run since the last check — the snapshot's probe
  /// evidence decides then (see [_hrWedged]).
  bool? _hrReadBlocked;

  /// The repair card's second step (remove-access directions) —
  /// set when an in-place repair attempt did not clear the wedge.
  bool _repairSecondStep = false;
  bool _repairing = false;

  /// HC Grant Hardening §3.2 — this screen's wedged state: HR is
  /// granted (verified, from the snapshot) AND the HR read path is
  /// blocked — proven either by this screen's own read outcome or,
  /// before any load has run, by the snapshot's stale-wedged probe
  /// evidence. A completed HR read (data or honest empty) clears
  /// it: dismissal is derived from the state, never latched.
  bool get _hrWedged {
    final snapshot = _lastSnapshot;
    if (snapshot == null || !snapshot.grantKnown) return false;
    if (snapshot.missingPermissions.contains(
      'android.permission.health.READ_HEART_RATE',
    )) {
      return false;
    }
    final blocked = _hrReadBlocked;
    if (blocked != null) return blocked;
    return snapshot.staleWedged;
  }

  String get _dateStr => _fmtDate(_selectedDate);
  DateTime _now() => (widget.now ?? DateTime.now)();

  String get _todayStr => _fmtDate(_now());

  /// The day's real sleep sessions, clipped to that date, keyed by
  /// "YYYY-MM-DD" (awake-average accuracy, Dec 30, 2026). Read from
  /// Health Connect behind the paint; a date with no entry simply
  /// has no sleep read yet and the averages fall back to the clock
  /// window alone. Nothing is invented: an unreadable sleep source
  /// leaves the entry absent.
  final Map<String, List<HrInterval>> _sleepByDate = {};
  final Set<String> _sleepFetchedDates = {};

  List<HrInterval> _sleepFor(String dateStr) =>
      _sleepByDate[dateStr] ?? const <HrInterval>[];

  /// Reads the sleep sessions that touch [dateStr] once per date and
  /// re-applies the day's averages when they land. Best-effort: any
  /// failure leaves the clock-window averages exactly as they are.
  /// [now] is the caller's own clock snapshot — this never reads the
  /// clock itself, so it cannot sit between a load's two reads.
  Future<void> _ensureSleepFor(String dateStr, DateTime now) async {
    if (!_sleepFetchedDates.add(dateStr)) return;
    final day = _parseDateStr(dateStr);
    if (day == null) return;
    final ageDays = now.difference(day).inDays;
    final days = (ageDays < 0 ? 0 : ageDays) + 2;
    List<({int startMs, int endMs, int asleepMinutes})> sessions;
    try {
      sessions = await _service.readSleepSessions(days > 90 ? 90 : days);
    } catch (_) {
      _sleepFetchedDates.remove(dateStr);
      return;
    }
    final dayStartMs = day.millisecondsSinceEpoch;
    final dayEndMs =
        DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch;
    final intervals = <HrInterval>[];
    for (final s in sessions) {
      final start = s.startMs < dayStartMs ? dayStartMs : s.startMs;
      final end = s.endMs > dayEndMs ? dayEndMs : s.endMs;
      if (end > start) intervals.add((startMs: start, endMs: end));
    }
    if (intervals.isEmpty) {
      _sleepByDate[dateStr] = const <HrInterval>[];
      return;
    }
    if (!mounted) return;
    setState(() {
      _sleepByDate[dateStr] = intervals;
      final d = _data;
      if (dateStr == _dateStr && d != null) {
        _data = d.withSleepIntervals(intervals);
      }
    });
  }

  /// "YYYY-MM-DD" at device-local midnight, or null when unparseable.
  static DateTime? _parseDateStr(String dateStr) {
    final parts = dateStr.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  static String _fmtDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The stored-summary seed for [dateStr] from [row], or null
  /// when the row holds no heart summary fields. Pure: callers
  /// own the state assignment.
  HeartDayData? _storeSeedFor(String dateStr, DailyBiometrics? row) {
    if (row == null || row.date != dateStr) return null;
    final summary = row.heartAggregate?.summaryAt(_now());
    if (summary == null) return null;
    return HeartDayData.fromStoredSummary(
      spikeCount: summary.spikeCount,
      maxHrBpm: summary.maxBpm,
      minutesOver100: summary.minutesOver100,
      minutesOver120: summary.minutesOver120,
      restingHrBpm: row.restingHrBpm,
      storedSpikeEvents: summary.spikeEvents,
    );
  }

  /// Seeds [_data] / [_storeRow] for the selected date from what
  /// is already in memory: the cache's raw series wins where
  /// present; otherwise the store row's summary renders (ANY date,
  /// including past days, with zero bridge reads). Never replaces
  /// a renderable series with a summary. Call inside setState or
  /// initState.
  void _seedFromLocalSources() {
    _storeRow = _store.peekDay(_dateStr);
    final cached = _cache.snapshot(_dateStr);
    if (cached != null && cached.samples.isNotEmpty) {
      _data = cached.withSleepIntervals(_sleepFor(_dateStr));
      return;
    }
    // Heart Instant Load (Dec 6, 2026) — the day-series store's
    // persisted series is the next seed: a real series with
    // detail (chart, averages, spike list) beats the summary
    // seed, and it is what the capture walk keeps current
    // behind this screen. An EMPTY series paints nothing extra
    // (B4) — the summary seed below still stands.
    final series = _seriesStore.peekDay(_dateStr);
    if (series != null && series.samples.isNotEmpty) {
      _data = HeartDayData.fromSamples(series.samples,
                sleepIntervals: _sleepFor(_dateStr));
      return;
    }
    // Heart History Cache (Dec 6, 2026) — a finalized day's
    // stored bundle outranks the summary seed: it carries the
    // day's real averages, chart buckets, and spike events,
    // where the seed carries only the summary's fields. A
    // raw series (above) still supersedes it — the capture
    // walk may have clean-read the day after the screen
    // finalized it from a partial fetch.
    final detail = _detailStore.peekDay(_dateStr);
    if (detail != null && detail.isDetail) {
      _data = detail.toDayData();
      _chartBucketsByDate[_dateStr] = detail.buckets;
      if (detail.partial) _error = heartPartialMessage;
      return;
    }
    final seed = _storeSeedFor(_dateStr, _storeRow);
    if (seed != null) {
      _data = seed;
      return;
    }
    if (cached != null) _data = cached;
  }

  /// The Health Connect row's sync stamp: the Heart cache's stamp
  /// floored by the capture's stamp (Heart store-first fix). The
  /// row previously read ONLY the cache stamp, which failed Heart
  /// loads are forbidden from advancing — so it said "Not synced
  /// yet" forever over a store the capture had already synced.
  /// The floor can never move the stamp BACKWARD: the later of
  /// the two real stamps wins.
  DateTime? _effectiveLastSyncAt() {
    var t = _cache.lastSyncAt ?? _lastSyncAt;
    final capMs = _store.lastCaptureMs;
    if (capMs != null) {
      final cap = DateTime.fromMillisecondsSinceEpoch(capMs);
      if (t == null || cap.isAfter(t)) t = cap;
    }
    return t;
  }

  /// HEART RIDER 3 (Dec 5, 2026, F6) — the stale-stamp horizon:
  /// a Heart open whose effective sync stamp is older than this
  /// triggers a foreground capture behind the painted screen.
  static const Duration staleStampHorizon = Duration(minutes: 60);

  bool _staleCaptureFired = false;

  /// Fires the app-open capture entry ONCE per screen open when
  /// the effective sync stamp is older than [staleStampHorizon]
  /// (ACCEPTANCE E1/E2: a stamp 60 minutes old or fresher — or
  /// no stamp at all — triggers nothing extra; the entry's own
  /// 30-minute floor and single-flight semantics still govern
  /// whether a capture actually runs). The screen paints
  /// store-first regardless; nothing here blocks on the capture.
  /// Evaluated at init and again when the history store's warm
  /// lands (a cold start's stamp may only exist on disk).
  void _maybeTriggerStaleCapture() {
    if (_staleCaptureFired) return;
    final stamp = _effectiveLastSyncAt();
    if (stamp == null) return;
    final age = DateTime.now().difference(stamp);
    if (age <= staleStampHorizon) return;
    _staleCaptureFired = true;
    final trigger = widget.staleCaptureTrigger ??
        HealthHistorySync.instance.captureOnAppOpen;
    unawaited(trigger());
  }

  /// Records this screen's own live-read outcome into the capture
  /// diagnostics (a `heartRead` entry — see
  /// [HealthHistoryStore.recordCaptureDiagnostics]). Fire-and-
  /// forget by design: diagnostics must never fail a load, and the
  /// store call itself never throws.
  Future<void> _recordHeartRead({
    required bool failed,
    required String? errorCode,
    required int sampleCount,
    String? partialCode,
    int? windowsTotal,
    int? windowsLanded,
    int? windowsMissing,
    int? elapsedMs,
  }) async {
    try {
      await _store.recordCaptureDiagnostics(
        failures: failed
            ? {'heartRead': errorCode ?? 'HEART_READ_FAILED'}
            : const {},
        succeeded: failed ? const {} : const {'heartRead'},
        atMs: DateTime.now().millisecondsSinceEpoch,
        heartReadErrorCode: failed ? (errorCode ?? 'HEART_READ_FAILED') : null,
        heartReadSampleCount: sampleCount,
        // R1 recording fix (Dec 3, 2026): persist the partial
        // code too, so a partial-empty read never records
        // identically to a clean-empty read again.
        heartReadPartialCode: partialCode,
        // Intraday heart-read fix (Dec 4, 2026): the chunked
        // reader's window ledger, aggregate counts only (Juno
        // Ruling 3 §3.2 — windows total/landed/missing + elapsed
        // ms; no per-window breakdown, no sample data).
        heartReadWindowsTotal: windowsTotal,
        heartReadWindowsLanded: windowsLanded,
        heartReadWindowsMissing: windowsMissing,
        heartReadElapsedMs: elapsedMs,
      );
    } catch (_) {
      // Diagnostics are best-effort; the load's outcome stands.
    }
  }

  @override
  void initState() {
    super.initState();
    _service = widget.healthConnectService ?? HealthConnectService();
    _cache = widget.cache ?? HeartDataCache.instance;
    _store = widget.historyStore ?? HealthHistoryStore.instance;
    _seriesStore = widget.seriesStore ?? HeartDaySeriesStore.instance;
    _detailStore = widget.detailStore ?? HeartDayDetailStore.instance;
    _selectedDate = widget.initialDate ?? _now();
    // Instant first paint from local sources (memory): the cache's
    // series, or the history store's summary for the date — the
    // store-first seed. The live read refreshes BEHIND this paint.
    _seedFromLocalSources();
    _lastSyncAt = _effectiveLastSyncAt();
    // HEART RIDER 3 (F6): a stale effective stamp at open fires
    // the foreground capture behind this first paint.
    _maybeTriggerStaleCapture();
    widget.reentry?.addListener(_onTabReentered);
    unawaited(_init());
  }

  /// Keep-alive tabs (Dec 22, 2026) - the shell showed this screen
  /// again. This re-runs the same open-time loads `initState`
  /// fires, which is what returning to this tab did back when
  /// every visit built a brand new screen.
  void _onTabReentered() {
    if (!mounted) return;
    _maybeTriggerStaleCapture();
    unawaited(_init());
  }

  Future<void> _init() async {
    final claims = await Future.wait([
      _cache.clearIfOwnerMismatch(widget.email),
      _seriesStore.clearIfOwnerMismatch(widget.email),
      _detailStore.clearIfOwnerMismatch(widget.email),
    ]);
    if (claims.any((c) => c)) {
      // Owner-gate revision (Dec 9, 2026): a claim wiped a
      // store this screen may already have seeded from —
      // initState seeds before the claims land, and the reseed
      // below only ever ADDS data, so a wiped store's copy
      // would otherwise survive in widget state for the whole
      // visit (VERA-COLDOPEN). Drop the seeded state for the
      // selected date; the warm + reseed below repopulate it
      // from this account's own sources only.
      _data = null;
      _chartBucketsByDate.remove(_dateStr);
      _error = null;
    }
    // Owner-gate revision (Dec 9, 2026): every bound warm in
    // this _init runs only under a KNOWN account. A warm with
    // no account adopts an owned blob unchecked (the stores'
    // standing no-account contract, kept for the background
    // and recovery paths) — a display path must never be the
    // adopter that puts a previous account's day in front of
    // an unidentified session. Under no account the screen
    // simply loads live.
    if (_data == null && widget.email != null) {
      await _cache.warmFromDisk(currentEmail: widget.email);
    }
    if (!mounted) return;
    setState(() {
      _seedFromLocalSources();
      _lastSyncAt = _effectiveLastSyncAt();
    });
    // Warm the history store CONCURRENTLY — first paint and the
    // connection check never gate on a storage read (a slow or
    // wedged store must not reproduce the original "nothing
    // loads" failure in a new costume). When the warm lands, a
    // seed-only screen upgrades from the store (a cold start's
    // disk blob may hold the selected date's summary even when
    // memory started empty); live samples on screen are never
    // replaced by a seed.
    if (widget.email != null) {
        unawaited(
        _store.warmFromDisk(currentEmail: widget.email).then((_) {
          if (!mounted) return;
          // The warm may be the first moment the persisted capture
          // stamp is readable — re-evaluate the F6 stale trigger
          // against it (no-op once fired, or while fresh).
          _maybeTriggerStaleCapture();
          final d = _data;
          if (d == null || d.storedSummaryOnly || d.samples.isEmpty) {
            setState(() {
              _seedFromLocalSources();
              _lastSyncAt = _effectiveLastSyncAt() ?? _lastSyncAt;
            });
          }
        }),
      );
    }
    // Heart Instant Load (Dec 6, 2026) — the day-series store
    // warms concurrently the same way: when it lands, a
    // seed-only screen upgrades to the persisted series (the
    // cold-open paint path — the summary seed never blocks it).
    if (widget.email != null) {
        unawaited(
        _seriesStore.warmFromDisk(currentEmail: widget.email).then((_) {
          if (!mounted) return;
          final d = _data;
          if (d == null || d.storedSummaryOnly || d.samples.isEmpty) {
            setState(() {
              _seedFromLocalSources();
              _lastSyncAt = _effectiveLastSyncAt() ?? _lastSyncAt;
            });
          }
        }),
      );
    }
    // Heart History Cache (Dec 6, 2026) — the finalized-day
    // detail store warms concurrently the same way: when it
    // lands, a seed-only screen upgrades to the day's stored
    // bundle (a finalized day's full paint, still with zero
    // Health Connect reads — _load resolves it locally).
    if (widget.email != null) {
        unawaited(
        _detailStore.warmFromDisk(currentEmail: widget.email).then((_) {
          if (!mounted) return;
          final d = _data;
          if (d == null || d.storedSummaryOnly || d.samples.isEmpty) {
            setState(() {
              _seedFromLocalSources();
              _lastSyncAt = _effectiveLastSyncAt() ?? _lastSyncAt;
            });
          }
        }),
      );
    }
    await _checkConnectionAndLoad();
  }

  Future<void> _checkConnectionAndLoad({bool forceLoad = false}) async {
    if (_service.isIOS) {
      // iOS surface truth (Juno Heart/Home addendum §2.0): the gate
      // is the four-state iOS probe and nothing else. State 2
      // (requested AND a real read returned data) is the only state
      // that earns the connected body; States 1/3/4 get their own
      // signed presentations (see _iosBody). The probe never throws
      // by contract; the catch-all maps any platform surprise to
      // unavailable rather than to the Android persisted fallback.
      IosHealthAvailability iosSnapshot;
      try {
        iosSnapshot = await _service.probeIosAvailability();
      } catch (_) {
        iosSnapshot = const IosHealthAvailability(
          state: IosHealthAvailabilityState.unavailable,
          requested: false,
          hasData: false,
        );
      }
      if (!mounted) return;
      final iosConnected =
          iosSnapshot.state == IosHealthAvailabilityState.connected;
      setState(() {
        _iosAvailability = iosSnapshot;
        _connected = iosConnected;
      });
      if (iosConnected) await _load(force: forceLoad);
      return;
    }
    // HC Grant Hardening §3.4 — the layout gate is the grant state
    // for HEART's permission set alone (READ_HEART_RATE), derived
    // from ONE availability probe — never the global
    // all-15-required verdict the old isConnected() check imposed:
    // a missing unrelated permission (Weight, say) no longer
    // paints this screen "not connected", and a granted HR with an
    // unknown grant layer still attempts its read.
    // Bounded (same defect class as the BP screen's check and the
    // Heart read wedge): a stalled HC platform call used to leave
    // _connected null forever — no date pill, no load, all "--".
    // The bound uses the shared readTimeout; expiry synthesizes
    // an unknown snapshot, which takes the attempt-the-load branch
    // below (Heart fix F1) exactly like any other unknown probe.
    HcAvailability snapshot;
    try {
      snapshot = await _service.probeAvailability().timeout(
        HealthConnectService.readTimeout,
      );
    } catch (_) {
      // Timeout or throw: an unknown snapshot, which takes the
      // attempt-the-load branch below (Heart fix F1). (The real
      // probe never throws by contract; the catch-all keeps that
      // parity for any platform-channel surprise underneath it.)
      snapshot = const HcAvailability(
        serviceAvailable: false,
        grantedPermissions: null,
        bridgeErrorCode: 'PROBE_TIMEOUT',
        stepsProbe: null,
        persistedConnected: false,
      );
    }
    bool connected;
    if (snapshot.status == HealthConnectStatus.unavailable) {
      connected = false;
    } else if (snapshot.grantKnown) {
      // Verified-missing HR → the Link layout; granted HR → body.
      connected =
          hcGrantStateFor(heartPermissions, snapshot.missingIfKnown) !=
          HcGrantState.none;
    } else {
      // Grant layer unknown (bridge error / probe timeout). Heart
      // fix F1: this branch used to fall back to
      // hasPersistedConnection() and paint its verdict — but that
      // check judged the persisted set against a permission no
      // grant can ever contain (see F2 in
      // health_connect_service.dart), so it was constant-false and
      // ANY unknown probe painted the Connect view and blocked the
      // day's load for a fully connected user. The doctrine is the
      // app's own (hcShouldAttemptRead): unknown ⇒ attempt. Paint
      // the connected body and let _load be the proof — its error
      // path surfaces dead reads honestly over the stored seed
      // (hardening #6), so a genuinely broken read still shows its
      // failure, just never as a false "not connected" verdict.
      // The Connect view now paints only on a verified-missing
      // READ_HEART_RATE (the grantKnown branch above) or a true
      // unavailable status.
      connected = true;
    }
    if (!mounted) return;
    setState(() {
      _connected = connected;
      _lastSnapshot = snapshot;
      // A fresh check re-derives the wedge from the probe; the
      // load below replaces the read evidence for this check.
      _hrReadBlocked = null;
      if (!_hrWedged) _repairSecondStep = false;
    });
    if (connected) await _load(force: forceLoad);
  }

  static const _pastDayWarmTimeout = Duration(milliseconds: 250);

  /// Heart completion-load deadline (Dec 10, 2026) — the
  /// completion read's per-window bridge calls are each
  /// bounded (30 s), but the LOAD as a whole carried no
  /// deadline: a bridge that keeps stalling windows could
  /// hold this screen's spinner for ~36 minutes with no
  /// error surface (FOUNDER-DEC9-LOADING.md, Q4). The load
  /// now stops WAITING at this generous bound and terminates
  /// through the existing partial classification with
  /// whatever has landed by then; the read itself is left
  /// to finish detached (bound the wait, not the read) and
  /// the day stays refillable — the finality rules are
  /// unchanged.
  static const _completionLoadDeadline = Duration(minutes: 5);
  Completer<void>? _disposeSignal;

  /// Live completion-load deadline timers (deadline fix,
  /// Dec 10, 2026) — each is cancelled when its read lands,
  /// and all are cancelled on dispose, so no deadline timer
  /// ever outlives the screen that set it.
  final Set<Timer> _loadDeadlineTimers = {};

  @override
  void dispose() {
    widget.reentry?.removeListener(_onTabReentered);
    for (final timer in _loadDeadlineTimers) {
      timer.cancel();
    }
    _loadDeadlineTimers.clear();
    _disposeSignal?.complete();
    super.dispose();
  }

  /// Races a completion [read] against
  /// [_completionLoadDeadline] (deadline fix, Dec 10, 2026).
  /// The read is never cancelled: whichever side loses
  /// finishes detached, and the caller stands the read's
  /// late progress down. When the deadline wins, the load
  /// terminates with [onDeadline]'s synthesized outcome
  /// instead of waiting for the read's own resolution.
  Future<HcReadOutcome<List<HrSample>>> _awaitWithDeadline(
    Future<HcReadOutcome<List<HrSample>>> read, {
    required HcReadOutcome<List<HrSample>> Function() onDeadline,
  }) {
    final completer = Completer<HcReadOutcome<List<HrSample>>>();
    late final Timer timer;
    timer = Timer(_completionLoadDeadline, () {
      _loadDeadlineTimers.remove(timer);
      if (!completer.isCompleted) completer.complete(onDeadline());
    });
    _loadDeadlineTimers.add(timer);
    read.then((outcome) {
      timer.cancel();
      _loadDeadlineTimers.remove(timer);
      if (!completer.isCompleted) completer.complete(outcome);
    }, onError: (Object e, StackTrace st) {
      timer.cancel();
      _loadDeadlineTimers.remove(timer);
      if (!completer.isCompleted) completer.completeError(e, st);
    });
    return completer.future;
  }

  Future<void> _load({bool force = false}) async {
    // Heart store-first fix — capture the date at entry and apply
    // the result under THAT key. The old code re-evaluated the
    // `_dateStr` getter after the await, so a load that finished
    // after a date switch applied the OLD date's result under the
    // NEW date's key.
    final dateStr = _dateStr;
    // VERA-HEART2 (Dec 9, 2026): ONE clock snapshot drives the
    // whole load — the freshness check, the delta bounds, and
    // the startedAsToday classification all read loadNow /
    // loadNowMs, never the clock again. Two reads taken
    // moments apart across a midnight boundary could classify
    // the same load two ways (a today-delta bounded by the
    // pre-midnight clock, finalized by the post-midnight one).
    final loadNow = _now();
    final loadNowMs = DateTime.now().millisecondsSinceEpoch;
    // Awake-average accuracy (Dec 30, 2026): the day's sleep
    // sessions are read alongside the series, never ahead of it —
    // the paint never waits on this, and it uses the load's own
    // clock snapshot rather than reading the clock again.
    unawaited(_ensureSleepFor(dateStr, loadNow));
    final loadOwner = _store.ownerStamp;
    // Per-date in-flight tracking: a load already running for THIS
    // date joins (returns); a load running for ANOTHER date no
    // longer drops this one — the picked date starts its own load.
    if (_inFlightDates.contains(dateStr)) return;
    // Perf package (Nov 2, 2026) — freshness skip: when this date's
    // series was successfully loaded within HeartDataCache's fresh
    // window (by this screen, or by Home's vitals load writing
    // through to the same cache), the painted cache IS the current
    // data — re-reading the full raw day from Health Connect would
    // return the same series and only cost the wait. The skip never
    // applies to a forced load (refresh button, Connections return,
    // permission grant), and a date with no cached series always
    // loads as before.
    if (!force && _cache.isFresh(dateStr)) {
      final cached = _cache.snapshot(dateStr);
      if (cached != null) {
        if (mounted && dateStr == _dateStr) {
          setState(() {
            _data = cached;
            _lastSyncAt = _effectiveLastSyncAt();
            _error = null;
            if (_failedDateStr == dateStr) _failedDateStr = null;
            if (_noReadingsDateStr == dateStr) _noReadingsDateStr = null;
          });
        }
        return;
      }
    }
    // Heart Instant Load (Dec 6, 2026) — the day-series store
    // decides before any read is considered. A COMPLETE day
    // (finished, read clean end to end once) paints from its
    // persisted series and is never re-read — not even by the
    // refresh button (ACCEPTANCE C1). A fresh TODAY series
    // (watermark inside the cache's own fresh window) paints
    // with no read. Anything else with a series falls through
    // to the read below, which becomes a bounded DELTA read
    // off the series' watermark instead of a full-day read.
    final todayStr = _fmtDate(loadNow);
    var resolvedSeries = _seriesStore.peekDay(dateStr);
    var joinedInFlight = false;
    if (dateStr.compareTo(todayStr) < 0 &&
        resolvedSeries?.complete != true &&
        _detailStore.peekDay(dateStr)?.isFinal != true) {
      final pending = [
        ?_seriesStore.pendingWarm,
        ?_detailStore.pendingWarm,
      ];
      if (pending.isNotEmpty) {
        _inFlightDates.add(dateStr);
        joinedInFlight = true;
        final disposeSignal = _disposeSignal ??= Completer<void>();
        await Future.any<void>([
          Future.wait(pending),
          disposeSignal.future,
        ]).timeout(_pastDayWarmTimeout, onTimeout: () {});
        if (!mounted) {
          _inFlightDates.remove(dateStr);
          return;
        }
        resolvedSeries = _seriesStore.peekDay(dateStr);
      }
    }
    // Past-Day Heart Read Truncation Fix (Dec 7, 2026): set
    // when the day's stored detail verdict is REFILLABLE —
    // its bundle paints as this load's seed, but the load
    // falls through and fills the day instead of serving
    // the subset as truth (ACCEPTANCE D2).
    var refillingDetail = false;
    // Heart History Cache (Dec 6, 2026) — a PAST day resolves
    // locally before any Health Connect read is considered
    // (ACCEPTANCE D1–D3): a complete raw series may sit on
    // disk unloaded (it supersedes any verdict — the capture
    // walk may have clean-read the day after the screen
    // finalized it from a partial fetch), and a finalized
    // verdict paints with ZERO bridge reads. Today never
    // resolves here — it keeps the instant-load behavior
    // (paint from the store, delta sync behind it) and
    // finalizes when it rolls over.
    //
    // Probe memory first and disk only for an index-known date whose
    // warm has finished. A wedged eager day read can leave the index
    // populated, so probing that store after timeout could block again.
    // Keep the in-flight claim until the live load or a local return.
    if (dateStr != todayStr) {
      var detail = _detailStore.peekDay(dateStr);
      if (resolvedSeries == null &&
          _seriesStore.isWarmed &&
          _seriesStore.pendingWarm == null &&
          _seriesStore.hasDay(dateStr)) {
        if (!joinedInFlight) {
          _inFlightDates.add(dateStr);
          joinedInFlight = true;
        }
        try {
          // Bounded like the warm join above (deadline fix,
          // Dec 10, 2026): a wedged storage read must never
          // park the load — on timeout the day resolves as
          // not-locally-known and the load falls through to
          // the read path, exactly as a missing copy does.
          resolvedSeries = await _seriesStore
              .readDay(dateStr)
              .timeout(_pastDayWarmTimeout, onTimeout: () => null);
        } catch (_) {
          resolvedSeries = null;
        }
      }
      if ((resolvedSeries == null || !resolvedSeries.complete) &&
          detail == null &&
          _detailStore.isWarmed &&
          _detailStore.pendingWarm == null &&
          _detailStore.hasVerdict(dateStr)) {
        if (!joinedInFlight) {
          _inFlightDates.add(dateStr);
          joinedInFlight = true;
        }
        try {
          // Same bound as the series read above (deadline
          // fix, Dec 10, 2026): a wedged verdict read falls
          // through to the read path instead of parking.
          detail = await _detailStore
              .readDay(dateStr)
              .timeout(_pastDayWarmTimeout, onTimeout: () => null);
        } catch (_) {
          detail = null;
        }
      }
      if (detail != null &&
          (resolvedSeries == null || !resolvedSeries.complete)) {
        if (!detail.isFinal) {
          // A refillable verdict does NOT resolve the day
          // (truncation fix, ACCEPTANCE D2): the bundle is
          // already the seed paint, and this load falls
          // through to the read path to fill the day. The
          // in-flight join stays in the set — the read path
          // owns it from here, exactly like the pre-package
          // fall-through in the doctrine comment above.
          refillingDetail = true;
        } else {
        if (joinedInFlight) _inFlightDates.remove(dateStr);
        final resolvedDetail = detail;
        if (mounted && dateStr == _dateStr) {
          setState(() {
            if (resolvedDetail.isDetail) {
              _data = resolvedDetail.toDayData();
              _chartBucketsByDate[dateStr] = resolvedDetail.buckets;
              if (_noReadingsDateStr == dateStr) {
                _noReadingsDateStr = null;
              }
            } else {
              // summaryOnly: the stored-summary seed stands
              // (painted at seed time); with no seed the day
              // is examined-empty — the Juno §1b mark.
              final seed =
                  _storeSeedFor(dateStr, _store.peekDay(dateStr));
              if (seed != null) {
                _data = seed;
              } else {
                _noReadingsDateStr = dateStr;
              }
            }
            if (_failedDateStr == dateStr) _failedDateStr = null;
            _storeRow = _store.peekDay(dateStr);
            _lastSyncAt = _effectiveLastSyncAt();
            // The banner is part of the cached truth: a day
            // whose source fetch was partial keeps its honest
            // banner, painted in the same paint as the bundle
            // (ACCEPTANCE D4).
            _error = resolvedDetail.partial || _noReadingsDateStr == dateStr
                ? heartPartialMessage
                : null;
          });
        }
        return;
        }
      }
      if (resolvedSeries != null && resolvedSeries.complete) {
        // The complete-series branch below paints and
        // returns without touching the in-flight set — hand
        // it the set clean.
        if (joinedInFlight) _inFlightDates.remove(dateStr);
      }
    }
    final series = resolvedSeries;
    if (series != null && series.complete) {
      if (mounted && dateStr == _dateStr) {
        setState(() {
          if (series.samples.isNotEmpty) {
            _data = HeartDayData.fromSamples(series.samples,
                sleepIntervals: _sleepFor(dateStr));
            if (_noReadingsDateStr == dateStr) {
              _noReadingsDateStr = null;
            }
          } else {
            // Examined and honestly empty: the Juno §1b mark.
            // A summary seed, when one is on screen, stands —
            // its values are real stored data.
            _noReadingsDateStr = dateStr;
          }
          if (_failedDateStr == dateStr) _failedDateStr = null;
          _storeRow = _store.peekDay(dateStr);
          _lastSyncAt = _effectiveLastSyncAt();
          _error = series.samples.isEmpty ? heartPartialMessage : null;
        });
      }
      return;
    }
    final seriesFresh = series != null &&
        series.samples.isNotEmpty &&
        dateStr == _fmtDate(loadNow) &&
        loadNowMs - series.coveredThroughMs <
            HeartDataCache.freshWindow.inMilliseconds;
    if (seriesFresh && !force) {
      if (mounted && dateStr == _dateStr) {
        setState(() {
          _data = HeartDayData.fromSamples(series.samples,
              sleepIntervals: _sleepFor(dateStr));
          if (_failedDateStr == dateStr) _failedDateStr = null;
          if (_noReadingsDateStr == dateStr) _noReadingsDateStr = null;
          _storeRow = _store.peekDay(dateStr);
          _lastSyncAt = _effectiveLastSyncAt();
          _error = null;
        });
      }
      return;
    }
    _inFlightDates.add(dateStr);
    if (mounted) {
      // Repaint for the spinner strip (derived from _inFlightDates);
      // stored/cached data stays on screen behind it — the load no
      // longer gates first paint.
      setState(() => _error = null);
    }
    List<HrSample> raw = const [];
    String? errCode;
    String? partialCode;
    String? errDetails;
    int? windowsTotal;
    int? windowsLanded;
    int? windowsMissing;
    int? readElapsedMs;
    int? readCoveredThroughMs;
    var readComplete = false;
    DateTime? loadDayStart;
    var threw = false;
    // Delta bounds (ACCEPTANCE C2): with a persisted series,
    // the read covers only [watermark − overlap, day end] —
    // for today, [.., now]. The reader slices the span with
    // the same window discipline as a full read; a complete
    // day never reaches this path (it returned above).
    int? deltaFromMs;
    int? deltaUntilMs;
    if (series != null) {
      final partsD = dateStr.split('-');
      final loadDay = DateTime(int.parse(partsD[0]),
          int.parse(partsD[1]), int.parse(partsD[2]));
      final dayStartMs = loadDay.millisecondsSinceEpoch;
      var from =
          series.coveredThroughMs - deltaOverlap.inMilliseconds;
      if (from < dayStartMs) from = dayStartMs;
      deltaFromMs = from;
      deltaUntilMs = dateStr == _fmtDate(loadNow)
          ? loadNowMs
          : DateTime(loadDay.year, loadDay.month, loadDay.day + 1)
              .millisecondsSinceEpoch;
    }
    // VERA-HEART revision (Dec 9, 2026) — the load's date
    // classification is pinned HERE, at load start: whether
    // this load began as TODAY decides the terminal apply's
    // merge semantics, the series store's complete flag, and
    // whether this load may finalize the day at all. A read
    // that starts tonight and completes after midnight must
    // not be reclassified by the completion-time clock: its
    // coverage stops at its start moment, so the day stays
    // refillable and a later open finishes it. VERA-HEART2:
    // the classification reads the load's ONE clock snapshot
    // (loadNow, taken at _load entry) — the same snapshot
    // that bounded the delta above.
    final startedAsToday = dateStr == _fmtDate(loadNow);
    // Chart aggregates (ACCEPTANCE D): a series-less day with
    // a stored summary — the founder's stuck state — paints
    // its chart from ONE aggregate call while the raw read
    // runs behind it.
    if (series == null &&
        !_cache.hasSeries(dateStr) &&
        _storeSeedFor(dateStr, _store.peekDay(dateStr)) != null) {
      final partsA = dateStr.split('-');
      unawaited(_fetchChartBuckets(
        dateStr,
        DateTime(int.parse(partsA[0]), int.parse(partsA[1]),
            int.parse(partsA[2])),
      ));
    }
    try {
      // Intraday heart-read fix (Dec 4, 2026) — this load reads
      // through the CHUNKED day-reader (health_connect_service):
      // the day arrives as 12 sequential 2-hour windows over the
      // range channel path, each window bounded and retried once
      // as 1-hour halves, the whole load bounded at 90 s. The old
      // single-day read bet the whole day on one shared deadline
      // (a slow early chunk starved the later ones and the screen
      // sat on "--" until the read landed whole or not at all);
      // the F4 full-day range retry is RETIRED for this path —
      // the reader's per-window retry replaces it, and the F4
      // code path stays in the service for legacy callers.
      //
      // Vera Condition 2 discipline is preserved: the reader's
      // terminal outcome is THIS load's own object — its error /
      // partial / details / window ledger derive from this read
      // alone, never from the service's shared slot fields, so
      // concurrent per-date loads cannot cross-attribute.
      //
      // Progressive fill: each landed window fires the progress
      // callback; when the load's date is still the selected
      // date, the screen rebuilds its day data from the
      // accumulated samples merged over the cache seed (the same
      // merge the terminal apply performs) and repaints.
      // Intermediate paints are DISPLAY-ONLY: they never write
      // the cache, never stamp freshness, and never record
      // diagnostics — only the terminal outcome below does.
      final parts = dateStr.split('-');
      final dayStart = DateTime(
          int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
      loadDayStart = dayStart;
      // Deadline bookkeeping (completion-load deadline fix,
      // Dec 10, 2026): the progress callback retains its
      // latest snapshot so the deadline termination below can
      // classify exactly what landed.
      var progressSamples = const <HrSample>[];
      HrWindowLedger? progressLedger;
      var loadDeadlinePassed = false;
      final readOutcome = _service.readHrDayChunked(
        day: dayStart,
        fromMs: deltaFromMs,
        untilMs: deltaUntilMs,
        // Truncation fix (ACCEPTANCE D3): a PAST day's read
        // runs to completion — full reads and delta reads
        // alike — because its terminal outcome is the day's
        // finalization verdict, and a budget-cut verdict
        // would freeze a subset as the day's truth.
        //
        // Heart today-truncation fix (Dec 8, 2026): TODAY's
        // read runs to completion too. The Dec 7 carve-out
        // ("today keeps the budget: its data is still
        // arriving and nothing finalizes today") confused
        // finalizing with applying: tonight a budgeted today
        // read landed slice 0 only, and the terminal apply
        // below froze that subset as the day (chart to
        // 02:00, Awake "--", "Synced 34 min ago" overhead).
        // Today still never FINALIZES — the past-day
        // finalization branch below stays past-only — but
        // its read attempts the whole span before the
        // terminal apply, exactly like a past day's.
        // Progressive paint is unchanged: the progress
        // callback below fires per landed window throughout.
        runToCompletion: true,
        onProgress: (accumulated, ledger) {
          // Deadline bookkeeping (Dec 10, 2026): retain the
          // latest snapshot for a possible deadline
          // termination below; once the deadline has
          // terminated this load, late progress from the
          // detached read stands down entirely.
          if (loadDeadlinePassed) return;
          progressSamples = accumulated;
          progressLedger = ledger;
          if (!mounted) return;
          // While a refillable day's stored bundle is on
          // screen, progressive paints stand down (ACCEPTANCE
          // D2): the accumulating subset must never downgrade
          // the paint below the bundle already showing. The
          // terminal apply below swaps the completed day in.
          if (refillingDetail) return;
          // Heart Instant Load (ACCEPTANCE E2): a delta load
          // over a painted series does NOT re-derive the day
          // per window — the local data is already on screen
          // and the terminal apply below swaps the merged
          // result in once. (The base series lives in the
          // day-series store, not the cache this callback
          // merges over, so painting from it here would also
          // be wrong.) A delta over an EMPTY base still fills
          // progressively, like a first read.
          if (series != null && series.samples.isNotEmpty) return;
          if (ledger.landed > 0) _landedLoadDates.add(dateStr);
          if (dateStr != _dateStr) return;
          // Merge over the seed exactly as the terminal apply
          // does: the cache's series is the base, the accumulated
          // samples win per timestamp; with no series anywhere,
          // the store seed (already painted at seed time) stands.
          final base = _cache.snapshot(dateStr)?.samples ?? const [];
          final byTime = <int, HrSample>{
            for (final s in base) s.timeMs: s,
            for (final s in accumulated) s.timeMs: s,
          };
          final merged = byTime.values.toList()
            ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
          setState(() {
            if (merged.isNotEmpty) {
              _data = HeartDayData.fromSamples(merged,
                  sleepIntervals: _sleepFor(dateStr));
              // Real samples are painting: the chart aggregates
              // for this date stand down (ACCEPTANCE D2).
              _chartBucketsByDate.remove(dateStr);
            }
            // Juno Ruling 2: while the load is still in flight
            // with partial data landed and a window already
            // missing, the partial line may show for the missing
            // part. The terminal classification below sets the
            // final line.
            if (ledger.missing > 0 &&
                (ledger.landed > 0 || merged.isNotEmpty)) {
              _error = heartPartialMessage;
            }
          });
        },
      );
      // The whole-load deadline (see _completionLoadDeadline):
      // on expiry the load terminates through the EXISTING
      // terminal classification with exactly what has landed
      // by then. Something landed: the reader's own partial
      // shape — its partial code, every unlanded window
      // counted missing, windowUnanswered set so
      // attemptedWholeRange is false and the day's verdict
      // stays refillable, and no clean-prefix claim
      // (coveredThroughMs stays null) so the series merge
      // below stores the samples without advancing the day's
      // watermark. Nothing landed: the reader's own
      // nothing-landed terminal — its first error code, else
      // its first partial code, else READ_TIMEOUT — so a
      // bridge that never answered resolves as the hard
      // failure it is, never as a partial.
      final outcome = await _awaitWithDeadline(
        readOutcome,
        onDeadline: () {
          loadDeadlinePassed = true;
          final ledger = progressLedger;
          final elapsed = ledger?.elapsedMs ??
              DateTime.now().millisecondsSinceEpoch - loadNowMs;
          if (progressSamples.isNotEmpty) {
            final total = ledger?.total;
            final landed = ledger?.landed ?? 0;
            return HcReadOutcome<List<HrSample>>(
              value: progressSamples,
              partialCode: 'HR_SAMPLES_PARTIAL',
              windowsTotal: total,
              windowsLanded: landed,
              windowsMissing: total == null ? null : total - landed,
              elapsedMs: elapsed,
              windowUnanswered: true,
            );
          }
          final firstError = ledger?.firstErrorCode;
          final firstPartial = ledger?.firstPartialCode;
          return HcReadOutcome<List<HrSample>>(
            value: const [],
            errorCode: firstError ??
                (firstPartial == null ? 'READ_TIMEOUT' : null),
            partialCode: firstError == null ? firstPartial : null,
            windowsTotal: ledger?.total,
            windowsLanded: ledger?.landed ?? 0,
            windowsMissing: ledger?.missing,
            elapsedMs: elapsed,
            windowUnanswered: true,
          );
        },
      );
      raw = outcome.value;
      errCode = outcome.errorCode;
      partialCode = outcome.partialCode;
      errDetails = outcome.errorDetails;
      windowsTotal = outcome.windowsTotal;
      windowsLanded = outcome.windowsLanded;
      windowsMissing = outcome.windowsMissing;
      readElapsedMs = outcome.elapsedMs;
      readCoveredThroughMs = outcome.coveredThroughMs;
      readComplete = outcome.attemptedWholeRange;
    } catch (_) {
      threw = true;
    }
    // The read's OWN samples, before the delta merge below —
    // the day-series persist consumes exactly what was read.
    final readRaw = raw;
    if (series != null) {
      // Delta terminal merge: the persisted series is the
      // base, the delta's samples win per timestamp — the
      // same merge the cache apply performs, over the store
      // that actually holds this date's series. The merge
      // runs even when the delta landed ZERO samples: the
      // terminal classification below judges the MERGED day,
      // so a partial-empty delta over a non-empty stored
      // series is a partial read WITH data (counts as a sync,
      // the Juno J4 partial line over the painted series —
      // Vera C-1), never the §1/§2 failure path; a
      // partial-empty delta over an EMPTY base still merges
      // to empty and keeps the Condition 1c failure path
      // exactly as before.
      final byTime = <int, HrSample>{
        for (final s in series.samples) s.timeMs: s,
        for (final s in raw) s.timeMs: s,
      };
      raw = byTime.values.toList()
        ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    }
    // A hard failure must NOT stamp the cache's lastSyncAt —
    // "Synced just now" over a failed load is founder defect #3 —
    // and must not be persisted as a fresh blob. A partial read
    // delivered real data and counts as a sync.
    final hardFailed = threw || errCode != null;
    // B-01: a partial read that collected NOTHING is not a sync
    // either — passing it as succeeded would let the empty series
    // overwrite the cached series for the date and stamp it fresh
    // (HeartDataCache.apply also refuses an empty overwrite, so
    // the guard holds even if a caller forgets this one). A
    // partial read WITH samples still counts as a sync, exactly
    // as before, and the partial banner below still shows.
    final partialEmpty = partialCode != null && raw.isEmpty;
    // Vera Condition 1c: a partial-empty read takes the FAILED
    // path for the Juno §1/§2 state decision — its own B-01 rule
    // already holds it is "not a sync" because nothing was
    // collected, so with stored data it derives §1 and with none
    // it derives §2, never the success path's placeholder claims.
    // (Its error LINE stays the partial sentence — Juno J4: the
    // partial copy must not claim total failure — and its
    // heartRead diagnostic stays the partial's, not a failure's.)
    // VERA-HEART revision (Dec 9, 2026) — the founder's zero
    // rule applied at the verdict: a merged day with samples
    // but NO valid sample (every bpm 0) is a failed read, not
    // a sync. It stamps no freshness, persists nothing, and
    // finalizes nothing — exactly the thrown-read path below.
    final zeroOnly = raw.isNotEmpty && validHrSamples(raw).isEmpty;
    final failed = hardFailed || partialEmpty || zeroOnly;
    final countsAsSync = !failed;
    HeartDayData data;
    Future<void>? seriesPersist;
    if (threw) {
      // Keep whatever local data the date already has — the cache's
      // series, the day-series store's series, or the store seed —
      // instead of swapping in empties.
      data = _cache.snapshot(dateStr) ??
          (series != null && series.samples.isNotEmpty
              ? HeartDayData.fromSamples(series.samples,
                  sleepIntervals: _sleepFor(dateStr))
              : null) ??
          _storeSeedFor(dateStr, _store.peekDay(dateStr)) ??
          HeartDayData.empty;
    } else {
      data = _cache.apply(
        dateStr,
        raw,
        ownerEmail: widget.email,
        succeeded: countsAsSync,
        // Heart today-truncation fix (Dec 8, 2026): TODAY's
        // terminal apply union-merges over the cached series
        // — the merge the progress path above already
        // performs per window — so a thinner partial can
        // never replace a fuller cached today. A past day's
        // apply keeps replace semantics: its raw is already
        // the authoritative series merged over the store.
        mergeOverCached: startedAsToday,
      );
      // Awake-average accuracy (Dec 30, 2026): the cache derives
      // its day from samples alone; the day's sleep sessions are
      // this screen's to apply.
      data = data.withSleepIntervals(_sleepFor(dateStr));
      if (countsAsSync) unawaited(_cache.persist());
      // Heart Instant Load (Dec 6, 2026) — persist what this
      // load read into the day-series store, so the next open
      // paints locally and reads only a delta. Runs on every
      // landed outcome (clean, partial-with-samples, honest
      // empty); a thrown read read nothing and persists
      // nothing. A zero-only read (VERA-HEART revision) read
      // nothing valid and persists nothing either.
      if (loadDayStart != null && !zeroOnly) {
        seriesPersist = _persistSeriesAfterLoad(
          dateStr: dateStr,
          dayStart: loadDayStart,
          readSamples: readRaw,
          coveredThroughMs: readCoveredThroughMs,
          clean: errCode == null &&
              partialCode == null &&
              (windowsMissing ?? 0) == 0,
          wasDelta: series != null,
          isToday: startedAsToday,
        );
        unawaited(seriesPersist);
        // Heart History Cache (Dec 6, 2026) — a PAST day's
        // terminal outcome is also its finalization verdict
        // (ACCEPTANCE B1/B2): the first completed fetch of a
        // finished day is the day's last fetch. `raw` here is
        // the merged series this load applied (delta reads
        // merge over the local series first), so the bundle
        // is computed from exactly what the read path painted.
        if (!startedAsToday) {
          unawaited(_finalizePastDayAfterLoad(
            dateStr: dateStr,
            mergedSamples: raw,
            hardFailed: hardFailed,
            partial: partialCode != null || (windowsMissing ?? 0) > 0,
            clean: errCode == null &&
                partialCode == null &&
                (windowsMissing ?? 0) == 0,
            readComplete: readComplete,
          ));
        }
      }
      // Real samples landed for the date: chart aggregates
      // stand down (ACCEPTANCE D2).
      if (raw.isNotEmpty) _chartBucketsByDate.remove(dateStr);
      // A failed (or honestly empty) apply with nothing cached
      // falls back to the store seed for THIS date, so stored data
      // stays on screen behind the Juno §1 stale state.
      if (!data.hasRenderableData) {
        final seed = _storeSeedFor(dateStr, _store.peekDay(dateStr));
        if (seed != null) data = seed;
      }
    }
    // VERA-HEART2 (D4): whatever this load did — landed
    // empty, failed, or threw — the day never paints below
    // its stored detail bundle: a refillable verdict on disk
    // is the day's standing truth until a refill actually
    // replaces it with data. At the old finality rule the
    // bundle painted directly and never refilled; under the
    // corrected rule the day refills, and an empty refill
    // used to downgrade the paint to "no readings" while the
    // bundle sat on disk.
    HeartDayDetail? terminalBundle;
    if (!data.hasRenderableData) {
      final bundle = _detailStore.peekDay(dateStr);
      if (bundle != null && bundle.isDetail) {
        terminalBundle = bundle;
        data = bundle.toDayData();
        _chartBucketsByDate[dateStr] = bundle.buckets;
      }
    }
    // The Heart read's own outcome lands in the capture
    // diagnostics (heartRead entry) — the next wedge is diagnosable
    // from the store instead of invisible. Keyed on the HARD
    // failure only, from THIS load's outcome object (Condition 2):
    // a partial read — even a partial-empty one — is not a failed
    // read diagnostically, exactly as before.
    unawaited(
      _recordHeartRead(
        failed: hardFailed,
        errorCode: threw ? 'HEART_READ_FAILED' : errCode,
        sampleCount: raw.length,
        partialCode: partialCode,
        windowsTotal: windowsTotal,
        windowsLanded: windowsLanded,
        windowsMissing: windowsMissing,
        elapsedMs: readElapsedMs,
      ),
    );
    _inFlightDates.remove(dateStr);
    _landedLoadDates.remove(dateStr);
    if (!mounted) return;
    setState(() {
      _lastSyncAt = _effectiveLastSyncAt();
      // Juno §1/§2 bookkeeping: success clears the date's failure
      // in the same update that swaps its fresh data in; failure
      // marks the date so the honest state renders above the cards
      // (with the spinner now cleared).
      // VERA-HEART3 (D4b/D4c): when the terminal paint IS the
      // stored bundle (terminalBundle), the date is NOT marked
      // failed — the bundle's data has hasRenderableData false,
      // so the failed mark would trip the §2 no-data state and
      // suppress the very cards the fallback exists to paint.
      // The day renders its bundle with the failure/partial
      // sentence as the banner (the _error derivation in the
      // selected-date block below), which is the §1 shape:
      // stored data on screen, honest indication above it.
      if (failed && terminalBundle == null) {
        _failedDateStr = dateStr;
        if (_noReadingsDateStr == dateStr) _noReadingsDateStr = null;
      } else if (_failedDateStr == dateStr) {
        _failedDateStr = null;
      }
      // Juno §1b bookkeeping: a load that finished successfully
      // with zero samples (no error, no partial) marks its date
      // successful-but-empty; a successful non-empty load clears
      // its date's mark (the failed branch above clears it too).
      if (!failed && errCode == null && partialCode == null) {
        if (raw.isEmpty) {
          _noReadingsDateStr = dateStr;
        } else if (_noReadingsDateStr == dateStr) {
          _noReadingsDateStr = null;
        }
      }
      // Only the SELECTED date's completion paints. A load that
      // finishes after a date switch has already applied its
      // result to the cache under its own key above; the picked
      // date's own load paints its own data when it lands.
      if (dateStr == _dateStr) {
        _data = data;
        _storeRow = _store.peekDay(dateStr);
        // HC Grant Hardening §3.2 — this load's own wedge
        // evidence: a hard failure whose native exception class
        // is a SecurityException is the granted-but-blocked
        // signature for THIS screen's type; any completed read
        // (data, honest empty, or partial) clears it.
        _hrReadBlocked =
            hardFailed && (errDetails?.contains('SecurityException') ?? false);
        if (!_hrWedged) _repairSecondStep = false;
        if (hardFailed || zeroOnly) {
          _error = 'Could not read heart rate data.';
        } else if (partialCode != null) {
          // Juno J4 / Ruling 2 (Dec 4, 2026): partial copy must
          // not claim total failure — a partial-empty read takes
          // the §1/§2 failure path for its STATE (Condition 1c)
          // but keeps the ruled partial sentence.
          _error = heartPartialMessage;
        } else if (terminalBundle?.partial ?? false) {
          // VERA-HEART2 (D4): the day is painting from its
          // stored bundle (the refill landed empty) — the
          // bundle's honest banner rides with its data.
          _error = heartPartialMessage;
        } else {
          _error = _noReadingsDateStr == dateStr ? heartPartialMessage : null;
        }
      }
    });
    // Only an actual full-day prefix can create new evidence here.
    // A delta without verified base provenance is deliberately not
    // certified; the background capture will fill that gap.
    final startMs = loadDayStart?.millisecondsSinceEpoch;
    final owner = widget.email?.trim().toLowerCase();
    final through = readCoveredThroughMs;
    if (countsAsSync && !hardFailed && startMs != null &&
        through != null && (deltaFromMs == null || deltaFromMs == startMs) &&
        owner != null && owner == loadOwner.email &&
        _store.stampIsCurrent(loadOwner)) {
      final proof = CoveredHeartAggregate.fromCleanPrefix(
        dateStr: dateStr, readFromMs: startMs,
        coveredThroughMs: startedAsToday ? math.min(through, loadNowMs) : through,
        samples: readRaw,
      );
      if (proof != null) {
        final summary = proof.summaryAt(_now());
        final applied = _store.applyRefreshMergeNow([
          DailyBiometrics(date: dateStr, heartAggregate: proof,
              spikeCount: summary?.spikeCount, maxHrBpm: summary?.maxBpm,
              maxHrAtMs: summary?.maxAtMs, minutesOver100: summary?.minutesOver100,
              minutesOver120: summary?.minutesOver120,
              spikeEvents: summary?.spikeEvents),
        ], stamp: loadOwner, obtainedAtMs: loadNowMs);
        if (applied && mounted && dateStr == _dateStr) {
          setState(() => _storeRow = _store.peekDay(dateStr));
        }
        if (applied && startedAsToday && summary != null &&
            identical(_store, HealthHistoryStore.instance)) {
          final covered = readRaw.where((sample) =>
              sample.timeMs >= startMs &&
              sample.timeMs < proof.coveredThroughMs).toList();
          unawaited(DailyBiometricsSync.instance.sendFreshTodaySpikes(
            dateStr, spikeCount: summary.spikeCount,
            highMs: extractSpikeHighMs(covered),
            stamp: loadOwner, readAtMs: loadNowMs, aggregate: proof,
          ));
        }
      }
    }
    if (startedAsToday && countsAsSync) {
      unawaited((seriesPersist ?? Future<void>.value()).then(
          (_) => WearCompanionSync.instance.pushToday()));
    }
  }

  /// Heart Instant Load (Dec 6, 2026) — persists a landed
  /// load's read into the day-series store (ACCEPTANCE B/C).
  /// A clean FULL read replaces the day (a finished day is
  /// marked complete and never re-read; today's coverage caps
  /// at the read's own moment). Anything else merges the
  /// read's samples and advances the watermark only to the
  /// reader's vouched clean-prefix bound. Best-effort by
  /// design: persistence is a speed-up, never a load failure.
  Future<void> _persistSeriesAfterLoad({
    required String dateStr,
    required DateTime dayStart,
    required List<HrSample> readSamples,
    required int? coveredThroughMs,
    required bool clean,
    required bool wasDelta,
    // VERA-HEART revision (Dec 9, 2026): the caller's
    // load-start classification, never a completion-time
    // re-derivation — a read that started as today caps its
    // coverage at its own moment and never marks the day
    // complete, even when it lands after midnight.
    required bool isToday,
  }) async {
    try {
      final dayEndMs =
          DateTime(dayStart.year, dayStart.month, dayStart.day + 1)
              .millisecondsSinceEpoch;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (!wasDelta && clean) {
        await _seriesStore.writeDay(
          dateStr: dateStr,
          samples: readSamples,
          coveredThroughMs: isToday
              ? math.min(coveredThroughMs ?? dayEndMs, nowMs)
              : dayEndMs,
          complete: !isToday,
          ownerEmail: widget.email,
        );
      } else {
        final cov = coveredThroughMs;
        await _seriesStore.mergeDay(
          dateStr: dateStr,
          samples: readSamples,
          coveredThroughMs:
              cov == null ? null : (isToday ? math.min(cov, nowMs) : cov),
          ownerEmail: widget.email,
        );
      }
    } catch (_) {
      // The read paths remain the fallback, exactly as before.
    }
  }

  /// Heart History Cache (Dec 6, 2026) — records a past day's
  /// finalization verdict from its terminal load outcome
  /// (ACCEPTANCE B1). The discipline mirrors the backfill's:
  /// a hard failure is never a verdict; samples landed
  /// (clean or partial) finalize a detail bundle computed
  /// from the merged series this load applied; an empty
  /// landing finalizes summary-only only when the read was
  /// clean (an examined-empty day) or a stored summary stands
  /// behind the day; a partial-empty landing with nothing
  /// behind it records nothing — its unread windows may hold
  /// the day's data, and the next open retries. Best-effort:
  /// losing a finalization costs a re-read on the next open,
  /// never the day's data. A verdict is recorded with the
  /// read's completeness ([readComplete]); a budget-cut
  /// outcome records a refillable verdict, never a final one
  /// (truncation fix, Dec 7, 2026).
  Future<void> _finalizePastDayAfterLoad({
    required String dateStr,
    required List<HrSample> mergedSamples,
    required bool hardFailed,
    required bool partial,
    required bool clean,
    required bool readComplete,
  }) async {
    try {
      if (hardFailed) return;
      // Truncation fix (ACCEPTANCE C2/D3): only a FINAL
      // verdict bars this write — a refillable verdict is
      // exactly what this load may have just repaired.
      final existing = await _detailStore.readDay(dateStr);
      if (existing != null && existing.isFinal) return;
      // Diagnosis 2 (Dec 7, 2026): a load that landed
      // NOTHING never replaces a refillable detail bundle.
      // The summaryOnly write below would discard the
      // stored bundle (chart, spike events) for a day this
      // fetch did not examine at all — and a summaryOnly
      // verdict is final by rule, so the repair would end
      // for that day on an empty read. The bundle stands,
      // refillable, and a later fill retries the day.
      if (mergedSamples.isEmpty &&
          existing != null &&
          existing.needsRefill) {
        return;
      }
      if (mergedSamples.isNotEmpty) {
        await _detailStore.writeDetail(
          HeartDayDetail.fromSamples(
            dateStr: dateStr,
            samples: mergedSamples,
            partial: partial,
            readComplete: readComplete,
          ),
          ownerEmail: widget.email,
        );
      } else if (clean ||
          (_storeSeedFor(dateStr, _store.peekDay(dateStr)) != null &&
              !partial)) {
        await _detailStore.writeDetail(
          HeartDayDetail.summaryOnly(
            dateStr: dateStr,
            partial: partial,
            readComplete: readComplete,
          ),
          ownerEmail: widget.email,
        );
      }
    } catch (_) {
      // Finalization is a serving optimization; the read
      // paths remain the fallback, exactly as before.
    }
  }

  /// Heart Instant Load (Dec 6, 2026) — fetches the day's
  /// Health Connect minute aggregates for the pattern chart
  /// while the day has no local raw series (ACCEPTANCE D).
  /// One bounded call; the buckets paint ONLY the chart and
  /// are dropped the moment real samples for the date land.
  Future<void> _fetchChartBuckets(
      String dateStr, DateTime dayStart) async {
    if (_chartBucketsByDate.containsKey(dateStr)) return;
    try {
      final outcome = await _service.readHrMinuteAggregates(
        startMs: dayStart.millisecondsSinceEpoch,
        endMs: DateTime(dayStart.year, dayStart.month, dayStart.day + 1)
            .millisecondsSinceEpoch,
      );
      if (outcome.failed || outcome.value.isEmpty) return;
      _chartBucketsByDate[dateStr] = outcome.value;
      if (!mounted) return;
      if (dateStr == _dateStr && (_data?.samples.isEmpty ?? true)) {
        setState(() {});
      }
    } catch (_) {
      // Chart aggregates are an enhancement; the read path
      // and the summary seed stand without them.
    }
  }

  Future<void> _pickDate() async {
    final today = _now();
    // Calendar −180 days (A1 M1), not elapsed: across a
    // spring-forward the elapsed step lands a date early.
    final firstDate = DateTime(today.year, today.month, today.day - 180);
    final lastDate = DateTime(today.year, today.month, today.day);
    final initialDate = _selectedDate.isBefore(firstDate)
        ? firstDate
        : (_selectedDate.isAfter(lastDate) ? lastDate : _selectedDate);
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (picked == null || !mounted) return;
    final pickedDay = DateTime(picked.year, picked.month, picked.day);
    final currentDay = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
    );
    if (pickedDay == currentDay) return;
    setState(() {
      _selectedDate = pickedDay;
      // Local sources for the new date render instantly when
      // present: the cached series, or the store summary (the
      // store-first seed — a past day with no cached series no
      // longer paints placeholders while its load runs).
      _data = null;
      _seedFromLocalSources();
      _lastSyncAt = _effectiveLastSyncAt();
    });
    // Heart Instant Load (Dec 6, 2026) — the picked date's
    // persisted series may exist on disk without being in
    // memory yet (the warm eager-loads only today/yesterday):
    // pull it in the background and upgrade a seed-only paint
    // when it lands, the warm-upgrade pattern from _init. The
    // load below is never gated on it.
    final pickedStr = _dateStr;
    unawaited(
      _seriesStore.readDay(pickedStr).then((_) {
        if (!mounted || _dateStr != pickedStr) return;
        final d = _data;
        if (d == null || d.storedSummaryOnly || d.samples.isEmpty) {
          setState(() {
            _seedFromLocalSources();
            _lastSyncAt = _effectiveLastSyncAt() ?? _lastSyncAt;
          });
        }
      }),
    );
    // Per-date in-flight tracking: this starts the picked date's
    // OWN load even when another date's load is still pending —
    // the old single-flag guard dropped this call entirely.
    await _load();
  }

  Future<void> _onLinkTap() async {
    if (_requesting) return;
    if (_service.isIOS) {
      // Juno Heart/Home addendum §2.1: NO MF-3 Health Connect
      // disclosure dialog on iOS — the tap goes straight to the
      // HealthKit request. The service's empty-set return is by
      // design (HealthKit discloses no grant list), so the Android
      // "No permissions were granted." verdict NEVER renders here:
      // a completed request simply re-probes and lands on State 2
      // (data returned) or the State 3 presentation. Only a FAILED
      // request surfaces an error, and only the service's approved
      // iOS strings can reach this slot.
      setState(() {
        _requesting = true;
        _error = null;
      });
      try {
        await _service.requestPermissions();
      } on HealthConnectException catch (e) {
        if (mounted) setState(() => _error = e.message);
        return;
      } catch (_) {
        // Heart fix F3: a non-HealthConnectException escape used
        // to strand _requesting (and its spinner) forever. No new
        // copy here — Juno §2.1 allows only the service's approved
        // iOS strings in this slot; the finally below still
        // un-wedges the button, and the re-probe is skipped.
        return;
      } finally {
        if (mounted) setState(() => _requesting = false);
      }
      if (!mounted) return;
      await _checkConnectionAndLoad(forceLoad: true);
      return;
    }
    // Juno MF-3: prominent disclosure BEFORE the system permission UI.
    final proceed = await showHealthConnectDisclosure(context);
    if (!proceed || !mounted) return;
    setState(() {
      _requesting = true;
      _error = null;
    });
    try {
      final wasConnected = _connected ?? false;
      final granted = await _service.requestPermissions();
      if (!mounted) return;
      // HC Grant Hardening §3.4 — the post-request verdict judges
      // THIS screen's permission alone: a grant that includes
      // heart rate connects the Heart screen even when some other
      // type was declined.
      final connected = granted.containsAll(heartPermissions);
      setState(() {
        _requesting = false;
        _connected = connected;
        if (!connected && granted.isEmpty) {
          _error = 'No permissions were granted.';
        }
      });
      if (connected) {
        // Sync-settings package (Nov 23, 2026) — a NEW heart
        // grant (this screen was not connected before) runs
        // the post-grant capture, in addition to this screen's
        // own reload.
        if (!wasConnected) {
          unawaited(
            HealthHistorySync.instance.captureAfterGrant(
              relevantPermissions: heartPermissions,
            ),
          );
        }
        await _load(force: true);
      }
    } on HealthConnectException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      // Heart fix F3: any other escape (a platform surprise the
      // service did not translate into a HealthConnectException)
      // used to strand _requesting forever — the invisible-spinner
      // hang of D3. Surface it through the existing error line with
      // the repair flow's generic failure wording; the finally
      // below resets the flag on every path.
      if (mounted) {
        setState(() => _error = 'Health Connect request failed.');
      }
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  /// HC Grant Hardening §3.3 — the repair card's tap: runs the
  /// shared in-place repair flow (MF-3 disclosure first, then the
  /// permission request; see [runHcRepairFlow]). A cleared flow
  /// force-reloads through a fresh check; if the wedge survives
  /// the reload, the card swaps to its second step (the
  /// remove-access directions). A failed request surfaces its
  /// message through the screen's existing error line, exactly
  /// like the link flow's failures.
  Future<void> _onRepairTap() async {
    if (_repairing) return;
    setState(() => _repairing = true);
    final result = await runHcRepairFlow(context, _service);
    if (!mounted) return;
    setState(() => _repairing = false);
    switch (result.outcome) {
      case HcRepairOutcome.aborted:
        break;
      case HcRepairOutcome.failed:
        setState(() {
          _error = result.errorMessage ?? 'Health Connect request failed.';
        });
      case HcRepairOutcome.stillWedged:
        setState(() => _repairSecondStep = true);
      case HcRepairOutcome.cleared:
        // Sync-settings package — the shared repair flow's
        // cleared path runs the post-grant capture too (see
        // Home's repair handler).
        unawaited(
          HealthHistorySync.instance.captureAfterGrant(
            relevantPermissions: HealthConnectService.requiredPermissions,
          ),
        );
        await _checkConnectionAndLoad(forceLoad: true);
        if (mounted && _hrWedged) {
          setState(() => _repairSecondStep = true);
        }
    }
  }

  void _showHrInfo() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NotelColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Heart Rate Insights',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Tabs tracks your 'Awake Average' to better understand your physiological load throughout the day.",
              style: TextStyle(fontSize: 14, color: NotelColors.textSecondary),
            ),
            SizedBox(height: 12),
            Text(
              'Clinical Benchmarks:\n'
              '• Resting (RHR): 60 - 80 bpm\n'
              '• Tachycardia: >100 bpm at rest\n'
              '• Bradycardia: <60 bpm at rest',
              style: TextStyle(fontSize: 14, color: NotelColors.textSecondary),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(
              'Got it',
              style: TextStyle(color: NotelColors.primary),
            ),
          ),
        ],
      ),
    );
  }

  HeartDayData? _verifiedSpikeData(HeartDayData? rendered) {
    final row = _store.peekDay(_dateStr);
    if (_store.ownerEmail != widget.email?.trim().toLowerCase() ||
        _store.ownerEmail == null || _store.warmLoadedUnownedData) {
      return null;
    }
    final proof = row?.heartAggregate;
    final summary = proof?.summaryAt(_now());
    if (proof == null || summary == null) return null;
    // Preserve the detailed chart/review only when its exact prefix
    // independently produces this stored covered value.
    final samples = rendered?.samples ?? const <HrSample>[];
    final rebuilt = CoveredHeartAggregate.fromCleanPrefix(
        dateStr: _dateStr, readFromMs: proof.dayStartMs,
        coveredThroughMs: proof.coveredThroughMs, samples: samples);
    if (samples.isNotEmpty && rebuilt == proof) {
      return HeartDayData.fromSamples(samples.where((sample) =>
          sample.timeMs >= proof.dayStartMs &&
          sample.timeMs < proof.coveredThroughMs).toList(),
          sleepIntervals: _sleepFor(_dateStr));
    }
    return _storeSeedFor(_dateStr, row);
  }

  Future<void> _openSpikeReview() async {
    final data = _verifiedSpikeData(_data);
    if (data == null) return;
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => HeartSpikeReviewScreen(
          samples: data.samples,
          dateStr: _dateStr,
          heartData: data,
          storedSpikeCount: data.spikesCard.spikeCount,
        ),
      ),
    );
  }

  Future<void> _openConnections() async {
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => ConnectionsScreen(healthConnectService: _service),
      ),
    );
    if (!mounted) return;
    // Native returns to the same shared state; re-check + refresh.
    // Forced: a permission fix made in Connections must take effect
    // on this load, never be freshness-skipped.
    await _checkConnectionAndLoad(forceLoad: true);
  }

  @override
  Widget build(BuildContext context) {
    final connected = _connected;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          'Heart',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 22,
            color: NotelColors.textPrimary,
          ),
        ),
        actions: [
          // Date selector pill (native: Surface radius 20,
          // surfaceHigh fill, textSecondary @20% border). Always
          // visible — NOT gated on the connection verdict: a
          // stalled or negative check must never take the day
          // picker away. (The refresh button below stays gated
          // on connected, exactly as before.)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Center(
              child: Material(
                color: NotelColors.surfaceHigh,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(
                    color: NotelColors.textSecondary.withValues(alpha: 0.2),
                  ),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: _pickDate,
                  // R49 HE2: hit area ≥48dp tall (was ≈30dp);
                  // glyphs and pill padding unchanged.
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            heartDateLabel(_dateStr, _todayStr),
                            style: TextStyle(
                              color: NotelColors.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.keyboard_arrow_down,
                            color: NotelColors.textSecondary,
                            size: 16,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Heart/Sleep toggle (founder, Nov 23, 2026): the moon
          // sits immediately beside the refresh ("sync") button
          // and is ALWAYS visible — unlike refresh it is NOT gated
          // on the connection verdict, so the slot can be switched
          // to Sleep in the not-connected state too.
          IconButton(
            onPressed: widget.onShowSleep,
            icon: Icon(Icons.bedtime,
                size: 24,
                color: NotelColors.textSecondary,
                semanticLabel: 'Sleep'),
            tooltip: 'Sleep',
          ),
          if (connected == true)
            IconButton(
              onPressed: _loading ? null : () => unawaited(_load(force: true)),
              icon: Icon(Icons.refresh,
                  size: 24, color: NotelColors.textSecondary),
              tooltip: 'Refresh',
            ),
        ],
      ),
      body: _service.isIOS
          ? _iosBody()
          : connected == false
          ? _notConnectedBody()
          : _connectedBody(),
    );
  }

  /// iOS surface truth (Juno Heart/Home addendum §2.0) — the Heart
  /// presentation is chosen by the iOS probe state alone. Before
  /// the first probe lands, the connected body paints (its cached
  /// values / "--" placeholders are a data state, not a connection
  /// claim), exactly as the pre-check first frame has always done.
  Widget _iosBody() {
    final snapshot = _iosAvailability;
    if (snapshot == null) return _connectedBody();
    return switch (snapshot.state) {
      IosHealthAvailabilityState.connected => _connectedBody(),
      IosHealthAvailabilityState.notYetRequested => _iosState1Body(),
      IosHealthAvailabilityState.noDataYet => _iosState3Body(),
      IosHealthAvailabilityState.unavailable => _iosState4Body(),
    };
  }

  /// The shared centered column for the iOS State 1/3/4
  /// presentations (the not-connected layout's shape). All strings
  /// are Juno-signed verbatim — see the per-state builders.
  Widget _iosStateBody({
    required String headline,
    required String body,
    String? secondary,
    String? buttonLabel,
    VoidCallback? onButtonTap,
    bool buttonBusy = false,
  }) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const SizedBox(height: 48),
          SizedBox(
            width: 120,
            height: 120,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Opacity(
                  opacity: 0.1,
                  child: Container(
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: NotelColors.primary,
                    ),
                  ),
                ),
                const Icon(
                  Icons.favorite,
                  size: 64,
                  color: NotelColors.primary,
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),
          Text(
            headline,
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 24,
              fontWeight: FontWeight.w900,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Text(
            body,
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 14,
              height: 22 / 14,
            ),
            textAlign: TextAlign.center,
          ),
          if (secondary != null) ...[
            const SizedBox(height: 12),
            Text(
              secondary,
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 14,
                height: 22 / 14,
              ),
              textAlign: TextAlign.center,
            ),
          ],
          if (buttonLabel != null) ...[
            const SizedBox(height: 40),
            FractionallySizedBox(
              widthFactor: 0.9,
              child: _GlassyButton(
                color: NotelColors.primary,
                onTap: buttonBusy ? null : onButtonTap,
                child: buttonBusy
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: _connectCtaInk,
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          buttonLabel,
                          style: TextStyle(
                            color: _connectCtaInk,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(
              _error!,
              style: TextStyle(color: NotelColors.error, fontSize: 13),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  /// State 1 — not yet requested (addendum §2.1). Headline shared;
  /// body and button are the signed iOS literals. No disclosure
  /// dialog precedes the tap (see [_onLinkTap]).
  Widget _iosState1Body() {
    return _iosStateBody(
      headline: 'Connect Vital Signs',
      body: 'Connect Apple Health to read your heart rate and sleep data.',
      buttonLabel: 'Connect Apple Health',
      onButtonTap: _onLinkTap,
      buttonBusy: _requesting,
    );
  }

  /// State 3 — requested, no data yet (addendum §2.2). Every string
  /// reused verbatim from Juno's signed availability file, State 3.
  /// Never labeled not-connected; "Check again" re-runs the probe.
  Widget _iosState3Body() {
    return _iosStateBody(
      headline: 'No data yet',
      body:
          'Tabs has asked Apple Health for your health data, and '
          'nothing has come back yet. That is normal if you do not '
          'have an Apple Watch or another app writing to Apple '
          'Health: heart rate, resting heart rate, and heart rate '
          'variability are recorded by a watch, and sleep is '
          'recorded by a watch or another sleep app. Steps and '
          'energy from your iPhone can take a little while to '
          'appear. Your logging, check-ins, and notes in Tabs work '
          'either way.',
      secondary:
          'If you expected data to be here, check that Tabs '
          'is allowed to read it: open the Health app, tap your '
          'profile, tap Apps, tap Tabs, and make sure the data '
          'types you want are on.',
      buttonLabel: 'Check again',
      onButtonTap: () => unawaited(_checkConnectionAndLoad(forceLoad: true)),
    );
  }

  /// State 4 — unavailable (addendum §2.3): signed copy, NO button,
  /// and never the State 1 headline.
  Widget _iosState4Body() {
    return _iosStateBody(
      headline: 'Not available on this device',
      body:
          'Apple Health is not available on this device, so Tabs '
          'cannot read health data from it here. Your logging, '
          'check-ins, and notes in Tabs still work.',
    );
  }

  // Native not-connected state (FitbitScreen.kt): centered column,
  // 120dp circle (primary @10%) with a 64dp heart, title, copy, and
  // the Link Health Connect button at 90% width.
  Widget _notConnectedBody() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const SizedBox(height: 48),
          SizedBox(
            width: 120,
            height: 120,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Opacity(
                  opacity: 0.1,
                  child: Container(
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: NotelColors.primary,
                    ),
                  ),
                ),
                const Icon(
                  Icons.favorite,
                  size: 64,
                  color: NotelColors.primary,
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),
          Text(
            'Connect Vital Signs',
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 24,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Link Health Connect to automatically sync your heart rate and sleep data.',
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 14,
              height: 22 / 14,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 40),
          FractionallySizedBox(
            widthFactor: 0.9,
            child: _GlassyButton(
              color: NotelColors.primary,
              onTap: _requesting ? null : _onLinkTap,
              child: _requesting
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: _connectCtaInk,
                      ),
                    )
                  : Padding(
                      padding: EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        'Link Health Connect',
                        style: TextStyle(
                          color: _connectCtaInk,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(
              _error!,
              style: TextStyle(color: NotelColors.error, fontSize: 13),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  /// Juno §1 — the stale-data state, rendered above the summary
  /// card in place of the loading strip (same slot, same shape).
  Widget _staleDataBanner() {
    return Container(
      decoration: BoxDecoration(
        color: NotelColors.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.info_outline, size: 14, color: NotelColors.error),
          SizedBox(width: 8),
          Flexible(
            child: Text(
              heartStaleDataMessage,
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Juno §2 — the no-data failure state. Renders in place of the
  /// summary/pattern/spikes cards: in this state the screen must
  /// NOT render "-- bpm", an empty chart, or "0 spikes" as if they
  /// were the day's data.
  Widget _noDataFailureState() {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          Text(
            heartNoDataTitle,
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 4),
          Text(
            heartNoDataBody,
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _connectedBody() {
    final data = _data ?? HeartDayData.empty;
    // Juno §1/§2 derivation (BINDING conditions): a failure state
    // renders only when the selected date's load has FINISHED
    // failed (spinner cleared) — never while its load is in
    // flight. Stored data on screen → §1 stale; no stored data →
    // §2 no-data, which suppresses the data cards entirely.
    final loadFailed = !_loading && _failedDateStr == _dateStr;
    final hasData = data.hasRenderableData;
    final showNoDataFailure = loadFailed && !hasData;
    // Juno Ruling 1 (Dec 4, 2026) — the A4 loading state: a load
    // in flight for the selected date, zero windows landed so
    // far, and no seed data on screen. The strip below carries
    // heartLoadingMessage as the SOLE state string and the data
    // cards are suppressed (not placeholder-filled) — bare "--"
    // stats over an empty chart are never presented as a result.
    // The state ends the moment the first window lands (the date
    // enters _landedLoadDates) or data paints.
    final showLoadingState =
        _loading && !_landedLoadDates.contains(_dateStr) && !hasData;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_loading) ...[
            Container(
              decoration: BoxDecoration(
                color: NotelColors.surface.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(12),
              ),
              padding:
                  const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: NotelColors.primary,
                    ),
                  ),
                  SizedBox(width: 8),
                  Text(
                    // Juno Ruling 1: the zero-data in-flight state
                    // carries the loading string; "Updating sync
                    // data..." stands only when data is already on
                    // screen being refreshed.
                    showLoadingState
                        ? heartLoadingMessage
                        : 'Updating sync data...',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          // Juno §1 — stale state above the summary card, in place
          // of the strip, stored data still on screen below it.
          if (loadFailed && hasData) ...[
            _staleDataBanner(),
            const SizedBox(height: 16),
          ],
          // Juno §2 — no-data failure state, same slot; the data
          // cards are suppressed below while this renders. The
          // error line and the wedge repair card are NOT data —
          // they are the diagnosis and the fix path — so they
          // still render in this state (below); §2 suppresses
          // only the placeholder data cards.
          if (showNoDataFailure) ...[
            _noDataFailureState(),
            const SizedBox(height: 16),
          ],
          // The read-error line renders ABOVE the summary card
          // (Heart store-first fix): it previously sat below the
          // Health Connect row, below the fold — the VC 100161
          // violation pattern. It renders in every failure state,
          // §2 included: the Juno block carries the plain-words
          // state, this line carries the specific read failure.
          if (_error != null) ...[
            Text(
              _error!,
              style: TextStyle(color: NotelColors.error, fontSize: 12),
            ),
            const SizedBox(height: 12),
          ],
          if (showNoDataFailure && _hrWedged) ...[
            HcRepairCard(
              secondStep: _repairSecondStep,
              requesting: _repairing,
              onRepairTap: _repairing ? null : () => unawaited(_onRepairTap()),
            ),
            const SizedBox(height: 16),
          ],
          if (!showNoDataFailure && !showLoadingState) ...[
            _summaryCard(data),
            // HC Grant Hardening §3.3 — the repair card sits above
            // the pattern card, visible without scrolling (the
            // Nov 20 wedge error line sat below the fold; that must
            // not recur for the wedge state).
            if (_hrWedged) ...[
              const SizedBox(height: 16),
              HcRepairCard(
                secondStep: _repairSecondStep,
                requesting: _repairing,
                onRepairTap: _repairing
                    ? null
                    : () => unawaited(_onRepairTap()),
              ),
            ],
            const SizedBox(height: 16),
            _patternCard(data),
            const SizedBox(height: 16),
            _spikesCard(data),
            const SizedBox(height: 16),
          ],
          _healthConnectRow(),
          // Native: 72dp tail spacer above the floating nav bar; the
          // shell's dock floats too, so keep the same clearance.
          const SizedBox(height: 72),
        ],
      ),
    );
  }

  // ── 1. Summary card ─────────────────────────────────────────────────
  Widget _summaryCard(HeartDayData data) {
    return _GlassyCard(
      onTap: _showHrInfo,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Heart polish (Dec 2026): the heart sits in a soft
              // purple disc, matching the spikes and source rows.
              _iconDisc(Icons.favorite, size: 52),
              const SizedBox(width: 16),
              // GAP-13: at 3.0 text scale the label + big number
              // outgrow the card next to the 48dp icon (+35px) —
              // the column flexes and both lines shrink to fit.
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Awake average',
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: data.awakeAvg != null
                                  ? '${data.awakeAvg}'
                                  : '--',
                              style: TextStyle(
                                color: NotelColors.textPrimary,
                                fontSize: 40,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            TextSpan(
                              text: ' bpm',
                              style: TextStyle(
                                color: NotelColors.textSecondary,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                flex: 5, // native weight 1.0 vs 1.2
                child: _pill(
                  color: NotelColors.background,
                  borderColor: NotelColors.cardBorder,
                  icon: Icons.nights_stay,
                  iconColor: NotelColors.primary,
                  text: data.asleepAvg != null
                      ? 'Asleep ${data.asleepAvg} bpm'
                      : 'Asleep -- bpm',
                  textColor: NotelColors.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 6, // native weight 1.2 vs 1.0
                child: _pill(
                  color: NotelColors.background,
                  borderColor: NotelColors.cardBorder,
                  icon: Icons.bar_chart,
                  iconColor: NotelColors.primary,
                  text: data.latest != null
                      ? 'Last ${data.latest!.bpm} bpm · ${formatHrTime(data.latest!.timeMs)}'
                      : 'Last -- bpm',
                  textColor: NotelColors.textPrimary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Heart polish (Dec 2026): a glyph in a soft purple disc — the
  /// one icon treatment shared by the summary, spikes and source
  /// rows (replaces the solid heart, the red flame disc and the
  /// navy source circle).
  Widget _iconDisc(
    IconData icon, {
    double size = 40,
    Color? color,
    Widget? child,
  }) {
    final tint = color ?? NotelColors.primary;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.14),
        shape: BoxShape.circle,
        border: Border.all(color: tint.withValues(alpha: 0.28)),
      ),
      alignment: Alignment.center,
      child: child ?? Icon(icon, color: tint, size: size * 0.5),
    );
  }

  Widget _pill({
    required Color color,
    required Color borderColor,
    required IconData icon,
    required Color iconColor,
    required String text,
    required Color textColor,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Icon(icon, size: 14, color: iconColor),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: textColor,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  // ── 2. Today's pattern card ─────────────────────────────────────────
  Widget _patternCard(HeartDayData data) {
    // Heart polish (Dec 2026): the chart spans the card edge to
    // edge; the title, notes and legend keep the 16dp inset.
    const inset = EdgeInsets.symmetric(horizontal: 16);
    return _GlassyCard(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: inset,
            child: Row(
            children: [
              // GAP-13: title shrinks to fit beside the 48dp
              // info target at large text scales (scaleDown is
              // a no-op until the text actually needs the room).
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Today’s pattern',
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // R49 HE3: 48dp hit area around the 16dp glyph
              // (was a bare 16dp target).
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _showHrInfo,
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: Icon(
                      Icons.info,
                      size: 16,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          ),
          Padding(
            padding: inset,
            child: Text(
              'Heart rate from 12 AM to 11:59 PM',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 210,
            child: CustomPaint(
              key: const ValueKey('heart_pattern_plot'),
              size: Size.infinite,
              painter: _HeartPatternPainter(
                // Perf package: the painter draws a bucketed
                // min/max downsample sized to its own width (every
                // point a real sample, the day peak preserved
                // exactly) instead of the full series. Cards and
                // spike math above keep the raw series — see
                // heartChartPoints.
                //
                // Heart Instant Load (Dec 6, 2026): with no raw
                // series yet, the chart paints Health Connect's
                // minute aggregates instead (hrBucketChartPoints
                // — every plotted value a statistic HC computed
                // from the minute's real samples). Chart-only:
                // no card value ever derives from the buckets.
                samples: data.samples.isNotEmpty
                    ? data.samples
                    : hrBucketChartPoints(
                        _chartBucketsByDate[_dateStr] ?? const []),
                date: _selectedDate,
                use24Hour: MediaQuery.of(context).alwaysUse24HourFormat,
              ),
            ),
          ),
          // Juno §3 — stored-summary-only marker, directly under
          // the chart area: the summary above is real stored data,
          // but the chart has no intraday series to draw for this
          // day. Never shown when a series is present. Heart
          // Instant Load: also never shown while aggregate
          // buckets are painting the chart — the line's claim
          // ("chart detail isn't available") would be false.
          if (data.storedSummaryOnly &&
              (_chartBucketsByDate[_dateStr]?.isEmpty ?? true)) ...[
            const SizedBox(height: 8),
            Padding(
              padding: inset,
              child: Text(
                heartChartSummaryOnlyMessage,
                style:
                    TextStyle(color: NotelColors.textSecondary, fontSize: 12),
              ),
            ),
          ],
          const SizedBox(height: 16),
          // Legend (native FlowRow, SpaceBetween).
          Padding(
            padding: inset,
            child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 16,
                    height: 3,
                    decoration: BoxDecoration(
                      color: NotelColors.primary,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // GAP-13: legend labels wrap within the item
                  // instead of overflowing the card at scale.
                  Flexible(
                    child: Text(
                      'Heart rate',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 14,
                    height: 10,
                    decoration: BoxDecoration(
                      color: NotelColors.primary.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Resting range (45 to 70 bpm)',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: NotelColors.error,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      data.peakBpm != null
                          ? 'Peak ${data.peakBpm} bpm'
                          : 'Peak --',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          ),
        ],
      ),
    );
  }

  // ── 3. Spikes card ──────────────────────────────────────────────────
  Widget _spikesCard(HeartDayData rendered) {
    final verified = _verifiedSpikeData(rendered);
    final data = verified ?? HeartDayData.empty;
    final card = data.spikesCard;
    // Juno §4 all-clear gate on this card (Vera Conditions 1a/1b):
    // the count and load-level claims render ONLY when examined
    // data backs them — a non-empty valid series, or a non-null
    // stored spike count for the date (a stored 0 is recorded data
    // and may render). Every other state is an UNEXAMINED day and
    // renders no "0 significant spikes" / "Normal load" claim:
    // - a stored summary whose spike count is null (1a): the
    //   stored fields that DO exist (peak, largest jump, the
    //   minutes-over metrics below) still render; the count claim
    //   and the Total metric are suppressed, not zero-filled.
    // - a successful-but-empty read with no examined backing
    //   (1b, Juno §1b.2): the two ruled no-readings lines render in
    //   place of the count and the load level, nothing alongside.
    // - the first load still in flight with no seed painted (Juno
    //   §1b.3): no spike claims at all — the header shows only the
    //   loading spinner until the load resolves.
    final examined = verified != null && data.hasExaminedSpikeData;
    final noReadings =
        !examined &&
        !data.storedSummaryOnly &&
        !_loading &&
        _failedDateStr != _dateStr &&
        _noReadingsDateStr == _dateStr;
    final loadLevel = card.loadLevel;
    final high = examined && loadLevel == 'High load';
    // Heart polish (Dec 2026): one card style whatever the load —
    // the High-load state is carried by the chip, not a red wash.
    return Container(
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // Spikes stay red (Tyson, Dec 19): flame, peak, chip.
              _iconDisc(Icons.whatshot, size: 40, color: NotelColors.error),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (noReadings) ...[
                      // Juno §1b.2 — ONLY these two lines, in place
                      // of the count and the load level.
                      Text(
                        heartNoReadingsTitle,
                        style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        heartNoReadingsBody,
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ] else if (examined) ...[
                      Text(
                        '${card.spikeCount} significant spikes',
                        style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Over 100 bpm',
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ] else
                      // Unexamined day (null stored count, or the
                      // pending first paint): the section label
                      // only — no count, no load level, no claim.
                      Row(
                        children: [
                          // GAP-13: label shrinks to fit the
                          // header column at large text scales.
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'Significant spikes',
                                style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                          if (_loading) ...[
                            const SizedBox(width: 8),
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: NotelColors.primary,
                              ),
                            ),
                          ],
                        ],
                      ),
                  ],
                ),
              ),
              if (examined)
                Container(
                  decoration: BoxDecoration(
                    color: high
                        ? NotelColors.error.withValues(alpha: 0.14)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: NotelColors.error.withValues(alpha: 0.45),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Text(
                    loadLevel,
                    style: TextStyle(
                      color: NotelColors.error,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
          if (!examined && rendered.samples.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Coverage incomplete · total unavailable',
                style: TextStyle(color: NotelColors.textSecondary)),
          ],
          if (examined) ...[
            const SizedBox(height: 16),
            // Heart polish (Dec 2026): hairlines above and below
            // the metrics so they read as one band.
            Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                border: Border.symmetric(
                  horizontal: BorderSide(color: NotelColors.divider),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _spikeMetric(
                    'Peak',
                    card.maxBpm > 0 ? '${card.maxBpm}' : '--',
                    'bpm',
                    color: NotelColors.error,
                  ),
                  _spikeMetric(
                    'Largest jump',
                    card.maxDelta > 0 ? '+${card.maxDelta}' : '--',
                    'bpm',
                  ),
                  _spikeMetric('Total', '${card.spikeCount}', 'events'),
                ],
              ),
            ),
          ] else if (data.storedSummaryOnly) ...[
            // Stored-summary day with a null stored count (1a): the
            // stored peak / jump are recorded data and still
            // render; the Total metric is the count claim, so it is
            // suppressed with the count.
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _spikeMetric(
                  'Peak',
                  card.maxBpm > 0 ? '${card.maxBpm}' : '--',
                  'bpm',
                  color: NotelColors.error,
                ),
                _spikeMetric(
                  'Largest jump',
                  card.maxDelta > 0 ? '+${card.maxDelta}' : '--',
                  'bpm',
                ),
              ],
            ),
          ],
          // Stored-summary-only days (Heart store-first fix): the
          // store row's remaining summary fields — minutes over
          // the thresholds and resting HR — render as metrics in
          // the same shape, from the stored values only.
          if (data.storedSummaryOnly &&
              (data.storedMinutesOver100 != null ||
                  data.storedMinutesOver120 != null ||
                  data.storedRestingHrBpm != null)) ...[
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (data.storedMinutesOver100 != null)
                  _spikeMetric(
                    'Over 100',
                    '${data.storedMinutesOver100}',
                    'min',
                  ),
                if (data.storedMinutesOver120 != null)
                  _spikeMetric(
                    'Over 120',
                    '${data.storedMinutesOver120}',
                    'min',
                  ),
                if (data.storedRestingHrBpm != null)
                  _spikeMetric('Resting', '${data.storedRestingHrBpm}', 'bpm'),
              ],
            ),
          ],
          const SizedBox(height: 16),
          if (examined) _GlassyButton(
            color: NotelColors.background,
            borderColor: NotelColors.cardBorder,
            onTap: _openSpikeReview,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // GAP-13: label shrinks to fit beside the arrow
                // at large text scales instead of overflowing
                // the button row.
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Review spikes',
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                Icon(Icons.arrow_forward, size: 18, color: NotelColors.primary),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _spikeMetric(String label, String value, String unit,
      {Color? color}) {
    return Column(
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 10,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            color: color ?? NotelColors.textPrimary,
            fontSize: 24,
            fontWeight: FontWeight.w900,
          ),
        ),
        Text(
          unit,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 10,
          ),
        ),
      ],
    );
  }

  // ── 4. Health Connect row ───────────────────────────────────────────
  Widget _healthConnectRow() {
    return _GlassyCard(
      onTap: _openConnections,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          // Heart polish (Dec 2026): same purple disc as the
          // summary and spikes rows (was the navy connect circle).
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: NotelColors.primary.withValues(alpha: 0.14),
              shape: BoxShape.circle,
              border: Border.all(
                color: NotelColors.primary.withValues(alpha: 0.28),
              ),
            ),
            alignment: Alignment.center,
            // Gate 10 (Vera): on iOS the row must NOT render the
            // Health Connect brand mark next to the "Apple Health"
            // title — that is a false source attribution. iOS renders
            // the row's existing heart-icon fallback instead (same
            // glyph the errorBuilder below uses, so the layout is
            // unchanged in shape); Android keeps the asset exactly.
            child: _service.isIOS
                ? const Icon(
                    Icons.favorite,
                    color: NotelColors.primary,
                    size: 20,
                  )
                : Image.asset(
                    'assets/images/ic_health_connect.png',
                    width: 24,
                    height: 24,
                    cacheWidth: kHealthConnectLogoDecodeExtent,
                    cacheHeight: kHealthConnectLogoDecodeExtent,
                    errorBuilder: (_, _, _) => const Icon(
                      Icons.favorite,
                      color: NotelColors.primary,
                      size: 20,
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Juno Heart/Home addendum §2.4: the source-row
                // title is the signed row name on iOS, and the
                // logo above forks on the same signal (Gate 10).
                Text(
                  _service.isIOS ? 'Apple Health' : 'Health Connect',
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                Text(
                  // Floored by the capture's stamp (see
                  // _effectiveLastSyncAt): the row can no longer
                  // say "Not synced yet" over a synced store.
                  formatSyncedAgo(_effectiveLastSyncAt(), DateTime.now()),
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.arrow_forward,
              color: NotelColors.textSecondary, size: 18),
        ],
      ),
    );
  }
}

/// Native GlassyCard (LiquidGlass.kt): solid fill, radius 16, 1dp
/// primary @18% border, 16dp padding.
class _GlassyCard extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  const _GlassyCard({
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(16),
  });

  @override
  Widget build(BuildContext context) {
    final card = Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      padding: padding,
      child: child,
    );
    if (onTap == null) return card;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: card,
      ),
    );
  }
}

/// Native GlassyButton (LiquidGlass.kt): padding h24 v12,
/// 1dp border of the container color @60%.
/// R49 HE4/HE6: radius aligned to the screen's 16dp card family
/// (was 14) and a 48dp minimum height (the Review-spikes instance
/// measured ≈44dp).
class _GlassyButton extends StatelessWidget {
  final Widget child;
  final Color color;
  final Color? borderColor;
  final VoidCallback? onTap;

  const _GlassyButton({
    required this.child,
    required this.color,
    this.borderColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor ?? color.withValues(alpha: 0.6)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Port of native `HeartPatternGraph` (FitbitScreen.kt):
/// - plot paddings: 38dp axis gutter, 12dp right, 24dp top, 28dp bottom;
/// - y range 20–180, ticks 180/140/100/60/20, dashed grid #222F4C,
///   10sp labels;
/// - resting band 45–70 bpm: fill #1B2847 @60% (hardcoded in native —
///   NOT computed from data and NOT read from stored settings);
/// - x across the selected date 00:00 → 23:59:59, ticks at
///   0/6/12/18/24h, dashed verticals #1D2A47, labels per the device
///   12h/24h setting;
/// - the HR polyline (primary, 2.5dp, round caps/joins) drawn only
///   with ≥ 2 samples;
/// - peak marker: 5dp error circle, 2dp white center, bold 12sp error
///   value label above it.
class _HeartPatternPainter extends CustomPainter {
  final List<HrSample> samples;
  final DateTime date;
  final bool use24Hour;

  const _HeartPatternPainter({
    required this.samples,
    required this.date,
    required this.use24Hour,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // The BPM labels and plot use separate horizontal space.
    const leftPad = 38.0;
    const rightPad = 12.0;
    const labelGap = 8.0;
    if (size.width < 90 || size.height < 60) return;
    const topPad = 24.0;
    const bottomPad = 28.0;
    final graphW = size.width - leftPad - rightPad;
    final graphH = size.height - topPad - bottomPad;
    const minY = 20.0;
    const maxY = 180.0;

    final dayStart = DateTime(date.year, date.month, date.day);
    final startMs = dayStart.millisecondsSinceEpoch;
    final endMs = dayStart
        .add(const Duration(hours: 23, minutes: 59, seconds: 59))
        .millisecondsSinceEpoch;

    double yToPx(double bpm) {
      final clamped = bpm.clamp(minY, maxY);
      final ratio = (clamped - minY) / (maxY - minY);
      return topPad + graphH * (1 - ratio);
    }

    double xToPx(int tMs) {
      final duration = math.max(1, endMs - startMs);
      final ratio = ((tMs - startMs) / duration).clamp(0.0, 1.0);
      return leftPad + graphW * ratio;
    }

    void drawLabel(String text, Offset topLeft,
        {double fontSize = 10,
        FontWeight weight = FontWeight.normal,
        Color? color}) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
              color: color ?? NotelColors.textSecondary,
              fontSize: fontSize,
              fontWeight: weight),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, topLeft);
    }

    Size measureLabel(
      String text, {
      double fontSize = 10,
      FontWeight weight = FontWeight.normal,
    }) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: fontSize, fontWeight: weight),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      return painter.size;
    }

    // 1. Y grid + labels.
    for (final tick in [180, 140, 100, 60, 20]) {
      final y = yToPx(tick.toDouble());
      // Heart polish (Dec 2026): solid hairline grid, no dashes.
      canvas.drawLine(
        Offset(leftPad, y),
        Offset(leftPad + graphW, y),
        Paint()
          ..color = NotelColors.divider
          ..strokeWidth = 1,
      );
      if (tick == 20) continue; // the floor needs no label
      final labelSize = measureLabel('$tick');
      drawLabel('$tick', Offset(leftPad - labelGap - labelSize.width,
          y - labelSize.height - 1));
    }

    // 2. Resting band 45–70.
    final bandTop = yToPx(70);
    final bandBottom = yToPx(45);
    canvas.drawRect(
      Rect.fromLTWH(leftPad, bandTop, graphW, bandBottom - bandTop),
      Paint()..color = NotelColors.primary.withValues(alpha: 0.10),
    );

    // 3. X grid + labels at 0/6/12/18/24h.
    for (final hr in [0, 6, 12, 18, 24]) {
      final tickMs = dayStart.add(Duration(hours: hr)).millisecondsSinceEpoch;
      final x = xToPx(tickMs);
      final String label;
      if (use24Hour) {
        label = hr == 24 ? '00:00' : '${hr.toString().padLeft(2, '0')}:00';
      } else {
        label = switch (hr) {
          0 || 24 => '12 AM',
          12 => '12 PM',
          > 12 => '${hr - 12} PM',
          _ => '$hr AM',
        };
      }
      final labelSize = measureLabel(label, weight: FontWeight.w500);
      final clampedX = (x - labelSize.width / 2).clamp(
        leftPad,
        math.max(leftPad, size.width - rightPad - labelSize.width),
      ).toDouble();
      drawLabel(
        label,
        Offset(clampedX, size.height - bottomPad + 6),
        weight: FontWeight.w500,
      );
    }

    // 4. HR polyline (≥ 2 samples, native rule). Decimated here,
    // where the chart's width is known; also drops any 0 bpm point.
    final points = heartChartPoints(samples, size.width);
    if (points.length >= 2) {
      final path = Path();
      for (var i = 0; i < points.length; i++) {
        final x = xToPx(points[i].timeMs);
        final y = yToPx(points[i].bpm.toDouble());
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(leftPad, 0, size.width - rightPad, size.height));
      canvas.drawPath(
        path,
        Paint()
          ..color = NotelColors.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.restore();
    }

    // 5. Peak marker + value.
    HrSample? peak;
    for (final s in points) {
      if (peak == null || s.bpm > peak.bpm) peak = s;
    }
    if (peak != null && peak.bpm > 0) {
      final px = xToPx(peak.timeMs).clamp(leftPad + 6, size.width - rightPad - 6);
      final py = yToPx(peak.bpm.toDouble());
      canvas.drawCircle(
        Offset(px, py),
        6,
        Paint()..color = NotelColors.error,
      );
      canvas.drawCircle(
        Offset(px, py),
        2.5,
        Paint()..color = Colors.white,
      );
      final label = '${peak.bpm}';
      final labelSize = measureLabel(
        label,
        fontSize: 12,
        weight: FontWeight.bold,
      );
      final clampedX = (px - labelSize.width / 2).clamp(
        leftPad,
        math.max(leftPad, size.width - rightPad - labelSize.width),
      ).toDouble();
      drawLabel(
        label,
        Offset(clampedX, py - labelSize.height - 6),
        fontSize: 12,
        weight: FontWeight.bold,
        color: NotelColors.error,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HeartPatternPainter oldDelegate) =>
      oldDelegate.samples != samples ||
      oldDelegate.date != date ||
      oldDelegate.use24Hour != use24Hour;
}
