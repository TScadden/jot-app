import 'package:tabs_lab/src/data/today_summary.dart';

/// Full-screen Daily Summary (Dec 19, 2026, Tyson) — how open plan
/// items are grouped on the page, in render order. Tyson (Dec 19):
/// "Anytime today" sits at the top, above Overdue.
enum DailySummaryGroup { anytime, overdue, morning, afternoon, evening }

extension DailySummaryGroupLabels on DailySummaryGroup {
  String get label => switch (this) {
        DailySummaryGroup.overdue => 'Overdue',
        DailySummaryGroup.morning => 'Morning',
        DailySummaryGroup.afternoon => 'Afternoon',
        DailySummaryGroup.evening => 'Evening',
        DailySummaryGroup.anytime => 'Anytime today',
      };

  /// Right-aligned hint beside the group label ('' = use the count).
  String get hint => switch (this) {
        DailySummaryGroup.overdue => '',
        DailySummaryGroup.morning => 'Before noon',
        DailySummaryGroup.afternoon => '12 – 5 PM',
        DailySummaryGroup.evening => 'After 5 PM',
        DailySummaryGroup.anytime => 'No set time',
      };
}

/// Minutes after midnight for an item's set time, or null when it
/// has none ('Anytime' habits, Daily medications).
int? dailySummaryMinuteOf(TodayPlanItem item) {
  switch (item.kind) {
    case PlanItemKind.habit:
      final parts = item.habitTargetTime.split(':');
      if (parts.length != 2) return null;
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
        return null;
      }
      return h * 60 + m;
    case PlanItemKind.reminder:
      return item.reminderHour * 60 + item.reminderMinute;
    case PlanItemKind.medication:
      return null;
  }
}

/// The group an OPEN item renders in. Overdue uses the per-row rule
/// ([TodayPlanItem.isOverdue], the same rule as the red badge), so
/// the red section and the red row borders always agree.
DailySummaryGroup dailySummaryGroupOf(TodayPlanItem item, DateTime now) {
  if (item.isOverdue(now)) return DailySummaryGroup.overdue;
  if (item.kind == PlanItemKind.medication) {
    return switch (item.slot) {
      'Morning' => DailySummaryGroup.morning,
      'Evening' => DailySummaryGroup.evening,
      _ => DailySummaryGroup.anytime,
    };
  }
  final minute = dailySummaryMinuteOf(item);
  if (minute == null) return DailySummaryGroup.anytime;
  if (minute < 12 * 60) return DailySummaryGroup.morning;
  if (minute < 17 * 60) return DailySummaryGroup.afternoon;
  return DailySummaryGroup.evening;
}

/// "3 PM", "9:30 AM" for minutes after midnight.
String dailySummaryTimeLabel(int minute) {
  final h24 = minute ~/ 60;
  final m = minute % 60;
  final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
  final suffix = h24 < 12 ? 'AM' : 'PM';
  return m == 0
      ? '$h12 $suffix'
      : '$h12:${m.toString().padLeft(2, '0')} $suffix';
}

/// The soonest open, not-yet-overdue item with a set time, for the
/// header's "next: Walk at 3 PM". Null when nothing timed is ahead.
({String title, String time})? dailySummaryNextUp(
    List<TodayPlanItem> open, DateTime now) {
  TodayPlanItem? best;
  int? bestMinute;
  for (final item in open) {
    if (item.isOverdue(now)) continue;
    final minute = dailySummaryMinuteOf(item);
    if (minute == null) continue;
    if (bestMinute == null || minute < bestMinute) {
      best = item;
      bestMinute = minute;
    }
  }
  if (best == null) return null;
  return (title: best.title, time: dailySummaryTimeLabel(bestMinute!));
}

/// The secondary line under a plan row's title.
String dailySummaryRowDetail(TodayPlanItem item) {
  switch (item.kind) {
    case PlanItemKind.medication:
      final slot = item.timeDisplay.isEmpty ? item.slot : item.timeDisplay;
      return item.dose.isEmpty ? slot : '${item.dose} · $slot';
    case PlanItemKind.habit:
    case PlanItemKind.reminder:
      final minute = dailySummaryMinuteOf(item);
      return minute == null ? item.timeDisplay : dailySummaryTimeLabel(minute);
  }
}

const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday',
  'Sunday', //
];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct',
  'Nov', 'Dec', //
];

/// "Saturday, Dec 19".
String dailySummaryDateLabel(DateTime now) =>
    '${_weekdays[now.weekday - 1]}, ${_months[now.month - 1]} ${now.day}';
