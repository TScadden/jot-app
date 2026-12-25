import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_offline_cache.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/labs_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';

const _report = {
  'id': 'fiction-report',
  'draw_date': '2026-12-01',
  'panel_count': 1,
  'result_count': 1,
  'panel_names': ['Fiction Panel'],
  'flagged_count': 1,
};
const _result = {
  'id': 'fiction-row',
  'panel_name': 'Fiction Panel',
  'analyte_name': 'Fiction Test',
  'result_literal': '123',
  'result_numeric': 123,
  'flag': 'high',
  'units': 'units',
};
http.Response _response(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

Future<void> _signIn(String owner) => SessionStore().saveAuthenticatedSession(
  token: 'token-$owner',
  refreshToken: 'refresh-$owner',
  email: owner,
);
LabsApi _api(Future<http.Response> Function(http.Request) send) =>
    LabsApi(backend: TabsBackend(client: MockClient(send)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The labs cache persists through the encrypted file cache since
  // the Dec 25, 2026 OOM hotfix; drive its seam with an in-memory
  // map, the role the secure-storage mock played before.
  final labsCacheValues = <String, String>{};
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    labsCacheValues.clear();
    LabsOfflineCache.debugSetStorage(
      read: (key) async => labsCacheValues[key],
      write: (key, value) async {
        labsCacheValues[key] = value;
      },
      delete: (key) async {
        labsCacheValues.remove(key);
      },
    );
    PatternsCacheSession.debugInProcessLocks = true;
    PatternsCacheSession.debugResetInProcessLocks();
    await _signIn('fiction@example.com');
  });
  tearDown(() {
    PatternsCacheSession.debugResetInProcessLocks();
    PatternsCacheSession.debugInProcessLocks = false;
    LabsOfflineCache.debugResetStorage();
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('fresh instance reads confirmed saved list, detail and trend; live API refuses offline',
      () async {
    final api = _api((request) async => switch (request.url.path) {
      '/api/labs/reports' => _response({'reports': [_report]}),
      '/api/labs/reports/fiction-report' =>
        _response({'report': _report, 'results': [_result]}),
      '/api/labs/results/fiction-row/trend' => _response({
        'analyte_name': 'Fiction Test',
        'units': 'units',
        'points': [
          {
            ..._result,
            'report_id': 'fiction-report',
            'draw_date': '2026-12-01',
          },
        ],
      }),
      _ => _response({}, 404),
    });
    await api.listReports();
    await api.fetchReport('fiction-report');
    await api.fetchTrend('fiction-row');
    final offline = _api((_) async => _response({}, 503));
    expect((await offline.lastKnownReports())!.single.id, 'fiction-report');
    expect((await offline.lastKnownReport('fiction-report'))!.results.single.resultLiteral,
        '123');
    expect((await offline.lastKnownTrend('fiction-row'))!.points.single.resultLiteral,
        '123');
    await expectLater(offline.listReports(), throwsA(isA<LabsApiException>()));
    expect((await offline.lastKnownReports())!.single.id, 'fiction-report');
  });

  test('malformed response does not replace confirmed list with false empty',
      () async {
    await _api((_) async => _response({'reports': [_report]})).listReports();
    final bad = _api((_) async => _response({'reports': [{ 'bad': true }]}));
    await expectLater(bad.listReports(), throwsA(isA<LabsApiException>()));
    expect((await bad.lastKnownReports())!.single.id, 'fiction-report');
    final empty = _api((_) async => _response({'reports': []}));
    await empty.listReports();
    expect(await empty.lastKnownReports(), isEmpty);
  });

  test('account switch and unauthorized server answer cannot expose saved reports',
      () async {
    final online = _api((_) async => _response({'reports': [_report]}));
    await online.listReports();
    await _signIn('other-fiction@example.com');
    expect(await online.lastKnownReports(), isNull);
    expect(await const FlutterSecureStorage().containsKey(
        key: LabsOfflineCache.storageKey), isFalse);
    await _signIn('fiction@example.com');
    expect(await online.lastKnownReports(), isNull);
    await online.listReports();
    final denied = _api((_) async => _response({}, 403));
    await expectLater(denied.listReports(), throwsA(isA<LabsApiException>()));
    expect(await denied.lastKnownReports(), isNull);
  });

  test('late response from departed owner does not become incoming owner cache',
      () async {
    final requested = Completer<void>();
    final answer = Completer<http.Response>();
    final api = _api((_) {
      requested.complete();
      return answer.future;
    });
    final pending = api.listReports();
    final failure = expectLater(pending, throwsA(isA<LabsApiException>()));
    await requested.future;
    await _signIn('other-fiction@example.com');
    answer.complete(_response({'reports': [_report]}));
    await failure;
    expect(await api.lastKnownReports(), isNull);
  });

  test('sign-out erases encrypted snapshot', () async {
    final api = _api((_) async => _response({'reports': [_report]}));
    await api.listReports();
    expect(await SessionStore().clear(), isTrue);
    expect(await api.lastKnownReports(), isNull);
    expect(await const FlutterSecureStorage().containsKey(
        key: LabsOfflineCache.storageKey), isFalse);
  });

  test('accepted deletion cannot revive saved report',
      () async {
    final api = _api((request) async => request.method == 'DELETE'
        ? _response({'ok': true})
        : _response({'reports': [_report]}));
    await api.listReports();
    await api.deleteReport('fiction-report');
    expect(await api.lastKnownReports(), isNull);
    expect(await const FlutterSecureStorage().containsKey(
        key: LabsOfflineCache.storageKey), isFalse);
  });

  testWidgets('Labs screen paints saved report before held network response; failure keeps it read-only',
      (tester) async {
    final answer = Completer<http.Response>();
    final offline = _api((r) async => r.url.path == '/api/labs/reports'
        ? answer.future : _response({}, 503));
    await tester.runAsync(() async {
      await _api((_) async => _response({'reports': [_report]})).listReports();
    });
    await tester.pumpWidget(MaterialApp(home: LabsScreen(api: offline)));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text(LabsCopy.reportsOnFile(1)), findsOneWidget);
    expect(find.text('Showing saved data · refreshing…'), findsOneWidget);
    expect(find.byKey(const ValueKey('labs_master_reports_switch')), findsNothing);
    answer.complete(_response({}, 503));
    await tester.pumpAndSettle();
    expect(find.text(LabsCopy.reportsOnFile(1)), findsOneWidget);
    expect(find.text('Showing saved data · could not refresh'), findsOneWidget);
    expect(find.text(LabsCopy.emptyTitle), findsNothing);
  });

  testWidgets('first use while offline shows unavailable rather than empty',
      (tester) async {
    final offline = _api((_) async => _response({}, 503));
    await tester.pumpWidget(MaterialApp(home: LabsScreen(api: offline)));
    await tester.pumpAndSettle();
    expect(find.text(LabsCopy.loadFailed), findsOneWidget);
    expect(find.text(LabsCopy.emptyTitle), findsNothing);
  });
}
