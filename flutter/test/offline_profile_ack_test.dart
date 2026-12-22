import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

void main() {
  const owner = 'profile-offline@example.test';
  final cache = OfflineSyncSnapshot.instance;
  late FakeSessionStore session;
  setUp(() async {
    TabsBackend.debugResetSharedCaches();
    final disk = <String, String>{};
    cache.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    session = FakeSessionStore()..token = 'token'..email = owner;
    await cache.savePull({'profile': {
      'reminders': jsonEncode([{'title': 'Before'}]),
      'medications': jsonEncode([{'name': 'Existing'}]),
    }}, owner: owner);
  });

  test('accepted profile mutation updates only confirmed displayed fields',
      () async {
    final b = TabsBackend(sessionStore: session,
      client: MockClient((r) async => http.Response('{"success":true}', 200)));
    final fields = {
      'reminders': jsonEncode([{'title': 'After'}]),
      'medications': null,
      'userLists': jsonEncode([
        {'name': 'Shopping', 'items': ['milk']},
        {'name': '__user_notes__', 'items': ['private|body']},
      ]),
    };
    expect(await b.postSyncProfile(fields), isTrue);
    await Future<void>.delayed(Duration.zero);
    final viewed = await cache.profile(owner: owner);
    expect(viewed?['reminders'], fields['reminders']);
    expect(viewed?['medications'], jsonEncode([{'name': 'Existing'}]));
    expect(jsonEncode(viewed?['userLists']), contains('Shopping'));
    expect(jsonEncode(viewed?['userLists']), isNot(contains('__user_notes__')));
  });

  test('refused profile write does not replace saved display', () async {
    final b = TabsBackend(sessionStore: session,
      client: MockClient((r) async => http.Response('{}', 500)));
    expect(await b.postSyncProfile({'reminders': '[]'}), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect((await cache.profile(owner: owner))?['reminders'],
        jsonEncode([{'title': 'Before'}]));
  });

  test('stale generation cannot change saved display',
      () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final b = TabsBackend(sessionStore: session, client: MockClient((r) {
      started.complete();
      return response.future;
    }));
    final pending = b.postSyncProfile({'reminders': '[]'});
    await started.future;
    await session.saveSession(token: 'other-token', refreshToken: 'refresh',
        email: 'different@example.test');
    response.complete(http.Response('{"success":true}', 200));
    await pending;
    await Future<void>.delayed(Duration.zero);
    expect((await cache.profile(owner: owner))?['reminders'],
        jsonEncode([{'title': 'Before'}]));
  });
}
