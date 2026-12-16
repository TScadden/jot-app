import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'support_report_test_helpers.dart';
import 'test_helpers.dart';
import 'today_plan_instant_tap_test.dart'
    show FakeSummaryHc, MemoryStore, bridgeRealAsync, cacheWith, planStoreWith;

/// P3 support report hooks (design §1.3): H1 Habits check-in, H2 Daily
/// Summary revert, H3 outbox refusals, sign-out wiring, and the §2
/// failure-mode guarantee that the reporter can never break a write.

const _connection =
    'Could not update that habit. Check your connection and try again.';
const _refused =
    'Could not update that habit. Our server did not accept the change.';
const _rid = '3b9e1c7a-5d2f-4e8b-9a61-0c4d2e7f8a90';

String _today() {
  final n = DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-'
      '${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
}

/// A fake API: one habit, a Goals & Habits category, scriptable
/// responses for the habit log and the entries POST.
class _Api {
  http.Response Function()? logResponse;
  Object? logThrows;
  http.Response Function()? entriesResponse;
  final List<String> log = [];

  http.Client get client => MockClient((req) async {
        final path = req.url.path;
        log.add('${req.method} $path');
        if (path == '/api/sync/pull') {
          return http.Response(
              jsonEncode({
                'entries': [],
                'categories': [
                  {'id': 4, 'name': 'Goals & Habits'},
                ],
                'profile': {'medications': '[]', 'reminders': '[]'},
                'isUnlimited': true,
                'isAdmin': false,
              }),
              200);
        }
        if (path == '/api/habits' && req.method == 'GET') {
          return http.Response(
              jsonEncode({
                'habits': [
                  {
                    'id': 'h1',
                    'title': 'Morning walk',
                    'target_time': '07:15',
                    'created_at': '2026-01-01',
                    'logs': <String>[],
                  },
                ],
              }),
              200);
        }
        if (path == '/api/habits/log') {
          final t = logThrows;
          if (t != null) throw t;
          return logResponse?.call() ?? http.Response('{"success":true}', 200);
        }
        if (path == '/api/sync/entries') {
          return entriesResponse?.call() ??
              http.Response('{"success":true}', 200);
        }
        return http.Response('{}', 404);
      });
}

http.Response _refusal() => http.Response('{"error":"CATEGORY_REF_INVALID"}', 400,
    headers: {'x-error-code': 'CATEGORY_REF_INVALID', 'x-request-id': _rid});

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<List<QueuedReport>> _queued(SupportReporter r) async {
  await pumpEventQueue();
  return r.queue.snapshot();
}

Future<void> _pumpHabits(WidgetTester tester, _Api api) async {
  final session = FakeSessionStore()..token = 'tok';
  await tester.pumpWidget(MaterialApp(
    home: HabitsScreen(
        backend: TabsBackend(client: api.client, sessionStore: session)),
  ));
  await _settle(tester);
  expect(find.text('Morning walk'), findsOneWidget);
}

Future<void> _pumpCard(WidgetTester tester, _Api api) async {
  final session = FakeSessionStore()
    ..token = 'tok'
    ..email = 'a@x.com';
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: TodaySummaryCard(
          backend: TabsBackend(client: api.client, sessionStore: session),
          healthConnectService: FakeSummaryHc(),
          planStore: planStoreWith(MemoryStore()),
          summaryCache: cacheWith(MemoryStore()),
          sessionStore: session,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Today Summary'));
  await tester.pumpAndSettle();
  expect(find.text('Morning walk'), findsOneWidget);
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);
  setUp(() {
    final mem = <String, String>{};
    HealthHistoryStore.instance.debugSetStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );
    HealthHistoryStore.instance.debugReset();
  });
  tearDown(resetReporter);

  group('H1 Habits screen check-in', () {
    testWidgets(
        'habit_checkin_refusal_reports_cause: log 200, entries 400 + '
        'X-Error-Code → one http_error/400/CATEGORY_REF_INVALID/'
        'WRITE_PARTIAL report and a Send report action', (tester) async {
      final r = installTestReporter();
      final api = _Api()..entriesResponse = _refusal;
      await _pumpHabits(tester, api);
      await tester.tap(find.text('Morning walk'));
      await _settle(tester);

      expect(find.text(_refused), findsOneWidget,
          reason: 'the existing message text is unchanged');
      expect(find.text('Send report'), findsOneWidget);
      expect(find.text('0/1 DONE'), findsOneWidget,
          reason: 'the rollback still ran');

      final items = await _queued(r);
      expect(items, hasLength(1));
      final p = items.single.payload;
      expect(p['operation'], 'habit.checkin');
      expect(p['failure_kind'], 'http_error');
      expect(p['http_status'], 400);
      expect(p['server_code'], 'CATEGORY_REF_INVALID');
      expect(p['error_code'], 'WRITE_PARTIAL');
      expect(p['error_class'], 'none');
      expect(p['request_id'], _rid);
      expect(p['attempts'], 1);
      expect(p['reachability'], 'online');
      expect(p['auth_state'], 'signed_in');
      expect(p.containsKey('revert'), isFalse);
      expect(items.single.consent, Consent.none);
      final crumbs = [
        for (final c in p['breadcrumbs'] as List) '${c['a']}:${c['o']}'
      ];
      expect(crumbs, containsAllInOrder([
        'screen.habits:ok',
        'habit.toggle:ok',
        'api.habit_log:ok',
        'api.entry_write:failed',
      ]));
    });

    testWidgets(
        'habit_checkin_timeout_reports_timeout: kind timeout, status null',
        (tester) async {
      final r = installTestReporter();
      final api = _Api()..logThrows = TimeoutException('slow');
      await _pumpHabits(tester, api);
      await tester.tap(find.text('Morning walk'));
      await _settle(tester);

      expect(find.text(_connection), findsOneWidget);
      expect(find.text('Send report'), findsOneWidget);
      final p = (await _queued(r)).single.payload;
      expect(p['failure_kind'], 'timeout');
      expect(p['error_code'], 'NET_TIMEOUT');
      expect(p['error_class'], 'TimeoutException');
      expect(p['http_status'], isNull);
      expect(p['server_code'], isNull);
      expect(p['request_id'], isNull);
      expect(p['attempts'], 1);
    });

    testWidgets('auto send ON: no Send report action, report auto-consented',
        (tester) async {
      final r = installTestReporter(
          client: () => MockClient((_) async => http.Response('{}', 201)));
      r.setAutoSend(true);
      final api = _Api()..entriesResponse = _refusal;
      await _pumpHabits(tester, api);
      await tester.tap(find.text('Morning walk'));
      await _settle(tester);
      expect(find.text(_refused), findsOneWidget);
      expect(find.text('Send report'), findsNothing);
    });

    testWidgets('Send report → sheet → Send → toast with the code',
        (tester) async {
      final sent = <String>[];
      final r = installTestReporter(
          client: () => MockClient((req) async {
                sent.add(req.body);
                return http.Response('{}', 201);
              }));
      final api = _Api()..entriesResponse = _refusal;
      await _pumpHabits(tester, api);
      await tester.tap(find.text('Morning walk'));
      await _settle(tester);
      await tester.tap(find.text('Send report'));
      await tester.pumpAndSettle();
      expect(find.text('Send a support report?'), findsOneWidget);
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(sent, hasLength(1));
      final ref = (jsonDecode(sent.single) as Map)['ref'] as String;
      final code = '${ref.substring(0, 4)}-${ref.substring(4)}';
      expect(find.text('Report sent. If you contact us, mention code $code.'),
          findsOneWidget);
      expect(r.lastCode.value, code);
    });
  });

  group('H2 Daily Summary revert', () {
    testWidgets(
        'summary_revert_shows_notice_and_reports: the S1 partial write → '
        'notice + sync_revert/completion_entry_failed', (tester) async {
      final r = installTestReporter(pendingWrites: () => 0);
      final api = _Api()..entriesResponse = _refusal;
      await _pumpCard(tester, api);
      await tester.tap(find.byTooltip('Mark complete'));
      await bridgeRealAsync(tester);
      await bridgeRealAsync(tester);
      await tester.pump();

      expect(find.text("That didn't save, so we undid it."), findsOneWidget);
      expect(find.text('Send report'), findsOneWidget);
      expect(find.text('Morning walk'), findsOneWidget, reason: 'row restored');
      final p = (await tester.runAsync(() => r.queue.snapshot()))!.single.payload;
      expect(p['operation'], 'summary.complete');
      expect(p['failure_kind'], 'sync_revert');
      expect(p['error_code'], 'WRITE_PARTIAL');
      expect(p['http_status'], 400);
      expect(p['server_code'], 'CATEGORY_REF_INVALID');
      final revert = p['revert'] as Map;
      expect(revert['entity'], 'summary_completion');
      expect(revert['reason'], 'completion_entry_failed');
      expect(revert['pending'], 0);
      expect(revert['ms_since_write'], isA<int>());
      expect((revert['ms_since_write'] as int) >= 0, isTrue);
      final crumbs = [for (final c in p['breadcrumbs'] as List) c['a']];
      expect(crumbs, containsAllInOrder(
          ['summary.toggle', 'api.habit_log', 'api.entry_write']));
    });

    testWidgets(
        'summary_revert_silent_regression_guard: every !ok path shows the '
        'notice (habit-log refusal and a throw too)', (tester) async {
      for (final configure in <void Function(_Api)>[
        (a) => a.logResponse = () => http.Response('{}', 500),
        (a) => a.logThrows = http.ClientException('socket closed'),
        (a) => a.entriesResponse = () => http.Response('{}', 503),
      ]) {
        TabsBackend.debugResetSharedCaches();
        final r = installTestReporter();
        final api = _Api();
        configure(api);
        await _pumpCard(tester, api);
        await tester.tap(find.byTooltip('Mark complete'));
        await bridgeRealAsync(tester);
        await bridgeRealAsync(tester);
        await tester.pump();
        expect(find.text("That didn't save, so we undid it."), findsOneWidget,
            reason: 'a silent revert is not allowed');
        final p =
            (await tester.runAsync(() => r.queue.snapshot()))!.single.payload;
        expect(p['failure_kind'], 'sync_revert');
        expect(p.containsKey('revert'), isTrue);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      }
    });

    testWidgets('the notice text shows even when the report cannot build',
        (tester) async {
      final r = installTestReporter();
      r.platform = null; // schema-invalid: no report, no action
      final api = _Api()..entriesResponse = _refusal;
      await _pumpCard(tester, api);
      await tester.tap(find.byTooltip('Mark complete'));
      await bridgeRealAsync(tester);
      await bridgeRealAsync(tester);
      await tester.pump();
      expect(find.text("That didn't save, so we undid it."), findsOneWidget);
      expect(find.text('Send report'), findsNothing);
    });
  });

  group('H3 outbox refusals', () {
    test('outbox_refusal_reports_once_per_day', () async {
      var now = DateTime(2026, 12, 15, 9);
      final r = installTestReporter(now: () => now);
      var status = 400;
      final backend = TabsBackend(
        client: MockClient((req) async => http.Response('{}', status,
            headers: {'x-error-code': 'CATEGORY_REF_INVALID'})),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
      final entry = QuickLogEntry(
          id: 'e1', categoryId: '8', body: 'x', chips: '[]', manualText: '',
          timestamp: now.millisecondsSinceEpoch);
      // Real flushes through the outbox: a poisoned entry retried.
      final disk = <String, String>{};
      LogEntryOutbox.instance
        ..debugReset()
        ..debugSetStore(
          read: (k) async => disk[k],
          write: (k, v) async => disk[k] = v,
          delete: (k) async => disk.remove(k),
        );
      await LogEntryOutbox.instance.stage(entry, serverKnown: false);
      for (var i = 0; i < 5; i++) {
        await LogEntryOutbox.instance.flush(backend);
      }
      var items = await r.queue.snapshot();
      expect(items, hasLength(1), reason: 'one report per 24 h, not five');
      expect(items.single.payload['operation'], 'entry.sync');
      expect(items.single.payload['failure_kind'], 'http_error');
      expect(items.single.payload['http_status'], 400);
      expect(items.single.payload['server_code'], 'CATEGORY_REF_INVALID');

      // 5xx and transport failures are retryable: no report.
      status = 503;
      await LogEntryOutbox.instance.flush(backend);
      expect(await r.queue.snapshot(), hasLength(1));

      // A day later the same refusal reports again.
      status = 400;
      now = now.add(const Duration(hours: 24, minutes: 1));
      await LogEntryOutbox.instance.flush(backend);
      items = await r.queue.snapshot();
      expect(items, hasLength(2));
      LogEntryOutbox.instance.debugReset();
    });
  });

  group('backend observed outcome', () {
    test('server_code_unknown_header_is_null: never forwarded as a string',
        () async {
      Future<WriteOutcome> post(Map<String, String> headers, int status) =>
          TabsBackend(
            client: MockClient((_) async => http.Response('{}', status,
                headers: headers)),
            sessionStore: FakeSessionStore()..token = 'tok',
          ).logHabitObserved(habitId: 'h1', date: _today(), completed: true);

      final unknown = await post({'x-error-code': 'SOMETHING_NEW: id=42'}, 400);
      expect(unknown.serverCode, isNull);
      expect(unknown.status, 400);
      final known = await post(
          {'x-error-code': 'CATEGORY_REF_INVALID', 'x-request-id': _rid}, 400);
      expect(known.serverCode, ServerCode.categoryRefInvalid);
      expect(known.requestId, _rid);
      final badRid = await post({'x-request-id': 'user-3a419e8c'}, 400);
      expect(badRid.requestId, isNull, reason: 'only UUID-shaped ids kept');
      final ok = await post(const {}, 200);
      expect(ok.ok, isTrue);
      expect(ok.attempts, 1);
      expect(ok.durationMs, isNotNull);
    });

    test('legacy contracts unchanged: logHabit / postLogEntries stay 200-only '
        'bools, the detailed forms stay 2xx', () async {
      TabsBackend b(int status) => TabsBackend(
            client: MockClient((_) async => http.Response('{}', status)),
            sessionStore: FakeSessionStore()..token = 'tok',
          );
      expect(await b(200).logHabit(habitId: 'h', date: _today(), completed: true),
          isTrue);
      expect(await b(201).logHabit(habitId: 'h', date: _today(), completed: true),
          isFalse);
      expect(
          await b(201)
              .logHabitDetailed(habitId: 'h', date: _today(), completed: true),
          HabitWriteOutcome.success);
      expect(await b(400).postLogEntries(const []), isFalse);
      expect(await b(400).postLogEntriesDetailed(const []),
          HabitWriteOutcome.refused);
      final noSession = TabsBackend(
          client: MockClient((_) async => http.Response('{}', 200)),
          sessionStore: FakeSessionStore());
      final o = await noSession.postLogEntriesObserved(const []);
      expect(o.failure, AiTransportFailure.noSession);
      expect(o.attempts, 0);
      expect(o.durationMs, isNull);
    });
  });

  group('failure modes (design §2)', () {
    testWidgets(
        'reporter_throw_never_breaks_write: a throwing queue store leaves '
        'rollback, snackbar and outcome identical, zero zone errors',
        (tester) async {
      // An unhandled async error from the reporter would fail this
      // testWidgets on its own (it would reach the zone handler that
      // records Crashlytics fatals in the app).
      final files = MemoryReportFiles()
        ..throwOnWrite = true
        ..throwOnRead = true;
      installTestReporter(files: files);
      final api = _Api()..entriesResponse = _refusal;
      await _pumpHabits(tester, api);
      await tester.tap(find.text('Morning walk'));
      await _settle(tester);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(_refused), findsOneWidget,
          reason: 'the existing message still shows');
      expect(find.text('0/1 DONE'), findsOneWidget, reason: 'rollback ran');
      expect(tester.takeException(), isNull);
    });

    test('every facade method swallows a broken reporter', () async {
      final files = MemoryReportFiles()
        ..throwOnWrite = true
        ..throwOnRead = true;
      final r = installTestReporter(files: files);
      final errors = <Object>[];
      await runZonedGuarded(() async {
        final h = r.recordFailure(const FailureInput(
            operation: Operation.entrySync, kind: FailureKind.httpError));
        r.crumb(Crumb.appForeground);
        expect(await r.sendNow(h!), isNull);
        expect(await r.sendFromSettings(), isNull);
        r.setAutoSend(true);
        r.setAutoSend(false);
        r.onSignOut();
        await pumpEventQueue();
      }, (e, _) => errors.add(e));
      expect(errors, isEmpty);
    });
  });

  group('sign-out', () {
    Future<SupportReporter> seeded(MemoryReportFiles files) async {
      final r = installTestReporter(files: files, settings: {});
      r.crumb(Crumb.screenHabits);
      r.recordFailure(const FailureInput(
          operation: Operation.entrySync, kind: FailureKind.httpError));
      r.lastCode.value = 'AAAA-BBBB';
      await pumpEventQueue();
      expect(files.files.keys, containsAll(['queue.json', 'install.json']));
      return r;
    }

    test(
        'signout_clears_queue_install_id_crumbs: through AccountActions.logout',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final files = MemoryReportFiles();
      final r = await seeded(files);
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@x.com';
      final actions = AccountActions(
        backend: TabsBackend(
            client: MockClient((_) async => http.Response('{}', 200)),
            sessionStore: session),
        sessionStore: session,
        settingsStore: memorySettings(),
      );
      await actions.logout().timeout(const Duration(seconds: 60));
      await pumpEventQueue();
      expect(files.files, isEmpty, reason: 'queue + install id deleted');
      expect(r.crumbs.snapshot(), isEmpty);
      expect(r.lastCode.value, isNull);
      expect(await r.queue.snapshot(), isEmpty);
    });

    test(
        'signout_clears_queue_install_id_crumbs: _onSessionExpired runs the '
        'same leg (private State method — wired by source, behaviour above)',
        () async {
      // `_onSessionExpired` is a private State method in main.dart and
      // cannot be invoked from a test (the migraine_wipe precedent):
      // pin that it calls the facade leg, then exercise that leg.
      final main = File('lib/main.dart').readAsStringSync();
      final body = RegExp(r'void _onSessionExpired\(\) \{([\s\S]*?)\n  \}')
          .firstMatch(main)!
          .group(1)!;
      expect(body.contains('SupportReporter.instance.onSignOut();'), isTrue);
      final files = MemoryReportFiles();
      final r = await seeded(files);
      r.onSignOut();
      await pumpEventQueue();
      expect(files.files, isEmpty);
      expect(r.crumbs.snapshot(), isEmpty);
      final fresh = r.installId.current();
      expect(fresh, isNotEmpty);
    });

    test('init is called unawaited from _bootstrap', () {
      final main = File('lib/main.dart').readAsStringSync();
      expect(main.contains('unawaited(SupportReporter.instance.init());'), isTrue);
    });
  });
}
