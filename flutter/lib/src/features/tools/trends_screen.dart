import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/spike_timing_trend.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart'
    show feelingCheckInTag;
import 'package:tabs_lab/src/features/home/flare_day_logging.dart'
    show flareTag;
import 'package:tabs_lab/src/features/home/good_day_logging.dart'
    show goodDayTag;
import 'package:tabs_lab/src/features/quicklog/log_polish.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart'
    show kSyncedWorkoutChip, kWorkoutChip;
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';

/// Round 18 (Team C) — Trends, Flutter port of the native `TrendsScreen.kt`
/// patterns-over-time layout.
///
/// Data: sync-pull `entries` (timestamps → hourly density chart + log
/// volume + symptom chips) and `categories` (category focus rows).
/// Honest empty states per section: "No logs yet" when there are no
/// entries, "No symptoms logged yet."
///
/// Round 20c: the "Heart rate over time" section is gone. The saved
/// spike timing card is separate from the log chart and reads only
/// the owner-bound health history summary, never a new biometric scan.
///
/// Round 20b: the Patterns (insights) section is gone. The Log volume
/// card is now a view toggle: with no filter active, tapping it switches
/// the hourly chart between the selected day and an all-time view
/// (every entry bucketed by hour of day across all days); with an hour
/// or symptom filter active, the first tap only clears the filter.
///
/// Founder's data rules: biometric zeros are failed reads (never
/// charted); missing → empty/"--", never invented.
class TrendsScreen extends StatefulWidget {
  final TabsBackend? backend;
  final void Function(String entryId)? onNavigateToEntry;
  final Future<SpikeTimingTrend?> Function()? spikeTimingLoader;

  const TrendsScreen({
    super.key,
    this.backend,
    this.onNavigateToEntry,
    this.spikeTimingLoader,
  });

  @override
  State<TrendsScreen> createState() => _TrendsScreenState();
}

class TrendsEntry {
  // GAP-18: entry/category ids are strings (legacy ints in their
  // decimal form, new rows random v4 UUIDs).
  final String id;
  final String body;
  final int timestamp;
  final String categoryId;
  final String chips;

  /// False when the stored timestamp carried a DATE but no clock time
  /// (Dec 22, 2026). Such a row parses to local midnight, which piles
  /// it onto the 12 AM bar of the hour chart and invents a time the
  /// user never logged — so the hour chart leaves it out. Everything
  /// else (totals, Category Focus, the entry lists) still counts it.
  final bool hasClockTime;

  const TrendsEntry({
    required this.id,
    required this.body,
    required this.timestamp,
    required this.categoryId,
    required this.chips,
    this.hasClockTime = true,
  });

  factory TrendsEntry.fromJson(Map<String, dynamic> json) {
    return TrendsEntry(
      id: idStringFromJson(json['id']),
      body: '${json['body'] ?? ''}',
      timestamp: parseEpochMs(json['timestamp']),
      categoryId: idStringFromJson(json['categoryId']),
      chips: '${json['chips'] ?? ''}',
      hasClockTime: timestampHasClockTime(json['timestamp']),
    );
  }
}

class _TrendsScreenState extends State<TrendsScreen> {
  TabsBackend get _backend => widget.backend ?? TabsBackend();

  bool _loading = true;
  String? _error;
  SpikeTimingTrend? _spikeTiming;
  int _timingRequest = 0;
  List<TrendsEntry> _entries = const [];
  List<TrendsCategory> _categories = const [];
  Map<String, String> _categoryNames = const {};
  Map<String, Color> _categoryColors = const {};

  /// 0 = today; negative = days in the past.
  int _dayOffset = 0;

  /// Hourly chart mode: false = selected day only, true = all-time
  /// (every entry bucketed by hour of day, day selector hidden).
  bool _allTime = false;
  int? _selectedHour;
  String? _selectedSymptom;
  bool _showSymptomsDialog = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadSpikeTiming();
  }

  Future<void> _loadSpikeTiming() async {
    final reader = widget.spikeTimingLoader ??
        (widget.backend == null ? loadSavedSpikeTimingTrend : null);
    if (reader == null) return;
    final request = ++_timingRequest;
    SpikeTimingTrend? timing;
    try {
      timing = await reader();
    } catch (_) {
      timing = null;
    }
    if (!mounted || request != _timingRequest) return;
    setState(() => _spikeTiming = timing);
  }

  Future<void> _load() async {
    try {
      final pull = await _backend.fetchSyncPull();
      if (!mounted) return;
      if (pull == null) {
        setState(() {
          _loading = false;
          _error =
              'Could not load your data. Check your connection and try again.';
        });
        return;
      }
      setState(() {
        _loading = false;
        _entries = parseTrendsEntries(pull['entries']);
        final cats = parseTrendsCategories(pull['categories']);
        _categories = cats;
        _categoryNames = {
          for (final c in cats) c.id: c.name,
        };
        _categoryColors = {
          for (final c in cats) c.id: c.color,
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'Could not load your data. Check your connection and try again.';
      });
    }
  }

  DateTime get _selectedDate {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return DateTime(today.year, today.month, today.day + _dayOffset);
  }

  bool _isOnSelectedDay(DateTime dt) {
    final sel = _selectedDate;
    return dt.year == sel.year && dt.month == sel.month && dt.day == sel.day;
  }

  /// Entries left out of the hour chart because they carry no clock
  /// time (see [TrendsEntry.hasClockTime]).
  int get _entriesWithoutAClockTime =>
      _entries.where((e) => e.timestamp > 0 && !e.hasClockTime).length;

  Map<int, int> get _frequencyByHour {
    final out = <int, int>{};
    for (final e in _entries) {
      if (e.timestamp <= 0 || !e.hasClockTime) continue;
      final dt = DateTime.fromMillisecondsSinceEpoch(e.timestamp);
      // All-time mode buckets every entry by hour of day, any day.
      if (_allTime || _isOnSelectedDay(dt)) {
        out[dt.hour] = (out[dt.hour] ?? 0) + 1;
      }
    }
    return out;
  }

  List<TrendsEntry> get _filteredLogs {
    if (_selectedHour == null) return const [];
    final out = [
      for (final e in _entries)
        if (e.timestamp > 0 && e.hasClockTime)
          () {
            final dt = DateTime.fromMillisecondsSinceEpoch(e.timestamp);
            // All-time mode: the hour matches on any day.
            return ((_allTime || _isOnSelectedDay(dt)) &&
                    dt.hour == _selectedHour)
                ? e
                : null;
          }()
    ].whereType<TrendsEntry>().toList();
    // Native selectHour lists newest first.
    out.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return out;
  }

  List<TrendsEntry> get _logsForSymptom {
    if (_selectedSymptom == null) return const [];
    final needle = _selectedSymptom!.toLowerCase();
    // Mirrors native TrendsViewModel.selectSymptom: a log matches when
    // one of its chips equals the symptom OR its body mentions it,
    // listed newest first.
    final out = [
      for (final e in _entries)
        if (splitChips(e.chips).any((c) => c.toLowerCase() == needle) ||
            e.body.toLowerCase().contains(needle))
          e,
    ];
    out.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return out;
  }

  /// Reserved internal data tags (Juno ruling Item 6 / Vera F2):
  /// internal-only, never display copy, so they are excluded from
  /// the "most used" counts below and can never render as chips in
  /// that dialog. Stored entry chips are untouched — only this
  /// rendered list filters them, and real user chips on the same
  /// entries still count. Keys are lowercased to match the counter.
  static final Set<String> _reservedChipKeys = {
    flareTag.trim().toLowerCase(),
    goodDayTag.trim().toLowerCase(),
    feelingCheckInTag.trim().toLowerCase(),
  };

  static final Set<String> _nonSymptomChipKeys = {
    kWorkoutChip.toLowerCase(),
    kSyncedWorkoutChip.toLowerCase(),
    'medication tab',
  };

  Set<String> get _categoryNameKeys => {
        for (final c in _categories) c.name.trim().toLowerCase(),
        for (final n in _categoryNames.values) n.trim().toLowerCase(),
      };

  List<({String chip, int count})> get _topChips {
    final counts = <String, int>{};
    final firstSeen = <String, String>{};
    for (final e in _entries) {
      for (final chip in splitChips(e.chips)) {
        final key = chip.toLowerCase();
        if (_reservedChipKeys.contains(key)) continue;
        // Log polish (Dec 19): source/system tags and category names
        // are not symptoms (Tyson's list showed Workout, Health
        // Connect, Medication Tab and "Symptoms" at the top).
        if (_nonSymptomChipKeys.contains(key)) continue;
        if (_categoryNameKeys.contains(key)) continue;
        firstSeen.putIfAbsent(key, () => chip);
        counts[key] = (counts[key] ?? 0) + 1;
      }
    }
    final out = [
      for (final k in counts.keys) (chip: firstSeen[k]!, count: counts[k]!),
    ];
    out.sort((a, b) => b.count.compareTo(a.count));
    return out;
  }

  /// Category counts for the CURRENT view, using the same scope as
  /// the hourly chart: the selected day in day mode, every entry in
  /// all-time mode. (Native counts the selected day's entries; the
  /// Round 20b all-time view extends that scope to all days, so the
  /// Category Focus rows always agree with the chart above them.)
  Map<String, int> get _frequencyByCategory {
    final out = <String, int>{};
    for (final e in _entries) {
      if (e.timestamp <= 0) continue;
      final dt = DateTime.fromMillisecondsSinceEpoch(e.timestamp);
      if (_allTime || _isOnSelectedDay(dt)) {
        out[e.categoryId] = (out[e.categoryId] ?? 0) + 1;
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        toolbarHeight: 64,
        leadingWidth: 64,
        // Log polish (Dec 19): "Trends" matches the Quick Log button
        // that opens it; round glass header buttons.
        leading: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: LogRoundButton(
            icon: Icons.arrow_back,
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ),
        title: Text(
          'Trends',
          style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.3,
              color: NotelColors.textPrimary),
        ),
        actions: [
          LogRoundButton(
            icon: Icons.list,
            tooltip: 'Most Used Symptoms',
            onPressed: () =>
                setState(() => _showSymptomsDialog = true),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Stack(
        children: [
          _buildBody(),
          if (_showSymptomsDialog) _SymptomsDialog(
            chips: _topChips,
            selected: _selectedSymptom,
            onSelect: (chip) => setState(() {
              _selectedSymptom = chip;
              // Native selectSymptom clears the hour filter.
              _selectedHour = null;
              _showSymptomsDialog = false;
            }),
            onClose: () =>
                setState(() => _showSymptomsDialog = false),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    final timing = _spikeTiming;
    if (_loading) {
      if (timing != null) {
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _SpikeTimingCard(trend: timing),
            const SizedBox(height: 24),
            const SkeletonGroup(child: SkeletonBox(height: 128, radius: 16)),
          ],
        );
      }
      return _buildLoadingSkeleton();
    }
    if (_error != null) {
      final errorPanel = Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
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
                onPressed: () {
                  setState(() {
                    _loading = true;
                    _error = null;
                  });
                  _load();
                  _loadSpikeTiming();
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
      if (timing == null) return errorPanel;
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _SpikeTimingCard(trend: timing),
          const SizedBox(height: 24),
          errorPanel,
        ],
      );
    }

    final totalLogs = _entries.length;
    final filtered = _filteredLogs;
    final symptomLogs = _logsForSymptom;
    // Lazy slivers: long entry lists build on demand instead of the
    // whole column at once (founder scroll-lag report).
    return CustomScrollView(
      slivers: [
        if (timing != null)
          _section(top: 16, child: _SpikeTimingCard(trend: timing)),
        // Log volume card — also the day/all-time view toggle.
        // Interaction rule (Round 20b): if an hour or symptom filter
        // is active, a tap clears the filter only (no mode change);
        // with no filter active, a tap toggles day ↔ all-time mode.
        _section(
          top: 16,
          child: InkWell(
            onTap: () => setState(() {
              if (_selectedHour != null || _selectedSymptom != null) {
                _selectedHour = null;
                _selectedSymptom = null;
              } else {
                _allTime = !_allTime;
                if (!_allTime) {
                  // The all-time hint promises "return to today": the
                  // day view restarts at today, cross-day hour
                  // selection cleared.
                  _dayOffset = 0;
                  _selectedHour = null;
                }
              }
            }),
            borderRadius: BorderRadius.circular(20),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: logCardDecoration(radius: 20),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: NotelColors.primary.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(Icons.trending_up,
                        size: 26, color: NotelColors.primaryText),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_allTime ? 'Log volume · all time' : 'Log volume',
                            style: TextStyle(
                                fontSize: 13,
                                color: NotelColors.textSecondary)),
                        const SizedBox(height: 2),
                        Text('$totalLogs Total Entries',
                            style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                                color: NotelColors.textPrimary)),
                        const SizedBox(height: 2),
                        Text(
                            _selectedHour != null || _selectedSymptom != null
                                ? 'Tap to reset filter'
                                : _allTime
                                    ? 'Showing all time · tap to return to today'
                                    : 'Tap to view all time',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: NotelColors.primaryText)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        if (totalLogs == 0)
          _section(
            child: _emptyState(
              icon: Icons.trending_up,
              title: 'No logs yet',
              body:
                  'Log your first entry from Quick Log, then come back here to see your patterns.',
            ),
          )
        else ...[
          // The day selector has no meaning in all-time mode.
          if (!_allTime) _section(child: _daySelector()),
          _section(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sectionLabel(_selectedHour != null
                    ? 'Logs at ${_formatHour(_selectedHour!)}'
                    : _allTime
                        ? 'Log activity by hour · All time'
                        : 'Log activity by hour'),
                const SizedBox(height: 8),
                _HourlyChart(
                  data: _frequencyByHour,
                  withoutAClockTime: _entriesWithoutAClockTime,
                  selectedHour: _selectedHour,
                  onHourSelected: (h) => setState(() => _selectedHour =
                      _selectedHour == h ? null : h),
                ),
              ],
            ),
          ),
          if (_selectedHour == null)
            _section(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Category Focus',
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: NotelColors.textPrimary)),
                  const SizedBox(height: 12),
                  // Log polish (Dec 19): rows sit in one card.
                  Builder(builder: (context) {
                    final rows = _categoryRows();
                    if (rows.length == 1 && rows.first is! _CategoryProgressRow) {
                      return rows.first;
                    }
                    return Container(
                      decoration: logCardDecoration(radius: 20),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(children: rows),
                    );
                  }),
                ],
              ),
            ),
          if (filtered.isNotEmpty) ...[
            _section(
                bottom: 8, child: _sectionLabel('Entries for this hour')),
            _lazyList(filtered.length, (i) => _entryCard(filtered[i])),
          ],
          if (symptomLogs.isNotEmpty) ...[
            _section(
                bottom: 8,
                child: _sectionLabel("Logs for '${_selectedSymptom!}'")),
            _lazyList(symptomLogs.length, (i) => _entryCard(symptomLogs[i])),
          ],
        ],

        const SliverToBoxAdapter(child: SizedBox(height: 110)),
      ],
    );
  }

  /// Round 36 — initial-load skeleton shaped like the real screen
  /// (volume card, day selector, hourly chart, category rows). The
  /// founder's Round 19c rule: anything that genuinely must load uses
  /// a skeleton shaped like the real content — never a blocking
  /// spinner. Shown only until the first pull lands.
  Widget _buildLoadingSkeleton() {
    return SkeletonGroup(
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Log volume card: icon block + label/total/hint lines.
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: NotelColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: NotelColors.primary.withValues(alpha: 0.18),
                ),
              ),
              child: const Row(
                children: [
                  SkeletonBox(width: 32, height: 32, radius: 8),
                  SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(width: 72, height: 13),
                        SizedBox(height: 6),
                        SkeletonBox(width: 160, height: 20),
                        SizedBox(height: 6),
                        SkeletonBox(width: 120, height: 11),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            // Day selector line.
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                SkeletonBox(width: 24, height: 24, radius: 12),
                SkeletonBox(width: 80, height: 16),
                SkeletonBox(width: 24, height: 24, radius: 12),
              ],
            ),
            const SizedBox(height: 24),
            // Hourly chart card.
            const SkeletonBox(width: 150, height: 12),
            const SizedBox(height: 8),
            const SkeletonBox(height: 220, radius: 16),
            const SizedBox(height: 24),
            // Category Focus rows.
            const SkeletonBox(width: 120, height: 16),
            const SizedBox(height: 12),
            for (var i = 0; i < 3; i++) ...[
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  SkeletonBox(width: 110, height: 14),
                  SkeletonBox(width: 20, height: 14),
                ],
              ),
              const SizedBox(height: 6),
              const SkeletonBox(height: 8, radius: 4),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
  }

  /// One eagerly-built block in the trends scroll view, with the
  /// screen's standard horizontal padding and spacing below it.
  Widget _section({required Widget child, double top = 0, double bottom = 24}) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(16, top, 16, bottom),
      sliver: SliverToBoxAdapter(child: child),
    );
  }

  /// A lazily-built list section: rows are only built as they scroll
  /// into view, each in its own repaint boundary.
  Widget _lazyList(int count, Widget Function(int index) builder,
      {double bottom = 24}) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
      sliver: SliverList.builder(
        itemCount: count,
        itemBuilder: (context, i) => RepaintBoundary(child: builder(i)),
      ),
    );
  }

  Widget _daySelector() {
    final canGoNext = _dayOffset < 0;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        IconButton(
          icon: Icon(Icons.chevron_left,
              color: NotelColors.textPrimary),
          onPressed: () => setState(() {
            _dayOffset -= 1;
            _selectedHour = null;
          }),
          tooltip: 'Previous Day',
        ),
        InkWell(
          onTap: () => setState(() {
            _dayOffset = 0;
            _selectedHour = null;
          }),
          child: SizedBox(
            height: 48,
            child: Center(
              child: Text(_dateLabel(_selectedDate),
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: NotelColors.textPrimary)),
            ),
          ),
        ),
        IconButton(
          icon: Icon(Icons.chevron_right,
              color: canGoNext
                  ? NotelColors.textPrimary
                  : NotelColors.textSecondary.withValues(alpha: 0.5)),
          onPressed: canGoNext
              ? () => setState(() {
                    _dayOffset += 1;
                    _selectedHour = null;
                  })
              : null,
          tooltip: 'Next Day',
        ),
      ],
    );
  }

  List<Widget> _categoryRows() {
    final freq = _frequencyByCategory;
    // Percentages are shares of the scoped entries (the same set the
    // counts come from), so the bars agree with the chart's scope.
    final total = freq.values.fold(0, (a, b) => a + b);
    final rows = <Widget>[];
    // Native iterates the category list (server order) and shows the
    // ones with entries; entries pointing at an unknown category id
    // still get a fallback row after the known ones.
    // Log polish (Dec 19): rows are sorted by count (highest first);
    // known categories still come before unknown-id fallbacks on a tie.
    final knownIds = <String>{};
    final items = <_CategoryProgressRow>[];
    for (final cat in _categories) {
      knownIds.add(cat.id);
      final count = freq[cat.id] ?? 0;
      if (count <= 0) continue;
      items.add(_CategoryProgressRow(
        name: cat.name,
        count: count,
        total: total,
        maxCount: 0,
        color: cat.color,
      ));
    }
    for (final entry in freq.entries) {
      if (entry.value <= 0 || knownIds.contains(entry.key)) continue;
      items.add(_CategoryProgressRow(
        name: resolveTrendsCategoryName(entry.key, _categoryNames),
        count: entry.value,
        total: total,
        maxCount: 0,
        color: _categoryColors[entry.key] ?? NotelColors.primary,
      ));
    }
    final indexed = items.asMap().entries.toList()
      ..sort((a, b) {
        final c = b.value.count.compareTo(a.value.count);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    final maxCount = indexed.isEmpty ? 1 : indexed.first.value.count;
    for (final e in indexed) {
      final r = e.value;
      rows.add(_CategoryProgressRow(
        name: r.name,
        count: r.count,
        total: r.total,
        maxCount: maxCount,
        color: r.color,
        divider: rows.isNotEmpty,
      ));
    }
    if (rows.isEmpty) {
      return [
        _emptyState(
          icon: Icons.category_outlined,
          title: 'No categories yet',
          body: 'Categories with logged entries will show here.',
          compact: true,
        ),
      ];
    }
    return rows;
  }

  Widget _entryCard(TrendsEntry entry) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: widget.onNavigateToEntry == null
            ? null
            : () => widget.onNavigateToEntry!(entry.id),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: logCardDecoration(radius: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (entry.timestamp > 0)
                Text(formatEntryDate(entry.timestamp),
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: NotelColors.primaryText)),
              if (entry.timestamp > 0) const SizedBox(height: 4),
              Text(entry.body,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      height: 1.45,
                      color: NotelColors.textPrimary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String body,
    bool compact = false,
  }) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(compact ? 20 : 32),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.legacyDarkHairlineFaint),
      ),
      child: Column(
        children: [
          Icon(icon,
              size: compact ? 36 : 56,
              color: NotelColors.textSecondary.withValues(alpha: 0.5)),
          SizedBox(height: compact ? 12 : 16),
          Text(title,
              style: TextStyle(
                  fontSize: compact ? 15 : 18,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary),
              textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(body,
              style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: NotelColors.textSecondary),
              textAlign: TextAlign.center),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Text(text.toUpperCase(),
        style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            letterSpacing: 1.4,
            color: NotelColors.textSecondary));
  }
}

/// The label is deliberately the source's actual subset, not a claim
/// about all spikes or about a cause. This card remains useful offline.
class _SpikeTimingCard extends StatelessWidget {
  final SpikeTimingTrend trend;

  const _SpikeTimingCard({required this.trend});

  @override
  Widget build(BuildContext context) {
    final start = trend.repeatedWindowStartHour;
    final String headline;
    final String detail;
    if (start != null) {
      headline = '${_formatHour(start)}–'
          '${_formatHour((start + trend.repeatedWindowHours) % 24)}';
      detail = 'A recorded spike started in this window on '
          '${trend.repeatedWindowDates} different dates.';
    } else if (trend.daysWithTiming == 0) {
      headline = 'Waiting for saved spike times';
      detail = 'No dated spike summary is available in this window yet.';
    } else {
      headline = 'No repeated window shown yet';
      detail = 'A window is shown when retained events occur on at '
          'least three different dates.';
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.primary.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Saved heart-rate spike timing',
            style: TextStyle(fontSize: 13, color: NotelColors.primary)),
          const SizedBox(height: 8),
          Text(headline,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary)),
          const SizedBox(height: 6),
          Text(detail, style: TextStyle(fontSize: 13,
              color: NotelColors.textPrimary)),
          if (trend.repeatedWindows.isNotEmpty &&
              trend.repeatedWindows.first.evidence.isNotEmpty)
            _SpikeEvidenceDisclosure(
              window: trend.repeatedWindows.first,
              primary: true,
            ),
          if (trend.repeatedWindows.length > 1)
            Material(
              color: Colors.transparent,
              child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: Text('Other repeated windows',
                  style: TextStyle(fontSize: 13, color: NotelColors.primaryText)),
              children: [
                for (final window in trend.repeatedWindows.skip(1))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _SpikeEvidenceDisclosure(window: window),
                  ),
              ],
              ),
            ),
          const SizedBox(height: 8),
          Text(trend.cleanReadDays == 0
              ? 'Last 30 days · ${trend.daysWithTiming} dated summaries · '
                  '${trend.retainedEventCount} retained starts'
              : 'Last 30 days · ${trend.cleanReadDays} clean-read dates · '
                  '${trend.cleanReadEventCount} detected starts · '
                  '${trend.daysWithTiming - trend.cleanReadDays} '
                  'retained-only dates · ${trend.retainedEventCount} retained starts',
              style: TextStyle(fontSize: 12,
                  color: NotelColors.textSecondary)),
          const SizedBox(height: 8),
          Text(trend.cleanReadDays == 0
              ? 'Uses up to five highest-peak events per day (≥100 bpm), '
                'in device-local time. Missing events or incomplete coverage '
                'do not tell us whether a spike happened. This describes '
                'recorded timing, not a medical finding or cause.'
              : 'Clean reads include all events detected in that saved read '
                '(≥100 bpm); older summaries retain up to five highest-peak '
                'events per day. Times are device-local. Missing events '
                'do not prove absence of a spike or uninterrupted tracking. '
                'This describes recorded timing, not a medical finding.',
              style: TextStyle(fontSize: 12, height: 1.4,
                  color: NotelColors.textSecondary)),
        ],
      ),
    );
  }
}


/// Positive observations only. Build evidence rows on demand, inline in the
/// owner-scoped Trends card rather than keeping a separate modal route alive.
class _SpikeEvidenceDisclosure extends StatefulWidget {
  final RepeatedSpikeWindow window;
  final bool primary;

  const _SpikeEvidenceDisclosure({
    required this.window,
    this.primary = false,
  });

  @override
  State<_SpikeEvidenceDisclosure> createState() =>
      _SpikeEvidenceDisclosureState();
}

class _SpikeEvidenceDisclosureState extends State<_SpikeEvidenceDisclosure> {
  bool _open = false;

  @override
  void didUpdateWidget(covariant _SpikeEvidenceDisclosure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.window != widget.window) {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final window = widget.window;
    final label = '${_formatHour(window.startHour)}–'
        '${_formatHour((window.startHour + window.hours) % 24)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.primary)
          TextButton.icon(
            onPressed: () => setState(() => _open = !_open),
            icon: Icon(_open ? Icons.expand_less : Icons.expand_more, size: 16),
            label: Text(_open ? 'Hide supporting dates' : 'Supporting dates'),
            style: TextButton.styleFrom(
              foregroundColor: NotelColors.primaryText,
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
          )
        else
          InkWell(
            onTap: window.evidence.isEmpty
                ? null
                : () => setState(() => _open = !_open),
            child: Row(
              children: [
                Expanded(child: Text(label,
                    style: TextStyle(color: NotelColors.textPrimary))),
                Text('${window.dates} dates',
                    style: TextStyle(color: NotelColors.textSecondary)),
                if (window.evidence.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(_open ? Icons.expand_less : Icons.expand_more,
                        size: 16, color: NotelColors.primaryText),
                  ),
              ],
            ),
          ),
        if (_open && window.evidence.isNotEmpty) ...[
          Text(
            'Recorded dates · $label',
            style: TextStyle(fontWeight: FontWeight.w700,
                color: NotelColors.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            'Last 30 days, device-local time. These recorded observations '
            '(≥100 bpm) can be a reference for a healthcare conversation. '
            'Missing events do not establish absence, and saved reads '
            'do not establish continuous tracking.',
            style: TextStyle(fontSize: 12, height: 1.4,
                color: NotelColors.textSecondary),
          ),
          for (final evidence in window.evidence)
            _SpikeEvidenceDateRow(evidence: evidence),
        ],
      ],
    );
  }
}

class _SpikeEvidenceDateRow extends StatelessWidget {
  final SpikeTimingDateEvidence evidence;

  const _SpikeEvidenceDateRow({required this.evidence});

  String _time(BuildContext context, int ms) =>
      MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(ms)),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );

  String _dateTime(BuildContext context, int ms) {
    final date = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${MaterialLocalizations.of(context).formatShortDate(date)} '
        '${_time(context, ms)}';
  }

  @override
  Widget build(BuildContext context) {
    final kind = evidence.fromCleanRead ? 'detected' : 'retained';
    final count = evidence.starts;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(evidence.date,
              style: TextStyle(fontWeight: FontWeight.w700,
                  color: NotelColors.textPrimary)),
          const SizedBox(height: 3),
          Text('$count $kind ${count == 1 ? 'start' : 'starts'} in this window',
              style: TextStyle(color: NotelColors.textPrimary)),
          if (evidence.fromCleanRead) ...[
            Text(
              'Saved local read · through '
              '${_dateTime(context, evidence.readThroughMs!)}',
              style: TextStyle(fontSize: 12,
                  color: NotelColors.textSecondary),
            ),
            Text('Hour buckets only; exact starts and peaks unavailable.',
                style: TextStyle(fontSize: 12,
                    color: NotelColors.textSecondary)),
          ] else ...[
            Text('Retained peak-event summary (subset)',
                style: TextStyle(fontSize: 12,
                    color: NotelColors.textSecondary)),
            for (final event in evidence.retainedEvents)
              Text(
                'Start ${_time(context, event.startMs)} · event peak '
                '${event.peakBpm} bpm',
                style: TextStyle(fontSize: 12,
                    color: NotelColors.textSecondary),
              ),
          ],
        ],
      ),
    );
  }
}

// ── Hourly density chart ────────────────────────────────────────────────────

class _HourlyChart extends StatelessWidget {
  final Map<int, int> data;
  final int? selectedHour;
  final void Function(int hour) onHourSelected;

  /// How many entries were left out for carrying no clock time.
  final int withoutAClockTime;

  const _HourlyChart({
    required this.data,
    required this.selectedHour,
    required this.onHourSelected,
    this.withoutAClockTime = 0,
  });

  /// Log polish (Dec 19): all 24 hours fit the card width (no
  /// sideways scroll), with faint gridlines, brighter bars for the
  /// busiest hours, five axis labels and a one-line peak summary.
  /// Each bar keeps a 48dp-tall tap target and its own semantics.
  @override
  Widget build(BuildContext context) {
    final maxVal = math.max(1, data.values.fold(0, math.max));
    int? peak;
    for (var h = 0; h < 24; h++) {
      final c = data[h] ?? 0;
      if (c > 0 && (peak == null || c > (data[peak] ?? 0))) peak = h;
    }
    const chartH = 140.0;
    final grid = NotelColors.palette.chartGrid;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
      decoration: logCardDecoration(radius: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: chartH,
            child: Stack(
              children: [
                Positioned.fill(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (var i = 0; i < 3; i++)
                        Container(height: 1, color: grid),
                    ],
                  ),
                ),
                Positioned.fill(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (var hour = 0; hour < 24; hour++)
                        Expanded(child: _bar(hour, maxVal, chartH)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final l in const ['12a', '6a', '12p', '6p', '11p'])
                Text(l,
                    style: TextStyle(
                        fontSize: 12, color: NotelColors.textSecondary)),
            ],
          ),
          const SizedBox(height: 10),
          Text.rich(
            TextSpan(
              style: TextStyle(fontSize: 14, color: NotelColors.textSecondary),
              children: selectedHour != null
                  ? [
                      TextSpan(text: '${data[selectedHour] ?? 0} at '),
                      TextSpan(
                          text: _formatHour(selectedHour!),
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: NotelColors.textPrimary)),
                    ]
                  : peak == null
                      ? const [TextSpan(text: 'Nothing logged in this view')]
                      : [
                          const TextSpan(text: 'Most active around '),
                          TextSpan(
                              text: _formatHour(peak),
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: NotelColors.textPrimary)),
                        ],
            ),
          ),
          if (withoutAClockTime > 0) ...[
            const SizedBox(height: 4),
            Text(
              withoutAClockTime == 1
                  ? '1 entry saved without a time is not shown here'
                  : '$withoutAClockTime entries saved without a time are '
                      'not shown here',
              style: TextStyle(fontSize: 12, color: NotelColors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _bar(int hour, int maxVal, double chartH) {
    final count = data[hour] ?? 0;
    final isSelected = selectedHour == hour;
    final ratio = count / maxVal;
    final barH = math.max(3.0, ratio * (chartH - 4));
    final Color color;
    if (isSelected) {
      color = NotelColors.primaryText;
    } else if (selectedHour != null) {
      color = NotelColors.primary.withValues(alpha: count > 0 ? 0.35 : 0.12);
    } else if (count == 0) {
      color = NotelColors.primary.withValues(alpha: 0.12);
    } else {
      color = ratio >= 0.55
          ? NotelColors.primaryText
          : NotelColors.primary.withValues(alpha: 0.45);
    }
    return Semantics(
      button: true,
      label: '${_hourLabel(hour)}, $count logs',
      excludeSemantics: true,
      child: GestureDetector(
        key: ValueKey('trends_hour_$hour'),
        behavior: HitTestBehavior.opaque,
        onTap: () => onHourSelected(hour),
        child: Container(
          alignment: Alignment.bottomCenter,
          padding: const EdgeInsets.symmetric(horizontal: 1.5),
          child: Container(
            height: barH,
            decoration: BoxDecoration(
              color: color,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(4),
                bottom: Radius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _hourLabel(int hour) {
  if (hour == 0) return '12am';
  if (hour < 12) return '${hour}am';
  if (hour == 12) return '12pm';
  return '${hour - 12}pm';
}

String _formatHour(int hour) {
  if (hour == 0) return '12 AM';
  if (hour < 12) return '$hour AM';
  if (hour == 12) return '12 PM';
  return '${hour - 12} PM';
}

// ── Category progress row ───────────────────────────────────────────────────

class _CategoryProgressRow extends StatelessWidget {
  final String name;
  final int count;
  final int total;
  final int maxCount;
  final Color color;
  final bool divider;

  const _CategoryProgressRow({
    required this.name,
    required this.count,
    required this.total,
    required this.maxCount,
    required this.color,
    this.divider = false,
  });

  @override
  Widget build(BuildContext context) {
    // Bars scale to the biggest category so the top row is full.
    final pct = maxCount > 0 ? count / maxCount : 0.0;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: divider
          ? BoxDecoration(
              border: Border(
                  top: BorderSide(color: NotelColors.legacyDarkHairlineFaint)))
          : null,
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration:
                    BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(name,
                    style: TextStyle(
                        fontSize: 15, color: NotelColors.textPrimary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ),
              const SizedBox(width: 8),
              Text('$count',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: NotelColors.textPrimary)),
            ],
          ),
          const SizedBox(height: 8),
          Stack(
            children: [
              Container(
                height: 8,
                decoration: BoxDecoration(
                  color: NotelColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              FractionallySizedBox(
                widthFactor: pct.clamp(0.0, 1.0),
                child: Container(
                  height: 8,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Symptoms dialog ─────────────────────────────────────────────────────────

class _SymptomsDialog extends StatelessWidget {
  final List<({String chip, int count})> chips;
  final String? selected;
  final void Function(String chip) onSelect;
  final VoidCallback onClose;

  const _SymptomsDialog({
    required this.chips,
    required this.selected,
    required this.onSelect,
    required this.onClose,
  });

  /// Log polish (Dec 19): a bottom sheet with a ranked list (number,
  /// name, count, bar) instead of a centred cloud of chips. Header
  /// and Close stay pinned; only the list scrolls (Round 20b rule),
  /// capped at ~80% of the screen.
  @override
  Widget build(BuildContext context) {
    final top = chips.isEmpty ? 1 : chips.first.count;
    return Material(
      color: Colors.black54,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onClose,
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.fromLTRB(
                  20, 10, 20, 16 + MediaQuery.paddingOf(context).bottom),
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.8),
              decoration: BoxDecoration(
                color: NotelColors.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(28)),
                border: Border.all(color: NotelColors.cardBorder),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: NotelColors.legacyDarkDivider,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('Most used symptoms',
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: NotelColors.textPrimary)),
                  const SizedBox(height: 4),
                  Text('All time · tap one to see its logs',
                      style: TextStyle(
                          fontSize: 13, color: NotelColors.textSecondary)),
                  const SizedBox(height: 12),
                  if (chips.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text('No symptoms logged yet.',
                          style: TextStyle(
                              fontSize: 14,
                              color: NotelColors.textSecondary)),
                    )
                  else
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (var i = 0; i < chips.length; i++)
                              _row(i, chips[i], top),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: TextButton(
                      onPressed: onClose,
                      style: TextButton.styleFrom(
                        backgroundColor: NotelColors.surfaceHigh,
                        foregroundColor: NotelColors.textPrimary,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                                color: NotelColors.legacyDarkHairline)),
                      ),
                      child: const Text('Close',
                          style: TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w600)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(int i, ({String chip, int count}) c, int top) {
    final isSel = selected == c.chip;
    return InkWell(
      onTap: () => onSelect(c.chip),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: i == 0
            ? null
            : BoxDecoration(
                border: Border(
                    top: BorderSide(
                        color: NotelColors.legacyDarkHairlineFaint))),
        child: Row(
          children: [
            SizedBox(
              width: 26,
              child: Text('${i + 1}',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: NotelColors.textSecondary)),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(c.chip,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight:
                                    isSel ? FontWeight.w700 : FontWeight.w500,
                                color: NotelColors.textPrimary)),
                      ),
                      Text('${c.count}',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: NotelColors.primaryText)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: (c.count / top).clamp(0.0, 1.0),
                      minHeight: 6,
                      backgroundColor: NotelColors.surfaceHigh,
                      color: NotelColors.primary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Pure parsing helpers (unit-tested) ──────────────────────────────────────

/// Tolerant int parse for sync-pull fields. The server serializes
/// Postgres bigint columns as JSON strings (node-pg int8 default), so
/// ids arrive as `"639"`, not `639`. Accepts num or numeric string;
/// anything else → 0. Never throws.
int parseLooseInt(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? 0;
  return 0;
}

/// Tolerant epoch-millis parse (see [parseLooseInt] for why strings
/// arrive). Also accepts an ISO-8601 string defensively. Never throws.
int parseEpochMs(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) {
    final s = v.trim();
    final n = int.tryParse(s);
    if (n != null) return n;
    final dt = DateTime.tryParse(s);
    if (dt != null) return dt.millisecondsSinceEpoch;
  }
  return 0;
}

/// True unless [v] is a date-only string such as `2026-08-14` or
/// `2026-08-14T00:00` with no time at all — those carry no clock
/// time, and Dart parses them to LOCAL midnight, so counting them
/// by hour would stack them on 12 AM. Epoch millis (num or numeric
/// string) always carry a real instant. Never throws.
bool timestampHasClockTime(dynamic v) {
  if (v is! String) return true;
  final s = v.trim();
  if (s.isEmpty) return true;
  if (int.tryParse(s) != null) return true;
  // An ISO-8601 value with no 'T'/space separator is a bare date.
  final sep = s.contains('T') ? 'T' : (s.contains(' ') ? ' ' : null);
  if (sep == null) return DateTime.tryParse(s) == null;
  final time = s.split(sep)[1];
  // `2026-08-14T00:00:00Z` from a date-only source is still a real
  // instant as far as we can tell, so only an empty time part counts.
  return time.trim().isNotEmpty;
}

/// Sync-pull entries → view rows. Skips malformed rows; never throws.
List<TrendsEntry> parseTrendsEntries(dynamic raw) {
  if (raw is! List) return const [];
  final out = <TrendsEntry>[];
  for (final e in raw) {
    if (e is Map<String, dynamic>) out.add(TrendsEntry.fromJson(e));
  }
  return out;
}

class TrendsCategory {
  final String id;
  final String name;
  final Color color;

  const TrendsCategory(
      {required this.id, required this.name, required this.color});
}

/// Sync-pull categories → id/name/color rows. Never throws.
List<TrendsCategory> parseTrendsCategories(dynamic raw) {
  if (raw is! List) return const [];
  final out = <TrendsCategory>[];
  for (final c in raw) {
    if (c is Map<String, dynamic>) {
      final id = c['id'];
      Color color = NotelColors.primary;
      final hex = '${c['colorHex'] ?? c['color'] ?? ''}';
      if (hex.isNotEmpty) {
        try {
          final v = int.parse(hex.replaceFirst('#', ''), radix: 16);
          color = Color(v | 0xFF000000);
        } catch (_) {}
      }
      out.add(TrendsCategory(
        // Category ids arrive as JSON strings ("1"), and a
        // num-only parse zeroed every one of them, collapsing all
        // categories onto id 0 (Round 36 fix: rows rendered
        // "Category N" with the fallback color). GAP-18: UUID
        // categories carry their id in `clientId` with `id` null.
        id: idStringFromJson(c['clientId'] ?? id),
        name: '${c['name'] ?? 'Category'}',
        color: color,
      ));
    }
  }
  return out;
}

/// Canonical names of the app's built-in default categories (native
/// `DefaultCategories`; the ids are stable across app generations).
/// Trends uses these ONLY as a display fallback when the sync pull
/// carries no row for an entry's category id: this client never
/// originates the defaults as server rows, and a full-list categories
/// replace can drop rows that older entries still reference — without
/// the fallback those entries render as a raw "Category N" (fresh-
/// account audit, Oct 28, 2026). A pulled row — including a user
/// rename — always wins over this table.
const Map<String, String> trendsDefaultCategoryNames = {
  '1': 'Symptoms',
  '2': 'Food & Eating',
  '3': 'Weight & Vitals',
  '4': 'Goals & Habits',
  '5': 'Sleep',
  '6': 'Mood & Energy',
  '7': 'General',
  '8': 'Medication',
};

/// Display name for a Trends category row: pulled name first, then
/// the built-in default name, then the raw-id fallback.
String resolveTrendsCategoryName(String id, Map<String, String> pulledNames) =>
    pulledNames[id] ?? trendsDefaultCategoryNames[id] ?? 'Category $id';

/// Splits an entry's chips field into plain symptom/chip names.
///
/// The field is a JSON-array string (`'["Heart Palpitations"]'`,
/// `'[]'` for none) — native decodes it with
/// `Json.decodeFromString<List<String>>`. Parsing it as plain text
/// leaked raw array syntax onto the screen (`["Medication Tab"]`,
/// and `[]` itself as a bogus top "symptom"). JSON arrays are decoded
/// properly; a legacy plain string falls back to comma/semicolon
/// splitting. Empty arrays and blank names yield nothing. Never throws.
List<String> splitChips(String chips) {
  final trimmed = chips.trim();
  if (trimmed.isEmpty) return const [];
  if (trimmed.startsWith('[')) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is List) {
        return [
          for (final e in decoded)
            if ('$e'.trim().isNotEmpty) '$e'.trim(),
        ];
      }
    } catch (_) {
      // Malformed array syntax is machine-format text — never a chip.
      return const [];
    }
    return const [];
  }
  return trimmed
      .split(RegExp(r'[,;]'))
      .map((c) => c.trim())
      .where((c) => c.isNotEmpty)
      .toList();
}

const _trendMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
];

/// "Today" / "Yesterday" / "Oct 9, 2026" for the day selector.
String _dateLabel(DateTime dt) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final d = DateTime(dt.year, dt.month, dt.day);
  if (d == today) return 'Today';
  if (d == DateTime(today.year, today.month, today.day - 1)) {
    return 'Yesterday';
  }
  return '${_trendMonths[dt.month - 1]} ${dt.day}, ${dt.year}';
}

/// "6:16 PM, Oct 11" like the native entry rows.
String formatEntryDate(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final amPm = dt.hour < 12 ? 'AM' : 'PM';
  final minute = dt.minute.toString().padLeft(2, '0');
  return '$hour12:$minute $amPm, ${_trendMonths[dt.month - 1]} ${dt.day}';
}
