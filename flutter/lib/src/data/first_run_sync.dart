import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/reminder_alarm_sync.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';

/// TAKEOVER Phase 4 — first-run reminder continuity (Ivy P0 §3.2).
///
/// Scheduled notifications live in the OLD package's plugin prefs +
/// AlarmManager registrations; none survive the package change, and
/// the production package starts with ZERO scheduled reminders. The
/// resync code already exists — `ReminderSync.syncAll` for the
/// Settings toggles + event counters, `reconcileReminderAlarms` for
/// user reminders — but today it only runs when the user opens
/// Settings / Reminders. This file runs it ONCE, automatically,
/// on the first run after install/update (and again right after a
/// migration import — see the Settings import action), so reminders
/// survive the switch without the user opening anything.
///
/// Failure rule: the done-flag is stamped ONLY after a fully
/// successful resync. A failed run (offline first launch, a failed
/// pull) leaves the flag unset and the next launch retries — the
/// resync itself is idempotent (schedules replace by plugin id,
/// cancels are repeat-safe), so retrying can never duplicate an
/// alarm.
class FirstRunSyncException implements Exception {
  final String code;
  const FirstRunSyncException(this.code);
  @override
  String toString() => 'FirstRunSyncException($code)';
}

/// The exactly-once gate around one resync callback.
class FirstRunReminderResync {
  /// Secure-storage flag key. Deliberately NOT a migration-bundle
  /// member: it records THIS install's resync, not user data, and
  /// must never travel between packages.
  /// v2: the Project Focus reminder moved from an unconditional
  /// daily schedule to a gated one-shot projection — upgraded
  /// devices must re-run the resync once so the stale daily alarm
  /// is cancelled (and any qualifying one-shots armed) without the
  /// user opening Settings.
  /// v3: the check-in reminder moved from an unconditional
  /// 4 AM daily schedule to a gated 8 PM one-shot projection —
  /// upgraded devices must re-run the resync once so the stale
  /// daily alarm is cancelled (and the 8 PM projection armed)
  /// without the user opening Settings.
  /// v4: the streak countdown notification joined the evening
  /// projection — upgraded devices must re-run the resync once
  /// so the countdown arms (and any same-evening check-in
  /// one-shot it replaces is dropped) without the user opening
  /// Settings.
  /// v5: the Tabs day boundary moved from 04:00 to midnight —
  /// upgraded devices must re-run the resync once so check-in
  /// reminders re-project under the new day-label semantics
  /// without the user opening Settings.
  /// v6: the habit daily reminder moved from an unconditional
  /// daily schedule to a gated 19:00 one-shot projection —
  /// upgraded devices must re-run the resync once so the stale
  /// daily alarm (id 1003) is cancelled (and the projection
  /// armed) without the user opening Settings.
  static const String doneKey = 'first_run_reminder_resync_v6';
  static const String doneValue = 'done';

  final SecureStore _store;
  final Future<void> Function() _resync;

  FirstRunReminderResync({
    SecureStore? store,
    required this._resync,
  }) : _store = store ?? const FlutterSecureStore();

  /// Runs the resync when this install has not completed one yet.
  /// Returns true when the resync ran (and the flag was stamped).
  /// A resync failure propagates and stamps nothing, so the next
  /// call retries. A flag READ failure is treated as "not done" —
  /// re-running an idempotent resync is harmless, skipping it is
  /// not.
  Future<bool> runOnce() async {
    String? flag;
    try {
      flag = await _store.read(doneKey);
    } catch (_) {
      flag = null;
    }
    if (flag == doneValue) return false;
    await _resync();
    try {
      await _store.write(doneKey, doneValue);
    } catch (_) {
      // The resync DID happen; a lost stamp only costs one
      // idempotent re-run on the next launch.
    }
    return true;
  }
}

/// The production resync: one fresh pull drives both halves.
///
/// - `ReminderSync.syncAll` inputs: the profile's habit / project /
///   event toggles + event counters (server-synced), the profile's
///   decoded focus tests (the Project Focus reminder gate, via
///   `SettingsProfileData.focusTests`), the pull's checked-in
///   Tabs-day labels (the check-in reminder gate, via
///   `SettingsProfileData.checkedInDayLabels`), the pull's
///   settled streak state (the streak-countdown gate, via
///   `SettingsProfileData.streakState`), the habits list from
///   `GET /api/habits` (the habit daily reminder gate — habits
///   live on their own endpoint, not in the pull; a failed read
///   projects from an empty list, which still cancels the legacy
///   daily alarm and arms nothing rather than firing on a guess)
///   and the LOCAL check-in toggle from [SettingsStore] — after a
///   migration import that toggle is the imported value, which is
///   why the import action runs this too.
/// - `reconcileReminderAlarms` inputs: the profile's `reminders`
///   blob, parsed with the Reminders screen's own parser.
///
/// Throws [FirstRunSyncException] (`PULL_FAILED` /
/// `PROFILE_FAILED`) when either read fails, and — since the
/// Reminders train (item 2) — `REMINDER_RECONCILE_FAILED` /
/// `REMINDER_NOT_ARMED` when the reminder reconcile reports a
/// failure or the post-reconcile pending read-back finds an
/// enabled reminder missing an expected slot (verify-and-heal;
/// see the end of the function). Crucially, a failed
/// reminders read NEVER reconciles against an empty list — that
/// would cancel every user-reminder alarm on a guess.
Future<void> performReminderResync({
  required TabsBackend backend,
  required SettingsStore settingsStore,
  required ReminderNotificationService notifications,
}) async {
  final owner = await backend.captureCoachActionSession().catchError((_) => null);
  final pull = await backend.fetchSyncPull();
  if (pull == null) {
    throw const FirstRunSyncException('PULL_FAILED');
  }
  final data = SettingsProfileData.fromPull(pull);
  final checkInEnabled = await settingsStore.getCheckInReminderEnabled();
  final habits = await backend.fetchHabitsOrNull() ?? const [];
  await ReminderSync(notifications).syncAll(
    habitEnabled: data.habitReminderEnabled,
    projectEnabled: data.projectReminderEnabled,
    checkInEnabled: checkInEnabled,
    eventEnabled: data.eventReminderEnabled,
    focusTests: data.focusTests,
    checkedInDayLabels: data.checkedInDayLabels,
    streakState: data.streakState,
    habits: habits,
    events: data.eventCounters
        .map(EventCounterItem.fromMap)
        .map((c) => EventReminderRequest(
              counterId: c.id,
              name: c.name,
              targetDateMs: c.targetDate,
              isArchived: c.isArchived,
              isUp: c.isUp,
              deletedAt: c.deletedAt,
            ))
        .toList(),
  );
  final profile = await backend.fetchProfile();
  if (profile == null) {
    throw const FirstRunSyncException('PROFILE_FAILED');
  }
  final rows = TabsBackend.decodeProfileList(profile['reminders']);
  final models = parseReminderModels(rows);
  final confirmed = confirmedReminderModels(profile);
  if (confirmed != null && owner != null) {
    await pruneConfirmedOrphanedReminderAlarms(notifications, confirmed,
        isStillCurrent: () async =>
            await backend.captureCoachActionSession() == owner);
  }
  // Verify-and-heal (Reminders train, item 2 fix spec (d) — the
  // open-loop arming fix). The pre-fix resync IGNORED the
  // reconcile's result: a fully failed reminder reconcile still
  // stamped the once-per-key done-flag, so the startup resync
  // never retried, and nothing ever read the pending set back.
  // Now: a reconcile that reports any failure throws
  // REMINDER_RECONCILE_FAILED, and after a clean reconcile the
  // pending ids are read back — every ENABLED in-range reminder
  // must actually hold every expected slot, or the resync throws
  // REMINDER_NOT_ARMED. Either throw leaves the done-flag
  // unstamped (see [FirstRunReminderResync.runOnce]), so the
  // next launch retries; the resync is idempotent, so retrying
  // can never duplicate an alarm.
  final reconciled = await reconcileReminderAlarms(notifications, models);
  if (!reconciled) {
    throw const FirstRunSyncException('REMINDER_RECONCILE_FAILED');
  }
  final pending = (await notifications.pendingRequests()).toSet();
  for (final r in models) {
    if (!r.isEnabled || !isReminderIdSchedulable(r.id)) continue;
    final missing =
        expectedReminderPluginIds(r).where((id) => !pending.contains(id));
    if (missing.isNotEmpty) {
      throw const FirstRunSyncException('REMINDER_NOT_ARMED');
    }
  }
}
