import 'package:flutter/foundation.dart';

import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';

/// Round 47 — keeps the device's local notifications in step with
/// the user-reminder list, mirroring native's AlarmManager semantics
/// (`notifications/` + `RemindersScreen` ground truth) for WHAT
/// fires when. Round 47 fix round (Vera B1/B2) — the plugin
/// notification ID scheme is NOT native's `id * 1000 + slot`: that
/// scheme collided with the Settings fixed ids (habit 1003, project
/// 1004 — reminder id 1 landed on 1000–1047), with the check-in id
/// 770001 (reminder id 770, slot 1), and with the event-counter
/// range 700000–799998 (any reminder id ≥ 700).
///
/// Fix-round scheme — a dedicated offset block per reminder:
/// `pluginId = 100000 + reminderId * 1500 + slotIndex`,
/// `slotIndex ∈ [0, 1500)`. Disjointness, by construction:
/// - Settings fixed ids 1003 / 1004 and check-in 770001: every
///   reminder block starts at ≥ 101500 (id 1) and the highest safe
///   block ends at 699999 (id 399), so neither fixed id is in any
///   block (1003/1004 are below the first block; 770001 is above
///   the last safe block).
/// - Event-counter range 700000–799998: the highest safe block
///   (id 399) is 698500–699999, strictly below 700000.
/// - Other reminders: blocks are 1500 wide and spaced 1500 apart,
///   so two distinct in-range reminder ids never share a plugin id.
/// A reminder id outside 1..399 is OUT OF RANGE: nothing is
/// scheduled or cancelled for it (never reach into a reserved
/// range), and an ENABLED out-of-range reminder surfaces the
/// non-blocking alarm note via [NotificationServiceException]
/// (`REMINDER_ID_OUT_OF_RANGE`) on the mutation path.
///
/// Slot semantics (unchanged from native):
/// - FIXED without custom days → 1 slot (index 0), daily at the
///   fixed time.
/// - FIXED with custom days → one weekly slot per ENABLED day,
///   slotIndex = the day's Calendar constant (SUNDAY=1 … SATURDAY=7).
/// - INTERVAL → one daily slot per computed time of day: start,
///   stepping the interval while ≤ end (empty when the interval
///   is 0); slotIndex = the slot's ordinal. Generation is capped
///   at [reminderSlotsPerReminder] slots (a 1-minute interval
///   across a full 24 h window is 1440, so real schedules fit).
/// - Cancel covers the reminder's WHOLE 1500-slot block.
///
/// Channel: `user_reminders` ("Reminders", HIGH importance —
/// [ReminderNotificationService] maps `highImportance: true` to
/// Importance.high), title `Reminder 🔔`, body = the reminder title.
///
/// Every function here may throw [NotificationServiceException];
/// callers MUST wrap them so a notification failure never fails the
/// save that triggered the sync (the reminder row is the source of
/// truth; the alarm is a side effect).

/// Native channel id for user reminders.
const String userReminderChannelId = 'user_reminders';

/// Native channel name for user reminders.
const String userReminderChannelName = 'Reminders';

/// Native notification title for user reminders.
const String userReminderNotificationTitle = 'Reminder 🔔';

/// Fix-round ID scheme: plugin ids live in a dedicated block of
/// this many slots per reminder, starting at
/// [reminderPluginIdOffset].
const int reminderPluginIdOffset = 100000;
const int reminderSlotsPerReminder = 1500;

/// Highest slot index inside one reminder's block.
const int reminderMaxSlot = reminderSlotsPerReminder - 1;

/// Highest reminder id whose block stays strictly below the
/// event-counter range (700000): id 399 → 698500–699999.
const int reminderMaxSchedulableId = 399;

/// Thrown inside a currency-guarded alarm sync when the caller's
/// `isStillCurrent` check reports the sync superseded mid-flight
/// (see [syncReminderAlarms]). Private to this library:
/// [reconcileReminderAlarms] converts it into a quiet abort, and
/// unguarded callers never trigger it.
class _StaleAlarmSync implements Exception {
  const _StaleAlarmSync();
}

/// Whether [reminderId]'s plugin-id block is provably disjoint
/// from every reserved range (see the file doc comment).
bool isReminderIdSchedulable(int reminderId) =>
    reminderId >= 1 && reminderId <= reminderMaxSchedulableId;

/// Plugin notification id for [reminderId]'s slot [slotIndex]:
/// `100000 + reminderId * 1500 + slotIndex`.
int reminderSlotId(int reminderId, int slotIndex) =>
    reminderPluginIdOffset + reminderId * reminderSlotsPerReminder + slotIndex;

/// The daily times an INTERVAL reminder fires at, as minutes since
/// midnight: start, stepping the interval while ≤ end. Empty when
/// the interval totals 0 minutes (native computes no slots then).
/// Capped at [reminderSlotsPerReminder] entries so a schedule can
/// never bleed past its own block (Vera B2).
List<int> intervalSlotMinutes(ReminderModel r) {
  final interval = r.intervalHours * 60 + r.intervalMinutes;
  if (interval <= 0) return const [];
  final start = r.startHour * 60 + r.startMinute;
  final end = r.endHour * 60 + r.endMinute;
  final out = <int>[];
  for (var t = start; t <= end && out.length < reminderSlotsPerReminder;
      t += interval) {
    out.add(t);
  }
  return out;
}

/// The slot indices [syncReminderAlarms] arms for [r] — the ONE
/// expected-state definition shared by the sync itself, the
/// startup verify-and-heal (`first_run_sync.dart`), and the
/// Developer Terminal diagnostics card (Reminders train, item 2
/// fix spec (a)). Mirrors the schedule rules exactly:
/// - FIXED with no enabled day → {0} (the daily slot);
/// - FIXED with enabled days → {dayOfWeek per enabled day}
///   (Calendar constants, SUNDAY=1 … SATURDAY=7);
/// - INTERVAL → {0..times.length−1} over [intervalSlotMinutes];
/// - disabled, or an id outside the schedulable range → {} —
///   nothing may be armed for it, so nothing is expected.
Set<int> expectedReminderSlotIds(ReminderModel r) {
  if (!r.isEnabled || !isReminderIdSchedulable(r.id)) return const {};
  if (r.type == 'INTERVAL') {
    final times = intervalSlotMinutes(r);
    return {for (var i = 0; i < times.length; i++) i};
  }
  final enabledDays = r.dayConfigs.where((d) => d.isEnabled).toList();
  if (enabledDays.isNotEmpty) {
    return {for (final d in enabledDays) d.dayOfWeek};
  }
  return const {0};
}

/// [expectedReminderSlotIds] as plugin notification ids (via
/// [reminderSlotId]) — the set the pending-requests read-back
/// must contain for [r] to count as ARMED.
Set<int> expectedReminderPluginIds(ReminderModel r) => {
      for (final slot in expectedReminderSlotIds(r))
        reminderSlotId(r.id, slot),
    };

/// Cancels every slot of [reminderId]'s whole block (0..1499).
/// An out-of-range id is a no-op: its computed block could reach
/// into a reserved range, and nothing was ever scheduled for it.
Future<void> cancelReminderAlarms(
    ReminderNotificationService service, int reminderId) async {
  if (!isReminderIdSchedulable(reminderId)) return;
  await service.initialize();
  for (var slot = 0; slot <= reminderMaxSlot; slot++) {
    await service.cancel(reminderSlotId(reminderId, slot));
  }
}

/// Full resync for one reminder: SCHEDULE BEFORE CANCEL
/// (Reminders train, item 2 fix spec (c) — the open-loop arming
/// fix). The desired slots ([expectedReminderSlotIds]) are
/// scheduled FIRST; only then is every OTHER slot in the block
/// cancelled. The pre-fix order (wipe the whole 1500-slot block,
/// schedule at the very end) meant any interruption between wipe
/// and schedule — a generation-guard abort, the 60 s task
/// timeout, a plugin stall — left an enabled reminder with ZERO
/// alarms and no trace. The invariant now: an aborted pass can
/// leave stale extras, never a disarmed enabled reminder.
/// A disabled reminder has no desired slots, so it ends up
/// cancel-only, as does a deleted one (callers use
/// [cancelReminderAlarms] directly for deletes).
///
/// Throws [NotificationServiceException] with code
/// `REMINDER_ID_OUT_OF_RANGE` when an ENABLED reminder's id is out
/// of range (≥ 400, or ≤ 0 for an id-less row): nothing is
/// scheduled for it, and the mutation caller surfaces the
/// non-blocking alarm note. A DISABLED out-of-range reminder is
/// cancel-only by definition, so it returns silently. The
/// out-of-range check stays FIRST, before any plugin touch.
///
/// Currency guard (toggle-wedge fix round 2, Vera): when the
/// caller supplies [isStillCurrent], it is consulted immediately
/// before EVERY schedule call below. A sync whose snapshot was
/// superseded while its plugin work was stalled — its queue
/// timeout already fired and a newer state has been saved since —
/// must never schedule from that stale snapshot: it aborts by
/// throwing [_StaleAlarmSync] instead. Cancels are deliberately
/// NOT guarded: cancelling a non-desired slot is idempotent, and
/// under schedule-before-cancel an abort simply skips the
/// remaining cancels — the desired slots already scheduled (and
/// any previously armed ones) stay armed.
Future<void> syncReminderAlarms(
  ReminderNotificationService service,
  ReminderModel r, {
  bool Function()? isStillCurrent,
}) async {
  void requireCurrent() {
    if (isStillCurrent != null && !isStillCurrent()) {
      throw const _StaleAlarmSync();
    }
  }

  if (!isReminderIdSchedulable(r.id)) {
    if (r.isEnabled) {
      throw const NotificationServiceException('REMINDER_ID_OUT_OF_RANGE');
    }
    return;
  }
  await service.initialize();
  final desired = expectedReminderSlotIds(r);
  if (r.isEnabled) {
    if (r.type == 'INTERVAL') {
      final times = intervalSlotMinutes(r);
      for (var i = 0; i < times.length; i++) {
        requireCurrent();
        await service.scheduleDaily(
          id: reminderSlotId(r.id, i),
          title: userReminderNotificationTitle,
          body: r.title,
          channelId: userReminderChannelId,
          channelName: userReminderChannelName,
          hour: times[i] ~/ 60,
          minute: times[i] % 60,
          highImportance: true,
        );
      }
    } else {
      final enabledDays = r.dayConfigs.where((d) => d.isEnabled).toList();
      if (enabledDays.isNotEmpty) {
        for (final d in enabledDays) {
          requireCurrent();
          await service.scheduleWeekly(
            id: reminderSlotId(r.id, d.dayOfWeek),
            title: userReminderNotificationTitle,
            body: r.title,
            channelId: userReminderChannelId,
            channelName: userReminderChannelName,
            weekday: d.dayOfWeek,
            hour: d.hour,
            minute: d.minute,
            highImportance: true,
          );
        }
      } else {
        requireCurrent();
        await service.scheduleDaily(
          id: reminderSlotId(r.id, 0),
          title: userReminderNotificationTitle,
          body: r.title,
          channelId: userReminderChannelId,
          channelName: userReminderChannelName,
          hour: r.fixedHour,
          minute: r.fixedMinute,
          highImportance: true,
        );
      }
    }
  }
  // Cancel every slot that is NOT desired — after the schedules,
  // never before (see the doc above). Desired slots are never
  // cancelled here: cancelling one would disarm what this pass
  // just armed.
  for (var slot = 0; slot <= reminderMaxSlot; slot++) {
    if (desired.contains(slot)) continue;
    await service.cancel(reminderSlotId(r.id, slot));
  }
}

/// Full alarm reconcile across ALL [reminders] (Vera B4): every
/// reminder is resynced in turn, so a surviving row that shared a
/// (duplicate or id-less) blob id with a just-deleted row gets its
/// alarms rescheduled after the delete's cancel wiped the shared
/// block. Per-reminder failures are isolated — one bad reminder
/// never stops the rest — and the return value reports whether
/// every reminder synced cleanly (false → the caller surfaces the
/// non-blocking alarm note on the mutation path; the load path
/// ignores it by design).
///
/// When [isStillCurrent] is supplied it is checked before each
/// reminder in the loop and forwarded to [syncReminderAlarms],
/// which checks it again immediately before every schedule call.
/// The moment it reports false the reconcile aborts quietly
/// (returning the failures accumulated so far): a superseded
/// reconcile must never schedule, and the state that superseded
/// it has its own reconcile queued or already run.
Future<bool> reconcileReminderAlarms(
  ReminderNotificationService service,
  Iterable<ReminderModel> reminders, {
  bool Function()? isStillCurrent,
}) async {
  var allOk = true;
  for (final r in reminders) {
    if (isStillCurrent != null && !isStillCurrent()) return allOk;
    try {
      await syncReminderAlarms(service, r, isStillCurrent: isStillCurrent);
    } on _StaleAlarmSync {
      return allOk;
    } catch (e) {
      allOk = false;
      // No longer silent (Reminders train, item 2 fix spec (e)):
      // the failure is logged with the reminder ID and the
      // exception CODE only — never the reminder title, never
      // notification body text, never an exception message that
      // could embed either (Juno ruling, Dec 1, 2026; the
      // Workout diagnostics precedent). Still isolated per
      // reminder: one bad reminder never stops the rest.
      debugPrint('ReminderAlarmSync failed: reminder ${r.id}, '
          'code ${e is NotificationServiceException ? e.code : 'UNEXPECTED'}');
    }
  }
  return allOk;
}


/// Use only a complete, confirmed server profile for a missing-row sweep.
/// Missing/malformed/unknown reminder rows are not proof of deletion.
List<ReminderModel>? confirmedReminderModels(Map<String, dynamic> profile) {
  if (!profile.containsKey('reminders')) return null;
  final raw = decodeConfirmedUserLists(profile['reminders']);
  if (raw == null || raw.any((row) => row is! Map<String, dynamic>)) {
    return null;
  }
  final models = parseReminderModels(raw.cast<Map<String, dynamic>>());
  if (models.length != raw.length ||
      models.any((row) => !isReminderIdSchedulable(row.id))) {
    return null;
  }
  return models;
}

/// This range belongs exclusively to user-reminder plugin alarms.
/// Do not inspect notification text, touch event/check-in/appointment
/// ids, or cancel any slot still expected by the live profile.
bool isUserReminderPluginId(int id) =>
    id >= reminderSlotId(1, 0) &&
    id <= reminderSlotId(reminderMaxSchedulableId, reminderMaxSlot);

Future<void> pruneConfirmedOrphanedReminderAlarms(
  ReminderNotificationService service,
  List<ReminderModel> confirmed, {
  required Future<bool> Function() isStillCurrent,
}) async {
  final expected = {
    for (final row in confirmed) ...expectedReminderPluginIds(row),
  };
  if (!await isStillCurrent()) return;
  final pending = await service.pendingRequests();
  for (final id in pending.toSet()) {
    if (!isUserReminderPluginId(id) || expected.contains(id)) continue;
    // A sign-out or more recent local save can supersede the list
    // between the pending read and any individual cancellation.
    if (!await isStillCurrent()) return;
    await service.cancel(id);
  }
}
