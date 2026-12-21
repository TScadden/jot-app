import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/sleep_prior_source.dart';

import 'package:tabs_lab/src/data/labs_gate_verdict_store.dart';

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
  // Cursor checkpoint is encrypted with the existing credential store and
  // removed with credentials, including account deletion. A single value
  // keeps the cursor and its associated data inseparable.
  static const _incrementalCheckpointKey = 'incremental_sync_checkpoint_v1';

  // Call these only inside withCredentials after checking account and epoch.
  Future<String?> readIncrementalCheckpoint() =>
      _storage.read(key: _incrementalCheckpointKey);

  Future<bool> writeIncrementalCheckpoint(String encoded) async {
    await _storage.write(key: _incrementalCheckpointKey, value: encoded);
    return await readIncrementalCheckpoint() == encoded;
  }

  Future<bool> clearIncrementalCheckpoint() async {
    await _storage.delete(key: _incrementalCheckpointKey);
    return !await _storage.containsKey(key: _incrementalCheckpointKey);
  }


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

  /// Read credentials under the primary session lock. A null generation
  /// marks an inactive session. Rotation rechecks the marker before writing.
  Future<T> withCredentials<T>(Future<T> Function(int?) action) =>
      PatternsCacheSession.withAuthGeneration(action);

  Future<void> saveSession({
    required String token,
    required String refreshToken,
    required String email,
    bool? emailVerified,
    String? userId,
  }) => PatternsCacheSession.signIn(email, () async {
    await _writeTokens(token: token, refreshToken: refreshToken);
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
    await withCredentials((generation) async {
      if (generation == null) return;
      await PatternsCacheSession.persistAuthIfCurrent(
        generation,
        () => _storage.write(
          key: _emailVerifiedKey,
          value: verified ? 'true' : 'false',
        ),
      );
    });
  }

  /// VC 100134 — the stored verified flag, or null when absent or
  /// malformed. Callers treat null as VERIFIED (see the key doc).
  Future<bool?> readEmailVerified() async {
    final raw = await _storage.read(key: _emailVerifiedKey);
    if (raw == 'true') return true;
    if (raw == 'false') return false;
    return null;
  }

  /// Call under the session lock after checking the presented token.
  Future<bool> saveRotatedTokensIfCurrent({
    required int generation,
    required String token,
    required String refreshToken,
  }) => PatternsCacheSession.persistAuthIfCurrent(
    generation,
    () => _writeTokens(token: token, refreshToken: refreshToken),
  );

  /// Write the refresh token first so a failed access-token write can recover
  /// on the next 401 with the new refresh token.
  Future<void> _writeTokens({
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

  Future<int> teardownGeneration() => PatternsCacheSession.teardownGeneration();

  /// Ends the session through [PatternsCacheSession.end] (strict auth
  /// deletes plus the Patterns cache wipe, fenced by generation).
  ///
  /// Score-prior reconciliation (Dec 7, 2026): the in-memory profile
  /// age behind the Daily Score's sleep prior is account-bound, so it
  /// is forgotten before anything else can fail, and again after the
  /// token is gone (sign-out race, Dec 8, 2026). Labs tile
  /// instant-paint (Dec 7, 2026): the persisted Labs DISPLAY verdict
  /// is account-bound too; deleting it can never lock anyone out.
  Future<bool> clear({int? expectedGeneration}) async {
    clearSleepPriorProfileAge();
    try {
      return await PatternsCacheSession.end(
        _authDeletes,
        expectedGeneration: expectedGeneration,
      );
    } finally {
      await _clearAccountDisplayState();
    }
  }

  Future<bool> clearIfRejected(int generation, String refreshToken) async {
    final cleared = await PatternsCacheSession.end(
      _authDeletes,
      expectedGeneration: generation,
      isRejectedPair: () async => await readRefreshToken() == refreshToken,
    );
    if (cleared) await _clearAccountDisplayState();
    return cleared;
  }

  Future<void> _clearAccountDisplayState() async {
    clearSleepPriorProfileAge();
    try {
      await _storage.delete(key: LabsGateVerdictStore.storageKey);
    } catch (_) {}
  }

  Iterable<Future<void> Function()> get _authDeletes => [
    for (final key in const [
      _tokenKey,
      _refreshTokenKey,
      _emailKey,
      _emailVerifiedKey,
      _userIdKey,
      _incrementalCheckpointKey,
    ])
      () async {
        await _storage.delete(key: key);
        if (await _storage.containsKey(key: key)) {
          throw StateError('Credential remains after session cleanup');
        }
      },
  ];
}
