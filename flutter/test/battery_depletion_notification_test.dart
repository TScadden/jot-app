import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/battery_depletion_notification.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/settings_store.dart';

const channel = MethodChannel('dexterous.com/flutter/local_notifications');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SettingsStore settings;
  late Map<String, String> disk;
  final calls = <MethodCall>[];
  var permission = false;
  var current = true;
  var revokeDuringPermission = false;

  setUp(() {
    disk = {};
    settings = SettingsStore.withStorage(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    permission = false;
    current = true;
    revokeDuringPermission = false;
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FlutterLocalNotificationsPlatform.instance =
        AndroidFlutterLocalNotificationsPlugin();
    NotificationBootstrap.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'initialize':
          return true;
        case 'areNotificationsEnabled':
          if (revokeDuringPermission) current = false;
          return permission;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    NotificationBootstrap.debugReset();
  });

  test('honors disabled preference and OS notification permission', () async {
    final notifier = LocalBatteryDepletionNotifier(settings: settings);
    expect(await settings.getBatteryDepletionAlertsEnabled(), isTrue);
    await settings.setBatteryDepletionAlertsEnabled(false);
    permission = true;
    expect(await notifier.show(isCurrent: () => current), isFalse);
    expect(calls, isEmpty);

    await settings.setBatteryDepletionAlertsEnabled(true);
    permission = false;
    expect(await notifier.show(isCurrent: () => current), isFalse);
    expect(calls.where((call) => call.method == 'show'), isEmpty);
    expect(calls.where((call) => call.method.toLowerCase().contains('request')), isEmpty);
  });

  test('owner revocation during permission check prevents post', () async {
    final notifier = LocalBatteryDepletionNotifier(settings: settings);
    permission = true;
    revokeDuringPermission = true;
    expect(await notifier.show(isCurrent: () => current), isFalse);
    expect(calls.where((call) => call.method == 'show'), isEmpty);
  });

  test('allowed post is generic, private, and preserves shared bootstrap', () async {
    permission = true;
    final plugin = FlutterLocalNotificationsPlugin();
    await NotificationBootstrap.initialize(plugin);
    final notifier = LocalBatteryDepletionNotifier(plugin: plugin, settings: settings);
    expect(await notifier.show(isCurrent: () => current), isTrue);
    expect(calls.where((call) => call.method == 'initialize'), hasLength(1));
    final args = calls.singleWhere((call) => call.method == 'show')
        .arguments as Map<dynamic, dynamic>;
    expect(args['id'], LocalBatteryDepletionNotifier.notificationId);
    expect(args['title'], 'Energy Battery depleted');
    expect(args['body'], 'Your Energy Battery has reached zero.');
    expect(args['payload'], isEmpty);
    final details = args['platformSpecifics'] as Map<dynamic, dynamic>;
    expect(details['visibility'], NotificationVisibility.private.index);
    expect(details['channelId'], LocalBatteryDepletionNotifier.channelId);
  });
}
