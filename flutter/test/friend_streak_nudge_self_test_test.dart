import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/nudge_self_test.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';

import 'test_helpers.dart';

/// Friend-streak nudge self-test control (D13 founder rider,
/// Dec 3, 2026) — acceptance check 15, client half:
/// (a) the control renders ONLY inside the dev gate (gate off →
///     no control anywhere; gate on → it renders in the
///     Developer Terminal);
/// (b) a tap issues EXACTLY ONE POST to
///     /api/friends/streaks/nudge-self-test (recording fake);
/// (c) success and failure both surface inline, without
///     throwing.
class _RecordingBackend extends TabsBackend {
  int selfTestCalls = 0;
  ({int? statusCode, Map<String, dynamic>? body}) result = (
    statusCode: 200,
    body: {'success': true, 'notificationId': 'notif-1'},
  );
  bool throwOnCall = false;

  _RecordingBackend();

  @override
  Future<({int? statusCode, Map<String, dynamic>? body})>
      nudgeFriendStreakSelfTest() async {
    selfTestCalls++;
    if (throwOnCall) throw StateError('socket gone');
    return result;
  }
}

class _PullBackend extends TabsBackend {
  final Map<String, dynamic> pull;
  _PullBackend({super.sessionStore, required this.pull});

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pull;
}

SettingsStore _fakeStore(Map<String, String> map) =>
    SettingsStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

Map<String, dynamic> _pull({bool? devAccess}) {
  return {
    'isUnlimited': false,
    'isAdmin': false,
    'nickname': 'Tyson',
    'tag': '1234',
    'profile': <String, dynamic>{
      'dev_access': ?devAccess,
    },
    'insights': const [],
  };
}

void main() {
  group('TabsBackend.nudgeFriendStreakSelfTest — the contract', () {
    test('POSTs an empty body to /api/friends/streaks/nudge-self-test '
        'and returns status + decoded body', () async {
      late http.Request captured;
      final session = FakeSessionStore()..token = 'tok-123';
      final backend = TabsBackend(
        sessionStore: session,
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({'success': true, 'notificationId': 'notif-1'}),
            200,
          );
        }),
      );
      final r = await backend.nudgeFriendStreakSelfTest();
      expect(captured.method, 'POST');
      expect(captured.url.path, '/api/friends/streaks/nudge-self-test');
      expect(jsonDecode(captured.body), <String, dynamic>{});
      expect(captured.headers['Authorization'], 'Bearer tok-123');
      expect(r.statusCode, 200);
      expect(r.body, {'success': true, 'notificationId': 'notif-1'});
    });

    test('a 403 answer passes through with its status', () async {
      final session = FakeSessionStore()..token = 'tok-123';
      final backend = TabsBackend(
        sessionStore: session,
        client: MockClient((_) async => http.Response(
            jsonEncode({'error': 'dev_access_required'}), 403)),
      );
      final r = await backend.nudgeFriendStreakSelfTest();
      expect(r.statusCode, 403);
    });
  });

  group('NudgeSelfTestEntry widget', () {
    Future<void> pumpEntry(WidgetTester tester, TabsBackend backend) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
                child: NudgeSelfTestEntry(backend: backend)),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('renders the plainly-labelled dev button', (tester) async {
      final backend = _RecordingBackend();
      await pumpEntry(tester, backend);
      expect(find.text('Send test friend-streak nudge'), findsOneWidget);
      expect(
        find.byKey(const Key('friendStreakNudgeSelfTestButton')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('friendStreakNudgeSelfTestStatus')),
        findsNothing,
      );
      expect(backend.selfTestCalls, 0);
    });

    testWidgets('tap issues exactly one POST and shows sent inline',
        (tester) async {
      final backend = _RecordingBackend();
      await pumpEntry(tester, backend);
      await tester.tap(
          find.byKey(const Key('friendStreakNudgeSelfTestButton')));
      await tester.pumpAndSettle();
      expect(backend.selfTestCalls, 1,
          reason: 'one tap → exactly one POST to the endpoint');
      expect(find.text('Test nudge sent.'), findsOneWidget);
      expect(
        find.byKey(const Key('friendStreakNudgeSelfTestStatus')),
        findsOneWidget,
      );
    });

    testWidgets('a 403 failure surfaces inline and does not throw',
        (tester) async {
      final backend = _RecordingBackend()
        ..result = (
          statusCode: 403,
          body: {'error': 'dev_access_required'},
        );
      await pumpEntry(tester, backend);
      await tester.tap(
          find.byKey(const Key('friendStreakNudgeSelfTestButton')));
      await tester.pumpAndSettle();
      expect(backend.selfTestCalls, 1);
      expect(find.text('Test nudge failed (HTTP 403).'), findsOneWidget);
    });

    testWidgets('a transport failure (no response) surfaces inline',
        (tester) async {
      final backend = _RecordingBackend()
        ..result = (statusCode: null, body: null);
      await pumpEntry(tester, backend);
      await tester.tap(
          find.byKey(const Key('friendStreakNudgeSelfTestButton')));
      await tester.pumpAndSettle();
      expect(backend.selfTestCalls, 1);
      expect(find.text('Test nudge failed.'), findsOneWidget);
    });

    testWidgets('a throwing transport surfaces inline, never throws',
        (tester) async {
      final backend = _RecordingBackend()..throwOnCall = true;
      await pumpEntry(tester, backend);
      await tester.tap(
          find.byKey(const Key('friendStreakNudgeSelfTestButton')));
      await tester.pumpAndSettle();
      expect(backend.selfTestCalls, 1);
      expect(find.text('Test nudge failed.'), findsOneWidget);
    });

    testWidgets('a 200 without success:true is a failure, not a send',
        (tester) async {
      final backend = _RecordingBackend()
        ..result = (statusCode: 200, body: {'success': false});
      await pumpEntry(tester, backend);
      await tester.tap(
          find.byKey(const Key('friendStreakNudgeSelfTestButton')));
      await tester.pumpAndSettle();
      expect(backend.selfTestCalls, 1);
      expect(find.text('Test nudge failed (HTTP 200).'), findsOneWidget);
    });
  });

  group('Settings render — the dev gate', () {
    Future<void> pumpSettings(
      WidgetTester tester,
      Map<String, dynamic> pull,
    ) async {
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: SettingsScreen(
          backend: _PullBackend(
            sessionStore: FakeSessionStore(),
            pull: pull,
          ),
          settingsStore: _fakeStore(<String, String>{}),
          notificationService: FakeReminderNotificationService(),
          urlLauncher: (uri) async => true,
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('gate off (dev_access false) → no control anywhere',
        (tester) async {
      await pumpSettings(tester, _pull(devAccess: false));
      expect(find.text('Send test friend-streak nudge'), findsNothing);
      expect(
        find.byKey(const Key('friendStreakNudgeSelfTestButton')),
        findsNothing,
      );
    });

    testWidgets('gate off (dev_access absent) → no control anywhere',
        (tester) async {
      await pumpSettings(tester, _pull());
      expect(find.text('Send test friend-streak nudge'), findsNothing);
      expect(
        find.byKey(const Key('friendStreakNudgeSelfTestButton')),
        findsNothing,
      );
    });

    testWidgets('gate on → the control renders inside the Developer '
        'Terminal', (tester) async {
      await pumpSettings(tester, _pull(devAccess: true));
      final entry = find.byKey(const ValueKey('developer_terminal_entry'));
      expect(entry, findsOneWidget);
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.text('Send test friend-streak nudge'), findsOneWidget);
      expect(
        find.byKey(const Key('friendStreakNudgeSelfTestButton')),
        findsOneWidget,
      );
    });
  });
}
