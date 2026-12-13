import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/support_report/breadcrumbs.dart';
import 'package:tabs_lab/src/data/support_report/install_id.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/support_report/report_toasts.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import '../test_helpers.dart';

class _TestReporterHarness {
  _TestReporterHarness._({
    required this.tempDir,
    required this.queue,
    required this.installIdStore,
    required this.breadcrumbs,
    required this.reporter,
  });

  final Directory tempDir;
  final ReportQueue queue;
  final InstallIdStore installIdStore;
  final Breadcrumbs breadcrumbs;
  final SupportReporter reporter;

  static Future<_TestReporterHarness> create({
    DateTime Function()? now,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('support_hooks_test_');
    final clock = now ?? () => DateTime.utc(2026, 12, 13, 12, 0, 0);
    final queue = ReportQueue(
      directoryProvider: () async => tempDir,
      now: clock,
    );
    final installIdStore = InstallIdStore(
      directoryProvider: () async => tempDir,
      now: clock,
      excludeFromBackup: (_) async {},
    );
    final breadcrumbs = Breadcrumbs();
    final sender = ReportSender(
      clientFactory: () => MockClient((_) async => http.Response('{"ref":"K7Q29M4D"}', 201)),
      now: clock,
    );
    final reporter = SupportReporter.forTesting(
      queue: queue,
      installIdStore: installIdStore,
      sender: sender,
      breadcrumbs: breadcrumbs,
      settingsStore: SettingsStore(),
      now: clock,
      appVersionLoader: () async => (version: '1.4.0', buildNumber: '212'),
      deviceInfoLoader: () async => (
        platform: ReportPlatform.android,
        osVersion: '15',
        deviceModel: 'Pixel 8',
      ),
      connectivityLoader: () async => Transport.wifi,
      connectivityStream: () => const Stream<Transport>.empty(),
      platformOverride: ReportPlatform.android,
    );
    await reporter.init();
    SupportReporter.instance = reporter;
    return _TestReporterHarness._(
      tempDir: tempDir,
      queue: queue,
      installIdStore: installIdStore,
      breadcrumbs: breadcrumbs,
      reporter: reporter,
    );
  }

  Future<void> dispose() async {
    reporter.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  }
}

void main() {
  late SupportReporter originalReporter;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TabsBackend.debugResetSharedCaches();
    originalReporter = SupportReporter.instance;
  });

  tearDown(() {
    SupportReporter.instance = originalReporter;
  });

  testWidgets('habits_hook_reports_once', (tester) async {
    final harness = await _TestReporterHarness.create();
    addTearDown(harness.dispose);

    final store = FakeSessionStore()..token = 'tok-habits';
    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Drink water',
                  'logs': <String>[],
                  'target_time': 'Anytime',
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/api/habits/log') {
          return http.Response('{"ok":true}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': <Object>[],
              'categories': [
                {'id': '4', 'name': 'Goals & Habits'},
              ],
            }),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/api/sync/entries') {
          return http.Response(
            '{"error":"CATEGORY_REF_INVALID"}',
            400,
            headers: const {
              'X-Error-Code': 'CATEGORY_REF_INVALID',
              'X-Request-Id': '44444444-5555-4666-8777-888888888888',
            },
          );
        }
        return http.Response('{}', 200);
      }),
      sessionStore: store,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: HabitsScreen(backend: backend),
      ),
    );
    await tester.pumpAndSettle();

    // Tap the habit card to check in.
    await tester.tap(find.text('Drink water'));
    await tester.pumpAndSettle();

    // Existing snackbar text UNCHANGED + Send report action present.
    expect(
      find.text('Could not update that habit. Check your connection and try again.'),
      findsOneWidget,
    );
    expect(find.text(SupportReportCopy.actionSendReport), findsOneWidget);

    await harness.reporter.flushPendingWorkForTest();
    final queued = await harness.queue.listEntries();
    expect(queued, hasLength(1));
    expect(queued.single.payload['operation'], Operation.habitCheckin.wire);
    expect(queued.single.payload['failure_kind'], FailureKind.httpError.wire);
    expect(queued.single.payload['http_status'], 400);
    expect(queued.single.payload['server_code'], ServerCode.categoryRefInvalid.wire);
    expect(queued.single.payload['error_code'], ClientErrorCode.writePartial.wire);
  });

  testWidgets('summary_revert_hook', (tester) async {
    final harness = await _TestReporterHarness.create();
    addTearDown(harness.dispose);

    final store = FakeSessionStore()..token = 'tok-summary';
    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Stretch',
                  'logs': <String>[],
                  'target_time': 'Anytime',
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': <Object>[],
              'categories': [
                {'id': '4', 'name': 'Goals & Habits'},
              ],
              'medications': <Object>[],
            }),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/api/habits/log') {
          return http.Response('{"ok":true}', 200);
        }
        if (request.method == 'POST' && request.url.path == '/api/sync/entries') {
          return http.Response(
            '{"error":"CATEGORY_REF_INVALID"}',
            400,
            headers: const {
              'X-Error-Code': 'CATEGORY_REF_INVALID',
              'X-Request-Id': '55555555-6666-4777-8888-999999999999',
            },
          );
        }
        return http.Response('{}', 200);
      }),
      sessionStore: store,
    );

    final loader = TodaySummaryLoader(backend: backend);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TodaySummaryCard(
              loader: loader,
              backend: backend,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Stretch'), findsOneWidget);
    await tester.tap(find.text('Stretch'));
    await tester.pumpAndSettle();

    // Revert notice must be visible with Send report action.
    expect(find.text(SupportReportCopy.revertMessage), findsOneWidget);
    expect(find.text(SupportReportCopy.actionSendReport), findsOneWidget);

    await harness.reporter.flushPendingWorkForTest();
    final queued = await harness.queue.listEntries();
    expect(queued, hasLength(1));
    final payload = queued.single.payload;
    expect(payload['operation'], Operation.summaryComplete.wire);
    expect(payload['failure_kind'], FailureKind.syncRevert.wire);
    expect(payload['http_status'], 400);
    expect(payload['server_code'], ServerCode.categoryRefInvalid.wire);
    expect(payload['error_code'], ClientErrorCode.writePartial.wire);
    final revert = payload['revert'] as Map<String, Object?>;
    expect(revert['entity'], RevertEntity.summaryCompletion.wire);
    expect(revert['reason'], RevertReason.completionEntryFailed.wire);
  });

  test('outbox_hook_dedupes', () async {
    var now = DateTime.utc(2026, 12, 13, 12, 0, 0);
    final harness = await _TestReporterHarness.create(now: () => now);
    addTearDown(harness.dispose);

    final outbox = LogEntryOutbox.forTesting(
      readBlob: () async => null,
      writeBlob: (_) async {},
      deleteBlob: () async {},
    );
    await outbox.warmFromDisk(currentEmail: 'user@example.com');

    final entry = QuickLogEntry(
      id: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
      categoryId: '4',
      body: 'Med dose',
      chips: '[]',
      manualText: '',
      timestamp: now.millisecondsSinceEpoch,
    );
    await outbox.stage(entry);

    final store = FakeSessionStore()..token = 'tok-outbox';

    // 1. 400 CATEGORY_REF_INVALID twice within 24h -> exactly 1 report.
    final refusalBackend = TabsBackend(
      client: MockClient((_) async => http.Response(
            '{"error":"CATEGORY_REF_INVALID"}',
            400,
            headers: const {'X-Error-Code': 'CATEGORY_REF_INVALID'},
          )),
      sessionStore: store,
    );

    await outbox.flush(refusalBackend);
    await outbox.flush(refusalBackend);
    await harness.reporter.flushPendingWorkForTest();

    var queued = await harness.queue.listEntries();
    expect(queued, hasLength(1));
    expect(queued.single.payload['operation'], Operation.entrySync.wire);
    expect(queued.single.payload['http_status'], 400);
    expect(queued.single.payload['server_code'], ServerCode.categoryRefInvalid.wire);

    // 2. 401 refusal -> produces NOTHING.
    final authBackend = TabsBackend(
      client: MockClient((_) async => http.Response(
            '{"error":"AUTH_TOKEN_INVALID"}',
            401,
            headers: const {'X-Error-Code': 'AUTH_TOKEN_INVALID'},
          )),
      sessionStore: store,
    );
    await outbox.flush(authBackend);
    await harness.reporter.flushPendingWorkForTest();
    queued = await harness.queue.listEntries();
    expect(queued, hasLength(1));

    // 3. After 24h + 1s, same (op, status, serverCode) reports again.
    now = now.add(const Duration(hours: 24, seconds: 1));
    await outbox.flush(refusalBackend);
    await harness.reporter.flushPendingWorkForTest();
    queued = await harness.queue.listEntries();
    expect(queued, hasLength(2));
  });

  testWidgets('settings_rows_present_and_not_dev_gated', (tester) async {
    final harness = await _TestReporterHarness.create();
    addTearDown(harness.dispose);

    final store = FakeSessionStore()
      ..token = 'tok-settings'
      ..email = 'tester@example.com';
    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': <Object>[],
              'profile': {
                'email': 'tester@example.com',
                'dev_access': false,
              },
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      }),
      sessionStore: store,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(
          backend: backend,
          onLogout: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Scroll down to the Support reports section in the main Settings list.
    await tester.scrollUntilVisible(
      find.text(SupportReportCopy.settingsRowLabel),
      300,
    );
    await tester.pumpAndSettle();

    expect(find.text(SupportReportCopy.settingsRowLabel), findsOneWidget);
    expect(find.text(SupportReportCopy.settingsRowSubtitle), findsOneWidget);
    expect(find.text(SupportReportCopy.settingsToggleLabel), findsOneWidget);
    expect(find.text(SupportReportCopy.settingsToggleSubtitle), findsOneWidget);
    expect(find.text(SupportReportCopy.privacyHeading), findsOneWidget);
    expect(find.text(SupportReportCopy.privacyBody), findsOneWidget);

    // Developer Terminal must NOT be visible (devAccess is false).
    expect(find.byKey(const ValueKey('developer_terminal_entry')), findsNothing);

    // Toggle defaults OFF.
    expect(harness.reporter.autoSend, isFalse);
  });

  test('signout_wipes_reporter_state', () async {
    final harness = await _TestReporterHarness.create();
    addTearDown(harness.dispose);

    // Seed breadcrumbs, queued report, and persisted install id.
    harness.reporter.crumb(Crumb.screenHabits);
    harness.reporter.captureFailure(
      FailureInput(
        operation: Operation.habitCheckin,
        failureKind: FailureKind.httpError,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.httpRefused,
        httpStatus: 400,
        attempts: 1,
        failedAt: DateTime.utc(2026, 12, 13, 12, 0, 0),
      ),
    );
    await harness.reporter.flushPendingWorkForTest();
    expect(await harness.queue.listEntries(), hasLength(1));
    expect(harness.breadcrumbs.snapshot(), isNotEmpty);

    final installFile = File(
      '${harness.tempDir.path}${Platform.pathSeparator}support_report${Platform.pathSeparator}install.json',
    );
    expect(await installFile.exists(), isTrue);

    // Trigger logout through AccountActions.logout (uses _clearDefaultCaches).
    final actions = AccountActions(
      backend: TabsBackend(
        client: MockClient((_) async => http.Response('{}', 200)),
        sessionStore: FakeSessionStore()..token = 'tok-logout',
      ),
      sessionStore: FakeSessionStore()..token = 'tok-logout',
      settingsStore: SettingsStore(),
      flushPendingOutbox: () async => true,
      unregisterPushToken: () async {},
    );
    await actions.logout();
    await harness.reporter.flushPendingWorkForTest();

    expect(harness.breadcrumbs.snapshot(), isEmpty);
    expect(await harness.queue.listEntries(), isEmpty);
    expect(await installFile.exists(), isFalse);
  });
}
