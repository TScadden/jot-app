import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'test_helpers.dart';

void main() {
  late FakeSessionStore session;
  late DateTime now;
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    session = FakeSessionStore()
      ..token = 'expired'
      ..refreshToken = 'refresh'
      ..email = 'owner@example.test';
    now = DateTime.utc(2026, 12, 21, 12);
  });

  test('429 shares cooldown across screens and resumes with one refresh', () async {
    var pulls = 0, refreshes = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/refresh-token') {
        refreshes++;
        if (refreshes == 1) {
          return http.Response('{}', 429, headers: {'retry-after': '120'});
        }
        return http.Response(jsonEncode({'token':'rotated','refreshToken':'new-refresh'}), 200);
      }
      pulls++;
      return request.headers['Authorization'] == 'Bearer rotated'
          ? http.Response('{"isUnlimited":true}', 200)
          : http.Response('{}', 401);
    });
    TabsBackend make() => TabsBackend(client: client, sessionStore: session,
        refreshClock: () => now);
    final a = make(), b = make();
    expect(await a.fetchSyncPull(), isNull);
    expect(refreshes, 1);
    expect(pulls, 1);
    for (var i = 0; i < 40; i++) {
      expect(await b.fetchSyncPull(), isNull);
    }
    expect(refreshes, 1);
    expect(pulls, 1);
    expect(session.token, 'expired');
    expect(session.refreshToken, 'refresh');
    now = now.add(const Duration(seconds: 119));
    expect(await a.fetchSyncPull(), isNull);
    expect(refreshes, 1);
    now = now.add(const Duration(seconds: 1));
    final results = await Future.wait([a.fetchSyncPull(), b.fetchSyncPull()]);
    expect(refreshes, 2);
    expect(pulls, 2);
    expect(results.every((r) => r?['isUnlimited'] == true), isTrue);
    expect(session.token, 'rotated');
  });

  test('429 without Retry-After respects broader 15-minute auth window', () async {
    var refreshes = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/refresh-token') {
        refreshes++;
        return http.Response('{}', 429);
      }
      return http.Response('{}', 401);
    });
    final backend = TabsBackend(client: client, sessionStore: session,
        refreshClock: () => now);
    expect(await backend.fetchSyncPull(), isNull);
    now = now.add(const Duration(minutes: 14, seconds: 59));
    expect(await backend.fetchSyncPull(), isNull);
    expect(refreshes, 1);
    now = now.add(const Duration(seconds: 1));
    expect(await backend.fetchSyncPull(), isNull);
    expect(refreshes, 2);
    expect(session.token, 'expired');
  });

  test('a departure and new owner are not blocked by old cooldown', () async {
    var refreshes = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/refresh-token') {
        refreshes++;
        return http.Response('{}', 429);
      }
      if (request.headers['Authorization'] == 'Bearer new-owner') {
        return http.Response('{"isUnlimited":false}', 200);
      }
      return http.Response('{}', 401);
    });
    final backend = TabsBackend(client: client, sessionStore: session,
        refreshClock: () => now);
    expect(await backend.fetchSyncPull(), isNull);
    await session.saveSession(token: 'new-owner', refreshToken:'other',
        email:'new@example.test');
    expect((await backend.fetchSyncPull())?['isUnlimited'], false);
    expect(refreshes, 1);
  });

  testWidgets('a 95s full pull stays single-flight and caches its late answer', (tester) async {
    var pulls=0;
    final held=Completer<http.Response>();
    final client=MockClient((request) async {
      pulls++;
      return held.future;
    });
    final a=TabsBackend(client:client,sessionStore:session);
    final b=TabsBackend(client:client,sessionStore:session);
    var firstDone=false;
    final first=a.fetchSyncPull().then((v) {firstDone=true; return v;});
    await tester.pump();
    await tester.pump(const Duration(seconds:21));
    expect(firstDone,isTrue);
    expect(await first,isNull);
    for(var i=0;i<3;i++){
      final next=b.fetchSyncPull();
      await tester.pump();
      await tester.pump(const Duration(seconds:21));
      expect(await next,isNull);
      expect(pulls,1);
    }
    await tester.pump(const Duration(seconds:11));
    held.complete(http.Response('{"isUnlimited":true}',200));
    await tester.pump();
    expect((await b.fetchSyncPull())?['isUnlimited'],isTrue);
    expect(pulls,1);
  });

  testWidgets('late slow pull from old account never fills new cache', (tester) async {
    final held=Completer<http.Response>();
    final client=MockClient((request) async {
      if(request.headers['Authorization']=='Bearer new-owner'){
        return http.Response('{"isUnlimited":false}',200);
      }
      return held.future;
    });
    final backend=TabsBackend(client:client,sessionStore:session);
    final old=backend.fetchSyncPull();
    await tester.pump();
    await tester.pump(const Duration(seconds:21));
    expect(await old,isNull);
    await session.saveSession(token:'new-owner',refreshToken:'other',
        email:'new@example.test');
    expect((await backend.fetchSyncPull())?['isUnlimited'],false);
    held.complete(http.Response('{"isUnlimited":true}',200));
    await tester.pump();
    expect((await backend.fetchSyncPull())?['isUnlimited'],false);
  });

  test('in-flight 401s share a single rate-limited refresh', () async {
    var refreshes=0;
    final held = Completer<http.Response>();
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/refresh-token') {
        refreshes++;
        return held.future;
      }
      return http.Response('{}', 401);
    });
    final a=TabsBackend(client:client,sessionStore:session,refreshClock:()=>now);
    final b=TabsBackend(client:client,sessionStore:session,refreshClock:()=>now);
    final aResult=a.fetchSyncPull();
    final bResult=b.fetchHabitsOrNull();
    await Future<void>.delayed(Duration.zero);
    held.complete(http.Response('{}',429,headers:{'retry-after':'60'}));
    expect(await aResult,isNull);
    expect(await bResult,isNull);
    expect(refreshes,1);
    expect(await b.fetchHabitsOrNull(),isNull);
    expect(refreshes,1);
  });
}
