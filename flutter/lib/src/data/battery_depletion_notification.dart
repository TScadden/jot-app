import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'notification_service.dart';
import 'settings_store.dart';

/// The real zero transition is claimed by the Battery's owner-fenced store
/// before this posting-only service runs. This is not a scheduled or repeating
/// reminder, and never requests notification permission in the background.
abstract interface class BatteryDepletionNotifier {
  Future<bool> show({required bool Function() isCurrent});
}

class LocalBatteryDepletionNotifier implements BatteryDepletionNotifier {
  static const channelId = 'energy_battery_depletion';
  static const channelName = 'Energy Battery';
  static const channelDescription = 'Alerts when your Energy Battery runs out.';
  static const notificationId = 7319;
  static const title = 'Energy Battery depleted';
  static const body = 'Your Energy Battery has reached zero.';

  LocalBatteryDepletionNotifier({
    FlutterLocalNotificationsPlugin? plugin,
    SettingsStore? settings,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
       _settings = settings ?? SettingsStore();

  final FlutterLocalNotificationsPlugin _plugin;
  final SettingsStore _settings;

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  @override
  Future<bool> show({required bool Function() isCurrent}) async {
    try {
      if (!isCurrent() || !await _settings.getBatteryDepletionAlertsEnabled()) {
        return false;
      }
      if (!isCurrent()) return false;
      // Same bootstrap and permission gate as the other posting-only
      // notifications. Android's channel setting is respected by the OS.
      if (NotificationBootstrap.initializationStarted) {
        await NotificationBootstrap.initialize(_plugin);
      } else {
        await _plugin.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('ic_stat_tabs'),
          ),
        );
      }
      if (!isCurrent()) return false;
      final android = _android;
      if (android == null || await android.areNotificationsEnabled() != true) {
        return false;
      }
      if (!isCurrent()) return false;
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDescription,
          importance: Importance.defaultImportance,
        ),
      );
      // Check settings again after the asynchronous plugin calls; account
      // switches and revocation must not let an old observation post.
      if (!isCurrent() || !await _settings.getBatteryDepletionAlertsEnabled()) {
        return false;
      }
      if (!isCurrent()) return false;
      await _plugin.show(
        id: notificationId,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            channelName,
            channelDescription: channelDescription,
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            visibility: NotificationVisibility.private,
            icon: 'ic_stat_tabs',
          ),
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }
}
