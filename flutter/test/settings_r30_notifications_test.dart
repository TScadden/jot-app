import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';

import 'settings_r29_test.dart' as r29;
import 'test_helpers.dart';

/// Records scheduleOnce copy/channel/importance per id (the base
/// fake records only the fire time) — the project-gate test's
/// RecordingFake pattern, for the check-in projection's pins.
class RecordingReminderFake extends FakeReminderNotificationService {
  final Map<int, ({String title, String body, String channelId, bool high})>
      onceDetails = {};

  RecordingReminderFake({super.enabled});

  @override
  Future<void> scheduleOnce({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required DateTime when,
    required bool highImportance,
  }) async {
    onceDetails[id] =
        (title: title, body: body, channelId: channelId, high: highImportance);
    await super.scheduleOnce(
      id: id,
      title: title,
      body: body,
      channelId: channelId,
      channelName: channelName,
      when: when,
      highImportance: highImportance,
    );
  }
}

/// Round 30 Step 1 — notification scheduling: pure scheduling math,
/// the ReminderSync arm/cancel matrix, and the Settings permission
/// gate (disclosure dialog BEFORE the system request; the toggle
/// flips only on grant — native checkAndToggle /
/// handleCheckInReminderToggle semantics).
void main() {
  group('scheduling math', () {
    test('nextDailyInstance: later today stays today, past rolls over',
        () {
      final now = DateTime(2026, 10, 12, 18, 30);
      expect(nextDailyInstance(now, 19, 0), DateTime(2026, 10, 12, 19));
      expect(nextDailyInstance(now, 4, 0), DateTime(2026, 10, 13, 4));
      // Exactly at the fire time counts as passed (native uses <=).
      expect(nextDailyInstance(DateTime(2026, 10, 12, 19), 19, 0),
          DateTime(2026, 10, 13, 19));
    });

    test('eventFireTime: 9 AM on the target date, null when past', () {
      final target =
          DateTime(2026, 10, 20, 15, 45).millisecondsSinceEpoch;
      expect(eventFireTime(target, DateTime(2026, 10, 12)),
          DateTime(2026, 10, 20, 9));
      expect(eventFireTime(target, DateTime(2026, 10, 20, 9, 30)), isNull);
      expect(eventFireTime(target, DateTime(2026, 10, 21)), isNull);
    });

    test('eventNotificationId is stable and in its own range', () {
      expect(eventNotificationId('abc'), eventNotificationId('abc'));
      expect(eventNotificationId('abc'),
          greaterThanOrEqualTo(700000));
      expect(eventNotificationId('abc'), lessThan(800000));
      expect(eventNotificationId('abc'),
          isNot(eventNotificationId('abd')));
    });
  });

  group('ReminderSync', () {
    test('arms enabled dailies at native times, cancels disabled',
        () async {
      final fake = FakeReminderNotificationService();
      await ReminderSync(fake).syncAll(
        habitEnabled: true,
        projectEnabled: false,
        checkInEnabled: true,
        eventEnabled: true,
        events: const [],
        now: DateTime(2026, 10, 12, 12),
      );
      // Habit daily fix: the aggregate habit reminder is no
      // longer a daily either — with no habits list fed it arms
      // nothing, and the legacy daily id is cancelled on every
      // sync (the gated 19:00 projection is pinned in
      // habit_daily_reminder_projection_test.dart).
      expect(fake.daily.containsKey(ReminderIds.habit), isFalse);
      expect(fake.cancelled, contains(ReminderIds.habit));
      expect(fake.daily.containsKey(ReminderIds.project), isFalse);
      expect(fake.cancelled, contains(ReminderIds.project));
      // VC 100138: check-in is no longer a daily — it is the
      // 20:00 one-shot projection. The legacy daily id is
      // cancelled on every sync and never re-armed as a daily.
      expect(fake.daily.containsKey(ReminderIds.checkIn), isFalse);
      expect(fake.cancelled, contains(ReminderIds.checkIn));
      expect(
          fake.once[checkInReminderIdForDate(DateTime(2026, 10, 12))],
          DateTime(2026, 10, 12, 20));
    });

    test('check-in reminder uses the Juno restyle strings and '
        'channel, as a 20:00 one-shot projection (VC 100138)',
        () async {
      final fake = RecordingReminderFake();
      await ReminderSync(fake).syncAll(
        habitEnabled: false,
        projectEnabled: false,
        checkInEnabled: true,
        eventEnabled: false,
        events: const [],
        now: DateTime(2026, 10, 12, 12),
      );
      final todayId = checkInReminderIdForDate(DateTime(2026, 10, 12));
      final details = fake.onceDetails[todayId];
      expect(details?.title, 'how are you feeling?');
      expect(details?.body, 'one tap is enough. whenever you\'re ready.');
      expect(details?.channelId, 'check_in_reminder');
      expect(details?.high, isTrue);
      expect(fake.once[todayId], DateTime(2026, 10, 12, 20));
      expect(fake.daily.containsKey(ReminderIds.checkIn), isFalse);
    });

    test('event counters: only future, active, count-down counters arm',
        () async {
      final fake = FakeReminderNotificationService();
      final future =
          DateTime(2026, 10, 20).millisecondsSinceEpoch;
      final past = DateTime(2026, 10, 1).millisecondsSinceEpoch;
      EventReminderRequest req(String id, int ms,
              {bool archived = false, bool up = false}) =>
          EventReminderRequest(
              counterId: id,
              name: id,
              targetDateMs: ms,
              isArchived: archived,
              isUp: up);
      await ReminderSync(fake).syncAll(
        habitEnabled: false,
        projectEnabled: false,
        checkInEnabled: false,
        eventEnabled: true,
        events: [
          req('future', future),
          req('past', past),
          req('archived', future, archived: true),
          req('up', future, up: true),
        ],
        now: DateTime(2026, 10, 12, 12),
      );
      expect(fake.once[eventNotificationId('future')],
          DateTime(2026, 10, 20, 9));
      expect(fake.once.containsKey(eventNotificationId('past')), isFalse);
      expect(
          fake.once.containsKey(eventNotificationId('archived')), isFalse);
      expect(fake.once.containsKey(eventNotificationId('up')), isFalse);
    });

    test('event counters: a delete-stamped counter never arms — '
        'archived, stamp-only, or both (unified predicate); clearing '
        'both marks (a restore) re-arms a future counter', () async {
      final fake = FakeReminderNotificationService();
      final future = DateTime(2026, 10, 20).millisecondsSinceEpoch;
      final stamp = DateTime(2026, 10, 19).millisecondsSinceEpoch;
      EventReminderRequest req(String id,
              {bool archived = false, int? deletedAt}) =>
          EventReminderRequest(
              counterId: id,
              name: id,
              targetDateMs: future,
              isArchived: archived,
              isUp: false,
              deletedAt: deletedAt);
      await ReminderSync(fake).syncAll(
        habitEnabled: false,
        projectEnabled: false,
        checkInEnabled: false,
        eventEnabled: true,
        events: [
          req('archivedOnly', archived: true),
          req('stampOnly', deletedAt: stamp),
          req('bothMarks', archived: true, deletedAt: stamp),
          req('restored'),
        ],
        now: DateTime(2026, 10, 12, 12),
      );
      for (final id in ['archivedOnly', 'stampOnly', 'bothMarks']) {
        expect(fake.once.containsKey(eventNotificationId(id)), isFalse,
            reason: '$id is non-active and must not arm');
        expect(fake.cancelled, contains(eventNotificationId(id)));
      }
      // The restored row (both marks cleared) arms at 9 AM on the
      // target day — the re-arm a Settings restore relies on.
      expect(fake.once[eventNotificationId('restored')],
          DateTime(2026, 10, 20, 9));
    });

    test('master event toggle off cancels counter alarms', () async {
      final fake = FakeReminderNotificationService();
      final future = DateTime(2026, 10, 20).millisecondsSinceEpoch;
      await ReminderSync(fake).syncAll(
        habitEnabled: false,
        projectEnabled: false,
        checkInEnabled: false,
        eventEnabled: false,
        events: [
          EventReminderRequest(
              counterId: 'future',
              name: 'future',
              targetDateMs: future,
              isArchived: false,
              isUp: false),
        ],
        now: DateTime(2026, 10, 12, 12),
      );
      expect(fake.once, isEmpty);
      expect(fake.cancelled, contains(eventNotificationId('future')));
    });

    test('permission off cancels everything', () async {
      final fake = FakeReminderNotificationService(enabled: false);
      final now = DateTime(2026, 10, 12, 12);
      await ReminderSync(fake).syncAll(
        habitEnabled: true,
        projectEnabled: true,
        checkInEnabled: true,
        eventEnabled: true,
        events: const [],
        now: now,
      );
      expect(fake.daily, isEmpty);
      expect(fake.once, isEmpty);
      expect(fake.cancelled, containsAll([1003, 1004, 770001]));
      // VC 100138: the whole projected check-in window is swept
      // on the permission-off path too.
      expect(fake.cancelled, containsAll(checkInReminderCancelIds(now)));
    });
  });

  group('Settings permission gate', () {
    SettingsStore store(Map<String, String> map) =>
        SettingsStore.withStorage(
          read: (k) async => map[k],
          write: (k, v) async => map[k] = v,
          delete: (k) async => map.remove(k),
        );

    Future<void> pumpToNotifications(
        WidgetTester tester,
        r29.FakeSettingsBackend backend,
        FakeReminderNotificationService notifs) async {
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            backend: backend,
            settingsStore: store(<String, String>{}),
            notificationService: notifs,
            urlLauncher: (uri) async => true,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'enabling a reminder with permission denied keeps it off',
        (tester) async {
      final backend = r29.FakeSettingsBackend()..pullBody = r29.pull();
      final notifs = FakeReminderNotificationService(
          enabled: false, grantOnRequest: false);
      await pumpToNotifications(tester, backend, notifs);
      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey('habit_reminder_toggle')),
          matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      // The disclosure dialog appears BEFORE any system request.
      expect(find.text('Allow notifications?'), findsOneWidget);
      expect(notifs.requestCount, 0);
      await tester.tap(find.byKey(const ValueKey('notif_allow_button')));
      await tester.pumpAndSettle();
      expect(notifs.requestCount, 1);
      // Denied: no profile push, toggle still off, no schedule armed.
      expect(backend.profilePushes, isEmpty);
      expect(notifs.daily, isEmpty);
      final sw = tester.widget<Switch>(find.descendant(
          of: find.byKey(const ValueKey('habit_reminder_toggle')),
          matching: find.byType(Switch)));
      expect(sw.value, isFalse);
    });

    testWidgets('grant after disclosure flips, pushes and schedules',
        (tester) async {
      final backend = r29.FakeSettingsBackend()..pullBody = r29.pull();
      final notifs = FakeReminderNotificationService(
          enabled: false, grantOnRequest: true);
      await pumpToNotifications(tester, backend, notifs);
      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey('habit_reminder_toggle')),
          matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('notif_allow_button')));
      await tester.pumpAndSettle();
      expect(backend.profilePushes,
          contains(equals({'habitReminderEnabled': true})));
      // Habit daily fix: enabling the toggle no longer stands up
      // the unconditional daily — the sync cancels the legacy id
      // and arms only the gated projection (this fake backend
      // serves no habits, so nothing projects).
      expect(notifs.daily.containsKey(ReminderIds.habit), isFalse);
      expect(notifs.cancelled, contains(ReminderIds.habit));
    });

    testWidgets('already-granted permission skips the dialog',
        (tester) async {
      final backend = r29.FakeSettingsBackend()..pullBody = r29.pull();
      final notifs = FakeReminderNotificationService(enabled: true);
      await pumpToNotifications(tester, backend, notifs);
      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey('habit_reminder_toggle')),
          matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(find.text('Allow notifications?'), findsNothing);
      expect(notifs.requestCount, 0);
      expect(backend.profilePushes,
          contains(equals({'habitReminderEnabled': true})));
    });

    testWidgets('Energy Battery switch saves locally and respects permission',
        (tester) async {
      final map = <String, String>{SettingsStore.batteryDepletionAlertsKey: 'false'};
      final backend = r29.FakeSettingsBackend()..pullBody = r29.pull();
      final notifs = FakeReminderNotificationService(
          enabled: false, grantOnRequest: false);
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            backend: backend,
            settingsStore: store(map),
            notificationService: notifs,
            urlLauncher: (uri) async => true,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
      final toggle = find.descendant(
          of: find.byKey(const ValueKey('battery_depletion_alerts_toggle')),
          matching: find.byType(Switch));
      expect(tester.widget<Switch>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('Allow notifications?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('notif_allow_button')));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, isFalse);
      expect(map[SettingsStore.batteryDepletionAlertsKey], 'false');
      expect(backend.profilePushes, isEmpty);
    });

    testWidgets('check-in denial shows the native denied explanation',
        (tester) async {
      final backend = r29.FakeSettingsBackend()..pullBody = r29.pull();
      // Check-in defaults ON in the store; seed it off so the tap is
      // an enable attempt.
      final map = <String, String>{
        SettingsStore.checkInReminderKey: 'false',
      };
      final notifs = FakeReminderNotificationService(
          enabled: false, grantOnRequest: false);
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            backend: backend,
            settingsStore: store(map),
            notificationService: notifs,
            urlLauncher: (uri) async => true,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey('checkin_reminder_toggle')),
          matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('notif_allow_button')));
      await tester.pumpAndSettle();
      expect(
          find.text(
              'Notifications are turned off on this phone, so the reminder cannot fire. You can turn them on in system settings.'),
          findsOneWidget);
      expect(map[SettingsStore.checkInReminderKey], 'false');
    });
  });
}
