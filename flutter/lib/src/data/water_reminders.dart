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
/// Two time gates apply, in this order: the hard quiet hours
/// (founder rule, Dec 6, 2026 — never [00:00, 07:00) local,
/// whatever the settings say) and the user's active window.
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

  /// Quiet hours (founder rule, Dec 6, 2026): a water reminder
  /// never fires in [00:00, [quietHoursEndHour]:00) local time.
  /// Not a setting — a hard floor under every active window,
  /// including overnight windows that reach into the early hours.
  static const int quietHoursEndHour = 7;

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

  /// Serializes [rearm] (Dex fix round M9): rearms chain onto this
  /// future, so two `scheduleOnce` calls for the water reminder can
  /// never be in flight at once and a stale arm can never land after
  /// a newer cancel.
  Future<void> _rearmChain = Future<void>.value();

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
    // M9 (Juno item 34 — a reminder may fire only when its sentence
    // is true): a store change (a drink logged, tracking off, the
    // goal hit) invalidates the pending reminder NOW, not after the
    // debounce — the cancel is issued synchronously, before any
    // timer runs, so no previously armed notification remains armed
    // once a drink is logged. The re-arm below decides whether a
    // fresh one is warranted.
    unawaited(notifications.cancel(notificationId).catchError((_) {}));
    lastArmedAt = null;
    unawaited(store.forgetFutureReminders(store.now()).catchError((_) {}));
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
    // D5 / M10: once today's goal has been reached at any point
    // today, reminders stop for the rest of the Tabs day — the latch
    // survives later edits that drop the total back below the goal.
    if (store.today.goalHit || store.goalHitLatched(store.todayKey)) {
      return null;
    }
    final r = s.reminder;
    final interval = Duration(hours: r.intervalHours);
    final base = store.lastDrinkToday() ?? now;
    var fire = base.add(interval);
    final earliest = now.add(interval);
    // A drink long ago (or an app open after a gap): count from now.
    if (fire.isBefore(now)) fire = earliest;
    // Quiet hours (founder rule, Dec 6, 2026): a candidate inside
    // [00:00, 07:00) moves to 07:00 the same morning — the quiet
    // window's opening edge, the same clamp-to-open precedent the
    // active window applies at its start edge below — and then
    // flows through those window clamps unchanged. So it can land
    // later (the window's own start, when that is later than
    // 07:00) or not at all (when the window has already closed
    // by 07:00), but it never fires inside the night window and
    // never fires early as a make-up. Calendar construction
    // (DST-safe), like the window edges below.
    if (fire.hour < quietHoursEndHour) {
      fire = DateTime(fire.year, fire.month, fire.day, quietHoursEndHour);
    }
    // Calendar construction for the window edges (DST-safe).
    final windowStart = DateTime(
      now.year,
      now.month,
      now.day,
      r.windowStartMinutes ~/ 60,
      r.windowStartMinutes % 60,
    );
    var windowEnd = DateTime(
      now.year,
      now.month,
      now.day,
      r.windowEndMinutes ~/ 60,
      r.windowEndMinutes % 60,
    );
    // M17: an overnight window (end at or before the start, e.g.
    // 22:00–06:00) ends on the NEXT day. Only a zero-length window
    // (end exactly equal to start after the roll) is empty — that
    // cannot occur: equal edges roll to a full 24 h window.
    if (!windowEnd.isAfter(windowStart)) {
      windowEnd = DateTime(
        now.year,
        now.month,
        now.day + 1,
        r.windowEndMinutes ~/ 60,
        r.windowEndMinutes % 60,
      );
    }
    if (fire.isBefore(windowStart)) {
      // Overnight window, early hours: before today's start can
      // still be inside LAST night's window (which ends today).
      final lastNightEnd = DateTime(
        now.year,
        now.month,
        now.day,
        r.windowEndMinutes ~/ 60,
        r.windowEndMinutes % 60,
      );
      final overnight = r.windowEndMinutes <= r.windowStartMinutes;
      if (!(overnight && fire.isBefore(lastNightEnd))) {
        fire = windowStart;
      }
    }
    if (fire.isAfter(windowEnd)) return null; // next app open re-arms
    if (!store.reminderAllowed(fire, now)) return null;
    return fire;
  }

  /// Cancels the pending reminder and arms the next one if the rules
  /// allow. Throws [NotificationServiceException] on a scheduling
  /// failure (callers on user-facing paths surface the code).
  ///
  /// M9: calls are serialized — a rearm never starts until the
  /// previous one has fully settled, so `scheduleOnce` calls never
  /// overlap.
  Future<DateTime?> rearm({DateTime? now}) {
    final completer = Completer<DateTime?>();
    _rearmChain = _rearmChain.then((_) async {
      try {
        completer.complete(await _rearmImpl(now: now));
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<DateTime?> _rearmImpl({DateTime? now}) async {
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
