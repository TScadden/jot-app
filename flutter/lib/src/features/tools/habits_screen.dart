import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/theme/micro_interactions.dart';
import 'package:tabs_lab/src/data/habit_color.dart';
import 'package:tabs_lab/src/data/habit_time.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/streak_flame.dart';
import 'package:tabs_lab/src/features/tools/habit_strings.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Round 18 — Habits tool screen (display).
/// Round 47 — WRITE actions, porting native `HabitsScreen.kt`:
///
/// - Data: `TabsBackend.fetchHabitsDisplayFresh()` (GET /api/habits), i.e. real
///   data — nothing is invented. A failed read preserves an owner-bound saved
///   roster, or displays a retry state when none exists; a failure never
///   renders the empty state (Tyson's report, Dec 19 2026).
/// - Renders: back + "Habits" title bar, the "N/M DONE" pill, the
///   overall-streak banner (only when the streak is > 0), the
///   progress bar, and the 2-per-row habit cards.
/// - Habits mosaic package (VIVID v4 mock is the spec): each card is
///   tinted in the habit's own color, carries the app's
///   [StreakFlame] + streak count at its top right (always visible),
///   a 9×7 mosaic of the last ~9 weeks of check history
///   ([habitMosaicCells]), and a bottom check-in pill. Creation is a
///   dashed "+ Add new routine habit..." button under the grid
///   opening a sheet (title, time chip, color swatches); a card
///   long-press opens the edit sheet (time, color, delete).
/// - Add: title only, blank rejected, trimmed — POSTs
///   `/api/habits` then re-fetches (native parity).
/// - Tap a card (or its pill): toggles TODAY's log via
///   `POST /api/habits/log` (optimistic; failure reverts + shows an
///   error).
/// - Delete: from the long-press edit sheet, no confirmation →
///   `DELETE /api/habits/{id}` → re-fetch on success.
/// - NO habit rename: a rename via delete+recreate would destroy
///   the habit's server-side log history, so renaming is
///   deliberately not built. VC 100137 adds the ONE supported edit:
///   the scheduled time (add-flow chip + per-card editor, PATCH
///   `/api/habits/{id}`), with its notification projection.
///
/// Pure helpers ([todayDateString], [isHabitCheckedToday], [habitStreak],
/// [overallHabitStreak], [habitDayMarks]) mirror the native
/// `HabitRepository`/`HabitViewModel` logic exactly and are unit-tested.

/// Today's date as a local `yyyy-MM-dd` string (native `todayDateString()`).
String todayDateString() {
  final now = DateTime.now();
  return _dayString(DateTime(now.year, now.month, now.day));
}

/// Whether the habit's `logs` contain today's date string.
bool isHabitCheckedToday(HabitDto habit) =>
    habit.logs.contains(todayDateString());

/// Port of `HabitRepository.calculateStreak`: consecutive-day count ending
/// today (or yesterday — the streak is still alive). 0 when the most
/// recent log is older than yesterday or the list is unparsable.
///
/// Habits mosaic package (§2.7, D7): day stepping is by CALENDAR
/// construction (`DateTime(y, m, d - 1)` normalization), never
/// `Duration(days: 1)` subtraction — a 24-hour subtraction from a
/// local midnight lands on the wrong calendar date across a DST
/// transition (spring-forward skips a day). Outputs are identical
/// to the old stepping for every non-DST input.
int habitStreak(List<String> logs) => habitStreakAsOf(logs, DateTime.now());

/// [habitStreak] as of an explicit [now] — the seam the §2.7 DST
/// boundary tests pin against (the production entry point reads
/// the device clock, which cannot be set to a transition date).
@visibleForTesting
int habitStreakAsOf(List<String> logs, DateTime now) {
  if (logs.isEmpty) return 0;
  final today = DateTime(now.year, now.month, now.day);
  final yesterday = DateTime(today.year, today.month, today.day - 1);
  final dates = <DateTime>{};
  for (final s in logs) {
    final d = _parseDay(s);
    if (d != null) dates.add(d);
  }
  if (dates.isEmpty) return 0;
  final mostRecent = dates.reduce((a, b) => a.isAfter(b) ? a : b);
  DateTime start;
  if (mostRecent == today) {
    start = today;
  } else if (mostRecent == yesterday) {
    start = yesterday;
  } else {
    return 0;
  }
  final sorted = dates.toList()..sort((a, b) => b.compareTo(a));
  var streak = 0;
  var expected = start;
  for (final d in sorted) {
    if (d == expected) {
      streak++;
      expected = DateTime(expected.year, expected.month, expected.day - 1);
    } else {
      break;
    }
  }
  return streak;
}

/// Port of `HabitRepository.calculateOverallStreak`: streak over the
/// dates ALL habits share (the intersection of their log sets).
int overallHabitStreak(List<HabitDto> habits) {
  if (habits.isEmpty) return 0;
  final sets = habits.map((h) => h.logs.toSet()).toList();
  final common = sets.reduce((a, b) => a.intersection(b)).toList();
  return habitStreak(common);
}

/// One day in the 7-day pacing strip, oldest first (native `HabitDayMark`).
class HabitDayMark {
  final String dayLabel; // single-letter weekday, e.g. "M"
  final bool completed;
  final bool isToday;

  const HabitDayMark({
    required this.dayLabel,
    required this.completed,
    required this.isToday,
  });
}

/// Port of `HabitViewModel.getLast7DayMarks`: last 7 days ending today,
/// oldest first, from the habit's already-synced log dates.
List<HabitDayMark> habitDayMarks(List<String> logs) {
  const labels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  final set = logs.toSet();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return List.generate(7, (i) {
    final d = DateTime(today.year, today.month, today.day - (6 - i));
    return HabitDayMark(
      dayLabel: labels[d.weekday - 1],
      completed: set.contains(_dayString(d)),
      isToday: i == 6,
    );
  });
}

/// One cell of the 9-week mosaic (§2.2): the calendar [date] it
/// renders and its completion [state] for that date.
enum HabitMosaicCellState { completed, missed, absent }

class HabitMosaicCell {
  final DateTime date;
  final HabitMosaicCellState state;

  const HabitMosaicCell({required this.date, required this.state});

  /// The cell's date as a `yyyy-MM-dd` string (the logs format).
  String get dateString => _dayString(date);
}

/// Habits mosaic package (§2.2) — the 63 cells of a habit's mosaic,
/// in render order: 9 week-columns (oldest left) × 7 weekday rows
/// (Monday top → Sunday bottom), the LAST column being the current
/// week, so today always sits in the last column at its weekday
/// row. Cell `col * 7 + row` is column `col`, row `row`.
///
/// A cell is [HabitMosaicCellState.absent] when its date is after
/// today or before the habit's creation date ([createdAt]'s local
/// date; null [createdAt] → no pre-creation absent cells).
/// Otherwise it is completed iff its date string is in [logs],
/// else missed.
///
/// Calendar-date math ONLY: every step is `DateTime(y, m, d + n)`
/// construction, which normalizes month/year rollover and never
/// drifts across DST the way `Duration(days: 1)` arithmetic on
/// local DateTimes does (§2.7). [today] is injectable for tests;
/// production passes null and reads the device clock.
List<HabitMosaicCell> habitMosaicCells(
  List<String> logs, {
  DateTime? createdAt,
  DateTime? today,
}) {
  final t = today ?? DateTime.now();
  final todayDate = DateTime(t.year, t.month, t.day);
  // Monday of the current week (weekday: Mon=1 … Sun=7).
  final thisMonday = DateTime(
      todayDate.year, todayDate.month, todayDate.day - (todayDate.weekday - 1));
  // Monday of the oldest rendered week, 8 weeks earlier.
  final startMonday =
      DateTime(thisMonday.year, thisMonday.month, thisMonday.day - 7 * 8);
  final createdDate = createdAt == null
      ? null
      : DateTime(createdAt.year, createdAt.month, createdAt.day);
  final completedDates = logs.toSet();
  return List.generate(63, (i) {
    final col = i ~/ 7;
    final row = i % 7;
    final date = DateTime(
        startMonday.year, startMonday.month, startMonday.day + col * 7 + row);
    final state = (date.isAfter(todayDate) ||
            (createdDate != null && date.isBefore(createdDate)))
        ? HabitMosaicCellState.absent
        : completedDates.contains(_dayString(date))
            ? HabitMosaicCellState.completed
            : HabitMosaicCellState.missed;
    return HabitMosaicCell(date: date, state: state);
  });
}

/// Consistency package — one day of the Habits consistency heatmap.
///
/// [scheduled] is how many habits existed on that calendar date (a
/// habit counts from its creation date; null [HabitDto.createdAt]
/// counts for the whole window, the mosaic's rule in §2.2).
/// [completed] is how many of those were logged that day. A day
/// after today, or before every habit existed, is [absent] and
/// renders as an empty slot.
class HabitConsistencyDay {
  final DateTime date;
  final int scheduled;
  final int completed;

  const HabitConsistencyDay({
    required this.date,
    required this.scheduled,
    required this.completed,
  });

  bool get absent => scheduled == 0;

  /// Share of that day's habits that were completed, 0.0–1.0.
  double get ratio => scheduled == 0 ? 0 : completed / scheduled;
}

/// Consistency package — the Habits screen's headline number: the
/// share of habit-days completed over the rendered window, the
/// per-day grid behind it, and the change against the month before.
class HabitConsistency {
  /// `weeks * 7` days, oldest first, Monday-aligned, the last column
  /// being the current week (so today sits in the last column at its
  /// weekday row — the same alignment as [habitMosaicCells]).
  final List<HabitConsistencyDay> days;

  /// Completed habit-days ÷ scheduled habit-days over the window,
  /// as a whole percent. 0 when nothing was scheduled.
  final int percent;

  /// Percentage-POINT change of the last 30 days against the 30
  /// before them. Null when the earlier window scheduled nothing,
  /// which is the case for a habit younger than ~2 months.
  final int? deltaPoints;

  /// Whether the window scheduled anything at all. The card hides
  /// itself when this is false.
  final bool hasData;

  /// Number of week-columns in [days].
  final int weeks;

  const HabitConsistency({
    required this.days,
    required this.percent,
    required this.deltaPoints,
    required this.hasData,
    required this.weeks,
  });
}

/// Consistency package — builds [HabitConsistency] over the last
/// [weeks] weeks ending with the current week.
///
/// Calendar-date math only (`DateTime(y, m, d + n)`), for the same
/// DST reason as [habitMosaicCells] (§2.7). [today] is injectable
/// for tests; production passes null and reads the device clock.
HabitConsistency habitConsistency(
  List<HabitDto> habits, {
  DateTime? today,
  int weeks = 16,
}) {
  final t = today ?? DateTime.now();
  final todayDate = DateTime(t.year, t.month, t.day);
  final thisMonday = DateTime(
      todayDate.year, todayDate.month, todayDate.day - (todayDate.weekday - 1));
  final startMonday = DateTime(
      thisMonday.year, thisMonday.month, thisMonday.day - 7 * (weeks - 1));

  final created = <DateTime?>[];
  final logSets = <Set<String>>[];
  for (final h in habits) {
    created.add(h.createdAt == null
        ? null
        : DateTime(h.createdAt!.year, h.createdAt!.month, h.createdAt!.day));
    logSets.add(h.logs.toSet());
  }

  final days = <HabitConsistencyDay>[];
  for (var i = 0; i < weeks * 7; i++) {
    final date = DateTime(
        startMonday.year, startMonday.month, startMonday.day + i);
    var scheduled = 0;
    var completed = 0;
    if (!date.isAfter(todayDate)) {
      final key = _dayString(date);
      for (var h = 0; h < habits.length; h++) {
        final c = created[h];
        if (c != null && date.isBefore(c)) continue;
        scheduled++;
        if (logSets[h].contains(key)) completed++;
      }
    }
    days.add(HabitConsistencyDay(
      date: date,
      scheduled: scheduled,
      completed: completed,
    ));
  }

  var totalScheduled = 0;
  var totalCompleted = 0;
  for (final d in days) {
    totalScheduled += d.scheduled;
    totalCompleted += d.completed;
  }

  // The 30-day windows for the delta are measured off the real
  // calendar, not off the Monday-aligned grid, so "last month"
  // means the last 30 days whatever weekday today is.
  int? windowPercent(int endOffset) {
    var sched = 0;
    var done = 0;
    for (var i = 0; i < 30; i++) {
      final date = DateTime(todayDate.year, todayDate.month,
          todayDate.day - endOffset - i);
      final key = _dayString(date);
      for (var h = 0; h < habits.length; h++) {
        final c = created[h];
        if (c != null && date.isBefore(c)) continue;
        sched++;
        if (logSets[h].contains(key)) done++;
      }
    }
    if (sched == 0) return null;
    return (done * 100 / sched).round();
  }

  final recent = windowPercent(0);
  final earlier = windowPercent(30);

  return HabitConsistency(
    days: days,
    percent: totalScheduled == 0
        ? 0
        : (totalCompleted * 100 / totalScheduled).round(),
    deltaPoints:
        (recent == null || earlier == null) ? null : recent - earlier,
    hasData: totalScheduled > 0,
    weeks: weeks,
  );
}

String _dayString(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime? _parseDay(String s) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s.trim());
  if (m == null) return null;
  try {
    return DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!),
        int.parse(m.group(3)!));
  } catch (_) {
    return null;
  }
}

/// Round 18 — Habits screen. Round 47 — add / delete / tap-to-log.
/// VC 100137 — optional scheduled time per habit (add chip, per-card
/// time editor) + the bounded one-shot notification projection.
///
/// [backend] is injectable so widget tests can drive the screen with a
/// mock client; production defaults to a real [TabsBackend].
/// [notificationService] is injectable the same way (the pattern of
/// RemindersScreen / SettingsScreen); production defaults to the
/// local plugin service.
class HabitsScreen extends StatefulWidget {
  final TabsBackend? backend;
  final ReminderNotificationService? notificationService;

  /// Test seam for the habit daily aggregate reminder's toggle:
  /// when non-null it is the value handed to
  /// [ReminderSync.syncHabitDailyOnly]; when null (production)
  /// the toggle is read from the sync pull's profile
  /// (`habitReminderEnabled`) at sync time.
  final bool? habitReminderEnabled;

  const HabitsScreen({
    super.key,
    this.backend,
    this.notificationService,
    this.habitReminderEnabled,
  });

  @override
  State<HabitsScreen> createState() => _HabitsScreenState();
}

class _HabitsScreenState extends State<HabitsScreen> {
  late final TabsBackend _backend;

  /// The loader that owns the completion-ENTRY write path, used
  /// by [_toggleHabit] to mirror the entry Today's Plan reads
  /// (Dad's field reports, Dec 6, 2026). Only its entry methods
  /// are used; it shares this screen's backend.
  late final TodaySummaryLoader _entryMirror;
  late final ReminderNotificationService _notifService;
  late final HabitTimeReminderSync _habitTimeSync;
  late final ReminderSync _habitDailySync;
  final TextEditingController _addController = TextEditingController();
  bool _loading = true;
  bool _failed = false;
  bool _savedRoster = false;
  bool _refreshing = false;
  bool _adding = false;
  bool _writing = false; // any habit write in flight (fix round, Vera B3)
  List<HabitDto> _habits = const [];

  /// The add flow's picked time; null = Anytime (no set time).
  TimeOfDay? _addTime;

  /// The creation sheet's picked color (mosaic package §2.5);
  /// defaults to the palette purple and resets after a successful
  /// add, like [_addTime].
  String _addColorHex = kHabitDefaultColorHex;

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _entryMirror = TodaySummaryLoader(backend: _backend);
    _notifService =
        widget.notificationService ?? LocalReminderNotificationService();
    _habitTimeSync = HabitTimeReminderSync(_notifService);
    _habitDailySync = ReminderSync(_notifService);
    _load();
  }

  /// Re-projects every habit's scheduled-time one-shots from the
  /// given list (VC 100137). Deliberately NOT awaited by callers:
  /// the sync is a device-state side effect of the list state, and
  /// its window sweep is dozens of plugin calls — holding a load,
  /// a save, or the [_writing] serializer open for it would delay
  /// the UI for bookkeeping the user never sees (and, with the
  /// real plugin service, channel replies land on the real event
  /// loop, which widget tests' fake-async pumps starve — the
  /// r47 habits tests caught exactly that wedge). Execution is
  /// serialized through [_notifSyncChain], so ordering follows
  /// list-state order exactly; the next load/write re-syncs again
  /// regardless.
  ///
  /// Failure handling, decided: a [NotificationServiceException]
  /// is logged (debugPrint, with its visible code) and swallowed —
  /// never a reason to fail a load, a save, or a toggle the server
  /// already accepted, and a snackbar on every load failure would
  /// train the user to ignore the screen's real error messages.
  /// A transient failure self-heals at the next sync.
  /// The notification-sync chain: syncs execute strictly in the
  /// order they were initiated (a slow load sync can never re-arm
  /// a one-shot a later toggle sync already cancelled), while no
  /// caller ever awaits them. Every link catches its own failures,
  /// so the chain itself never completes with an error.
  Future<void> _notifSyncChain = Future<void>.value();

  void _syncHabitNotifications(List<HabitDto> habits) {
    _notifSyncChain = _notifSyncChain.then((_) async {
      try {
        await _habitTimeSync.syncHabits(habits);
      } on NotificationServiceException catch (e) {
        debugPrint('HabitTimeReminderSync failed: $e');
      } catch (e) {
        // The local service converts plugin failures to
        // NotificationServiceException by contract; anything else
        // is a programming error — log it, still never break the
        // screen over notification bookkeeping.
        debugPrint('HabitTimeReminderSync unexpected failure: $e');
      }
      // The habit daily aggregate reminder re-projects from the
      // same list state, in the same chain link (so its ordering
      // relative to the timed projection follows list-state order
      // exactly): completing the last habit drops tonight's 19:00
      // one-shot, un-completing re-arms it. Its failures follow
      // the same decided rule — logged with the visible code,
      // swallowed, self-healing at the next sync.
      try {
        await _habitDailySync.syncHabitDailyOnly(
          habitEnabled: await _habitReminderEnabled(),
          habits: habits,
        );
      } on NotificationServiceException catch (e) {
        debugPrint('HabitDailyReminderSync failed: $e');
      } catch (e) {
        debugPrint('HabitDailyReminderSync unexpected failure: $e');
      }
    });
  }

  /// The Settings "Habit Reminders" toggle for the aggregate
  /// daily reminder: the widget override when one was injected
  /// (tests), else the sync pull's profile flag — the same
  /// `habitReminderEnabled` value Settings hands [ReminderSync].
  /// The pull is TTL-cached and [_toggleHabit] invalidates it
  /// after a write, so this reads live state without a new
  /// endpoint. An unreadable profile resolves to OFF: the
  /// projection then cancels only, never arms on a guess.
  Future<bool> _habitReminderEnabled() async {
    final override = widget.habitReminderEnabled;
    if (override != null) return override;
    try {
      final profile = await _backend.fetchProfile();
      final v = profile?['habitReminderEnabled'];
      return v == true || v == 'true';
    } catch (_) {
      return false;
    }
  }

  /// Cancels one deleted habit's scheduled-time window (VC 100137);
  /// same chained, fire-and-forget + failure rules as
  /// [_syncHabitNotifications].
  void _cancelHabitNotifications(String habitId) {
    _notifSyncChain = _notifSyncChain.then((_) async {
      try {
        await _habitTimeSync.cancelHabit(habitId);
      } on NotificationServiceException catch (e) {
        debugPrint('HabitTimeReminderSync cancel failed: $e');
      } catch (e) {
        debugPrint('HabitTimeReminderSync cancel unexpected failure: $e');
      }
    });
  }

  @override
  void dispose() {
    _addController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_refreshing || _writing) return;
    _refreshing = true;
    setState(() {
      _loading = !_savedRoster && _habits.isEmpty;
      _failed = false;
    });
    try {
      final guarded = OfflineSyncSnapshot.instance.isEnabled;
      final session = guarded ? await _backend.captureCoachActionSession() : null;
      Future<bool> current() async => !guarded ||
          (session != null && await _backend.captureCoachActionSession() == session);
      final saved = await _backend.readHabitsDisplaySnapshot();
      if (!mounted || !await current()) {
        if (mounted) setState(() { _habits = const []; _loading = false; _failed = true; });
        return;
      }
      if (saved != null) {
        setState(() {
          _habits = saved;
          _savedRoster = true;
          _loading = false;
        });
      }
      final fresh = await _backend.fetchHabitsDisplayFresh();
      if (!mounted || _writing) return;
      if (!await current()) {
        if (mounted) setState(() { _habits = const []; _loading = false; _failed = true; });
        return;
      }
      if (!mounted) return;
      if (fresh == null) {
        setState(() {
          _loading = false;
          _failed = !_savedRoster && _habits.isEmpty;
          _savedRoster = !_failed;
        });
        return;
      }
      final habits = await _backend.overlayHabitDisplay(fresh);
      if (!mounted || _writing || !await current() || !mounted) return;
      setState(() {
        _habits = habits;
        _loading = false;
        _savedRoster = false;
      });
      // Only a live, confirmed roster may change notification schedules.
      _syncHabitNotifications(habits);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = !_savedRoster && _habits.isEmpty;
        _savedRoster = !_failed;
      });
    } finally {
      _refreshing = false;
      if (mounted) setState(() {});
    }
  }

  /// Re-fetch without the full-screen spinner (after a write, native
  /// re-fetches the list the same way). Fix-round hardening: a
  /// refetch failure after a successful write now SURFACES an error
  /// instead of silently leaving a stale list on screen.
  ///
  /// Round 48 (Vera R47 ledger): the refresh goes through the
  /// nullable fetch ([TabsBackend.fetchHabitsOrNull]). The old
  /// path called `fetchHabits()`, which returns `[]` on ANY
  /// failure — so a failed refresh silently BLANKED the list to
  /// the empty state until the next load, and this error message
  /// was unreachable (the backend never throws). Now a failed
  /// refresh (null) surfaces the error and PRESERVES the list
  /// already on screen; only a successful fetch replaces it.
  Future<void> _refresh() async {
    try {
      final habits = await _backend.fetchHabitsDisplayFresh();
      if (!mounted) return;
      if (habits == null) {
        _showError(
            'Saved, but the habit list could not be refreshed. Check your connection and try again.');
        return;
      }
      final display = await _backend.overlayHabitDisplay(habits);
      if (!mounted) return;
      setState(() {
        _habits = display;
        _savedRoster = false;
      });
      // VC 100137: every successful refresh re-projects the
      // scheduled-time one-shots (add and time-change flow through
      // here; toggle and delete sync on their own paths).
      _syncHabitNotifications(habits);
    } catch (_) {
      // Defensive: a throwing backend override is a failed refresh
      // too — same message, list preserved.
      _showError(
          'Saved, but the habit list could not be refreshed. Check your connection and try again.');
    }
  }

  Future<void> _applyReconciledHabits() async {
    final habits = await _backend.lastKnownHabits();
    if (mounted && habits != null) setState(() => _habits = habits);
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(duration: kAppSnackBarDuration, content: Text(message)));
  }

  /// Native add: title (blank rejected, trimmed) → `POST /api/habits`
  /// → re-fetch. Serialized with every other habit write (Vera B3):
  /// taps are dropped while [_writing].
  ///
  /// VC 100137: the add flow's time chip contributes the picked
  /// time (stored `'HH:mm'`, or `'Anytime'` when none was picked).
  /// After a successful add the picker state resets to Anytime.
  ///
  /// Mosaic package (§2.5): the creation sheet's picked color is
  /// sent with the create, and resets to the default with the time
  /// after a successful add. Returns true when the habit was
  /// created (the sheet closes on true; a rejected blank and a
  /// failed create both return false and keep the sheet open).
  ///
  /// Fix round (Dex C8): the creation sheet passes [onError] so a
  /// failed create surfaces INLINE in the sheet instead of on the
  /// screen's SnackBar behind the modal, and [onPendingChanged] so
  /// the sheet rebuilds its own pending state (spinner / disabled
  /// submit) while the create is in flight — the screen's setState
  /// does not rebuild the sheet's route.
  Future<bool> _addHabit({
    void Function(String message)? onError,
    VoidCallback? onPendingChanged,
  }) async {
    final title = _addController.text.trim();
    if (title.isEmpty || _writing || _refreshing) return false;
    _writing = true;
    setState(() => _adding = true);
    onPendingChanged?.call();
    try {
      final created = await _backend.createHabit(
        title,
        targetTime: _addTime == null
            ? kHabitAnytime
            : formatHabitTargetTimeForStorage(_addTime!),
        color: _addColorHex,
      );
      if (!mounted) return false;
      if (created == null) {
        const message =
            'Could not add that habit. Check your connection and try again.';
        if (onError != null) {
          onError(message);
        } else {
          _showError(message);
        }
        return false;
      }
      _addController.clear();
      setState(() {
        _addTime = null;
        _addColorHex = kHabitDefaultColorHex;
      });
      _backend.invalidateSyncPull();
      await _refresh();
      return true;
    } finally {
      _writing = false;
      if (mounted) setState(() => _adding = false);
      onPendingChanged?.call();
    }
  }

  /// Add-flow time chip tap: pick (or re-pick) the new habit's
  /// time. Cancelling the picker leaves the current choice alone.
  Future<void> _pickAddTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _addTime ?? TimeOfDay.now(),
    );
    if (picked == null || !mounted) return;
    setState(() => _addTime = picked);
  }

  /// VC 100137 — the per-habit time editor: a small dialog with
  /// 'Pick a time' (opens the time picker seeded with the current
  /// time, or now when Anytime), 'Anytime' (clears the set time),
  /// and 'Cancel' (no change). The labels are Juno-signed as a set
  /// (juno-copy-100137.md, item 3). Saving goes through
  /// [TabsBackend.updateHabitTargetTime], serialized through
  /// [_writing] like every other habit write; a failure shows the
  /// Juno-signed error and preserves the old value (no optimistic
  /// update is ever applied).
  Future<void> _editHabitTime(HabitDto habit) async {
    if (_writing || _refreshing) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          habit.title,
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('pick'),
              child: const Text('Pick a time'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('anytime'),
              child: const Text('Anytime'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final String targetTime;
    if (choice == 'anytime') {
      targetTime = kHabitAnytime;
    } else {
      final picked = await showTimePicker(
        context: context,
        initialTime:
            habitTargetTimeOfDay(habit.targetTime) ?? TimeOfDay.now(),
      );
      if (picked == null || !mounted) return;
      targetTime = formatHabitTargetTimeForStorage(picked);
    }
    await _saveHabitTime(habit, targetTime);
  }

  /// The PATCH leg of [_editHabitTime], serialized via [_writing].
  /// On success the list refreshes (which also re-syncs the
  /// notification projection, [_refresh]).
  Future<void> _saveHabitTime(HabitDto habit, String targetTime) async {
    if (_writing || _refreshing) return;
    _writing = true;
    setState(() {});
    try {
      var missing = false;
      final ok = await _backend.updateHabitTargetTime(
        habitId: habit.id,
        targetTime: targetTime,
        onHabitNotFound: () => missing = true,
      );
      if (!mounted) return;
      if (!ok) {
        if (missing) await _applyReconciledHabits();
        _showError(missing
            ? _toggleFailureMessage(HabitWriteOutcome.refused)
            : 'Could not save that time. Check your connection and try again.');
        return;
      }
      _backend.invalidateSyncPull();
      await _refresh();
    } finally {
      _writing = false;
      if (mounted) setState(() {});
    }
  }

  /// The PATCH leg of the edit sheet's color row (§2.4), serialized
  /// via [_writing] exactly like [_saveHabitTime]. On success the
  /// list refreshes (which also re-syncs the notification
  /// projection, [_refresh]); on failure the old color stands and
  /// the error surfaces — INLINE in the edit sheet when [onError]
  /// is given (fix round, Dex C8/C9: the screen's SnackBar sits
  /// behind the modal), else via the established SnackBar. Returns
  /// whether the save landed, so the sheet can reflect (or revert)
  /// its ring.
  ///
  /// Fix round (Dex C5/C9): on PATCH success the new color is
  /// applied to the local list IMMEDIATELY (DTO rebuild), before
  /// the refresh — a failed refresh then preserves the NEW color
  /// on the card instead of silently leaving the stale one until
  /// some later successful refresh.
  Future<bool> _saveHabitColor(
    HabitDto habit,
    String colorHex, {
    void Function(String message)? onError,
  }) async {
    if (_writing || _refreshing) return false;
    _writing = true;
    setState(() {});
    try {
      var missing = false;
      final ok = await _backend.updateHabitColor(
        habitId: habit.id,
        color: colorHex,
        onHabitNotFound: () => missing = true,
      );
      if (!mounted) return false;
      if (!ok) {
        if (missing) await _applyReconciledHabits();
        if (!mounted) return false;
        final message = missing
            ? _toggleFailureMessage(HabitWriteOutcome.refused)
            : 'Could not save that color. Check your connection and try again.';
        if (onError != null) {
          onError(message);
        } else {
          _showError(message);
        }
        return false;
      }
      setState(() {
        _habits = [
          for (final h in _habits)
            if (h.id == habit.id)
              HabitDto(
                id: h.id,
                title: h.title,
                logs: h.logs,
                targetTime: h.targetTime,
                color: colorHex,
                createdAt: h.createdAt,
              )
            else
              h,
        ];
      });
      _backend.invalidateSyncPull();
      await _refresh();
      return true;
    } finally {
      _writing = false;
      if (mounted) setState(() {});
    }
  }

  /// Mosaic package (§2.4, D4) — the card long-press edit sheet:
  /// the habit's title, its time rows (the existing time-edit flow:
  /// 'Pick a time' opens the same picker seeded with the current
  /// time, 'Anytime' clears through the same PATCH leg), a color
  /// row of palette swatches (tap → [TabsBackend.updateHabitColor]
  /// via [_saveHabitColor]; the ring reflects the new color after
  /// the refresh), and a 'Delete habit' row → [_deleteHabit]
  /// exactly as before. Every write goes through the [_writing]
  /// lock. Fix round (Dex C8/C9): a failed color save surfaces
  /// inline in the sheet, and rows that trigger writes check
  /// [_writing] BEFORE closing the sheet, so a tap during a write
  /// never closes the sheet on an action that will not run.
  Future<void> _showEditSheet(HabitDto habit) async {
    if (_writing || _refreshing) return;
    var selectedHex = habitColorHexFor(habit);
    // Fix round (Dex C9): swatch taps compare against the habit's
    // STORED canonical color, not the displayed selection — a
    // legacy habit (color null) displays its id-fallback color
    // ringed, and tapping that ringed swatch must PATCH it so the
    // fallback becomes the stored value.
    var storedHex = canonicalHabitColor(habit.color);
    String? colorError;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: NotelColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        // Fix round (Dex C8/C9): the sheet SCROLLS (viewInsets-aware)
        // so every row stays reachable in short viewports.
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
          ),
          child: SingleChildScrollView(
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      habit.title,
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.schedule,
                          color: NotelColors.textSecondary, size: 20),
                      title: Text(
                        'Pick a time',
                        style: TextStyle(
                            color: NotelColors.textPrimary, fontSize: 14),
                      ),
                      subtitle: Text(
                        formatHabitTargetTimeForDisplay(
                            habit.targetTime, sheetContext),
                        style: TextStyle(
                            color: NotelColors.textSecondary, fontSize: 12),
                      ),
                      onTap: () async {
                        // Fix round (Dex C9): a write in flight drops
                        // the tap WITHOUT closing the sheet — never
                        // close on an action that will not run.
                        if (_writing || _refreshing) return;
                        Navigator.of(sheetContext).pop();
                        final picked = await showTimePicker(
                          context: context,
                          initialTime:
                              habitTargetTimeOfDay(habit.targetTime) ??
                                  TimeOfDay.now(),
                        );
                        if (picked == null || !mounted) return;
                        await _saveHabitTime(
                            habit, formatHabitTargetTimeForStorage(picked));
                      },
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.schedule,
                          color: NotelColors.textSecondary, size: 20),
                      title: Text(
                        'Anytime',
                        style: TextStyle(
                            color: NotelColors.textPrimary, fontSize: 14),
                      ),
                      onTap: () async {
                        if (_writing || _refreshing) return;
                        Navigator.of(sheetContext).pop();
                        await _saveHabitTime(habit, kHabitAnytime);
                      },
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Color',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _colorSwatches(
                      selectedHex: selectedHex,
                      onPick: (hex) async {
                        if (hex == storedHex || _writing) return;
                        final previous = selectedHex;
                        setSheetState(() {
                          selectedHex = hex;
                          colorError = null;
                        });
                        final ok = await _saveHabitColor(
                          habit,
                          hex,
                          onError: (message) {
                            if (sheetContext.mounted) {
                              setSheetState(() => colorError = message);
                            }
                          },
                        );
                        if (ok) {
                          storedHex = hex;
                        } else if (sheetContext.mounted) {
                          setSheetState(() => selectedHex = previous);
                        }
                      },
                    ),
                    // Fix round (Dex C8/C9): a failed color save
                    // surfaces INLINE in this sheet, not on the
                    // screen's SnackBar behind the modal.
                    if (colorError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        colorError!,
                        style: TextStyle(
                          color: NotelColors.palette.error,
                          fontSize: 12,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.delete_outline,
                          color: NotelColors.palette.error, size: 20),
                      title: Text(
                        'Delete habit',
                        style: TextStyle(
                            color: NotelColors.palette.error, fontSize: 14),
                      ),
                      onTap: () async {
                        if (_writing || _refreshing) return;
                        Navigator.of(sheetContext).pop();
                        await _deleteHabit(habit);
                      },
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

  /// Mosaic package (§2.5) — the creation sheet, opened by the
  /// dashed add button under the grid: title field (autofocus),
  /// the add-flow time chip (same widget and semantics as the
  /// pre-package inline flow, `habit_add_time_chip` key preserved),
  /// the color swatches (default purple selected), and a submit
  /// button. Submit and IME Done both run [_addHabit]; the sheet
  /// closes only on success, so a rejected blank or a failed create
  /// keeps the user's input in front of them.
  Future<void> _showCreateSheet() async {
    if (_writing || _refreshing) return;
    String? createError;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: NotelColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          // Fix round (Dex C8): BOTH submit paths (button + IME
          // Done) share this handler. The success pop requires the
          // sheet route to still be CURRENT, not merely mounted —
          // the sheet's context stays mounted through its exit
          // animation, and popping then would pop the Habits
          // screen underneath. The pending state and create errors
          // are the sheet's own: [_addHabit]'s callbacks rebuild
          // this sheet and route the failure here (inline), never
          // to the screen's SnackBar behind the modal.
          Future<void> submit() async {
            setSheetState(() => createError = null);
            final ok = await _addHabit(
              onError: (message) {
                if (sheetContext.mounted) {
                  setSheetState(() => createError = message);
                }
              },
              onPendingChanged: () {
                if (sheetContext.mounted) setSheetState(() {});
              },
            );
            if (!ok) return;
            if (sheetContext.mounted &&
                (ModalRoute.of(sheetContext)?.isCurrent ?? false)) {
              Navigator.of(sheetContext).pop();
            }
          }

          // Fix round (Dex C8/C9): the sheet SCROLLS
          // (viewInsets-aware) so the submit stays reachable with
          // the keyboard up or in a short viewport.
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
            ),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: _addController,
                      autofocus: true,
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 14,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Add new routine habit...',
                        hintStyle: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 14,
                        ),
                        filled: true,
                        fillColor:
                            NotelColors.surfaceHigh.withValues(alpha: 0.1),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                      ),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => submit(),
                    ),
                    _addTimeChip(afterPick: () => setSheetState(() {})),
                    const SizedBox(height: 12),
                    Text(
                      'Color',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _colorSwatches(
                      selectedHex: _addColorHex,
                      onPick: (hex) =>
                          setSheetState(() => _addColorHex = hex),
                    ),
                    if (createError != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        createError!,
                        style: TextStyle(
                          color: NotelColors.palette.error,
                          fontSize: 12,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _adding ? null : submit,
                        style: FilledButton.styleFrom(
                            backgroundColor: NotelColors.primary),
                        child: _adding
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    color: Colors.white, strokeWidth: 2),
                              )
                            : const Text('Add habit'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// The 8 palette swatches (§2.4/§2.5), the [selectedHex] one
  /// ringed in the primary text color. Shared by the creation and
  /// edit sheets so both pickers are the same control.
  Widget _colorSwatches({
    required String selectedHex,
    required ValueChanged<String> onPick,
  }) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final hex in kHabitPaletteHex)
          GestureDetector(
            key: ValueKey('habit_color_swatch_$hex'),
            onTap: () => onPick(hex),
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: habitColorFromHex(hex),
                border: hex == selectedHex
                    ? Border.all(color: NotelColors.textPrimary, width: 2.5)
                    : Border.all(
                        color: NotelColors.textSecondary
                            .withValues(alpha: 0.25)),
              ),
            ),
          ),
      ],
    );
  }

  /// Native delete: `DELETE /api/habits/{id}` → re-fetch on success.
  /// Serialized with every other habit write (Vera B3).
  Future<void> _deleteHabit(HabitDto habit) async {
    if (_writing || _refreshing) return;
    _writing = true;
    try {
      final ok = await _backend.deleteHabit(habit.id);
      if (!mounted) return;
      if (!ok) {
        _showError(
            'Could not delete that habit. Check your connection and try again.');
        return;
      }
      setState(() => _habits = _habits.where((h) => h.id != habit.id).toList());
      _backend.invalidateSyncPull();
      await _refresh();
      // VC 100137: the deleted habit is no longer in the refreshed
      // list, so its scheduled-time window is cancelled explicitly,
      // after the successful delete, by its id.
      _cancelHabitNotifications(habit.id);
    } finally {
      _writing = false;
      if (mounted) setState(() {});
    }
  }

  /// Package B (Juno ruling, Dec 11, 2026): the check-in failure
  /// copy by failure class. A completed non-success response the
  /// server sent back ([HabitWriteOutcome.refused], ruling case 7)
  /// is a refusal; every no-answer class (cases 1-6) keeps the
  /// connection string. Never called on success.
  static String _toggleFailureMessage(HabitWriteOutcome outcome) =>
      outcome == HabitWriteOutcome.refused
          ? HabitStrings.toggleRefusedMessage
          : HabitStrings.toggleConnectionMessage;

  /// Card tap toggles TODAY's log: optimistic local update via the
  /// existing `logHabit` write; failure reverts + shows an error.
  /// Serialized with every other habit write (Vera B3): a second
  /// toggle attempted while this log write is pending is dropped,
  /// never queued into an out-of-order second write.
  Future<void> _toggleHabit(HabitDto habit) async {
    if (_writing) return;
    _writing = true;
    // A pending GET must not replace the user's newer check-in.
    if (_refreshing) _backend.invalidateHabits();
    try {
      final action = HabitLogOutbox.instance.isEnabled
          ? await _backend.captureCoachActionSession()
          : null;
      if (!mounted) return;
      final today = todayDateString();
      final wasChecked = habit.logs.contains(today);
      final previous = _habits;
      setState(() {
        _habits = [
          for (final h in _habits)
            if (h.id == habit.id)
              HabitDto(
                id: h.id,
                title: h.title,
                logs: wasChecked
                    ? h.logs.where((l) => l != today).toList()
                    : [...h.logs, today],
                targetTime: h.targetTime,
                // §2.1: the optimistic reconstruction carries the
                // color and creation date through — dropping them
                // would repaint the card in its fallback color and
                // lose the mosaic's pre-creation absent cells.
                color: h.color,
                createdAt: h.createdAt,
              )
            else
              h,
        ];
      });
      final logged = await _backend.logHabitDetailed(
        habitId: habit.id,
        date: today,
        completed: !wasChecked,
      );
      final reconciled = await _backend.lastKnownHabits();
      if (!mounted) return;
      if (logged != HabitWriteOutcome.success) {
        if (logged == HabitWriteOutcome.noAnswer && action != null &&
            await _backend.stageHabitDisplayCheckIn(PendingHabitLog(
              habitId: habit.id, title: habit.title, date: today,
              completed: !wasChecked, at: DateTime.now(),
            ), action)) {
          if (!mounted) return;
          setState(() => _savedRoster = true);
          return;
        }
        if (!mounted) return;
        setState(() => _habits = reconciled ?? previous);
        _showError(_toggleFailureMessage(logged));
        return;
      }
      if (reconciled != null) {
        final display = await _backend.overlayHabitDisplay(reconciled);
        if (!mounted) return;
        setState(() => _habits = display);
      }
      // Mirror the accepted habit check-in into History. The habit
      // log already landed, so a failed mirror (flaky network) must
      // not revert the check-in or report the toggle as failed.
      wasChecked
          ? await _entryMirror.deleteHabitCompletionEntryDetailed(habit.title)
          : await _entryMirror.postHabitCompletionEntryDetailed(habit.title);
      if (!mounted) return;
      _backend.invalidateSyncPull();
      // VC 100137: completing today lands today in the habit's
      // completed dates, so the re-projection cancels today's
      // pending one-shot; un-completing re-arms today when its
      // time is still ahead. The list on screen has the accepted check-in.
      // The same re-projection also re-arms/drops the habit
      // daily aggregate 19:00 one-shot (see
      // [_syncHabitNotifications]): completing the LAST habit
      // drops tonight's aggregate, un-completing re-arms it.
      _syncHabitNotifications(_habits);
    } finally {
      _writing = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final checkedCount = _habits.where(isHabitCheckedToday).length;
    final progressRatio =
        _habits.isEmpty ? 0.0 : checkedCount / _habits.length;

    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back,
            color: NotelColors.textPrimary,
            semanticLabel: 'Back',
          ),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Habits',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        actions: [
          if (_habits.isNotEmpty && !_loading)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color:
                        NotelColors.primary.withValues(alpha: 0.1),
                    border: Border.all(
                      color:
                          NotelColors.primary.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Text(
                    '$checkedCount/${_habits.length} DONE',
                    style: const TextStyle(
                      color: NotelColors.primary,
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      body: _buildBody(checkedCount, progressRatio),
    );
  }

  Widget _buildBody(int checkedCount, double progressRatio) {
    if (_loading) {
      return const SkeletonGroup(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 110),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SkeletonBox(height: 64, radius: 20),
              SizedBox(height: 16),
              SkeletonBox(height: 110, radius: 20),
              SizedBox(height: 16),
              SkeletonBox(height: 110, radius: 20),
            ],
          ),
        ),
      );
    }
    if (_failed) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Couldn\'t load habits',
                style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Check your connection and try again.',
                style: TextStyle(
                  color: NotelColors.textSecondary,
                  fontSize: 13,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _load,
                style: FilledButton.styleFrom(
                    backgroundColor: NotelColors.primary),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }

    final overallStreak = overallHabitStreak(_habits);
    final consistency = habitConsistency(_habits);

    // Mosaic package (§2.6): the body scrolls as ONE list — streak
    // banner (when the overall streak is alive) → progress bar →
    // grid → dashed add button. The pre-package subtitle line and
    // the pinned inline add field are gone; creation lives behind
    // the add button's sheet (§2.5).
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 110),
      children: [
        if (_savedRoster) ...[
          Row(children: [
            Expanded(child: Text(
              _refreshing ? 'Showing saved habits · refreshing…'
                  : 'Showing saved habits · waiting to sync',
              style: TextStyle(color: NotelColors.textSecondary),
            )),
            if (!_refreshing)
              TextButton(onPressed: _load, child: const Text('Retry')),
          ]),
          const SizedBox(height: 12),
        ],
        if (overallStreak > 0) ...[
          _streakBanner(overallStreak),
          const SizedBox(height: 12),
        ],
        // Progress bar (native: 4dp, CircleShape clip).
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: SizedBox(
            height: 4,
            child: LinearProgressIndicator(
              value: progressRatio,
              backgroundColor:
                  NotelColors.surfaceHigh.withValues(alpha: 0.1),
              valueColor: AlwaysStoppedAnimation<Color>(
                progressRatio == 1.0
                    ? NotelColors.success
                    : NotelColors.primary,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        if (_habits.isEmpty && !_savedRoster) _emptyState()
        else if (_habits.isNotEmpty) ..._habitGridRows(),
        if (consistency.hasData) ...[
          const SizedBox(height: 16),
          _consistencyCard(consistency),
        ],
        const SizedBox(height: 16),
        _addHabitButton(),
      ],
    );
  }

  /// Consistency package — the headline card under the habit grid
  /// (the reference layout): "Consistency" + an info button and the
  /// window label on the first row, the big percent with its
  /// change pill on the second, then the 16-week heatmap with
  /// month labels, M/W/F row labels and a Less→More legend.
  ///
  /// Cells take the brand purple at four strengths by how much of
  /// that day's roster was completed; a scheduled-but-empty day is
  /// a faint slot, and a day outside the window (future, or before
  /// any habit existed) is left blank.
  Widget _consistencyCard(HabitConsistency c) {
    final delta = c.deltaPoints;
    return Container(
      key: const ValueKey('habits_consistency_card'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  'Consistency',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              InkWell(
                key: const ValueKey('habits_consistency_info'),
                borderRadius: BorderRadius.circular(12),
                onTap: _showConsistencyInfo,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.info_outline,
                    size: 15,
                    color: NotelColors.textSecondary,
                  ),
                ),
              ),
              const Spacer(),
              Flexible(
                child: Text(
                  'Last ${c.weeks} weeks',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(Icons.autorenew, size: 20, color: NotelColors.primary),
              const SizedBox(width: 8),
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: '${c.percent}',
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontSize: 34,
                      fontWeight: FontWeight.w600,
                      height: 1.0,
                    ),
                  ),
                  TextSpan(
                    text: '%',
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ]),
              ),
              const Spacer(),
              // Narrow screens scale the pill down rather than
              // clip its sentence.
              if (delta != null)
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: _consistencyDeltaPill(delta),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          _consistencyHeatmap(c),
          const SizedBox(height: 10),
          _consistencyLegend(),
        ],
      ),
    );
  }

  /// Consistency package — the change pill: up and success-colored
  /// when the last 30 days beat the 30 before, down and
  /// error-colored when they fall short, flat and secondary when
  /// they match.
  Widget _consistencyDeltaPill(int delta) {
    final up = delta > 0;
    final flat = delta == 0;
    final color = flat
        ? NotelColors.textSecondary
        : up
            ? NotelColors.success
            : NotelColors.error;
    return Container(
      key: const ValueKey('habits_consistency_delta'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            flat
                ? Icons.remove
                : up
                    ? Icons.arrow_upward
                    : Icons.arrow_downward,
            size: 12,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            flat
                ? 'Same as last month'
                : '${delta.abs()}% vs last month',
            maxLines: 1,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// Consistency package — the heatmap itself. The cell size is
  /// measured from the available width so the 16 columns always
  /// fit beside the weekday gutter, on a small phone as much as a
  /// tablet.
  Widget _consistencyHeatmap(HabitConsistency c) {
    const gutter = 16.0;
    const gap = 3.0;
    const rowLabels = {0: 'M', 2: 'W', 4: 'F'};
    return LayoutBuilder(builder: (context, constraints) {
      final raw =
          (constraints.maxWidth - gutter - gap * (c.weeks - 1)) / c.weeks;
      // On a very narrow screen the squares shrink rather than
      // overflow the card.
      final cell = raw.clamp(2.0, 18.0);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Month labels: a label sits over the first column whose
          // Monday-to-Sunday week opens a new month.
          SizedBox(
            height: 14,
            child: Row(children: [
              const SizedBox(width: gutter),
              for (var col = 0; col < c.weeks; col++) ...[
                if (col > 0) const SizedBox(width: gap),
                SizedBox(
                  width: cell,
                  child: Text(
                    _consistencyMonthLabel(c, col),
                    maxLines: 1,
                    overflow: TextOverflow.visible,
                    softWrap: false,
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 9,
                    ),
                  ),
                ),
              ],
            ]),
          ),
          const SizedBox(height: 2),
          for (var row = 0; row < 7; row++) ...[
            if (row > 0) const SizedBox(height: gap),
            Row(children: [
              SizedBox(
                width: gutter,
                child: Text(
                  rowLabels[row] ?? '',
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 9,
                  ),
                ),
              ),
              for (var col = 0; col < c.weeks; col++) ...[
                if (col > 0) const SizedBox(width: gap),
                _consistencyCell(c.days[col * 7 + row], cell),
              ],
            ]),
          ],
        ],
      );
    });
  }

  /// Consistency package — the month label over [col], or '' when
  /// that week does not open a new month.
  String _consistencyMonthLabel(HabitConsistency c, int col) {
    const names = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final monday = c.days[col * 7].date;
    if (col == 0) return names[monday.month - 1];
    final prev = c.days[(col - 1) * 7].date;
    return monday.month == prev.month ? '' : names[monday.month - 1];
  }

  /// Consistency package — one heatmap square.
  Widget _consistencyCell(HabitConsistencyDay day, double size) {
    final Color color;
    if (day.absent) {
      color = Colors.transparent;
    } else if (day.completed == 0) {
      color = NotelColors.textSecondary.withValues(alpha: 0.13);
    } else {
      final r = day.ratio;
      final alpha = r >= 1.0
          ? 1.0
          : r > 0.66
              ? 0.75
              : r > 0.33
                  ? 0.5
                  : 0.3;
      color = NotelColors.primary.withValues(alpha: alpha);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(size * 0.28),
        border: day.absent
            ? Border.all(color: NotelColors.surfaceHigh.withValues(alpha: 0.3))
            : null,
      ),
    );
  }

  /// Consistency package — the Less → More key under the heatmap.
  Widget _consistencyLegend() {
    const steps = [0.0, 0.3, 0.5, 0.75, 1.0];
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          'Less',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 9),
        ),
        const SizedBox(width: 5),
        for (final s in steps) ...[
          Container(
            width: 9,
            height: 9,
            margin: const EdgeInsets.only(right: 3),
            decoration: BoxDecoration(
              color: s == 0
                  ? NotelColors.textSecondary.withValues(alpha: 0.13)
                  : NotelColors.primary.withValues(alpha: s),
              borderRadius: BorderRadius.circular(2.5),
            ),
          ),
        ],
        const SizedBox(width: 2),
        Text(
          'More',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 9),
        ),
      ],
    );
  }

  /// Consistency package — what the number means, behind the info
  /// button, so the card itself stays a number and a grid.
  void _showConsistencyInfo() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          'Consistency',
          style: TextStyle(color: NotelColors.textPrimary),
        ),
        content: Text(
          'The share of your habit-days you finished over the last '
          '16 weeks. Every habit counts once a day from the day you '
          'created it, so adding a habit never counts against the '
          'days before it existed.\n\n'
          'Each square is one day, shaded by how much of that day you '
          'finished. The pill compares the last 30 days with the 30 '
          'before them.',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  /// Mosaic package (§2.5) — the dashed-border add button under
  /// the grid (and under the empty state): surface fill, centered
  /// label, tap opens the creation sheet ([_showCreateSheet]).
  Widget _addHabitButton() {
    return CustomPaint(
      // Fix round (Dex C8): the dashed stroke paints in the
      // FOREGROUND — as the background painter, the opaque Material
      // fill covered the stroke's inner half.
      foregroundPainter: _DashedRRectPainter(
        color: NotelColors.textSecondary.withValues(alpha: 0.45),
        radius: 16,
      ),
      child: Material(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _writing ? null : _showCreateSheet,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 16),
            alignment: Alignment.center,
            child: Text(
              '+ Add new routine habit...',
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 13,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// VC 100137 — the add flow's time chip: a schedule icon +
  /// 'Anytime' by default (Juno-signed label) or the picked time
  /// in the user's locale format, with a clear (✕) action when a
  /// time is set. Tapping opens the time picker ([_pickAddTime]).
  ///
  /// Mosaic package (§2.5): the chip now lives inside the creation
  /// sheet; [afterPick] lets the sheet refresh its own state after
  /// a pick or clear (the sheet's route does not rebuild on this
  /// screen's setState).
  Widget _addTimeChip({VoidCallback? afterPick}) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InputChip(
        key: const ValueKey('habit_add_time_chip'),
        avatar: Icon(
          Icons.schedule,
          size: 16,
          color: NotelColors.textSecondary,
        ),
        label: Text(
          _addTime == null ? kHabitAnytime : _addTime!.format(context),
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontSize: 12,
          ),
        ),
        backgroundColor: NotelColors.surfaceHigh.withValues(alpha: 0.1),
        onPressed: _writing
            ? null
            : () async {
                await _pickAddTime();
                afterPick?.call();
              },
        onDeleted: _addTime == null
            ? null
            : () {
                setState(() => _addTime = null);
                afterPick?.call();
              },
        deleteIconColor: NotelColors.textSecondary,
      ),
    );
  }

  /// Mosaic package (§2.6): the streak banner is a plain surface
  /// card — the app's [StreakFlame] (never an emoji or a stock
  /// flame icon), the count in primary text, the subtext in
  /// secondary text. (Replaces the pre-package orange gradient with
  /// warning-colored text.)
  Widget _streakBanner(int streak) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: NotelColors.surface,
      ),
      child: Row(
        children: [
          const StreakFlame(lit: true, size: 28),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$streak day streak!',
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  'You completed every habit $streak day${streak == 1 ? '' : 's'} in a row',
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Mosaic package (§2.6): the empty state's flame is the app's
  /// [StreakFlame] unlit (never an emoji), and its copy points at
  /// the add button below the state.
  Widget _emptyState() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const StreakFlame(lit: false, size: 48),
          const SizedBox(height: 16),
          Text(
            'No habits yet',
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Add your first daily routine below!',
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 13,
              height: 1.5,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  /// The 2-per-row card grid as rows of the body's single scroll
  /// list (§2.6 — no longer a separately scrolling region).
  List<Widget> _habitGridRows() {
    final rows = <Widget>[];
    for (var i = 0; i < _habits.length; i += 2) {
      if (i > 0) rows.add(const SizedBox(height: 10));
      final first = _habits[i];
      final second = i + 1 < _habits.length ? _habits[i + 1] : null;
      rows.add(Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _habitCard(first)),
          const SizedBox(width: 10),
          if (second != null)
            Expanded(child: _habitCard(second))
          else
            const Spacer(),
        ],
      ));
    }
    return rows;
  }

  /// Mosaic package (§2.3) — the habit card: tinted in the habit's
  /// own color (14% over the surface, 45% border), title +
  /// schedule line left, [StreakFlame] + count top-right in the
  /// habit color (always visible), the 9×7 mosaic, and the bottom
  /// check-in pill. Whole-card tap toggles today (D3); the pill is
  /// an additional toggle target whose tap wins its own region;
  /// the schedule row keeps its tap-to-edit-time InkWell; a
  /// long-press opens the edit sheet (§2.4). No delete button and
  /// no checked badge live on the card anymore.
  Widget _habitCard(HabitDto habit) {
    final checked = isHabitCheckedToday(habit);
    final streak = habitStreak(habit.logs);
    final color = habitColorFor(habit);
    final cells = habitMosaicCells(habit.logs, createdAt: habit.createdAt);
    return GestureDetector(
      // Card tap toggles today's log (native). The pill, the
      // schedule row, and the edit sheet each win their own gesture
      // region. While a write is in flight both gestures are
      // disabled entirely (Vera B3).
      onTap: _writing ? null : () => _toggleHabit(habit),
      onLongPress: _writing ? null : () => _showEditSheet(habit),
      child: Container(
        constraints: const BoxConstraints(minHeight: 100),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: Color.alphaBlend(
              color.withValues(alpha: 0.14), NotelColors.surface),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        habit.title,
                        style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          height: 16 / 13,
                        ),
                      ),
                      // The habit's scheduled time under the title,
                      // rendered for DISPLAY (locale format, e.g.
                      // `7:30 AM`; Anytime stays Anytime). The row
                      // is its own tap target opening the time
                      // editor (VC 100137) — an InkWell here wins
                      // the gesture arena over the card's toggle
                      // GestureDetector, so editing never toggles
                      // today's log.
                      InkWell(
                        key: ValueKey('habit_time_${habit.id}'),
                        onTap:
                            _writing ? null : () => _editHabitTime(habit),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.schedule,
                                size: 11,
                                color: NotelColors.textSecondary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                formatHabitTargetTimeForDisplay(
                                    habit.targetTime, context),
                                style: TextStyle(
                                  color: NotelColors.textSecondary,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                // Top-right streak badge (§2.3): the app's
                // StreakFlame + the count in the habit color,
                // visible whether or not today is done.
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StreakFlame(lit: streak > 0, size: 16),
                    const SizedBox(width: 3),
                    Text(
                      '$streak',
                      style: TextStyle(
                        color: color,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),
            _mosaic(cells, color),
            const SizedBox(height: 12),
            _checkInPill(habit, checked, color),
          ],
        ),
      ),
    );
  }

  /// The 9×7 mosaic (§2.2): 9 week-columns of 7 rounded squares in
  /// the helper's render order (oldest week left, Monday top).
  /// Completed = the habit color at full strength; missed = the
  /// habit color at 20% alpha in dark mode and 38% in light mode;
  /// absent (pre-creation / future) = the habit color at 6%
  /// alpha. The light-mode missed raise discharges Vera condition
  /// C-1: ship-stage captures measured the 20% missed cells
  /// within ~1.05:1 contrast of the 6% absent cells on light
  /// card tints (yellow and teal, 360/390px) — indistinguishable.
  /// Carries the package's ship marker key.
  Widget _mosaic(List<HabitMosaicCell> cells, Color color) {
    Color cellColor(HabitMosaicCellState state) => switch (state) {
          HabitMosaicCellState.completed => color,
          HabitMosaicCellState.missed =>
            color.withValues(alpha: NotelColors.isLight ? 0.38 : 0.20),
          HabitMosaicCellState.absent => color.withValues(alpha: 0.06),
        };
    return Row(
      key: const ValueKey('habits_mosaic_v1'),
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var col = 0; col < 9; col++)
          Column(
            children: [
              for (var row = 0; row < 7; row++) ...[
                if (row > 0) const SizedBox(height: 3),
                Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    color: cellColor(cells[col * 7 + row].state),
                  ),
                ),
              ],
            ],
          ),
      ],
    );
  }

  /// The card's bottom pill (§2.3): full-width, radius 999. Done →
  /// filled with the habit color, "✓ Done"; not done → white fill,
  /// "Check in". Both states take dark text (the mock's treatment,
  /// readable on every palette color and on white in both themes).
  /// The pill's InkWell wins its tap region over the card's toggle
  /// detector, so a pill tap toggles exactly once.
  Widget _checkInPill(HabitDto habit, bool checked, Color color) {
    const ink = Color(0xFF14141C);
    return Material(
      color: checked ? color : Colors.white,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: _writing ? null : () => _toggleHabit(habit),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 9),
          alignment: Alignment.center,
          // The tick overshoots and clicks into place instead of
          // appearing with the fill (micro_interactions.dart); the
          // label still reads "✓ Done" to screen readers through the
          // tick's own semantics.
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PopCheck(checked: checked, color: ink, size: 14),
              if (checked) const SizedBox(width: 3),
              Text(
                checked ? 'Done' : 'Check in',
                style: const TextStyle(
                  color: ink,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Paints a dashed rounded-rect border (the creation button's mock
/// treatment, §2.5) in front of its child (foreground painter, so
/// the button's fill cannot cover the stroke).
class _DashedRRectPainter extends CustomPainter {
  final Color color;
  final double radius;

  const _DashedRRectPainter({required this.color, required this.radius});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Offset.zero & size, Radius.circular(radius)));
    const dash = 6.0;
    const gap = 4.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end =
            distance + dash > metric.length ? metric.length : distance + dash;
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance = end + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedRRectPainter oldDelegate) =>
      color != oldDelegate.color || radius != oldDelegate.radius;
}
