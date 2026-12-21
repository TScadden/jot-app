import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/hc_availability.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/sleep_need_v2.dart';
import 'package:tabs_lab/src/data/sleep_prior_source.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart'
    show navDockContentBottomClearance;
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';

/// Sleep redesign (founder pick "A. Ring", Dec 19, 2026) — the
/// layout below the AppBar is now: hero ring for LAST NIGHT (or the
/// picked night) against that night's target with the stage strip,
/// Tonight + Sleep debt tiles, the 7-night bar chart (dashed target
/// per night, tap a bar to select it, "vs last week" ghost bars in
/// place of Compare Days / Weeks), and a row that opens the
/// explanation sheet holding every ruled Sleep Need string. Sync is
/// pull-to-refresh. The native 10-night hero "Deficit" is no longer
/// shown (one debt number: the Sleep Need ledger). The notes below
/// describe the earlier layout; the data paths are unchanged.
///
/// Round 18 (Team B) — Sleep tool port of the native `SleepScreen.kt`.
/// Round 48 — completed to full native parity:
///
/// Native action surface (all wired):
/// - Sync button (force re-read), Today button (visible when a past
///   date is selected), calendar date picker → `fetchSleepForDate`.
/// - Hero card: minutes asleep for the SELECTED date, sleep deficit,
///   REM, efficiency; tapping shows the Sleep Science dialog.
/// - Compare Days / Compare Weeks: pick a past day (or a week's ending
///   day) → comparison card with the past value, the selected/current
///   week value, the signed difference, and a clear (×) button.
/// - Sleep Stages grid: Deep / Light for the selected date.
/// - Recent Nights (Flutter addition kept from round 18): the 7-day
///   window ending today with per-night totals and a 7-day average.
///
/// Data: Health Connect via the existing bridge — per-day
/// `readSleepMinutes` / `readSleepStages`. Sleep debt: for TODAY the
/// sync-pull profile's `todaySleepDebt` wins — that value is native's
/// own `SyncManager.calculateDebtAtDate` result, synced to the
/// server. For a past selected date the same algorithm is computed
/// locally from the nights already read (`FitbitViewModel.
/// calculateDebtAtDate`: 10-day rolling window ending at the selected
/// date, 8h target, surplus over 8h capped at 1.5h credit/night, debt
/// never below 0). The profile's `todaySleepMins` is only a fallback
/// for today's hero when Health Connect has no session.
///
/// Founder's biometric rule: a 0 is a failed read — never charted,
/// averaged, or displayed as real sleep. Missing → "--".
///
/// R70 WS2 — history sources on this screen:
/// - The Sleep Need section (below) is local-first: it refreshes
///   the recent window through the union helper
///   (`health_history_queries.dart`) and then reads the history
///   STORE's full depth — that is what lets the personal need use
///   up to 28 nights even when Health Connect's window has thinned.
/// - The hero / Recent Nights / compare flows keep their per-day
///   `readSleepMinutes` reads: they serve ARBITRARY picked dates
///   (the picker goes back years), which a today-anchored range
///   read cannot — per-day detail, deliberately left direct. Any
///   store depth the union refresh surfaces for recent dates is
///   folded into `_history` as a fallback fill.
/// - Per-day stage detail for a picked night stays an HC read
///   (`readSleepStages`), as before.
/// - Typical sleep/rise windows are NOT shown: the store holds
///   durations only, and the stage bridge read returns minutes +
///   efficiency — no session start/end ever reaches Dart — so
///   there is no clean source for windows. Omitted, never invented.
///
/// Perf package (Nov 2, 2026) — the load path above changed:
/// the screen now PAINTS FIRST from the store (hero, Recent
/// Nights, Sleep Need — the score screens' pattern), then serves
/// the fresh load from ONE union range load instead of 14 per-day
/// reads plus a second 90-day union load. The per-day reads remain
/// only as the range read's fallback and for arbitrary picked
/// dates (compare / past-date debt windows).
/// Round 48 fix (the tools_team_b Sleep timeouts): every Health
/// Connect read is wrapped in a timeout. Previously a single wedged
/// channel call (unmocked in tests, stuck natively per the team
/// lessons) left `_load()` unresolved forever, so the spinner never
/// cleared and `pumpAndSettle` timed out. A timed-out read now lands
/// in the honest empty state instead.

/// R61 — founder ruling (Oct 15, 2026): sleep durations read compact
/// (`7h6m`) everywhere, through the single shared [formatSleepMinutes].
/// Exact-hour values now render both parts (`8h0m`, previously `8h`).
String _formatMins(int mins) => formatSleepMinutes(mins);

/// Hero format: the same shared compact formatter (`7h30m`, `8h0m`).
String formatSleepHeroMins(int mins) => formatSleepMinutes(mins);

/// Native `FitbitViewModel.calculateDebtAtDate`, ported exactly:
/// [history] is (dateStr → minutes) for nights with REAL data (zero /
/// failed reads already removed); only nights ≤ [upToDate] count, the
/// last 10 of them. Returns ≤ 0 minutes (0 = no debt).
int computeSleepDebtMins(Map<String, int> history, String upToDate) {
  final dates = history.keys.where((d) => d.compareTo(upToDate) <= 0).toList()
    ..sort();
  final rolling = dates.length > 10 ? dates.sublist(dates.length - 10) : dates;
  var runningDebt = 0.0;
  for (final date in rolling) {
    final actualHours = (history[date] ?? 0) / 60.0;
    if (actualHours < 8.0) {
      runningDebt += 8.0 - actualHours;
    } else {
      runningDebt -= (actualHours - 8.0).clamp(0.0, 1.5);
    }
    if (runningDebt < 0) runningDebt = 0;
  }
  return (-runningDebt * 60).toInt();
}

/// Vera F4 (fix round): the debt to DISPLAY for [upToDate], or null
/// when that date's debt window contains no real night at all.
///
/// [computeSleepDebtMins] is the raw native math port and returns 0
/// for an empty rolling set — but 0 displayed is an invented
/// biometric ("Deficit: -0h 0m") for a pre-history date whose window
/// simply has no data (the initial load always populates recent
/// nights, so a global "history is empty" guard can never catch
/// this). The rolling set here is exactly the set the math uses:
/// the last 10 real nights at or before [upToDate]. Null → the hero
/// renders the honest missing state ("Deficit: --").
int? sleepDebtMinsOrNull(Map<String, int> history, String upToDate) {
  final dates = history.keys.where((d) => d.compareTo(upToDate) <= 0).toList()
    ..sort();
  final rolling = dates.length > 10 ? dates.sublist(dates.length - 10) : dates;
  if (rolling.isEmpty) return null;
  return computeSleepDebtMins(history, upToDate);
}

/// Average minutes over the 7 days ending at [endDate] (inclusive),
/// counting only nights with real data. Null when no night has data.
/// Ports the native Compare-Weeks math ("sum / count" over the week).
int? sleepWeekAverage(Map<String, int> history, String endDate) {
  final end = DateTime.tryParse(endDate);
  if (end == null) return null;
  var sum = 0;
  var count = 0;
  for (var i = 0; i < 7; i++) {
    final d = DateTime(end.year, end.month, end.day - i);
    final key = _dateKey(d);
    final mins = history[key];
    if (mins != null && mins > 0) {
      sum += mins;
      count++;
    }
  }
  return count > 0 ? sum ~/ count : null;
}

String _dateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

class SleepScreen extends StatefulWidget {
  /// Injectable for tests.
  final TabsBackend? backend;

  /// Injectable for tests (a fake can override
  /// probeAvailability/readSleep*).
  final HealthConnectService? healthConnect;

  /// R70 WS2 — injectable union reader for the Sleep Need section.
  /// Null in production (built from [healthConnect]).
  final HealthHistoryQueries? historyQueries;

  /// Heart/Sleep toggle (founder, Nov 23, 2026) — the shell-hosting
  /// seam. Null (the default) is the legacy pushed behavior: a back
  /// button that pops to Tools. Non-null means the shell hosts this
  /// screen in the heart nav slot: there is nothing to pop to (a
  /// pop would hit the root route), so the back button is omitted
  /// and a heart button appears in the AppBar actions instead,
  /// calling this to switch the slot back to the Heart screen.
  final VoidCallback? onShowHeart;

  const SleepScreen({
    super.key,
    this.backend,
    this.healthConnect,
    this.historyQueries,
    this.onShowHeart,
  });

  @override
  State<SleepScreen> createState() => _SleepScreenState();
}

class _SleepScreenState extends State<SleepScreen> {
  late final TabsBackend _backend;
  late final HealthConnectService _hc;
  late final HealthHistoryQueries _queries;

  /// Sleep Need v2 — the replay over every recorded night plus
  /// today's nap/activity state, and the balance-bar rows
  /// derived from it (asleep from the merged map, each night's
  /// target from the replay). Null replay = no nights recorded
  /// yet; a replay whose current target is null renders the
  /// honest still-learning state.
  SleepNeedV2Replay? _sleepNeedV2;

  /// Each recorded night's target (date → minutes) from the replay:
  /// the dashed marker on the week chart and the hero's "vs target".
  Map<String, int> _targetByDate = const {};

  /// The v2 age prior in force: from the profile's age when a
  /// refresh has read it, else the unknown-age prior.
  int _sleepPriorMinutes = sleepNeedPriorUnknownAge;
  bool _profileAgeTried = false;

  /// Definition-change notice (Juno build addendum §2): shown
  /// once to an existing user — the store holds a Daily Score
  /// written by algorithm version < 3 — until dismissed. The
  /// dismissal persists under a key derived from
  /// [sleepNeedV2Marker] (the marker is consumed on this live
  /// path by design; see the constant's doc).
  bool _showV2Notice = false;
  bool _v2NoticeChecked = false;

  bool _loading = true;
  bool _refreshing = false;
  int _selectionGeneration = 0;
  String? _pendingDate;
  bool _connected = false;

  /// Perf fix — generation counter for [_refreshSleepNeed]: the
  /// initial load now lets its Sleep Need refresh finish BEHIND the
  /// first paint, so a later refresh (Sync) can start while an
  /// earlier one is still in flight. Each call takes a generation;
  /// a call whose generation is no longer current drops its results
  /// instead of overwriting the newer refresh's state.
  int _sleepNeedGen = 0;

  /// HC read hardening — the last bridge read failure on this screen,
  /// as a bracketed code + the native exception class only (never
  /// health values). Sleep reads used to fail closed to null/empty
  /// with the error swallowed, so a dead read layer rendered as a
  /// blank profile with nothing diagnosable (founder defect #3).
  String? _readError;

  /// Captures the minutes/stages failure signal. Called at the END
  /// of [_applySelected] — immediately after the reads it describes
  /// (Vera F5): capturing later is last-writer-wins, because the
  /// Sleep Need union load resets the service's recorded code, and a
  /// stages failure followed by a successful union read would render
  /// blank with NO error (exactly defect #3).
  void _captureReadError() {
    final code = _hc.lastReadErrorCode;
    if (code == null) return;
    _readError = 'Could not read sleep data.';
  }

  /// Juno J4 partial copy for the Sleep Need union's partial signal
  /// (kept separate from [_captureReadError] per Vera F2/F5): some
  /// sleep history chunks could not be read, the rest is shown.
  void _capturePartialError() {
    if (_readError != null) return;
    _readError = 'Some sleep data could not be read and may be missing.';
  }

  /// All real (positive) minutes read so far, dateStr → minutes.
  final Map<String, int> _history = {};

  String _selectedDate = _dateKey(DateTime.now());
  int? _selectedMins;
  int? _deepMins;
  int? _lightMins;
  int? _remMins;
  int? _efficiency;
  List<({String dateStr, String dayLabel, int? mins})> _nights = const [];

  /// Week chart "vs last week" overlay: ghost bars for the seven
  /// nights before the window (replaces Compare Days / Weeks).
  bool _compareLastWeek = false;

  bool get _isTodaySelected => _selectedDate == _dateKey(DateTime.now());

  /// Sleep redesign (Dec 19, 2026): "last night" is the most recent
  /// night — today's key once today's sleep has landed, else
  /// yesterday's when it has data. Right after midnight today's key
  /// is still empty, so the hero used to read "--"; it now opens on
  /// yesterday instead.
  String get _lastNightKey {
    final now = DateTime.now();
    final today = _dateKey(now);
    final todayHas =
        _history[today] != null || (_isTodaySelected && _selectedMins != null);
    if (todayHas) return today;
    final yesterday = _dateKey(DateTime(now.year, now.month, now.day - 1));
    return _history[yesterday] != null ? yesterday : today;
  }

  bool get _isLastNightSelected => _selectedDate == _lastNightKey;

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _hc = widget.healthConnect ?? HealthConnectService();
    _queries = widget.historyQueries ?? HealthHistoryQueries(hc: _hc);
    _load();
  }

  /// Guarded Health Connect read: a wedged channel must never hang
  /// the screen (see the class doc — this was the test-timeout cause).
  Future<T?> _guarded<T>(
    Future<T> Function() call, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    try {
      return await call().timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  Future<void> _load() async {
    final selection = _selectionGeneration;
    // Perf package (Nov 2, 2026) — PAINT-FIRST, the score screens'
    // pattern: the R70 history store is LOCAL (warmed before the
    // first frame in main.dart), so the hero, Recent Nights and
    // Sleep Need paint from it before any Health Connect call runs.
    // The fresh load below then swaps current data in silently; a
    // failed fresh load leaves the painted store data standing. If
    // the store holds nothing, the skeleton shows exactly as
    // before. Painted values are the store's real last data (the
    // zero rule is applied on the way in — see _paintFromStore);
    // today's deficit keeps its existing rule (profile-only) and
    // renders "--" until the fresh load lands it.
    final painted = await _paintFromStore();
    if (painted && mounted) {
      setState(() {
        _connected = true;
        _loading = false;
      });
    }
    // HC Grant Hardening §3.4 — the fresh-load gate judges
    // SLEEP's permission set alone (READ_SLEEP): only a
    // verified-missing sleep permission takes the not-connected
    // path. An unknown grant layer (the guard flattened a bridge
    // error or stall to a null snapshot) attempts the reads,
    // which fail closed per metric behind the same guard.
    final snapshot = await _guarded(() => _hc.probeGrantState());
    // A confirmed-unavailable service is a KNOWN state: it takes
    // the not-connected path, like a verified-missing permission.
    final connected =
        snapshot?.status != HealthConnectStatus.unavailable &&
        hcShouldAttemptRead(sleepPermissions, snapshot?.missingIfKnown);
    if (!connected) {
      if (!mounted) return;
      setState(() {
        _connected = false;
        _loading = false;
        _refreshing = false;
      });
      return;
    }

    _hc.lastReadErrorCode = null;
    _hc.lastPartialErrorCode = null;
    _hc.lastReadErrorDetails = null;
    _readError = null;
    // ONE union range load serves the whole open: the 14-day hero
    // window (Recent Nights 7, debt window 10, week average) AND
    // Sleep Need's 90-day depth arrive in a single readSleepHistory
    // bridge call, merged into the store on the way. This replaces
    // the old chain — 14 per-day readSleepMinutes calls followed
    // later by a separate 90-day union load that re-read the same
    // nights. The per-day reads remain as the fallback for a range
    // read that yields nothing for the window (and for arbitrary
    // picked dates elsewhere on this screen, which a
    // today-anchored range read cannot serve).
    final partial = await _loadWindowFromUnion();
    await _applySelected(
      _dateKey(DateTime.now()), selection: selection, useProfileFallback: true,
    );
    if (selection == _selectionGeneration && !_isLastNightSelected) {
      await _applySelected(_lastNightKey, selection: selection);
    }
    if (partial) _capturePartialError();
    if (!mounted) return;
    setState(() {
      _connected = true;
      _loading = false;
      if (selection == _selectionGeneration) _refreshing = false;
    });
    // Behind the paint, Sleep Need settles from the store the
    // union load just refreshed — store-only, NO second Health
    // Connect fetch. The step deliberately runs UNGUARDED: arming
    // the usual 5s read-guard timer behind a completed paint
    // leaves a live timer (and a hung future) dangling off a
    // screen the user can already use and leave, and loadDays
    // never throws by contract. Sync (below) keeps the guarded
    // path.
    unawaited(() async {
      await _refreshSleepNeed(guarded: false, storeOnly: true);
      if (mounted) setState(() {});
    }());
  }

  /// Perf package — the store-first paint for [_load]: fills the
  /// hero / Recent Nights / Sleep Need state from the history
  /// store's stored sleep minutes (local read, no bridge call).
  /// Returns true when the store held at least one real night.
  /// Never throws — an unreadable store just means no early paint.
  Future<bool> _paintFromStore() async {
    try {
      // Guarded like every other read on this screen: in
      // production the store is warmed pre-frame and this is a
      // memory read, but a wedged storage channel must never hang
      // the paint — on guard expiry there is simply no early
      // paint and the normal load proceeds.
      final stored = await _guarded(() => _queries.store.readAll());
      if (stored == null) return false;
      final map = <String, int>{
        for (final e in stored.entries)
          if (e.value.sleepMinutes != null && e.value.sleepMinutes! > 0)
            e.key: e.value.sleepMinutes!,
      };
      if (map.isEmpty) return false;
      _history.addAll(map);
      _selectedDate = _dateKey(DateTime.now());
      _selectedDate = _lastNightKey;
      _selectedMins = _history[_selectedDate];
      final window = sevenDayWindow();
      _nights = [
        for (final d in window)
          (dateStr: d.dateStr, dayLabel: d.dayLabel, mins: _history[d.dateStr]),
      ];
      _applySleepNeedV2(stored, map);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Builds the Sleep Need v2 replay from the store rows +
  /// merged minute map and folds it into state. [merged] carries
  /// the screen's source precedence (store < union < per-day
  /// reads); where a fresher read displaced the store's value,
  /// the displaced store value rides along as the second source
  /// for the outlier guard's B1 branch. Nap totals come from
  /// [classifyNapSessions] over the raw session read (empty on
  /// the store-only paint — naps land with the full refresh).
  /// Tier 1 stays dormant here: the store carries no alarm /
  /// time-in-bed / efficiency fields, so no night can qualify —
  /// by design (see sleep_need_v2.dart).
  void _applySleepNeedV2(
    Map<String, DailyBiometrics> stored,
    Map<String, int> merged, {
    Map<String, int> napByDate = const {},
    Set<String> lateNapDates = const {},
  }) {
    final dates = <String>{...stored.keys, ...merged.keys}.toList()..sort();
    final nights = <SleepNeedV2Night>[];
    for (final d in dates) {
      final tst = merged[d];
      if (tst == null || tst <= 0) continue;
      final row = stored[d];
      final storedTst = row?.sleepMinutes;
      nights.add(
        SleepNeedV2Night(
          date: d,
          tstMinutes: tst,
          altTstMinutes:
              (storedTst != null && storedTst > 0 && storedTst != tst)
              ? storedTst
              : null,
          napMinutes: napByDate[d] ?? 0,
          napEndsLate: lateNapDates.contains(d),
          hrvMs: row?.hrvRmssdMs ?? row?.hrvSdnnMs,
          restingHrBpm: row?.restingHrBpm,
          caloriesKcal: row?.caloriesKcal,
        ),
      );
    }
    if (nights.isEmpty) {
      _sleepNeedV2 = null;
      _targetByDate = const {};
      return;
    }
    final today = _dateKey(DateTime.now());
    final replay = replaySleepNeedV2(
      nights,
      priorMinutes: _sleepPriorMinutes,
      todayNapMinutes: napByDate[today] ?? 0,
      todayNapEndsLate: lateNapDates.contains(today),
    );
    _sleepNeedV2 = replay;
    _targetByDate = {
      for (final r in replay.nights)
        if (r.tonightNeedMinutes != null) r.date: r.tonightNeedMinutes!.round(),
    };
    unawaited(_maybeShowV2Notice());
  }

  /// Juno build addendum §2: the definition-change notice shows
  /// once per existing user (a pre-v3 score meta in the store)
  /// and never after dismissal. Fail-soft: unreadable storage
  /// just means no notice.
  Future<void> _maybeShowV2Notice() async {
    if (_v2NoticeChecked) return;
    _v2NoticeChecked = true;
    try {
      final dismissed = await const FlutterSecureStorage().read(
        key: '${sleepNeedV2Marker}_notice_dismissed',
      );
      if (dismissed == 'true') return;
      final existingUser = _queries.store.scoreMeta.values.any(
        (m) => m.algorithmVersion < 3,
      );
      if (existingUser && mounted) {
        setState(() => _showV2Notice = true);
      }
    } catch (_) {
      // No notice — never block the section on a storage read.
    }
  }

  Future<void> _dismissV2Notice() async {
    setState(() => _showV2Notice = false);
    try {
      await const FlutterSecureStorage().write(
        key: '${sleepNeedV2Marker}_notice_dismissed',
        value: 'true',
      );
    } catch (_) {
      // The in-memory dismissal still holds for this session.
    }
  }

  /// Perf package — loads the recent window through the union
  /// helper (store ∪ ONE fresh range read, fresh rows merged into
  /// the store before returning) and folds the result into
  /// [_history]. When the union yields nothing for the 14-day hero
  /// window, falls back to the per-day reads this replaces.
  /// Returns the union's partial signal for the caller to surface.
  Future<bool> _loadWindowFromUnion() async {
    final today = DateTime.now();
    final dates = [
      for (var i = 13; i >= 0; i--)
        _dateKey(DateTime(today.year, today.month, today.day - i)),
    ];
    final union = await _guarded(
      () => _queries.loadDays(90, metrics: {HistoryMetric.sleep}),
    );
    var anyInWindow = false;
    if (union != null) {
      for (final e in union.sleepMinutes.entries) {
        if (e.value > 0) _history[e.key] = e.value;
      }
      anyInWindow = dates.any((d) => _history.containsKey(d));
    }
    // Fall back when the range read failed outright (its failure
    // is claimed inside the union, so the per-day reads get their
    // own chance to succeed — and to surface their error through
    // the normal path) or when nothing at all landed in the
    // window — including a successful range read that came back
    // empty: an empty window is NOT authoritative, so the per-day
    // reads still run as the second read.
    if (union == null || union.failed(HistoryMetric.sleep) || !anyInWindow) {
      await _readMinutesFor(dates);
    }
    return union?.partial(HistoryMetric.sleep) ?? false;
  }

  /// Refreshes the Sleep Need v2 state from the store's full
  /// depth: a union load first refreshes the recent window into
  /// the store (and surfaces stored nights the per-day reads
  /// missed), then the v2 replay is computed from store ∪
  /// in-hand reads plus the raw-session nap classification.
  /// Never throws — a failure leaves the previous (or empty)
  /// state standing.
  /// [guarded] wraps the reads in the screen's timeout guard (the
  /// Sync path); the initial load's behind-paint refresh passes
  /// false — see [_load]. [storeOnly] serves the union from the
  /// local store alone (no Health Connect fetch) for the
  /// behind-paint first step.
  Future<void> _refreshSleepNeed({
    bool guarded = true,
    bool storeOnly = false,
  }) async {
    final gen = ++_sleepNeedGen;
    try {
      // Guarded like every other read on this screen: a wedged
      // channel (unmocked in tests, stuck natively) must never
      // hang the load — the section just keeps its prior state.
      final union = guarded
          ? await _guarded(
              () => _queries.loadDays(
                90,
                metrics: {HistoryMetric.sleep},
                fetchFromHealthConnect: !storeOnly,
              ),
            )
          : await _queries.loadDays(
              90,
              metrics: {HistoryMetric.sleep},
              fetchFromHealthConnect: !storeOnly,
            );
      if (union == null) return;
      // A newer refresh (or a Sync, which clears _history first)
      // superseded this one while it was in flight — drop the
      // stale results instead of overwriting the newer state.
      if (gen != _sleepNeedGen) return;
      // Partial union signal (F2/F5, Juno J4 copy): some sleep
      // history chunks could not be read — warn, don't blank.
      if (union.partial(HistoryMetric.sleep)) _capturePartialError();
      final stored = guarded
          ? await _guarded(() => _queries.store.readAll()) ?? const {}
          : await _queries.store.readAll();
      if (gen != _sleepNeedGen) return;
      final map = <String, int>{
        for (final e in stored.entries)
          if (e.value.sleepMinutes != null) e.key: e.value.sleepMinutes!,
        ...union.sleepMinutes,
        // Per-day reads already in hand are fresh HC values for
        // their dates and win over both.
        ..._history,
      };
      // Fold stored depth back into the working history (fill
      // only — in-hand per-day values are never overwritten).
      var filled = false;
      for (final e in map.entries) {
        if (!_history.containsKey(e.key)) {
          _history[e.key] = e.value;
          filled = true;
        }
      }
      if (filled) {
        final window = sevenDayWindow();
        _nights = [
          for (final d in window)
            (
              dateStr: d.dateStr,
              dayLabel: d.dayLabel,
              mins: _history[d.dateStr],
            ),
        ];
        _selectedMins ??= _history[_selectedDate];
      }
      // Sleep Need v2 inputs beyond the minute map: raw sessions
      // for the nap classification and the profile age for the
      // prior (read once per screen instance). The session read
      // is its own bridge call — [storeOnly] governs only the
      // union fetch above (the perf rule against a second range
      // fetch of the same nights), and every production refresh
      // passes storeOnly: true, so gating these reads on it
      // would leave naps and the age prior permanently unwired.
      var napByDate = const <String, int>{};
      var lateNapDates = const <String>{};
      {
        final sessions = guarded
            ? await _guarded(() => _hc.readSleepSessions(90))
            : await _hc.readSleepSessions(90);
        if (gen != _sleepNeedGen) return;
        if (sessions != null) {
          final classified = classifyNapSessions(sessions);
          napByDate = classified.napMinutesByDate;
          lateNapDates = classified.lateNapDates;
        }
        if (!_profileAgeTried) {
          _profileAgeTried = true;
          final profile = await _fetchProfileOrNull();
          // Score-prior reconciliation: the SAME age parse + age →
          // prior mapping the Daily Score path resolves through
          // (sleep_prior_source.dart). Unknown age keeps 480.
          final age = sleepPriorAgeFromProfile(profile);
          if (age != null) {
            _sleepPriorMinutes = sleepPriorMinutesForAge(age);
          }
        }
        if (gen != _sleepNeedGen) return;
      }
      _applySleepNeedV2(
        stored,
        map,
        napByDate: napByDate,
        lateNapDates: lateNapDates,
      );
    } catch (_) {
      // The section renders its insufficient-data state.
    }
  }

  /// Reads minutes for [dates] not already in [_history] (guarded,
  /// parallel). Zero / null = failed read → stays missing.
  Future<void> _readMinutesFor(List<String> dates) async {
    final missing = dates.where((d) => !_history.containsKey(d)).toList();
    if (missing.isEmpty) return;
    final reads =
        await _guarded(
          () => Future.wait(missing.map((d) => _hc.readSleepMinutes(d))),
        ) ??
        const [];
    for (var i = 0; i < missing.length && i < reads.length; i++) {
      final raw = reads[i];
      if (raw != null && raw > 0) _history[missing[i]] = raw;
    }
  }

  /// Loads stages for [dateStr] and recomputes hero + debt + nights.
  /// Must be called inside/before a setState by callers that need one.
  /// The profile pull for the hero fallback, failing soft to null
  /// (the hero stays "--" — honest empty).
  Future<Map<String, dynamic>?> _fetchProfileOrNull() async {
    try {
      return await _backend.fetchProfile();
    } catch (_) {
      return null;
    }
  }

  Future<void> _applySelected(
    String dateStr, {
    required int selection,
    bool useProfileFallback = false,
    bool minutesAlreadyRead = false,
  }) async {
    if (!mounted || selection != _selectionGeneration) return;
    // Start the fallback pull only when history has no value. In that
    // case overlap it with the bridge, and wait only if stages also
    // have no minutes.
    final profileFuture =
        (useProfileFallback && dateStr == _dateKey(DateTime.now()) &&
            _history[dateStr] == null)
        ? _guarded(_fetchProfileOrNull)
        : null;
    final stages = await _guarded(
      () => _hc.readSleepStages(dateStr),
      timeout: const Duration(seconds: 3),
    );
    if (!mounted || selection != _selectionGeneration) return;
    var mins = _history[dateStr] ?? _positiveOrNull(stages?.minutesAsleep);
    if (profileFuture != null && mins == null) {
      mins = _asPositiveInt((await profileFuture)?['todaySleepMins']);
    }
    if (!mounted || selection != _selectionGeneration) return;
    if (!minutesAlreadyRead) {
      await _readMinutesFor([dateStr]);
      mins ??= _history[dateStr];
    }
    if (!mounted || selection != _selectionGeneration) return;
    final window = sevenDayWindow();
    _selectedDate = dateStr;
    _selectedMins = mins;
    _deepMins = _positiveOrNull(stages?.deepMinutes);
    _lightMins = _positiveOrNull(stages?.lightMinutes);
    _remMins = _positiveOrNull(stages?.remMinutes);
    _efficiency = _positiveOrNull(stages?.efficiency);
    _nights = [
      for (final d in window)
        (dateStr: d.dateStr, dayLabel: d.dayLabel, mins: _history[d.dateStr]),
    ];
    // F5: capture the minutes/stages error NOW, before any later
    // read (Sleep Need union) can reset the recorded code.
    _captureReadError();
  }

  Future<void> _sync() async {
    if (_refreshing) return;
    final selection = ++_selectionGeneration;
    setState(() => _refreshing = true);
    _hc.lastReadErrorCode = null;
    _hc.lastPartialErrorCode = null;
    _hc.lastReadErrorDetails = null;
    _readError = null;
    // Drop cached reads so the sync is a real re-read, not a replay.
    _history.clear();
    _backend.invalidateSyncPull();
    // Perf package — the recent window re-reads through the union
    // range load (one bridge call, a genuine fresh fetch — the
    // union always reads Health Connect when asked), with the
    // per-day fallback inside the helper. A past selected date's
    // debt window still reads per-day: a today-anchored range read
    // cannot serve arbitrary past dates.
    final partial = await _loadWindowFromUnion();
    await _applySelected(
      _selectedDate, selection: selection, useProfileFallback: _isTodaySelected,
    );
    if (partial) _capturePartialError();
    // The union load above already refreshed the store, so Sleep
    // Need settles store-only — no second range fetch in one sync.
    await _refreshSleepNeed(storeOnly: true);
    if (!mounted) return;
    if (selection == _selectionGeneration) {
      setState(() => _refreshing = false);
    }
  }

  Future<void> _selectDate(String dateStr) async {
    if (dateStr == _pendingDate ||
        (dateStr == _selectedDate && _pendingDate == null && !_loading)) {
      return;
    }
    final selection = ++_selectionGeneration;
    _pendingDate = dateStr;
    setState(() => _refreshing = true);
    _hc.lastReadErrorCode = null;
    _hc.lastPartialErrorCode = null;
    _hc.lastReadErrorDetails = null;
    _readError = null;
    await _readMinutesFor([dateStr]);
    await _applySelected(dateStr, selection: selection, minutesAlreadyRead: true);
    if (!mounted || selection != _selectionGeneration) return;
    setState(() {
      _pendingDate = null;
      _refreshing = false;
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_selectedDate) ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
    );
    if (picked == null || !mounted) return;
    await _selectDate(_dateKey(picked));
  }

  static int? _asInt(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  static int? _asPositiveInt(dynamic v) {
    final i = _asInt(v);
    return (i != null && i > 0) ? i : null;
  }

  /// Founder rule: a 0 stage/efficiency value is a missing reading,
  /// never displayed as real data.
  static int? _positiveOrNull(int? v) => (v != null && v > 0) ? v : null;

  @override
  Widget build(BuildContext context) {
    // Heart/Sleep toggle: hosted by the shell (see [onShowHeart]).
    final hosted = widget.onShowHeart != null;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        // Hosted: no back button and no implied one — the shell's
        // root route is below, so a pop path must not exist here.
        automaticallyImplyLeading: !hosted,
        leading: hosted
            ? null
            : IconButton(
                icon: Icon(
                  Icons.arrow_back,
                  color: NotelColors.textPrimary,
                  semanticLabel: 'Back',
                ),
                onPressed: () => Navigator.of(context).pop(),
              ),
        title: Text(
          'Sleep',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        actions: [
          // Hosted only: the heart switch, mirroring the Heart
          // screen's moon. ALWAYS visible when hosted — NOT gated
          // on _connected, so the slot can be switched back in the
          // not-connected state too.
          if (hosted)
            IconButton(
              icon: Icon(
                Icons.favorite,
                color: NotelColors.textSecondary,
                semanticLabel: 'Heart',
              ),
              tooltip: 'Heart',
              onPressed: widget.onShowHeart,
            ),
          if (_connected) ...[
            if (!_isLastNightSelected)
              IconButton(
                icon: Icon(
                  Icons.today,
                  color: NotelColors.textSecondary,
                  semanticLabel: 'Today',
                ),
                onPressed: _refreshing
                    ? null
                    : () => _selectDate(_lastNightKey),
              ),
            IconButton(
              icon: Icon(
                Icons.calendar_month,
                color: NotelColors.textSecondary,
                semanticLabel: 'Select Date',
              ),
              onPressed: _refreshing ? null : _pickDate,
            ),
          ],
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _loading
            ? SkeletonGroup(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    16,
                    16,
                    navDockContentBottomClearance(
                      MediaQuery.viewPaddingOf(context).bottom,
                    ),
                  ),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBox(height: 240, radius: 20),
                      SizedBox(height: 16),
                      SkeletonBox(height: 120, radius: 20),
                    ],
                  ),
                ),
              )
            : !_connected
            ? _notConnectedState()
            : _analysisView(),
      ),
    );
  }

  Widget _notConnectedState() {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          navDockContentBottomClearance(
            MediaQuery.viewPaddingOf(context).bottom,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
                  const Icon(Icons.hotel, size: 64, color: NotelColors.primary),
                ],
              ),
            ),
            const SizedBox(height: 32),
            Text(
              'Sleep Analysis',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w900,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Connect your health data to track sleep cycles and calculate your sleep debt automatically.',
              style: TextStyle(
                fontSize: 14,
                height: 1.57,
                color: NotelColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              "Today's sleep: --",
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: NotelColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Sleep redesign, option A "Ring" (founder pick, Dec 19, 2026) ──
  // Layout: a hero ring for the selected night (last night by
  // default) against that night's target, Tonight + Sleep debt
  // tiles, the week chart (Weekly Snapshot style, dashed target per
  // night, tap a bar to look at that night, "vs last week" ghost
  // bars), and one row that opens the explanation sheet. Every
  // Juno-ruled Sleep Need string is unchanged, byte-exact; the long
  // ones moved into [_showSleepInfo]. The late-nap, heart-signal and
  // definition-change notices still render inline when they apply.
  // The old hero "Deficit" (the native 10-night model) is no longer
  // shown: one debt number on the screen, the v2 slow ledger.

  Widget _analysisView() {
    final current = _sleepNeedV2?.current;
    return RefreshIndicator(
      color: NotelColors.primary,
      onRefresh: _sync,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          navDockContentBottomClearance(
            MediaQuery.viewPaddingOf(context).bottom,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_refreshing) ...[
              const LinearProgressIndicator(
                color: NotelColors.primary,
                backgroundColor: Colors.transparent,
              ),
              const SizedBox(height: 12),
            ],
            if (_readError != null) ...[
              Text(
                _readError!,
                style: TextStyle(fontSize: 13, color: NotelColors.error),
              ),
              const SizedBox(height: 12),
            ],
            _heroCard(),
            const SizedBox(height: 12),
            if (current == null || current.tonightNeedMinutes == null)
              _learningCard()
            else
              _needTiles(current),
            ..._needNotices(current),
            const SizedBox(height: 12),
            _weekCard(),
            const SizedBox(height: 12),
            _infoRow(),
          ],
        ),
      ),
    );
  }

  BoxDecoration get _cardDecoration => BoxDecoration(
    color: NotelColors.surface,
    borderRadius: BorderRadius.circular(20),
    border: Border.all(color: NotelColors.cardBorder),
  );

  TextStyle get _capsLabel => TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.bold,
    letterSpacing: 0.6,
    color: NotelColors.textSecondary,
  );

  static const _dayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// "LAST NIGHT" for the most recent night, else "THU, DEC 17".
  String get _heroLabel {
    if (_isLastNightSelected) return 'LAST NIGHT';
    final d = DateTime.tryParse(_selectedDate);
    if (d == null) return _selectedDate;
    return '${_dayShort[d.weekday - 1]}, ${_monthName(d.month)} ${d.day}'
        .toUpperCase();
  }

  static String _signed(int mins) =>
      '${mins >= 0 ? '+' : '-'}${_formatMins(mins.abs())}';

  Widget _heroCard() {
    final mins = _selectedMins;
    final target = _targetByDate[_selectedDate];
    final baseline = _sleepNeedV2?.current.baselineMinutes;
    // Ring reference: the night's own target; without one, the
    // estimated baseline; with neither, 8h (the native reference).
    final reference = target ?? baseline?.round() ?? 480;
    final fraction = (mins != null && reference > 0)
        ? (mins / reference).clamp(0.0, 1.0)
        : 0.0;
    final hasStages =
        _deepMins != null || _lightMins != null || _remMins != null;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: _cardDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(_heroLabel, style: _capsLabel),
              const Spacer(),
              if (mins != null && target != null)
                Text(
                  '${_signed(mins - target)} vs target',
                  style: TextStyle(
                    fontSize: 13,
                    color: NotelColors.textSecondary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Center(
            child: SizedBox(
              width: 200,
              height: 200,
              child: CustomPaint(
                painter: _SleepRingPainter(
                  fraction: fraction.toDouble(),
                  track: NotelColors.primary.withValues(alpha: 0.16),
                  fill: NotelColors.primary,
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        mins != null ? formatSleepHeroMins(mins) : '--',
                        style: TextStyle(
                          fontSize: 40,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -1,
                          color: NotelColors.textPrimary,
                        ),
                      ),
                      if (target != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'of ${_formatMins(target)} target',
                          style: TextStyle(
                            fontSize: 13,
                            color: NotelColors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (hasStages) ...[const SizedBox(height: 16), _stageStrip()],
        ],
      ),
    );
  }

  /// Stage strip + legend. Shades of the one purple (no rainbow).
  /// Missing stages read "--" (founder biometric rule).
  Widget _stageStrip() {
    final deepColor = NotelColors.primary.withValues(alpha: 0.6);
    final lightColor = NotelColors.primaryText;
    const remColor = NotelColors.primary;
    final parts = [
      (_deepMins ?? 0, deepColor),
      (_lightMins ?? 0, lightColor),
      (_remMins ?? 0, remColor),
    ].where((p) => p.$1 > 0).toList();
    Widget legend(String label, String value, Color? swatch) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (swatch != null) ...[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: swatch,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: NotelColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
        ],
      ),
    );
    String v(int? m) => m != null ? _formatMins(m) : '--';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 12,
            child: Row(
              children: [
                for (var i = 0; i < parts.length; i++) ...[
                  if (i > 0) const SizedBox(width: 2),
                  Expanded(
                    flex: parts[i].$1,
                    child: Container(color: parts[i].$2),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            legend('Deep', v(_deepMins), deepColor),
            legend('Light', v(_lightMins), lightColor),
            legend('REM', v(_remMins), remColor),
            legend(
              'Efficiency',
              _efficiency != null ? '${_efficiency!}%' : '--',
              null,
            ),
          ],
        ),
      ],
    );
  }

  /// Too few nights for a target: the honest still-learning state.
  Widget _learningCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('TONIGHT', style: _capsLabel),
          const SizedBox(height: 8),
          Text(
            'Still learning your pattern. Your sleep target will show here once at least 14 nights are recorded.',
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// 15-minute display rounding (SPEC §7).
  static int _round15(num v) => (v / 15).round() * 15;

  /// Tonight's target + the slow-ledger sleep debt, as two tiles.
  /// Tapping either opens the explanation sheet.
  Widget _needTiles(SleepNeedV2Current current) {
    final tonight = _round15(current.tonightNeedMinutes!);
    final debt = current.debtSlowMinutes;
    final debtText = debt <= 0
        ? 'None'
        : debt >= sleepNeedDebtDisplayCapMinutes
        ? '10h+'
        : _formatMins(_round15(debt) < 15 ? 15 : _round15(debt));
    Widget tile(String label, String value, String sub, Key key) => Expanded(
      child: GestureDetector(
        key: key,
        onTap: _showSleepInfo,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: _cardDecoration,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: _capsLabel),
              const SizedBox(height: 8),
              Text(
                value,
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.5,
                  color: NotelColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                sub,
                style: TextStyle(
                  fontSize: 13,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Row(
      children: [
        tile(
          'TONIGHT',
          _formatMins(tonight),
          'target',
          const Key('sleep_tonight_tile'),
        ),
        const SizedBox(width: 12),
        tile(
          'SLEEP DEBT',
          debtText,
          debt <= 0
              ? 'all caught up'
              : current.capBindingStreak >= 7
              ? 'clears over weeks'
              : 'estimate',
          const Key('sleep_debt_tile'),
        ),
      ],
    );
  }

  /// Notices that stay on the screen when they apply: the one-time
  /// definition change, a late nap, and the heart-signal hold.
  List<Widget> _needNotices(SleepNeedV2Current? current) {
    Widget box(Widget child, {bool accent = false}) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: NotelColors.surfaceHigh,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: accent ? NotelColors.primary : NotelColors.cardBorder,
          ),
        ),
        child: child,
      ),
    );
    return [
      if (current != null &&
          current.tonightNeedMinutes != null &&
          _showV2Notice)
        box(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'How tonight\'s number is figured has changed. Tabs used to blend your estimated sleep need and your recent shortfall into one figure. Tonight\'s target now keeps them separate underneath, so the number may sit higher or lower than the one you are used to. Your need has not changed — the math has.',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: NotelColors.textSecondary,
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _dismissV2Notice,
                  child: const Text('Dismiss'),
                ),
              ),
            ],
          ),
        ),
      if (current != null && current.lateNapToday)
        box(
          Text(
            'That late nap may make it harder to fall asleep tonight.',
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: NotelColors.textPrimary,
            ),
          ),
          accent: true,
        ),
      if (current != null && current.vetoActive)
        box(
          Text(
            'Your overnight heart signals are off their usual baseline. Tabs can\'t tell why, so tonight\'s numbers are held steady while it lasts.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
        ),
    ];
  }

  /// Average of the real nights in [nights] (founder zero rule:
  /// missing nights are skipped, never counted as 0).
  static int? _avg(Iterable<int?> nights) {
    final valid = nights.whereType<int>().where((m) => m > 0).toList();
    if (valid.isEmpty) return null;
    return (valid.reduce((a, b) => a + b) / valid.length).round();
  }

  String _shiftKey(String dateStr, int days) {
    final d = DateTime.tryParse(dateStr);
    if (d == null) return dateStr;
    return _dateKey(DateTime(d.year, d.month, d.day + days));
  }

  /// The 7-night window ending today as a Weekly Snapshot-style bar
  /// chart. Each bar is that night's sleep; the dashed tick is that
  /// night's target. Tap a bar to show that night in the hero.
  Widget _weekCard() {
    final avg = _avg(_nights.map((n) => n.mins));
    final lastWeek = [
      for (final n in _nights) _history[_shiftKey(n.dateStr, -7)],
    ];
    final lastAvg = _avg(lastWeek);
    final targets = [for (final n in _nights) _targetByDate[n.dateStr]];
    final anyTarget = targets.any((t) => t != null);
    var maxScale = 600;
    for (var i = 0; i < _nights.length; i++) {
      for (final v in [
        _nights[i].mins,
        targets[i],
        if (_compareLastWeek) lastWeek[i],
      ]) {
        if (v != null && v > maxScale) maxScale = v;
      }
    }
    maxScale = (maxScale * 1.12).round();

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: _cardDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('LAST 7 NIGHTS', style: _capsLabel),
              const Spacer(),
              _compareChip(),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            avg != null
                ? 'Average ${_formatMins(avg)}'
                : 'Not enough sleep data yet',
            style: TextStyle(
              fontSize: avg != null ? 24 : 15,
              fontWeight: avg != null ? FontWeight.w900 : FontWeight.normal,
              color: avg != null
                  ? NotelColors.textPrimary
                  : NotelColors.textSecondary,
            ),
          ),
          if (_compareLastWeek) ...[
            const SizedBox(height: 4),
            Text(
              lastAvg != null
                  ? 'Week before: ${_formatMins(lastAvg)}'
                  : 'Week before: --',
              style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            height: 150,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < _nights.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: _weekBar(
                      _nights[i],
                      target: targets[i],
                      ghost: _compareLastWeek ? lastWeek[i] : null,
                      maxScale: maxScale,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (var i = 0; i < _nights.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _nights[i].dayLabel,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: _nights[i].dateStr == _selectedDate
                          ? NotelColors.textPrimary
                          : NotelColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (anyTarget || _compareLastWeek) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                if (anyTarget) ...[
                  SizedBox(
                    width: 18,
                    height: 2,
                    child: CustomPaint(
                      painter: _DashPainter(NotelColors.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'each night\'s target',
                    style: TextStyle(
                      fontSize: 12,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ],
                if (_compareLastWeek) ...[
                  if (anyTarget) const SizedBox(width: 14),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: NotelColors.textSecondary.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'week before',
                    style: TextStyle(
                      fontSize: 12,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _compareChip() {
    final on = _compareLastWeek;
    return Semantics(
      button: true,
      selected: on,
      child: InkWell(
        key: const Key('sleep_compare_last_week'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _compareLastWeek = !on),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: on ? NotelColors.primary.withValues(alpha: 0.14) : null,
            border: Border.all(
              color: on ? NotelColors.primary : NotelColors.fieldBorderIdle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'vs last week',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: on ? NotelColors.primaryText : NotelColors.textPrimary,
                ),
              ),
              if (on) ...[
                const SizedBox(width: 4),
                Icon(Icons.check, size: 14, color: NotelColors.primaryText),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _weekBar(
    ({String dateStr, String dayLabel, int? mins}) night, {
    required int? target,
    required int? ghost,
    required int maxScale,
  }) {
    final selected = night.dateStr == _selectedDate;
    final mins = night.mins;
    return GestureDetector(
      key: Key('sleep_week_bar_${night.dateStr}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _selectDate(night.dateStr),
      child: LayoutBuilder(
        builder: (context, c) {
          const labelSpace = 20.0;
          final plot = c.maxHeight - labelSpace;
          double h(int m) => (m / maxScale).clamp(0.0, 1.0) * plot;
          final barH = mins != null ? h(mins) : 0.0;
          final barW = c.maxWidth.clamp(0.0, 30.0);
          return Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.bottomCenter,
            children: [
              if (ghost != null)
                Positioned(
                  bottom: 0,
                  left: (c.maxWidth - barW) / 2 - 6,
                  width: barW,
                  height: h(ghost),
                  child: Container(
                    decoration: BoxDecoration(
                      color: NotelColors.textSecondary.withValues(alpha: 0.28),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(9),
                        bottom: Radius.circular(4),
                      ),
                    ),
                  ),
                ),
              if (mins != null)
                Positioned(
                  bottom: 0,
                  width: barW,
                  height: barH,
                  child: Container(
                    decoration: BoxDecoration(
                      color: selected
                          ? NotelColors.primaryText
                          : NotelColors.primary,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(9),
                        bottom: Radius.circular(4),
                      ),
                    ),
                  ),
                ),
              if (target != null)
                Positioned(
                  bottom: h(target) - 1,
                  left: 0,
                  right: 0,
                  height: 2,
                  child: CustomPaint(
                    painter: _DashPainter(
                      NotelColors.textPrimary.withValues(alpha: 0.75),
                    ),
                  ),
                ),
              Positioned(
                // Above the bar AND the target tick, so the dashed
                // line never strikes through the value.
                bottom:
                    (target != null && h(target) > barH ? h(target) : barH) + 4,
                child: Text(
                  mins != null ? (mins / 60).toStringAsFixed(1) : '--',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: selected
                        ? NotelColors.textPrimary
                        : NotelColors.textSecondary,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _infoRow() {
    return InkWell(
      key: const Key('sleep_info_row'),
      borderRadius: BorderRadius.circular(20),
      onTap: _showSleepInfo,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: _cardDecoration,
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 20, color: NotelColors.primaryText),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'How Tabs figures these numbers',
                style: TextStyle(
                  fontSize: 14,
                  color: NotelColors.textSecondary,
                ),
              ),
            ),
            Icon(Icons.chevron_right, color: NotelColors.textSecondary),
          ],
        ),
      ),
    );
  }

  String _monthName(int m) {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return (m >= 1 && m <= 12) ? months[m] : '';
  }

  /// The explanation sheet: every ruled Sleep Need / debt / safety
  /// string, byte-exact, that used to sit on the screen itself.
  void _showSleepInfo() {
    final current = _sleepNeedV2?.current;
    final baseline = current?.baselineMinutes;
    final debt = current?.debtSlowMinutes ?? 0;
    TextStyle body() =>
        TextStyle(fontSize: 14, height: 1.5, color: NotelColors.textSecondary);
    Widget heading(String t) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 6),
      child: Text(
        t,
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w900,
          color: NotelColors.textPrimary,
        ),
      ),
    );
    Widget para(String t, {Color? color}) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(t, style: body().copyWith(color: color)),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: NotelColors.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            0,
            20,
            32 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              heading('Sleep need'),
              if (current != null &&
                  baseline != null &&
                  current.halfRangeMinutes != null) ...[
                para(
                  'Your estimated sleep need: ${_formatMins(_round15(baseline))} (likely between ${_formatMins(_round15(baseline - current.halfRangeMinutes!))} and ${_formatMins(_round15(baseline + current.halfRangeMinutes!))})',
                  color: NotelColors.textPrimary,
                ),
                para(
                  current.calibrated
                      ? 'Estimated from your alarm-free nights, when you woke on your own with no set wake time.'
                      : 'Still learning — this estimate gets firmer as Tabs sees more of your nights.',
                ),
              ],
              para(
                'Sleep need can\'t be measured directly — by Tabs or by any wearable. Tabs estimates it from your sleep patterns over time, including nights when nothing wakes you.',
              ),
              para(
                'Feeling fine on short sleep isn\'t proof you need less. In studies, people felt adapted while their performance kept declining.',
              ),
              heading('Sleep debt'),
              para(
                'Sleep debt is a model, not a measurement. It tracks the pattern of your short nights, not a substance in your body.',
              ),
              if (debt > 0 && (current?.capBindingStreak ?? 0) >= 7)
                para(
                  'Your recent shortfall is large enough that tonight\'s target is capped. Debt this size clears over weeks of meeting your baseline, not in one night.',
                ),
              heading('When to talk to someone'),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: NotelColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: NotelColors.cardBorder),
                ),
                child: Text(
                  'If you still feel unrefreshed after two weeks of meeting your target, or you snore loudly or stop breathing in your sleep, talk to a clinician. No app can rule out a sleep disorder.',
                  style: body().copyWith(color: NotelColors.textPrimary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The hero ring: a full track with the night's fraction of its
/// reference drawn clockwise from 12 o'clock.
class _SleepRingPainter extends CustomPainter {
  _SleepRingPainter({
    required this.fraction,
    required this.track,
    required this.fill,
  });

  final double fraction;
  final Color track;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 16.0;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: size.shortestSide / 2 - stroke / 2,
    );
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    canvas.drawArc(rect, 0, 6.283185307179586, false, base);
    if (fraction <= 0) return;
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = fill;
    canvas.drawArc(
      rect,
      -1.5707963267948966,
      6.283185307179586 * fraction,
      false,
      arc,
    );
  }

  @override
  bool shouldRepaint(_SleepRingPainter old) =>
      old.fraction != fraction || old.track != track || old.fill != fill;
}

/// A horizontal dashed line across the painter's width.
class _DashPainter extends CustomPainter {
  _DashPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = size.height;
    const dash = 4.0, gap = 3.0;
    var x = 0.0;
    final y = size.height / 2;
    while (x < size.width) {
      canvas.drawLine(
        Offset(x, y),
        Offset((x + dash).clamp(0, size.width), y),
        paint,
      );
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color;
}
