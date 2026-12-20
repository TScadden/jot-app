import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';

/// Round 8 — Weekly Snapshot card.
///
/// Pixel-port of the native `ui/component/WeeklySnapshotCard.kt`:
/// bar-chart icon + "Weekly Snapshot" title, refresh icon, metric
/// dropdown, "7-Day Avg" label, 7-day chart (Mon–Sun) with tap-to-select
/// tooltip.
///
/// DATA STATUS THIS ROUND: no data sources wired yet (see
/// `lib/src/data/weekly_snapshot.dart` for the future hookups). Every
/// metric shows its native empty state; Logs shows its real zero count.
/// Nothing is invented.
///
/// The metric switcher is fully live: all 7 metrics, dropdown styled
/// like the native `DropdownMenu`, selection resets the tapped point.
///
/// Round 13 — real data via [loadData]: loaded on init, on metric switch
/// (resetting the tapped point), and on refresh-button tap. When [loadData]
/// is null the card keeps the round-8 empty states (used by tests).
///
/// Screen-load perf (Oct 26, 2026) — successful loads are cached per
/// metric: switching back to a loaded metric paints its cached data
/// instantly (no loading state) and revalidates in the background;
/// first loads and the refresh button keep the foreground loading
/// flow below.
///
/// Session-cache fix (Oct 30, 2026) — the cache used to be an instance
/// field of this State, but MainShell has no IndexedStack/keep-alive,
/// so every tab switch destroyed the State (and the cache) and coming
/// back ran a full foreground reload. The cache now lives in the
/// app-session owner [WeeklySnapshotCache], so a return visit paints
/// the cached week instantly and revalidates in the background,
/// exactly like an in-session metric switch-back.
///
/// Founder spec (Oct 26, 2026) — no empty-state flash: while a load is in
/// flight the card shows a loading state, never the no-data state. The
/// empty state may appear only when a load completes with no data, or
/// after [emptyStateDelay] (30 s) passes with nothing loaded; data that
/// arrives after the delay still swaps in when its load completes.
///
/// PACKAGE WSNAP (Dec 9, 2026, AUDIT-MILES F1) — store-first paint:
/// - On a session-cache miss (every cold open — the cache is
///   memory-only) the card paints SYNCHRONOUSLY from [localData]
///   (production: `HealthRepository.peekLocalSnapshot`, the warmed
///   HealthHistoryStore's memory) and refreshes behind that paint,
///   exactly like a cache hit — no spinner, no HC wait.
/// - A load that completes after this card unmounts still lands in
///   [WeeklySnapshotCache] (only the newest load per metric writes),
///   so the next mount paints it instantly.
/// - The empty state shows only when the data is genuinely empty: a
///   failed or slow refresh never replaces a painted week with it.
class WeeklySnapshotCard extends StatefulWidget {
  /// Chart geometry, public so tests can tap a given day: the chart is
  /// [chartHeight] tall and its day slots start [chartAxisGutter] in
  /// from the left (the y-axis labels live in that gutter).
  static const double chartHeight = 220;
  static const double chartAxisGutter = 34;

  final Future<WeeklySnapshotMetricData> Function(SnapshotMetric)? loadData;

  /// Synchronous local data for a metric (WSNAP store-first paint),
  /// consulted on a session-cache miss. Null result (or null
  /// callback) = nothing local → the normal foreground loading flow.
  final WeeklySnapshotMetricData? Function(SnapshotMetric)? localData;

  /// The app-session result cache this card reads/writes. Null (the
  /// production path) uses the shared [WeeklySnapshotCache.instance];
  /// tests inject a fresh instance so entries never leak across cases.
  final WeeklySnapshotCache? cache;

  /// Advances after the signed-in session's local health capture lands.
  final int localHealthRevision;

  const WeeklySnapshotCard({
    super.key,
    this.loadData,
    this.localData,
    this.cache,
    this.localHealthRevision = 0,
  });

  @override
  State<WeeklySnapshotCard> createState() => _WeeklySnapshotCardState();
}

class _WeeklySnapshotCardState extends State<WeeklySnapshotCard> {
  // Native default: SLEEP_HOURS (WeeklySnapshotMetric.DEFAULT).
  SnapshotMetric _selected = SnapshotMetric.sleepHours;
  int? _selectedPoint;

  /// Latest loaded data per metric; null until the first load completes.
  WeeklySnapshotMetricData? _loaded;

  /// Per-metric result cache (screen-load perf, Oct 26, 2026; hoisted
  /// to the app session Oct 30, 2026): switching back — or returning
  /// to Home after a tab switch destroyed this State — to a metric
  /// that already loaded paints its cached data instantly, with no
  /// loading state, while a background refresh revalidates it. Only
  /// SUCCESSFUL loads are cached: a throwing loader falls back to the
  /// empty state exactly as before and never poisons an entry, so the
  /// next visit to that metric runs the normal loading flow again.
  /// Day/week validity is judged by [WeeklySnapshotCache.lookup].
  WeeklySnapshotCache get _cache =>
      widget.cache ?? WeeklySnapshotCache.instance;

  /// Guards against stale loads when the user switches metrics quickly.
  int _loadGeneration = 0;

  /// WSNAP — the newest load generation started per metric. A load
  /// writes [_cache] only while it is still its metric's newest, so
  /// an older superseded load can never overwrite a newer result —
  /// including after this State is disposed.
  final Map<SnapshotMetric, int> _latestLoadFor = {};

  /// True while a load for the current metric is in flight.
  bool _loadInFlight = false;

  /// True once the current load has run [emptyStateDelay] with nothing
  /// loaded — only then may the empty state replace the loading state.
  bool _loadTimedOut = false;

  /// Arms the 30 s empty-state delay for the in-flight load; cancelled
  /// when the load completes, when a newer load starts, and on dispose.
  Timer? _emptyTimer;

  /// Pending background revalidation for a cache-hit metric switch;
  /// cancelled when a newer load starts, on the next switch, and on
  /// dispose.
  Timer? _revalidateTimer;

  /// How long a load may run with nothing loaded before the card may
  /// show its no-data state (founder spec, Oct 26, 2026).
  static const Duration emptyStateDelay = Duration(seconds: 30);

  @override
  void initState() {
    super.initState();
    // Session-cache hit (e.g. returning to Home after a tab switch
    // destroyed the previous State): paint the cached week NOW, with
    // no loading state, and revalidate in the background. A miss —
    // including an entry stamped for a previous day/week — runs the
    // normal foreground flow, unchanged.
    //
    // WSNAP: a miss now falls back to the local store paint
    // ([_paintableNow]); only when neither has data does the card
    // run the foreground loading flow.
    final cached = _paintableNow(_selected);
    if (cached == null) {
      _reload();
    } else {
      _loaded = cached;
      _scheduleRevalidation(_selected);
    }
  }

  @override
  void didUpdateWidget(covariant WeeklySnapshotCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localHealthRevision == widget.localHealthRevision ||
        _requiresConfirmedSnapshot(_selected) ||
        (_loaded != null && !_loaded!.isEmpty &&
            _selected != SnapshotMetric.hrSpikes)) {
      return;
    }
    // The first Health Connect results can arrive after the chart's
    // initial read. Paint those local rows without waiting for a remount
    // or launching another capture. An already good chart stays visible.
    try {
      final local = widget.localData?.call(_selected);
      if (local != null && !local.isEmpty && local.metric == _selected &&
          (_loaded == null || _loaded!.isEmpty ||
              _hasMoreSpikeDays(local, _loaded))) {
        _loaded = local;
      }
    } catch (_) {
      // A missing store leaves the existing in-flight or empty UI alone.
    }
  }

  bool _hasMoreSpikeDays(WeeklySnapshotMetricData newer,
      WeeklySnapshotMetricData? older) {
    if (newer.metric != SnapshotMetric.hrSpikes ||
        older?.metric != SnapshotMetric.hrSpikes) {
      return false;
    }
    if (newer.points.isEmpty || older!.points.isEmpty ||
        newer.points.last.dateStr != older.points.last.dateStr) {
      return false;
    }
    final current = newer.points.where((p) => p.value != null).length;
    final previous = older.points.where((p) => p.value != null).length;
    return current > previous;
  }

  /// WSNAP — the data [m] can paint with NO wait: the session cache
  /// entry, else the synchronous local store snapshot. Null when
  /// neither holds a non-empty week (or no loader is wired).
  static bool _requiresConfirmedSnapshot(SnapshotMetric metric) =>
      metric == SnapshotMetric.logs ||
      metric == SnapshotMetric.habitCompletion ||
      metric == SnapshotMetric.morningScore ||
      metric == SnapshotMetric.bloodPressure;

  WeeklySnapshotMetricData? _paintableNow(SnapshotMetric m) {
    if (widget.loadData == null) return null;
    final cached = _cache.lookup(m);
    if (cached != null && !cached.isEmpty) return cached;
    WeeklySnapshotMetricData? local;
    try {
      local = widget.localData?.call(m);
    } catch (_) {
      local = null;
    }
    if (local != null && (!local.isEmpty || _requiresConfirmedSnapshot(m))) return local;
    // An honest cached empty still paints instantly (no 30 s
    // wait for a genuinely empty week) — it just never
    // shadows local data (VERA-WSNAP revision).
    return cached;
  }

  @override
  void dispose() {
    _emptyTimer?.cancel();
    _revalidateTimer?.cancel();
    super.dispose();
  }

  /// Foreground load for the current metric: first load per metric
  /// and the refresh button. Follows the founder-spec loading flow —
  /// loading state while in flight, empty state only on a completed
  /// empty load or after [emptyStateDelay].
  Future<void> _reload() => _load(_selected, background: false);

  /// Loads [metric] via [WeeklySnapshotCard.loadData].
  ///
  /// Foreground loads ([background] false) drive the loading state
  /// and the 30 s empty-state timer. Background loads are cache-hit
  /// revalidations: they never touch the loading state or the timer,
  /// so the cached data on screen never flashes, and a failed
  /// background refresh simply keeps the cached data.
  ///
  /// A successful load is written to [_cache]; a throwing loader is
  /// NOT cached (see [_cache]).
  Future<void> _load(SnapshotMetric metric, {required bool background}) async {
    final loader = widget.loadData;
    if (loader == null) return;
    final generation = ++_loadGeneration;
    _latestLoadFor[metric] = generation;
    // VERA-WSNAP revision — the cache fences this load's
    // eventual write: the session generation and the
    // per-metric load token are captured NOW; if the session
    // turns over or a newer load for this metric starts
    // (including from a successor card State) before this
    // load lands, the cache drops its result.
    final cacheGeneration = _cache.generation;
    final loadToken = _cache.beginLoad(metric);
    _emptyTimer?.cancel();
    _revalidateTimer?.cancel();
    if (!background) {
      setState(() {
        _loadInFlight = true;
        _loadTimedOut = false;
      });
      _emptyTimer = Timer(emptyStateDelay, () {
        if (!mounted || generation != _loadGeneration) return;
        setState(() => _loadTimedOut = true);
      });
    }
    WeeklySnapshotMetricData data;
    try {
      data = await loader(metric);
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      _emptyTimer?.cancel();
      // VERA-FENCE (Dec 9, 2026): the session turned over
      // while this load was in flight — its failure belongs
      // to the dead session; re-sync to the live cache
      // instead of painting the empty state.
      if (_cache.generation != cacheGeneration) {
        setState(() {
          _loaded = _cache.lookup(metric);
          _loadInFlight = false;
        });
        return;
      }
      // A throwing loader is a bug. Background: keep the painted
      // data. Foreground (WSNAP): keep a painted non-empty week too —
      // the empty state is for genuinely empty data, never for a
      // failed refresh; with nothing painted, fall back to the
      // native empty state as before. The failure is never cached.
      if (background) return;
      final painted = _loaded;
      setState(() {
        if (!_requiresConfirmedSnapshot(metric) &&
            (painted == null || painted.isEmpty)) {
          _loaded = emptyMetricData(metric);
        }
        _loadInFlight = false;
      });
      return;
    }
    // WSNAP: cache BEFORE the mounted/generation guards — a load
    // that lands after the card unmounted (tab switch) or after the
    // user moved to another metric is still this metric's freshest
    // result, so the next mount / switch-back paints it instantly.
    // Only the metric's newest load writes (see [_latestLoadFor]),
    // and the cache's own session/token fences (VERA-WSNAP
    // revision) drop writes from dead sessions and superseded
    // loads across card States.
    //
    // VERA-WSNAP revision — an empty result never replaces a
    // painted week and is never cached over one: a refresh that
    // found HC unavailable returns the honest empty, but the
    // week already painted (backed by the local store) is the
    // better truth until a non-empty result lands.
    final painted = _loaded;
    final keepPainted =
        !_requiresConfirmedSnapshot(metric) && data.isEmpty && painted != null &&
        painted.metric == metric && !painted.isEmpty ||
        (painted != null && _hasMoreSpikeDays(painted, data));
    if (!keepPainted && _latestLoadFor[metric] == generation) {
      _cache.store(metric, data,
          generation: cacheGeneration, loadToken: loadToken);
    }
    if (!mounted || generation != _loadGeneration) return;
    _emptyTimer?.cancel();
    // VERA-FENCE (Dec 9, 2026): the cache fence dropped this
    // load's write because the session turned over mid-load;
    // the card must not paint what the fence rejected. Fall
    // back to whatever the live session's cache holds.
    if (_cache.generation != cacheGeneration) {
      setState(() {
        _loaded = _cache.lookup(metric);
        _loadInFlight = false;
      });
      return;
    }
    setState(() {
      if (!keepPainted) _loaded = data;
      _loadInFlight = false;
    });
  }

  /// Revalidates [m] behind its painted cache entry, deferred to the
  /// next event-loop turn so the cached paint lands first and is
  /// never gated on the loader; dropped if the user has already
  /// moved on. Shared by metric switch-back and card recreation.
  void _scheduleRevalidation(SnapshotMetric m) {
    _revalidateTimer?.cancel();
    _revalidateTimer = Timer(Duration.zero, () {
      if (!mounted || _selected != m) return;
      _load(m, background: true);
    });
  }

  void _selectMetric(SnapshotMetric m) {
    final cached = _paintableNow(m);
    setState(() {
      _selected = m;
      _selectedPoint = null; // native resets the tapped point on switch
      // Cache hit: paint the metric's last data immediately, with no
      // loading state. Miss: drop the old metric's data, as before.
      _loaded = cached;
      if (cached != null) {
        _loadInFlight = false;
        _loadTimedOut = false;
      }
    });
    if (cached == null) {
      _load(m, background: false);
    } else {
      _scheduleRevalidation(m);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Content paints from the last completed load; before the first load
    // completes the card shows the loading state (never the empty state)
    // unless the load already finished empty, ran past the 30 s delay,
    // or no loader is wired (round-8 tests).
    final data = _loaded ?? emptyMetricData(_selected);
    // Logs' placeholder is a real-looking week of zeros, so with no
    // load landed yet it must not paint as data while the first load
    // is in flight (founder, Dec 18 2026: "it said 0 logs, then my
    // logs loaded"). Show the loading state instead.
    final snapshotUnavailable = _requiresConfirmedSnapshot(_selected) &&
        widget.loadData != null &&
        _loaded == null &&
        (!_loadInFlight || _loadTimedOut);
    final showContent = !snapshotUnavailable &&
        !data.isEmpty && (_loaded != null || !_loadInFlight || _loadTimedOut);
    final lastSyncedAt = data.lastSyncedAt;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6.0),
      // Home finish (Dec 3, 2026): the SAME shared NotelGlass
      // treatment as the Today card in Dark; in Light the card
      // keeps the flat surface construction below (D-1). The
      // blue-glass treatment explored in mock rounds 5–7 was
      // reverted by the founder and must not come back.
      decoration: NotelGlass.decoration(
        radius: 18,
        lightFallback: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: NotelColors.legacyDarkDivider, width: 1),
        ),
      ),
      child: CustomPaint(
        foregroundPainter: NotelGlass.rimPainter(18),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(),
            const SizedBox(height: 8),
            if (showContent) ...[
              _headline(data),
              if (lastSyncedAt != null)
                Text(
                  'Last synced ${MaterialLocalizations.of(context).formatShortDate(lastSyncedAt)}'
                  ' · ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(lastSyncedAt))}',
                  style: TextStyle(color: NotelColors.textSecondary),
                ),
              const SizedBox(height: 16),
              _tooltip(data),
              // Background results must not restart a chart animation
              // while Home is being scrolled. Isolate chart painting.
              RepaintBoundary(
                child: _SnapshotChart(
                  key: ValueKey(_selected),
                  data: data,
                  selectedIndex: _selectedPoint,
                  onSelectIndex: (i) => setState(() => _selectedPoint = i),
                ),
              ),
            ] else ...[
              Align(alignment: Alignment.centerRight, child: _refreshButton()),
              if (_loadInFlight && !_loadTimedOut)
                _loadingState()
              else if (snapshotUnavailable)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('Could not load your week. Tap refresh to try again.',
                      textAlign: TextAlign.center),
                )
              else
                _emptyState(data),
            ],
          ],
          ),
        ),
      ),
    );
  }

  /// Shown while the current metric's load is in flight (and for at most
  /// [emptyStateDelay]); same box height as the empty state so the card
  /// does not jump when content or the empty state lands.
  Widget _loadingState() {
    // GAP-13: 140dp is the minimum box height (same no-jump
    // guarantee); the box grows when the scaled text needs it.
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 140),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: NotelColors.primary,
              ),
            ),
            SizedBox(height: 12),
            Text(
              'Loading your week...',
              style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// Home mock redesign (Dec 18, 2026): a small-caps "WEEKLY
  /// SNAPSHOT" label on the left and the metric pill on the right.
  /// The refresh action moved to the date line ([_refreshButton]).
  Widget _header() {
    return Row(
      children: [
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Semantics(
              header: true,
              child: Text(
                'WEEKLY SNAPSHOT',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: NotelColors.textSecondary,
                ),
              ),
            ),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: _MetricSelector(selected: _selected, onSelect: _selectMetric),
        ),
      ],
    );
  }

  Widget _emptyState(WeeklySnapshotMetricData data) {
    // GAP-13: minimum height 140 (see _loadingState) — the
    // empty message wraps and grows the box at large scales
    // instead of overflowing it.
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 140),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Bandit keeps the empty/loading state company — visual
            // only, the honest empty message below is unchanged.
            const CoachMascotFigure(height: 54),
            const SizedBox(height: 6),
            Text(
              data.emptyMessage ?? 'No data available past 7 days',
              style: TextStyle(
                fontSize: 13,
                color: NotelColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// "7-Day Avg: 66 bpm" → "Weekly Average: 66 bpm" (and Total). The
  /// aggregator's own text stays the source; only the label changes.
  static String headlineText(String averageOrTotalText) => averageOrTotalText
      .replaceFirst('7-Day Avg:', 'Weekly Average:')
      .replaceFirst('7-Day Total:', 'Weekly Total:');

  /// "Dec 14 – Dec 20" from the week's first and last points.
  static String dateRangeText(List<DailySnapshotPoint> points) {
    String fmt(String ds) {
      final d = DateTime.tryParse(ds);
      if (d == null) return ds;
      const months = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ];
      return '${months[d.month - 1]} ${d.day}';
    }

    if (points.isEmpty) return '';
    return '${fmt(points.first.dateStr)} – ${fmt(points.last.dateStr)}';
  }

  /// Refresh: reloads the current metric's data via [loadData].
  /// No loader → no-op (round-8 behavior).
  Widget _refreshButton() => IconButton(
        onPressed: () => _reload(),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        tooltip: 'Refresh weekly snapshot',
        icon: Icon(
          Icons.refresh,
          size: 18,
          color: NotelColors.textSecondary,
        ),
      );

  Widget _headline(WeeklySnapshotMetricData data) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            headlineText(data.averageOrTotalText),
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: NotelColors.textPrimary,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(Icons.calendar_month_outlined,
                size: 16, color: NotelColors.textSecondary),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                dateRangeText(data.points),
                style: TextStyle(
                  fontSize: 15,
                  color: NotelColors.textSecondary,
                ),
              ),
            ),
            const Spacer(),
            // Blood Pressure Sys/Dia legend (native shows it when available).
            if (data.metric.isBloodPressure && data.isAvailable) ...[
              _LegendDot(color: NotelColors.error),
              const SizedBox(width: 4),
              Text('Sys',
                  style: TextStyle(
                      fontSize: 10, color: NotelColors.textSecondary)),
              const SizedBox(width: 8),
              _LegendDot(color: NotelColors.info),
              const SizedBox(width: 4),
              Text('Dia',
                  style: TextStyle(
                      fontSize: 10, color: NotelColors.textSecondary)),
              const SizedBox(width: 4),
            ],
            _refreshButton(),
          ],
        ),
      ],
    );
  }

  Widget _tooltip(WeeklySnapshotMetricData data) {
    final i = _selectedPoint;
    if (i == null || i < 0 || i >= data.points.length) {
      return const SizedBox.shrink();
    }
    final pt = data.points[i];
    return Container(
      margin: const EdgeInsets.only(bottom: 8.0),
      decoration: BoxDecoration(
        color: NotelColors.surfaceHigh,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: NotelColors.legacyDarkDivider, width: 1),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              '${pt.dateStr} (${pt.dayLabel}): ${_formatValue(data, pt)}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: NotelColors.primaryText,
              ),
            ),
          ),
          IconButton(
            onPressed: () => setState(() => _selectedPoint = null),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            tooltip: 'Dismiss Tooltip',
            icon: Icon(
              Icons.close,
              size: 18,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// Tooltip value formatting, verbatim from native `SnapshotDataContent`.
  String _formatValue(WeeklySnapshotMetricData data, DailySnapshotPoint pt) {
    if (pt.secondaryValue != null) {
      return '${pt.value?.toInt() ?? '--'} / ${pt.secondaryValue!.toInt()} ${data.metric.unit}';
    }
    if (pt.value != null) {
      if (data.metric.unit == 'h') {
        // Only Sleep Hours carries unit 'h'. R61 — compact sleep format
        // via the single shared formatter (founder ruling, Oct 15, 2026:
        // `7h6m` everywhere); the h/m split keeps the native truncation
        // semantics for the double-hours value.
        final h = pt.value!.toInt();
        final m = ((pt.value! - h) * 60).toInt();
        return formatSleepMinutes(h * 60 + m);
      } else if (data.metric.unit == '%') {
        return '${pt.value!.toInt()}%';
      }
      return '${pt.value!.toInt()} ${data.metric.unit}'.trim();
    }
    final todayStr = DateTime.now().toIso8601String().substring(0, 10);
    if (pt.dateStr == todayStr &&
        const {
          'Resting Heart Rate',
          'Sleep Hours',
          'Active Calories',
        }.contains(data.metric.displayName)) {
      final noun = switch (data.metric) {
        SnapshotMetric.restingHeartRate => 'resting heart rate',
        SnapshotMetric.sleepHours => 'sleep data',
        _ => 'calorie data',
      };
      return "Today's $noun isn't ready yet. Check back tomorrow.";
    }
    return 'No data';
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  const _LegendDot({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// The metric selector box (Round 49: 48dp tall target) + floating
/// dropdown, styled like the native `DropdownMenu` (NotelSurfaceHigh,
/// current metric Bold).
class _MetricSelector extends StatefulWidget {
  final SnapshotMetric selected;
  final ValueChanged<SnapshotMetric> onSelect;

  const _MetricSelector({required this.selected, required this.onSelect});

  @override
  State<_MetricSelector> createState() => _MetricSelectorState();
}

class _MetricSelectorState extends State<_MetricSelector> {
  final LayerLink _layerLink = LayerLink();
  final GlobalKey _targetKey = GlobalKey();
  OverlayEntry? _entry;

  @override
  void dispose() {
    _removeEntry();
    super.dispose();
  }

  void _removeEntry() {
    _entry?.remove();
    _entry = null;
  }

  void _toggle() {
    if (_entry != null) {
      _removeEntry();
      return;
    }
    final renderBox =
        _targetKey.currentContext?.findRenderObject() as RenderBox?;
    final width = math.max(renderBox?.size.width ?? 300.0, 220.0);
    // Overflow fix (Nov 6, 2026): the panel used to be an uncapped
    // Column of all 8 rows (>= 386dp), so when the selector sat low
    // on screen the trailing rows ran past the viewport bottom and
    // could not be seen or tapped (Blood Pressure cut, Morning
    // Score unreachable on the founder's phone). Cap the panel to
    // the space actually available below the anchor — viewport
    // height minus the anchor's global bottom, the 4dp follower
    // offset, the bottom safe-area padding, and a 16dp bottom
    // margin — and scroll the rows inside that cap (see the
    // SingleChildScrollView below). Viewport metrics come from
    // View.of(context), the source MediaQuery itself is derived
    // from in the real app (identical values on device): two
    // in-repo capture harnesses wrap the card in a synthetic
    // MediaQuery whose size is Size.zero, and a MediaQuery-based
    // cap collapsed the panel to zero height there.
    final view = View.of(context);
    final devicePixelRatio = view.devicePixelRatio;
    final anchorBottom =
        (renderBox?.localToGlobal(Offset.zero).dy ?? 0) +
        (renderBox?.size.height ?? 0);
    final availableBelow =
        view.physicalSize.height / devicePixelRatio -
        view.viewPadding.bottom / devicePixelRatio -
        anchorBottom -
        4 -
        16;
    final maxPanelHeight = availableBelow
        .clamp(0.0, double.infinity)
        .toDouble();
    _entry = OverlayEntry(
      builder: (ctx) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: _removeEntry,
              behavior: HitTestBehavior.opaque,
              child: Container(color: Colors.transparent),
            ),
          ),
          CompositedTransformFollower(
            link: _layerLink,
            targetAnchor: Alignment.bottomRight,
            followerAnchor: Alignment.topRight,
            offset: const Offset(0, 4),
            child: Material(
              color: Colors.transparent,
              child: _MetricDropdownPanel(
                width: width,
                maxHeight: maxPanelHeight,
                selected: widget.selected,
                onSelect: (m) {
                  _removeEntry();
                  widget.onSelect(m);
                },
              ),
            ),
          ),
        ],
      ),
    );
    Overlay.of(context).insert(_entry!);
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _layerLink,
      child: GestureDetector(
        key: _targetKey,
        onTap: _toggle,
        behavior: HitTestBehavior.opaque,
        // Home mock redesign (Dec 18, 2026): a compact pill at the
        // header's right (48dp tap height kept).
        // Shrink-wrapped and right-aligned so the pill sits flush with
        // the card's right edge, as in the mock (founder, Dec 18).
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerRight,
            widthFactor: 1,
            child: Container(
              height: 40,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: NotelColors.legacyDarkDivider, width: 1),
              ),
              padding: const EdgeInsets.only(left: 14, right: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      widget.selected.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                  ),
                  Icon(Icons.arrow_drop_down,
                      color: NotelColors.textSecondary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The floating metric-dropdown panel: the Nov 6, 2026 capped,
/// internally scrolling list, plus a scroll affordance (Nov 8, 2026).
///
/// The cap is UNCHANGED: the panel container still takes a
/// [BoxConstraints] maxHeight computed by the selector from the space
/// available below its anchor, and the rows still scroll inside it.
///
/// Affordance: a persistent slim scrollbar (Tabs-purple thumb on a
/// faint track, [NotelColors] tokens only) shown whenever the row
/// list actually overflows the cap — not only while dragging — plus
/// a bottom-edge fade into the panel's own [NotelColors.surfaceHigh]
/// that is present only while more rows sit below the fold and
/// disappears at scroll end. Neither carries any user-visible text.
/// The scrollbar is drawn over the panel's right edge, in the empty
/// space to the right of the left-aligned row labels, and no padding
/// or sizing is added to the rows, so row layout is unchanged.
class _MetricDropdownPanel extends StatefulWidget {
  final double width;
  final double maxHeight;
  final SnapshotMetric selected;
  final ValueChanged<SnapshotMetric> onSelect;

  const _MetricDropdownPanel({
    required this.width,
    required this.maxHeight,
    required this.selected,
    required this.onSelect,
  });

  @override
  State<_MetricDropdownPanel> createState() => _MetricDropdownPanelState();
}

class _MetricDropdownPanelState extends State<_MetricDropdownPanel> {
  final ScrollController _scrollController = ScrollController();

  /// True once the laid-out row list is known to overflow the cap.
  /// Until the first layout measures it (and whenever all rows fit)
  /// the scrollbar stays inert: no persistent thumb, no fade.
  bool _isScrollable = false;

  /// True while scrollable content remains below the visible fold.
  bool _hasMoreBelow = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_syncAffordance);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_syncAffordance);
    _scrollController.dispose();
    super.dispose();
  }

  /// Recomputes [_isScrollable] / [_hasMoreBelow] from the live
  /// scroll position. Called on every scroll update (via the
  /// controller listener) and after each build (post-frame, so the
  /// first layout is measured too); it only setStates on a change,
  /// so the post-frame probe terminates.
  void _syncAffordance() {
    if (!mounted || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    final scrollable = position.maxScrollExtent > 0.5;
    final hasMore =
        scrollable && position.pixels < position.maxScrollExtent - 0.5;
    if (scrollable != _isScrollable || hasMore != _hasMoreBelow) {
      setState(() {
        _isScrollable = scrollable;
        _hasMoreBelow = hasMore;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncAffordance());
    return Container(
      key: const ValueKey('weekly_snapshot_metric_panel'),
      width: widget.width,
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: NotelColors.surfaceHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: NotelColors.legacyDarkDivider, width: 1),
      ),
      child: Stack(
        children: [
          RawScrollbar(
            key: const ValueKey('weekly_snapshot_metric_scrollbar'),
            controller: _scrollController,
            // Persistent whenever the list overflows the cap, so the
            // hidden rows are discoverable without touching the
            // panel; inert (no thumb/track) when every row fits.
            thumbVisibility: _isScrollable,
            trackVisibility: _isScrollable,
            thumbColor: NotelColors.primary,
            trackColor: NotelColors.divider,
            trackBorderColor: Colors.transparent,
            thickness: 4,
            radius: const Radius.circular(2),
            child: SingleChildScrollView(
              key: const ValueKey('weekly_snapshot_metric_options'),
              controller: _scrollController,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: SnapshotMetric.values.map((m) {
                  final isCurrent = m == widget.selected;
                  return InkWell(
                    onTap: () => widget.onSelect(m),
                    // Audit 6a (Oct 27, 2026) — rows measured
                    // ~41-44dp (12dp vertical padding + 14sp text);
                    // expand ONLY the hit area to the 48dp floor
                    // with the in-app ConstrainedBox(minHeight: 48)
                    // pattern. Row look is unchanged: same padding,
                    // same text, centered in the taller hit box.
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12.0,
                          vertical: 12.0,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            m.displayName,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: isCurrent
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: isCurrent
                                  ? NotelColors.primaryText
                                  : NotelColors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          // Bottom fade: present only while more rows sit below the
          // fold; the gradient runs from transparent into the panel's
          // own surface color, so it reads as the list continuing
          // under the panel edge rather than as a new element. It is
          // pointer-transparent and carries no text.
          if (_hasMoreBelow)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                child: Container(
                  key: const ValueKey('weekly_snapshot_metric_bottom_fade'),
                  height: 24,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        NotelColors.surfaceHigh.withValues(alpha: 0),
                        NotelColors.surfaceHigh,
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The 7-day chart canvas — port of native
/// `WeeklySnapshotInteractiveCanvas`: 3 gridlines, line chart with gaps
/// (Sleep / Resting HR), bars (HR Spikes / Calories / Logs / Habit
/// Completion), dual Sys/Dia lines (Blood Pressure), day labels, and
/// tap-to-select.
///
/// Draw the complete chart as soon as the data is available, without
/// scheduling another repaint animation during Home scrolling.
class _SnapshotChart extends StatelessWidget {
  final WeeklySnapshotMetricData data;
  final int? selectedIndex;
  final ValueChanged<int?> onSelectIndex;

  const _SnapshotChart({
    super.key,
    required this.data,
    required this.selectedIndex,
    required this.onSelectIndex,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) {
        final box = context.findRenderObject() as RenderBox?;
        if (box == null) return;
        final local = box.globalToLocal(details.globalPosition);
        // Taps map over the plot area, right of the y-axis gutter.
        final chartWidth = box.size.width - _SnapshotChartPainter.axisGutter;
        final stepX = chartWidth / data.points.length;
        final idx = ((local.dx - _SnapshotChartPainter.axisGutter) / stepX)
            .floor()
            .clamp(
          0,
          data.points.length - 1,
        );
        onSelectIndex(idx == selectedIndex ? null : idx);
      },
      child: SizedBox(
        height: WeeklySnapshotCard.chartHeight,
        child: CustomPaint(
          painter: _SnapshotChartPainter(
            // The ambient text style's font, so the axis and value
            // labels match the app's text (a bare TextPainter style
            // has no family).
            baseStyle: DefaultTextStyle.of(context).style,
            data: data,
            selectedIndex: selectedIndex,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _SnapshotChartPainter extends CustomPainter {
  final WeeklySnapshotMetricData data;
  final int? selectedIndex;

  final TextStyle baseStyle;

  _SnapshotChartPainter({
    required this.baseStyle,
    required this.data,
    required this.selectedIndex,
  });

  /// Home mock redesign (Dec 18, 2026): y-axis labels sit in this
  /// left gutter; day labels below; value labels above each bar.
  static const double axisGutter = WeeklySnapshotCard.chartAxisGutter;
  static const double _bottomLabels = 30;
  static const double _topLabels = 24;

  /// A "nice" step (1, 2, 2.5, 3, 4, 5 × 10^n) at or above [raw].
  static double _niceStep(double raw) {
    if (raw <= 0) return 1;
    final exp = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    for (final m in const [1.0, 2.0, 2.5, 3.0, 4.0, 5.0, 10.0]) {
      if (m * exp >= raw) return m * exp;
    }
    return 10 * exp;
  }

  /// The y-axis: a baseline and three labelled gridlines above it.
  /// Counts and totals start at 0; level metrics (sleep, heart rate)
  /// start one step under the week's lowest value, like the mock.
  static ({double lo, double step}) axisFor(
      SnapshotMetric metric, List<double> values) {
    final vmax = math.max(
        metric.chartMax ?? 0, values.isEmpty ? 0.0 : values.reduce(math.max));
    final vmin = values.isEmpty ? 0.0 : values.reduce(math.min);
    final zeroBased = metric.isBarChart || metric.chartMax != null;
    var lo = 0.0;
    var step = _niceStep(math.max(vmax * 1.1, 1) / 3);
    if (!zeroBased) {
      for (var pass = 0; pass < 2; pass++) {
        lo = math.max(0, ((vmin - step) / step).floor() * step);
        step = _niceStep(math.max(vmax * 1.05 - lo, 1) / 3);
      }
    }
    while (lo + 3 * step < vmax) {
      step = _niceStep(step * 1.01);
    }
    return (lo: lo, step: step);
  }

  static String _num(double v) {
    final r = v.roundToDouble();
    if ((v - r).abs() > 0.05) return v.toStringAsFixed(1);
    final s = r.toInt().abs().toString();
    final b = StringBuffer(r < 0 ? '-' : '');
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  String _valueLabel(double v) {
    // Sleep: one-decimal hours ("7.2") keep the label as narrow as
    // the mock's numbers; the tooltip keeps the 7h12m format.
    if (data.metric.unit == 'h') return v.toStringAsFixed(1);
    if (data.metric.unit == '%') return '${v.round()}%';
    return _num(v);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final plotW = size.width - axisGutter;
    final chartH = size.height - _bottomLabels;
    final points = data.points;
    final stepX = plotW / points.length;

    double cx(int i) => axisGutter + (i + 0.5) * stepX;

    if (data.metric.isBloodPressure) {
      // Blood pressure keeps its two lines, inside the plot area.
      canvas.save();
      canvas.translate(axisGutter, 0);
      canvas.clipRect(Rect.fromLTRB(0, 0, plotW, size.height));
      final grid = Paint()
        ..color = NotelColors.chartGrid
        ..strokeWidth = 1;
      for (var i = 0; i <= 2; i++) {
        final y = chartH * (i / 2);
        canvas.drawLine(Offset(0, y), Offset(plotW, y), grid);
      }
      _paintBloodPressure(canvas, chartH, stepX);
      canvas.restore();
    } else {
      _paintBars(canvas, size, chartH, stepX, 1);
    }

    // X-axis weekday labels.
    for (var i = 0; i < points.length; i++) {
      final isSel = selectedIndex == i;
      final tp = TextPainter(
        text: TextSpan(
          text: points[i].dayLabel,
          style: baseStyle.copyWith(
            fontSize: 13,
            fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
            color: isSel ? NotelColors.primaryText : NotelColors.textSecondary,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(cx(i) - tp.width / 2,
            chartH + (_bottomLabels - tp.height) / 2 + 2),
      );
    }
  }

  void _paintBars(
      Canvas canvas, Size size, double chartH, double stepX, double p) {
    final points = data.points;
    final valid = points.map((p) => p.value).whereType<double>().toList();
    final axis = axisFor(data.metric, valid);
    final hi = axis.lo + 3 * axis.step;
    final plotTop = _topLabels;
    double yFor(double v) =>
        chartH - ((v - axis.lo) / (hi - axis.lo)) * (chartH - plotTop);

    // Gridlines with their labels; the baseline is solid and unlabeled.
    final grid = Paint()
      ..color = NotelColors.chartGrid
      ..strokeWidth = 1;
    for (var k = 1; k <= 3; k++) {
      final v = axis.lo + k * axis.step;
      final y = yFor(v);
      canvas.drawLine(Offset(axisGutter, y), Offset(size.width, y), grid);
      final tp = TextPainter(
        text: TextSpan(
          text: _num(v),
          style: baseStyle.copyWith(fontSize: 12, color: NotelColors.textSecondary),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas,
          Offset(axisGutter - 8 - tp.width, y - tp.height / 2));
    }
    canvas.drawLine(
      Offset(axisGutter, chartH),
      Offset(size.width, chartH),
      Paint()
        ..color = NotelColors.textSecondary.withValues(alpha: 0.45)
        ..strokeWidth = 1.5,
    );

    // Dashed weekly-average line.
    if (valid.isNotEmpty) {
      final avg = valid.reduce((a, b) => a + b) / valid.length;
      final y = yFor(avg);
      final dash = Paint()
        ..color = NotelColors.textSecondary.withValues(alpha: 0.6)
        ..strokeWidth = 1.2;
      for (var x = axisGutter; x < size.width; x += 8) {
        canvas.drawLine(
            Offset(x, y), Offset(math.min(x + 4, size.width), y), dash);
      }
    }

    final barWidth = (stepX * 0.58).clamp(0.0, 46.0);
    const top = Color(0xFF8B5CF6);
    const bottom = Color(0xFF6E5BFF);
    double cx(int i) => axisGutter + (i + 0.5) * stepX;
    for (var i = 0; i < points.length; i++) {
      final v = points[i].value;
      final isSel = selectedIndex == i;
      if (v == null) continue;
      final fullTop = yFor(v);
      // Draw-in: bars grow from the baseline.
      final topY = chartH - (chartH - fullTop) * p;
      if (v > axis.lo && chartH - topY > 0.5) {
        final rect =
            Rect.fromLTRB(cx(i) - barWidth / 2, topY, cx(i) + barWidth / 2, chartH);
        final radius = Radius.circular(math.min(barWidth / 2, chartH - topY));
        canvas.drawRRect(
          RRect.fromRectAndCorners(rect, topLeft: radius, topRight: radius),
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: isSel
                  ? [top, bottom]
                  : selectedIndex == null
                      ? [top, bottom]
                      : [top.withValues(alpha: 0.55), bottom.withValues(alpha: 0.55)],
            ).createShader(rect),
        );
      } else {
        // Zero: a small baseline dot, not a bar.
        canvas.drawCircle(Offset(cx(i), chartH - 3), 3,
            Paint()..color = bottom.withValues(alpha: 0.5));
      }
      if (p >= 0.999) {
        final tp = TextPainter(
          text: TextSpan(
            text: _valueLabel(v),
            style: baseStyle.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: NotelColors.textPrimary,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: stepX + 6);
        tp.paint(canvas,
            Offset(cx(i) - tp.width / 2, math.min(fullTop, chartH - 3) - tp.height - 4));
      }
    }
  }

  void _paintBloodPressure(Canvas canvas, double chartH, double stepX) {
    final points = data.points;
    final sysVals = points.map((p) => p.value).whereType<double>().toList();
    final diaVals = points
        .map((p) => p.secondaryValue)
        .whereType<double>()
        .toList();
    if (sysVals.isEmpty && diaVals.isEmpty) return;
    final maxVal =
        (sysVals.isEmpty
            ? 140.0
            : sysVals
                  .reduce((a, b) => a > b ? a : b)
                  .clamp(140.0, double.infinity)) +
        10;
    final minVal =
        (diaVals.isEmpty
            ? 60.0
            : diaVals.reduce((a, b) => a < b ? a : b).clamp(0.0, 60.0)) -
        10;
    final valRange = (maxVal - minVal).clamp(1.0, double.infinity);

    double cx(int i) => (i + 0.5) * stepX;
    final sysStroke = Paint()
      ..color = NotelColors.error
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final diaStroke = Paint()
      ..color = NotelColors.info
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    Path? sysPath, diaPath;

    for (var i = 0; i < points.length; i++) {
      final isSel = selectedIndex == i;
      final v = points[i].value;
      if (v != null) {
        final y = chartH - ((v - minVal) / valRange) * chartH;
        final pt = Offset(cx(i), y);
        if (sysPath == null) {
          sysPath = Path()..moveTo(pt.dx, pt.dy);
        } else {
          sysPath.lineTo(pt.dx, pt.dy);
        }
        canvas.drawCircle(
          pt,
          isSel ? 5 : 3,
          Paint()..color = NotelColors.error,
        );
      } else if (sysPath != null) {
        // Native: break the segment at null days — never interpolate
        // across missing values.
        canvas.drawPath(sysPath, sysStroke);
        sysPath = null;
      }
      final sv = points[i].secondaryValue;
      if (sv != null) {
        final y = chartH - ((sv - minVal) / valRange) * chartH;
        final pt = Offset(cx(i), y);
        if (diaPath == null) {
          diaPath = Path()..moveTo(pt.dx, pt.dy);
        } else {
          diaPath.lineTo(pt.dx, pt.dy);
        }
        canvas.drawCircle(pt, isSel ? 5 : 3, Paint()..color = NotelColors.info);
      } else if (diaPath != null) {
        canvas.drawPath(diaPath, diaStroke);
        diaPath = null;
      }
    }
    if (sysPath != null) canvas.drawPath(sysPath, sysStroke);
    if (diaPath != null) canvas.drawPath(diaPath, diaStroke);
  }

  @override
  bool shouldRepaint(covariant _SnapshotChartPainter old) =>
      old.data != data ||
      old.selectedIndex != selectedIndex || old.baseStyle != baseStyle;
}

/// Home finish package (Dec 3, 2026) — the Weekly Snapshot
/// title icon: the founder's one keeper from the redesign
/// mocks, three bars in blue / lavender / pink. DRAWN with a
/// [CustomPaint] because a font glyph (`Icons.bar_chart`) is a
/// single-color glyph and per-bar color is impossible on an
/// `Icon`; an SVG would need a new dependency and a PNG would
/// need retina + mode variants for a 20dp glyph.
///
/// Geometry is the R8 mock's 24-unit viewBox verbatim:
/// bar 1 `x4 y9 w4 h11 rx1` #4DB5FF, bar 2 `x10 y4 w4 h16 rx1`
/// #A98BFF, bar 3 `x16 y13 w4 h7 rx1` #FF6FA0 — plus the mock's
/// `.accent` soft glow (rgba(143,123,255,.5), 5px) under the
/// bars. The glyph is decorative beside the title text (the
/// title carries the meaning), exactly as the old icon was.
///
/// Ships in BOTH modes (D-1: content, not finish). On the
/// Light card (#FFFFFF) bars 1 and 3 measure ~2.3–2.6:1 —
/// acceptable for a decorative glyph beside a text title,
/// recorded here per the inventory's instruction.
class WeeklySnapshotBarsIcon extends StatelessWidget {
  /// The rendered box size (the title row's icon slot, 20dp).
  final double size;

  const WeeklySnapshotBarsIcon({super.key, this.size = 20});

  /// Bar colors, mock order (left → right).
  static const Color barBlue = Color(0xFF4DB5FF);
  static const Color barLavender = Color(0xFFA98BFF);
  static const Color barPink = Color(0xFFFF6FA0);

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: const _WeeklySnapshotBarsPainter(),
    );
  }
}

class _WeeklySnapshotBarsPainter extends CustomPainter {
  const _WeeklySnapshotBarsPainter();

  // (x, y, width, height, color) in the mock's 24-unit viewBox.
  static const List<(double, double, double, double, Color)> _bars = [
    (4, 9, 4, 11, WeeklySnapshotBarsIcon.barBlue),
    (10, 4, 4, 16, WeeklySnapshotBarsIcon.barLavender),
    (16, 13, 4, 7, WeeklySnapshotBarsIcon.barPink),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24;
    RRect barRect((double, double, double, double, Color) bar) {
      return RRect.fromRectAndRadius(
        Rect.fromLTWH(
            bar.$1 * scale, bar.$2 * scale, bar.$3 * scale, bar.$4 * scale),
        Radius.circular(1 * scale),
      );
    }

    // The mock's accent glow: the bar shapes in the accent hue
    // at 50%, blurred, under the crisp bars.
    final glowPaint = Paint()
      ..color = const Color(0xFF8F7BFF).withValues(alpha: 0.5)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2.5 * scale);
    for (final bar in _bars) {
      canvas.drawRRect(barRect(bar), glowPaint);
    }
    for (final bar in _bars) {
      canvas.drawRRect(barRect(bar), Paint()..color = bar.$5);
    }
  }

  @override
  bool shouldRepaint(_WeeklySnapshotBarsPainter oldDelegate) => false;
}
