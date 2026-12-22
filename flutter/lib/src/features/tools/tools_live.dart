import 'package:flutter/foundation.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/features/tools/tool_profile_read.dart';

/// Tools bento redesign (Dec 2026, option C) — the live glance a
/// featured Tools card shows. Every field is optional: a card with
/// no live value falls back to its tool's icon and description.
@immutable
class ToolLive {
  /// The big headline ("3/5", "118/76", "40").
  final String? value;

  /// Quieter text after the headline (" / 64 oz").
  final String? unit;

  /// The line under the headline ("done today", "7:40 AM").
  final String? caption;

  /// 0..1 fill painted behind the card (Water).
  final double? fill;

  /// Up to a few named items with a done flag (Habits).
  final List<ToolLiveItem> items;

  /// A small line chart (Runs heart rate).
  final List<double> spark;

  const ToolLive({
    this.value,
    this.unit,
    this.caption,
    this.fill,
    this.items = const [],
    this.spark = const [],
  });
}

@immutable
class ToolLiveItem {
  final String label;
  final bool done;
  const ToolLiveItem(this.label, this.done);
}

/// Loads the live glances, keyed by tool id. Must never throw.
typedef ToolsLiveLoader = Future<Map<String, ToolLive>> Function();

/// Independent readers used by the production screen. A slow network
/// source must not delay local stores or hide a working card.
typedef ToolsLiveRead = Future<ToolLive?> Function();

Map<String, ToolsLiveRead> toolsLiveReads({TabsBackend? backend}) {
  final b = backend ?? TabsBackend();
  return {
    'habits': () async {
      final habits = await b.fetchHabitsDisplayFresh();
      if (habits == null) return null;
      return habitsLive(await b.overlayHabitDisplay(habits), todayDateString()) ??
          const ToolLive(caption: 'No habits yet');
    },
    'water': () async {
      final store = WaterStore.instance;
      await store.warmFromDisk();
      return waterLive(store.today, store.displayUnit);
    },
    'blood_pressure': () async {
      final read = await ToolProfileRead.start(b);
      final profile = await read.fetch();
      if (!await read.isCurrent || !ToolProfileRead.hasSavedList(
          profile, 'manualBloodPressureLogs')) {
        return null;
      }
      final records =
          bpRecordsFromRaw(decodeBpLogsRaw(profile!['manualBloodPressureLogs']));
      return bpLive(records, DateTime.now()) ?? const ToolLive(caption: 'No readings yet');
    },
    'runs': () async {
      await RunStore.instance.warmFromDisk();
      final sync = WorkoutSyncStore.instance;
      await sync.warmFromDisk();
      final rows = mergeRunsList(
        records: RunStore.instance.runs,
        links: sync.links,
        summaries: sync.summaries,
      );
      return runsLive(rows, DateTime.now());
    },
    'labs': () async => labsLive(await LabsApi(backend: b).listReports()) ??
        const ToolLive(caption: 'No reports yet'),
  };
}

/// Owner-bound saved glances are independent of slow server requests.
Map<String, ToolsLiveRead> toolsCachedReads({TabsBackend? backend}) {
  final b = backend ?? TabsBackend();
  return {
    'habits': () async {
      final habits = await b.readHabitsDisplaySnapshot();
      return habits == null ? null : habitsLive(habits, todayDateString());
    },
    'labs': () async {
      final reports = await LabsApi(backend: b).lastKnownReports();
      return reports == null ? null : labsLive(reports);
    },
    'blood_pressure': () async {
      final read = await ToolProfileRead.start(b);
      final profile = read.cached;
      if (!await read.isCurrent || !ToolProfileRead.hasSavedList(
          profile, 'manualBloodPressureLogs')) {
        return null;
      }
      return bpLive(bpRecordsFromRaw(
          decodeBpLogsRaw(profile!['manualBloodPressureLogs'])), DateTime.now());
    },
  };
}

/// Batch reads for callers that need a completed map. The Tools UI uses
/// [toolsLiveReads] directly so it can display each completed glance.
Future<Map<String, ToolLive>> loadToolsLive({
  bool includeLabs = false,
  TabsBackend? backend,
}) async {
  final out = <String, ToolLive>{};
  await Future.wait([
    for (final entry in toolsLiveReads(backend: backend).entries)
      if (entry.key != 'labs' || includeLabs)
        () async {
          try {
            final live = await entry.value();
            if (live != null) out[entry.key] = live;
          } catch (e) {
            debugPrint('Tools live ${entry.key} failed: $e');
          }
        }(),
  ]);
  return out;
}

/// "3/5 done today" plus the first few habits, unfinished first
/// kept in the user's own order.
ToolLive? habitsLive(List<HabitDto> habits, String today) {
  if (habits.isEmpty) return null;
  final done = habits.where((h) => h.logs.contains(today)).length;
  return ToolLive(
    value: '$done',
    unit: '/${habits.length}',
    caption: 'done today',
    items: [
      for (final h in habits.take(3))
        ToolLiveItem(h.title, h.logs.contains(today)),
    ],
  );
}

/// Today's water against the goal, with the card filled to match.
ToolLive waterLive(WaterDayTotal today, WaterUnit unit) {
  final total = formatVolume(today.totalMl, unit);
  final parts = total.split(' ');
  final goal = today.goalMl;
  return ToolLive(
    value: parts.first,
    unit: goal != null && goal > 0
        ? ' / ${formatVolume(goal, unit)}'
        : ' ${parts.skip(1).join(' ')}',
    caption: goal != null && goal > 0
        ? (today.goalHit ? 'Goal reached' : 'today')
        : 'today',
    fill: goal != null && goal > 0
        ? (today.totalMl / goal).clamp(0.0, 1.0)
        : null,
  );
}

/// The newest manual reading: "118/76" and when it was taken.
ToolLive? bpLive(List<BpRecord> records, DateTime now) {
  if (records.isEmpty) return null;
  final latest =
      records.reduce((a, b) => a.timeEpochMs >= b.timeEpochMs ? a : b);
  final at = DateTime.fromMillisecondsSinceEpoch(latest.timeEpochMs);
  return ToolLive(
    value: '${latest.systolic}/${latest.diastolic}',
    caption: whenLabel(at, now),
  );
}

/// The newest run: distance (file imports) or its title, average
/// heart rate, and the heart-rate line when the file carried one.
ToolLive? runsLive(List<RunsListRow> rows, DateTime now) {
  if (rows.isEmpty) return null;
  final row = rows.first;
  final when = whenLabel(DateTime.fromMillisecondsSinceEpoch(row.startMs), now);
  if (row is FileRunsRow) {
    final r = row.record;
    final miles = r.distanceMeters / 1609.344;
    final hr = r.avgHrBpm;
    final series = r.hrSeries;
    final step = series.length > 40 ? series.length ~/ 40 : 1;
    return ToolLive(
      value: miles.toStringAsFixed(1),
      unit: ' mi',
      caption: [when, if (hr != null) '$hr bpm'].join(' · '),
      spark: [
        for (var i = 0; i < series.length; i += step) series[i].bpm.toDouble(),
      ],
    );
  }
  if (row is AutoRunsRow) {
    final s = row.summary;
    final mins = ((s.endMs - s.startMs) / 60000).round();
    return ToolLive(
      value: '$mins',
      unit: ' min',
      caption: [when, if (s.hrAvg != null) '${s.hrAvg} bpm'].join(' · '),
    );
  }
  return null;
}

ToolLive? labsLive(List<LabReportSummary> reports) {
  if (reports.isEmpty) return null;
  final flagged = reports.fold<int>(0, (n, r) => n + r.flaggedCount);
  return ToolLive(
    value: '${reports.length}',
    caption: [
      reports.length == 1 ? 'report' : 'reports',
      if (flagged > 0) '$flagged flagged',
    ].join(' · '),
  );
}

/// "7:40 AM" today, "Yesterday", "Tue" this week, else "Dec 3".
String whenLabel(DateTime at, DateTime now) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final day = DateTime(at.year, at.month, at.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = (today.difference(day).inHours / 24).round();
  if (diff <= 0) {
    final h = at.hour % 12 == 0 ? 12 : at.hour % 12;
    final m = at.minute.toString().padLeft(2, '0');
    return '$h:$m ${at.hour < 12 ? 'AM' : 'PM'}';
  }
  if (diff == 1) return 'Yesterday';
  if (diff < 7) return days[at.weekday - 1];
  return '${months[at.month - 1]} ${at.day}';
}
