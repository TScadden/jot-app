import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/daily_energy_reference.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';

/// Home mock redesign (Dec 18, 2026) — the pieces of the new Home
/// layout: the "Talk with Bandit…" bar in the header, the three
/// swappable vitals rings, and the small LOGS / BATTERY tiles that
/// sit beside the Today Summary card.
///
/// Everything here is presentation only: values, taps and loads are
/// owned by Home and passed in, so no data path is duplicated.

// ── Bandit bar ──────────────────────────────────────────────────────

/// The header's "Talk with Bandit…" bar. Replaces the old Health
/// Coach entry point: one tap target that opens the coach (Bandit).
/// The mic glyph is part of the same target.
class HomeBanditBar extends StatelessWidget {
  final VoidCallback onTap;

  const HomeBanditBar({super.key, required this.onTap});

  static const double height = 44;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Talk with $kCoachName',
      excludeSemantics: true,
      child: Container(
        height: height,
        decoration: NotelGlass.decoration(
          radius: height / 2,
          lightFallback: BoxDecoration(
            color: NotelColors.surface,
            borderRadius: BorderRadius.circular(height / 2),
            border: Border.all(color: NotelColors.legacyDarkHairline),
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const ValueKey('home_bandit_bar'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(height / 2),
            child: CustomPaint(
              foregroundPainter: NotelGlass.rimPainter(height / 2),
              child: Padding(
                padding: const EdgeInsets.only(left: 8, right: 16),
                child: Row(
                  children: [
                    const CoachMascotAvatar(size: 30),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Talk with $kCoachName...',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color: NotelColors.textSecondary,
                        ),
                      ),
                    ),
                    Icon(Icons.mic_none_rounded,
                        size: 22, color: NotelColors.textSecondary),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Vitals rings ────────────────────────────────────────────────────

/// The default ring metrics, left to right (founder: Calories,
/// Sleep, RHR).
const List<SnapshotMetric> kDefaultHomeRingMetrics = [
  SnapshotMetric.calories,
  SnapshotMetric.sleepHours,
  SnapshotMetric.restingHeartRate,
];

/// The metrics a ring can show: every snapshot metric except Blood
/// Pressure (founder, Dec 18 2026: a two-number reading doesn't fit
/// a ring; it stays in the Weekly Snapshot).
final List<SnapshotMetric> kHomeRingChoices = [
  for (final m in SnapshotMetric.values)
    if (m != SnapshotMetric.bloodPressure) m,
];

/// Parses stored metric keys back into exactly three metrics, falling
/// back to the default for any missing, unknown or no-longer-offered
/// slot (a ring saved as Blood Pressure returns to its default).
List<SnapshotMetric> parseHomeRingMetrics(List<String>? keys) {
  return List<SnapshotMetric>.generate(3, (i) {
    final key = (keys != null && i < keys.length) ? keys[i] : null;
    for (final m in kHomeRingChoices) {
      if (m.stableKey == key) return m;
    }
    return kDefaultHomeRingMetrics[i];
  });
}

/// Short uppercase ring label for a metric.
String homeRingLabel(SnapshotMetric m) => switch (m) {
      SnapshotMetric.calories => 'CALORIES',
      SnapshotMetric.sleepHours => 'SLEEP',
      SnapshotMetric.restingHeartRate => 'RHR',
      SnapshotMetric.hrSpikes => 'HR SPIKES',
      SnapshotMetric.logs => 'LOGS',
      SnapshotMetric.habitCompletion => 'HABITS',
      SnapshotMetric.bloodPressure => 'BP',
      SnapshotMetric.morningScore => 'MORNING',
    };

/// Ring arc color. The three defaults use the mock's purple / blue /
/// green; other metrics use their Weekly Snapshot chart color.
Color homeRingColor(SnapshotMetric m) => switch (m) {
      SnapshotMetric.calories => const Color(0xFF8B6CFF),
      SnapshotMetric.sleepHours => const Color(0xFF5B8DEF),
      SnapshotMetric.restingHeartRate => const Color(0xFF4ADE5A),
      _ => m.chartColor,
    };

/// Visual reference that sets how full a ring is drawn. These are not
/// goals and are never shown as text — the ring is a gauge only.
/// Calories here is ACTIVE calories; the total-energy ring uses
/// [kTypicalDailyTotalEnergyKcal] instead.
double homeRingReference(SnapshotMetric m) => switch (m) {
      SnapshotMetric.calories => 1800,
      SnapshotMetric.sleepHours => 8, // hours
      SnapshotMetric.restingHeartRate => 80,
      SnapshotMetric.hrSpikes => 10,
      SnapshotMetric.logs => 15,
      SnapshotMetric.habitCompletion => 100,
      SnapshotMetric.bloodPressure => 140, // systolic
      SnapshotMetric.morningScore => 5,
    };

/// Today's value for one ring. [value] is in the Weekly Snapshot
/// unit (sleep in hours); [secondary] is diastolic for BP.
class HomeRingValue {
  final double? value;
  final double? secondary;
  const HomeRingValue(this.value, [this.secondary]);
}

String _thousands(int v) {
  final s = v.abs().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return v < 0 ? '-$b' : b.toString();
}

/// The ring's center text: "1,450", "6h 59", "68", "120/80", "85%".
/// A missing value renders '--', as everywhere else in the app.
String homeRingText(SnapshotMetric m, HomeRingValue v) {
  final x = v.value;
  if (x == null) return '--';
  switch (m) {
    case SnapshotMetric.sleepHours:
      final mins = (x * 60).round();
      final h = mins ~/ 60;
      final mm = mins % 60;
      return h > 0 ? '${h}h ${mm.toString().padLeft(2, '0')}' : '${mm}m';
    case SnapshotMetric.habitCompletion:
      return '${x.round()}%';
    case SnapshotMetric.bloodPressure:
      final d = v.secondary;
      return d == null ? '${x.round()}' : '${x.round()}/${d.round()}';
    default:
      return _thousands(x.round());
  }
}

/// The three rings under the header. Calories, Sleep and Logs read
/// Home's live [TodayVitals] unless Android supplies exact Health
/// Connect reads for Calories and RHR. Other metrics use today's
/// Weekly Snapshot point. Tapping a ring opens the metric picker.
class HomeVitalsRings extends StatefulWidget {
  final List<SnapshotMetric> metrics;
  final TodayVitals? vitals;
  final int localHealthRevision;
  final Future<WeeklySnapshotMetricData> Function(SnapshotMetric)? loadData;
  final WeeklySnapshotMetricData? Function(SnapshotMetric)? localData;
  // Android's exact per-day Health Connect records, not chart estimates.
  final Future<int?> Function(SnapshotMetric, String)? readTodayHealth;
  final Future<HomeRingReading> Function(String date)? readTodaySpikes;
  final int? Function(String date)? peekTodaySpikes;
  final HomeRingReading? Function(SnapshotMetric metric, String date)? cachedRing;
  final void Function(SnapshotMetric metric, String date, HomeRingReading reading)?
      saveRing;
  final void Function(int index, SnapshotMetric metric) onMetricChanged;

  /// The whole-day burn the Total cal ring fills toward: the user's
  /// own, worked out from their profile, when Home has it. Null
  /// until it resolves (and for a profile that cannot say), and the
  /// ring then gauges against [kTypicalDailyTotalEnergyKcal], the
  /// average adult's day.
  final double? totalEnergyReference;

  const HomeVitalsRings({
    super.key,
    required this.metrics,
    required this.vitals,
    required this.onMetricChanged,
    this.loadData,
    this.localData,
    this.readTodayHealth,
    this.readTodaySpikes,
    this.peekTodaySpikes,
    this.cachedRing,
    this.saveRing,
    this.totalEnergyReference,
    this.localHealthRevision = 0,
  });

  @override
  State<HomeVitalsRings> createState() => _HomeVitalsRingsState();
}

class _HomeVitalsRingsState extends State<HomeVitalsRings>
    with WidgetsBindingObserver {
  final Map<SnapshotMetric, ({String date, HomeRingValue value})>
      _snapshotToday = {};
  final Map<SnapshotMetric, ({String date, HomeRingReading reading})>
      _exactToday = {};
  final Set<SnapshotMetric> _reloadAfterFlight = {};
  final _exactReads = <SnapshotMetric, ({Timer deadline, Completer<HomeRingReading> result})>{};

  bool _usesExactHealth(SnapshotMetric m) => widget.readTodayHealth != null &&
      (m == SnapshotMetric.calories || m == SnapshotMetric.restingHeartRate);

  bool _usesDirectSpikes(SnapshotMetric m) =>
      m == SnapshotMetric.hrSpikes && widget.readTodaySpikes != null;

  HomeRingReading? _readingFor(SnapshotMetric m, String date) {
    final local = _exactToday[m];
    return local != null && local.date == date
        ? local.reading
        : widget.cachedRing?.call(m, date);
  }

  String get _todayDate => DateUtils.dateOnly(DateTime.now())
      .toIso8601String()
      .split('T')
      .first;
  /// Metrics with a load in flight. A metric is re-read whenever it
  /// joins the rings and whenever Home hands over a new [TodayVitals]
  /// (Home replaces it on every refresh: Health Connect reconnect,
  /// check-in, resume), so an empty first read or a stale value never
  /// sticks while Home stays mounted.
  final Set<SnapshotMetric> _inFlight = {};

  static bool _fromVitals(SnapshotMetric m) =>
      m == SnapshotMetric.calories ||
      m == SnapshotMetric.sleepHours ||
      m == SnapshotMetric.logs;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reload(widget.metrics);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // At midnight the old date stops painting immediately.
      setState(() {});
      _reload(widget.metrics.where((m) =>
          _usesExactHealth(m) || _usesDirectSpikes(m)));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final request in _exactReads.values) {
      request.deadline.cancel();
      if (!request.result.isCompleted) request.result.complete((value: null, canonical: false));
    }
    _exactReads.clear();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant HomeVitalsRings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localHealthRevision != widget.localHealthRevision &&
        widget.metrics.contains(SnapshotMetric.sleepHours) &&
        _vitalsValue(SnapshotMetric.sleepHours) == null &&
        _snapshotToday[SnapshotMetric.sleepHours]?.value.value == null) {
      try {
        final value = _todayOf(widget.localData?.call(SnapshotMetric.sleepHours));
        if (value?.value != null) {
          _snapshotToday[SnapshotMetric.sleepHours] =
              (date: _todayDate, value: value!);
        }
      } catch (_) {
        // A late store read must not break rendering or trigger another query.
      }
    }
    // Not loadData: Home passes a fresh closure on every build.
    if (!identical(oldWidget.vitals, widget.vitals)) {
      _reload(widget.metrics);
    } else {
      final historyChanged =
          oldWidget.localHealthRevision != widget.localHealthRevision;
      _reload(widget.metrics.where((m) =>
          !oldWidget.metrics.contains(m) ||
          (historyChanged && _usesDirectSpikes(m))));
    }
  }

  void _reload(Iterable<SnapshotMetric> metrics) {
    for (final m in metrics.toSet()) {
      // Home's live vitals already cover this ring: no snapshot read.
      if (_vitalsValue(m) != null) continue;
      if (!_inFlight.add(m)) {
        if (_usesExactHealth(m) || _usesDirectSpikes(m)) {
          _reloadAfterFlight.add(m);
        }
        continue;
      }
      final load = _usesExactHealth(m) || _usesDirectSpikes(m)
          ? _loadDirect(m)
          : _load(m);
      unawaited(load.whenComplete(() {
        _inFlight.remove(m);
        if (_reloadAfterFlight.remove(m) && mounted &&
            widget.metrics.contains(m)) {
          _reload([m]);
        }
      }));
    }
  }

  Future<void> _loadDirect(SnapshotMetric m) async {
    final date = _todayDate;
    final reader = widget.readTodayHealth;
    final spikes = widget.readTodaySpikes;
    final save = widget.saveRing;
    final directSpikes = _usesDirectSpikes(m);
    final result = Completer<HomeRingReading>();
    final deadline = Timer(HealthConnectService.readTimeout, () {
      result.completeError(TimeoutException('Home health read expired'));
    });
    _exactReads[m] = (deadline: deadline, result: result);
    unawaited(Future<HomeRingReading>.sync(() async {
      if (directSpikes) return spikes!(date);
      final value = await reader!(m, date);
      return (value: value != null && value > 0 ? value : null, canonical: true);
    }).then<void>((value) {
      if (!result.isCompleted) result.complete(value);
    }, onError: (Object error, StackTrace stack) {
      if (!result.isCompleted) result.completeError(error, stack);
    }));
    try {
      var reading = await result.future;
      if (!mounted || date != _todayDate || !widget.metrics.contains(m)) return;
      if (directSpikes && !(reading.canonical && reading.value == null)) {
        final heart = widget.peekTodaySpikes?.call(date);
        if (heart != null) reading = (value: heart, canonical: true);
      }
      final previous = _readingFor(m, date);
      if (!reading.canonical &&
          (reading.value == null ||
              (previous?.canonical == true && previous?.value != null))) {
        return;
      }
      setState(() => _exactToday[m] = (date: date, reading: reading));
      save?.call(m, date, reading);
    } catch (_) {
      // A transient failure doesn't erase a last-confirmed same-day value.
    } finally {
      deadline.cancel();
      _exactReads.remove(m);
    }
  }

  HomeRingValue? _todayOf(WeeklySnapshotMetricData? d) {
    if (d == null || !d.isAvailable || d.points.isEmpty) return null;
    final p = d.points.last; // points run oldest → today
    if (p.dateStr != _todayDate) return null;
    return HomeRingValue(p.value, p.secondaryValue);
  }

  Future<void> _load(SnapshotMetric m) async {
    final date = _todayDate;
    WeeklySnapshotMetricData? local;
    try {
      local = widget.localData?.call(m);
    } catch (_) {}
    final fromLocal = _todayOf(local);
    if (fromLocal?.value != null && mounted &&
        _snapshotToday[m]?.date != date) {
      setState(() => _snapshotToday[m] = (date: date, value: fromLocal!));
    }
    final loader = widget.loadData;
    if (loader == null) return;
    final revision = widget.localHealthRevision;
    try {
      final fresh = _todayOf(await loader(m));
      if (!mounted || date != _todayDate) return;
      // An older empty read must not clear sleep filled by the newer capture.
      if (m == SnapshotMetric.sleepHours &&
          widget.localHealthRevision != revision &&
          (fresh == null || fresh.value == null)) {
        return;
      }
      if (fresh != null && fresh.value != null) {
        setState(() => _snapshotToday[m] = (date: date, value: fresh));
      } else if (_snapshotToday.containsKey(m)) {
        // A load that succeeded with nothing for today (permission
        // revoked, data deleted) clears the ring back to '--'.
        setState(() => _snapshotToday.remove(m));
      }
    } catch (_) {
      // Quiet: the ring keeps its last value or '--'.
    }
  }

  /// The ring's value from Home's live [TodayVitals], or null when
  /// vitals don't cover it (then the snapshot loaders do).
  HomeRingValue? _vitalsValue(SnapshotMetric m) {
    final v = widget.vitals;
    if (_usesExactHealth(m) || !_fromVitals(m) || v == null) return null;
    switch (m) {
      case SnapshotMetric.calories:
        final c = v.activeCalories;
        return c == null ? null : HomeRingValue(c.toDouble());
      case SnapshotMetric.sleepHours:
        final s = v.sleepMinutes;
        return s == null ? null : HomeRingValue(s / 60.0);
      case SnapshotMetric.logs:
        return v.logCountKnown ? HomeRingValue(v.logCountToday.toDouble()) : null;
      default:
        return null;
    }
  }

  HomeRingValue _valueFor(SnapshotMetric m) {
    final date = _todayDate;
    if (_usesExactHealth(m) || _usesDirectSpikes(m)) {
      final reading = _readingFor(m, date);
      if (_usesDirectSpikes(m) &&
          !(reading?.canonical == true && reading?.value == null)) {
        final heart = widget.peekTodaySpikes?.call(date);
        if (heart != null) return HomeRingValue(heart.toDouble());
      }
      return HomeRingValue(reading?.value?.toDouble());
    }
    final snapshot = _snapshotToday[m];
    return _vitalsValue(m) ??
        (snapshot?.date == date ? snapshot!.value : const HomeRingValue(null));
  }

  String _metricName(SnapshotMetric m) {
    if (m != SnapshotMetric.calories) return m.displayName;
    if (_usesExactHealth(m)) return 'Total Calories Burned';
    // Legacy test/demo rings may still hold the explicitly active
    // TodayVitals field. Never relabel that number as a total.
    return _vitalsValue(m) != null ? 'Active Calories' : m.displayName;
  }

  Future<void> _pick(int index) async {
    final current = widget.metrics[index];
    final chosen = await showModalBottomSheet<SnapshotMetric>(
      context: context,
      backgroundColor: NotelColors.surface,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'Show in this ring',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: NotelColors.textPrimary,
                  ),
                ),
              ),
              for (final m in kHomeRingChoices)
                ListTile(
                  key: ValueKey('home_ring_option_${m.stableKey}'),
                  leading: Icon(Icons.circle, size: 12, color: homeRingColor(m)),
                  title: Text(_metricName(m),
                      style: TextStyle(color: NotelColors.textPrimary)),
                  trailing: m == current
                      ? Icon(Icons.check, color: NotelColors.primaryText)
                      : null,
                  onTap: () => Navigator.of(ctx).pop(m),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen != null && chosen != current) {
      widget.onMetricChanged(index, chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          for (var i = 0; i < widget.metrics.length; i++)
            Expanded(
              child: _Ring(
                key: ValueKey('home_ring_$i'),
                metric: widget.metrics[i],
                metricName: _metricName(widget.metrics[i]),
                totalEnergy: widget.metrics[i] == SnapshotMetric.calories &&
                    _usesExactHealth(widget.metrics[i]),
                value: _valueFor(widget.metrics[i]),
                totalEnergyReference: widget.totalEnergyReference,
                onTap: () => unawaited(_pick(i)),
              ),
            ),
        ],
      ),
    );
  }
}

class _Ring extends StatelessWidget {
  final SnapshotMetric metric;
  final String metricName;
  final bool totalEnergy;
  final HomeRingValue value;
  final double? totalEnergyReference;
  final VoidCallback onTap;

  const _Ring({
    super.key,
    required this.metric,
    required this.metricName,
    required this.totalEnergy,
    required this.value,
    required this.totalEnergyReference,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final text = homeRingText(metric, value);
    final label = totalEnergy ? 'TOTAL CAL' : homeRingLabel(metric);
    final x = value.value;
    final semanticsValue = totalEnergy
        ? x == null
            ? 'No total available today'
            : '$text kilocalories today'
        : text;
    return Semantics(
      button: true,
      label: '$metricName, $semanticsValue. Tap to change',
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, c) {
                  final size = math.min(c.maxWidth * 0.82, 124.0);
                  final reading = Center(
                    child: Padding(
                      padding: EdgeInsets.all(size * 0.16),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          text,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: NotelColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  );
                  // With no total to show, the ring stays a bare
                  // outline rather than an empty gauge.
                  if (totalEnergy && x == null) {
                    return SizedBox(
                      width: size,
                      height: size,
                      child: DecoratedBox(
                        key: const ValueKey('home_total_calorie_outline'),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            width: 1.5,
                            color: NotelColors.textSecondary
                                .withValues(alpha: 0.25),
                          ),
                        ),
                        child: reading,
                      ),
                    );
                  }
                  // Health Connect supplies the total but not the user's
                  // Google Health goal, so the total-energy ring gauges
                  // against a typical adult's whole-day burn.
                  final reference = totalEnergy
                      ? (totalEnergyReference ??
                          kTypicalDailyTotalEnergyKcal)
                      : homeRingReference(metric);
                  return SizedBox(
                    width: size,
                    height: size,
                    child: CustomPaint(
                      key: totalEnergy
                          ? const ValueKey('home_total_calorie_ring')
                          : null,
                      painter: _RingPainter(
                        fraction: x == null
                          ? 0.0
                          : (x / reference).clamp(0.0, 1.0),
                        color: homeRingColor(metric),
                        stroke: size * 0.085,
                      ),
                      child: reading,
                    ),
                  );
                },
              ),
              const SizedBox(height: 10),
              Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double fraction;
  final Color color;
  final double stroke;

  _RingPainter({
    required this.fraction,
    required this.color,
    required this.stroke,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = rect.deflate(stroke / 2);
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = color.withValues(alpha: 0.22);
    canvas.drawArc(r, 0, math.pi * 2, false, track);
    if (fraction <= 0) return;
    final sweep = math.pi * 2 * fraction;
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.max(sweep, 0.01),
        colors: [color.withValues(alpha: 0.75), color],
        transform: const GradientRotation(-math.pi / 2),
      ).createShader(rect);
    canvas.drawArc(r, -math.pi / 2, sweep, false, arc);
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) =>
      old.fraction != fraction || old.color != color || old.stroke != stroke;
}

// ── Small tiles (LOGS / BATTERY) ────────────────────────────────────

/// A small tile beside the Today Summary card: tinted icon square,
/// an uppercase label, and one or two value lines.
class HomeMiniTile extends StatelessWidget {
  final Widget icon;
  final Color tint;
  final String label;
  final String? value;
  final String detail;
  final VoidCallback? onTap;
  final String semanticsLabel;

  const HomeMiniTile({
    super.key,
    required this.icon,
    required this.tint,
    required this.label,
    required this.detail,
    required this.semanticsLabel,
    this.value,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: onTap != null,
      label: semanticsLabel,
      excludeSemantics: true,
      child: Container(
        decoration: NotelGlass.decoration(
          radius: 18,
          lightFallback: BoxDecoration(
            color: NotelColors.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: NotelColors.legacyDarkDivider),
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(18),
            child: CustomPaint(
              foregroundPainter: NotelGlass.rimPainter(18),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: tint.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      alignment: Alignment.center,
                      child: icon,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.6,
                              color: NotelColors.textSecondary,
                            ),
                          ),
                          if (value != null)
                            Text(
                              value!,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 15,
                                height: 1.1,
                                fontWeight: FontWeight.w700,
                                color: NotelColors.textPrimary,
                              ),
                            ),
                          Text(
                            detail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.2,
                              color: value == null
                                  ? NotelColors.textPrimary
                                  : NotelColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The BATTERY tile's detail line for the energy battery state —
/// "50% battery", "Learning · Day 3 of 7", "Starts after check-in",
/// "Over budget", "No data yet".
String homeBatteryDetail(BatteryStackState? s) {
  if (s == null) return 'No data yet';
  return switch (s.mode) {
    BatteryStackMode.active when s.isOver => 'Over budget',
    BatteryStackMode.active => '${s.remainingPercent!.round()}% battery',
    BatteryStackMode.learning =>
      s.historyStatus ?? 'Learning · Day ${(s.validDays ?? 0) + 1}',
    BatteryStackMode.preStart => 'Starts with your day',
    BatteryStackMode.noData => s.historyStatus ?? 'No data yet',
  };
}

/// A small horizontal battery glyph for the BATTERY tile, filled to
/// the energy battery's remaining percent in its band color.
class HomeBatteryGlyph extends StatelessWidget {
  final BatteryStackState? state;
  const HomeBatteryGlyph({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final s = state;
    final active = s != null && s.mode == BatteryStackMode.active;
    final remaining = active ? (s.remainingPercent ?? 0) : 0.0;
    final fill = active && !s.isOver ? (remaining / 100).clamp(0.0, 1.0) : 0.0;
    final color = active
        ? EnergyBatteryColors.bandColorFor(remaining)
        : NotelColors.textSecondary;
    return CustomPaint(
      size: const Size(26, 14),
      painter: _BatteryPainter(fill: fill, color: color),
    );
  }
}

class _BatteryPainter extends CustomPainter {
  final double fill;
  final Color color;
  _BatteryPainter({required this.fill, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final body = RRect.fromLTRBR(
        0, 0, size.width - 3, size.height, const Radius.circular(3));
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = color,
    );
    canvas.drawRRect(
      RRect.fromLTRBR(size.width - 2.5, size.height * 0.3, size.width,
          size.height * 0.7, const Radius.circular(1)),
      Paint()..color = color,
    );
    if (fill > 0) {
      final inner = body.deflate(2.6);
      canvas.drawRRect(
        RRect.fromLTRBR(inner.left, inner.top,
            inner.left + inner.width * fill, inner.bottom,
            const Radius.circular(1.5)),
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BatteryPainter old) =>
      old.fill != fill || old.color != color;
}
