import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_score_background.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/weekly_automation.dart';
import 'package:tabs_lab/src/data/weekly_notification.dart';
import 'package:tabs_lab/src/data/weekly_report.dart';
import 'package:tabs_lab/src/data/weekly_report_background.dart';
import 'package:workmanager/workmanager.dart';

/// The weekly report's own background task (Dec 27, 2026).
///
/// What broke: the weekly check rode as the last piggyback of the
/// 30-minute daily-score task, behind a Health Connect capture that
/// takes 7–8 minutes on the heaviest device — past Android's ~10
/// minute worker budget, so its generation was cut off on every
/// wake. Nothing archived, nothing notified, no Downloads copy, and
/// no record anywhere of a run having happened at all.
///
/// What these tests pin: the check is no longer in that chain, it
/// has a periodic registration of its own, the dispatcher routes its
/// task name, and every run that passes the owner gate records its
/// outcome into the capture diagnostics the app uploads.
void main() {
  group('weekly check is off the daily-score chain', () {
    test('the piggyback chain no longer runs a weekly leg', () async {
      final order = <String>[];
      await runDailyScoreBackgroundPiggybacks(
        correlation: () async => order.add('correlation'),
        appointmentPrep: () async => order.add('appointmentPrep'),
        wearPush: () async => order.add('wearPush'),
      );
      expect(order, ['correlation', 'appointmentPrep', 'wearPush']);
    });

    test('the task name is its own, distinct from every other task',
        () async {
      expect(weeklyReportTaskName, 'weeklyReportCheck');
      expect(weeklyReportTaskName,
          isNot(DailyScoreBackgroundScheduler.taskName));
      expect(WeeklyReportBackgroundScheduler.taskName, weeklyReportTaskName);
      expect(WeeklyReportBackgroundScheduler.uniqueName,
          isNot(DailyScoreBackgroundScheduler.uniqueName));
    });
  });

  group('weekly periodic registration', () {
    tearDown(() {
      WeeklyReportBackgroundScheduler.debugRegisterPeriodic = null;
    });

    test('registers hourly under update policy', () async {
      String? name;
      String? task;
      Duration? period;
      ExistingPeriodicWorkPolicy? policy;
      WeeklyReportBackgroundScheduler.debugRegisterPeriodic = (
        n,
        t, {
        Duration frequency = const Duration(hours: 1),
        ExistingPeriodicWorkPolicy existingWorkPolicy =
            ExistingPeriodicWorkPolicy.update,
      }) async {
        name = n;
        task = t;
        policy = existingWorkPolicy;
        period = frequency;
      };
      expect(await WeeklyReportBackgroundScheduler.register(), isTrue);
      expect(name, WeeklyReportBackgroundScheduler.uniqueName);
      expect(task, weeklyReportTaskName);
      expect(period, const Duration(hours: 1));
      expect(WeeklyReportBackgroundScheduler.period,
          const Duration(hours: 1));
      expect(policy, ExistingPeriodicWorkPolicy.update);
    });

    test('a registration failure is silent, never thrown', () async {
      WeeklyReportBackgroundScheduler.debugRegisterPeriodic = (
        _,
        _, {
        Duration frequency = const Duration(hours: 1),
        ExistingPeriodicWorkPolicy existingWorkPolicy =
            ExistingPeriodicWorkPolicy.update,
      }) async =>
          throw StateError('no workmanager');
      expect(await WeeklyReportBackgroundScheduler.register(), isFalse);
    });
  });

  group('weekly run diagnostics', () {
    late List<({String outcome, String engine, int elapsedMs})> recorded;

    WeeklyReportBackgroundRunner runner({
      String? email = 'user@example.com',
      bool channel = true,
      bool grant = true,
      String engine = weeklyEngineBackground,
      Future<WeeklyAutomationCoordinator> Function()? build,
    }) =>
        WeeklyReportBackgroundRunner(
          readSessionEmail: () async => email,
          warmHistoryStore: (_) async {},
          probeChannel: () async => channel,
          hasBackgroundAccess: () async => grant,
          buildCoordinator: build ??
              () async => throw StateError('must not be built'),
          engine: engine,
          recordOutcome: ({
            required String outcome,
            required String engine,
            required int elapsedMs,
            required int atMs,
          }) async =>
              recorded.add(
                  (outcome: outcome, engine: engine, elapsedMs: elapsedMs)),
        );

    setUp(() => recorded = []);

    test('a skipped run records its reason and its engine', () async {
      final outcome = await runner(grant: false).run();
      expect(outcome.skippedReason, 'grant-absent');
      expect(recorded.single.outcome, 'grant-absent');
      expect(recorded.single.engine, weeklyEngineBackground);
      expect(recorded.single.elapsedMs, greaterThanOrEqualTo(0));
    });

    test('an unknown grant records too — the state that produced '
        'nothing is visible', () async {
      await runner(channel: false).run();
      expect(recorded.single.outcome, 'grant-unknown');
    });

    test('the foreground catch-up records under its own engine',
        () async {
      await runner(grant: false, engine: weeklyEngineForeground).run();
      expect(recorded.single.engine, weeklyEngineForeground);
    });

    test('an owner-unverified run records NOTHING (no unbound warm)',
        () async {
      final outcome = await runner(email: null).run();
      expect(outcome.skippedReason, 'owner-unverified');
      expect(recorded, isEmpty);
    });

    test("a coordinator run records the coordinator's own outcome",
        () async {
      final outcome = await runner(
        build: () async => WeeklyAutomationCoordinator(
          checkEntitlement: () async => WeeklyEntitlement.free,
          store: WeeklyReportStore.inMemory({}),
          generate: (_, _) async => throw StateError('must not generate'),
          notifier: _SilentNotifier(),
        ),
      ).run();
      expect(outcome.coordinatorOutcome?.kind, WeeklyAutoKind.notEntitled);
      expect(recorded.single.outcome, 'notEntitled');
    });

    test('a recorder that throws never fails the run', () async {
      final r = WeeklyReportBackgroundRunner(
        readSessionEmail: () async => 'user@example.com',
        warmHistoryStore: (_) async {},
        probeChannel: () async => true,
        hasBackgroundAccess: () async => false,
        buildCoordinator: () async => throw StateError('unused'),
        recordOutcome: ({
          required String outcome,
          required String engine,
          required int elapsedMs,
          required int atMs,
        }) async =>
            throw StateError('diagnostics write failed'),
      );
      expect((await r.run()).skippedReason, 'grant-absent');
    });
  });

  group('diagnostics key', () {
    test('the weekly entry has a key of its own', () {
      expect(weeklyAutoDiagnosticsKey, 'weeklyAuto');
      expect(weeklyAutoDiagnosticsKey, isNot(captureRunDiagnosticsKey));
    });
  });
}

class _SilentNotifier implements WeeklyNotifier {
  @override
  Future<void> initialize() async {}

  @override
  Future<bool> showWeeklyReady() async => false;
}
