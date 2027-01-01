// Daily Score background snapshot + scoring (founder amendment #2,
// Oct 20, 2026): "I think we make it so that it can just do it in the
// background. And then send a notification when the score is updated."
//
// ─────────────────────────────────────────────────────────────────────
// DESIGN
//
// A periodic WorkManager task (platform-deferred, Doze-aware — NOT
// clockwork; a 30-minute period is REQUESTED, founder directive,
// Oct 22, 2026) runs [DailyScoreBackgroundRunner] in a headless
// background isolate, with the app never opened:
//
// 1. GRANT GATE. Background Health Connect reads are a SEPARATE grant
//    (READ_HEALTH_DATA_IN_BACKGROUND), given in Health Connect
//    settings, never in the runtime permission request set
//    (HealthConnectService.requiredPermissions excludes it — team
//    rule). When the grant is KNOWN absent, the pipeline is OFF:
//    no capture, no scoring, no notification, no error surface —
//    foreground behavior is untouched.
// 2. SNAPSHOT. With the grant present, the runner runs the SHARED
//    due-days pass through its BACKGROUND door (Dec 1, 2026,
//    DESIGN §§3–4): non-forced, never the app-open bypass, never
//    forced (the Oct 22, 2026 Juno no-bypass / no-force
//    discipline stands), and — superseding the Oct 22 C1/C2
//    throttle holding for THIS door only, by the Dec 1
//    coordinator ruling — not governed by the shared 6h
//    throttle: per-day / per-type coverage watermarks decide
//    what is owed (a missed day+type is retried; a closed day
//    is not re-read), the pass includes workout sync (first,
//    awaited), and the 30-minute WorkManager cadence bounds
//    frequency. The capture's own post-capture engine run
//    carries the Amendment-#1 gate (today scores only when
//    complete). Plain foreground captures keep the 6h throttle
//    exactly as before. When a background pass does not run
//    (channel unreachable, or the pass fails), the wakes do the
//    past-day fallback (3) and the notification logic (4).
// 3. PAST-DAY FALLBACK. When the capture does not run (throttled
//    out, failed, or the HC channel unreachable from this isolate),
//    the runner may still score PAST days only (beforeDate: today)
//    from current store state — this is what lets a CSV import that
//    filled the store outside any capture produce its scores in the
//    background. It NEVER scores today without a snapshot that ran.
// 4. NOTIFICATION. If the run created any scores, exactly ONE
//    notification is posted, for the MOST RECENT newly scored day
//    (Otto's one-per-run ruling — no catch-up floods). An existing
//    score is never re-notified; the foreground refresh button path
//    has no notifier at all, so a manual refresh never notifies.
//    MF-9 GRANT GATE (Juno, correction round): the notification
//    additionally requires a VERIFIED granted state. When the
//    grant cannot be verified (channel unavailable, or the grant
//    read failed), the run may still compute scores from
//    already-stored data but posts NO notification.
//
// ─────────────────────────────────────────────────────────────────────
// THE CHANNEL REALITY (corrected Oct 22, 2026 — the NO_CHANNEL
// account this section used to carry is stale at this head)
//
// The Health Connect MethodChannel handlers now live in
// HealthConnectBridgePlugin (local plugin package
// flutter/plugins/health_connect_bridge): its onAttachedToEngine
// registers the channel on EVERY FlutterEngine in the process, and
// GeneratedPluginRegistrant registers the plugin on the WorkManager
// background engine as well as the main engine (see the plugin's
// header and flutter/pubspec.yaml's dependency note). HC calls
// from the background isolate therefore have a registered handler
// at this head. The runner STILL PROBES availability first and
// treats an unreachable channel exactly like a throttled capture
// (past-day fallback from store state; NO capture attempt, so the
// shared throttle is never poisoned by a capture that could not
// read) — the probe remains the guard for any engine where the
// handler does not answer. This is a documentation correction
// only: no background read behavior changed with it.
//
// Battery honesty: periodic WorkManager work is opportunistic.
// A 30-minute period is REQUESTED (founder directive, Oct 22,
// 2026); Android may batch or defer runs under Doze/app standby,
// so actual wakes may be far less frequent — the requested period
// is not a schedule guarantee and no run is promised every
// 30 minutes. No exact alarms, no wake locks.

import 'package:tabs_lab/src/data/device_diagnostics_upload.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:workmanager/workmanager.dart';

import 'appointment_prep_background.dart';
import 'correlation_refresh.dart';
import 'wear_companion_sync.dart';
import 'daily_score.dart';
import 'energy_battery_store.dart';
import 'hc_coverage_store.dart';
import 'weekly_report_background.dart';
import 'daily_score_sync.dart';
import 'health_capture_claim.dart';
import 'health_connect_service.dart';
import 'health_history_store.dart';
import 'health_history_sync.dart';
import 'log_entry_outbox.dart';
import 'notification_service.dart';
import 'workout_sync_store.dart';
import 'session_store.dart';
import 'tabs_day.dart';

/// yyyy-MM-dd in local time — the store's date format (same shape
/// as health_history_sync's private formatter).
String _dateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Workmanager registration + the background isolate entry point.
class DailyScoreBackgroundScheduler {
  static const String uniqueName = 'tabs-daily-score-background';
  static const String taskName = 'dailyScoreSnapshotAndScore';

  /// Requested cadence: every 30 minutes (founder directive,
  /// Oct 22, 2026). This is the period REQUESTED from the
  /// platform — see the battery-honesty note in the file header:
  /// actual runs are platform-deferred and are NOT guaranteed
  /// every 30 minutes.
  static const Duration period = Duration(minutes: 30);

  // Injectable bridge (unit tests): replaces the Workmanager
  // plugin calls so the requested frequency + existing-work
  // policy can be verified without a platform. Null in production.
  static Future<void> Function()? _initializeOverride;
  static Future<void> Function(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
  })? _registerPeriodicOverride;

  @visibleForTesting
  static void debugSetWorkmanagerBridge({
    required Future<void> Function() initialize,
    required Future<void> Function(
      String uniqueName,
      String taskName, {
      Duration? frequency,
      ExistingPeriodicWorkPolicy? existingWorkPolicy,
    }) registerPeriodic,
  }) {
    _initializeOverride = initialize;
    _registerPeriodicOverride = registerPeriodic;
  }

  @visibleForTesting
  static void debugResetWorkmanagerBridge() {
    _initializeOverride = null;
    _registerPeriodicOverride = null;
    _workStateReaderOverride = null;
    _scheduleStateRecorderOverride = null;
  }

  // HEART RIDER 3 (Dec 5, 2026, F5) — injectable seams for the
  // scheduled-state read-back (unit tests): replaces the bridge
  // state read and the diagnostics record so the verify's
  // repair + record behavior can be pinned without a platform.
  // Null in production.
  static Future<String> Function()? _workStateReaderOverride;
  static Future<void> Function(String code)?
      _scheduleStateRecorderOverride;

  @visibleForTesting
  static void debugSetWorkStateProbe({
    required Future<String> Function() readState,
    required Future<void> Function(String code) recordState,
  }) {
    _workStateReaderOverride = readState;
    _scheduleStateRecorderOverride = recordState;
  }

  /// Registers the periodic task (foreground call). The policy is
  /// `update` (Juno ruling, Oct 22, 2026, C6 — migration-critical):
  /// repeat registrations REPLACE the existing schedule, so the
  /// 30-minute period supersedes the previously registered 8-hour
  /// schedule on existing installs; the old `keep` policy made
  /// repeat registrations no-ops and would have retained the 8h
  /// schedule forever. `ExistingPeriodicWorkPolicy.update` is
  /// offered by the workmanager version resolved in this tree
  /// (workmanager 0.10.10 / platform interface 0.10.5, per
  /// pubspec.lock). Best-effort and silent: background scoring is
  /// an enhancement, and a scheduling failure must never surface
  /// in the foreground. Returns whether registration was issued
  /// without an error.
  static Future<bool> register() async {
    try {
      final initializeOverride = _initializeOverride;
      if (initializeOverride != null) {
        await initializeOverride();
      } else {
        await Workmanager().initialize(dailyScoreBackgroundDispatcher);
      }
      final registerOverride = _registerPeriodicOverride;
      if (registerOverride != null) {
        await registerOverride(
          uniqueName,
          taskName,
          frequency: period,
          existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        );
      } else {
        await Workmanager().registerPeriodicTask(
          uniqueName,
          taskName,
          frequency: period,
          existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        );
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// HEART RIDER 3 (Dec 5, 2026, F5) — scheduled-state
  /// read-back + repair, run on app start AFTER [register]
  /// (see [registerAndVerify], the app-start entry).
  ///
  /// The Dec 4 audit conviction this answers: registration was
  /// best-effort and silent, and NOTHING ever read the
  /// scheduled state back — a periodic work that WorkManager
  /// had dropped (or that never landed) was indistinguishable
  /// from a healthy schedule, and the only symptom was a Heart
  /// stamp going stale for hours. Now the state is observed on
  /// every start:
  /// - the bridge reports one coarse code for [uniqueName]
  ///   (ENQUEUED / RUNNING / BLOCKED / CANCELLED / FAILED /
  ///   NONE / UNKNOWN — codes only, ACCEPTANCE D1);
  /// - NONE or CANCELLED re-registers the periodic task (D2);
  /// - the OBSERVED code (pre-repair) is recorded into the
  ///   persisted capture diagnostics, so the Developer Terminal
  ///   card shows the state the start actually found (D2).
  /// Best-effort exactly like [register]: a read-back or repair
  /// failure never surfaces in the foreground and never blocks
  /// startup — the failure is recorded as UNKNOWN rather than
  /// swallowed silently (D3). Returns the observed code.
  static Future<String> verifyRegistration() async {
    var code = 'UNKNOWN';
    try {
      final reader = _workStateReaderOverride;
      code = reader != null
          ? await reader()
          : await HealthConnectService().dailyScoreWorkState();
      if (!HealthConnectService.dailyScoreWorkStateCodes.contains(code)) {
        code = 'UNKNOWN';
      }
    } catch (_) {
      code = 'UNKNOWN';
    }
    if (code == 'NONE' || code == 'CANCELLED') {
      await register();
    }
    try {
      final recorder = _scheduleStateRecorderOverride;
      if (recorder != null) {
        await recorder(code);
      } else {
        await HealthHistoryStore.instance.recordCaptureDiagnostics(
          failures: const {},
          succeeded: const {},
          atMs: DateTime.now().millisecondsSinceEpoch,
          backgroundScheduleStateCode: code,
        );
      }
    } catch (_) {
      // Recording is diagnostics-only; the observed code still
      // returns and startup proceeds (D3 posture).
    }
    return code;
  }

  /// The app-start entry (main.dart `_initScoreBackground`):
  /// register first, then verify — in that order, awaited as
  /// one fire-and-forget unit by the caller, so the read-back
  /// always observes the state this start's registration left
  /// behind and startup ordering is unchanged.
  static Future<void> registerAndVerify() async {
    await register();
    await verifyRegistration();
  }
}

/// The workmanager callback dispatcher. Top-level + vm:entry-point
/// so the background isolate can resolve it through the callback
/// cache; it must stay a tear-off of THIS function (passed to
/// [DailyScoreBackgroundScheduler.register]).
@pragma('vm:entry-point')
void dailyScoreBackgroundDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    DeviceDiagnosticsUpload.instance.enabled = true;
    if (task == DailyScoreBackgroundScheduler.taskName) {
      // Boundary migration (Vera condition 1): this background
      // isolate starts with a FRESH TabsDayBoundary singleton —
      // the foreground bootstrap's load() never ran here. Load
      // the persisted cutover BEFORE anything in this isolate
      // derives a Tabs day: the correlation refresh piggybacked
      // below is this isolate's delegate consumer, and it
      // PERSISTS day labels, so running it unloaded would label
      // every post-cutover 00:00–04:00 entry under the legacy
      // 04:00 rule forever. load() never throws by construction
      // and a failed storage read leaves the cutover null
      // (legacy for the session, nothing overwritten); the guard
      // is belt-and-braces so a load failure can never kill the
      // background task.
      try {
        await TabsDayBoundary.instance.load();
      } catch (_) {}
      await DailyScoreBackgroundRunner.production().runPeriodic();
      await runDailyScoreBackgroundPiggybacks();
    } else if (task == weeklyReportTaskName) {
      // The weekly check's own worker (Dec 27, 2026): it used to be
      // a piggyback at the tail of the branch above, where the
      // capture had already spent the worker's ~10-minute budget and
      // its generation was cut off every wake. Here it starts with
      // the whole budget. The boundary load is the same
      // belt-and-braces guard the periodic branch makes — this
      // isolate starts with a fresh TabsDayBoundary singleton.
      try {
        await TabsDayBoundary.instance.load();
      } catch (_) {}
      await WeeklyReportBackgroundRunner.production().run();
    } else if (task == watchRefreshTaskName) {
      await runWatchRefreshTask(inputData);
    }
    return true;
  });
}

/// The dispatcher's post-run piggybacks, in order, each with its
/// own failure guard: a piggyback failure must never fail the
/// background task, and must never skip the piggybacks after it.
/// Extracted from [dailyScoreBackgroundDispatcher] (WATCH V2,
/// Dec 9, 2026) so the chain is unit-testable through the
/// injectable seams below — production passes nothing and gets
/// the real singletons, exactly as the dispatcher always ran them.
///
/// - correlation: Phase 1, item 5 (spec §6) — after
///   capture/scoring settle, never on a new timer and never on
///   screen open.
/// - weekly: REMOVED Dec 27, 2026. The weekly report check now has
///   its own periodic task ([weeklyReportTaskName], dispatched
///   below), because behind a 7–8 minute capture it never had
///   enough of the worker's ~10-minute budget left to finish a
///   generation — see [WeeklyReportBackgroundScheduler].
/// - appointmentPrep: Appointment Prep Automation (Package B,
///   Dec 2026) — the due check on this same dispatcher (NO new
///   task registration); the first wake inside an armed entry's
///   due window generates its prepared report under its claim.
/// - wearPush: WATCH V2 (WS1) — after capture/scoring settle, the
///   wear companion push runs from THIS isolate
///   ([WearCompanionSync.pushTodayFromBackground] warms its
///   stores owner-bound first), so a score the background run
///   just computed reaches the watch without the app opening.
///   pushToday's internal failure isolation is preserved: a
///   channel error in the background engine is swallowed, never
///   a task failure, never a user-facing error.
@visibleForTesting
Future<void> runDailyScoreBackgroundPiggybacks({
  Future<void> Function()? correlation,
  Future<void> Function()? appointmentPrep,
  Future<void> Function()? wearPush,
}) async {
  try {
    await (correlation ??
        () => CorrelationRefresher.production().refreshIfStale())();
  } catch (_) {}
  try {
    await (appointmentPrep ??
        () => AppointmentPrepBackgroundRunner.production().run())();
  } catch (_) {}
  try {
    await (wearPush ??
        () => WearCompanionSync.instance.pushTodayFromBackground())();
  } catch (_) {}
}

/// Watch-initiated refresh (DESIGN.md §2.1, Dec 11, 2026): the
/// [watchRefreshTaskName] branch of the dispatcher — the one-off
/// run the phone's WatchRefreshListener enqueues per watch ask.
/// Loads the TabsDayBoundary first (the same belt-and-braces
/// guard as the periodic branch — this isolate starts with a
/// fresh singleton), then answers the ask with the task's input
/// data (`version` / `date` / `sourceNodeId`), wired to the real
/// capture runner and the real biometrics post. Every leg is
/// guarded: an ask failure never fails the background task.
/// The seams are for unit tests; production passes nothing.
@visibleForTesting
Future<void> runWatchRefreshTask(
  Map<String, dynamic>? inputData, {
  Future<void> Function()? loadBoundary,
  Future<void> Function(Map<String, dynamic>? inputData)? answer,
}) async {
  try {
    await (loadBoundary ?? () => TabsDayBoundary.instance.load())();
  } catch (_) {}
  try {
    await (answer ??
        (data) => WearCompanionSync.instance.answerWatchRefresh(
              inputData: data,
              runCapture: () async {
                final result = await DailyScoreBackgroundRunner.production().run();
                return (ran: result.captureRan, post: result.capturePost);
              },
            ))(inputData);
  } catch (_) {}
}

/// What one background run did — returned for tests and diagnostics;
/// the runner never throws, so a failed run is a value, not an error.
class DailyScoreBackgroundOutcome {
  /// Background grant state as far as this run could determine it.
  final bool? grantPresent;

  /// Whether the HC channel answered the availability probe from
  /// this isolate (false = background engine has no HC handlers;
  /// see the header's channel reality note).
  final bool channelAvailable;

  /// Whether a capture was attempted, and whether it ran (a false
  /// return means throttled or failed — either way the past-day
  /// fallback ran instead).
  final bool captureAttempted;
  final bool captureRan;
  final Future<bool>? capturePost;

  /// Days whose scores THIS run created, ascending.
  final List<String> newlyScoredDates;

  /// The day the single notification named, when one was posted.
  final String? notifiedDate;

  /// Why the run stopped early, when it did: 'grant-absent',
  /// 'owner-unverified' (H1-04: no session email could be
  /// resolved and the store's owner state is unverified — the
  /// run wrote nothing), 'no-session' (Periodic Background Sync
  /// FIX L: no session email and no recorded owner anywhere —
  /// the post-logout shape; the run wrote nothing), or 'error'.
  /// Null for a full run.
  final String? skippedReason;

  const DailyScoreBackgroundOutcome({
    this.grantPresent,
    this.channelAvailable = false,
    this.captureAttempted = false,
    this.captureRan = false,
    this.capturePost,
    this.newlyScoredDates = const [],
    this.notifiedDate,
    this.skippedReason,
  });
}

/// Posts the "your Daily Score is ready" notification. Abstract so
/// tests can record calls without the platform plugin.
abstract class DailyScoreReadyNotifier {
  Future<void> showScoreReady(String date, {int? score});
}

/// The production notifier (flutter_local_notifications).
///
/// PRIVACY (Juno Ruling 1, correction round): the score NUMBER is
/// never in the notification text — the notification is
/// tap-to-view only (the title plus "Tap to see your Daily Score
/// for {day}."). There is deliberately NO number-bearing body
/// variant in this class: a built number path must not ship as
/// one-flip dead code, so including the score in notification
/// text requires a NEW Juno review before any such code is
/// written. The Android notification visibility is private, so
/// the body is hidden on a secure lock screen.
class LocalDailyScoreReadyNotifier implements DailyScoreReadyNotifier {
  static const String channelId = 'daily_score_ready';
  static const String channelName = 'Daily Score';
  static const int notificationId = 7301;

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  final FlutterLocalNotificationsPlugin _plugin;
  final void Function(String date)? _onTap;
  bool _initialized = false;

  factory LocalDailyScoreReadyNotifier({
    FlutterLocalNotificationsPlugin? plugin,
    void Function(String date)? onTap,
  }) =>
      LocalDailyScoreReadyNotifier._(
        plugin ?? FlutterLocalNotificationsPlugin(),
        onTap,
      );

  LocalDailyScoreReadyNotifier._(this._plugin, this._onTap);

  /// A score notification's payload is exactly its date
  /// (yyyy-MM-dd) — anything else is not ours.
  static bool isScorePayload(String? payload) =>
      payload != null &&
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(payload);

  static String friendlyDate(String date) {
    final parsed = DateTime.tryParse(date);
    if (parsed == null) return date;
    return '${_months[parsed.month - 1]} ${parsed.day}';
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  /// Idempotent. In the foreground, pass [onTap] at construction to
  /// receive score-notification taps; the background isolate
  /// constructs without one (it only posts).
  ///
  /// Tap routing (V-1 correction, delta-2): the notifier does
  /// NOT install its own plugin response callback in the
  /// foreground — the app-level [NotificationBootstrap] owns
  /// plugin.initialize with the one dispatching callback, and this
  /// initialize only REGISTERS [_onTap] as the score-payload
  /// handler with it.
  ///
  /// The branch discriminates on this isolate's ROLE, which the
  /// construction already encodes: a notifier WITH [_onTap] is a
  /// foreground notifier, so it ALWAYS starts/joins the bootstrap
  /// — even when no bootstrap attempt is currently recorded (a
  /// previous bootstrap attempt that failed fast clears the
  /// bootstrap's in-flight guard, and taking the callback-less
  /// branch then would leave the whole session with no
  /// dispatching callback). The callback-less own-initialize is
  /// reserved strictly for a notifier WITHOUT [_onTap] — the
  /// background posting isolate, which only posts — and only
  /// when no bootstrap has started in this isolate; a no-callback
  /// notifier that finds a bootstrap in flight still joins it
  /// rather than wiping its callback.
  Future<void> initialize() async {
    if (_initialized) return;
    final onTap = _onTap;
    if (onTap != null) {
      NotificationBootstrap.registerScoreTapHandler(onTap);
    }
    await _android?.createNotificationChannel(
      const AndroidNotificationChannel(
        channelId,
        channelName,
        description: 'Lets you know when a new Daily Score is ready.',
        importance: Importance.defaultImportance,
      ),
    );
    if (onTap != null || NotificationBootstrap.initializationStarted) {
      await NotificationBootstrap.initialize(_plugin);
    } else {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_tabs'),
        ),
      );
    }
    _initialized = true;
  }

  /// The score payload the app was LAUNCHED with (terminated-state
  /// tap), or null. Foreground routing consumes this once at start.
  Future<String?> launchScorePayload() async {
    try {
      final details = await _plugin.getNotificationAppLaunchDetails();
      if (details?.didNotificationLaunchApp != true) return null;
      final payload = details?.notificationResponse?.payload;
      return isScorePayload(payload) ? payload : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> showScoreReady(String date, {int? score}) async {
    await initialize();
    // Tap-to-view only (Juno Ruling 1): the score number never
    // appears in notification text — [score] remains in the
    // interface for the runner's call and is intentionally not
    // rendered here. See the class doc before changing this.
    await _plugin.show(
      id: notificationId,
      title: 'Your Daily Score is ready',
      body: 'Tap to see your Daily Score for ${friendlyDate(date)}.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription:
              'Lets you know when a new Daily Score is ready.',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          // Juno hardening: the body is hidden on a secure lock
          // screen.
          visibility: NotificationVisibility.private,
          // Notification small icon (RECON-ICON.md): the Tabs
          // note silhouette drawable. This was the ONE details
          // object with no explicit icon — it inherited the
          // plugin's persisted init default, which is now the
          // same drawable; naming it explicitly keeps the icon
          // independent of persisted-default state in either
          // isolate (foreground or WorkManager background).
          icon: 'ic_stat_tabs',
        ),
      ),
      payload: date,
    );
  }
}

/// One background snapshot + scoring run. All dependencies are
/// injectable; [DailyScoreBackgroundRunner.production] wires the
/// real store / sync / service singletons of whichever isolate it
/// runs in (background isolates get their own instances over the
/// SAME persisted store, which is what shares the capture throttle).
class DailyScoreBackgroundRunner {
  final HealthHistoryStore _store;
  final Future<bool> Function() _hasBackgroundAccess;
  final Future<bool> Function() _probeChannel;
  final Future<({bool ran, Future<bool>? post})> Function(bool skipCapture)
      _runCapture;
  final Future<int> Function(String beforeDate) _scorePastDays;
  final DailyScoreReadyNotifier _notifier;
  final DateTime Function() _now;

  /// Resolves the stored session email for the account-bound
  /// warm (H1-04 part A — the CorrelationRefresher seam shape).
  /// Null in tests that do not exercise owner binding; production
  /// wires [SessionStore.readEmail].
  final Future<String?> Function() _readSessionEmail;

  /// Workout sync (Nov 27, 2026, DESIGN §3.1): warms the workout
  /// link store AND the log-entry outbox owner-bound in THIS
  /// isolate before the capture runs — the capture tail fires
  /// WorkoutSyncService here, and an unbound warm is the exact
  /// H1-04 wipe chain this file's run() doc describes. A seam
  /// (like [_readSessionEmail]) so unit tests never touch the
  /// real singletons' storage channels; production wires the
  /// real warms.
  final Future<void> Function(String? sessionEmail)
      _warmWorkoutSyncStores;

  factory DailyScoreBackgroundRunner({
    required HealthHistoryStore store,
    required Future<bool> Function() hasBackgroundAccess,
    required Future<bool> Function() probeChannel,
    Future<bool> Function()? runCapture,
    Future<({bool ran, Future<bool>? post})> Function(bool skipCapture)?
        runCaptureWithPost,
    required Future<int> Function(String beforeDate) scorePastDays,
    required DailyScoreReadyNotifier notifier,
    DateTime Function()? now,
    Future<String?> Function()? readSessionEmail,
    Future<void> Function(String? sessionEmail)? warmWorkoutSyncStores,
  }) =>
      DailyScoreBackgroundRunner._(
        store,
        hasBackgroundAccess,
        probeChannel,
        runCaptureWithPost ??
            (skip) async => (ran: !skip && await runCapture!(), post: null),
        scorePastDays,
        notifier,
        now ?? DateTime.now,
        readSessionEmail ?? () async => null,
        warmWorkoutSyncStores ?? (_) async {},
      );

  DailyScoreBackgroundRunner._(
    this._store,
    this._hasBackgroundAccess,
    this._probeChannel,
    this._runCapture,
    this._scorePastDays,
    this._notifier,
    this._now,
    this._readSessionEmail,
    this._warmWorkoutSyncStores,
  );

  factory DailyScoreBackgroundRunner.production() {
    final store = HealthHistoryStore.instance;
    final hc = HealthConnectService();
    final sync = HealthHistorySync.instance;
    return DailyScoreBackgroundRunner(
      store: store,
      hasBackgroundAccess: hc.hasBackgroundAccess,
      probeChannel: () async {
        try {
          return await hc.isAvailable();
        } catch (_) {
          return false;
        }
      },
      // Background Health Connect Sync (Dec 1, 2026, DESIGN
      // §§3–4, coordinator ruling): the BACKGROUND door of the
      // shared due-days pass — non-forced, not the app-open
      // bypass (Juno's no-bypass / no-force discipline is
      // preserved: this is a distinct intent, never
      // captureOnAppOpen, never force), and no longer governed
      // by the shared 6h throttle: per-day / per-type coverage
      // decides what is owed, and this task's 30-minute
      // WorkManager cadence bounds the frequency. The pass runs
      // the workout leg first and awaited under this runner's
      // grant gate + owner-bound warming above.
      //
      // Spikes input send (S2, Dec 12, 2026, DESIGN §4.1 trigger
      // 2): the same tick also runs the light today-only send,
      // after the capture settles (never overlapping its reads)
      // and awaited so the wake does not end before it does. The
      // send never throws and never changes the capture's result.
      //
      // Morning score latency (Jan 1, 2027): while today has no
      // score, the wake takes the SCORE DOOR instead of the full
      // pass — see [HealthHistorySync.backgroundShouldTakeScoreDoor].
      runCaptureWithPost: (skip) async => captureAndSendSpikeInput(sync,
          skipCapture: skip,
          scoreDoor: HealthHistorySync.backgroundShouldTakeScoreDoor(
            todayHasScore: (await store.readAll())[
                        _dateStr(DateTime.now())]
                    ?.hasMinimumScore ==
                true,
          )),
      // Daily Score server sync (Oct 28, 2026): past-day scores
      // computed in the background queue for upload exactly like
      // foreground ones. The queue is durable + owner-stamped, so
      // a background-computed record simply waits there for the
      // next flush trigger whose POST can land.
      scorePastDays: (beforeDate) =>
          DailyScoreEngine(store: store, scoreSync: DailyScoreSync.instance)
              .computeMissingScores(beforeDate: beforeDate),
      notifier: LocalDailyScoreReadyNotifier(),
      // H1-04 part A — the background isolate resolves the stored
      // session email exactly like the foreground bootstrap
      // (main.dart) so its warm is account-bound.
      readSessionEmail: () => SessionStore().readEmail(),
      // Workout sync (Nov 27, 2026): the capture this runner
      // drives fires WorkoutSyncService at its tail, which stages
      // through the outbox and links through the workout store —
      // both must be warmed owner-bound in this isolate first
      // (DESIGN §3.1 background obligations).
      warmWorkoutSyncStores: (sessionEmail) async {
        await WorkoutSyncStore.instance
            .warmFromDisk(currentEmail: sessionEmail);
        await LogEntryOutbox.instance
            .warmFromDisk(currentEmail: sessionEmail);
        // Background Health Sync (Dec 1, 2026): the due-days
        // pass reads its coverage marks from memory, so the
        // coverage store is warmed owner-bound here too,
        // before the pass can run in this isolate.
        await HcCoverageStore.instance
            .warmFromDisk(currentEmail: sessionEmail);
        // Energy Battery v1: warm the battery store owner-bound in the
        // background isolate before the 30-minute capture writes to it.
        await EnergyBatteryStore.instance
            .warmFromDisk(currentEmail: sessionEmail);
      },
    );
  }

  /// Shared composition for watch and periodic wakes. The light send keeps
  /// its S2 wait and runs even when the periodic wake skips a fresh capture.
  @visibleForTesting
  static Future<({bool ran, Future<bool>? post})> captureAndSendSpikeInput(
    HealthHistorySync sync, {
    bool skipCapture = false,
    bool scoreDoor = false,
  }) async {
    final flight = skipCapture
        ? null
        : sync.captureInBackgroundWithPost(scoreDoor: scoreDoor);
    final capture = flight?.capture ?? Future.value(false);
    final spikeInput = sync.sendTodaySpikeInput(after: capture);
    final ran = await capture;
    await spikeInput;
    return (ran: ran, post: flight?.post);
  }

  Future<Set<String>> _scoredDates() async {
    final days = await _store.readAll();
    return {
      for (final e in days.entries)
        if (e.value.hasMinimumScore) e.key,
    };
  }

  /// Runs the pipeline once. Never throws: background work fails
  /// silently by design (no nagging, no error states — the founder
  ///-facing surfaces stay foreground).
  Future<DailyScoreBackgroundOutcome> run() => _run(periodic: false);

  /// The scheduled wake rechecks freshness after acquiring the same claim
  /// as the watch. Keep the engine and claim alive through the tail receipt.
  Future<DailyScoreBackgroundOutcome> runPeriodic() async {
    try {
      return await withHealthCaptureClaim(() async {
        final run = await _run(periodic: true);
        await run.capturePost;
        return run;
      });
    } catch (_) {
      return const DailyScoreBackgroundOutcome(skippedReason: 'error');
    }
  }

  Future<DailyScoreBackgroundOutcome> _run({required bool periodic}) async {
    var captureAttempted = false;
    var captureRan = false;
    Future<bool>? capturePost;
    try {
      // H1-04 part A — resolve the stored session email BEFORE
      // warming, mirroring the foreground bootstrap (main.dart:
      // SessionStore().readEmail() then warmFromDisk(currentEmail:)).
      // Warming unbound loaded a populated blob with ownerEmail
      // null; this run's capture/score persists then re-stamped
      // that null over the blob, and the next foreground warm
      // treated the null-owner populated blob as foreign and
      // CLEARED it (fail-closed) — history + scores wiped. An
      // unreadable email resolves to null here, never an error.
      String? sessionEmail;
      try {
        sessionEmail = await _readSessionEmail();
      } catch (_) {
        sessionEmail = null;
      }
      await _store.warmFromDisk(currentEmail: sessionEmail);
      if (sessionEmail == null &&
          (!_store.isWarmed || _store.warmLoadedUnownedData)) {
        // Owner unverified, and this run must not write: either
        // the warm could not complete (transient read failure —
        // the blob's owner is unknowable this run; persist() is
        // gated off store-side, but a mid-run warm retry inside
        // the capture could still load the blob unbound), or the
        // warm adopted a populated blob with NO recorded owner,
        // whose data any persist would re-stamp ownerEmail: null
        // over — the exact wipe chain above. Abort the run's
        // writes entirely (no probe, no capture, no scoring):
        // background wakes are opportunistic and frequent, so
        // skipping one costs nothing and loses nothing. Design
        // choice: aborting the run over a store-level persist
        // block, because the capture/score paths interleave
        // reads and writes through shared singletons — a single
        // gate at the run's head is the least invasive shape
        // that guarantees no null re-stamp, and it leaves every
        // other warm/persist caller untouched.
        return const DailyScoreBackgroundOutcome(
          skippedReason: 'owner-unverified',
        );
      }
      // Periodic Background Sync (Dec 8, 2026, FIX L): no session
      // email resolved AND the store carries no recorded owner —
      // the post-logout / post-deletion shape (AccountActions
      // clears BOTH the session and this store), or a device that
      // has never signed in. There is no account to sync for, and
      // the app-level HC background grant survives logout, so
      // without this gate the wake would probe, capture, score,
      // and possibly post a score notification under no account
      // at all. Abort before any of it. The H1-04 (d2) shape is
      // untouched: a blob carrying a recorded owner (ownerEmail
      // != null) still proceeds under that owner when the session
      // read comes back null, and the owner-unverified abort above
      // keeps precedence for populated-unowned state. A transient
      // session-read failure against an EMPTY store costs one
      // skipped wake; the next wake retries.
      if (sessionEmail == null && _store.ownerEmail == null) {
        return const DailyScoreBackgroundOutcome(
          skippedReason: 'no-session',
        );
      }
      if (periodic) await _store.refreshFromDiskIfChanged();
      // Workout sync (Nov 27, 2026): warm the workout link store
      // + the log-entry outbox owner-bound in this isolate,
      // before the capture below can fire the workout sync at
      // its tail (see [_warmWorkoutSyncStores]). Past the
      // owner-unverified abort, so an unverifiable owner never
      // gets a warm that could bind or drop under the wrong
      // account. A warm failure must not fail the run — the
      // workout service itself fail-closes on an unwarmed store.
      try {
        await _warmWorkoutSyncStores(sessionEmail);
      } catch (_) {}
      // An empty store (fresh install, post-logout) is NOT an
      // early exit: the first-ever capture is exactly what fills
      // it, and every other path over an empty store is a no-op.
      final before = await _scoredDates();

      // Channel probe FIRST: it decides what the grant answer can
      // mean. With no channel (today's background-engine reality)
      // the grant is UNKNOWABLE — and the store-only fallback below
      // reads no Health Connect data at all, so it does not exercise
      // the background read grant and may proceed. With a channel,
      // a known-absent grant turns the whole pipeline off.
      final channelAvailable = await _probeChannel();
      bool? grant;
      if (channelAvailable) {
        try {
          grant = await _hasBackgroundAccess();
        } catch (_) {
          grant = null; // unknowable — same treatment as no channel
        }
        if (grant == false) {
          return DailyScoreBackgroundOutcome(
            grantPresent: false,
            channelAvailable: true,
            skippedReason: 'grant-absent',
          );
        }
      }

      final today = _dateStr(_now());
      if (channelAvailable) {
        final completion =
            periodic ? await _store.readCaptureCompletion() : null;
        final skipCapture = periodic &&
            isWatchRefreshCaptureFresh(completion, _now());
        captureAttempted = !skipCapture;
        final capture = await _runCapture(skipCapture);
        captureRan = capture.ran;
        capturePost = capture.post;
        if (!captureRan) {
          // The pass did not run (gated or failed): past days may
          // still score from store state; today may NOT (no
          // snapshot ran).
          await _scorePastDays(today);
        }
        // captureRan: the capture's own post-capture run already
        // applied the gate (today) + fallback (past days).
      } else {
        await _scorePastDays(today);
      }

      final after = await _scoredDates();
      final newly = after.difference(before).toList()..sort();
      String? notifiedDate;
      // MF-9: notify ONLY on a verified granted state. `grant`
      // is true only when the channel answered AND the grant read
      // returned granted; it is null whenever the grant could not
      // be verified (no channel, or the read threw) — the scores
      // above still stand, but no notification is posted.
      if (newly.isNotEmpty && grant == true) {
        notifiedDate = newly.last; // one notification, most recent
        final days = await _store.readAll();
        await _notifier.showScoreReady(
          notifiedDate,
          score: days[notifiedDate]?.dailyScore,
        );
      }
      return DailyScoreBackgroundOutcome(
        grantPresent: grant,
        channelAvailable: channelAvailable,
        captureAttempted: captureAttempted,
        captureRan: captureRan,
        capturePost: capturePost,
        newlyScoredDates: newly,
        notifiedDate: notifiedDate,
      );
    } catch (_) {
      return DailyScoreBackgroundOutcome(
        captureAttempted: captureAttempted,
        captureRan: captureRan,
        capturePost: capturePost,
        skippedReason: 'error',
      );
    }
  }
}
