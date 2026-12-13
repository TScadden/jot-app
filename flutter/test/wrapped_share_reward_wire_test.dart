import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_share.dart';

import 'test_helpers.dart';

/// Wrapped share reward wire + completion signal (jot-server PR
/// #138). [TabsBackend.postWrappedShare] is one authenticated POST
/// to `/api/wrapped/:year/share` with an empty body (the server
/// derives user, cycle and card from the session + stored deck),
/// and only the system sheet's `success` status counts as a
/// completed share.

void main() {
  late List<http.Request> requests;

  TabsBackend backend(http.Response response) {
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    return TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        requests.add(request);
        return response;
      }),
    );
  }

  setUp(() => requests = []);

  test('posts once to the year path, empty body, reads granted', () async {
    final granted = await backend(
      http.Response(jsonEncode({'granted': 50}), 200),
    ).postWrappedShare(2025);
    expect(granted, 50);
    expect(requests, hasLength(1));
    final r = requests.single;
    expect(r.method, 'POST');
    expect(r.url.path, '/api/wrapped/2025/share');
    expect(r.headers['authorization'], 'Bearer tok');
    expect(jsonDecode(r.body), <String, dynamic>{});
  });

  test('a later/no-op report reads granted 0', () async {
    final granted = await backend(
      http.Response(jsonEncode({'granted': 0}), 200),
    ).postWrappedShare(2025);
    expect(granted, 0);
    expect(requests, hasLength(1));
  });

  test('a failed report answers null (one attempt, no retry)', () async {
    final granted =
        await backend(http.Response('oops', 500)).postWrappedShare(2025);
    expect(granted, isNull);
    expect(requests, hasLength(1));
  });

  test('only ShareResultStatus.success counts as a completed share', () {
    expect(WrappedShareService.isCompleted(ShareResultStatus.success), isTrue);
    expect(
        WrappedShareService.isCompleted(ShareResultStatus.dismissed), isFalse);
    expect(WrappedShareService.isCompleted(ShareResultStatus.unavailable),
        isFalse);
  });
}
