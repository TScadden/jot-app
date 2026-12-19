import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

/// Watch freeze diagnosis (Dec 19, 2026): the daily-biometrics POST
/// reports why a send did not land.
void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  TabsBackend backendWith(MockClient client) => TabsBackend(
      client: client, sessionStore: FakeSessionStore()..token = 'tok');

  final rows = [
    {'date': '2026-12-18', 'spikeCount': 3},
  ];

  test('a landed batch is sent', () async {
    final backend = backendWith(MockClient((request) async {
      expect(request.url.path, '/api/sync/daily-biometrics');
      expect(jsonDecode(request.body)['days'], rows);
      return http.Response('{"synced":1}', 200);
    }));
    final outcome = await backend.postDailyBiometricsRowsWithOutcome(rows);
    expect(outcome.ok, isTrue);
    expect(outcome.code, 'sent');
    expect(outcome.reason, isNull);
    expect(await backend.postDailyBiometricsRows(rows), isTrue);
  });

  test('a refused batch names the field and date, not the value', () async {
    final backend = backendWith(MockClient((_) async => http.Response(
        '{"error":"hrvRmssdMs for 2026-12-18 is out of range (max 500)"}',
        400)));
    final outcome = await backend.postDailyBiometricsRowsWithOutcome(rows);
    expect(outcome.ok, isFalse);
    expect(outcome.code, 'http_400');
    expect(outcome.reason, 'hrvRmssdMs 2026-12-18');
    expect(await backend.postDailyBiometricsRows(rows), isFalse);
  });

  test('a short synced count is a count mismatch', () async {
    final backend = backendWith(
        MockClient((_) async => http.Response('{"synced":0}', 200)));
    final outcome = await backend.postDailyBiometricsRowsWithOutcome(rows);
    expect(outcome.ok, isFalse);
    expect(outcome.code, 'count_mismatch');
  });

  test('a server error carries its status', () async {
    final backend =
        backendWith(MockClient((_) async => http.Response('boom', 500)));
    final outcome = await backend.postDailyBiometricsRowsWithOutcome(rows);
    expect(outcome.code, 'http_500');
    expect(outcome.reason, isNull);
  });

  test('refusal reasons', () {
    expect(TabsBackend.biometricsRefusalReason('each day needs a valid date (YYYY-MM-DD)'), 'date');
    expect(TabsBackend.biometricsRefusalReason('spikeEvents for 2026-12-18 must be an array'), 'spikeEvents 2026-12-18');
    expect(TabsBackend.biometricsRefusalReason('Failed to sync daily biometrics'), 'other');
  });
}
