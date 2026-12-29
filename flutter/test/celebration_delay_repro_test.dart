// CELEBRATION DELAY (Nov 23, 2026) — fail-first harness for the
// streak-celebration latency fix. Founder report: after finishing
// the last habit in the Today Summary sheet the celebration was
// "really delayed". Coordinator trace (stage log) proved two
// gates upstream of the (instant) presenter:
//
//  (A) TRIGGER: the Today Summary surface's plan writes (habit /
//      reminder toggles, med actions) queue NO Home completion
//      evaluation — Home's triggers are only the outbox listener,
//      Home load settle, and app resume, and the card's writes
//      bypass the outbox. The last completing tap waits for an
//      incidental trigger.
//  (D) NETWORK GATE: Home._presentCompletion awaited the streak
//      push POST and then GemService.processCompletion (sequential
//      grant POSTs) before building the celebration data and
//      calling hold() — presentation waited on 1 + up-to-3+
//      sequential network round trips.
//
// These tests complete the day FROM the Today Summary sheet (one
// habit outstanding, today's check-in already logged) with the
// streak PUSH gated on a completer, and assert:
//  (a) the toggle itself fires the completion evaluation (the
//      store counts today without any other trigger), and
//  (b) the celebration is PRESENTED while the push gate is still
//      closed.
// On the base head both fail. The gem-grant gate + projected-line
// assertions live in the companion test added with the fix (they
// need the fix's GemService test seam).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/today_summary.dart' show dateStrOf;
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_screen.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';

import 'test_helpers.dart';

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
      int days) async =>
      const [];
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

/// Stateful fake server: today's check-in exists and exactly ONE
/// habit ("Stretch") is outstanding, so the day is incomplete
/// until that habit's Round 41 completion entry lands. Posted
/// entries are reflected in later pulls, exactly like the real
/// server. Profile counters 29/29 seed the run the completion
/// extends to 30 (a milestone, like the founder's).
class _DelayServer {
  final List<Map<String, dynamic>> serverEntries = [];
  final Set<String> habitLogDates = {};
  int habitLogCalls = 0;
  Completer<void>? historyGate;
  Completer<void>? pullAfterHabitGate;
  bool refuseHabit = false;

  /// Adds a second outstanding habit ("Walk").
  bool twoHabits = false;
  final Set<String> walkLogDates = {};

  /// The optimization baseline's long account: one log entry per day
  /// for the three years before today.
  void seedThreeYears() {
    final now = DateTime.now();
    for (var i = 1; i <= 1095; i++) {
      serverEntries.add({
        'id': 1000 + i,
        'categoryId': 1,
        'body': 'sample',
        'chips': '[]',
        'manualText': 'sample',
        'timestamp': DateTime(now.year, now.month, now.day - i, 12)
            .millisecondsSinceEpoch,
      });
    }
  }

  _DelayServer() {
    final now = DateTime.now();
    final checkInTs =
        DateTime(now.year, now.month, now.day, 0, 30).millisecondsSinceEpoch;
    serverEntries.add({
      'id': 200,
      'categoryId': 6,
      'body': 'Feeling: 2/5 Today',
      'chips': '["Daily Ranking"]',
      'manualText': '',
      'timestamp': checkInTs,
    });
  }

  http.Client get client => MockClient(_handle);

  Map<String, dynamic> _pullBody() => {
        'entries': serverEntries
            .map((e) => {
                  'id': '${e['id']}',
                  'categoryId': '${e['categoryId']}',
                  'body': e['body'],
                  'chips': e['chips'],
                  'manualText': e['manualText'],
                  'timestamp': '${e['timestamp']}',
                  'updatedAt': '${e['timestamp']}',
                })
            .toList(),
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
      };

  Future<http.Response> _handle(http.Request request) async {
    if (request.url.path == '/api/sync/pull') {
      final gate = pullAfterHabitGate;
      if ((habitLogDates.isNotEmpty || walkLogDates.isNotEmpty) &&
          gate != null) {
        await gate.future;
      }
      return http.Response(jsonEncode(_pullBody()), 200);
    }
    if (request.url.path == '/api/habits/log') {
      habitLogCalls++;
      if (refuseHabit) return http.Response('{"error":"refused"}', 403);
      // Reflect the check-in in later habit pulls, like the real
      // server: completion reads the habit's server logs since the
      // habit reconciliation change (1f23919, Dec 15, 2026).
      final log = jsonDecode(request.body) as Map<String, dynamic>;
      final date = log['completed_date'] as String;
      final dates = log['habit_id'] == 'h2' ? walkLogDates : habitLogDates;
      if (log['is_completed'] == true) {
        dates.add(date);
      } else {
        dates.remove(date);
      }
      return http.Response('{"success":true}', 200);
    }
    if (request.url.path == '/api/habits') {
      return http.Response(
        jsonEncode({
          'habits': [
            {
              'id': 'h1',
              'title': 'Stretch',
              'target_time': 'Anytime',
              'logs': habitLogDates.toList(),
            },
            if (twoHabits)
              {
                'id': 'h2',
                'title': 'Walk',
                'target_time': 'Anytime',
                'logs': walkLogDates.toList(),
              },
          ],
        }),
        200,
      );
    }
    if (request.url.path == '/api/sync/entries') {
      final gate = historyGate;
      if (gate != null) await gate.future;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      for (final e in (body['entries'] as List)) {
        final row = (e as Map).cast<String, dynamic>();
        serverEntries.removeWhere((s) => s['id'] == row['id']);
        serverEntries.add(row);
      }
      return http.Response('{"success":true}', 200);
    }
    return http.Response('not found', 404);
  }
}

/// A HealthRepository whose streak-record PUSH parks while the
/// gate is closed — every push Home makes (the watcher's own and
/// _presentCompletion's explicit pre-grant push alike).
class _GatedRepo extends HealthRepository {
  _GatedRepo({required super.hc, required super.backend});

  Completer<void>? _gate;
  int pushCalls = 0;

  void closeGate() => _gate = Completer<void>();

  void openGate() {
    final gate = _gate;
    _gate = null;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  bool get gateClosed => _gate != null && !_gate!.isCompleted;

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
    pushCalls++;
    final gate = _gate;
    if (gate != null) await gate.future;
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
  group('celebration delay — Today Summary toggle path', () {
    late Map<String, String> streakDisk;
    late _GatedRepo repo;
    late _DelayServer server;
    late String todayStr;
    late GlobalKey<NavigatorState> navKey;

    setUp(() {
      navKey = GlobalKey<NavigatorState>();
      server = _DelayServer();
      StreakCelebrationService.instance.debugReset();
      TabsDayBoundary.instance.debugCutoverAt = DateTime(2026, 11, 1);
      TabsBackend.debugResetSharedCaches();
      final secureStore = <String, String>{
        'user_email': 'tysonscadden@gmail.com',
        'auth_token': 'tok',
        // Badges: mark the real today already evaluated so Home's
        // app-open badge sync takes its retry-only path —
        // otherwise the first-evaluation BadgeUnlockDialog opens
        // over the card mid-test and eats the sheet tap (the
        // 100162 harness never saw it: its control test consumed
        // the one-time dialog in an earlier test of that file).
        'badges_v1': jsonEncode({
          'lastEvaluatedDay': tabsDayStr(DateTime.now()),
          'evaluatedOnce': true,
        }),
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          final args = call.arguments is Map
              ? (call.arguments as Map).cast<String, dynamic>()
              : const <String, dynamic>{};
          switch (call.method) {
            case 'read':
              return secureStore[args['key']];
            case 'readAll':
              return Map<String, String>.of(secureStore);
            case 'write':
              secureStore[args['key'] as String] =
                  args['value'] as String;
              return null;
            case 'delete':
              secureStore.remove(args['key']);
              return null;
            case 'deleteAll':
              secureStore.clear();
              return null;
            case 'containsKey':
              return secureStore.containsKey(args['key']);
          }
          return null;
        },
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
      streakDisk = <String, String>{};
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
    });

    tearDown(() async {
      await OfflineSyncSnapshot.instance.clear();
      TabsDayBoundary.instance.debugCutoverAt = null;
      StreakStore.instance.debugReset();
      GemService.instance.debugReset();
      StreakCelebrationService.instance.debugReset();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        null,
      );
    });

    // Whole-store history writes made by the injected history store.
    var historyWrites = 0;

    Future<void> pumpHome(WidgetTester tester,
        {List<DailyBiometrics> history = const []}) async {
      final backend = TabsBackend(
        client: server.client,
        sessionStore: FakeSessionStore()
          ..token = 'tok'
          ..email = 'tysonscadden@gmail.com',
      );
      repo = _GatedRepo(hc: _FakeHc(), backend: backend);
      repo.closeGate();
      final scoreStore = HealthHistoryStore.testInstance();
      final disk = <String, String>{};
      scoreStore.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async {
          if (k == HealthHistoryStore.storageKey) historyWrites++;
          disk[k] = v;
        },
        delete: (k) async {
          disk.remove(k);
        },
      );
      scoreStore.debugReset();
      if (history.isNotEmpty) {
        await tester.runAsync(() async {
          await scoreStore.clearIfOwnerMismatch('tysonscadden@gmail.com');
          await scoreStore.mergeRefresh(history);
        });
        expect(disk[HealthHistoryStore.storageKey]!.length,
            greaterThan(100000));
      }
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
      await _pumpReal(tester);
    }

    for (final gatePull in [false, true]) {
    testWidgets(
        'completing the last habit IN the Today Summary sheet fires '
        'the evaluation from the toggle itself and presents the '
        'celebration while History and streak push are gated; full pull gated=$gatePull',
        (tester) async {
      if (gatePull) {
        final disk = <String,String>{};
        OfflineSyncSnapshot.instance.debugSetStore(read: (k) async => disk[k],
          write: (k,v) async { disk[k] = v; }, delete: (k) async { disk.remove(k); });
      }
      await pumpHome(tester);

      // Precondition: the day is NOT complete (one habit
      // outstanding) — no incidental trigger may have fired it.
      final before = StreakStore.instance.state;
      expect(before?.countedDays.contains(todayStr) ?? false, isFalse,
          reason: 'precondition: today not counted before the toggle');
      expect(find.byType(StreakCelebrationScreen), findsNothing);

      // Open the Today Summary sheet and find the habit row.
      // Pump well past the staggered entrance first (the card
      // slides in; a tap at its layout center mid-entrance hits
      // whatever is painted there instead — the 100162 repro
      // harness pumps for seconds before tapping for this
      // reason).
      await _pumpReal(tester, rounds: 24);
      await tester.ensureVisible(find.byType(TodaySummaryCard));
      await tester.pump();
      // Tap the card's HEADER (the title text): the sheet-open
      // InkWell covers only the header region, not the whole
      // card — a center tap lands on the progress bar and opens
      // nothing.
      await tester.tap(find.text('Today Summary'));
      await _pumpReal(tester, rounds: 6);
      expect(find.text("Today's Plan"), findsOneWidget,
          reason: 'the Today Summary sheet is open');
      expect(find.text('Stretch'), findsOneWidget,
          reason: 'the outstanding habit row renders in the sheet');

      if (gatePull) {
        // The actual app has warmed the snapshot and received today's
        // roster. Guarantee the precondition without inventing a habit.
        expect(await OfflineSyncSnapshot.instance.habits(owner: 'tysonscadden@gmail.com'), isNotNull);
        expect(await OfflineSyncSnapshot.instance.profile(owner: 'tysonscadden@gmail.com'), isNotNull);
        server.pullAfterHabitGate = Completer<void>();
      }
      server.historyGate = Completer<void>();
      // Tap the habit's toggle — the LAST completing action.
      final sw = Stopwatch()..start();
      await tester.tap(find.byTooltip('Mark complete'));
      // Poll for the celebration with fine steps so the latency
      // measurement means something.
      var presentedMs = -1;
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
        if (find.byType(StreakCelebrationScreen).evaluate().isNotEmpty) {
          presentedMs = sw.elapsedMilliseconds;
          break;
        }
      }
      sw.stop();
      // ignore: avoid_print
      print('DELAY[toggle->presented] pushGateClosed=${repo.gateClosed} '
          'presentedMs=$presentedMs '
          'storeCounted=${StreakStore.instance.state?.countedDays.contains(todayStr)} '
          'gemPending=${GemService.instance.debugPending}');

      // (a) The toggle itself fired the evaluation: the day
      // counted with NO other trigger (no resume, no outbox
      // commit, no reload) in between.
      expect(StreakStore.instance.state?.countedDays.contains(todayStr),
          isTrue,
          reason: '(a) the Today Summary toggle queued/fired a Home '
              'completion evaluation');
      // (b) The celebration is presented while the streak push
      // gate is STILL closed — presentation no longer waits on
      // the network chain.
      expect(repo.gateClosed, isTrue,
          reason: 'the push gate was never opened in this test');
      expect(server.historyGate!.isCompleted, isFalse);
      if (gatePull) expect(server.pullAfterHabitGate!.isCompleted, isFalse);
      expect(find.byType(StreakCelebrationScreen), findsOneWidget,
          reason: '(b) celebration presented while the push gate '
              'remains closed');
      expect(presentedMs, greaterThanOrEqualTo(0),
          reason: 'tap->presented latency was measured');

      // Cleanup: open the gate so the background chain drains
      // before teardown.
      server.historyGate!.complete();
      server.pullAfterHabitGate?.complete();
      repo.openGate();
      await _pumpReal(tester);
    });
    }

    testWidgets(
        'three-year account: the last task celebrates while an earlier '
        "task's History mirror and refresh are still pulling, with no "
        'whole-history write', (tester) async {
      server
        ..twoHabits = true
        ..seedThreeYears();
      final snapshotDisk = <String, String>{};
      final snapshotWrites = <int>[];
      OfflineSyncSnapshot.instance.debugSetStore(
        read: (k) async => snapshotDisk[k],
        write: (k, v) async {
          snapshotWrites.add(v.length);
          snapshotDisk[k] = v;
        },
        delete: (k) async {
          snapshotDisk.remove(k);
        },
      );
      final now = DateTime.now();
      await pumpHome(tester, history: [
        for (var i = 1; i <= 1095; i++)
          DailyBiometrics(
            date: dateStrOf(DateTime(now.year, now.month, now.day - i, 12)),
            restingHrBpm: 55 + (i % 12),
            sleepMinutes: 380 + (i % 90),
            deepSleepMinutes: 60 + (i % 40),
            caloriesKcal: 1700 + (i % 500),
            hrvRmssdMs: (35 + (i % 25)).toDouble(),
            spikeCount: 20 + (i % 60),
          ),
      ]);
      await _pumpReal(tester, rounds: 24);
      await tester.ensureVisible(find.byType(TodaySummaryCard));
      await tester.pump();
      await tester.tap(find.text('Today Summary'));
      await _pumpReal(tester, rounds: 6);
      expect(find.text('Stretch'), findsOneWidget);
      expect(find.text('Walk'), findsOneWidget);
      expect(
          await OfflineSyncSnapshot.instance
              .habits(owner: 'tysonscadden@gmail.com'),
          hasLength(2));
      expect(snapshotWrites.last, greaterThan(100000),
          reason: 'the fixture snapshot holds the whole log history');

      server.pullAfterHabitGate = Completer<void>();
      snapshotWrites.clear();
      historyWrites = 0;

      await tester.tap(find.byTooltip('Mark complete').first);
      await _pumpReal(tester, rounds: 4);
      expect(find.byType(StreakCelebrationScreen), findsNothing,
          reason: 'one task is still outstanding');

      await tester.tap(find.byTooltip('Mark complete').first);
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
        if (find.byType(StreakCelebrationScreen).evaluate().isNotEmpty) break;
      }

      expect(find.byType(StreakCelebrationScreen), findsOneWidget,
          reason: 'the last task must not wait for the first one\'s '
              'full pull');
      expect(server.pullAfterHabitGate!.isCompleted, isFalse);
      expect(server.habitLogCalls, 2);
      expect(streakDisk[StreakStore.storageKey], contains(todayStr),
          reason: 'durably recorded before it is celebrated');
      expect(historyWrites, 0,
          reason: 'the completion never serializes the health history');
      expect(snapshotWrites, isEmpty,
          reason: 'the completion never serializes the log history');

      server.pullAfterHabitGate!.complete();
      repo.openGate();
      await _pumpReal(tester);
    });

    testWidgets('a refused final habit never produces a celebration', (tester) async {
      await pumpHome(tester);
      await _pumpReal(tester, rounds: 24);
      await tester.ensureVisible(find.byType(TodaySummaryCard));
      await tester.pump();
      await tester.tap(find.text('Today Summary'));
      await _pumpReal(tester, rounds: 6);
      server.refuseHabit = true;
      await tester.tap(find.byTooltip('Mark complete'));
      await _pumpReal(tester, rounds: 12);
      expect(find.byType(StreakCelebrationScreen), findsNothing);
      expect(StreakStore.instance.state?.countedDays.contains(todayStr) ?? false, isFalse);
      repo.openGate();
      await _pumpReal(tester);
    });
  });
}
