// STREAK NOT PAINTED DONE ON APP OPEN (Dec 6, 2026) — fail-first
// harness. Founder report: "The streak is not showing as done when
// I open the app. I have to go to another screen then back and
// it'll fill."
//
// Convicted mechanism (STAGE-LOG): the pill flame's lit flag
// (_streakTodayComplete) is written on a plain app open ONLY by
// the engine settlement, and _loadHealthData starts that settle at
// its tail — AFTER awaiting the Health Connect availability probe
// and the full vitals load. A stalled HC chain (the founder's HC
// reads are the known-stalling ones) therefore starves the settled
// write for the whole stall; the streak screen's tap path starts
// the same settle directly, which is why navigating there and
// back fills the flame.
//
// These tests model the founder's open exactly: the server streak
// record ALREADY counts today (a 44-day run ending today, best
// 68 — his read-back values), the streak pull lands immediately,
// and the vitals load is gated shut. On the base tree the flame
// never lights while the gate is closed (the settle never starts).
// The fix starts the settle off the streak pull's landing, so the
// flame lights with the HC chain still pending — and stays lit
// when the chain finally lands.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';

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
}

/// The settled server record: a 44-day run ending TODAY (every day
/// also summary-completed, as a real settled record holds), best
/// 68 — the founder's blob-less read-back values.
String _settledStateJson() {
  final now = DateTime.now();
  final days = <String>{
    for (var i = 0; i < 44; i++) tabsDayStr(calendarDaysBefore(now, i)),
  };
  final state = StreakState(
    seeded: true,
    seededCurrent: 44,
    seededBest: 68,
    countedDays: days,
    summaryCompletedDays: days,
    lastEvaluatedDay: tabsDayStr(now),
  );
  return jsonEncode(state.toJson());
}

/// Repository whose streak side lands instantly with today already
/// counted, while the vitals load hangs on [vitalsGate] — the
/// founder's stalled Health Connect chain, isolated.
class _GatedVitalsRepo extends HealthRepository {
  _GatedVitalsRepo({required TabsBackend backend})
      : super(hc: _FakeHc(), backend: backend);

  final Completer<TodayVitals> vitalsGate = Completer<TodayVitals>();
  final String stateJson = _settledStateJson();

  @override
  Future<TodayVitals> loadTodayVitals(
          {required HcAvailability snapshot, String? sessionEmail}) =>
      vitalsGate.future;

  @override
  Future<({bool succeeded, int? current, int? best})> loadStreak() async =>
      (succeeded: true, current: 44, best: 68);

  @override
  Future<
      ({
        bool succeeded,
        int? current,
        int? best,
        String? stateJson,
        int? purchasedFreezes,
      })> loadStreakRecord() async => (
        succeeded: true,
        current: 44,
        best: 68,
        stateJson: stateJson,
        purchasedFreezes: 0,
      );
}

MockClient _benignClient() => MockClient((request) async {
      if (request.url.host == 'ipinfo.io') {
        return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
            200);
      }
      if (request.url.host == 'api.open-meteo.com') {
        return http.Response(
            '{"current":{"temperature_2m":60.0,"weather_code":2,'
            '"is_day":1}}',
            200);
      }
      if (request.url.path == '/api/sync/pull') {
        return http.Response(
          jsonEncode({
            'profile': {'medications': '[]', 'reminders': '[]'},
            'entries': [],
            'categories': [],
            'isUnlimited': true,
            'isAdmin': false,
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

void main() {
  setUp(mockHealthConnectUnavailable);

  group('streak open paint', () {
    late HealthHistoryStore scoreStore;

    setUp(() {
      TabsBackend.debugResetSharedCaches();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => call.method == 'readAll' ? <String, String>{} : null,
      );
      final outboxDisk = <String, String>{};
      LogEntryOutbox.instance.debugSetStore(
        read: (k) async => outboxDisk[k],
        write: (k, v) async {
          outboxDisk[k] = v;
        },
        delete: (k) async {
          outboxDisk.remove(k);
        },
      );
      LogEntryOutbox.instance.debugReset();
      StreakStore.instance.debugReset();
      final streakDisk = <String, String>{};
      StreakStore.instance.debugSetStore(
        read: (k) async => streakDisk[k],
        write: (k, v) async {
          streakDisk[k] = v;
        },
        delete: (k) async {
          streakDisk.remove(k);
        },
      );
      final cacheDisk = <String, String>{};
      HomeDataCache.instance.debugSetStore(
        read: (k) async => cacheDisk[k],
        write: (k, v) async {
          cacheDisk[k] = v;
        },
        delete: (k) async {
          cacheDisk.remove(k);
        },
      );
      HomeDataCache.instance.debugReset();
      scoreStore = HealthHistoryStore.testInstance();
      final scoreDisk = <String, String>{};
      scoreStore.debugSetStore(
        read: (k) async => scoreDisk[k],
        write: (k, v) async {
          scoreDisk[k] = v;
        },
        delete: (k) async {
          scoreDisk.remove(k);
        },
      );
      scoreStore.debugReset();
    });

    tearDown(() {
      HomeDataCache.instance.debugReset();
      StreakStore.instance.debugReset();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        null,
      );
    });

    Future<void> pumpHome(
      WidgetTester tester,
      _GatedVitalsRepo repo,
      TabsBackend backend,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: HomeScreen(
              weatherApi: WeatherApiClient(client: _benignClient()),
              healthRepository: repo,
              tabsBackend: backend,
              healthHistoryStore: scoreStore,
              dailyScoreSnapshotCapture: ({bool force = false}) async =>
                  true,
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    bool flameLit(WidgetTester tester) =>
        tester
            .widget<HomeStreakStack>(find.byType(HomeStreakStack))
            .streakTodayComplete;

    testWidgets(
        'flame lights on open while the vitals load is still stalled',
        (tester) async {
      final backend = TabsBackend(
        client: _benignClient(),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
      final repo = _GatedVitalsRepo(backend: backend);
      // The founder's phone carries a warm cache (he uses the app
      // daily): the counters seed the first frame from it. What
      // the cache can never seed is the flame — it waits for the
      // settlement, and the settlement is what stalls.
      HomeDataCache.instance.applyStreak(44, 68);
      await pumpHome(tester, repo, backend);
      expect(find.text('44'), findsWidgets,
          reason: 'the streak counters painted from the landed pull');
      // …and the day IS counted in the settled record, so the
      // flame must be lit on this first paint — no navigation.
      expect(flameLit(tester), isTrue,
          reason: 'the settled state landed off the streak pull; '
              'the flame cannot wait on the Health Connect chain');

      // When the stalled chain finally lands, the load completes
      // and the flame stays lit (the terminal block never
      // un-lights a settled day).
      repo.vitalsGate.complete(const TodayVitals(
        heartRate: 71,
        activeCalories: 321,
        sleepMinutes: 456,
        logCountToday: 3,
      ));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(flameLit(tester), isTrue,
          reason: 'the late vitals landing leaves the flame lit');
    });

    testWidgets('flame lights on open when the whole load is healthy',
        (tester) async {
      final backend = TabsBackend(
        client: _benignClient(),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
      final repo = _GatedVitalsRepo(backend: backend);
      repo.vitalsGate.complete(const TodayVitals(
        heartRate: 71,
        activeCalories: 321,
        sleepMinutes: 456,
        logCountToday: 3,
      ));
      await pumpHome(tester, repo, backend);
      expect(flameLit(tester), isTrue,
          reason: 'the healthy-open behavior is unchanged');
    });
  });
}
