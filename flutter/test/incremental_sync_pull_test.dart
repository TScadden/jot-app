import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/incremental_sync_pull.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'test_helpers.dart';

SyncJson page(String mode, String next, {
  bool more = false, bool profilePresent = false, Object? profile,
  int? revision, List<SyncJson> entries = const [],
  List<SyncJson> categories = const [], List<SyncJson> insights = const [],
  List<SyncJson> sessions = const [], List<SyncJson> messages = const [],
  List<SyncJson> documents = const [], List<SyncJson> tombstones = const [],
}) => {
  'syncMode': mode, 'resetRequired': false, 'nextCursor': next,
  'hasMore': more, 'entries': entries, 'categories': categories,
  'insights': insights, 'coachSessions': sessions, 'coachMessages': messages,
  'documents': documents, 'tombstones': tombstones,
  'isUnlimited': true, 'isAdmin': false, 'nickname': null, 'tag': null,
  if (profilePresent) 'profile': profile,
  'profileRevision': ?revision,
};

SyncJson entry(String id, int timestamp) => {'id': id, 'timestamp': '$timestamp'};

class Harness {
  SyncJson? checkpoint;
  bool current = true;
  bool failCommit = false;
  int clears = 0;
  final requests = <String>[];
  final responses = <String, SyncPage?>{};
  static const scope = 'https://qa.invalid/account-a';

  void answer(String cursor, SyncJson result, {int status = 200}) {
    // Use decoded JSON, just like TabsBackend's HTTP transport. An
    // untyped empty Dart map in a fixture is not a decoded JSON object.
    responses[cursor] = (
      status: status,
      body: jsonDecode(jsonEncode(result)) as SyncJson,
    );
  }

  Future<SyncJson?> run({int maxPages = 100, String owner = scope}) =>
    CursorPullDriver(
      scope: owner, maxPages: maxPages,
      readPage: (cursor) async {
        requests.add(cursor);
        return responses[cursor];
      },
      readCheckpoint: () async => checkpoint,
      commitCheckpoint: (next) async {
        if (failCommit) return false;
        checkpoint = jsonDecode(jsonEncode(next)) as SyncJson;
        return true;
      },
      clearCheckpoint: () async { clears++; checkpoint = null; return true; },
      stillCurrent: () async => current,
    ).pull();
}

class CursorTestSession extends FakeSessionStore {
  String? checkpoint;
  @override
  Future<String?> readIncrementalCheckpoint() async => checkpoint;
  @override
  Future<bool> writeIncrementalCheckpoint(String encoded) async {
    checkpoint = encoded;
    return true;
  }
  @override
  Future<bool> clearIncrementalCheckpoint() async {
    checkpoint = null;
    return true;
  }
}

void main() {
  test('all collections converge, ordered legacy body, tombstones before upserts', () async {
    final h = Harness();
    h.answer('START', page('snapshot', 'p2', more: true,
        profilePresent: true, profile: {'age': 21}, revision: 7,
        entries: [entry('1', 10), entry('2', 40)],
        categories: [{'id': 4, 'clientId': null, 'sortOrder': 3}]));
    h.answer('p2', page('snapshot', 'd1',
        entries: [entry('uuid', 20)], revision: 7,
        categories: [{'id': null, 'clientId': 'cat-uuid', 'sortOrder': 1}],
        insights: [{'id': 'i', 'timestamp': '100'}],
        sessions: [{'id': 's', 'updatedAt': '20'}],
        messages: [{'id': 'm', 'timestamp': '10', 'sessionId': 's'}],
        documents: [{'id': 'doc'}]));
    h.answer('d1', page('delta', 'd2', more: true,
        entries: [entry('new-uuid', 50)], tombstones: [
          {'collection': 'entries', 'id': '2'},
          {'collection': 'categories', 'id': 4, 'clientId': null},
          {'collection': 'coachSessions', 'id': 's'},
          {'collection': 'coachMessages', 'id': 'm'},
        ], profilePresent: true, profile: {'age': 22}, revision: 8));
    h.answer('d2', page('delta', 'd3',
        entries: [entry('uuid', 30)], profilePresent: true,
        profile: {'age': 19}, revision: 6));
    final body = (await h.run())!;
    expect(h.requests, ['START','p2','d1','d2']);
    expect((body['entries'] as List).map((r) => r['id']),
        ['new-uuid','uuid','1']);
    expect(body['categories'], [{'id': null, 'clientId': 'cat-uuid', 'sortOrder': 1}]);
    expect(body['coachSessions'], isEmpty);
    expect(body['coachMessages'], isEmpty);
    expect(body['insights'], hasLength(1));
    expect(body['documents'], hasLength(1));
    expect(body['profile'], {'age':22});
    expect(body.containsKey('nextCursor'), isFalse);
    expect(h.checkpoint?['cursor'], 'd3');
    h.answer('d3', page('delta', 'd4', profilePresent: true,
        profile: null, revision: 9));
    final cleared = (await h.run())!;
    expect(cleared['profile'], isEmpty);
    h.answer('d4', page('delta','d5'));
    expect((await h.run())?['profile'], isEmpty);
  });

  test('mid-snapshot interruption resumes without exposing a partial body', () async {
    final h = Harness();
    h.answer('START', page('snapshot','p2', more:true,
      profilePresent:true, profile:{}, revision:0, entries:[entry('a',1)]));
    expect(await h.run(), isNull);
    expect(h.checkpoint?['cursor'],'p2');
    h.answer('p2', page('snapshot','d1', entries:[entry('b',2)], revision:0));
    expect(await h.run(), isNull);
    expect(h.checkpoint?['cursor'],'d1');
    h.answer('d1', page('delta','d2'));
    expect((await h.run())?['entries'], hasLength(2));
    expect(h.requests, ['START','p2','p2','d1','d1']);
  });

  test('failed durable receipt replays the same page instead of advancing', () async {
    final h=Harness();
    h.answer('START', page('snapshot','d1', profilePresent:true, profile:{},
      revision:0, entries:[entry('a',1)]));
    h.failCommit=true;
    expect(await h.run(),isNull);
    expect(h.checkpoint,isNull);
    h.failCommit=false;
    h.answer('d1',page('delta','d2',entries:[entry('a',2)]));
    expect((await h.run())?['entries'],[entry('a',2)]);
    expect(h.requests,['START','START','d1']);
  });

  test('malformed later page is rejected without changing checkpoint', () async {
    final h=Harness();
    h.answer('START',page('snapshot','p2',more:true,profilePresent:true,profile:{},revision:0));
    h.answer('p2',page('snapshot','d1')..remove('categories'));
    expect(await h.run(),isNull);
    expect(h.checkpoint?['cursor'],'p2');
  });

  test('pruned cursor resets once, repeated reset is bounded, mismatch stops', () async {
    final h=Harness();
    h.answer('START',page('snapshot','d1',profilePresent:true,profile:{},revision:0));
    h.answer('d1',page('delta','d2'));
    expect(await h.run(),isNotNull);
    h.answer('d2',{'resetRequired':true,'reason':'cursor_pruned'});
    h.answer('START',page('snapshot','new-d1',profilePresent:true,profile:{},revision:0));
    h.answer('new-d1',page('delta','new-d2'));
    expect(await h.run(),isNotNull);
    expect(h.clears,1);
    h.answer('new-d2',{'resetRequired':true,'reason':'account_mismatch'});
    expect(await h.run(),isNull);
    expect(h.checkpoint,isNull);
    expect(h.requests.last,'new-d2');
    h.answer('START',{'resetRequired':true,'reason':'snapshot_expired'});
    expect(await h.run(),isNull);
    expect(h.requests.reversed.take(2),['START','START']);
  });

  test('invalid cursor and wrong owner reset without reading foreign rows', () async {
    final h=Harness();
    h.answer('START',page('snapshot','d1',profilePresent:true,profile:{},revision:0,
      entries:[entry('old-owner',1)]));
    h.answer('d1',page('delta','d2'));
    expect(await h.run(),isNotNull);
    h.answer('d2',{'error':'SYNC_CURSOR_INVALID'},status:400);
    h.answer('START',page('snapshot','d3',profilePresent:true,profile:{},revision:0));
    h.answer('d3',page('delta','d4'));
    expect((await h.run())?['entries'],isEmpty);
    h.answer('START',page('snapshot','other-d1',profilePresent:true,profile:{},revision:0,
      entries:[entry('other-owner',2)]));
    h.answer('other-d1',page('delta','other-d2'));
    expect((await h.run(owner:'account-b'))?['entries'],[entry('other-owner',2)]);
  });

  test('bounded page budget is resumable, and departure prevents more requests', () async {
    final h=Harness();
    h.answer('START',page('snapshot','d1',profilePresent:true,profile:{},revision:0));
    expect(await h.run(maxPages:1),isNull);
    expect(h.checkpoint?['cursor'],'d1');
    h.current=false;
    expect(await h.run(),isNull);
    expect(h.requests,['START']);
  });

  test('production uses legacy path even in an opt-in test build', () async {
    TabsBackend.debugResetSharedCaches();
    final session = CursorTestSession()
      ..token='token'..email='qa@example.test'..userId='synthetic-qa';
    final backend=TabsBackend(sessionStore:session,client:MockClient((request) async {
      expect(request.url.queryParameters.containsKey('cursor'),isFalse);
      return http.Response('{"isUnlimited":true}',200);
    }));
    expect((await backend.fetchSyncPull())?['isUnlimited'],true);
    expect(session.checkpoint,isNull);
  });

  const stageEnabled = String.fromEnvironment('TABS_INCREMENTAL_SYNC_STAGING_URL') ==
      'https://qa.invalid' &&
      String.fromEnvironment('TABS_INCREMENTAL_SYNC_TEST_USER_ID') == 'synthetic-qa';
  test('real backend choke point single-flights staged pages and resumes delta', () async {
    TabsBackend.debugResetSharedCaches();
    final session = CursorTestSession()
      ..token='token'..email='qa@example.test'..userId='synthetic-qa';
    final cursors=<String>[];
    final held = Completer<http.Response>();
    final client=MockClient((request) async {
      final cursor=request.url.queryParameters['cursor']!;
      expect(request.headers['Authorization'],'Bearer token');
      cursors.add(cursor);
      if (cursor == 'START') return held.future;
      if (cursor == 'd1') {
        return http.Response(jsonEncode(page('delta','d2',
          entries:[entry('b',2)])),200);
      }
      return http.Response(jsonEncode(page('delta','d3',
          tombstones:[{'collection':'entries','id':'a'}])),200);
    });
    TabsBackend make() => TabsBackend(sessionStore:session, client:client,
        baseUrl:'https://qa.invalid');
    final a=make(), b=make();
    final first=a.fetchSyncPull(), second=b.fetchSyncPull();
    held.complete(http.Response(jsonEncode(page('snapshot','d1',
        profilePresent:true,profile:{},revision:0,entries:[entry('a',1)])),200));
    expect((await first)?['entries'],hasLength(2));
    expect((await second)?['entries'],hasLength(2));
    expect(cursors,['START','d1']);
    a.invalidateSyncPull();
    expect((await b.fetchSyncPull())?['entries'],[entry('b',2)]);
    expect(cursors,['START','d1','d2']);
    expect(jsonDecode(session.checkpoint!)['cursor'],'d3');
  }, skip: !stageEnabled);
  test('stage flag never activates for another account and late page cannot cross a switch', () async {
    TabsBackend.debugResetSharedCaches();
    final session=CursorTestSession()
      ..token='old'..email='qa@example.test'..userId='synthetic-qa';
    final hold=Completer<http.Response>();
    final seen=Completer<void>();
    final client=MockClient((request) async {
      if (request.headers['Authorization']=='Bearer old') {
        expect(request.url.queryParameters['cursor'],'START');
        if(!seen.isCompleted) seen.complete();
        return hold.future;
      }
      expect(request.url.queryParameters.containsKey('cursor'),isFalse);
      return http.Response('{"isUnlimited":false}',200);
    });
    final backend=TabsBackend(sessionStore:session,client:client,baseUrl:'https://qa.invalid');
    final departed=backend.fetchSyncPull();
    await seen.future;
    await session.saveSession(token:'new',refreshToken:'refresh',
        email:'other@example.test',userId:'other-account');
    expect((await backend.fetchSyncPull())?['isUnlimited'],false);
    hold.complete(http.Response(jsonEncode(page('snapshot','d1',
        profilePresent:true,profile:{},revision:0,entries:[entry('private',1)])),200));
    expect(await departed,isNull);
    expect(session.checkpoint,isNull);
  }, skip: !stageEnabled);
  test('staging refresh stays on the same staging origin', () async {
    TabsBackend.debugResetSharedCaches();
    final session=CursorTestSession()
      ..token='expired'..refreshToken='stage-refresh'
      ..email='qa@example.test'..userId='synthetic-qa';
    var refreshes=0;
    final client=MockClient((request) async {
      expect(request.url.host,'qa.invalid');
      if (request.url.path=='/api/auth/refresh-token') {
        refreshes++;
        return http.Response('{"token":"rotated","refreshToken":"new-stage-refresh"}',200);
      }
      if (request.headers['Authorization']=='Bearer expired') {
        return http.Response('{}',401);
      }
      final cursor=request.url.queryParameters['cursor'];
      return http.Response(jsonEncode(cursor=='START'
          ? page('snapshot','d1',profilePresent:true,profile:{},revision:0)
          : page('delta','d2')),200);
    });
    final backend=TabsBackend(sessionStore:session,client:client,baseUrl:'https://qa.invalid');
    expect(await backend.fetchSyncPull(),isNotNull);
    expect(refreshes,1);
  }, skip: !stageEnabled);
}
