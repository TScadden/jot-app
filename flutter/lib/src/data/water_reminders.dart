/// Water / Liquid Intake — "no drink logged in N hours" reminder
/// (ACCEPTANCE D5; SPEC water_reminders).
///
/// One pending one-shot at most, on the existing notification
/// machinery ([ReminderNotificationService.scheduleOnce]). On each
/// drink, settings change, and app open: cancel the pending water
/// reminder, then — if reminders are on, the feature is on, and
/// today's goal is not reached — arm one at (last drink today, or
/// now when nothing is logged yet) + interval, kept inside the
/// user's active window. A reminder never re-arms itself: the next
/// drink or app open does. At most [WaterStore.reminderDailyCap]
/// per day. Copy is a plain fact (D5).
///
/// The app has no separate quiet-hours setting; the user's active
/// window is the only time gate.
library;

import 'dart:async';

import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/data/water_store.dart';

class WaterReminders {
  /// Fixed notification id. Disjoint from every id owner in lib/:
  /// singles 1003/1004/7301/7302 (native keep-alive)/7303/7304/7305/
  /// 770001/770002, blocks 101500–699999, 700000–849999,
  /// 900000–1899999, 2000000–2999999.
  static const int notificationId = 7306;
  static const String channelId = 'water_reminders';

  final WaterStore store;
  final ReminderNotificationService notifications;
  final Duration debounce;

  WaterReminders({
    required this.store,
    required this.notifications,
    this.debounce = const Duration(seconds: 1),
  });

  Timer? _timer;
  bool _attached = false;

  /// The instant armed by the last successful [rearm], or null.
  DateTime? lastArmedAt;

  void attach() {
    if (_attached) return;
    _attached = true;
    store.addListener(_onStoreChanged);
  }

  void detach() {
    _attached = false;
    store.removeListener(_onStoreChanged);
    _timer?.cancel();
    _timer = null;
  }

  void _onStoreChanged() {
    if (!_attached) return;
    _timer?.cancel();
    _timer = Timer(debounce, () {
      _timer = null;
      unawaited(rearm().catchError((_) => null));
    });
  }

  /// The fire instant the rules give at [now], or null for "none".
  DateTime? nextFireAt(DateTime now) {
    final s = store.settings;
    if (!store.featureEnabled || !s.reminder.enabled) return null;
    if (store.today.goalHit) return null; // stops once goal reached
    final r = s.reminder;
    final interval = Duration(hours: r.intervalHours);
    final base = store.lastDrinkToday() ?? now;
    var fire = base.add(interval);
    final earliest = now.add(interval);
    // A drink long ago (or an app open after a gap): count from now.
    if (fire.isBefore(now)) fire = earliest;
    // Calendar construction for the window edges (DST-safe).
    final windowStart = DateTime(
      now.year,
      now.month,
      now.day,
      r.windowStartMinutes ~/ 60,
      r.windowStartMinutes % 60,
    );
    final windowEnd = DateTime(
      now.year,
      now.month,
      now.day,
      r.windowEndMinutes ~/ 60,
      r.windowEndMinutes % 60,
    );
    if (!windowEnd.isAfter(windowStart)) return null; // empty window
    if (fire.isBefore(windowStart)) fire = windowStart;
    if (fire.isAfter(windowEnd)) return null; // next app open re-arms
    if (!store.reminderAllowed(fire, now)) return null;
    return fire;
  }

  /// Cancels the pending reminder and arms the next one if the rules
  /// allow. Throws [NotificationServiceException] on a scheduling
  /// failure (callers on user-facing paths surface the code).
  Future<DateTime?> rearm({DateTime? now}) async {
    final at = now ?? store.now();
    // Cancel only what this store armed (no channel call when nothing
    // is pending and nothing will be armed).
    final hadPending = store.hasArmedReminderAfter(at);
    if (hadPending) {
      await notifications.cancel(notificationId);
      await store.forgetFutureReminders(at);
    }
    lastArmedAt = null;
    final fire = nextFireAt(at);
    if (fire == null) return null;
    if (!hadPending) await notifications.cancel(notificationId);
    await notifications.scheduleOnce(
      id: notificationId,
      title: WaterStrings.reminderTitle,
      body: WaterStrings.reminderBody(store.settings.reminder.intervalHours),
      channelId: channelId,
      channelName: WaterStrings.reminderChannelName,
      when: fire,
      highImportance: false,
    );
    await store.recordReminderArmed(fire);
    lastArmedAt = fire;
    return fire;
  }
}
