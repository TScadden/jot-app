import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'appointment_prep.dart';
import 'notification_service.dart';
import 'progress_report.dart';

/// Appointment Prep Automation (Package B, Dec 2026) — the
/// notifications for an automatically prepared appointment
/// report. Mirrors [LocalWeeklyNotifier]'s machinery (channel
/// created here, plugin initialization joins the app-level
/// [NotificationBootstrap], posting never requests the
/// POST_NOTIFICATIONS permission, a failed post is silent), but
/// posts on the EXISTING appointment channel:
///
/// - channel `appointment_reminder` / 'Appointment reminders'
///   (the legacy single-date reminder's channel — the founder's
///   day-before appointment notification already lands here).
///
/// Two sends exist, each at most once per entry, ever (the
/// coordinator's state machine is the once-guard):
///
/// - READY: posted only when a report actually exists (truth
///   rule — no health content, private visibility, mirroring
///   the weekly notifier's discipline).
/// - FALLBACK: the legacy reminder's strings, byte-identical,
///   posted when generation is blocked (not entitled): the
///   honest "go export it yourself" reminder the legacy path
///   always sent.
///
/// Per-entry id = 840000 + (epochDay % 10000) — the disjoint
/// block ruled in the package contract (see
/// [appointmentNotificationId]).
abstract class AppointmentPrepNotifier {
  Future<void> initialize();

  /// Posts the report-ready notification for [entry]'s day.
  /// Returns whether a notification was actually posted.
  Future<bool> showReady(AppointmentPrepEntry entry);

  /// Posts the fallback reminder for [entry]'s day with the
  /// legacy strings, byte-identical. Returns whether a
  /// notification was actually posted.
  Future<bool> showFallbackReminder(AppointmentPrepEntry entry);

  /// Cancels any pending/posted notification for [notificationId]
  /// (prep delete + day-pass prune).
  Future<void> cancel(int notificationId);
}

class LocalAppointmentPrepNotifier implements AppointmentPrepNotifier {
  static const String channelId = 'appointment_reminder';
  static const String channelName = 'Appointment reminders';
  static const String channelDescription =
      'Shows when your appointment report is ready, or reminds you to export it.';

  static const String payload = appointmentPrepAutoMarker;

  // Ready copy (Package B; Juno-ruled final wording, Dec 1, 2026).
  static const String readyTitle = 'Your appointment report is ready';
  static const String readyBody = 'Tap to open Tabs to view it.';

  /// The legacy fallback reminder's title — byte-identical to
  /// the retired single-date path's scheduleOnce title. Do not
  /// edit without Juno: the fallback IS the legacy reminder.
  static const String fallbackTitle = 'Appointment tomorrow';

  static const _monthNames = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec'
  ];

  /// The legacy fallback reminder's body — byte-identical to the
  /// retired path: 'Your visit is on {Mon D}. Export your
  /// {TypeLabel} report so it is ready.'
  static String fallbackBody(AppointmentPrepEntry entry) {
    final day = entry.day;
    final dateLabel = day == null
        ? entry.dateIso
        : '${_monthNames[day.month - 1]} ${day.day}';
    final typeLabel = ReportFocus.fromKey(entry.identity.focusKey).label;
    return 'Your visit is on $dateLabel. '
        'Export your $typeLabel report so it is ready.';
  }

  static bool isAppointmentPrepPayload(String? payload) =>
      payload == LocalAppointmentPrepNotifier.payload;

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;

  factory LocalAppointmentPrepNotifier(
          {FlutterLocalNotificationsPlugin? plugin}) =>
      LocalAppointmentPrepNotifier._(
          plugin ?? FlutterLocalNotificationsPlugin());

  LocalAppointmentPrepNotifier._(this._plugin);

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  /// Idempotent. The `Appointment reminders` channel is created
  /// here (it already exists on devices that used the legacy
  /// reminder; re-creating an existing channel is a no-op).
  @override
  Future<void> initialize() async {
    if (_initialized) return;
    await _android?.createNotificationChannel(const AndroidNotificationChannel(
        channelId, channelName,
        description: channelDescription,
        importance: Importance.defaultImportance));
    if (NotificationBootstrap.initializationStarted) {
      await NotificationBootstrap.initialize(_plugin);
    } else {
      await _plugin.initialize(settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_tabs')));
    }
    _initialized = true;
  }

  Future<bool> _show(
      AppointmentPrepEntry entry, String title, String body) async {
    final day = entry.day;
    if (day == null) return false;
    try {
      await initialize();
      final enabled = await _android?.areNotificationsEnabled() ?? false;
      if (!enabled) return false;
      await _plugin.show(
          id: appointmentNotificationId(day),
          title: title,
          body: body,
          notificationDetails: const NotificationDetails(
              android: AndroidNotificationDetails(channelId, channelName,
                  channelDescription: channelDescription,
                  importance: Importance.defaultImportance,
                  priority: Priority.defaultPriority,
                  // No health content exists in either send, and the
                  // visibility stays private per the weekly
                  // notifier's precedent.
                  visibility: NotificationVisibility.private,
                  icon: 'ic_stat_tabs')),
          payload: payload);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> showReady(AppointmentPrepEntry entry) =>
      _show(entry, readyTitle, readyBody);

  @override
  Future<bool> showFallbackReminder(AppointmentPrepEntry entry) =>
      _show(entry, fallbackTitle, fallbackBody(entry));

  @override
  Future<void> cancel(int notificationId) async {
    try {
      await initialize();
      await _plugin.cancel(id: notificationId);
    } catch (_) {
      // Cancellation is best-effort: the entry state is the
      // durable fact, and a stale notification is the worst case.
    }
  }
}
