import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import '../test_helpers.dart';

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  test('observed_ok_matches_legacy', () async {
    const rid = '11111111-2222-4333-8444-555555555555';
    final store = FakeSessionStore()..token = 'tok-ok';
    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/habits/log' ||
            request.url.path == '/api/sync/entries') {
          return http.Response(
            '{"ok":true}',
            200,
            headers: const {'X-Request-Id': rid},
          );
        }
        return http.Response('{}', 404);
      }),
      sessionStore: store,
    );

    final habitOutcome = await backend.logHabitObserved(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );
    expect(habitOutcome.ok, isTrue);
    expect(habitOutcome.statusCode, 200);
    expect(habitOutcome.failure, isNull);
    expect(habitOutcome.errorClass, ErrorClass.none);
    expect(habitOutcome.attempts, 1);
    expect(habitOutcome.refreshFailed, isFalse);
    expect(habitOutcome.durationMs, isNotNull);
    expect(habitOutcome.durationMs, greaterThanOrEqualTo(0));
    expect(habitOutcome.requestId, rid);
    expect(habitOutcome.serverCode, isNull);

    final legacyHabitOk = await backend.logHabit(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );
    expect(legacyHabitOk, isTrue);

    final entry = QuickLogEntry(
      id: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
      categoryId: '4',
      body: 'Completed: Walk',
      chips: '[]',
      manualText: '',
      timestamp: 1734048000000,
    );
    final entriesOutcome = await backend.postLogEntriesObserved([entry]);
    expect(entriesOutcome.ok, isTrue);
    expect(entriesOutcome.statusCode, 200);
    expect(entriesOutcome.attempts, 1);
    expect(entriesOutcome.requestId, rid);

    final legacyEntriesOk = await backend.postLogEntries([entry]);
    expect(legacyEntriesOk, isTrue);
  });

  test('observed_4xx_refusal_fields', () async {
    const rid = '22222222-3333-4444-8555-666666666666';
    final store = FakeSessionStore()..token = 'tok-400';
    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/sync/entries') {
          return http.Response(
            '{"error":"CATEGORY_REF_INVALID"}',
            400,
            headers: const {
              'X-Request-Id': rid,
              'X-Error-Code': 'CATEGORY_REF_INVALID',
            },
          );
        }
        return http.Response(
          '{"error":"UNKNOWN_SERVER_CODE"}',
          422,
          headers: const {
            'X-Request-Id': rid,
            'X-Error-Code': 'NOT_IN_VOCAB',
          },
        );
      }),
      sessionStore: store,
    );

    final entry = QuickLogEntry(
      id: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
      categoryId: '4',
      body: 'Completed: Walk',
      chips: '[]',
      manualText: '',
      timestamp: 1734048000000,
    );

    final refusal = await backend.postLogEntriesObserved([entry]);
    expect(refusal.ok, isFalse);
    expect(refusal.statusCode, 400);
    expect(refusal.failure, isNull);
    expect(refusal.errorClass, ErrorClass.none);
    expect(refusal.attempts, 1);
    expect(refusal.refreshFailed, isFalse);
    expect(refusal.requestId, rid);
    expect(refusal.serverCode, ServerCode.categoryRefInvalid);

    // Unknown X-Error-Code must become null (never forwarded as raw string).
    final unknownCodeOutcome = await backend.logHabitObserved(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );
    expect(unknownCodeOutcome.ok, isFalse);
    expect(unknownCodeOutcome.statusCode, 422);
    expect(unknownCodeOutcome.serverCode, isNull);
  });

  test('observed_401_single_refresh', () async {
    var habitPosts = 0;
    var refreshCalls = 0;
    final store = FakeSessionStore()
      ..token = 'expired-tok'
      ..refreshToken = 'ref-tok-1'
      ..email = 'user@example.com';

    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/auth/refresh-token') {
          refreshCalls++;
          return http.Response(
            jsonEncode({
              'token': 'fresh-tok',
              'refreshToken': 'ref-tok-2',
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits/log') {
          habitPosts++;
          if (request.headers['Authorization'] == 'Bearer expired-tok') {
            return http.Response(
              '{"error":"AUTH_TOKEN_INVALID"}',
              401,
              headers: const {'X-Error-Code': 'AUTH_TOKEN_INVALID'},
            );
          }
          expect(request.headers['Authorization'], 'Bearer fresh-tok');
          return http.Response(
            '{"ok":true}',
            200,
            headers: const {
              'X-Request-Id': '33333333-4444-4555-8666-777777777777',
            },
          );
        }
        return http.Response('{}', 404);
      }),
      sessionStore: store,
    );

    final outcome = await backend.logHabitObserved(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );

    expect(refreshCalls, 1);
    expect(habitPosts, 2);
    expect(outcome.ok, isTrue);
    expect(outcome.statusCode, 200);
    expect(outcome.attempts, 2);
    expect(outcome.refreshFailed, isFalse);
  });

  test('observed_throw_mapping', () async {
    final store = FakeSessionStore()..token = 'tok-throw';

    final timeoutBackend = TabsBackend(
      client: MockClient((_) async => throw TimeoutException('slow')),
      sessionStore: store,
    );
    final timeoutOutcome = await timeoutBackend.logHabitObserved(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );
    expect(timeoutOutcome.ok, isFalse);
    expect(timeoutOutcome.failure, AiTransportFailure.timeout);
    expect(timeoutOutcome.errorClass, ErrorClass.timeoutException);
    expect(timeoutOutcome.attempts, 1);
    expect(timeoutOutcome.statusCode, isNull);

    final socketBackend = TabsBackend(
      client: MockClient((_) async => throw const SocketException('offline')),
      sessionStore: store,
    );
    final socketOutcome = await socketBackend.logHabitObserved(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );
    expect(socketOutcome.ok, isFalse);
    expect(socketOutcome.failure, AiTransportFailure.noResponse);
    expect(socketOutcome.errorClass, ErrorClass.socketException);
    expect(socketOutcome.attempts, 1);

    final clientExBackend = TabsBackend(
      client: MockClient((_) async => throw http.ClientException('reset')),
      sessionStore: store,
    );
    final clientExOutcome = await clientExBackend.logHabitObserved(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );
    expect(clientExOutcome.ok, isFalse);
    expect(clientExOutcome.failure, AiTransportFailure.noResponse);
    expect(clientExOutcome.errorClass, ErrorClass.clientException);

    // Backend must never import SupportReporter.
    final backendSource = File('lib/src/data/tabs_backend.dart').readAsStringSync();
    expect(backendSource.contains('support_reporter.dart'), isFalse);
    expect(backendSource.contains('SupportReporter'), isFalse);
  });

  test('observed_methods_honor_subclass_bool_overrides', () async {
    final fake = _SubclassOverrideBackend();
    final entry = QuickLogEntry(
      id: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
      categoryId: '4',
      body: 'Completed: Walk',
      chips: '[]',
      manualText: '',
      timestamp: 1734048000000,
    );

    final postOutcome = await fake.postLogEntriesObserved([entry]);
    expect(postOutcome.ok, isTrue);
    expect(postOutcome.statusCode, isNull);
    expect(fake.postedEntries, hasLength(1));

    final habitOutcome = await fake.logHabitObserved(
      habitId: 'h1',
      date: '2026-12-13',
      completed: true,
    );
    expect(habitOutcome.ok, isFalse);
    expect(habitOutcome.statusCode, isNull);
    expect(fake.loggedHabits, equals(['h1:2026-12-13:true']));

    final deleteOutcome = await fake.deleteLogEntryObserved('e-1');
    expect(deleteOutcome.ok, isTrue);
    expect(deleteOutcome.statusCode, isNull);
    expect(fake.deletedIds, equals(['e-1']));
  });
}

class _SubclassOverrideBackend extends TabsBackend {
  final List<QuickLogEntry> postedEntries = [];
  final List<String> loggedHabits = [];
  final List<String> deletedIds = [];

  @override
  Future<bool> postLogEntries(List<QuickLogEntry> entries) async {
    postedEntries.addAll(entries);
    return true;
  }

  @override
  Future<bool> logHabit({
    required String habitId,
    required String date,
    required bool completed,
  }) async {
    loggedHabits.add('$habitId:$date:$completed');
    return false;
  }

  @override
  Future<bool> deleteLogEntry(String id) async {
    deletedIds.add(id);
    return true;
  }
}
