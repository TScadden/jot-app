import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:tabs_lab/src/data/app_check_service.dart';
import 'package:tabs_lab/src/data/auth_api.dart';

/// App Check package (Dec 3, 2026) — AC-D2 / AC-D7 / AC-8 pins:
/// token fetch with one retry, the version signal, creation-only
/// attach, fetch-failure proceeds-without-header, and sign-in
/// byte-untouched.

class FakeTokenSource implements AppCheckTokenSource {
  FakeTokenSource(this.outcomes);
  final List<Future<String?> Function()> outcomes;
  int calls = 0;

  @override
  Future<String?> getToken() {
    final i = calls < outcomes.length ? calls : outcomes.length - 1;
    calls++;
    return outcomes[i]();
  }
}

AppCheckService serviceWith(FakeTokenSource source) => AppCheckService(
      source: source,
      loadClientSignal: () async => 'android/100232',
    );

void main() {
  group('AppCheckService', () {
    test('marker literal is appcheck_v1', () {
      expect(AppCheckService.buildMarker, 'appcheck_v1');
    });

    test('token fetch succeeds first try: no retry', () async {
      final source = FakeTokenSource([() async => 'tok-1']);
      final svc = serviceWith(source);
      expect(await svc.fetchTokenWithRetry(), 'tok-1');
      expect(source.calls, 1);
    });

    test('token fetch retries ONCE on failure, then succeeds', () async {
      final source = FakeTokenSource([
        () async => throw StateError('boom'),
        () async => 'tok-2',
      ]);
      final svc = serviceWith(source);
      expect(await svc.fetchTokenWithRetry(), 'tok-2');
      expect(source.calls, 2);
    });

    test('token fetch gives up after one retry and returns null',
        () async {
      final source = FakeTokenSource([
        () async => throw StateError('boom'),
        () async => throw StateError('boom again'),
        () async => 'never-reached',
      ]);
      final svc = serviceWith(source);
      expect(await svc.fetchTokenWithRetry(), isNull);
      expect(source.calls, 2, reason: 'exactly one retry');
    });

    test('empty token counts as failure and is retried', () async {
      final source = FakeTokenSource([
        () async => '',
        () async => 'tok-3',
      ]);
      final svc = serviceWith(source);
      expect(await svc.fetchTokenWithRetry(), 'tok-3');
      expect(source.calls, 2);
    });

    test('creationHeaders carries version signal + token', () async {
      final svc = serviceWith(FakeTokenSource([() async => 'tok-x']));
      final headers = await svc.creationHeaders();
      expect(headers['X-Tabs-Client'], 'android/100232');
      expect(headers['X-Firebase-AppCheck'], 'tok-x');
    });

    testWidgets(
        'C-V3 pin: a never-completing token source cannot hold '
        'creationHeaders hostage — both attempts time out, the '
        'signal ships, no token header', (tester) async {
      final source = FakeTokenSource([
        () => Completer<String?>().future,
      ]);
      final svc = serviceWith(source);
      final pending = svc.creationHeaders();
      await tester.pump(AppCheckService.tokenAttemptTimeout);
      await tester.pump(AppCheckService.tokenAttemptTimeout);
      final headers = await pending;
      expect(source.calls, 2, reason: 'one retry, both attempts bounded');
      expect(headers['X-Tabs-Client'], 'android/100232');
      expect(headers.containsKey('X-Firebase-AppCheck'), isFalse);
    });

    test('creationHeaders omits token when fetch fails, keeps signal',
        () async {
      final svc = serviceWith(FakeTokenSource([
        () async => throw StateError('no token'),
      ]));
      final headers = await svc.creationHeaders();
      expect(headers['X-Tabs-Client'], 'android/100232');
      expect(headers.containsKey('X-Firebase-AppCheck'), isFalse);
    });
  });

  group('AuthApiClient App Check attach (creation calls only)', () {
    AuthApiClient clientFor(
      void Function(http.Request) capture, {
      required Future<Map<String, String>> Function() creationHeaders,
    }) {
      return AuthApiClient(
        creationHeaders: creationHeaders,
        client: MockClient((request) async {
          capture(request);
          return http.Response(
            jsonEncode({
              'token': 'tok123',
              'refreshToken': 'ref456',
              'userId': 'u1',
              'email': 'a@b.com',
            }),
            200,
          );
        }),
      );
    }

    Future<Map<String, String>> goodHeaders() async => {
          'X-Tabs-Client': 'android/100232',
          'X-Firebase-AppCheck': 'ac-token',
        };

    test('register attaches both headers', () async {
      late http.Request captured;
      final client = clientFor((r) => captured = r,
          creationHeaders: goodHeaders);
      final result = await client.register(
          email: 'a@b.com', password: 'pw', ageConfirmed: true);
      expect(result, isA<LoginSuccess>());
      expect(captured.headers['X-Tabs-Client'], 'android/100232');
      expect(captured.headers['X-Firebase-AppCheck'], 'ac-token');
      expect(captured.headers['Content-Type'], 'application/json');
    });

    test('google register-mode attaches; google sign-in does NOT',
        () async {
      late http.Request captured;
      var headerCalls = 0;
      final client = clientFor((r) => captured = r, creationHeaders: () async {
        headerCalls++;
        return goodHeaders();
      });
      await client.googleLogin(
          idToken: 'id', isRegisterMode: true, ageConfirmed: true);
      expect(captured.headers['X-Tabs-Client'], 'android/100232');
      expect(captured.headers['X-Firebase-AppCheck'], 'ac-token');
      expect(headerCalls, 1);

      await client.googleLogin(
          idToken: 'id', isRegisterMode: false, ageConfirmed: false);
      expect(captured.headers.containsKey('X-Tabs-Client'), isFalse);
      expect(captured.headers.containsKey('X-Firebase-AppCheck'), isFalse);
      expect(headerCalls, 1,
          reason: 'sign-in must not even consult the seam (AC-8)');
    });

    test('apple register-mode attaches; apple sign-in does NOT',
        () async {
      late http.Request captured;
      var headerCalls = 0;
      final client = clientFor((r) => captured = r, creationHeaders: () async {
        headerCalls++;
        return goodHeaders();
      });
      await client.appleLogin(
          idToken: 'id', isRegisterMode: true, ageConfirmed: true);
      expect(captured.headers['X-Tabs-Client'], 'android/100232');
      expect(captured.headers['X-Firebase-AppCheck'], 'ac-token');
      expect(headerCalls, 1);

      await client.appleLogin(
          idToken: 'id', isRegisterMode: false, ageConfirmed: false);
      expect(captured.headers.containsKey('X-Tabs-Client'), isFalse);
      expect(captured.headers.containsKey('X-Firebase-AppCheck'), isFalse);
      expect(headerCalls, 1);
    });

    test('login (sign-in) is byte-untouched: no attestation headers',
        () async {
      late http.Request captured;
      var headerCalls = 0;
      final client = clientFor((r) => captured = r, creationHeaders: () async {
        headerCalls++;
        return goodHeaders();
      });
      await client.login(email: 'a@b.com', password: 'pw');
      expect(captured.headers, {'Content-Type': 'application/json'});
      expect(headerCalls, 0);
    });

    test('token-fetch failure proceeds WITHOUT the token header',
        () async {
      late http.Request captured;
      // The real service shape on failure: signal only, no token.
      final svc = serviceWith(FakeTokenSource([
        () async => throw StateError('attestation down'),
      ]));
      final client = clientFor((r) => captured = r,
          creationHeaders: svc.creationHeaders);
      final result = await client.register(
          email: 'a@b.com', password: 'pw', ageConfirmed: true);
      expect(result, isA<LoginSuccess>(),
          reason: 'creation proceeds; the server decides (AC-D7)');
      expect(captured.headers['X-Tabs-Client'], 'android/100232');
      expect(captured.headers.containsKey('X-Firebase-AppCheck'), isFalse);
    });

    test('a THROWING header seam still proceeds with no headers',
        () async {
      late http.Request captured;
      final client = clientFor((r) => captured = r,
          creationHeaders: () async => throw StateError('seam broke'));
      final result = await client.register(
          email: 'a@b.com', password: 'pw', ageConfirmed: true);
      expect(result, isA<LoginSuccess>());
      expect(captured.headers.containsKey('X-Tabs-Client'), isFalse);
      expect(captured.headers.containsKey('X-Firebase-AppCheck'), isFalse);
    });
  });
}
