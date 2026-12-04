import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

/// RIDER R4 — Connected Apps tile truth (ACCEPTANCE R4).
///
/// Replays the Dec 3 sequence end to end at the store level:
/// forced logout (clearAccountIdentity) → Google re-login (the
/// LoginScreen seed) → the login funnel's owner-mismatch check —
/// and the tile flag must still read connected. Plus the parsing
/// rules: googleConnected/appleConnected parse where present; a
/// MISSING field is unknown (null) and never seeds a false.

SettingsStore _store(Map<String, String> mem) => SettingsStore.withStorage(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );

AuthApiClient _api(Map<String, dynamic> body) => AuthApiClient(
      client: MockClient((request) async {
        return http.Response(jsonEncode(body), 200);
      }),
    );

void main() {
  group('auth response parsing (R4)', () {
    test('login parses both flags where present', () async {
      final result = await _api({
        'token': 't',
        'refreshToken': 'r',
        'userId': 'u1',
        'email': 'a@x.com',
        'googleConnected': true,
        'appleConnected': false,
      }).login(email: 'a@x.com', password: 'pw');
      final success = result as LoginSuccess;
      expect(success.googleConnected, isTrue);
      expect(success.appleConnected, isFalse);
    });

    test('a missing appleConnected is null — unknown, never false',
        () async {
      // Server reality (inventory §5): register/login/google
      // responses lack appleConnected.
      final result = await _api({
        'token': 't',
        'refreshToken': 'r',
        'userId': 'u1',
        'email': 'a@x.com',
        'googleConnected': true,
      }).login(email: 'a@x.com', password: 'pw');
      final success = result as LoginSuccess;
      expect(success.googleConnected, isTrue);
      expect(success.appleConnected, isNull);
    });

    test('google sign-in parses its flags; absent stays null', () async {
      final result = await _api({
        'token': 't',
        'refreshToken': 'r',
        'userId': 'u1',
        'email': 'a@x.com',
      }).googleLogin(idToken: 'idt', isRegisterMode: false, ageConfirmed: false);
      final success = result as LoginSuccess;
      expect(success.googleConnected, isNull);
      expect(success.appleConnected, isNull);
    });
  });

  group('the Dec 3 sequence (forced logout → Google re-login)', () {
    test('the tile flag survives the funnel owner-mismatch check',
        () async {
      final mem = <String, String>{};
      final store = _store(mem);

      // Signed in with Google long ago: flag + email + owner stamp.
      await store.setGoogleAccountConnected(true);
      await store.setGoogleAccountEmail('a@x.com');
      await store.clearIdentityIfOwnerMismatch('a@x.com'); // stamps owner

      // Forced session expiry: clearAccountIdentity wipes the
      // identity keys — and (post-R4) keeps the owner stamp.
      await store.clearAccountIdentity();
      expect(await store.getGoogleAccountConnected(), isFalse);

      // Google re-login: LoginScreen seeds flag + email, THEN the
      // main.dart funnel runs clearIdentityIfOwnerMismatch. The
      // seed must survive the funnel in either completion order.
      await store.setGoogleAccountConnected(true);
      await store.setGoogleAccountEmail('a@x.com');
      final wiped = await store.clearIdentityIfOwnerMismatch('a@x.com');
      expect(wiped, isFalse);
      expect(await store.getGoogleAccountConnected(), isTrue);
      expect(await store.getGoogleAccountEmail(), 'a@x.com');
    });

    test('the race closes even with NO owner stamp at all', () async {
      final mem = <String, String>{};
      final store = _store(mem);
      // Legacy state: a seed landed, no stamp exists (the exact
      // pre-R4 failure precondition).
      await store.setGoogleAccountConnected(true);
      await store.setGoogleAccountEmail('a@x.com');
      final wiped = await store.clearIdentityIfOwnerMismatch('a@x.com');
      expect(wiped, isFalse);
      expect(await store.getGoogleAccountConnected(), isTrue);
    });

    test('a DIFFERENT account still wipes the identity', () async {
      final mem = <String, String>{};
      final store = _store(mem);
      await store.setGoogleAccountConnected(true);
      await store.setGoogleAccountEmail('a@x.com');
      await store.clearIdentityIfOwnerMismatch('a@x.com'); // stamp a@x.com
      final wiped = await store.clearIdentityIfOwnerMismatch('b@x.com');
      expect(wiped, isTrue);
      expect(await store.getGoogleAccountConnected(), isFalse);
      expect(await store.getGoogleAccountEmail(), '');
    });

    test('clearAccountIdentity keeps the owner stamp (R4)', () async {
      final mem = <String, String>{};
      final store = _store(mem);
      await store.clearIdentityIfOwnerMismatch('a@x.com');
      await store.clearAccountIdentity();
      expect(mem[SettingsStore.identityOwnerEmailKey], 'a@x.com');
    });
  });

  group('seedIdentityFlags (server truth reconciliation)', () {
    test('null keeps the current flag; explicit values write', () async {
      final mem = <String, String>{};
      final store = _store(mem);
      await store.setGoogleAccountConnected(true);
      // A response without the field must not disconnect anyone.
      await store.seedIdentityFlags(googleConnected: null, appleConnected: null);
      expect(await store.getGoogleAccountConnected(), isTrue);
      expect(await store.getAppleAccountConnected(), isFalse); // untouched default
      await store.seedIdentityFlags(googleConnected: false);
      expect(await store.getGoogleAccountConnected(), isFalse);
      await store.seedIdentityFlags(appleConnected: true);
      expect(await store.getAppleAccountConnected(), isTrue);
    });
  });

  group('profile pull parsing (restore plumbing)', () {
    test('fromPull carries the flags from body or profile', () {
      final fromBody = SettingsProfileData.fromPull({
        'googleConnected': true,
        'profile': <String, dynamic>{},
      });
      expect(fromBody.googleConnected, isTrue);
      expect(fromBody.appleConnected, isNull);

      final fromProfile = SettingsProfileData.fromPull({
        'profile': {'appleConnected': true, 'googleConnected': false},
      });
      expect(fromProfile.appleConnected, isTrue);
      expect(fromProfile.googleConnected, isFalse);

      final absent = SettingsProfileData.fromPull({'profile': {}});
      expect(absent.googleConnected, isNull);
      expect(absent.appleConnected, isNull);
    });

    test('restore: a pull carrying googleConnected:true in the '
        'profile payload SEEDS the flag (C-A3 app half)', () async {
      // The server pull's profile payload is where the R4 server
      // fix lands the users-table flags (same camelCase key names
      // as the auth payloads: googleConnected / appleConnected —
      // verified against wt-server src/routes/sync.js GET /pull +
      // src/routes/auth.js). This replays main.dart's
      // _seedIdentityFromProfilePull chain end to end:
      // pull body → fromPull → seedIdentityFlags → tile flag.
      final mem = <String, String>{};
      final store = _store(mem);
      expect(await store.getGoogleAccountConnected(), isFalse);

      final data = SettingsProfileData.fromPull({
        'profile': {'googleConnected': true, 'appleConnected': true},
        'entries': <dynamic>[],
        'categories': <dynamic>[],
      });
      await store.seedIdentityFlags(
        googleConnected: data.googleConnected,
        appleConnected: data.appleConnected,
      );
      expect(await store.getGoogleAccountConnected(), isTrue);
      expect(await store.getAppleAccountConnected(), isTrue);
    });

    test('restore: the top-level placement seeds too', () async {
      final mem = <String, String>{};
      final store = _store(mem);
      final data = SettingsProfileData.fromPull({
        'googleConnected': true,
        'profile': <String, dynamic>{},
      });
      await store.seedIdentityFlags(
        googleConnected: data.googleConnected,
        appleConnected: data.appleConnected,
      );
      expect(await store.getGoogleAccountConnected(), isTrue);
    });
  });
}
