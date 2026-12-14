import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'patterns_cache_session.dart';

/// Round 5 — secure session persistence.
///
/// The native app encrypts the access/refresh tokens with `NotelCrypto`
/// before writing them to DataStore (`NotelPreferences.saveSessionAtomically`).
/// The Flutter equivalent is flutter_secure_storage, which uses the
/// Android Keystore-backed EncryptedSharedPreferences on Android.
///
/// Only tokens and the account email live here. The password is NEVER
/// persisted — it exists in memory only for the duration of the login
/// request (see [AuthApiClient]).
class SessionStore {
  static const _tokenKey = 'auth_token';
  static const _refreshTokenKey = 'refresh_token';
  static const _emailKey = 'user_email';

  /// VC 100134 Package C — persisted email-verification flag
  /// ('true' / 'false' strings). Absent means verified
  /// (grandfathering + client-first rollout safety): only an
  /// explicit 'false' gates a restored session.
  static const _emailVerifiedKey = 'email_verified';

  /// The Tabs server account ID (`userId` from the auth API's
  /// AuthResponse). Persisted so platform subscription tooling can
  /// bind to the account (RevenueCat app user ID on iOS — see
  /// revenuecat_service.dart). It is an opaque server identifier,
  /// never an email or any other personal data. Written only when
  /// the caller carries one, like the verified flag below.
  static const _userIdKey = 'user_id';

  final FlutterSecureStorage _storage;

  SessionStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  Future<void> saveAuthenticatedSession({
    required String token,
    required String refreshToken,
    required String email,
    bool? emailVerified,
    String? userId,
  }) => saveSession(
    token: token,
    refreshToken: refreshToken,
    email: email,
    emailVerified: emailVerified,
    userId: userId,
  );

  /// The callback reads or mutates credentials while the generation is
  /// stable across isolates. A null generation marks an inactive session.
  Future<T> withCredentials<T>(Future<T> Function(int?) action) =>
      PatternsCacheSession.withAuthGeneration(action);

  Future<void> saveSession({
    required String token,
    required String refreshToken,
    required String email,
    bool? emailVerified,
    String? userId,
  }) => PatternsCacheSession.signIn(email, () async {
    await saveRotatedTokens(token: token, refreshToken: refreshToken);
    await _storage.write(key: _emailKey, value: email);
    // VC 100134 — the verified flag is written LAST, after the
    // email, and only when the caller carries one: it is a
    // routing-only value like the email (a lagging write can never
    // strand the session), and callers that know nothing about
    // verification (the refresh rotation path) must leave a stored
    // flag untouched rather than clobber it.
    if (emailVerified != null) {
      await _storage.write(
        key: _emailVerifiedKey,
        value: emailVerified ? 'true' : 'false',
      );
    }
    // The account ID is written LAST, after the verified flag, and
    // only when the caller carries one: it is a binding-only value
    // like the email (a lagging write can never strand the
    // session), and callers that know nothing about it (the
    // refresh rotation path) must leave a stored ID untouched
    // rather than clobber it.
    if (userId != null && userId.isNotEmpty) {
      await _storage.write(key: _userIdKey, value: userId);
    }
  });

  /// VC 100134 — persist ONLY the verified flag (post-verify
  /// success). Touches nothing else in the session.
  Future<void> saveEmailVerified(bool verified) async {
    await _storage.write(
      key: _emailVerifiedKey,
      value: verified ? 'true' : 'false',
    );
  }

  /// VC 100134 — the stored verified flag, or null when absent or
  /// malformed. Callers treat null as VERIFIED (see the key doc).
  Future<bool?> readEmailVerified() async {
    final raw = await _storage.read(key: _emailVerifiedKey);
    if (raw == 'true') return true;
    if (raw == 'false') return false;
    return null;
  }

  /// Write the refresh token first. If the process dies between writes
  /// during rotation, the resulting stale access token can 401 and recover
  /// using the new refresh token. Call under the session lock.
  Future<void> saveRotatedTokens({
    required String token,
    required String refreshToken,
  }) async {
    await _storage.write(key: _refreshTokenKey, value: refreshToken);
    await _storage.write(key: _tokenKey, value: token);
  }

  Future<String?> readToken() => _storage.read(key: _tokenKey);

  /// Round 29 — the stored refresh token, needed by the native-parity
  /// logout call (`POST /api/auth/logout` with `{refreshToken}`).
  Future<String?> readRefreshToken() => _storage.read(key: _refreshTokenKey);

  Future<String?> readEmail() => _storage.read(key: _emailKey);

  /// The stored server account ID, or null when absent (every
  /// install that predates this key, until its next sign-in).
  Future<String?> readUserId() => _storage.read(key: _userIdKey);

  Future<void> clear() async {
    await PatternsCacheSession.end(_clearAuthKeys);
  }

  Future<bool> clearIfRejected(int generation, String refreshToken) =>
      PatternsCacheSession.end(
        _clearAuthKeys,
        expectedGeneration: generation,
        isRejectedPair: () async => await readRefreshToken() == refreshToken,
      );

  Future<void> _clearAuthKeys() async {
    // Each delete isolated (R29b): one failing storage delete must
    // not leave the other session values behind, and must not throw
    // into the logout/delete wipe and skip the cache clears that
    // follow it.
    try {
      await _storage.delete(key: _tokenKey);
    } catch (_) {}
    try {
      await _storage.delete(key: _refreshTokenKey);
    } catch (_) {}
    try {
      await _storage.delete(key: _emailKey);
    } catch (_) {}
    try {
      await _storage.delete(key: _emailVerifiedKey);
    } catch (_) {}
    try {
      await _storage.delete(key: _userIdKey);
    } catch (_) {}
  }
}
