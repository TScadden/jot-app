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
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';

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

  const SleepScreen(
      {super.key,
      this.backend,
      this.healthConnect,
      this.historyQueries,
      this.onShowHeart});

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
  List<({String date, int asleep, int? need})> _v2Bars = const [];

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
  int? _debtMins;
  int? _deepMins;
  int? _lightMins;
  int? _remMins;
  int? _efficiency;
  List<({String dateStr, String dayLabel, int? mins})> _nights = const [];

  String _compareMode = 'Days'; // native compareMode: "Days" | "Weeks"
  ({String dateStr, int mins})? _compare;

  bool get _isTodaySelected => _selectedDate == _dateKey(DateTime.now());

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
  Future<T?> _guarded<T>(Future<T> Function() call,
      {Duration timeout = const Duration(seconds: 5)}) async {
    try {
      return await call().timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  Future<void> _load() async {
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
    await _applySelected(_dateKey(DateTime.now()),
        useProfileFallback: true);
    if (partial) _capturePartialError();
    if (!mounted) return;
    setState(() {
      _connected = true;
      _loading = false;
      _refreshing = false;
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
      final today = _dateKey(DateTime.now());
      _selectedDate = today;
      _selectedMins = _history[today];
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
    final dates = <String>{...stored.keys, ...merged.keys}.toList()
      ..sort();
    final nights = <SleepNeedV2Night>[];
    for (final d in dates) {
      final tst = merged[d];
      if (tst == null || tst <= 0) continue;
      final row = stored[d];
      final storedTst = row?.sleepMinutes;
      nights.add(SleepNeedV2Night(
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
      ));
    }
    if (nights.isEmpty) {
      _sleepNeedV2 = null;
      _v2Bars = const [];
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
    final rows = replay.nights;
    final recent = rows.length > 7 ? rows.sublist(rows.length - 7) : rows;
    _v2Bars = [
      for (final r in recent)
        if (merged[r.date] != null)
          (
            date: r.date,
            asleep: merged[r.date]!,
            need: r.tonightNeedMinutes?.round(),
          ),
    ];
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
      final dismissed = await const FlutterSecureStorage()
          .read(key: '${sleepNeedV2Marker}_notice_dismissed');
      if (dismissed == 'true') return;
      final existingUser = _queries.store.scoreMeta.values
          .any((m) => m.algorithmVersion < 3);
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
    if (union == null ||
        union.failed(HistoryMetric.sleep) ||
        !anyInWindow) {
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
  Future<void> _refreshSleepNeed(
      {bool guarded = true, bool storeOnly = false}) async {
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
            (dateStr: d.dateStr, dayLabel: d.dayLabel, mins: _history[d.dateStr]),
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
    final reads = await _guarded(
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

  Future<void> _applySelected(String dateStr,
      {bool useProfileFallback = false}) async {
    // Perf package — the profile pull (network) and the stages
    // read (bridge) are independent: the pull starts FIRST so the
    // two overlap instead of paying them in series. Values and
    // precedence are unchanged.
    final profileFuture =
        (useProfileFallback && dateStr == _dateKey(DateTime.now()))
            ? _fetchProfileOrNull()
            : null;
    final stages = await _guarded(() => _hc.readSleepStages(dateStr),
        timeout: const Duration(seconds: 3));
    var mins = _history[dateStr] ?? _positiveOrNull(stages?.minutesAsleep);
    int? profileDebt;
    if (profileFuture != null) {
      final profile = await profileFuture;
      mins ??= _asPositiveInt(profile?['todaySleepMins']);
      profileDebt = _asInt(profile?['todaySleepDebt']);
    }
    // Debt needs the 10 nights ending at the selected date.
    final end = DateTime.tryParse(dateStr);
    if (end != null) {
      await _readMinutesFor([
        for (var i = 9; i >= 0; i--)
          _dateKey(DateTime(end.year, end.month, end.day - i)),
      ]);
      mins ??= _history[dateStr];
    }
    final window = sevenDayWindow();
    _selectedDate = dateStr;
    _selectedMins = mins;
    // Today's deficit is the profile's synced native-computed value
    // when present; a past date's deficit is computed locally from
    // the nights read (native fetchSleepForDate). Vera F4: a past
    // date whose 10-night window holds no real night at or before it
    // gets null → "Deficit: --", never a fabricated 0 — even though
    // _history is non-empty (it holds the recent nights).
    _debtMins = profileDebt ??
        (dateStr == _dateKey(DateTime.now())
            ? null
            : sleepDebtMinsOrNull(_history, dateStr));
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
    if (!_isTodaySelected) {
      final end = DateTime.tryParse(_selectedDate);
      if (end != null) {
        await _readMinutesFor([
          for (var i = 9; i >= 0; i--)
            _dateKey(DateTime(end.year, end.month, end.day - i)),
        ]);
      }
    }
    await _applySelected(_selectedDate,
        useProfileFallback: _isTodaySelected);
    if (partial) _capturePartialError();
    // The union load above already refreshed the store, so Sleep
    // Need settles store-only — no second range fetch in one sync.
    await _refreshSleepNeed(storeOnly: true);
    if (!mounted) return;
    setState(() => _refreshing = false);
  }

  Future<void> _selectDate(String dateStr) async {
    if (dateStr == _selectedDate && !_loading) return;
    setState(() => _refreshing = true);
    _hc.lastReadErrorCode = null;
    _hc.lastPartialErrorCode = null;
    _hc.lastReadErrorDetails = null;
    _readError = null;
    await _readMinutesFor([dateStr]);
    await _applySelected(dateStr);
    if (!mounted) return;
    setState(() => _refreshing = false);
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

  Future<void> _pickCompare() async {
    final now = DateTime.now();
    if (_compareMode == 'Days') {
      final picked = await showDatePicker(
        context: context,
        initialDate: now,
        firstDate: DateTime(now.year - 5),
        lastDate: now,
      );
      if (picked == null || !mounted) return;
      final key = _dateKey(picked);
      await _readMinutesFor([key]);
      final mins = _history[key];
      if (!mounted) return;
      setState(() {
        // Native only sets a comparison when that date has data.
        _compare = mins != null ? (dateStr: key, mins: mins) : null;
      });
    } else {
      final picked = await showDateRangePicker(
        context: context,
        initialDateRange: DateTimeRange(
          start: DateTime(now.year, now.month, now.day - 6),
          end: now,
        ),
        firstDate: DateTime(now.year - 5),
        lastDate: now,
      );
      if (picked == null || !mounted) return;
      // Native uses the range's END date and averages its last 7 days.
      final endKey = _dateKey(picked.end);
      final end = picked.end;
      await _readMinutesFor([
        for (var i = 6; i >= 0; i--)
          _dateKey(DateTime(end.year, end.month, end.day - i)),
      ]);
      final avg = sleepWeekAverage(_history, endKey);
      if (!mounted) return;
      setState(() {
        _compare = avg != null ? (dateStr: endKey, mins: avg) : null;
      });
    }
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
          'Sleep Profile',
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
              icon: Icon(Icons.favorite,
                  color: NotelColors.textSecondary,
                  semanticLabel: 'Heart'),
              tooltip: 'Heart',
              onPressed: widget.onShowHeart,
            ),
          if (_connected) ...[
            IconButton(
              icon: Icon(Icons.sync,
                  color: NotelColors.textSecondary,
                  semanticLabel: 'Sync'),
              onPressed: _refreshing ? null : _sync,
            ),
            if (!_isTodaySelected)
              IconButton(
                icon: Icon(Icons.today,
                    color: NotelColors.textSecondary,
                    semanticLabel: 'Today'),
                onPressed: _refreshing
                    ? null
                    : () => _selectDate(_dateKey(DateTime.now())),
              ),
            IconButton(
              icon: Icon(Icons.calendar_month,
                  color: NotelColors.textSecondary,
                  semanticLabel: 'Select Date'),
              onPressed: _refreshing ? null : _pickDate,
            ),
          ],
        ],
      ),
      body: _loading
          ? const SkeletonGroup(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 110),
              child: Column(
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
    );
  }

  Widget _notConnectedState() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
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
                  const Icon(
                    Icons.hotel,
                    size: 64,
                    color: NotelColors.primary,
                  ),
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

  Widget _analysisView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_refreshing) ...[
            const LinearProgressIndicator(
              color: NotelColors.primary,
              backgroundColor: Colors.transparent,
            ),
            const SizedBox(height: 16),
          ],
          if (_readError != null) ...[
            Text(
              _readError!,
              style: TextStyle(
                fontSize: 13,
                color: NotelColors.error,
              ),
            ),
            const SizedBox(height: 16),
          ],
          _heroCard(),
          const SizedBox(height: 24),
          _compareButtons(),
          if (_compare != null) ...[
            const SizedBox(height: 16),
            _compareCard(),
          ],
          const SizedBox(height: 24),
          _sleepNeedSection(),
          const SizedBox(height: 24),
          Text(
            'Sleep Stages',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: _stageCard('Deep', _deepMins)),
              const SizedBox(width: 12),
              Expanded(child: _stageCard('Light', _lightMins)),
            ],
          ),
          const SizedBox(height: 24),
          _recentNights(),
        ],
      ),
    );
  }

  Widget _heroCard() {
    final mins = _selectedMins;
    final debt = _debtMins;

    return GestureDetector(
      onTap: _showSleepInfo,
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: NotelColors.cardBorder),
        ),
        child: Column(
          children: [
            const Icon(
              Icons.hotel,
              size: 56,
              color: NotelColors.primary,
            ),
            const SizedBox(height: 16),
            Text(
              _isTodaySelected ? 'Time Asleep Today' : 'Daily Time Asleep',
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            ),
            Text(
              mins != null ? formatSleepHeroMins(mins) : '--',
              style: TextStyle(
                fontSize: 48,
                fontWeight: FontWeight.w900,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.history,
                  size: 16,
                  color: NotelColors.error,
                ),
                const SizedBox(width: 8),
                Text(
                  debt != null
                      ? 'Deficit: -${formatSleepMinutes(debt.abs())}'
                      : 'Deficit: --',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.error,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.auto_graph,
                  size: 16,
                  color: NotelColors.info,
                ),
                const SizedBox(width: 8),
                Text(
                  _remMins != null
                      ? 'REM: ${_formatMins(_remMins!)}'
                      : 'REM: --',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: NotelColors.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: NotelColors.primary.withValues(alpha: 0.2),
                ),
              ),
              child: Text(
                _efficiency != null
                    ? 'Efficiency: ${_efficiency!}%'
                    : 'Efficiency: --',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  color: NotelColors.primaryText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Sleep Need v2 — the section shows ONE headline number:
  /// tonight's target (founder one-number decision, Dec 5,
  /// 2026). The baseline estimate lives in the detail block at
  /// the bottom of the card, under its own label with its range
  /// (SPEC §7/§8). All copy is the Juno-ruled §8 set
  /// (JUNO-REVIEW.md final set + JUNO-BUILD-ADDENDUM.md),
  /// byte-exact; displayed values render at the §7 15-minute
  /// rounding. With too few nights recorded, the section shows
  /// the honest still-learning state, not a number.
  Widget _sleepNeedSection() {
    final current = _sleepNeedV2?.current;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Sleep Need',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Tonight\'s target, from your recent nights',
          style: TextStyle(
            fontSize: 13,
            color: NotelColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: NotelColors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: NotelColors.cardBorder),
          ),
          child: (current == null || current.tonightNeedMinutes == null)
              ? Text(
                  'Still learning your pattern. Your sleep target will show here once at least 14 nights are recorded.',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: NotelColors.textSecondary,
                  ),
                )
              : _sleepNeedBody(current),
        ),
      ],
    );
  }

  /// 15-minute display rounding (SPEC §7).
  static int _round15(num v) => (v / 15).round() * 15;

  Widget _sleepNeedBody(SleepNeedV2Current current) {
    final tonight = _round15(current.tonightNeedMinutes!);
    final lastBar = _v2Bars.isNotEmpty ? _v2Bars.last : null;
    final maxScale = _v2Bars.fold<int>(
      tonight,
      (a, e) => e.asleep > a ? e.asleep : a,
    );
    final debt = current.debtSlowMinutes;
    final baseline = current.baselineMinutes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_showV2Notice) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: NotelColors.surfaceHigh,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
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
          const SizedBox(height: 12),
        ],
        Text(
          'Tonight\'s sleep target: ${_formatMins(tonight)}',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        if (lastBar != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              _needLabel('Last night asleep'),
              const SizedBox(width: 8),
              Text(
                _formatMins(lastBar.asleep),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary,
                ),
              ),
            ],
          ),
        ],
        if (current.lateNapToday) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: NotelColors.surfaceHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: NotelColors.primary),
            ),
            child: Text(
              'That late nap may make it harder to fall asleep tonight.',
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: NotelColors.textPrimary,
              ),
            ),
          ),
        ],
        if (debt > 0) ...[
          const SizedBox(height: 12),
          Text(
            debt >= sleepNeedDebtDisplayCapMinutes
                ? 'Sleep debt: 10h or more'
                : 'Sleep debt: about ${_formatMins(_round15(debt) < 15 ? 15 : _round15(debt))}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Sleep debt is a model, not a measurement. It tracks the pattern of your short nights, not a substance in your body.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
        if (current.capBindingStreak >= 7) ...[
          const SizedBox(height: 12),
          Text(
            'Your recent shortfall is large enough that tonight\'s target is capped. Debt this size clears over weeks of meeting your baseline, not in one night.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
        if (current.vetoActive) ...[
          const SizedBox(height: 12),
          Text(
            'Your overnight heart signals are off their usual baseline. Tabs can\'t tell why, so tonight\'s numbers are held steady while it lasts.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
        if (_v2Bars.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            'This week\'s balance',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _v2Bars.length; i++) ...[
            _needBarRow(
              _v2Bars[i],
              isLatest: i == _v2Bars.length - 1,
              maxScale: maxScale,
            ),
            if (i < _v2Bars.length - 1) const SizedBox(height: 12),
          ],
        ],
        if (baseline != null) ...[
          const SizedBox(height: 16),
          Divider(color: NotelColors.cardBorder, height: 1),
          const SizedBox(height: 12),
          Text(
            'Your estimated sleep need: ${_formatMins(_round15(baseline))} (likely between ${_formatMins(_round15(baseline - current.halfRangeMinutes!))} and ${_formatMins(_round15(baseline + current.halfRangeMinutes!))})',
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            current.calibrated
                ? 'Estimated from your alarm-free nights, when you woke on your own with no set wake time.'
                : 'Still learning — this estimate gets firmer as Tabs sees more of your nights.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Sleep need can\'t be measured directly — by Tabs or by any wearable. Tabs estimates it from your sleep patterns over time, including nights when nothing wakes you.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Feeling fine on short sleep isn\'t proof you need less. In studies, people felt adapted while their performance kept declining.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'If you still feel unrefreshed after two weeks of meeting your target, or you snore loudly or stop breathing in your sleep, talk to a clinician. No app can rule out a sleep disorder.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }

  Widget _needLabel(String label) {
    return Text(
      label,
      style: TextStyle(
        fontSize: 12,
        color: NotelColors.textSecondary,
      ),
    );
  }

  /// One balance-bar row: the night's asleep against that
  /// night's TARGET (the marker line), with the signed balance.
  /// Status language is target language (Juno build addendum
  /// §3): "Below target / Near target / Above target" — the word
  /// "need" never labels a target figure.
  Widget _needBarRow(
    ({String date, int asleep, int? need}) night, {
    required bool isLatest,
    required int maxScale,
  }) {
    final parsed = DateTime.tryParse(night.date);
    const dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final dayLabel =
        parsed != null ? dayNames[parsed.weekday - 1] : night.date;
    final balance = night.need == null ? null : night.asleep - night.need!;
    final balanceText = balance == null
        ? null
        : '${balance >= 0 ? '+' : '-'}${_formatMins(balance.abs())}';
    final statusLabel = balance == null
        ? null
        : balance < -15
            ? 'Below target'
            : balance > 15
                ? 'Above target'
                : 'Near target';
    final fraction =
        maxScale > 0 ? (night.asleep / maxScale).clamp(0.0, 1.0) : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 36,
              child: Text(
                dayLabel,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: isLatest ? FontWeight.bold : FontWeight.w500,
                  color: NotelColors.textPrimary,
                ),
              ),
            ),
            Text(
              _formatMins(night.asleep),
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: isLatest
                    ? NotelColors.textPrimary
                    : NotelColors.textSecondary,
              ),
            ),
            const Spacer(),
            if (statusLabel != null)
              Text(
                statusLabel,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isLatest ? FontWeight.bold : FontWeight.w500,
                  color: isLatest
                      ? NotelColors.primaryText
                      : NotelColors.textSecondary,
                ),
              ),
            if (balanceText != null) ...[
              const SizedBox(width: 8),
              Text(
                balanceText,
                style: TextStyle(
                  fontSize: 12,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        LayoutBuilder(
          builder: (context, constraints) {
            final need = night.need;
            final needFraction = (need != null && maxScale > 0)
                ? (need / maxScale).clamp(0.0, 1.0)
                : null;
            return SizedBox(
              height: 8,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Stack(
                      children: [
                        Container(
                            height: 8, color: NotelColors.surfaceHigh),
                        FractionallySizedBox(
                          widthFactor: fraction,
                          child: Container(
                            height: 8,
                            // Measured (Mira pass, Oct 17, 2026): the
                            // old non-latest fill — primary @ 55% over
                            // the surfaceHigh track — composites to
                            // 2.21:1 against the track, so the bar's
                            // end was hard to read. Solid primary
                            // measures 4.21:1 against the track; the
                            // latest night takes primaryText (6.18:1),
                            // the same latest highlight the Daily
                            // Score chart uses.
                            color: isLatest
                                ? NotelColors.primaryText
                                : NotelColors.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // This night's target as a marker line across
                  // the bar: without it the bar showed asleep only
                  // and the target comparison lived solely in the
                  // +/- text. The marker protrudes 2dp above and
                  // below onto the card surface, where
                  // textPrimary measures 16.01:1.
                  if (needFraction != null)
                    Positioned(
                      left: (needFraction * constraints.maxWidth - 1)
                          .clamp(0.0, constraints.maxWidth - 2),
                      top: -2,
                      child: Container(
                        width: 2,
                        height: 12,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _compareButtons() {
    Widget button(String label, String mode) {
      final selected = _compareMode == mode;
      return Expanded(
        child: FilledButton(
          onPressed: _refreshing
              ? null
              : () {
                  setState(() => _compareMode = mode);
                  _pickCompare();
                },
          style: FilledButton.styleFrom(
            backgroundColor:
                selected ? NotelColors.primary : NotelColors.surfaceHigh,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: selected ? Colors.white : NotelColors.textPrimary,
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        button('Compare Days', 'Days'),
        const SizedBox(width: 8),
        button('Compare Weeks', 'Weeks'),
      ],
    );
  }

  Widget _compareCard() {
    final compare = _compare!;
    final isWeeks = _compareMode == 'Weeks';
    final currentMins = isWeeks
        ? (sleepWeekAverage(_history, _dateKey(DateTime.now())) ??
            _selectedMins ??
            0)
        : (_selectedMins ?? 0);
    final diff = currentMins - compare.mins;
    final diffStr =
        '${diff >= 0 ? '+' : '-'}${formatSleepMinutes(diff.abs())}';
    final parsed = DateTime.tryParse(compare.dateStr);
    final monthDay = parsed != null
        ? '${_monthFull(parsed.month)} ${parsed.day}'
        : compare.dateStr;
    final displayDate = isWeeks ? 'Week ending $monthDay' : monthDay;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
      decoration: BoxDecoration(
        color: NotelColors.surfaceHigh,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      child: Column(
        children: [
          Align(
            alignment: Alignment.topRight,
            child: IconButton(
              icon: Icon(Icons.close,
                  color: NotelColors.textSecondary,
                  semanticLabel: 'Clear Compare'),
              onPressed: () => setState(() => _compare = null),
            ),
          ),
          Text(
            isWeeks ? 'Weekly Comparison' : 'Daily Comparison',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: NotelColors.primary,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '$displayDate: ${formatSleepHeroMins(compare.mins)} avg',
            style: TextStyle(
              fontSize: 16,
              color: NotelColors.textPrimary,
            ),
          ),
          Text(
            isWeeks
                ? 'This Week: ${formatSleepHeroMins(currentMins)} avg'
                : 'Selected: ${formatSleepHeroMins(currentMins)}',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Difference: $diffStr',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: diff < 0 ? NotelColors.error : NotelColors.primary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stageCard(String label, int? mins) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            mins != null ? _formatMins(mins) : '--',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _recentNights() {
    final valid = _nights.where((n) => n.mins != null).toList();
    final avgText = valid.isNotEmpty
        ? '7-Day Average: ${_formatMins((valid.map((n) => n.mins!).reduce((a, b) => a + b) / valid.length).round())}'
        : 'Not enough sleep data yet';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Recent Nights',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          avgText,
          style: TextStyle(
            fontSize: 13,
            color: NotelColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          decoration: BoxDecoration(
            color: NotelColors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: NotelColors.cardBorder),
          ),
          child: Column(
            children: [
              for (var i = 0; i < _nights.length; i++) ...[
                _nightRow(_nights[i]),
                if (i < _nights.length - 1)
                  Divider(
                    height: 1,
                    color: NotelColors.divider,
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _nightRow(({String dateStr, String dayLabel, int? mins}) night) {
    final parts = night.dateStr.split('-');
    final dateLabel = parts.length == 3
        ? '${_monthName(int.tryParse(parts[1]) ?? 0)} ${int.tryParse(parts[2]) ?? 0}'
        : night.dateStr;
    final isSelected = night.dateStr == _selectedDate;
    return InkWell(
      onTap: () => _selectDate(night.dateStr),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            const Icon(
              Icons.bedtime,
              size: 20,
              color: NotelColors.primary,
            ),
            const SizedBox(width: 12),
            Text(
              night.dayLabel,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              dateLabel,
              style: TextStyle(
                fontSize: 13,
                color: NotelColors.textSecondary,
              ),
            ),
            if (isSelected) ...[
              const SizedBox(width: 8),
              const Icon(Icons.check_circle,
                  size: 14, color: NotelColors.primary),
            ],
            const Spacer(),
            Text(
              night.mins != null ? _formatMins(night.mins!) : '--',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: night.mins != null
                    ? NotelColors.textPrimary
                    : NotelColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _monthName(int m) {
    const months = [
      '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return (m >= 1 && m <= 12) ? months[m] : '';
  }

  String _monthFull(int m) {
    const months = [
      '', 'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];
    return (m >= 1 && m <= 12) ? months[m] : '';
  }

  void _showSleepInfo() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NotelColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
        title: Text(
          'Sleep Science',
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
              'Tabs uses a 10-day rolling window to calculate your sleep debt. Surplus sleep (over 8h) is capped at 1.5h of recovery credit per night.',
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            ),
            SizedBox(height: 12),
            Text(
              'REM sleep is crucial for cognitive function and emotional regulation. Most adults need 1.5h to 2h of REM per night.',
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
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
}
