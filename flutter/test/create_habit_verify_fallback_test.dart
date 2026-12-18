import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

/// Packet F (overnight bug hunt, Dec 18, 2026) — createHabit must
/// not report a landed create as a failure.
///
/// The Package A habit-reconcile rework (commit 1f23919e) made
/// [TabsBackend.createHabit] verify a create by re-fetching the
/// habit list and returning null when that fetch fails. The POST
/// itself had already succeeded — the server issued the created
/// habit — so a flaky follow-up GET turned a saved habit into a
/// "Could not add that habit" error, kept the creation sheet
/// open, and invited a duplicate retry (which the server then
/// rejects with a 409 title conflict). The r48d contract is the
/// pinned behavior: a landed create reports success, and the
/// caller's refresh is what surfaces a connection failure
/// ("Saved, but the habit list could not be refreshed...") while
/// preserving the on-screen list.
///
/// These tests pin createHabit's side of that contract:
///   * POST ok + verification GET fails → the created habit,
///     taken from the POST response itself (non-null).
///   * POST ok + GET ok but the habit is absent → null
///     (verification genuinely failed; unchanged).
///   * POST ok + GET ok with the habit present → that habit
///     (unchanged).
///   * POST fails → null (unchanged).
void main() {
  TabsBackend backendWith(MockClient client, String token) {
    final store = FakeSessionStore()..token = token;
    return TabsBackend(client: client, sessionStore: store);
  }

  const createdHabit = {
    'id': '100',
    'title': 'Meditate',
    'target_time': 'Anytime',
    'logs': <String>[],
  };

  setUp(TabsBackend.debugResetSharedCaches);
  tearDown(TabsBackend.debugResetSharedCaches);

  test('POST ok + verification GET fails → returns the created habit '
      'from the POST response', () async {
    final backend = backendWith(
      MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/habits') {
          return http.Response(jsonEncode({'habit': createdHabit}), 200);
        }
        if (request.method == 'GET' && request.url.path == '/api/habits') {
          return http.Response('{"error":"x"}', 500);
        }
        return http.Response('{}', 404);
      }),
      'tok-f1',
    );
    final created = await backend.createHabit('Meditate');
    expect(created, isNotNull,
        reason: 'a landed create must not read as a failed create '
            'just because the verification pull failed');
    expect(created!.id, '100');
    expect(created.title, 'Meditate');
  });

  test('POST ok + GET ok but habit absent → null (verification '
      'genuinely failed)', () async {
    final backend = backendWith(
      MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/habits') {
          return http.Response(jsonEncode({'habit': createdHabit}), 200);
        }
        if (request.method == 'GET' && request.url.path == '/api/habits') {
          return http.Response(jsonEncode({'habits': <dynamic>[]}), 200);
        }
        return http.Response('{}', 404);
      }),
      'tok-f2',
    );
    expect(await backend.createHabit('Meditate'), isNull);
  });

  test('POST ok + GET ok with habit present → returns the pulled habit',
      () async {
    final backend = backendWith(
      MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/habits') {
          return http.Response(jsonEncode({'habit': createdHabit}), 200);
        }
        if (request.method == 'GET' && request.url.path == '/api/habits') {
          return http.Response(
              jsonEncode({
                'habits': [createdHabit]
              }),
              200);
        }
        return http.Response('{}', 404);
      }),
      'tok-f3',
    );
    final created = await backend.createHabit('Meditate');
    expect(created, isNotNull);
    expect(created!.id, '100');
  });

  test('POST 2xx without the created row + GET fails → null '
      '(nothing verifiable anywhere; the r47 pin)', () async {
    final backend = backendWith(
      MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/habits') {
          return http.Response('{}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/api/habits') {
          return http.Response('{"error":"x"}', 500);
        }
        return http.Response('{}', 404);
      }),
      'tok-f5',
    );
    expect(await backend.createHabit('Meditate'), isNull);
  });

  test('POST fails → null', () async {
    final backend = backendWith(
      MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/habits') {
          return http.Response('{"error":"x"}', 500);
        }
        return http.Response('{}', 404);
      }),
      'tok-f4',
    );
    expect(await backend.createHabit('Meditate'), isNull);
  });
}
