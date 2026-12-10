import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/theme/animations.dart';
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
  final Future<WeeklySnapshotMetricData> Function(SnapshotMetric)? loadData;

  /// Synchronous local data for a metric (WSNAP store-first paint),
  /// consulted on a session-cache miss. Null result (or null
  /// callback) = nothing local → the normal foreground loading flow.
  final WeeklySnapshotMetricData? Function(SnapshotMetric)? localData;

  /// The app-session result cache this card reads/writes. Null (the
  /// production path) uses the shared [WeeklySnapshotCache.instance];
  /// tests inject a fresh instance so entries never leak across cases.
  final WeeklySnapshotCache? cache;

  const WeeklySnapshotCard({
    super.key,
    this.loadData,
    this.localData,
    this.cache,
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

  /// WSNAP — the data [m] can paint with NO wait: the session cache
  /// entry, else the synchronous local store snapshot. Null when
  /// neither holds a non-empty week (or no loader is wired).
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
    if (local != null && !local.isEmpty) return local;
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
        if (painted == null || painted.isEmpty) {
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
        data.isEmpty && painted != null && !painted.isEmpty;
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
          padding: const EdgeInsets.all(16.0),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(),
            const SizedBox(height: 8),
            _MetricSelector(selected: _selected, onSelect: _selectMetric),
            const SizedBox(height: 12),
            if (!data.isEmpty) ...[
              _avgRow(data),
              const SizedBox(height: 8),
              _tooltip(data),
              // Round 14 — keyed by metric + load generation so the
              // draw-in animation restarts on every metric switch and
              // refresh, not just first paint.
              _SnapshotChart(
                key: ValueKey('${_selected.name}_$_loadGeneration'),
                data: data,
                selectedIndex: _selectedPoint,
                onSelectIndex: (i) => setState(() => _selectedPoint = i),
              ),
            ] else if (_loadInFlight && !_loadTimedOut)
              _loadingState()
            else
              _emptyState(data),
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

  Widget _header() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        // GAP-13: the title shrinks to fit (scaleDown — a no-op
        // at normal scales) instead of pushing the refresh
        // button off the card at 2.0x/3.0x (+33px / +157px
        // right overflows in the audit).
        Expanded(
          child: Row(
            children: [
              // Home finish (Dec 3, 2026): the founder's one
              // keeper from the redesign mocks — the multicolor
              // bars, DRAWN (a font glyph cannot carry per-bar
              // color). Ships in both modes (D-1: it is
              // content, not finish).
              const WeeklySnapshotBarsIcon(),
              const SizedBox(width: 8),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Weekly Snapshot',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: NotelColors.textPrimary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // Refresh: reloads the current metric's data via [loadData].
        // No loader → no-op (round-8 behavior).
        IconButton(
          onPressed: () => _reload(),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          tooltip: 'Refresh weekly snapshot',
          icon: Icon(
            Icons.refresh,
            size: 16,
            color: NotelColors.textSecondary,
          ),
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

  Widget _avgRow(WeeklySnapshotMetricData data) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          data.averageOrTotalText,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: NotelColors.textSecondary,
          ),
        ),
        // Blood Pressure Sys/Dia legend (native shows it when available).
        if (data.metric.isBloodPressure && data.isAvailable)
          Row(
            children: [
              _LegendDot(color: NotelColors.error),
              SizedBox(width: 4),
              Text(
                'Sys',
                style: TextStyle(
                  fontSize: 10,
                  color: NotelColors.textSecondary,
                ),
              ),
              SizedBox(width: 8),
              _LegendDot(color: NotelColors.info),
              SizedBox(width: 4),
              Text(
                'Dia',
                style: TextStyle(
                  fontSize: 10,
                  color: NotelColors.textSecondary,
                ),
              ),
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
    final width = renderBox?.size.width ?? 300.0;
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
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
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
        child: Container(
          height: 48,
          decoration: BoxDecoration(
            color: NotelColors.surfaceHigh,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: NotelColors.legacyDarkDivider, width: 1),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                widget.selected.displayName,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: NotelColors.primaryText,
                ),
              ),
              const Icon(Icons.arrow_drop_down, color: NotelColors.primary),
            ],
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
/// Round 14 — the series draws itself in on appearance (a left-to-right
/// reveal driven by [progress]); day labels are never clipped. Under
/// reduced motion the chart renders complete instantly.
class _SnapshotChart extends StatefulWidget {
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
  State<_SnapshotChart> createState() => _SnapshotChartState();
}

class _SnapshotChartState extends State<_SnapshotChart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    )..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Reduced motion: no controller animation — the painter draws the
    // full chart (progress 1) with no repaint subscription.
    final progress = animationsDisabled(context) ? null : _controller;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) {
        final box = context.findRenderObject() as RenderBox?;
        if (box == null) return;
        final local = box.globalToLocal(details.globalPosition);
        // The painter reserves 20dp for labels; taps map over the chart area.
        final chartWidth = box.size.width;
        final stepX = chartWidth / widget.data.points.length;
        final idx = (local.dx / stepX).floor().clamp(
          0,
          widget.data.points.length - 1,
        );
        widget.onSelectIndex(idx == widget.selectedIndex ? null : idx);
      },
      child: SizedBox(
        height: 160,
        child: CustomPaint(
          painter: _SnapshotChartPainter(
            data: widget.data,
            selectedIndex: widget.selectedIndex,
            progress: progress,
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

  /// Draw-in progress, 0..1. Null = draw everything (reduced motion /
  /// tests). Subscribed as the repaint notifier when non-null.
  final Animation<double>? progress;

  _SnapshotChartPainter({
    required this.data,
    required this.selectedIndex,
    this.progress,
  }) : super(repaint: progress);

  @override
  void paint(Canvas canvas, Size size) {
    const bottomPadding = 24.0; // native bottomPadding = 24.dp
    final chartH = size.height - bottomPadding;
    final points = data.points;
    final stepX = size.width / points.length;
    final lineColor = data.metric.chartColor;

    double cx(int i) => (i + 0.5) * stepX;

    // Draw-in reveal: the series (and gridlines) sweep in left to right.
    // Day labels stay unclipped below.
    final p = progress == null
        ? 1.0
        : Curves.easeOutCubic.transform(progress!.value);
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, size.width * p, size.height));

    // Horizontal grid lines (3).
    final gridPaint = Paint()
      ..color = NotelColors.chartGrid
      ..strokeWidth = 1;
    for (var i = 0; i <= 2; i++) {
      final y = chartH * (i / 2);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    if (data.metric.isBarChart) {
      _paintBars(canvas, chartH, stepX, lineColor);
    } else if (data.metric.isBloodPressure) {
      _paintBloodPressure(canvas, chartH, stepX);
    } else {
      _paintLine(canvas, chartH, stepX, lineColor);
    }
    canvas.restore();

    // X-axis weekday labels.
    for (var i = 0; i < points.length; i++) {
      final isSel = selectedIndex == i;
      final tp = TextPainter(
        text: TextSpan(
          text: points[i].dayLabel,
          style: TextStyle(
            fontSize: 11,
            fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
            color: isSel ? NotelColors.primaryText : NotelColors.textSecondary,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(cx(i) - tp.width / 2, size.height - 20 + (20 - tp.height) / 2),
      );
    }
  }

  void _paintLine(Canvas canvas, double chartH, double stepX, Color lineColor) {
    final points = data.points;
    final valid = points.map((p) => p.value).whereType<double>().toList();
    if (valid.isEmpty) return;
    // Bounded-scale metrics (Morning Score, 1–5) draw against their
    // fixed domain so the line's height means the same thing every
    // week; every other metric keeps the native data-range scaling.
    final minV = data.metric.chartMin ?? valid.reduce((a, b) => a < b ? a : b);
    final maxV = data.metric.chartMax ?? valid.reduce((a, b) => a > b ? a : b);
    final range = (maxV - minV) == 0 ? 1.0 : (maxV - minV);

    double cx(int i) => (i + 0.5) * stepX;
    final stroke = Paint()
      ..color = lineColor
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    Path? segment;
    void flush() {
      if (segment != null) {
        canvas.drawPath(segment!, stroke);
        segment = null;
      }
    }

    for (var i = 0; i < points.length; i++) {
      final v = points[i].value;
      if (v != null) {
        final cy = chartH - 12 - (((v - minV) / range) * (chartH - 24));
        final pt = Offset(cx(i), cy);
        if (segment == null) {
          segment = Path()..moveTo(pt.dx, pt.dy);
        } else {
          segment!.lineTo(pt.dx, pt.dy);
        }
        final isSel = selectedIndex == i;
        // Halo: the card surface itself, so the ring separates the
        // dot from the line in both themes (the raw white halo was
        // invisible on the light card).
        canvas.drawCircle(pt, 3.5, Paint()..color = NotelColors.surface);
        canvas.drawCircle(
          pt,
          isSel ? 5 : 2,
          Paint()..color = isSel ? NotelColors.primary : lineColor,
        );
      } else {
        flush();
        // Native "no data" marker: ring + tick on the baseline.
        final y = chartH - 12;
        canvas.drawCircle(
          Offset(cx(i), y),
          3,
          Paint()
            ..color = NotelColors.noDataRing
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
        canvas.drawLine(
          Offset(cx(i) - 2, y),
          Offset(cx(i) + 2, y),
          Paint()
            ..color = NotelColors.noDataTick
            ..strokeWidth = 1,
        );
      }
    }
    flush();
  }

  void _paintBars(Canvas canvas, double chartH, double stepX, Color lineColor) {
    final points = data.points;
    final valid = points.map((p) => p.value).whereType<double>().toList();
    final maxVal = valid.isEmpty
        ? 100.0
        : valid.reduce((a, b) => a > b ? a : b).clamp(1.0, double.infinity);
    final barWidth = (stepX * 0.45).clamp(0.0, 28.0);

    double cx(int i) => (i + 0.5) * stepX;
    for (var i = 0; i < points.length; i++) {
      final v = points[i].value;
      final isSel = selectedIndex == i;
      if (v != null && v > 0) {
        final barH = (v / maxVal) * (chartH * 0.85);
        final topY = chartH - barH;
        canvas.drawRRect(
          RRect.fromLTRBR(
            cx(i) - barWidth / 2,
            topY,
            cx(i) + barWidth / 2,
            chartH,
            const Radius.circular(4),
          ),
          Paint()
            ..color = isSel ? lineColor : lineColor.withValues(alpha: 0.75),
        );
      } else if (v == 0) {
        // Native: zero draws a small baseline dot, not a bar.
        canvas.drawCircle(
          Offset(cx(i), chartH - 3),
          3,
          Paint()..color = lineColor.withValues(alpha: 0.4),
        );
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
      old.selectedIndex != selectedIndex ||
      old.progress != progress;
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
