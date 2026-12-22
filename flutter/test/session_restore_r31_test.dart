import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/auth/email_verification_screen.dart';
import 'package:tabs_lab/src/features/auth/login_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/onboarding/welcome_screen.dart';

import 'test_helpers.dart';

/// Round 31 — session restore + refresh-token regression tests.
///
/// All tokens here are OBVIOUSLY FAKE test fixtures — no real
/// credentials anywhere near this file (Vera rule).
const _oldAccess = 'fake-access-old';
const _oldRefresh = 'fake-refresh-old';
const _newAccess = 'fake-access-new';
const _newRefresh = 'fake-refresh-new';
const _email = 'founder@tabs.app';

FakeSessionStore _seededStore() => FakeSessionStore()
  ..token = _oldAccess
  ..refreshToken = _oldRefresh
  ..email = _email;

/// Round 33 — in-memory [OnboardingStore] for AppFlow widget tests
/// (same withStorage pattern as onboarding_r32_test.dart).
///
/// Why this exists: Round 32 layered the onboarding gate INSIDE
/// _restoreSession, and AppFlow's default OnboardingStore is backed
/// by flutter_secure_storage — a platform channel whose futures
/// never complete under FakeAsync. The pre-Round-33 fixtures here
/// injected only the session store, so the gate's first await
/// stalled the restore forever and every restored session sat on
/// Welcome (verified by diagnostic: hasAnyState() never completed,
/// MainShell 0 / Welcome 1 / OnboardingFlow 0). The production gate
/// logic was NOT misrouting: with a real store injected, a keyless
/// legacy session lands home per the Round 32 backfill design.
/// An EMPTY map is exactly a pre-Round-32 stored session: a valid
/// session with no onboarding keys at all.
OnboardingStore _fakeOnboardingStore(Map<String, String> map) =>
    OnboardingStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

/// Round 31 fix pass — a seeded store whose EMAIL read throws
/// (Vera NIT 2): the token read still succeeds, so restore must
/// route home with a null email instead of aborting to welcome.
class _EmailThrowingStore extends FakeSessionStore {
  @override
  Future<String?> readEmail() async =>
      throw StateError('fake email read failure');
}

/// VC 100134 — a seeded store whose VERIFIED-flag read throws:
/// restore must fail OPEN (verified) and land home, never lock an
/// existing user behind a code screen on a keystore hiccup.
class _VerifiedThrowingStore extends FakeSessionStore {
  @override
  Future<bool?> readEmailVerified() async =>
      throw StateError('fake verified read failure');
}

class _LaunchTokenStore extends FakeSessionStore {
  int failures = 0;
  Completer<String?>? deferredRead;

  @override
  Future<String?> readToken() async {
    if (failures > 0) {
      failures--;
      throw StateError('fake token read failure');
    }
    final deferred = deferredRead;
    if (deferred != null) return deferred.future;
    return super.readToken();
  }
}

void main() {
  // Oct 26, 2026 perf package: the sync-pull/habits caches are STATIC
  // and session-keyed, and every case here reuses the same tokens —
  // reset between cases so one case's cached pull body cannot be
  // served to the next case's fresh fake server.
  setUp(TabsBackend.debugResetSharedCaches);
  setUp(() {
    TabsBackend.onSessionExpired = null;
  });
  tearDown(() {
    TabsBackend.onSessionExpired = null;
  });

  group('AuthApiClient.refreshSession', () {
    test('posts the native payload and parses rotated tokens', () async {
      late http.Request captured;
      final client = AuthApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
            200,
          );
        }),
      );

      final result = await client.refreshSession(_oldRefresh);

      expect(captured.url.toString(),
          'https://api.jottracker.com/api/auth/refresh-token');
      expect(captured.method, 'POST');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body, {'refreshToken': _oldRefresh});
      expect(result, isA<RefreshSuccess>());
      final success = result as RefreshSuccess;
      expect(success.token, _newAccess);
      expect(success.refreshToken, _newRefresh);
    });

    test('401 and 403 are definitive failures', () async {
      for (final status in [401, 403]) {
        final client = AuthApiClient(
          client: MockClient(
              (_) async => http.Response('{"error":"nope"}', status)),
        );
        final result = await client.refreshSession(_oldRefresh);
        expect(result, isA<RefreshDefinitiveFailure>(), reason: '$status');
      }
    });

    test('error strings expired/revoked/invalid/disabled are definitive',
        () async {
      for (final error in [
        'Refresh token expired',
        'Token REVOKED',
        'invalid refresh token',
        'Account disabled',
      ]) {
        final client = AuthApiClient(
          client: MockClient((_) async =>
              http.Response(jsonEncode({'error': error}), 200)),
        );
        final result = await client.refreshSession(_oldRefresh);
        expect(result, isA<RefreshDefinitiveFailure>(), reason: error);
      }
    });

    test('5xx is a temporary failure', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('boom', 500)),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
    });

    // Round 31 fix pass (Vera BLOCKER 1) — the keyword check is
    // status-gated to HTTP 200, native order. A 500 whose body
    // happens to contain a keyword is a server blip, NOT a dead
    // session.
    test(
        '500 with a keyword error body is TEMPORARY (status-gated '
        'taxonomy)', () async {
      final client = AuthApiClient(
        client: MockClient((_) async =>
            http.Response('{"error":"invalid token"}', 500)),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
    });

    test(
        '400 with a keyword error body is TEMPORARY, never '
        'definitive', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
            '{"error":"refresh token revoked"}', 400)),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
    });

    test('transport failure is a temporary failure', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => throw const SocketException('off')),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
    });

    test('200 with a blank rotated token is temporary, never success',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
            jsonEncode({'token': _newAccess, 'refreshToken': ''}), 200)),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
    });

    // Round 31 fix pass (Vera SHOULD-FIX 3) — the mirror of the
    // blank-refresh case above: a blank ACCESS token in a 200 is
    // equally a server bug, never a success and never definitive.
    test(
        '200 with a blank ACCESS token (non-blank refresh) is '
        'temporary, never success', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
            jsonEncode({'token': '', 'refreshToken': _newRefresh}),
            200)),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
    });

    test('unparseable 200 body is a temporary failure', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('not json', 200)),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
    });

    // Refresh self-heal package — the server's grace response for
    // a replayed just-rotated token is its OWN result type:
    // distinctly not definitive (the session must survive) and
    // not a plain temporary (the caller can actively heal from
    // the session store). The exact string matches none of the
    // definitive keywords (no 'expired'/'revoked'/'invalid'/
    // 'disabled' substring), verified by this test passing
    // against the keyword check that runs after it.
    test(
        '200 refresh_already_rotated is RefreshAlreadyRotated, '
        'explicitly NOT definitive', () async {
      for (final error in [
        'refresh_already_rotated',
        'REFRESH_ALREADY_ROTATED',
        'Refresh_Already_Rotated',
      ]) {
        final client = AuthApiClient(
          client: MockClient((_) async => http.Response(
              jsonEncode({
                'error': error,
                'message': 'This refresh token was already rotated.',
              }),
              200)),
        );
        final result = await client.refreshSession(_oldRefresh);
        expect(result, isA<RefreshAlreadyRotated>(), reason: error);
        expect(result, isNot(isA<RefreshDefinitiveFailure>()),
            reason: error);
        expect(result, isNot(isA<RefreshTemporaryFailure>()),
            reason: error);
        expect(result, isNot(isA<RefreshSuccess>()), reason: error);
      }
    });

    // The grace case is an EXACT match: a longer error string
    // merely containing the phrase does not take it (and this one
    // carries no keyword and no token pair, so it stays
    // temporary — never definitive, never success).
    test(
        '200 with a longer error merely containing the grace '
        'phrase is temporary, not RefreshAlreadyRotated', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
            jsonEncode({
              'error': 'refresh_already_rotated upstream hiccup',
            }),
            200)),
      );
      final result = await client.refreshSession(_oldRefresh);
      expect(result, isA<RefreshTemporaryFailure>());
      expect(result, isNot(isA<RefreshAlreadyRotated>()));
    });
  });

  group('TabsBackend 401 → refresh → retry-once', () {
    test(
        'expired access + valid refresh: refreshes once, retries with '
        'the new token, stores the rotated pair, email unchanged',
        () async {
      final store = _seededStore();
      var refreshCalls = 0;
      var pullCalls = 0;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshCalls++;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['refreshToken'], _oldRefresh);
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          if (request.url.path == '/api/sync/pull') {
            pullCalls++;
            if (request.headers['Authorization'] == 'Bearer $_oldAccess') {
              return http.Response('{"error":"expired"}', 401);
            }
            if (request.headers['Authorization'] == 'Bearer $_newAccess') {
              return http.Response(
                jsonEncode({
                  'entries': [],
                  'profile': {'currentStreak': 12, 'bestStreak': 30},
                }),
                200,
              );
            }
          }
          return http.Response('not found', 404);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, 12);
      expect(streak.best, 30);
      expect(refreshCalls, 1);
      expect(pullCalls, 2); // original + exactly one retry
      expect(store.token, _newAccess);
      expect(store.refreshToken, _newRefresh);
      expect(store.email, _email);
    });

    test('concurrent 401s share a single refresh (single-flight)',
        () async {
      final store = _seededStore();
      var refreshCalls = 0;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshCalls++;
            // Small delay so both 401s land while refresh is in flight.
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          final authed =
              request.headers['Authorization'] == 'Bearer $_newAccess';
          if (!authed) return http.Response('{"error":"expired"}', 401);
          if (request.url.path == '/api/sync/pull') {
            return http.Response(
              jsonEncode({
                'entries': [],
                'profile': {'currentStreak': 7, 'bestStreak': 9},
              }),
              200,
            );
          }
          if (request.url.path == '/api/friends/list') {
            return http.Response(
              jsonEncode({
                'friends': [
                  {
                    'id': '1',
                    'nickname': 'Fake Friend',
                    'tag': '#0001',
                    'status': 'active',
                    'level': 3,
                  },
                ],
              }),
              200,
            );
          }
          return http.Response('not found', 404);
        }),
        sessionStore: store,
      );

      final results = await Future.wait([
        backend.fetchStreak(),
        backend.fetchFriendsList(),
      ]);

      expect((results[0] as ({int? current, int? best})).current, 7);
      expect((results[1] as List).length, 1);
      expect(refreshCalls, 1);
      expect(store.token, _newAccess);
    });

    test(
        'definitive refresh rejection (401): session cleared, '
        'onSessionExpired fired once, caller gets its normal failure',
        () async {
      final store = _seededStore();
      var expiredCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            return http.Response('{"error":"Refresh token expired"}', 401);
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(streak.best, isNull);
      expect(store.token, isNull);
      expect(store.refreshToken, isNull);
      expect(store.email, isNull);
      expect(expiredCalls, 1);
    });

    test(
        'temporary refresh failure (5xx) on a 401: session preserved, '
        'no session-expired callback, caller gets its normal failure',
        () async {
      final store = _seededStore();
      var expiredCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            return http.Response('server boom', 500);
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, _oldRefresh);
      expect(store.email, _email);
      expect(expiredCalls, 0);
    });

    // Spurious-logout fix (Nov 8, 2026) — a null/empty
    // refresh-token RE-READ is a local storage outcome, not a
    // server verdict: the server is never even asked, so it
    // cannot have revoked anything. It must behave like the
    // (already safe) storage THROW: temporary failure, session
    // preserved, no callback, no refresh POST. Before the fix
    // this branch routed to _definitiveFailure and wiped the
    // session with zero server trace — the best-fit explanation
    // for the founder's Nov 8 logout (server proved his refresh
    // family intact, zero revocations). The null form is locked
    // by the updated Round 31 test further below ('401 with NO
    // stored refresh token: TEMPORARY after the Nov 8 fix');
    // this case locks the empty-string form of the same re-read.
    test(
        '401 with refresh-token re-read returning EMPTY STRING: '
        'session preserved, no clear, no callback, refresh never '
        'sent', () async {
      final store = _seededStore()..refreshToken = '';
      var expiredCalls = 0;
      var refreshCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshCalls++;
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(streak.best, isNull);
      expect(refreshCalls, 0);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, '');
      expect(store.email, _email);
      expect(expiredCalls, 0);
    });

    // The genuine path stays fully intact: a definitive verdict
    // delivered by an actual server response (here the HTTP 200
    // classified-error form; the 401-status form is locked by the
    // 'definitive refresh rejection (401)' test above) still
    // clears the session and fires the callback exactly once.
    test(
        'genuine server definitive verdict (200 with revoked error '
        'body): session still cleared, callback fired once',
        () async {
      final store = _seededStore();
      var expiredCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            return http.Response(
                '{"error":"Refresh token revoked"}', 200);
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(streak.best, isNull);
      expect(store.token, isNull);
      expect(store.refreshToken, isNull);
      expect(store.email, isNull);
      expect(expiredCalls, 1);
    });

    // Background-isolate variant (Nov 8, 2026 fix): the
    // WorkManager runners (CorrelationRefresher /
    // DailyScoreSync) construct their own TabsBackend in a
    // headless isolate where onSessionExpired is NEVER
    // registered. A definitive classification arising there
    // WITHOUT a server verdict — the null refresh-token re-read —
    // must not wipe the shared stored session silently; the user
    // would otherwise discover a logout at next open with no
    // server trace. With no callback registered, the run must
    // simply fail temporarily and leave the store untouched.
    test(
        'background isolate (onSessionExpired unregistered): null '
        'refresh-token re-read does NOT clear the stored session',
        () async {
      final store = _seededStore()..refreshToken = null;
      // Explicitly the isolate condition: no callback registered
      // (setUp/tearDown also reset it, stated here for intent).
      TabsBackend.onSessionExpired = null;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(streak.best, isNull);
      expect(store.token, _oldAccess);
      expect(store.email, _email);
      expect(TabsBackend.onSessionExpired, isNull);
    });

    // Refresh self-heal package — the grace response heals from
    // the store: a racing isolate won the rotation and saved the
    // rotated pair while this refresh POST was in flight (the
    // mock performs that save before answering, exactly the
    // interleaving the shared store produces in production).
    // _performRefresh must re-read the store, continue with the
    // stored token, and retry — session never cleared, no
    // session-expired callback.
    test(
        'refresh_already_rotated with the rotated pair already '
        'stored: self-heals, retries with the stored token, '
        'session preserved', () async {
      final store = _seededStore();
      var expiredCalls = 0;
      var refreshCalls = 0;
      var pullCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshCalls++;
            // The winning isolate's saveSession lands first.
            store.token = _newAccess;
            store.refreshToken = _newRefresh;
            return http.Response(
              jsonEncode({
                'error': 'refresh_already_rotated',
                'message': 'This refresh token was already rotated.',
              }),
              200,
            );
          }
          if (request.url.path == '/api/sync/pull') {
            pullCalls++;
            if (request.headers['Authorization'] == 'Bearer $_oldAccess') {
              return http.Response('{"error":"expired"}', 401);
            }
            if (request.headers['Authorization'] == 'Bearer $_newAccess') {
              return http.Response(
                jsonEncode({
                  'entries': [],
                  'profile': {'currentStreak': 21, 'bestStreak': 34},
                }),
                200,
              );
            }
          }
          return http.Response('not found', 404);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, 21);
      expect(streak.best, 34);
      expect(refreshCalls, 1);
      expect(pullCalls, 2); // original + exactly one retry
      expect(store.token, _newAccess);
      expect(store.refreshToken, _newRefresh);
      expect(store.email, _email);
      expect(expiredCalls, 0);
    });

    // The other half of the branch: grace response but storage
    // still holds the FAILED token (the winner's save has not
    // landed / never happened) → temporary outcome: session
    // preserved untouched, no callback, caller gets its normal
    // failure. Never definitive.
    test(
        'refresh_already_rotated with storage unchanged: temporary '
        'outcome, session preserved, no session-expired callback',
        () async {
      final store = _seededStore();
      var expiredCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            return http.Response(
              jsonEncode({
                'error': 'refresh_already_rotated',
                'message': 'This refresh token was already rotated.',
              }),
              200,
            );
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(streak.best, isNull);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, _oldRefresh);
      expect(store.email, _email);
      expect(expiredCalls, 0);
    });

    test('a second 401 after a successful refresh is NOT retried again',
        () async {
      final store = _seededStore();
      var refreshCalls = 0;
      var pullCalls = 0;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshCalls++;
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          pullCalls++;
          return http.Response('{"error":"still no"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(pullCalls, 2); // original + one retry, never a third
      expect(refreshCalls, 1);
      // The refresh itself succeeded, so the rotated pair stays stored.
      expect(store.token, _newAccess);
    });

    test('logout never goes through the refresh path', () async {
      final store = _seededStore();
      var refreshHit = false;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshHit = true;
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          if (request.url.path == '/api/auth/logout') {
            return http.Response('{"error":"nope"}', 401);
          }
          return http.Response('not found', 404);
        }),
        sessionStore: store,
      );

      final ok = await backend.logoutAccount();

      expect(ok, isFalse);
      expect(refreshHit, isFalse);
      expect(store.token, _oldAccess);
    });

    // Round 31 fix pass (Vera BLOCKER 1), backend level — a 500
    // refresh response whose body carries a keyword must behave
    // exactly like any other temporary failure: session preserved,
    // no session-expired callback.
    test(
        'refresh 500 with a keyword error body ("invalid token"): '
        'session preserved, no session-expired callback', () async {
      final store = _seededStore();
      var expiredCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            return http.Response('{"error":"invalid token"}', 500);
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, _oldRefresh);
      expect(store.email, _email);
      expect(expiredCalls, 0);
    });

    // Round 31 fix pass (Vera BLOCKER 2) — the single-flight slot
    // is app-wide: two DISTINCT TabsBackend instances over one
    // store must share a single refresh. Per-instance slots let
    // each instance POST the old refresh token; rotation
    // reuse-detection could then read the second presentation as
    // revoked and clear the pair the first instance just saved.
    test(
        'two TabsBackend instances share ONE app-wide refresh: '
        'concurrent 401s → exactly one refresh POST, both calls '
        'succeed, session never cleared', () async {
      final store = _seededStore();
      var refreshCalls = 0;
      var expiredCalls = 0;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final sharedClient = MockClient((request) async {
        if (request.url.path == '/api/auth/refresh-token') {
          refreshCalls++;
          // Small delay so both instances' 401s land while the
          // refresh is in flight.
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return http.Response(
            jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
            200,
          );
        }
        final authed =
            request.headers['Authorization'] == 'Bearer $_newAccess';
        if (!authed) return http.Response('{"error":"expired"}', 401);
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': [],
              'profile': {'currentStreak': 7, 'bestStreak': 9},
            }),
            200,
          );
        }
        if (request.url.path == '/api/friends/list') {
          return http.Response(
            jsonEncode({
              'friends': [
                {
                  'id': '1',
                  'nickname': 'Fake Friend',
                  'tag': '#0001',
                  'status': 'active',
                  'level': 3,
                },
              ],
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });
      final backendA =
          TabsBackend(client: sharedClient, sessionStore: store);
      final backendB =
          TabsBackend(client: sharedClient, sessionStore: store);

      final results = await Future.wait([
        backendA.fetchStreak(),
        backendB.fetchFriendsList(),
      ]);

      expect((results[0] as ({int? current, int? best})).current, 7);
      expect((results[1] as List).length, 1);
      expect(refreshCalls, 1);
      expect(expiredCalls, 0);
      expect(store.token, _newAccess);
      expect(store.refreshToken, _newRefresh);
      expect(store.email, _email);
    });

    // Round 31 fix pass (Vera SHOULD-FIX 3) ORIGINALLY locked
    // this case as definitive (session cleared, callback fired).
    // SUPERSEDED by the Nov 8, 2026 spurious-logout fix: a 401
    // whose refresh-token re-read returns null is a LOCAL storage
    // outcome — the refresh endpoint is never called, the server
    // delivers no verdict, and nothing may be cleared. (Server
    // evidence for the Nov 8 incident: the founder's refresh
    // family was intact with zero revocations while the app had
    // destroyed the local session through exactly this branch.)
    // The case is now TEMPORARY: refresh endpoint still never
    // called, but the session is preserved and no callback fires;
    // a later call/open retries once storage reads succeed.
    test(
        '401 with NO stored refresh token: TEMPORARY after the '
        'Nov 8 fix — session preserved, no callback, refresh '
        'endpoint never called', () async {
      final store = FakeSessionStore()
        ..token = _oldAccess
        ..email = _email; // refreshToken deliberately null
      var expiredCalls = 0;
      var refreshHit = false;
      TabsBackend.onSessionExpired = () => expiredCalls++;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshHit = true;
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          return http.Response('{"error":"expired"}', 401);
        }),
        sessionStore: store,
      );

      final streak = await backend.fetchStreak();

      expect(streak.current, isNull);
      expect(refreshHit, isFalse);
      // Session NOT cleared: clear() would have nulled the
      // access token and the email as well.
      expect(store.token, _oldAccess);
      expect(store.refreshToken, isNull);
      expect(store.email, _email);
      expect(expiredCalls, 0);
    });

    // Round 31 fix pass (Vera SHOULD-FIX 2) — linkGoogle routes
    // through _sendAuthed: an expired access token refreshes and
    // the link retries once instead of failing silently.
    test(
        'linkGoogle routes through the refresh wrapper: expired '
        'token refreshes and retries once, returning the body',
        () async {
      final store = _seededStore();
      var refreshCalls = 0;
      var linkCalls = 0;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh-token') {
            refreshCalls++;
            return http.Response(
              jsonEncode({'token': _newAccess, 'refreshToken': _newRefresh}),
              200,
            );
          }
          if (request.url.path == '/api/auth/link-google') {
            linkCalls++;
            if (request.headers['Authorization'] ==
                'Bearer $_oldAccess') {
              return http.Response('{"error":"expired"}', 401);
            }
            return http.Response(
              jsonEncode({'success': true, 'message': 'linked'}),
              200,
            );
          }
          return http.Response('not found', 404);
        }),
        sessionStore: store,
      );

      final body = await backend.linkGoogle('fake-google-id-token');

      expect(body, isNotNull);
      expect(body!['success'], isTrue);
      expect(refreshCalls, 1);
      expect(linkCalls, 2); // original 401 + exactly one retry
      expect(store.token, _newAccess);
      expect(store.refreshToken, _newRefresh);
    });
  });

  group('AppFlow cold-start restore', () {
    MockClient weather() => MockClient((request) async {
          if (request.url.host == 'ipinfo.io') {
            return http.Response(
                '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
                200);
          }
          return http.Response(
              '{"current":{"temperature_2m":61.0,"weather_code":2,"is_day":1}}',
              200);
        });

    Future<void> pumpFlow(WidgetTester tester, FakeSessionStore store,
        {
        http.Client? authHttp,
        Map<String, String>? onboardingMap,
        OnboardingStore? onboardingStore,
        ({String? email})? bootstrapSession,
    }) async {
      await tester.pumpWidget(MaterialApp(
        home: AppFlow(
          authApi: AuthApiClient(
              client: authHttp ??
                  MockClient((_) async => http.Response('{}', 200))),
          sessionStore: store,
          bootstrapSession: bootstrapSession,
          // Round 33 — inject the onboarding store (see
          // _fakeOnboardingStore). Default: an empty map, i.e. a
          // pre-Round-32 legacy session with no onboarding keys.
          onboardingStore: onboardingStore ??
              _fakeOnboardingStore(onboardingMap ?? <String, String>{}),
          weatherApi: WeatherApiClient(client: weather()),
        ),
      ));
      // Past the splash (3900ms opening + 550ms exit).
      await tester.pump(const Duration(milliseconds: 3900));
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump();
    }

    testWidgets('bootstrap email and same-owner onboarding presence are reused',
        (tester) async {
      final session = _EmailThrowingStore()..token = _oldAccess;
      final flags = {
        OnboardingStore.ownerEmailKey: _email,
        OnboardingStore.onboardingCompleteKey: 'true',
        OnboardingStore.hasConsentedKey: 'true',
      };
      var completeReads = 0;
      final onboarding = OnboardingStore.withStorage(
        read: (key) async {
          if (key == OnboardingStore.onboardingCompleteKey) completeReads++;
          return flags[key];
        },
        write: (key, value) async => flags[key] = value,
        delete: (key) async => flags.remove(key),
      );

      await pumpFlow(
        tester,
        session,
        bootstrapSession: (email: _email),
        onboardingStore: onboarding,
      );

      expect(
        (
          tester.widget<HomeScreen>(find.byType(HomeScreen)).email,
          completeReads,
        ),
        (_email, 2),
        reason: 'one presence read and one routing flag read',
      );
    });

    testWidgets('cold start with a stored session lands in Main, '
        'no login required', (tester) async {
      final store = _seededStore();
      // Explicitly a pre-Round-32 legacy session: the onboarding
      // map starts EMPTY (no onboarding keys at all).
      final onboardingMap = <String, String>{};
      await pumpFlow(tester, store, onboardingMap: onboardingMap);

      expect(find.byType(HomeScreen), findsOneWidget);
      // Round 38 — restore still lands on Home, but the account
      // email is rendered NOWHERE on it (the "Logged in as …" label
      // Home used to show as proof-of-login is removed).
      expect(find.text('Logged in as $_email'), findsNothing);
      expect(find.textContaining(_email), findsNothing);
      expect(find.byType(WelcomeScreen), findsNothing);
      // Round 32/33 matrix — a keyless legacy session is backfilled
      // onboarding-complete, never dropped into onboarding.
      await tester.pump(const Duration(milliseconds: 100));
      expect(onboardingMap['onboarding_complete'], 'true');
      expect(onboardingMap['has_consented'], 'true');
      expect(onboardingMap['intro_consultation_seen'], 'true');
      await tester.pump(const Duration(milliseconds: 300));
    });

    // Round 33 matrix — cold start with a valid stored session AND
    // completed onboarding state goes straight to Main (no resume).
    testWidgets('cold start with completed onboarding state lands '
        'in Main', (tester) async {
      final store = _seededStore();
      final onboardingMap = <String, String>{
        'has_consented': 'true',
        'intro_consultation_seen': 'true',
        'onboarding_complete': 'true',
        // VC 100110 combine fix: since onboarding-no-seeds, stored
        // onboarding state is owner-stamped; unstamped state is
        // wiped at restore BY DESIGN (pinned in
        // onboarding_no_seeds_test.dart). This test models the
        // account's OWN completed state, so it carries the stamp.
        'onboarding_owner_email': _email,
      };
      await pumpFlow(tester, store, onboardingMap: onboardingMap);

      expect(find.byType(HomeScreen), findsOneWidget);
      // Round 38 — same as above: on Home, email rendered nowhere.
      expect(find.text('Logged in as $_email'), findsNothing);
      expect(find.textContaining(_email), findsNothing);
      expect(find.byType(WelcomeScreen), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets(
        'offline cold start lands in Main with the stored session '
        'and the session is still stored afterwards', (tester) async {
      final store = _seededStore();
      await pumpFlow(
        tester,
        store,
        // Every auth call fails at the transport layer — restore
        // must not depend on the network at all (native parity).
        authHttp: MockClient((_) async => throw const SocketException('off')),
      );

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(WelcomeScreen), findsNothing);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, _oldRefresh);
      expect(store.email, _email);
      await tester.pump(const Duration(milliseconds: 300));
    });

    // Round 31 fix pass (Vera NIT 2) — the email read is isolated:
    // a throwing email read must not abort a restore backed by a
    // valid token. Route home with a null email.
    testWidgets(
        'cold start with a valid token but a THROWING email read '
        'still lands in Main, session untouched', (tester) async {
      final store = _EmailThrowingStore()
        ..token = _oldAccess
        ..refreshToken = _oldRefresh
        ..email = _email;
      await pumpFlow(tester, store);

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(WelcomeScreen), findsNothing);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, _oldRefresh);
      await tester.pump(const Duration(milliseconds: 300));
    });

    // VC 100134 — restore mid-verification: a stored session with
    // an explicit unverified flag restores INTO the verify stage,
    // not home, not onboarding, not welcome.
    testWidgets(
        'VC 100134: cold start with stored emailVerified:false '
        'lands on the verify stage', (tester) async {
      final store = _seededStore()..emailVerified = false;
      await pumpFlow(tester, store);

      expect(find.byType(EmailVerificationScreen), findsOneWidget);
      expect(find.text('Verify your email'), findsOneWidget);
      expect(find.text('We sent a code to $_email'), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.byType(WelcomeScreen), findsNothing);
      // The session itself is untouched by the gate.
      expect(store.token, _oldAccess);
      // Escape disposes the screen (and its countdown timer).
      await tester.tap(find.byKey(const ValueKey('verify_escape')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(store.token, isNull);
      expect(store.emailVerified, isNull);
    });

    // VC 100134 — fail-open restore read: a throwing verified-flag
    // read is treated as verified and restore lands home.
    testWidgets(
        'VC 100134: cold start with a THROWING verified-flag read '
        'fails open and lands in Main', (tester) async {
      final store = _VerifiedThrowingStore()
        ..token = _oldAccess
        ..refreshToken = _oldRefresh
        ..email = _email
        ..emailVerified = false;
      await pumpFlow(tester, store);

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(EmailVerificationScreen), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('a slow secure-store read does not show sign-in',
        (tester) async {
      final read = Completer<String?>();
      final store = _LaunchTokenStore()
        ..token = _oldAccess
        ..refreshToken = _oldRefresh
        ..email = _email
        ..deferredRead = read;
      await pumpFlow(tester, store);

      expect(find.byType(WelcomeScreen), findsNothing);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.bySemanticsLabel('Restoring your session'), findsOneWidget);
      store.deferredRead = null;
      read.complete(_oldAccess);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(store.refreshToken, _oldRefresh);
    });

    testWidgets('unreadable credentials are retained, then restored on retry',
        (tester) async {
      final store = _LaunchTokenStore()
        ..token = _oldAccess
        ..refreshToken = _oldRefresh
        ..email = _email
        ..failures = 2;
      await pumpFlow(tester, store);

      expect(find.byType(WelcomeScreen), findsNothing);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.text('Could not open your saved session'), findsOneWidget);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, _oldRefresh);

      await tester.tap(find.text('Try again'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(store.token, _oldAccess);
      expect(store.refreshToken, _oldRefresh);
    });

    testWidgets('fresh install (no stored session) still lands on '
        'welcome', (tester) async {
      final store = FakeSessionStore();
      await pumpFlow(tester, store);

      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
    });

    testWidgets(
        'session-expired callback routes a restored session back to '
        'welcome', (tester) async {
      final store = _seededStore();
      await pumpFlow(tester, store);
      expect(find.byType(HomeScreen), findsOneWidget);

      // The backend wrapper clears the store on definitive failure
      // BEFORE invoking this callback (pinned by the backend tests
      // above); here we pin the AppFlow half: routing + in-memory
      // email dropped.
      await store.clear();
      TabsBackend.onSessionExpired?.call();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.text('Logged in as $_email'), findsNothing);
    });
  });
}
