import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

/// Habits cache epoch — fail-first for the founder's VC 100260
/// report (Dec 10, 2026): "habits keep coming back after I click
/// Done," on the Habits screen. Diagnosis of record:
/// FOUNDER-HABITS-RESURRECT.md §2A (mechanism PROVEN).
///
/// A `GET /api/habits` that STARTED before a successful habit write
/// could land after it and stamp its pre-write snapshot into the
/// shared habits cache unconditionally; the 5-minute TTL then
/// served the habit as not-done, and a caller arriving after the
/// write was handed the pre-write in-flight future directly. The
/// sync pull got both protections in Nov 2026 (in-flight slot drop
/// in [TabsBackend.invalidateSyncPull], fetch-epoch discipline in
/// `_getSyncPullEpochChecked`); the habits cache never did.
///
/// These tests gate the first GET on a [Completer] so the race is
/// deterministic, following the perf_pull_sharing_test.dart harness
/// pattern (TabsBackend over a scripted MockClient, request counts
/// as the observable).
void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  test('(a) an in-flight fetch landing after a successful logHabit '
      'does not poison the cache', () async {
    final h = _Harness('tok-habits-epoch-a');
    final backend = h.make();

    final first = backend.fetchHabitsOrNull();
    await h.getStarted.future; // GET in flight, pre-write snapshot held
    final ok = await backend.logHabit(
        habitId: 'h1', date: _Harness.date, completed: true);
    expect(ok, isTrue);
    h.releaseGet();

    // The in-flight caller keeps the snapshot it asked for — that
    // delivery is not the bug. The CACHE must not keep it.
    final stale = await first;
    expect(stale!.single.logs, isEmpty);

    // The next read must refetch and see the post-write list.
    // Pre-fix: the stale stamp is served from cache (GET count
    // stays 1, logs empty) — RED.
    final next = await backend.fetchHabitsOrNull();
    expect(h.counts['/api/habits'], 2);
    expect(next!.single.logs, [_Harness.date]);

    // And the fresh list is what the cache now serves.
    final cached = await backend.fetchHabitsOrNull();
    expect(h.counts['/api/habits'], 2);
    expect(cached!.single.logs, [_Harness.date]);
  });

  test('(b) a caller arriving after the write is not handed the '
      'pre-write in-flight fetch', () async {
    final h = _Harness('tok-habits-epoch-b');
    final backend = h.make();

    final first = backend.fetchHabitsOrNull();
    await h.getStarted.future;
    final ok = await backend.logHabit(
        habitId: 'h1', date: _Harness.date, completed: true);
    expect(ok, isTrue);

    // Arrives after the write, while the pre-write GET is still
    // out. Pre-fix it joins that fetch and renders the pre-write
    // list — RED. Post-fix it starts a fresh fetch.
    final secondFuture = backend.fetchHabitsOrNull();
    h.releaseGet();
    final second = await secondFuture;
    expect(second!.single.logs, [_Harness.date]);
    expect(h.counts['/api/habits'], 2);

    // The pre-write fetch's own caller still gets its snapshot…
    final stale = await first;
    expect(stale!.single.logs, isEmpty);

    // …but its late landing must not overwrite the fresh cache.
    final cached = await backend.fetchHabitsOrNull();
    expect(h.counts['/api/habits'], 2);
    expect(cached!.single.logs, [_Harness.date]);
  });

  test('late pre-write display read never replaces a newer habit state', () async {
    final h = _Harness('tok-habits-display-epoch');
    final backend = h.make();
    final first = backend.fetchHabitsDisplayFresh();
    await h.getStarted.future;
    expect(await backend.logHabit(habitId: 'h1', date: _Harness.date,
        completed: true), isTrue);
    h.releaseGet();
    expect(await first, isNull);
    final fresh = await backend.fetchHabitsDisplayFresh();
    expect(fresh!.single.logs, [_Harness.date]);
    expect(h.counts['/api/habits'], 2);
  });

  test('(c) a FAILED logHabit does not invalidate: the in-flight '
      'fetch still stamps and serves from cache', () async {
    final h = _Harness('tok-habits-epoch-c', logStatus: 500);
    final backend = h.make();

    final first = backend.fetchHabitsOrNull();
    await h.getStarted.future;
    final ok = await backend.logHabit(
        habitId: 'h1', date: _Harness.date, completed: true);
    expect(ok, isFalse);
    h.releaseGet();

    final landed = await first;
    expect(landed!.single.logs, isEmpty);

    // Armor-integrity guard (passes before and after the fix): a
    // failed write changed nothing on the server, so the landed
    // fetch's stamp stands and the next read is a cache serve.
    final cached = await backend.fetchHabitsOrNull();
    expect(h.counts['/api/habits'], 1);
    expect(cached!.single.logs, isEmpty);
  });
}

/// A scripted habits server holding ONE habit. A 200 log POST flips
/// the server-side logs to [date] (or back to [] on un-complete);
/// any other log status leaves them untouched. The FIRST
/// `GET /api/habits` is gated on a Completer and answers with the
/// snapshot captured when it STARTED; later GETs answer immediately
/// with the server's current state.
class _Harness {
  _Harness(this.token, {this.logStatus = 200});

  static const date = '2026-12-10';

  final String token;
  final int logStatus;
  final counts = <String, int>{};
  final getStarted = Completer<void>();
  final _gate = Completer<void>();
  List<String> _serverLogs = const [];
  bool _gateUsed = false;

  late final http.Client client = MockClient((request) async {
    final path = request.url.path;
    counts[path] = (counts[path] ?? 0) + 1;
    if (path == '/api/habits') {
      if (!_gateUsed) {
        _gateUsed = true;
        final snapshot = List<String>.of(_serverLogs);
        if (!getStarted.isCompleted) getStarted.complete();
        await _gate.future;
        return http.Response(
          jsonEncode({
            'habits': [_habitJson(snapshot)]
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'habits': [_habitJson(_serverLogs)]
        }),
        200,
      );
    }
    if (path == '/api/habits/log') {
      if (logStatus == 200) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        _serverLogs = body['is_completed'] == true ? const [date] : const [];
      }
      return http.Response('{}', logStatus);
    }
    return http.Response('{}', 200);
  });

  TabsBackend make() {
    final store = FakeSessionStore()..token = token;
    return TabsBackend(client: client, sessionStore: store);
  }

  void releaseGet() {
    if (!_gate.isCompleted) _gate.complete();
  }

  static Map<String, dynamic> _habitJson(List<String> logs) => {
        'id': 'h1',
        'title': 'Meditate',
        'logs': logs,
      };
}
