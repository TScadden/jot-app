import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'package:tabs_lab/src/features/auth/bandit_welcome_screen.dart';

import 'test_helpers.dart';

const fixtureHost = 'tabs-staging.example.test';
const fixtureUrl = 'https://$fixtureHost';

void main() {
  test('approved canonical dedicated HTTPS origin only', () {
    expect(TabsEnvironment.validStagingOrigin(fixtureHost, fixtureUrl), isTrue);
    for (final url in [
      '', 'http://$fixtureHost', '$fixtureUrl/', '$fixtureUrl:444',
      '$fixtureUrl/path', '$fixtureUrl?q=x', '$fixtureUrl#x',
      'https://me@$fixtureHost', TabsEnvironment.productionBaseUrl,
      'https://unapproved.example.test',
    ]) {
      expect(TabsEnvironment.validStagingOrigin(fixtureHost, url), isFalse);
    }
    for (final forbidden in ['api.jottracker.com', 'jottracker.com',
      'www.jottracker.com', '127.0.0.1', 'localhost', 'staging.example.test.']) {
      expect(TabsEnvironment.validStagingOrigin(forbidden, 'https://$forbidden'), isFalse);
    }
  });

  test('stage HTTP fence refuses prod, alternate host, credentials and redirects', () async {
    var calls = 0;
    final client = StagingApiClient(MockClient((request) async {
      calls++;
      expect(request.url.host, fixtureHost);
      expect(request.followRedirects, isFalse);
      return http.Response('', 302, headers: {'location': TabsEnvironment.productionBaseUrl});
    }), Uri.parse(fixtureUrl));
    for (final url in [
      TabsEnvironment.productionBaseUrl, 'https://other.example.test',
      'http://$fixtureHost', '$fixtureUrl:444', 'https://user@$fixtureHost',
    ]) {
      await expectLater(client.get(Uri.parse(url)), throwsStateError);
    }
    expect(calls, 0);
    final response = await client.get(Uri.parse('$fixtureUrl/api/auth/login'));
    expect(response.statusCode, 302);
    expect(calls, 1);
    client.close();
    final unapproved = StagingApiClient(MockClient((_) async =>
        throw StateError('must never reach network')), null);
    await expectLater(unapproved.get(Uri.parse(fixtureUrl)), throwsStateError);
    unapproved.close();
  });

  test('auth and authed API default to the same isolated build origin', () async {
    final expected = TabsEnvironment.isStaging ? fixtureUrl : TabsEnvironment.productionBaseUrl;
    expect(TabsEnvironment.validBuild, isTrue);
    expect(AuthApiClient.defaultBaseUrl, expected);
    expect(TabsBackend.defaultBaseUrl, expected);
    var authCalls = 0;
    final auth = AuthApiClient(client: MockClient((request) async {
      authCalls++;
      expect(request.url.origin, expected);
      expect(request.url.path, '/api/auth/login');
      if (TabsEnvironment.isStaging) expect(request.followRedirects, isFalse);
      return http.Response('{"error":"fixture"}', 400);
    }));
    await auth.login(email: 'fixture@example.test', password: 'test-only');
    expect(authCalls, 1);
    final session = FakeSessionStore()
      ..token = 'synthetic-token'
      ..email = 'fixture@example.test';
    var calls = 0;
    final tabs = TabsBackend(sessionStore: session, client: MockClient((request) async {
      calls++;
      expect(request.url.origin, expected);
      expect(request.headers['authorization'], 'Bearer synthetic-token');
      if (TabsEnvironment.isStaging) expect(request.followRedirects, isFalse);
      return http.Response('{}', 200);
    }));
    expect((await tabs.labsJsonRequest('GET', '/api/ai-consent'))?.status, 200);
    expect(calls, 1);
  });

  testWidgets('staging welcome warns about synthetic-only data, with email sign-in',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: BanditWelcomeScreen(
      onGoogle: () {}, onEmail: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('welcome_email')), findsOneWidget);
    if (TabsEnvironment.isStaging) {
      expect(find.textContaining('separate test account'), findsOneWidget);
      expect(find.byKey(const ValueKey('welcome_google')), findsNothing);
    } else {
      expect(find.byKey(const ValueKey('welcome_google')), findsOneWidget);
      expect(find.textContaining('separate test account'), findsNothing);
    }
  });
}
