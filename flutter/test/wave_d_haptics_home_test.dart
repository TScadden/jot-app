import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/badge_store.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/streak_engine.dart' show tabsDayStr;
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';

import 'test_helpers.dart';

/// Wave D — D2c (SCORECARD-11 §4 item 2): the Daily Summary
/// completion haptic. Drives the REAL HomeScreen with the
/// celebration repro harness shape (mock backend whose attested
/// plan is empty plus today's feeling check-in, so Home's own
/// load evaluation fires the completion watcher exactly once):
/// the completion fires exactly one light haptic; a Home whose
/// day is NOT complete fires none — never on app open, a timer,
/// or a reminder.

class _FakeHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: HcReadProbeOutcome.ok,
        persistedConnected: true,
      );

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12);
    return [HrSample(timeMs: noon.millisecondsSinceEpoch, bpm: 74)];
  }

  @override
  Future<int?> readActiveCalories(String dateStr) async => 159;

  @override
  Future<int?> readSleepMinutes(String dateStr) async => 510;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    return const [];
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async {
    return const [];
  }
}

MockClient _mockWeather() => MockClient((request) async {
      if (request.url.host == 'ipinfo.io') {
        return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}', 200);
      }
      return http.Response(
          '{"current":{"temperature_2m":61.0,"weather_code":2,"is_day":1}}',
          200);
    });

/// [complete] = today's feeling check-in exists (the day completes
/// on load evaluation); otherwise the plan is equally empty but no
/// check-in exists, so the day never completes.
MockClient _mockBackend({required bool complete}) {
  final now = DateTime.now();
  final checkInTs =
      DateTime(now.year, now.month, now.day, 0, 30).millisecondsSinceEpoch;
  final entries = <Map<String, dynamic>>[
    if (complete)
      {
        'id': 200,
        'categoryId': 6,
        'body': 'Feeling: 2/5 Today',
        'chips': '["Daily Ranking"]',
        'manualText': '',
        'timestamp': checkInTs,
      },
  ];
  return MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'entries': entries,
          'categories': [
            {'id': 1, 'name': 'Symptoms'},
            {'id': 4, 'name': 'Goals & Habits'},
            {'id': 6, 'name': 'Mood & Energy'},
            {'id': 8, 'name': 'Medication'},
          ],
          'profile': {
            'currentStreak': 29,
            'bestStreak': 29,
            'medications': <dynamic>[],
            'reminders': <dynamic>[],
          },
          'isUnlimited': true,
          'isAdmin': false,
        }),
        200,
      );
    }
    if (request.url.path == '/api/habits') {
      return http.Response('{"habits":[]}', 200);
    }
    if (request.url.path == '/api/sync/entries') {
      return http.Response('{}', 200);
    }
    return http.Response('not found', 404);
  });
}

class _Repo extends HealthRepository {
  _Repo({required super.hc, required super.backend});

  @override
  Future<
      ({
        bool succeeded,
        int? current,
        int? best,
        String? stateJson,
        int? purchasedFreezes
      })> loadStreakRecord() async {
    return (
      succeeded: true,
      current: 29,
      best: 29,
      stateJson: null,
      purchasedFreezes: null,
    );
  }

  @override
  Future<bool> pushStreakRecord(int current, int best, String stateJson,
      {int? purchasedFreezes}) async {
    return true;
  }
}

Future<void> _pumpReal(WidgetTester tester, {int rounds = 12}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  // Intraday gate harness (Dec 4, 2026): fail the HC channel fast so
  // the background capture's sequential walk leaves no timers pending.
  setUp(mockHealthConnectUnavailable);
  group('D2c Daily Summary completion haptic (Home level)', () {
    late String todayStr;
    late GlobalKey<NavigatorState> navKey;
    var haptics = 0;

    setUp(() {
      haptics = 0;
      navKey = GlobalKey<NavigatorState>();
      StreakCelebrationService.instance.debugReset();
      TabsDayBoundary.instance.debugCutoverAt = DateTime(2026, 11, 1);
      TabsBackend.debugResetSharedCaches();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics++;
        return null;
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => call.method == 'readAll' ? <String, String>{} : null,
      );
      final disk = <String, String>{};
      LogEntryOutbox.instance.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async {
          disk[k] = v;
        },
        delete: (k) async {
          disk.remove(k);
        },
      );
      LogEntryOutbox.instance.debugReset();
      final streakDisk = <String, String>{};
      StreakStore.instance.debugReset();
      StreakStore.instance.debugSetStore(
        read: (k) async => streakDisk[k],
        write: (k, v) async {
          streakDisk[k] = v;
        },
        delete: (k) async {
          streakDisk.remove(k);
        },
      );
      final gemDisk = <String, String>{};
      GemService.instance.debugReset();
      GemService.instance.debugSetStore(
        read: (k) async => gemDisk[k],
        write: (k, v) async {
          gemDisk[k] = v;
        },
        delete: (k) async {
          gemDisk.remove(k);
        },
      );
      final now = DateTime.now();
      todayStr =
          '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      // Badge-inert fixture: seed the badge service as already
      // evaluated for the current Tabs day, so Home's settlement
      // runs only the silent pending-retry — no unlock dialog, and
      // the D2e dialog haptic cannot conflate this file's D2c
      // count. (Without the seed, this fixture's seeded streak
      // grants a badge at open and the dialog presents.)
      final badgeDisk = <String, String>{
        BadgeService.storageKey: jsonEncode({
          'ownerEmail': 'tysonscadden@gmail.com',
          'granted': <String, dynamic>{},
          'paid': <String>[],
          'pending': <String>[],
          'values': <String, dynamic>{},
          'grantedAt': <String, dynamic>{},
          'lastEvaluatedDay': tabsDayStr(now),
          'evaluatedOnce': true,
        }),
      };
      BadgeService.instance.debugReset();
      BadgeService.instance.debugSetStore(
        read: (k) async => badgeDisk[k],
        write: (k, v) async {
          badgeDisk[k] = v;
        },
        delete: (k) async {
          badgeDisk.remove(k);
        },
      );
    });

    tearDown(() {
      TabsDayBoundary.instance.debugCutoverAt = null;
      StreakStore.instance.debugReset();
      GemService.instance.debugReset();
      BadgeService.instance.debugReset();
      StreakCelebrationService.instance.debugReset();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        null,
      );
    });

    Future<void> pumpHome(WidgetTester tester,
        {required bool complete}) async {
      final backend = TabsBackend(
        client: _mockBackend(complete: complete),
        sessionStore: FakeSessionStore()
          ..token = 'tok'
          ..email = 'tysonscadden@gmail.com',
      );
      final repo = _Repo(hc: _FakeHc(), backend: backend);
      final scoreStore = HealthHistoryStore.testInstance();
      final disk = <String, String>{};
      scoreStore.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async {
          disk[k] = v;
        },
        delete: (k) async {
          disk.remove(k);
        },
      );
      scoreStore.debugReset();
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          builder: (context, child) => StreakCelebrationPresenter(
            navigatorKey: navKey,
            child: child ?? const SizedBox.shrink(),
          ),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: HomeScreen(
              weatherApi: WeatherApiClient(client: _mockWeather()),
              tabsBackend: backend,
              logEntryOutbox: LogEntryOutbox.instance,
              healthConnectService: _FakeHc(),
              healthRepository: repo,
              healthHistoryStore: scoreStore,
              dailyScoreSnapshotCapture: ({bool force = false}) async => true,
            ),
          ),
        ),
      );
      // Run the load evaluation until it settles: in the complete
      // case the store counting today is the observable fire point.
      for (var i = 0; i < 40; i++) {
        await _pumpReal(tester, rounds: 2);
        final s = StreakStore.instance.state;
        if (s != null && s.countedDays.contains(todayStr)) break;
      }
    }

    testWidgets('a real Daily Summary completion fires exactly one '
        'light haptic', (tester) async {
      await pumpHome(tester, complete: true);
      final s = StreakStore.instance.state;
      expect(s, isNotNull);
      expect(s!.countedDays, contains(todayStr),
          reason: 'the completion fired and counted today');
      expect(haptics, 1,
          reason: 'one haptic at the completion moment — the badge '
              'fixture is seeded already-evaluated (no unlock dialog), '
              'so the single vibrate is the completion site');
      // Flush in real async so the HealthHistorySync capture
      // flight finishes its legs (each leg's read-timeout timer
      // cancels when its read lands) — no pending timer at
      // teardown.
      await _pumpReal(tester, rounds: 30);
    });

    testWidgets('an incomplete day fires NO haptic on Home load '
        '(never on app open)', (tester) async {
      await pumpHome(tester, complete: false);
      await _pumpReal(tester, rounds: 6);
      final s = StreakStore.instance.state;
      expect(s?.countedDays.contains(todayStr) ?? false, isFalse,
          reason: 'the day never completed in this fixture');
      expect(haptics, 0);
      // Flush in real async so the HealthHistorySync capture
      // flight finishes its legs — no pending timer at teardown.
      await _pumpReal(tester, rounds: 30);
    });
  });
}
