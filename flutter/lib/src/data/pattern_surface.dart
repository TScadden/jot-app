/// Patterns surface (patterns-surface package, Dec 2026) — the
/// outcome-tab rows and the "hard days" lead card.
///
/// Same question shape as the correlation engine, widened from the
/// engine's fixed Daily Score registry to four outcomes: on days a
/// factor was present, what did the outcome average (or how often
/// did it occur) — and on assessable days it was absent? Grouped
/// averages and counts only: no coefficient, no delta, no percent,
/// no searched parameter. Every derivation, the floor, the window
/// and the stats helper are the engine's own (correlation_engine
/// .dart); this file adds the factor × outcome matrix and the
/// hard-days tally, nothing else.
///
/// Pure and synchronous: the background refresher computes, the
/// screen only reads the cached snapshot (spec §6 — never compute
/// on open).
library;

import 'correlation_engine.dart';
import 'health_data.dart' show HabitDto;
import 'quick_log_models.dart';
import 'today_summary.dart' show medTakenFromEntries;

/// Ship marker + snapshot schema id (ACCEPTANCE: anchored to
/// executed code — every computed snapshot carries it, and the
/// surface keys its tab host with it).
const String patternSurfaceSchema = 'patterns_surface_v1';

/// Hard day: a Daily Ranking at or below this (the engine's F4 split,
/// `value <= 2` — no new cut point).
const int patternSurfaceHardDayMaxFeeling = 2;

/// Lead card shows at most this many shared factors.
const int patternSurfaceLeadCardMaxFactors = 3;

enum PatternOutcome { feeling, sleep, spikes, symptoms }

/// Declaration order IS the fixed display order of rows.
enum PatternFactorKind {
  sleepShort,
  spikeDay,
  flare,
  migraine,
  symptom,
  medication,
  habit,
}

/// One averaged/incidence comparison row. For averaged outcomes
/// [meanWith]/[meanWithout] are set (sleep in minutes); for the
/// symptoms incidence outcome [xWith]/[xWithout] are the counts of
/// days with a symptom logged among [nWith]/[nWithout].
class PatternRow {
  final String factorId;
  final PatternFactorKind kind;
  final String name;
  final int nWith;
  final int nWithout;
  final double? meanWith;
  final double? meanWithout;
  final int? xWith;
  final int? xWithout;

  const PatternRow({
    required this.factorId,
    required this.kind,
    required this.name,
    required this.nWith,
    required this.nWithout,
    this.meanWith,
    this.meanWithout,
    this.xWith,
    this.xWithout,
  });

  int get daysCompared => nWith + nWithout;

  Map<String, dynamic> toJson() => {
    'id': factorId,
    'kind': kind.name,
    'name': name,
    'nWith': nWith,
    'nWithout': nWithout,
    if (meanWith != null) 'meanWith': meanWith,
    if (meanWithout != null) 'meanWithout': meanWithout,
    if (xWith != null) 'xWith': xWith,
    if (xWithout != null) 'xWithout': xWithout,
  };

  static PatternRow? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final kind = _kindByName(raw['kind']);
    if (kind == null) return null;
    double? d(dynamic v) => v is num ? v.toDouble() : null;
    int? i(dynamic v) => v is num ? v.toInt() : null;
    return PatternRow(
      factorId: '${raw['id'] ?? ''}',
      kind: kind,
      name: '${raw['name'] ?? ''}',
      nWith: i(raw['nWith']) ?? 0,
      nWithout: i(raw['nWithout']) ?? 0,
      meanWith: d(raw['meanWith']),
      meanWithout: d(raw['meanWithout']),
      xWith: i(raw['xWith']),
      xWithout: i(raw['xWithout']),
    );
  }
}

/// One factor on the hard-days card: present on [hardWith] of the
/// [hardAssessable] hard days it could be judged on, and on
/// [otherWith] of [otherAssessable] other days.
class HardDayFactor {
  final String factorId;
  final PatternFactorKind kind;
  final String name;
  final int hardWith;
  final int hardAssessable;
  final int otherWith;
  final int otherAssessable;

  const HardDayFactor({
    required this.factorId,
    required this.kind,
    required this.name,
    required this.hardWith,
    required this.hardAssessable,
    required this.otherWith,
    required this.otherAssessable,
  });

  Map<String, dynamic> toJson() => {
    'id': factorId,
    'kind': kind.name,
    'name': name,
    'hardWith': hardWith,
    'hardAssessable': hardAssessable,
    'otherWith': otherWith,
    'otherAssessable': otherAssessable,
  };

  static HardDayFactor? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final kind = _kindByName(raw['kind']);
    if (kind == null) return null;
    int i(dynamic v) => v is num ? v.toInt() : 0;
    return HardDayFactor(
      factorId: '${raw['id'] ?? ''}',
      kind: kind,
      name: '${raw['name'] ?? ''}',
      hardWith: i(raw['hardWith']),
      hardAssessable: i(raw['hardAssessable']),
      otherWith: i(raw['otherWith']),
      otherAssessable: i(raw['otherAssessable']),
    );
  }
}

class HardDaysCard {
  /// Whether hard/other day counts pass [meetsCorrelationFloor].
  /// When false, [factors] is always empty.
  final bool meetsFloor;
  final int hardDays;
  final int otherDays;
  final List<HardDayFactor> factors;

  const HardDaysCard({
    required this.meetsFloor,
    required this.hardDays,
    required this.otherDays,
    this.factors = const [],
  });

  Map<String, dynamic> toJson() => {
    'meetsFloor': meetsFloor,
    'hardDays': hardDays,
    'otherDays': otherDays,
    'factors': [for (final f in factors) f.toJson()],
  };

  static HardDaysCard fromJson(dynamic raw) {
    if (raw is! Map) {
      return const HardDaysCard(meetsFloor: false, hardDays: 0, otherDays: 0);
    }
    final list = raw['factors'];
    return HardDaysCard(
      meetsFloor: raw['meetsFloor'] == true,
      hardDays: (raw['hardDays'] as num?)?.toInt() ?? 0,
      otherDays: (raw['otherDays'] as num?)?.toInt() ?? 0,
      factors: [
        if (list is List)
          for (final f in list) ?HardDayFactor.fromJson(f),
      ],
    );
  }
}

class PatternSurfaceSnapshot {
  final String schema;
  final String windowStart;
  final String throughDate;
  final int computedAtMs;
  final Map<PatternOutcome, List<PatternRow>> rows;
  final HardDaysCard hardDays;

  const PatternSurfaceSnapshot({
    this.schema = patternSurfaceSchema,
    required this.windowStart,
    required this.throughDate,
    required this.computedAtMs,
    required this.rows,
    required this.hardDays,
  });

  List<PatternRow> rowsFor(PatternOutcome o) => rows[o] ?? const [];

  Map<String, dynamic> toJson() => {
    'schema': schema,
    'windowStart': windowStart,
    'throughDate': throughDate,
    'computedAtMs': computedAtMs,
    'rows': {
      for (final o in PatternOutcome.values)
        o.name: [for (final r in rowsFor(o)) r.toJson()],
    },
    'hardDays': hardDays.toJson(),
  };

  /// Null for anything that is not a snapshot of this schema (a
  /// future/foreign blob is dropped, never half-read).
  static PatternSurfaceSnapshot? fromJson(dynamic raw) {
    if (raw is! Map || raw['schema'] != patternSurfaceSchema) return null;
    final rowsRaw = raw['rows'];
    return PatternSurfaceSnapshot(
      windowStart: '${raw['windowStart'] ?? ''}',
      throughDate: '${raw['throughDate'] ?? ''}',
      computedAtMs: (raw['computedAtMs'] as num?)?.toInt() ?? 0,
      rows: {
        for (final o in PatternOutcome.values)
          o: [
            if (rowsRaw is Map && rowsRaw[o.name] is List)
              for (final r in rowsRaw[o.name] as List) ?PatternRow.fromJson(r),
          ],
      },
      hardDays: HardDaysCard.fromJson(raw['hardDays']),
    );
  }
}

PatternFactorKind? _kindByName(dynamic name) {
  for (final k in PatternFactorKind.values) {
    if (k.name == name) return k;
  }
  return null;
}

// ── Factors ────────────────────────────────────────────────────────

/// A factor: per day, true (present), false (assessable, absent) or
/// null (not assessable — never counted on either side).
class _Factor {
  final String id;
  final PatternFactorKind kind;
  final String name;
  final bool? Function(String day) at;

  _Factor(this.id, this.kind, this.name, this.at);
}

/// Which outcome tabs a factor kind may appear on (ACCEPTANCE:
/// outcome-contaminating factors excluded).
bool patternFactorAllowedFor(PatternFactorKind kind, PatternOutcome o) =>
    switch (o) {
      PatternOutcome.feeling => true,
      PatternOutcome.sleep => kind != PatternFactorKind.sleepShort,
      PatternOutcome.spikes => kind != PatternFactorKind.spikeDay,
      PatternOutcome.symptoms =>
        kind != PatternFactorKind.flare &&
            kind != PatternFactorKind.migraine &&
            kind != PatternFactorKind.symptom,
    };

String? _habitStartDay(HabitDto h) {
  final created = h.createdAt;
  if (created != null) {
    final local = created.toLocal();
    return formatDayKey(DateTime(local.year, local.month, local.day));
  }
  String? first;
  for (final l in h.logs) {
    if (parseDayKey(l) == null) continue;
    if (first == null || l.compareTo(first) < 0) first = l;
  }
  return first;
}

// ── Compute ────────────────────────────────────────────────────────

/// Computes the surface snapshot from the engine's inputs plus the
/// user's habits. Pure; never throws on well-formed inputs.
PatternSurfaceSnapshot computePatternSurface(
  CorrelationInputs inputs, {
  List<HabitDto> habits = const [],
  required int computedAtMs,
}) {
  final feeling = deriveFeelingByDay(inputs.entries, inputs.categories);
  final sleep = buildSleepMap(inputs.biometrics);
  final flareDays = deriveFlareDays(inputs.entries, inputs.categories);
  final migraineDays = deriveMigraineDays(inputs.entries);
  final symptomsId = resolveCorrelationCategoryId(
    inputs.categories,
    name: 'Symptoms',
    fallbackId: 1,
  );
  final medCategoryId = resolveCorrelationCategoryId(
    inputs.categories,
    name: 'Medication',
    fallbackId: 8,
  );

  // Logging days (any Quick Log entry), entries per day, symptom
  // days and per-chip symptom days — all on the energy-day label.
  final entriesByDay = <String, List<QuickLogEntry>>{};
  final symptomDays = <String>{};
  final chipDays = <String, Set<String>>{};
  for (final e in inputs.entries) {
    final day = energyDayLabel(e.timestamp);
    (entriesByDay[day] ??= []).add(e);
    if (symptomsId != null && e.categoryId == symptomsId) {
      symptomDays.add(day);
      for (final chip in parseCorrelationChips(e.chips)) {
        if (chip == 'Flare Day') continue;
        (chipDays[chip] ??= <String>{}).add(day);
      }
    }
  }
  final loggingDays = entriesByDay.keys.toSet();

  // Window: the engine's trailing 90 days ending at the latest day
  // across the series this surface reads.
  String? latest;
  for (final d in [...inputs.biometrics.keys, ...loggingDays]) {
    if (parseDayKey(d) == null) continue;
    if (latest == null || d.compareTo(latest) > 0) latest = d;
  }
  final through = latest ?? inputs.nowDayKey;
  final windowStart = addDaysToDayKey(through, -(correlationWindowDays - 1));
  final windowDays = <String>[
    for (var i = 0; i < correlationWindowDays; i++)
      addDaysToDayKey(windowStart, i),
  ];

  bool? onLoggingDay(String day, bool present) =>
      loggingDays.contains(day) ? present : null;

  final factors = <_Factor>[
    _Factor('sleep_short', PatternFactorKind.sleepShort, '', (day) {
      final prior = sleep[addDaysToDayKey(day, -1)];
      return prior == null ? null : prior < correlationF1aThresholdMinutes;
    }),
    _Factor('spike_day', PatternFactorKind.spikeDay, '', (day) {
      final c = inputs.biometrics[day]?.spikeCount;
      return c == null ? null : c >= 1;
    }),
    _Factor(
      'flare',
      PatternFactorKind.flare,
      '',
      (day) => onLoggingDay(day, flareDays.contains(day)),
    ),
    _Factor(
      'migraine',
      PatternFactorKind.migraine,
      '',
      (day) => onLoggingDay(day, migraineDays.contains(day)),
    ),
    for (final chip
        in (chipDays.keys.toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()))))
      _Factor(
        'symptom:$chip',
        PatternFactorKind.symptom,
        chip,
        (day) => onLoggingDay(day, chipDays[chip]!.contains(day)),
      ),
    if (medCategoryId != null)
      for (final name in ({
        for (final m in inputs.medications)
          if (m.name.trim().isNotEmpty) m.name.trim(),
      }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()))))
        _Factor(
          'med:$name',
          PatternFactorKind.medication,
          name,
          (day) => onLoggingDay(
            day,
            medTakenFromEntries(
              medName: name,
              todayEntries: entriesByDay[day] ?? const [],
              medicationCategoryId: medCategoryId,
            ),
          ),
        ),
    for (final h in ([
      ...habits,
    ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()))))
      if (h.id.isNotEmpty && h.title.trim().isNotEmpty)
        () {
          final start = _habitStartDay(h);
          final logs = h.logs.toSet();
          return _Factor(
            'habit:${h.id}',
            PatternFactorKind.habit,
            h.title.trim(),
            (day) => start == null || day.compareTo(start) < 0
                ? null
                : logs.contains(day),
          );
        }(),
  ];

  double? outcomeAt(PatternOutcome o, String day) => switch (o) {
    PatternOutcome.feeling => feeling[day]?.toDouble(),
    PatternOutcome.sleep => sleep[day]?.toDouble(),
    PatternOutcome.spikes => inputs.biometrics[day]?.spikeCount?.toDouble(),
    PatternOutcome.symptoms =>
      loggingDays.contains(day) ? (symptomDays.contains(day) ? 1 : 0) : null,
  };

  final rows = <PatternOutcome, List<PatternRow>>{};
  for (final o in PatternOutcome.values) {
    final list = <PatternRow>[];
    for (final f in factors) {
      if (!patternFactorAllowedFor(f.kind, o)) continue;
      final withV = <double>[];
      final withoutV = <double>[];
      for (final day in windowDays) {
        final present = f.at(day);
        if (present == null) continue;
        final v = outcomeAt(o, day);
        if (v == null) continue;
        (present ? withV : withoutV).add(v);
      }
      if (!meetsCorrelationFloor(withV.length, withoutV.length)) continue;
      if (o == PatternOutcome.symptoms) {
        list.add(
          PatternRow(
            factorId: f.id,
            kind: f.kind,
            name: f.name,
            nWith: withV.length,
            nWithout: withoutV.length,
            xWith: withV.where((v) => v > 0).length,
            xWithout: withoutV.where((v) => v > 0).length,
          ),
        );
      } else {
        list.add(
          PatternRow(
            factorId: f.id,
            kind: f.kind,
            name: f.name,
            nWith: withV.length,
            nWithout: withoutV.length,
            meanWith: groupStats(withV).mean,
            meanWithout: groupStats(withoutV).mean,
          ),
        );
      }
    }
    rows[o] = list;
  }

  return PatternSurfaceSnapshot(
    windowStart: windowStart,
    throughDate: through,
    computedAtMs: computedAtMs,
    rows: rows,
    hardDays: _hardDays(windowDays, feeling, factors),
  );
}

HardDaysCard _hardDays(
  List<String> windowDays,
  Map<String, int> feeling,
  List<_Factor> factors,
) {
  final hard = <String>[];
  final other = <String>[];
  for (final day in windowDays) {
    final f = feeling[day];
    if (f == null) continue;
    (f <= patternSurfaceHardDayMaxFeeling ? hard : other).add(day);
  }
  if (!meetsCorrelationFloor(hard.length, other.length)) {
    return HardDaysCard(
      meetsFloor: false,
      hardDays: hard.length,
      otherDays: other.length,
    );
  }
  final candidates = <HardDayFactor>[];
  for (final f in factors) {
    var hw = 0, ha = 0, ow = 0, oa = 0;
    for (final day in hard) {
      final p = f.at(day);
      if (p == null) continue;
      ha++;
      if (p) hw++;
    }
    for (final day in other) {
      final p = f.at(day);
      if (p == null) continue;
      oa++;
      if (p) ow++;
    }
    if (ha < correlationMinPerGroup || oa < correlationMinPerGroup) continue;
    // "In common" = more common on hard days than on other days;
    // integer cross-multiplication, no floating share.
    if (hw == 0 || hw * oa <= ow * ha) continue;
    candidates.add(
      HardDayFactor(
        factorId: f.id,
        kind: f.kind,
        name: f.name,
        hardWith: hw,
        hardAssessable: ha,
        otherWith: ow,
        otherAssessable: oa,
      ),
    );
  }
  candidates.sort(comparePatternHardDayFactors);
  return HardDaysCard(
    meetsFloor: true,
    hardDays: hard.length,
    otherDays: other.length,
    factors: candidates.take(patternSurfaceLeadCardMaxFactors).toList(),
  );
}

/// Lead-card ranking: hard-day count descending, then hard-day
/// share descending (cross-multiplied), then factor id A–Z.
int comparePatternHardDayFactors(HardDayFactor a, HardDayFactor b) {
  final byCount = b.hardWith.compareTo(a.hardWith);
  if (byCount != 0) return byCount;
  final byShare = (b.hardWith * a.hardAssessable).compareTo(
    a.hardWith * b.hardAssessable,
  );
  if (byShare != 0) return byShare;
  return a.factorId.compareTo(b.factorId);
}
