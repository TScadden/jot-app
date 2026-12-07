import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/first_run_sync.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/reminder_alarm_sync.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/notification_diagnostics.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';

import 'test_helpers.dart';

/// Reminders train, item 2 (Dec 1, 2026): the open-loop arming
/// fix. Pins (a) the shared expected-slot definition, (c)
/// schedule-before-cancel ordering — an aborted sync can never
/// leave an enabled reminder disarmed, (d) verify-and-heal: the
/// startup resync throws instead of stamping its done-flag when
/// the reconcile failed or an enabled reminder is not actually
/// armed, and (f) the diagnostics card renders ids/counts/states
/// only — never a reminder title (Juno ruling).
void main() {
  ReminderModel model(Map<String, dynamic> row) =>
      ReminderModel.fromJson(row);

  Map<String, dynamic> fixedRow({
    int id = 9,
    String title = 'Take meds',
    bool enabled = true,
    int hour = 10,
    int minute = 0,
  }) =>
      {
        'id': id,
        'title': title,
        'type': 'FIXED',
        'fixedHour': hour,
        'fixedMinute': minute,
        'isEnabled': enabled,
        'daysOfWeekConfig': '',
      };

  Map<String, dynamic> intervalRow({
    int id = 9,
    bool enabled = true,
  }) =>
      {
        'id': id,
        'title': 'Water',
        'type': 'INTERVAL',
        'intervalHours': 2,
        'intervalMinutes': 0,
        'startHour': 8,
        'startMinute': 0,
        'endHour': 21,
        'endMinute': 0,
        'isEnabled': enabled,
        'daysOfWeekConfig': '',
      };

  group('(a) expectedReminderSlotIds — the shared definition', () {
    test('FIXED with no day configs → the daily slot {0}', () {
      expect(expectedReminderSlotIds(model(fixedRow())), {0});
      expect(expectedReminderPluginIds(model(fixedRow())), {113500});
    });

    test('FIXED with day configs but NONE enabled → {0} (the '
        'schedule path falls back to the daily slot; the '
        'expectation mirrors it)', () {
      final row = fixedRow()
        ..['daysOfWeekConfig'] = jsonEncode([
          {'dayOfWeek': 3, 'dayName': 'Tue', 'isEnabled': false, 'hour': 8, 'minute': 30},
        ]);
      expect(expectedReminderSlotIds(model(row)), {0});
    });

    test('FIXED custom days → {dayOfWeek per enabled day}', () {
      final row = fixedRow()
        ..['daysOfWeekConfig'] = jsonEncode([
          {'dayOfWeek': 3, 'dayName': 'Tue', 'isEnabled': true, 'hour': 8, 'minute': 30},
          {'dayOfWeek': 4, 'dayName': 'Wed', 'isEnabled': true, 'hour': 9, 'minute': 45},
          {'dayOfWeek': 2, 'dayName': 'Mon', 'isEnabled': false, 'hour': 9, 'minute': 0},
        ]);
      expect(expectedReminderSlotIds(model(row)), {3, 4});
      expect(expectedReminderPluginIds(model(row)), {113503, 113504});
    });

    test('INTERVAL 8:00→21:00 every 2h → {0..6}', () {
      expect(expectedReminderSlotIds(model(intervalRow())),
          {0, 1, 2, 3, 4, 5, 6});
    });

    test('INTERVAL with a zero interval → {}', () {
      final row = intervalRow()
        ..['intervalHours'] = 0
        ..['intervalMinutes'] = 0;
      expect(expectedReminderSlotIds(model(row)), isEmpty);
    });

    test('disabled → {} and out-of-range → {}', () {
      expect(expectedReminderSlotIds(model(fixedRow(enabled: false))),
          isEmpty);
      expect(expectedReminderSlotIds(model(fixedRow(id: 400))), isEmpty);
      expect(expectedReminderSlotIds(model(fixedRow(id: 0))), isEmpty);
    });
  });

  group('(c) schedule-before-cancel ordering', () {
    test('every schedule precedes every cancel, and the cancelled '
        'set is exactly the block minus the desired slots',
        () async {
      final fake = _RecordingService();
      await syncReminderAlarms(fake, model(intervalRow()));
      final firstCancel = fake.ops.indexWhere((o) => o.startsWith('cancel:'));
      final lastSchedule = fake.ops
          .lastIndexWhere((o) => o.startsWith('daily:'));
      expect(lastSchedule, greaterThanOrEqualTo(0));
      expect(firstCancel, greaterThan(lastSchedule),
          reason: 'no cancel may run before the schedules finish');
      final desired = expectedReminderPluginIds(model(intervalRow()));
      expect(fake.pending, desired);
      final cancelledIds = fake.ops
          .where((o) => o.startsWith('cancel:'))
          .map((o) => int.parse(o.substring(7)))
          .toSet();
      expect(cancelledIds, {
        for (var s = 0; s < 1500; s++)
          if (!desired.contains(113500 + s)) 113500 + s,
      });
    });

    test('ABORT SAFETY: a generation-guard abort mid-schedule '
        'leaves every previously armed slot armed and runs NO '
        'cancels (the convicted pre-fix failure)', () async {
      final fake = _RecordingService();
      final r = model(intervalRow());
      // Clean sync: all 7 slots armed.
      expect(await reconcileReminderAlarms(fake, [r]), isTrue);
      expect(fake.pending, expectedReminderPluginIds(r));
      fake.ops.clear();
      // Second pass: the guard answers true for the reconcile's
      // own check and the first schedule's check, then flips —
      // the pass aborts before its second schedule.
      var checks = 0;
      bool guard() {
        checks++;
        return checks <= 2;
      }

      final ok = await reconcileReminderAlarms(fake, [r],
          isStillCurrent: guard);
      expect(ok, isTrue, reason: 'a stale abort is quiet, not a failure');
      expect(fake.ops.where((o) => o.startsWith('cancel:')), isEmpty,
          reason: 'an aborted pass must never reach the cancels');
      expect(fake.pending, expectedReminderPluginIds(r),
          reason: 'all 7 desired slots are STILL armed after the abort');
    });
  });

  group('(d) verify-and-heal in performReminderResync', () {
    // TabsBackend's pull/profile caches are STATIC and
    // session-keyed, and every fixture here uses token 'tok' —
    // reset between cases so one case's cached profile cannot
    // leak into the next (the r35 harness rule).
    setUp(() => TabsBackend.debugResetSharedCaches());


    TabsBackend backendFor(List<Map<String, dynamic>> reminders) {
      final profile = <String, dynamic>{
        'reminders': jsonEncode(reminders),
      };
      return TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/habits') {
            return http.Response(jsonEncode({'habits': []}), 200);
          }
          return http.Response(
            jsonEncode({'profile': profile, 'entries': [], 'categories': []}),
            200,
          );
        }),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
    }

    SettingsStore settings() {
      // The check-in toggle OFF, so ReminderSync.syncAll touches
      // nothing but legacy cancels in these fixtures — the
      // reminder reconcile is the only scheduling actor.
      final map = <String, String>{
        'settings_checkin_reminder_enabled': 'false',
      };
      return SettingsStore.withStorage(
        read: (k) async => map[k],
        write: (k, v) async => map[k] = v,
        delete: (k) async => map.remove(k),
      );
    }

    test('a silently no-op schedule (plugin accepts, nothing '
        'lands) throws REMINDER_NOT_ARMED and the once-gate '
        'stamps NOTHING; the next launch retries and heals',
        () async {
      final fake = _RecordingService()..dropSchedules = true;
      final backend = backendFor([fixedRow()]);
      await expectLater(
        performReminderResync(
          backend: backend,
          settingsStore: settings(),
          notifications: fake,
        ),
        throwsA(isA<FirstRunSyncException>()
            .having((e) => e.code, 'code', 'REMINDER_NOT_ARMED')),
      );

      // Through the once-gate: the failure propagates and the
      // done-flag stays unstamped.
      final storeMap = <String, String>{};
      final gate = FirstRunReminderResync(
        store: _MemorySecureStore(storeMap),
        resync: () => performReminderResync(
          backend: backend,
          settingsStore: settings(),
          notifications: fake,
        ),
      );
      await expectLater(gate.runOnce(),
          throwsA(isA<FirstRunSyncException>()));
      expect(storeMap.containsKey(FirstRunReminderResync.doneKey),
          isFalse);
      // The plugin "recovers": the retry arms the reminder and
      // the gate stamps.
      fake.dropSchedules = false;
      expect(await gate.runOnce(), isTrue);
      expect(storeMap[FirstRunReminderResync.doneKey],
          FirstRunReminderResync.doneValue);
      expect(fake.pending, contains(113500));
    });

    test('a throwing schedule fails the reconcile → '
        'REMINDER_RECONCILE_FAILED', () async {
      final fake = _RecordingService()..failSchedules = true;
      await expectLater(
        performReminderResync(
          backend: backendFor([fixedRow()]),
          settingsStore: settings(),
          notifications: fake,
        ),
        throwsA(isA<FirstRunSyncException>().having(
            (e) => e.code, 'code', 'REMINDER_RECONCILE_FAILED')),
      );
    });

    test('a fully armed pending set passes clean', () async {
      final fake = _RecordingService();
      await performReminderResync(
        backend: backendFor([fixedRow()]),
        settingsStore: settings(),
        notifications: fake,
      );
      expect(fake.pending, contains(113500));
    });

    test('a DISABLED reminder missing from pending is not a '
        'failure (nothing is expected of it)', () async {
      final fake = _RecordingService()..dropSchedules = true;
      await performReminderResync(
        backend: backendFor([fixedRow(enabled: false)]),
        settingsStore: settings(),
        notifications: fake,
      );
    });
  });

  group('(f) NotificationDiagnosticsCard — ids only', () {
    setUp(() => TabsBackend.debugResetSharedCaches());

    TabsBackend backend() => TabsBackend(
          client: MockClient((request) async {
            return http.Response(
              jsonEncode({
                'profile': {
                  'reminders': jsonEncode([fixedRow()]),
                },
                'entries': [],
                'categories': [],
              }),
              200,
            );
          }),
          sessionStore: FakeSessionStore()..token = 'tok',
        );

    testWidgets('MISSING renders with the missing ids; the '
        'reminder TITLE never appears anywhere', (tester) async {
      final fake = _RecordingService(); // pending empty
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: NotificationDiagnosticsCard(
            service: fake,
            backend: backend(),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Notification diagnostics'), findsOneWidget);
      expect(find.text('Pending notifications: 0'), findsOneWidget);
      expect(find.text('Reminder 9: MISSING'), findsOneWidget);
      expect(find.text('Expected ids: 113500'), findsOneWidget);
      expect(find.text('Missing ids: 113500'), findsOneWidget);
      // Juno's hard rule: titles are banned from this card.
      expect(find.textContaining('Take meds'), findsNothing);
    });

    testWidgets('ARMED renders when every expected id is pending',
        (tester) async {
      final fake = _RecordingService()..pending.add(113500);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: NotificationDiagnosticsCard(
            service: fake,
            backend: backend(),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Pending notifications: 1'), findsOneWidget);
      expect(find.text('Pending ids: 113500'), findsOneWidget);
      expect(find.text('Reminder 9: ARMED'), findsOneWidget);
      expect(find.textContaining('Missing ids'), findsNothing);
      expect(find.textContaining('Take meds'), findsNothing);
    });

    testWidgets('an enabled reminder with an EMPTY expected slot '
        'set renders NO SLOTS, never ARMED (delta fix)',
        (tester) async {
      final fake = _RecordingService();
      final outOfRangeBackend = TabsBackend(
        client: MockClient((request) async {
          return http.Response(
            jsonEncode({
              'profile': {
                'reminders': jsonEncode([fixedRow(id: 400)]),
              },
              'entries': [],
              'categories': [],
            }),
            200,
          );
        }),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: NotificationDiagnosticsCard(
            service: fake,
            backend: outOfRangeBackend,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Reminder 400: NO SLOTS'), findsOneWidget);
      expect(find.text('Reminder 400: ARMED'), findsNothing);
      expect(find.textContaining('ARMED'), findsNothing);
    });

    testWidgets('a null profile renders a profile-unavailable '
        'line instead of Enabled reminders: none (delta fix)',
        (tester) async {
      final fake = _RecordingService();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: NotificationDiagnosticsCard(
            service: fake,
            backend: _NullProfileBackend(
              sessionStore: FakeSessionStore()..token = 'tok',
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Profile unavailable'), findsOneWidget);
      expect(find.text('Enabled reminders: none'), findsNothing);
    });
  });

  group('(f) Settings gate — Juno condition 2 (delta fix)', () {
    setUp(() => TabsBackend.debugResetSharedCaches());

    Future<void> pumpSettings(
      WidgetTester tester, {
      required bool devAccess,
    }) async {
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final pull = <String, dynamic>{
        'isUnlimited': false,
        'isAdmin': false,
        'nickname': 'Tyson',
        'tag': '1234',
        'profile': <String, dynamic>{'dev_access': devAccess},
        'insights': const [],
      };
      await tester.pumpWidget(MaterialApp(
        home: SettingsScreen(
          backend: _PullBackend(
            sessionStore: FakeSessionStore(),
            pull: pull,
          ),
          settingsStore: SettingsStore.withStorage(
            read: (k) async => null,
            write: (k, v) async {},
            delete: (k) async {},
          ),
          notificationService: FakeReminderNotificationService(),
          urlLauncher: (uri) async => true,
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('devAccess false → NotificationDiagnosticsCard '
        'is absent from SettingsScreen', (tester) async {
      await pumpSettings(tester, devAccess: false);
      expect(find.byType(NotificationDiagnosticsCard), findsNothing);
      expect(find.text('Notification diagnostics'), findsNothing);
    });

    testWidgets('devAccess true → NotificationDiagnosticsCard '
        'is present in the Developer Terminal', (tester) async {
      await pumpSettings(tester, devAccess: true);
      final entry = find.byKey(const ValueKey('developer_terminal_entry'));
      expect(entry, findsOneWidget);
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(NotificationDiagnosticsCard), findsOneWidget);
    });
  });
}

class _NullProfileBackend extends TabsBackend {
  _NullProfileBackend({super.sessionStore});

  @override
  Future<Map<String, dynamic>?> fetchProfile() async => null;
}

class _PullBackend extends TabsBackend {
  final Map<String, dynamic> pull;
  _PullBackend({super.sessionStore, required this.pull});

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pull;
}

/// A [ReminderNotificationService] that records its operation
/// order and keeps an honest pending set — with two failure
/// modes: [failSchedules] (schedule calls throw) and
/// [dropSchedules] (schedule calls return normally but nothing
/// lands — the silent no-op the verify-and-heal exists to catch).
class _RecordingService implements ReminderNotificationService {
  final List<String> ops = [];
  final Set<int> pending = {};
  bool failSchedules = false;
  bool dropSchedules = false;

  @override
  Future<void> initialize() async {
    ops.add('init');
  }

  @override
  Future<bool> areNotificationsEnabled() async => true;

  @override
  Future<bool> requestNotificationsPermission() async => true;

  @override
  Future<bool> canScheduleExact() async => true;

  @override
  Future<void> requestExactAlarmsPermission() async {}

  void _land(String op, int id) {
    ops.add('$op:$id');
    if (failSchedules) {
      throw const NotificationServiceException('SCHEDULE_FAILED');
    }
    if (!dropSchedules) pending.add(id);
  }

  @override
  Future<void> scheduleDaily({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required int hour,
    required int minute,
    required bool highImportance,
  }) async =>
      _land('daily', id);

  @override
  Future<void> scheduleOnce({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required DateTime when,
    required bool highImportance,
  }) async =>
      _land('once', id);

  @override
  Future<void> scheduleWeekly({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required int weekday,
    required int hour,
    required int minute,
    required bool highImportance,
  }) async =>
      _land('weekly', id);

  @override
  Future<void> scheduleStreakCountdownOnce({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required String channelDescription,
    required DateTime when,
    required DateTime countdownTo,
    required bool highImportance,
  }) async =>
      _land('countdown', id);

  @override
  Future<void> cancel(int id) async {
    ops.add('cancel:$id');
    pending.remove(id);
  }

  @override
  Future<List<int>> pendingRequests() async => pending.toList()..sort();
}

class _MemorySecureStore implements SecureStore {
  final Map<String, String> map;
  _MemorySecureStore(this.map);

  @override
  Future<String?> read(String key) async => map[key];

  @override
  Future<void> write(String key, String value) async {
    map[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    map.remove(key);
  }
}
