import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'app_check_service.dart';

/// Round 5 — real authentication against the Tabs backend.
///
/// Mirrors the native app's `LoginViewModel.login()` (`LoginScreen.kt`):
/// - Endpoint: `POST https://api.jottracker.com/api/auth/login`
///   (see `TabsApi.login` in `data/remote/JotApi.kt`; base URL from
///   `di/AppModule.kt`). The login route is a public auth endpoint —
///   no bearer token, no special headers, just JSON.
/// - Request body: `{"email": ..., "password": ..., "ageConfirmed": false}`
///   (see `AuthRequest` in `JotApi.kt`).
/// - Success: HTTP 200 with a JSON body containing `token`
///   (plus `refreshToken`, `userId`, `email` — see `AuthResponse`).
/// - Failure: non-2xx. The server returns `{"error": "..."}`.
///   Credential failure is ONE case (anti-enumeration, decision
///   2026-11-16): the server returns an identical 401 for an unknown
///   email and for a wrong password, and the client maps it — plus a
///   legacy 404 from a pre-fix server — to a single generic failure,
///   so neither path can reveal whether an account exists.
///
/// Security rules (Vera):
/// - HTTPS only — the base URL is hard-coded with the https scheme and
///   there is no http fallback.
/// - The password and token are NEVER logged, printed, or included in
///   exceptions/toString. The password lives in memory only for the
///   duration of the request.
/// - The session token is persisted via [SessionStore]
///   (flutter_secure_storage), never plain preferences.
/// - Tests must mock [http.Client]; no real credentials in tests.
class AuthApiClient {
  static const String defaultBaseUrl = TabsEnvironment.apiBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  /// App Check (Dec 3, 2026) — the creation-call headers seam:
  /// production binds [AppCheckService.creationHeaders]; tests
  /// inject a recording/failing fake. Consulted ONLY by the
  /// three account-creation calls (register; google/apple in
  /// register mode) — sign-in calls never touch it (AC-8).
  final Future<Map<String, String>> Function() _creationHeaders;

  AuthApiClient({
    http.Client? client,
    this._baseUrl = defaultBaseUrl,
    Future<Map<String, String>> Function()? creationHeaders,
  })  : _client = TabsEnvironment.apiClient(client),
        _creationHeaders =
            creationHeaders ?? AppCheckService.instance.creationHeaders;

  /// The creation-call headers, failure-proofed (AC-D7): the
  /// service already never throws, but a throwing seam must
  /// still never block a creation call — on any failure the
  /// call proceeds with NO attestation headers and the server
  /// decides.
  Future<Map<String, String>> _creationHeadersOrEmpty() async {
    try {
      return await _creationHeaders();
    } catch (_) {
      return const {};
    }
  }

  /// Attempts email+password login.
  ///
  /// Returns [LoginSuccess] with the session on HTTP 200 + non-blank
  /// token, otherwise a [LoginFailure]. Credential failures are a
  /// single kind ([LoginFailureKind.wrongCredentials]) carrying one
  /// generic message: unknown email and wrong password are
  /// indistinguishable by design (anti-enumeration).
  Future<LoginResult> login({
    required String email,
    required String password,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/login');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'email': email,
              'password': password,
              'ageConfirmed': false,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          email: body['email']?.toString() ?? email,
          // VC 100134 — only an explicit JSON false is unverified;
          // absent/null/malformed means verified (grandfathering).
          emailVerified: body['emailVerified'] != false,
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Anti-enumeration (decision 2026-11-16): the fixed server returns
    // one identical 401 for unknown email and wrong password. A 404
    // can only come from a pre-fix server (its old unknown-email
    // response); map it to the SAME generic failure so the client
    // never reintroduces the distinction during rollout.
    if (response.statusCode == 401 || response.statusCode == 404) {
      return const LoginFailure(
        LoginFailureKind.wrongCredentials,
        'Email or password is incorrect.',
      );
    }

    // Other 4xx/5xx: surface the server's message when it has one,
    // otherwise a generic fallback. Never echo the request back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Round 32 — real registration, mirroring native
  /// `LoginViewModel.register()` (`LoginScreen.kt:252-296`):
  /// `POST https://api.jottracker.com/api/auth/register` with
  /// `{"email": ..., "password": ..., "ageConfirmed": ...}`
  /// (`AuthRequest`, JotApi.kt:119-123; endpoint JotApi.kt:559-560).
  ///
  /// Success: HTTP 200 + non-blank `token` → [LoginSuccess] (the same
  /// `AuthResponse` shape as login). Native's register does NOT mark
  /// onboarding complete — the new account enters onboarding
  /// (`onboardingCompleteByServer = false` in native) — so callers
  /// must route a register success into onboarding, not home.
  ///
  /// Failure: the server's `{"error": "..."}` message verbatim when
  /// present (native: `body?.error ?: "Registration failed"`),
  /// otherwise the native fallback. Transport failures use the same
  /// generic network message as [login]. The password is never
  /// logged, printed, or included in any error (Vera rule).
  Future<LoginResult> register({
    required String email,
    required String password,
    required bool ageConfirmed,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/register');
    // App Check (AC-D2): creation call — attach X-Tabs-Client
    // (always) + X-Firebase-AppCheck (when a token was obtained).
    final creationHeaders = await _creationHeadersOrEmpty();
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode({
              'email': email,
              'password': password,
              'ageConfirmed': ageConfirmed,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: body['token']?.toString() ?? '',
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          email: body['email']?.toString() ?? email,
          emailVerified: body['emailVerified'] != false,
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
        );
      }
      return const LoginFailure(
        LoginFailureKind.server,
        'Registration failed',
      );
    }

    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Registration failed',
    );
  }

  static final _enrollmentTokenShape = RegExp(r'^[0-9a-f]{64}
  ///
  /// Mirrors the native flow (`LoginScreen.kt` + `JotApi.kt`):
  /// `POST api/auth/google` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}`, returning the same `AuthResponse`
  /// as password login. The server verifies the ID token with
  /// google-auth-library (audience = the web client ID in
  /// `google_sign_in_service.dart`).
  ///
  /// Unlike [login], non-200 responses are NOT mapped to fixed
  /// 404/401 strings: the server's own `{"error": "..."}` message is
  /// surfaced verbatim as a server failure (e.g. login mode with no
  /// account → "No account was found with that Google account.
  /// Please sign up first."), falling back to the generic server
  /// message when the body carries no usable error.
  ///
  /// The ID token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<LoginResult> googleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/google');
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode({
              'idToken': idToken,
              'isRegisterMode': isRegisterMode,
              'ageConfirmed': ageConfirmed,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          // No typed email on this flow — the account email comes
          // back in the AuthResponse, same as password login.
          email: body['email']?.toString() ?? '',
          // VC 100134 — Google sign-in is verified BY DEFINITION
          // (Google already proved the inbox; the server requires
          // Google's own email_verified). Force-verified here so
          // "Google never sees the code screen" is a client-side
          // invariant, not a server-behaviour assumption.
          emailVerified: true,
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the ID token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Sign in with Apple against the Tabs backend — a verbatim
  /// mirror of [googleLogin] (same semantics, same response shape):
  /// `POST api/auth/apple` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}` plus, in register mode only, the
  /// optional `fullName`. The server contract is
  /// `~/workspace/build-apple-readiness/siwa-server-contract.md`
  /// (endpoint live in production).
  ///
  /// [givenName]/[familyName] are the name parts Apple returns ONLY
  /// on the first authorization (they are not inside the identity
  /// token). When either is present in register mode they are sent
  /// as ONE joined `fullName` string ("givenName familyName", blank
  /// parts dropped) — the server uses it only as the new account's
  /// nickname. In login mode `fullName` is omitted entirely and
  /// `ageConfirmed` is sent as false, whatever the caller passed:
  /// no account can be created from the login flow, so neither
  /// value may ride along.
  ///
  /// Like [googleLogin], ANY non-200 surfaces the server's
  /// `{"error": "..."}` verbatim as a server failure, falling back
  /// to the generic server message; a 200 without a token is a
  /// server failure; transport failures are the network kind. The
  /// identity token is never logged, printed, or included in
  /// exceptions (Vera rule).
  Future<LoginResult> appleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
    String? givenName,
    String? familyName,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/apple');
    final String? fullName;
    if (isRegisterMode) {
      final parts = [givenName, familyName]
          .map((p) => p?.trim() ?? '')
          .where((p) => p.isNotEmpty)
          .toList();
      fullName = parts.isEmpty ? null : parts.join(' ');
    } else {
      fullName = null;
    }
    final payload = <String, dynamic>{
      'idToken': idToken,
      'isRegisterMode': isRegisterMode,
      'ageConfirmed': isRegisterMode ? ageConfirmed : false,
    };
    if (fullName != null) payload['fullName'] = fullName;
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          email: body['email']?.toString() ?? '',
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
          // Apple sign-in is verified by definition, exactly like
          // Google: Apple proved the identity (and the server
          // requires a verified email for the link path). Force
          // true so this path can never land on the code screen.
          emailVerified: true,
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the identity token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Password reset request — wires the login screen's
  /// "Send Reset Link" button to the existing server endpoint
  /// (audit GAP-2 fix). Mirrors the native client
  /// (`TabsApi.forgotPassword`, JotApi.kt:568-569):
  /// `POST https://api.jottracker.com/api/auth/forgot-password`
  /// with `{"email": ...}` (`ForgotPasswordRequest`, JotApi.kt).
  ///
  /// Server contract (jot-server `POST /api/auth/forgot-password`):
  /// the endpoint ALWAYS answers the same generic success response
  /// whether or not the account exists (anti-enumeration), rate
  /// limited to 5/hour per account. The emailed link lands on the
  /// server-hosted reset page, where the user sets the new
  /// password; this method only requests the email.
  ///
  /// Result taxonomy:
  /// - HTTP 200 → [ForgotPasswordSuccess]. The body is deliberately
  ///   NOT inspected for account existence — there is nothing in it
  ///   that may distinguish an existing account from a missing one,
  ///   and the client must never surface "account not found".
  /// - Any non-200 → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.server], surfacing the server's
  ///   `{"error": "..."}` message when present (e.g. the rate
  ///   limiter's message), otherwise the generic fallback.
  /// - Transport failure → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.network] and the same generic network
  ///   message as [login]. The email is never logged or included
  ///   in any error (Vera rule).
  Future<ForgotPasswordResult> forgotPassword({
    required String email,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/forgot-password');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email}),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      // Anti-enumeration: identical success for existing and
      // non-existing accounts — nothing further to parse.
      return const ForgotPasswordSuccess();
    }

    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return ForgotPasswordFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Round 31 — refresh-token exchange, mirroring the native
  /// `AuthInterceptor.performRefresh` taxonomy exactly.
  ///
  /// Endpoint: `POST /api/auth/refresh-token` with JSON body
  /// `{"refreshToken": ...}` → `{"token": ..., "refreshToken": ...,
  /// "error": ...}`. Both tokens rotate on success.
  ///
  /// Result taxonomy (native parity — do not widen or narrow).
  /// The checks run STATUS-FIRST, in exactly this order (native
  /// `AuthInterceptor.performRefresh` gates its error-string check
  /// to successful responses):
  /// 1. HTTP 401 or 403 → [RefreshDefinitiveFailure]. Status alone
  ///    decides; the body is never inspected.
  /// 2. Any other non-200 status → [RefreshTemporaryFailure]. This
  ///    covers 5xx AND every other non-2xx (400 included) — an
  ///    `error` string on a non-200 response is NEVER definitive,
  ///    even when it contains a keyword below.
  /// 3. Only on HTTP 200 is the body inspected, in this order:
  ///    an `error` string exactly equal (case-insensitive) to
  ///    "refresh_already_rotated" → [RefreshAlreadyRotated] (the
  ///    server's grace response when a just-rotated token is
  ///    replayed, e.g. by a racing background isolate — the exact
  ///    string contains none of the definitive keywords below, so
  ///    this case and the keyword check can never both match one
  ///    body, and the equality match means a longer error string
  ///    merely CONTAINING the phrase does not take this case);
  ///    the `error` string (lowercased) containing "expired",
  ///    "revoked", "invalid", or "disabled" →
  ///    [RefreshDefinitiveFailure]; a non-blank `token` AND
  ///    non-blank `refreshToken` → [RefreshSuccess]; anything
  ///    else (blank tokens, unparseable body) →
  ///    [RefreshTemporaryFailure].
  /// - Transport failures (network exception/timeout) are always
  ///   [RefreshTemporaryFailure]. The session MUST be preserved on
  ///   every temporary outcome.
  ///
  /// The refresh token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<RefreshResult> refreshSession(String refreshToken) async {
    final uri = Uri.parse('$_baseUrl/api/auth/refresh-token');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refreshToken': refreshToken}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Timeout / socket / TLS / anything transport — temporary.
      // Deliberately generic: never leak transport details.
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 1: 401/403 are definitive on status alone.
    if (response.statusCode == 401 || response.statusCode == 403) {
      return const RefreshDefinitiveFailure();
    }

    // Taxonomy step 2: every other non-200 is temporary — 5xx, 400,
    // anything. The error-string keyword check below must NEVER run
    // against a non-200 body: a 500 carrying {"error":"invalid
    // token"} is a server blip, not a dead session (native gates
    // the keyword check to successful responses).
    if (response.statusCode == 429) {
      // Both the per-minute refresh limiter AND the 15-minute auth
      // limiter may reject this exchange. Prefer the actual Retry-After;
      // with no usable header, give the longer limiter time to reset.
      final raw = response.headers['retry-after']?.trim() ?? '';
      final seconds = int.tryParse(raw);
      Duration? retryAfter;
      if (seconds != null && seconds >= 0) {
        retryAfter = Duration(seconds: seconds.clamp(1, 86400).toInt());
      } else if (raw.isNotEmpty) {
        try {
          final delay = HttpDate.parse(raw).difference(DateTime.now().toUtc());
          if (delay > Duration.zero) retryAfter = delay;
        } catch (_) {}
      }
      return RefreshRateLimited(retryAfter ?? const Duration(minutes: 15));
    }
    if (response.statusCode != 200) {
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 3 (HTTP 200 only): the already-rotated grace
    // case, then the keyword check on the error string, then the
    // rotated-pair check.
    final body = _decodeJson(response.body);
    final error = body['error']?.toString().toLowerCase() ?? '';
    // Grace case FIRST, as an exact (case-insensitive) equality —
    // verified non-shadowing: 'refresh_already_rotated' contains
    // none of 'expired' / 'revoked' / 'invalid' / 'disabled', so
    // no body can match both this case and the keyword check
    // below, in either order.
    if (error == 'refresh_already_rotated') {
      return const RefreshAlreadyRotated();
    }
    if (error.contains('expired') ||
        error.contains('revoked') ||
        error.contains('invalid') ||
        error.contains('disabled')) {
      return const RefreshDefinitiveFailure();
    }

    final token = body['token']?.toString() ?? '';
    final newRefreshToken = body['refreshToken']?.toString() ?? '';
    if (token.isNotBlank && newRefreshToken.isNotBlank) {
      return RefreshSuccess(token: token, refreshToken: newRefreshToken);
    }
    // 200 with blank tokens — server bug, NOT a dead session.
    return const RefreshTemporaryFailure();
  }

  Map<String, dynamic> _decodeJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Not JSON — fall through to an empty map.
    }
    return const {};
  }

  void close() => _client.close();
}

/// Outcome of [AuthApiClient.login]. Never carries the password.
sealed class LoginResult {
  const LoginResult();
}

/// Successful login. [token] is the session access token.
class LoginSuccess extends LoginResult {
  final String token;
  final String refreshToken;
  final String? userId;
  final String email;

  /// VC 100134 — whether the account's email is verified. Parsed
  /// as `body['emailVerified'] != false` on the password flows:
  /// only an explicit JSON `false` is unverified, so a payload
  /// without the field (every existing account, any pre-feature
  /// server) is verified. The Google flow forces this true.
  final bool emailVerified;

  /// R4 (Wrapped package, Dec 2026) — the server's Connected Apps
  /// truth: whether the account has a Google / Apple identity
  /// linked (`googleConnected` / `appleConnected` in the auth
  /// response). NULLABLE by design: some server responses do not
  /// carry a field (register/login/google responses lack
  /// `appleConnected`; refresh returns neither), and a missing
  /// field means UNKNOWN — the caller keeps its current local
  /// flag and must never read absence as false.
  final bool? googleConnected;
  final bool? appleConnected;

  const LoginSuccess({
    required this.token,
    required this.refreshToken,
    this.userId,
    required this.email,
    this.emailVerified = true,
    this.googleConnected,
    this.appleConnected,
  });
}

/// Parses a nullable server truth flag: only an explicit JSON
/// `true`/`false` carries information; anything else (absent,
/// null, malformed) is unknown → null (R4 rule).
bool? asNullableBool(dynamic v) {
  if (v == true) return true;
  if (v == false) return false;
  return null;
}

/// Failed login. [message] is the exact user-facing string to show.
class LoginFailure extends LoginResult {
  final LoginFailureKind kind;
  final String message;

  const LoginFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.forgotPassword]. Carries no account
/// information: success means only that the request was accepted
/// (the server answers identically whether or not the email has
/// an account — anti-enumeration).
sealed class ForgotPasswordResult {
  const ForgotPasswordResult();
}

/// The reset request was accepted. A reset link is on its way IF
/// the email has an account; the UI wording must keep that "if".
class ForgotPasswordSuccess extends ForgotPasswordResult {
  const ForgotPasswordSuccess();
}

/// The reset request failed. [message] is the exact user-facing
/// string to show, with a retry path (the send button re-enables).
class ForgotPasswordFailure extends ForgotPasswordResult {
  final LoginFailureKind kind;
  final String message;

  const ForgotPasswordFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.refreshSession]. Never carries error
/// text or tokens beyond the rotated pair on success.
sealed class RefreshResult {
  const RefreshResult();
}

/// Refresh succeeded — both tokens rotated; save BOTH.
class RefreshSuccess extends RefreshResult {
  final String token;
  final String refreshToken;

  const RefreshSuccess({required this.token, required this.refreshToken});
}

/// The refresh token is genuinely dead (rejected / expired /
/// revoked / invalid / disabled). The session must be cleared.
class RefreshDefinitiveFailure extends RefreshResult {
  const RefreshDefinitiveFailure();
}

/// The server's grace response: the presented refresh token had
/// already been rotated (HTTP 200, `error` exactly
/// "refresh_already_rotated") — typically because a concurrent
/// isolate replayed the token the winning refresh just consumed.
/// NOT a dead session and NOT a plain transient failure: the
/// rotated pair may already sit in the session store (saved by
/// the isolate that won the race), so the caller re-reads the
/// store and continues with the stored pair when it has moved
/// on. The session MUST be preserved on this outcome.
class RefreshAlreadyRotated extends RefreshResult {
  const RefreshAlreadyRotated();
}

/// Refresh could not complete for a transient reason. The stored
/// session MUST be preserved — never log the user out on this.
class RefreshTemporaryFailure extends RefreshResult {
  const RefreshTemporaryFailure();
}

/// A server-throttled refresh is temporary, not an expired session.
/// The authenticated transport shares this retry hold across callers.
class RefreshRateLimited extends RefreshTemporaryFailure {
  final Duration retryAfter;
  const RefreshRateLimited(this.retryAfter);
}

enum LoginFailureKind {
  /// Credential failure — the server deliberately does not say
  /// whether the email has an account or the password was wrong
  /// (anti-enumeration, decision 2026-11-16). The former
  /// accountNotFound distinction was removed after a caller audit:
  /// no code branched on it (login UI shows only the message;
  /// Google sign-in keeps its own separate path and messages).
  wrongCredentials,

  /// Transport failure (no connectivity, timeout, TLS).
  network,

  /// Anything else (5xx, malformed success, etc.).
  server,
}

extension on String {
  bool get isNotBlank => trim().isNotEmpty;
}
);
  static final _enrollmentUuidShape = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}
  ///
  /// Mirrors the native flow (`LoginScreen.kt` + `JotApi.kt`):
  /// `POST api/auth/google` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}`, returning the same `AuthResponse`
  /// as password login. The server verifies the ID token with
  /// google-auth-library (audience = the web client ID in
  /// `google_sign_in_service.dart`).
  ///
  /// Unlike [login], non-200 responses are NOT mapped to fixed
  /// 404/401 strings: the server's own `{"error": "..."}` message is
  /// surfaced verbatim as a server failure (e.g. login mode with no
  /// account → "No account was found with that Google account.
  /// Please sign up first."), falling back to the generic server
  /// message when the body carries no usable error.
  ///
  /// The ID token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<LoginResult> googleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/google');
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode({
              'idToken': idToken,
              'isRegisterMode': isRegisterMode,
              'ageConfirmed': ageConfirmed,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          // No typed email on this flow — the account email comes
          // back in the AuthResponse, same as password login.
          email: body['email']?.toString() ?? '',
          // VC 100134 — Google sign-in is verified BY DEFINITION
          // (Google already proved the inbox; the server requires
          // Google's own email_verified). Force-verified here so
          // "Google never sees the code screen" is a client-side
          // invariant, not a server-behaviour assumption.
          emailVerified: true,
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the ID token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Sign in with Apple against the Tabs backend — a verbatim
  /// mirror of [googleLogin] (same semantics, same response shape):
  /// `POST api/auth/apple` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}` plus, in register mode only, the
  /// optional `fullName`. The server contract is
  /// `~/workspace/build-apple-readiness/siwa-server-contract.md`
  /// (endpoint live in production).
  ///
  /// [givenName]/[familyName] are the name parts Apple returns ONLY
  /// on the first authorization (they are not inside the identity
  /// token). When either is present in register mode they are sent
  /// as ONE joined `fullName` string ("givenName familyName", blank
  /// parts dropped) — the server uses it only as the new account's
  /// nickname. In login mode `fullName` is omitted entirely and
  /// `ageConfirmed` is sent as false, whatever the caller passed:
  /// no account can be created from the login flow, so neither
  /// value may ride along.
  ///
  /// Like [googleLogin], ANY non-200 surfaces the server's
  /// `{"error": "..."}` verbatim as a server failure, falling back
  /// to the generic server message; a 200 without a token is a
  /// server failure; transport failures are the network kind. The
  /// identity token is never logged, printed, or included in
  /// exceptions (Vera rule).
  Future<LoginResult> appleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
    String? givenName,
    String? familyName,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/apple');
    final String? fullName;
    if (isRegisterMode) {
      final parts = [givenName, familyName]
          .map((p) => p?.trim() ?? '')
          .where((p) => p.isNotEmpty)
          .toList();
      fullName = parts.isEmpty ? null : parts.join(' ');
    } else {
      fullName = null;
    }
    final payload = <String, dynamic>{
      'idToken': idToken,
      'isRegisterMode': isRegisterMode,
      'ageConfirmed': isRegisterMode ? ageConfirmed : false,
    };
    if (fullName != null) payload['fullName'] = fullName;
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          email: body['email']?.toString() ?? '',
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
          // Apple sign-in is verified by definition, exactly like
          // Google: Apple proved the identity (and the server
          // requires a verified email for the link path). Force
          // true so this path can never land on the code screen.
          emailVerified: true,
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the identity token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Password reset request — wires the login screen's
  /// "Send Reset Link" button to the existing server endpoint
  /// (audit GAP-2 fix). Mirrors the native client
  /// (`TabsApi.forgotPassword`, JotApi.kt:568-569):
  /// `POST https://api.jottracker.com/api/auth/forgot-password`
  /// with `{"email": ...}` (`ForgotPasswordRequest`, JotApi.kt).
  ///
  /// Server contract (jot-server `POST /api/auth/forgot-password`):
  /// the endpoint ALWAYS answers the same generic success response
  /// whether or not the account exists (anti-enumeration), rate
  /// limited to 5/hour per account. The emailed link lands on the
  /// server-hosted reset page, where the user sets the new
  /// password; this method only requests the email.
  ///
  /// Result taxonomy:
  /// - HTTP 200 → [ForgotPasswordSuccess]. The body is deliberately
  ///   NOT inspected for account existence — there is nothing in it
  ///   that may distinguish an existing account from a missing one,
  ///   and the client must never surface "account not found".
  /// - Any non-200 → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.server], surfacing the server's
  ///   `{"error": "..."}` message when present (e.g. the rate
  ///   limiter's message), otherwise the generic fallback.
  /// - Transport failure → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.network] and the same generic network
  ///   message as [login]. The email is never logged or included
  ///   in any error (Vera rule).
  Future<ForgotPasswordResult> forgotPassword({
    required String email,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/forgot-password');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email}),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      // Anti-enumeration: identical success for existing and
      // non-existing accounts — nothing further to parse.
      return const ForgotPasswordSuccess();
    }

    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return ForgotPasswordFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Round 31 — refresh-token exchange, mirroring the native
  /// `AuthInterceptor.performRefresh` taxonomy exactly.
  ///
  /// Endpoint: `POST /api/auth/refresh-token` with JSON body
  /// `{"refreshToken": ...}` → `{"token": ..., "refreshToken": ...,
  /// "error": ...}`. Both tokens rotate on success.
  ///
  /// Result taxonomy (native parity — do not widen or narrow).
  /// The checks run STATUS-FIRST, in exactly this order (native
  /// `AuthInterceptor.performRefresh` gates its error-string check
  /// to successful responses):
  /// 1. HTTP 401 or 403 → [RefreshDefinitiveFailure]. Status alone
  ///    decides; the body is never inspected.
  /// 2. Any other non-200 status → [RefreshTemporaryFailure]. This
  ///    covers 5xx AND every other non-2xx (400 included) — an
  ///    `error` string on a non-200 response is NEVER definitive,
  ///    even when it contains a keyword below.
  /// 3. Only on HTTP 200 is the body inspected, in this order:
  ///    an `error` string exactly equal (case-insensitive) to
  ///    "refresh_already_rotated" → [RefreshAlreadyRotated] (the
  ///    server's grace response when a just-rotated token is
  ///    replayed, e.g. by a racing background isolate — the exact
  ///    string contains none of the definitive keywords below, so
  ///    this case and the keyword check can never both match one
  ///    body, and the equality match means a longer error string
  ///    merely CONTAINING the phrase does not take this case);
  ///    the `error` string (lowercased) containing "expired",
  ///    "revoked", "invalid", or "disabled" →
  ///    [RefreshDefinitiveFailure]; a non-blank `token` AND
  ///    non-blank `refreshToken` → [RefreshSuccess]; anything
  ///    else (blank tokens, unparseable body) →
  ///    [RefreshTemporaryFailure].
  /// - Transport failures (network exception/timeout) are always
  ///   [RefreshTemporaryFailure]. The session MUST be preserved on
  ///   every temporary outcome.
  ///
  /// The refresh token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<RefreshResult> refreshSession(String refreshToken) async {
    final uri = Uri.parse('$_baseUrl/api/auth/refresh-token');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refreshToken': refreshToken}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Timeout / socket / TLS / anything transport — temporary.
      // Deliberately generic: never leak transport details.
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 1: 401/403 are definitive on status alone.
    if (response.statusCode == 401 || response.statusCode == 403) {
      return const RefreshDefinitiveFailure();
    }

    // Taxonomy step 2: every other non-200 is temporary — 5xx, 400,
    // anything. The error-string keyword check below must NEVER run
    // against a non-200 body: a 500 carrying {"error":"invalid
    // token"} is a server blip, not a dead session (native gates
    // the keyword check to successful responses).
    if (response.statusCode == 429) {
      // Both the per-minute refresh limiter AND the 15-minute auth
      // limiter may reject this exchange. Prefer the actual Retry-After;
      // with no usable header, give the longer limiter time to reset.
      final raw = response.headers['retry-after']?.trim() ?? '';
      final seconds = int.tryParse(raw);
      Duration? retryAfter;
      if (seconds != null && seconds >= 0) {
        retryAfter = Duration(seconds: seconds.clamp(1, 86400).toInt());
      } else if (raw.isNotEmpty) {
        try {
          final delay = HttpDate.parse(raw).difference(DateTime.now().toUtc());
          if (delay > Duration.zero) retryAfter = delay;
        } catch (_) {}
      }
      return RefreshRateLimited(retryAfter ?? const Duration(minutes: 15));
    }
    if (response.statusCode != 200) {
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 3 (HTTP 200 only): the already-rotated grace
    // case, then the keyword check on the error string, then the
    // rotated-pair check.
    final body = _decodeJson(response.body);
    final error = body['error']?.toString().toLowerCase() ?? '';
    // Grace case FIRST, as an exact (case-insensitive) equality —
    // verified non-shadowing: 'refresh_already_rotated' contains
    // none of 'expired' / 'revoked' / 'invalid' / 'disabled', so
    // no body can match both this case and the keyword check
    // below, in either order.
    if (error == 'refresh_already_rotated') {
      return const RefreshAlreadyRotated();
    }
    if (error.contains('expired') ||
        error.contains('revoked') ||
        error.contains('invalid') ||
        error.contains('disabled')) {
      return const RefreshDefinitiveFailure();
    }

    final token = body['token']?.toString() ?? '';
    final newRefreshToken = body['refreshToken']?.toString() ?? '';
    if (token.isNotBlank && newRefreshToken.isNotBlank) {
      return RefreshSuccess(token: token, refreshToken: newRefreshToken);
    }
    // 200 with blank tokens — server bug, NOT a dead session.
    return const RefreshTemporaryFailure();
  }

  Map<String, dynamic> _decodeJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Not JSON — fall through to an empty map.
    }
    return const {};
  }

  void close() => _client.close();
}

/// Outcome of [AuthApiClient.login]. Never carries the password.
sealed class LoginResult {
  const LoginResult();
}

/// Successful login. [token] is the session access token.
class LoginSuccess extends LoginResult {
  final String token;
  final String refreshToken;
  final String? userId;
  final String email;

  /// VC 100134 — whether the account's email is verified. Parsed
  /// as `body['emailVerified'] != false` on the password flows:
  /// only an explicit JSON `false` is unverified, so a payload
  /// without the field (every existing account, any pre-feature
  /// server) is verified. The Google flow forces this true.
  final bool emailVerified;

  /// R4 (Wrapped package, Dec 2026) — the server's Connected Apps
  /// truth: whether the account has a Google / Apple identity
  /// linked (`googleConnected` / `appleConnected` in the auth
  /// response). NULLABLE by design: some server responses do not
  /// carry a field (register/login/google responses lack
  /// `appleConnected`; refresh returns neither), and a missing
  /// field means UNKNOWN — the caller keeps its current local
  /// flag and must never read absence as false.
  final bool? googleConnected;
  final bool? appleConnected;

  const LoginSuccess({
    required this.token,
    required this.refreshToken,
    this.userId,
    required this.email,
    this.emailVerified = true,
    this.googleConnected,
    this.appleConnected,
  });
}

/// Parses a nullable server truth flag: only an explicit JSON
/// `true`/`false` carries information; anything else (absent,
/// null, malformed) is unknown → null (R4 rule).
bool? asNullableBool(dynamic v) {
  if (v == true) return true;
  if (v == false) return false;
  return null;
}

/// Failed login. [message] is the exact user-facing string to show.
class LoginFailure extends LoginResult {
  final LoginFailureKind kind;
  final String message;

  const LoginFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.forgotPassword]. Carries no account
/// information: success means only that the request was accepted
/// (the server answers identically whether or not the email has
/// an account — anti-enumeration).
sealed class ForgotPasswordResult {
  const ForgotPasswordResult();
}

/// The reset request was accepted. A reset link is on its way IF
/// the email has an account; the UI wording must keep that "if".
class ForgotPasswordSuccess extends ForgotPasswordResult {
  const ForgotPasswordSuccess();
}

/// The reset request failed. [message] is the exact user-facing
/// string to show, with a retry path (the send button re-enables).
class ForgotPasswordFailure extends ForgotPasswordResult {
  final LoginFailureKind kind;
  final String message;

  const ForgotPasswordFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.refreshSession]. Never carries error
/// text or tokens beyond the rotated pair on success.
sealed class RefreshResult {
  const RefreshResult();
}

/// Refresh succeeded — both tokens rotated; save BOTH.
class RefreshSuccess extends RefreshResult {
  final String token;
  final String refreshToken;

  const RefreshSuccess({required this.token, required this.refreshToken});
}

/// The refresh token is genuinely dead (rejected / expired /
/// revoked / invalid / disabled). The session must be cleared.
class RefreshDefinitiveFailure extends RefreshResult {
  const RefreshDefinitiveFailure();
}

/// The server's grace response: the presented refresh token had
/// already been rotated (HTTP 200, `error` exactly
/// "refresh_already_rotated") — typically because a concurrent
/// isolate replayed the token the winning refresh just consumed.
/// NOT a dead session and NOT a plain transient failure: the
/// rotated pair may already sit in the session store (saved by
/// the isolate that won the race), so the caller re-reads the
/// store and continues with the stored pair when it has moved
/// on. The session MUST be preserved on this outcome.
class RefreshAlreadyRotated extends RefreshResult {
  const RefreshAlreadyRotated();
}

/// Refresh could not complete for a transient reason. The stored
/// session MUST be preserved — never log the user out on this.
class RefreshTemporaryFailure extends RefreshResult {
  const RefreshTemporaryFailure();
}

/// A server-throttled refresh is temporary, not an expired session.
/// The authenticated transport shares this retry hold across callers.
class RefreshRateLimited extends RefreshTemporaryFailure {
  final Duration retryAfter;
  const RefreshRateLimited(this.retryAfter);
}

enum LoginFailureKind {
  /// Credential failure — the server deliberately does not say
  /// whether the email has an account or the password was wrong
  /// (anti-enumeration, decision 2026-11-16). The former
  /// accountNotFound distinction was removed after a caller audit:
  /// no code branched on it (login UI shows only the message;
  /// Google sign-in keeps its own separate path and messages).
  wrongCredentials,

  /// Transport failure (no connectivity, timeout, TLS).
  network,

  /// Anything else (5xx, malformed success, etc.).
  server,
}

extension on String {
  bool get isNotBlank => trim().isNotEmpty;
}
);

  bool get _standingEnrollmentReady => TabsEnvironment.isStaging &&
      TabsEnvironment.validBuild && _baseUrl == TabsEnvironment.apiBaseUrl;

  Future<http.Response?> _standingEnrollmentPost(
      String step, Map<String, Object> body) async {
    if (!_standingEnrollmentReady) return null;
    try {
      return await _client.post(
        Uri.parse('$_baseUrl/api/auth/staging-enrollment/$step'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      ).timeout(const Duration(seconds: 20));
    } catch (_) {
      return null;
    }
  }

  // A generic challenge is intentionally returned even for an unapproved
  // address. Never infer or display allowlist membership from this step.
  Future<String?> startStagingEnrollment({required String email}) async {
    final response = await _standingEnrollmentPost('start', {'email': email});
    if (response?.statusCode != 200) return null;
    final challenge = _decodeJson(response!.body)['challenge'];
    return challenge is String && _enrollmentTokenShape.hasMatch(challenge)
        ? challenge : null;
  }

  Future<String?> verifyStagingEnrollment({
    required String challenge,
    required String code,
  }) async {
    if (!_enrollmentTokenShape.hasMatch(challenge) ||
        !RegExp(r'^\d{6}
  ///
  /// Mirrors the native flow (`LoginScreen.kt` + `JotApi.kt`):
  /// `POST api/auth/google` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}`, returning the same `AuthResponse`
  /// as password login. The server verifies the ID token with
  /// google-auth-library (audience = the web client ID in
  /// `google_sign_in_service.dart`).
  ///
  /// Unlike [login], non-200 responses are NOT mapped to fixed
  /// 404/401 strings: the server's own `{"error": "..."}` message is
  /// surfaced verbatim as a server failure (e.g. login mode with no
  /// account → "No account was found with that Google account.
  /// Please sign up first."), falling back to the generic server
  /// message when the body carries no usable error.
  ///
  /// The ID token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<LoginResult> googleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/google');
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode({
              'idToken': idToken,
              'isRegisterMode': isRegisterMode,
              'ageConfirmed': ageConfirmed,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          // No typed email on this flow — the account email comes
          // back in the AuthResponse, same as password login.
          email: body['email']?.toString() ?? '',
          // VC 100134 — Google sign-in is verified BY DEFINITION
          // (Google already proved the inbox; the server requires
          // Google's own email_verified). Force-verified here so
          // "Google never sees the code screen" is a client-side
          // invariant, not a server-behaviour assumption.
          emailVerified: true,
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the ID token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Sign in with Apple against the Tabs backend — a verbatim
  /// mirror of [googleLogin] (same semantics, same response shape):
  /// `POST api/auth/apple` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}` plus, in register mode only, the
  /// optional `fullName`. The server contract is
  /// `~/workspace/build-apple-readiness/siwa-server-contract.md`
  /// (endpoint live in production).
  ///
  /// [givenName]/[familyName] are the name parts Apple returns ONLY
  /// on the first authorization (they are not inside the identity
  /// token). When either is present in register mode they are sent
  /// as ONE joined `fullName` string ("givenName familyName", blank
  /// parts dropped) — the server uses it only as the new account's
  /// nickname. In login mode `fullName` is omitted entirely and
  /// `ageConfirmed` is sent as false, whatever the caller passed:
  /// no account can be created from the login flow, so neither
  /// value may ride along.
  ///
  /// Like [googleLogin], ANY non-200 surfaces the server's
  /// `{"error": "..."}` verbatim as a server failure, falling back
  /// to the generic server message; a 200 without a token is a
  /// server failure; transport failures are the network kind. The
  /// identity token is never logged, printed, or included in
  /// exceptions (Vera rule).
  Future<LoginResult> appleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
    String? givenName,
    String? familyName,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/apple');
    final String? fullName;
    if (isRegisterMode) {
      final parts = [givenName, familyName]
          .map((p) => p?.trim() ?? '')
          .where((p) => p.isNotEmpty)
          .toList();
      fullName = parts.isEmpty ? null : parts.join(' ');
    } else {
      fullName = null;
    }
    final payload = <String, dynamic>{
      'idToken': idToken,
      'isRegisterMode': isRegisterMode,
      'ageConfirmed': isRegisterMode ? ageConfirmed : false,
    };
    if (fullName != null) payload['fullName'] = fullName;
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          email: body['email']?.toString() ?? '',
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
          // Apple sign-in is verified by definition, exactly like
          // Google: Apple proved the identity (and the server
          // requires a verified email for the link path). Force
          // true so this path can never land on the code screen.
          emailVerified: true,
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the identity token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Password reset request — wires the login screen's
  /// "Send Reset Link" button to the existing server endpoint
  /// (audit GAP-2 fix). Mirrors the native client
  /// (`TabsApi.forgotPassword`, JotApi.kt:568-569):
  /// `POST https://api.jottracker.com/api/auth/forgot-password`
  /// with `{"email": ...}` (`ForgotPasswordRequest`, JotApi.kt).
  ///
  /// Server contract (jot-server `POST /api/auth/forgot-password`):
  /// the endpoint ALWAYS answers the same generic success response
  /// whether or not the account exists (anti-enumeration), rate
  /// limited to 5/hour per account. The emailed link lands on the
  /// server-hosted reset page, where the user sets the new
  /// password; this method only requests the email.
  ///
  /// Result taxonomy:
  /// - HTTP 200 → [ForgotPasswordSuccess]. The body is deliberately
  ///   NOT inspected for account existence — there is nothing in it
  ///   that may distinguish an existing account from a missing one,
  ///   and the client must never surface "account not found".
  /// - Any non-200 → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.server], surfacing the server's
  ///   `{"error": "..."}` message when present (e.g. the rate
  ///   limiter's message), otherwise the generic fallback.
  /// - Transport failure → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.network] and the same generic network
  ///   message as [login]. The email is never logged or included
  ///   in any error (Vera rule).
  Future<ForgotPasswordResult> forgotPassword({
    required String email,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/forgot-password');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email}),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      // Anti-enumeration: identical success for existing and
      // non-existing accounts — nothing further to parse.
      return const ForgotPasswordSuccess();
    }

    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return ForgotPasswordFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Round 31 — refresh-token exchange, mirroring the native
  /// `AuthInterceptor.performRefresh` taxonomy exactly.
  ///
  /// Endpoint: `POST /api/auth/refresh-token` with JSON body
  /// `{"refreshToken": ...}` → `{"token": ..., "refreshToken": ...,
  /// "error": ...}`. Both tokens rotate on success.
  ///
  /// Result taxonomy (native parity — do not widen or narrow).
  /// The checks run STATUS-FIRST, in exactly this order (native
  /// `AuthInterceptor.performRefresh` gates its error-string check
  /// to successful responses):
  /// 1. HTTP 401 or 403 → [RefreshDefinitiveFailure]. Status alone
  ///    decides; the body is never inspected.
  /// 2. Any other non-200 status → [RefreshTemporaryFailure]. This
  ///    covers 5xx AND every other non-2xx (400 included) — an
  ///    `error` string on a non-200 response is NEVER definitive,
  ///    even when it contains a keyword below.
  /// 3. Only on HTTP 200 is the body inspected, in this order:
  ///    an `error` string exactly equal (case-insensitive) to
  ///    "refresh_already_rotated" → [RefreshAlreadyRotated] (the
  ///    server's grace response when a just-rotated token is
  ///    replayed, e.g. by a racing background isolate — the exact
  ///    string contains none of the definitive keywords below, so
  ///    this case and the keyword check can never both match one
  ///    body, and the equality match means a longer error string
  ///    merely CONTAINING the phrase does not take this case);
  ///    the `error` string (lowercased) containing "expired",
  ///    "revoked", "invalid", or "disabled" →
  ///    [RefreshDefinitiveFailure]; a non-blank `token` AND
  ///    non-blank `refreshToken` → [RefreshSuccess]; anything
  ///    else (blank tokens, unparseable body) →
  ///    [RefreshTemporaryFailure].
  /// - Transport failures (network exception/timeout) are always
  ///   [RefreshTemporaryFailure]. The session MUST be preserved on
  ///   every temporary outcome.
  ///
  /// The refresh token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<RefreshResult> refreshSession(String refreshToken) async {
    final uri = Uri.parse('$_baseUrl/api/auth/refresh-token');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refreshToken': refreshToken}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Timeout / socket / TLS / anything transport — temporary.
      // Deliberately generic: never leak transport details.
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 1: 401/403 are definitive on status alone.
    if (response.statusCode == 401 || response.statusCode == 403) {
      return const RefreshDefinitiveFailure();
    }

    // Taxonomy step 2: every other non-200 is temporary — 5xx, 400,
    // anything. The error-string keyword check below must NEVER run
    // against a non-200 body: a 500 carrying {"error":"invalid
    // token"} is a server blip, not a dead session (native gates
    // the keyword check to successful responses).
    if (response.statusCode == 429) {
      // Both the per-minute refresh limiter AND the 15-minute auth
      // limiter may reject this exchange. Prefer the actual Retry-After;
      // with no usable header, give the longer limiter time to reset.
      final raw = response.headers['retry-after']?.trim() ?? '';
      final seconds = int.tryParse(raw);
      Duration? retryAfter;
      if (seconds != null && seconds >= 0) {
        retryAfter = Duration(seconds: seconds.clamp(1, 86400).toInt());
      } else if (raw.isNotEmpty) {
        try {
          final delay = HttpDate.parse(raw).difference(DateTime.now().toUtc());
          if (delay > Duration.zero) retryAfter = delay;
        } catch (_) {}
      }
      return RefreshRateLimited(retryAfter ?? const Duration(minutes: 15));
    }
    if (response.statusCode != 200) {
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 3 (HTTP 200 only): the already-rotated grace
    // case, then the keyword check on the error string, then the
    // rotated-pair check.
    final body = _decodeJson(response.body);
    final error = body['error']?.toString().toLowerCase() ?? '';
    // Grace case FIRST, as an exact (case-insensitive) equality —
    // verified non-shadowing: 'refresh_already_rotated' contains
    // none of 'expired' / 'revoked' / 'invalid' / 'disabled', so
    // no body can match both this case and the keyword check
    // below, in either order.
    if (error == 'refresh_already_rotated') {
      return const RefreshAlreadyRotated();
    }
    if (error.contains('expired') ||
        error.contains('revoked') ||
        error.contains('invalid') ||
        error.contains('disabled')) {
      return const RefreshDefinitiveFailure();
    }

    final token = body['token']?.toString() ?? '';
    final newRefreshToken = body['refreshToken']?.toString() ?? '';
    if (token.isNotBlank && newRefreshToken.isNotBlank) {
      return RefreshSuccess(token: token, refreshToken: newRefreshToken);
    }
    // 200 with blank tokens — server bug, NOT a dead session.
    return const RefreshTemporaryFailure();
  }

  Map<String, dynamic> _decodeJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Not JSON — fall through to an empty map.
    }
    return const {};
  }

  void close() => _client.close();
}

/// Outcome of [AuthApiClient.login]. Never carries the password.
sealed class LoginResult {
  const LoginResult();
}

/// Successful login. [token] is the session access token.
class LoginSuccess extends LoginResult {
  final String token;
  final String refreshToken;
  final String? userId;
  final String email;

  /// VC 100134 — whether the account's email is verified. Parsed
  /// as `body['emailVerified'] != false` on the password flows:
  /// only an explicit JSON `false` is unverified, so a payload
  /// without the field (every existing account, any pre-feature
  /// server) is verified. The Google flow forces this true.
  final bool emailVerified;

  /// R4 (Wrapped package, Dec 2026) — the server's Connected Apps
  /// truth: whether the account has a Google / Apple identity
  /// linked (`googleConnected` / `appleConnected` in the auth
  /// response). NULLABLE by design: some server responses do not
  /// carry a field (register/login/google responses lack
  /// `appleConnected`; refresh returns neither), and a missing
  /// field means UNKNOWN — the caller keeps its current local
  /// flag and must never read absence as false.
  final bool? googleConnected;
  final bool? appleConnected;

  const LoginSuccess({
    required this.token,
    required this.refreshToken,
    this.userId,
    required this.email,
    this.emailVerified = true,
    this.googleConnected,
    this.appleConnected,
  });
}

/// Parses a nullable server truth flag: only an explicit JSON
/// `true`/`false` carries information; anything else (absent,
/// null, malformed) is unknown → null (R4 rule).
bool? asNullableBool(dynamic v) {
  if (v == true) return true;
  if (v == false) return false;
  return null;
}

/// Failed login. [message] is the exact user-facing string to show.
class LoginFailure extends LoginResult {
  final LoginFailureKind kind;
  final String message;

  const LoginFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.forgotPassword]. Carries no account
/// information: success means only that the request was accepted
/// (the server answers identically whether or not the email has
/// an account — anti-enumeration).
sealed class ForgotPasswordResult {
  const ForgotPasswordResult();
}

/// The reset request was accepted. A reset link is on its way IF
/// the email has an account; the UI wording must keep that "if".
class ForgotPasswordSuccess extends ForgotPasswordResult {
  const ForgotPasswordSuccess();
}

/// The reset request failed. [message] is the exact user-facing
/// string to show, with a retry path (the send button re-enables).
class ForgotPasswordFailure extends ForgotPasswordResult {
  final LoginFailureKind kind;
  final String message;

  const ForgotPasswordFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.refreshSession]. Never carries error
/// text or tokens beyond the rotated pair on success.
sealed class RefreshResult {
  const RefreshResult();
}

/// Refresh succeeded — both tokens rotated; save BOTH.
class RefreshSuccess extends RefreshResult {
  final String token;
  final String refreshToken;

  const RefreshSuccess({required this.token, required this.refreshToken});
}

/// The refresh token is genuinely dead (rejected / expired /
/// revoked / invalid / disabled). The session must be cleared.
class RefreshDefinitiveFailure extends RefreshResult {
  const RefreshDefinitiveFailure();
}

/// The server's grace response: the presented refresh token had
/// already been rotated (HTTP 200, `error` exactly
/// "refresh_already_rotated") — typically because a concurrent
/// isolate replayed the token the winning refresh just consumed.
/// NOT a dead session and NOT a plain transient failure: the
/// rotated pair may already sit in the session store (saved by
/// the isolate that won the race), so the caller re-reads the
/// store and continues with the stored pair when it has moved
/// on. The session MUST be preserved on this outcome.
class RefreshAlreadyRotated extends RefreshResult {
  const RefreshAlreadyRotated();
}

/// Refresh could not complete for a transient reason. The stored
/// session MUST be preserved — never log the user out on this.
class RefreshTemporaryFailure extends RefreshResult {
  const RefreshTemporaryFailure();
}

/// A server-throttled refresh is temporary, not an expired session.
/// The authenticated transport shares this retry hold across callers.
class RefreshRateLimited extends RefreshTemporaryFailure {
  final Duration retryAfter;
  const RefreshRateLimited(this.retryAfter);
}

enum LoginFailureKind {
  /// Credential failure — the server deliberately does not say
  /// whether the email has an account or the password was wrong
  /// (anti-enumeration, decision 2026-11-16). The former
  /// accountNotFound distinction was removed after a caller audit:
  /// no code branched on it (login UI shows only the message;
  /// Google sign-in keeps its own separate path and messages).
  wrongCredentials,

  /// Transport failure (no connectivity, timeout, TLS).
  network,

  /// Anything else (5xx, malformed success, etc.).
  server,
}

extension on String {
  bool get isNotBlank => trim().isNotEmpty;
}
).hasMatch(code)) return null;
    final response = await _standingEnrollmentPost('verify',
        {'challenge': challenge, 'code': code});
    if (response?.statusCode != 200) return null;
    final proof = _decodeJson(response!.body)['proof'];
    return proof is String && _enrollmentTokenShape.hasMatch(proof) ? proof : null;
  }

  Future<LoginResult> completeStagingEnrollment({
    required String proof,
    required String email,
    required String password,
    required bool ageConfirmed,
  }) async {
    const failure = LoginFailure(LoginFailureKind.server,
        'Could not complete approved-email signup. Log in if already set up.');
    if (!_enrollmentTokenShape.hasMatch(proof) || !ageConfirmed ||
        password.length < 8 || utf8.encode(password).length > 72) return failure;
    final response = await _standingEnrollmentPost('complete',
        {'proof':proof,'password':password,'ageConfirmed':ageConfirmed});
    if (response?.statusCode != 201) return failure;
    try {
      final body = _decodeJson(response!.body);
      final token = body['token'];
      final refresh = body['refreshToken'];
      final owner = body['userId'];
      final address = body['email'];
      if (token is! String || refresh is! String ||
          !RegExp(r'^[0-9a-f]{80}
  ///
  /// Mirrors the native flow (`LoginScreen.kt` + `JotApi.kt`):
  /// `POST api/auth/google` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}`, returning the same `AuthResponse`
  /// as password login. The server verifies the ID token with
  /// google-auth-library (audience = the web client ID in
  /// `google_sign_in_service.dart`).
  ///
  /// Unlike [login], non-200 responses are NOT mapped to fixed
  /// 404/401 strings: the server's own `{"error": "..."}` message is
  /// surfaced verbatim as a server failure (e.g. login mode with no
  /// account → "No account was found with that Google account.
  /// Please sign up first."), falling back to the generic server
  /// message when the body carries no usable error.
  ///
  /// The ID token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<LoginResult> googleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/google');
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode({
              'idToken': idToken,
              'isRegisterMode': isRegisterMode,
              'ageConfirmed': ageConfirmed,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          // No typed email on this flow — the account email comes
          // back in the AuthResponse, same as password login.
          email: body['email']?.toString() ?? '',
          // VC 100134 — Google sign-in is verified BY DEFINITION
          // (Google already proved the inbox; the server requires
          // Google's own email_verified). Force-verified here so
          // "Google never sees the code screen" is a client-side
          // invariant, not a server-behaviour assumption.
          emailVerified: true,
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the ID token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Sign in with Apple against the Tabs backend — a verbatim
  /// mirror of [googleLogin] (same semantics, same response shape):
  /// `POST api/auth/apple` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}` plus, in register mode only, the
  /// optional `fullName`. The server contract is
  /// `~/workspace/build-apple-readiness/siwa-server-contract.md`
  /// (endpoint live in production).
  ///
  /// [givenName]/[familyName] are the name parts Apple returns ONLY
  /// on the first authorization (they are not inside the identity
  /// token). When either is present in register mode they are sent
  /// as ONE joined `fullName` string ("givenName familyName", blank
  /// parts dropped) — the server uses it only as the new account's
  /// nickname. In login mode `fullName` is omitted entirely and
  /// `ageConfirmed` is sent as false, whatever the caller passed:
  /// no account can be created from the login flow, so neither
  /// value may ride along.
  ///
  /// Like [googleLogin], ANY non-200 surfaces the server's
  /// `{"error": "..."}` verbatim as a server failure, falling back
  /// to the generic server message; a 200 without a token is a
  /// server failure; transport failures are the network kind. The
  /// identity token is never logged, printed, or included in
  /// exceptions (Vera rule).
  Future<LoginResult> appleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
    String? givenName,
    String? familyName,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/apple');
    final String? fullName;
    if (isRegisterMode) {
      final parts = [givenName, familyName]
          .map((p) => p?.trim() ?? '')
          .where((p) => p.isNotEmpty)
          .toList();
      fullName = parts.isEmpty ? null : parts.join(' ');
    } else {
      fullName = null;
    }
    final payload = <String, dynamic>{
      'idToken': idToken,
      'isRegisterMode': isRegisterMode,
      'ageConfirmed': isRegisterMode ? ageConfirmed : false,
    };
    if (fullName != null) payload['fullName'] = fullName;
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          email: body['email']?.toString() ?? '',
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
          // Apple sign-in is verified by definition, exactly like
          // Google: Apple proved the identity (and the server
          // requires a verified email for the link path). Force
          // true so this path can never land on the code screen.
          emailVerified: true,
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the identity token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Password reset request — wires the login screen's
  /// "Send Reset Link" button to the existing server endpoint
  /// (audit GAP-2 fix). Mirrors the native client
  /// (`TabsApi.forgotPassword`, JotApi.kt:568-569):
  /// `POST https://api.jottracker.com/api/auth/forgot-password`
  /// with `{"email": ...}` (`ForgotPasswordRequest`, JotApi.kt).
  ///
  /// Server contract (jot-server `POST /api/auth/forgot-password`):
  /// the endpoint ALWAYS answers the same generic success response
  /// whether or not the account exists (anti-enumeration), rate
  /// limited to 5/hour per account. The emailed link lands on the
  /// server-hosted reset page, where the user sets the new
  /// password; this method only requests the email.
  ///
  /// Result taxonomy:
  /// - HTTP 200 → [ForgotPasswordSuccess]. The body is deliberately
  ///   NOT inspected for account existence — there is nothing in it
  ///   that may distinguish an existing account from a missing one,
  ///   and the client must never surface "account not found".
  /// - Any non-200 → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.server], surfacing the server's
  ///   `{"error": "..."}` message when present (e.g. the rate
  ///   limiter's message), otherwise the generic fallback.
  /// - Transport failure → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.network] and the same generic network
  ///   message as [login]. The email is never logged or included
  ///   in any error (Vera rule).
  Future<ForgotPasswordResult> forgotPassword({
    required String email,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/forgot-password');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email}),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      // Anti-enumeration: identical success for existing and
      // non-existing accounts — nothing further to parse.
      return const ForgotPasswordSuccess();
    }

    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return ForgotPasswordFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Round 31 — refresh-token exchange, mirroring the native
  /// `AuthInterceptor.performRefresh` taxonomy exactly.
  ///
  /// Endpoint: `POST /api/auth/refresh-token` with JSON body
  /// `{"refreshToken": ...}` → `{"token": ..., "refreshToken": ...,
  /// "error": ...}`. Both tokens rotate on success.
  ///
  /// Result taxonomy (native parity — do not widen or narrow).
  /// The checks run STATUS-FIRST, in exactly this order (native
  /// `AuthInterceptor.performRefresh` gates its error-string check
  /// to successful responses):
  /// 1. HTTP 401 or 403 → [RefreshDefinitiveFailure]. Status alone
  ///    decides; the body is never inspected.
  /// 2. Any other non-200 status → [RefreshTemporaryFailure]. This
  ///    covers 5xx AND every other non-2xx (400 included) — an
  ///    `error` string on a non-200 response is NEVER definitive,
  ///    even when it contains a keyword below.
  /// 3. Only on HTTP 200 is the body inspected, in this order:
  ///    an `error` string exactly equal (case-insensitive) to
  ///    "refresh_already_rotated" → [RefreshAlreadyRotated] (the
  ///    server's grace response when a just-rotated token is
  ///    replayed, e.g. by a racing background isolate — the exact
  ///    string contains none of the definitive keywords below, so
  ///    this case and the keyword check can never both match one
  ///    body, and the equality match means a longer error string
  ///    merely CONTAINING the phrase does not take this case);
  ///    the `error` string (lowercased) containing "expired",
  ///    "revoked", "invalid", or "disabled" →
  ///    [RefreshDefinitiveFailure]; a non-blank `token` AND
  ///    non-blank `refreshToken` → [RefreshSuccess]; anything
  ///    else (blank tokens, unparseable body) →
  ///    [RefreshTemporaryFailure].
  /// - Transport failures (network exception/timeout) are always
  ///   [RefreshTemporaryFailure]. The session MUST be preserved on
  ///   every temporary outcome.
  ///
  /// The refresh token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<RefreshResult> refreshSession(String refreshToken) async {
    final uri = Uri.parse('$_baseUrl/api/auth/refresh-token');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refreshToken': refreshToken}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Timeout / socket / TLS / anything transport — temporary.
      // Deliberately generic: never leak transport details.
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 1: 401/403 are definitive on status alone.
    if (response.statusCode == 401 || response.statusCode == 403) {
      return const RefreshDefinitiveFailure();
    }

    // Taxonomy step 2: every other non-200 is temporary — 5xx, 400,
    // anything. The error-string keyword check below must NEVER run
    // against a non-200 body: a 500 carrying {"error":"invalid
    // token"} is a server blip, not a dead session (native gates
    // the keyword check to successful responses).
    if (response.statusCode == 429) {
      // Both the per-minute refresh limiter AND the 15-minute auth
      // limiter may reject this exchange. Prefer the actual Retry-After;
      // with no usable header, give the longer limiter time to reset.
      final raw = response.headers['retry-after']?.trim() ?? '';
      final seconds = int.tryParse(raw);
      Duration? retryAfter;
      if (seconds != null && seconds >= 0) {
        retryAfter = Duration(seconds: seconds.clamp(1, 86400).toInt());
      } else if (raw.isNotEmpty) {
        try {
          final delay = HttpDate.parse(raw).difference(DateTime.now().toUtc());
          if (delay > Duration.zero) retryAfter = delay;
        } catch (_) {}
      }
      return RefreshRateLimited(retryAfter ?? const Duration(minutes: 15));
    }
    if (response.statusCode != 200) {
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 3 (HTTP 200 only): the already-rotated grace
    // case, then the keyword check on the error string, then the
    // rotated-pair check.
    final body = _decodeJson(response.body);
    final error = body['error']?.toString().toLowerCase() ?? '';
    // Grace case FIRST, as an exact (case-insensitive) equality —
    // verified non-shadowing: 'refresh_already_rotated' contains
    // none of 'expired' / 'revoked' / 'invalid' / 'disabled', so
    // no body can match both this case and the keyword check
    // below, in either order.
    if (error == 'refresh_already_rotated') {
      return const RefreshAlreadyRotated();
    }
    if (error.contains('expired') ||
        error.contains('revoked') ||
        error.contains('invalid') ||
        error.contains('disabled')) {
      return const RefreshDefinitiveFailure();
    }

    final token = body['token']?.toString() ?? '';
    final newRefreshToken = body['refreshToken']?.toString() ?? '';
    if (token.isNotBlank && newRefreshToken.isNotBlank) {
      return RefreshSuccess(token: token, refreshToken: newRefreshToken);
    }
    // 200 with blank tokens — server bug, NOT a dead session.
    return const RefreshTemporaryFailure();
  }

  Map<String, dynamic> _decodeJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Not JSON — fall through to an empty map.
    }
    return const {};
  }

  void close() => _client.close();
}

/// Outcome of [AuthApiClient.login]. Never carries the password.
sealed class LoginResult {
  const LoginResult();
}

/// Successful login. [token] is the session access token.
class LoginSuccess extends LoginResult {
  final String token;
  final String refreshToken;
  final String? userId;
  final String email;

  /// VC 100134 — whether the account's email is verified. Parsed
  /// as `body['emailVerified'] != false` on the password flows:
  /// only an explicit JSON `false` is unverified, so a payload
  /// without the field (every existing account, any pre-feature
  /// server) is verified. The Google flow forces this true.
  final bool emailVerified;

  /// R4 (Wrapped package, Dec 2026) — the server's Connected Apps
  /// truth: whether the account has a Google / Apple identity
  /// linked (`googleConnected` / `appleConnected` in the auth
  /// response). NULLABLE by design: some server responses do not
  /// carry a field (register/login/google responses lack
  /// `appleConnected`; refresh returns neither), and a missing
  /// field means UNKNOWN — the caller keeps its current local
  /// flag and must never read absence as false.
  final bool? googleConnected;
  final bool? appleConnected;

  const LoginSuccess({
    required this.token,
    required this.refreshToken,
    this.userId,
    required this.email,
    this.emailVerified = true,
    this.googleConnected,
    this.appleConnected,
  });
}

/// Parses a nullable server truth flag: only an explicit JSON
/// `true`/`false` carries information; anything else (absent,
/// null, malformed) is unknown → null (R4 rule).
bool? asNullableBool(dynamic v) {
  if (v == true) return true;
  if (v == false) return false;
  return null;
}

/// Failed login. [message] is the exact user-facing string to show.
class LoginFailure extends LoginResult {
  final LoginFailureKind kind;
  final String message;

  const LoginFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.forgotPassword]. Carries no account
/// information: success means only that the request was accepted
/// (the server answers identically whether or not the email has
/// an account — anti-enumeration).
sealed class ForgotPasswordResult {
  const ForgotPasswordResult();
}

/// The reset request was accepted. A reset link is on its way IF
/// the email has an account; the UI wording must keep that "if".
class ForgotPasswordSuccess extends ForgotPasswordResult {
  const ForgotPasswordSuccess();
}

/// The reset request failed. [message] is the exact user-facing
/// string to show, with a retry path (the send button re-enables).
class ForgotPasswordFailure extends ForgotPasswordResult {
  final LoginFailureKind kind;
  final String message;

  const ForgotPasswordFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.refreshSession]. Never carries error
/// text or tokens beyond the rotated pair on success.
sealed class RefreshResult {
  const RefreshResult();
}

/// Refresh succeeded — both tokens rotated; save BOTH.
class RefreshSuccess extends RefreshResult {
  final String token;
  final String refreshToken;

  const RefreshSuccess({required this.token, required this.refreshToken});
}

/// The refresh token is genuinely dead (rejected / expired /
/// revoked / invalid / disabled). The session must be cleared.
class RefreshDefinitiveFailure extends RefreshResult {
  const RefreshDefinitiveFailure();
}

/// The server's grace response: the presented refresh token had
/// already been rotated (HTTP 200, `error` exactly
/// "refresh_already_rotated") — typically because a concurrent
/// isolate replayed the token the winning refresh just consumed.
/// NOT a dead session and NOT a plain transient failure: the
/// rotated pair may already sit in the session store (saved by
/// the isolate that won the race), so the caller re-reads the
/// store and continues with the stored pair when it has moved
/// on. The session MUST be preserved on this outcome.
class RefreshAlreadyRotated extends RefreshResult {
  const RefreshAlreadyRotated();
}

/// Refresh could not complete for a transient reason. The stored
/// session MUST be preserved — never log the user out on this.
class RefreshTemporaryFailure extends RefreshResult {
  const RefreshTemporaryFailure();
}

/// A server-throttled refresh is temporary, not an expired session.
/// The authenticated transport shares this retry hold across callers.
class RefreshRateLimited extends RefreshTemporaryFailure {
  final Duration retryAfter;
  const RefreshRateLimited(this.retryAfter);
}

enum LoginFailureKind {
  /// Credential failure — the server deliberately does not say
  /// whether the email has an account or the password was wrong
  /// (anti-enumeration, decision 2026-11-16). The former
  /// accountNotFound distinction was removed after a caller audit:
  /// no code branched on it (login UI shows only the message;
  /// Google sign-in keeps its own separate path and messages).
  wrongCredentials,

  /// Transport failure (no connectivity, timeout, TLS).
  network,

  /// Anything else (5xx, malformed success, etc.).
  server,
}

extension on String {
  bool get isNotBlank => trim().isNotEmpty;
}
).hasMatch(refresh) ||
          owner is! String || !_enrollmentUuidShape.hasMatch(owner) ||
          address is! String || address != email.trim().toLowerCase() ||
          body['emailVerified'] != true) return failure;
      final parts = token.split('.');
      if (parts.length != 3) return failure;
      final claims = jsonDecode(utf8.decode(base64Url.decode(
          base64Url.normalize(parts[1]))));
      // HTTPS is the authenticity boundary. Check the returned identity and
      // stage family contract too; never persist an unexpected session.
      if (claims is! Map<String, dynamic> ||
          claims['iss'] != TabsEnvironment.apiBaseUrl ||
          claims['userId'] != owner || claims['email'] != address ||
          claims['securityVersion'] is! int ||
          claims['stageSessionFamily'] is! String ||
          !_enrollmentUuidShape.hasMatch(claims['stageSessionFamily'] as String)) {
        return failure;
      }
      return LoginSuccess(token:token,refreshToken:refresh,userId:owner,
          email:address,emailVerified:true,
          googleConnected:false,appleConnected:false);
    } catch (_) {
      return failure;
    }
  }

  /// Round 24 — Google sign-in against the Tabs backend.
  ///
  /// Mirrors the native flow (`LoginScreen.kt` + `JotApi.kt`):
  /// `POST api/auth/google` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}`, returning the same `AuthResponse`
  /// as password login. The server verifies the ID token with
  /// google-auth-library (audience = the web client ID in
  /// `google_sign_in_service.dart`).
  ///
  /// Unlike [login], non-200 responses are NOT mapped to fixed
  /// 404/401 strings: the server's own `{"error": "..."}` message is
  /// surfaced verbatim as a server failure (e.g. login mode with no
  /// account → "No account was found with that Google account.
  /// Please sign up first."), falling back to the generic server
  /// message when the body carries no usable error.
  ///
  /// The ID token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<LoginResult> googleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/google');
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode({
              'idToken': idToken,
              'isRegisterMode': isRegisterMode,
              'ageConfirmed': ageConfirmed,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          // No typed email on this flow — the account email comes
          // back in the AuthResponse, same as password login.
          email: body['email']?.toString() ?? '',
          // VC 100134 — Google sign-in is verified BY DEFINITION
          // (Google already proved the inbox; the server requires
          // Google's own email_verified). Force-verified here so
          // "Google never sees the code screen" is a client-side
          // invariant, not a server-behaviour assumption.
          emailVerified: true,
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the ID token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Sign in with Apple against the Tabs backend — a verbatim
  /// mirror of [googleLogin] (same semantics, same response shape):
  /// `POST api/auth/apple` with `{"idToken": ..., "isRegisterMode":
  /// ..., "ageConfirmed": ...}` plus, in register mode only, the
  /// optional `fullName`. The server contract is
  /// `~/workspace/build-apple-readiness/siwa-server-contract.md`
  /// (endpoint live in production).
  ///
  /// [givenName]/[familyName] are the name parts Apple returns ONLY
  /// on the first authorization (they are not inside the identity
  /// token). When either is present in register mode they are sent
  /// as ONE joined `fullName` string ("givenName familyName", blank
  /// parts dropped) — the server uses it only as the new account's
  /// nickname. In login mode `fullName` is omitted entirely and
  /// `ageConfirmed` is sent as false, whatever the caller passed:
  /// no account can be created from the login flow, so neither
  /// value may ride along.
  ///
  /// Like [googleLogin], ANY non-200 surfaces the server's
  /// `{"error": "..."}` verbatim as a server failure, falling back
  /// to the generic server message; a 200 without a token is a
  /// server failure; transport failures are the network kind. The
  /// identity token is never logged, printed, or included in
  /// exceptions (Vera rule).
  Future<LoginResult> appleLogin({
    required String idToken,
    required bool isRegisterMode,
    required bool ageConfirmed,
    String? givenName,
    String? familyName,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/apple');
    final String? fullName;
    if (isRegisterMode) {
      final parts = [givenName, familyName]
          .map((p) => p?.trim() ?? '')
          .where((p) => p.isNotEmpty)
          .toList();
      fullName = parts.isEmpty ? null : parts.join(' ');
    } else {
      fullName = null;
    }
    final payload = <String, dynamic>{
      'idToken': idToken,
      'isRegisterMode': isRegisterMode,
      'ageConfirmed': isRegisterMode ? ageConfirmed : false,
    };
    if (fullName != null) payload['fullName'] = fullName;
    // App Check (AC-D2): attach ONLY in register mode — the
    // sign-in call below stays byte-untouched (AC-8).
    final creationHeaders =
        isRegisterMode ? await _creationHeadersOrEmpty() : const <String, String>{};
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              ...creationHeaders,
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const LoginFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      final body = _decodeJson(response.body);
      final token = body['token']?.toString() ?? '';
      if (token.isNotBlank) {
        return LoginSuccess(
          token: token,
          refreshToken: body['refreshToken']?.toString() ?? '',
          userId: body['userId']?.toString(),
          email: body['email']?.toString() ?? '',
          googleConnected: asNullableBool(body['googleConnected']),
          appleConnected: asNullableBool(body['appleConnected']),
          // Apple sign-in is verified by definition, exactly like
          // Google: Apple proved the identity (and the server
          // requires a verified email for the link path). Force
          // true so this path can never land on the code screen.
          emailVerified: true,
        );
      }
      // 200 without a token is a server bug — treat as a server error.
      return const LoginFailure(
        LoginFailureKind.server,
        'Something went wrong. Please try again.',
      );
    }

    // Any non-200: surface the server's real message verbatim when
    // it has one, otherwise a generic fallback. Never echo the
    // request (and never the identity token) back.
    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return LoginFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Password reset request — wires the login screen's
  /// "Send Reset Link" button to the existing server endpoint
  /// (audit GAP-2 fix). Mirrors the native client
  /// (`TabsApi.forgotPassword`, JotApi.kt:568-569):
  /// `POST https://api.jottracker.com/api/auth/forgot-password`
  /// with `{"email": ...}` (`ForgotPasswordRequest`, JotApi.kt).
  ///
  /// Server contract (jot-server `POST /api/auth/forgot-password`):
  /// the endpoint ALWAYS answers the same generic success response
  /// whether or not the account exists (anti-enumeration), rate
  /// limited to 5/hour per account. The emailed link lands on the
  /// server-hosted reset page, where the user sets the new
  /// password; this method only requests the email.
  ///
  /// Result taxonomy:
  /// - HTTP 200 → [ForgotPasswordSuccess]. The body is deliberately
  ///   NOT inspected for account existence — there is nothing in it
  ///   that may distinguish an existing account from a missing one,
  ///   and the client must never surface "account not found".
  /// - Any non-200 → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.server], surfacing the server's
  ///   `{"error": "..."}` message when present (e.g. the rate
  ///   limiter's message), otherwise the generic fallback.
  /// - Transport failure → [ForgotPasswordFailure] with
  ///   [LoginFailureKind.network] and the same generic network
  ///   message as [login]. The email is never logged or included
  ///   in any error (Vera rule).
  Future<ForgotPasswordResult> forgotPassword({
    required String email,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/auth/forgot-password');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email}),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on SocketException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } on HttpException {
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    } catch (_) {
      // Deliberately generic: never leak transport details.
      return const ForgotPasswordFailure(
        LoginFailureKind.network,
        "Couldn't reach the server. Check your connection and try again.",
      );
    }

    if (response.statusCode == 200) {
      // Anti-enumeration: identical success for existing and
      // non-existing accounts — nothing further to parse.
      return const ForgotPasswordSuccess();
    }

    final serverMessage = _decodeJson(response.body)['error']?.toString();
    return ForgotPasswordFailure(
      LoginFailureKind.server,
      (serverMessage?.isNotBlank ?? false)
          ? serverMessage!
          : 'Something went wrong. Please try again.',
    );
  }

  /// Round 31 — refresh-token exchange, mirroring the native
  /// `AuthInterceptor.performRefresh` taxonomy exactly.
  ///
  /// Endpoint: `POST /api/auth/refresh-token` with JSON body
  /// `{"refreshToken": ...}` → `{"token": ..., "refreshToken": ...,
  /// "error": ...}`. Both tokens rotate on success.
  ///
  /// Result taxonomy (native parity — do not widen or narrow).
  /// The checks run STATUS-FIRST, in exactly this order (native
  /// `AuthInterceptor.performRefresh` gates its error-string check
  /// to successful responses):
  /// 1. HTTP 401 or 403 → [RefreshDefinitiveFailure]. Status alone
  ///    decides; the body is never inspected.
  /// 2. Any other non-200 status → [RefreshTemporaryFailure]. This
  ///    covers 5xx AND every other non-2xx (400 included) — an
  ///    `error` string on a non-200 response is NEVER definitive,
  ///    even when it contains a keyword below.
  /// 3. Only on HTTP 200 is the body inspected, in this order:
  ///    an `error` string exactly equal (case-insensitive) to
  ///    "refresh_already_rotated" → [RefreshAlreadyRotated] (the
  ///    server's grace response when a just-rotated token is
  ///    replayed, e.g. by a racing background isolate — the exact
  ///    string contains none of the definitive keywords below, so
  ///    this case and the keyword check can never both match one
  ///    body, and the equality match means a longer error string
  ///    merely CONTAINING the phrase does not take this case);
  ///    the `error` string (lowercased) containing "expired",
  ///    "revoked", "invalid", or "disabled" →
  ///    [RefreshDefinitiveFailure]; a non-blank `token` AND
  ///    non-blank `refreshToken` → [RefreshSuccess]; anything
  ///    else (blank tokens, unparseable body) →
  ///    [RefreshTemporaryFailure].
  /// - Transport failures (network exception/timeout) are always
  ///   [RefreshTemporaryFailure]. The session MUST be preserved on
  ///   every temporary outcome.
  ///
  /// The refresh token is never logged, printed, or included in
  /// exceptions (Vera rule) — it lives in memory only for the
  /// duration of the request, same as the password in [login].
  Future<RefreshResult> refreshSession(String refreshToken) async {
    final uri = Uri.parse('$_baseUrl/api/auth/refresh-token');
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refreshToken': refreshToken}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Timeout / socket / TLS / anything transport — temporary.
      // Deliberately generic: never leak transport details.
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 1: 401/403 are definitive on status alone.
    if (response.statusCode == 401 || response.statusCode == 403) {
      return const RefreshDefinitiveFailure();
    }

    // Taxonomy step 2: every other non-200 is temporary — 5xx, 400,
    // anything. The error-string keyword check below must NEVER run
    // against a non-200 body: a 500 carrying {"error":"invalid
    // token"} is a server blip, not a dead session (native gates
    // the keyword check to successful responses).
    if (response.statusCode == 429) {
      // Both the per-minute refresh limiter AND the 15-minute auth
      // limiter may reject this exchange. Prefer the actual Retry-After;
      // with no usable header, give the longer limiter time to reset.
      final raw = response.headers['retry-after']?.trim() ?? '';
      final seconds = int.tryParse(raw);
      Duration? retryAfter;
      if (seconds != null && seconds >= 0) {
        retryAfter = Duration(seconds: seconds.clamp(1, 86400).toInt());
      } else if (raw.isNotEmpty) {
        try {
          final delay = HttpDate.parse(raw).difference(DateTime.now().toUtc());
          if (delay > Duration.zero) retryAfter = delay;
        } catch (_) {}
      }
      return RefreshRateLimited(retryAfter ?? const Duration(minutes: 15));
    }
    if (response.statusCode != 200) {
      return const RefreshTemporaryFailure();
    }

    // Taxonomy step 3 (HTTP 200 only): the already-rotated grace
    // case, then the keyword check on the error string, then the
    // rotated-pair check.
    final body = _decodeJson(response.body);
    final error = body['error']?.toString().toLowerCase() ?? '';
    // Grace case FIRST, as an exact (case-insensitive) equality —
    // verified non-shadowing: 'refresh_already_rotated' contains
    // none of 'expired' / 'revoked' / 'invalid' / 'disabled', so
    // no body can match both this case and the keyword check
    // below, in either order.
    if (error == 'refresh_already_rotated') {
      return const RefreshAlreadyRotated();
    }
    if (error.contains('expired') ||
        error.contains('revoked') ||
        error.contains('invalid') ||
        error.contains('disabled')) {
      return const RefreshDefinitiveFailure();
    }

    final token = body['token']?.toString() ?? '';
    final newRefreshToken = body['refreshToken']?.toString() ?? '';
    if (token.isNotBlank && newRefreshToken.isNotBlank) {
      return RefreshSuccess(token: token, refreshToken: newRefreshToken);
    }
    // 200 with blank tokens — server bug, NOT a dead session.
    return const RefreshTemporaryFailure();
  }

  Map<String, dynamic> _decodeJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Not JSON — fall through to an empty map.
    }
    return const {};
  }

  void close() => _client.close();
}

/// Outcome of [AuthApiClient.login]. Never carries the password.
sealed class LoginResult {
  const LoginResult();
}

/// Successful login. [token] is the session access token.
class LoginSuccess extends LoginResult {
  final String token;
  final String refreshToken;
  final String? userId;
  final String email;

  /// VC 100134 — whether the account's email is verified. Parsed
  /// as `body['emailVerified'] != false` on the password flows:
  /// only an explicit JSON `false` is unverified, so a payload
  /// without the field (every existing account, any pre-feature
  /// server) is verified. The Google flow forces this true.
  final bool emailVerified;

  /// R4 (Wrapped package, Dec 2026) — the server's Connected Apps
  /// truth: whether the account has a Google / Apple identity
  /// linked (`googleConnected` / `appleConnected` in the auth
  /// response). NULLABLE by design: some server responses do not
  /// carry a field (register/login/google responses lack
  /// `appleConnected`; refresh returns neither), and a missing
  /// field means UNKNOWN — the caller keeps its current local
  /// flag and must never read absence as false.
  final bool? googleConnected;
  final bool? appleConnected;

  const LoginSuccess({
    required this.token,
    required this.refreshToken,
    this.userId,
    required this.email,
    this.emailVerified = true,
    this.googleConnected,
    this.appleConnected,
  });
}

/// Parses a nullable server truth flag: only an explicit JSON
/// `true`/`false` carries information; anything else (absent,
/// null, malformed) is unknown → null (R4 rule).
bool? asNullableBool(dynamic v) {
  if (v == true) return true;
  if (v == false) return false;
  return null;
}

/// Failed login. [message] is the exact user-facing string to show.
class LoginFailure extends LoginResult {
  final LoginFailureKind kind;
  final String message;

  const LoginFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.forgotPassword]. Carries no account
/// information: success means only that the request was accepted
/// (the server answers identically whether or not the email has
/// an account — anti-enumeration).
sealed class ForgotPasswordResult {
  const ForgotPasswordResult();
}

/// The reset request was accepted. A reset link is on its way IF
/// the email has an account; the UI wording must keep that "if".
class ForgotPasswordSuccess extends ForgotPasswordResult {
  const ForgotPasswordSuccess();
}

/// The reset request failed. [message] is the exact user-facing
/// string to show, with a retry path (the send button re-enables).
class ForgotPasswordFailure extends ForgotPasswordResult {
  final LoginFailureKind kind;
  final String message;

  const ForgotPasswordFailure(this.kind, this.message);
}

/// Outcome of [AuthApiClient.refreshSession]. Never carries error
/// text or tokens beyond the rotated pair on success.
sealed class RefreshResult {
  const RefreshResult();
}

/// Refresh succeeded — both tokens rotated; save BOTH.
class RefreshSuccess extends RefreshResult {
  final String token;
  final String refreshToken;

  const RefreshSuccess({required this.token, required this.refreshToken});
}

/// The refresh token is genuinely dead (rejected / expired /
/// revoked / invalid / disabled). The session must be cleared.
class RefreshDefinitiveFailure extends RefreshResult {
  const RefreshDefinitiveFailure();
}

/// The server's grace response: the presented refresh token had
/// already been rotated (HTTP 200, `error` exactly
/// "refresh_already_rotated") — typically because a concurrent
/// isolate replayed the token the winning refresh just consumed.
/// NOT a dead session and NOT a plain transient failure: the
/// rotated pair may already sit in the session store (saved by
/// the isolate that won the race), so the caller re-reads the
/// store and continues with the stored pair when it has moved
/// on. The session MUST be preserved on this outcome.
class RefreshAlreadyRotated extends RefreshResult {
  const RefreshAlreadyRotated();
}

/// Refresh could not complete for a transient reason. The stored
/// session MUST be preserved — never log the user out on this.
class RefreshTemporaryFailure extends RefreshResult {
  const RefreshTemporaryFailure();
}

/// A server-throttled refresh is temporary, not an expired session.
/// The authenticated transport shares this retry hold across callers.
class RefreshRateLimited extends RefreshTemporaryFailure {
  final Duration retryAfter;
  const RefreshRateLimited(this.retryAfter);
}

enum LoginFailureKind {
  /// Credential failure — the server deliberately does not say
  /// whether the email has an account or the password was wrong
  /// (anti-enumeration, decision 2026-11-16). The former
  /// accountNotFound distinction was removed after a caller audit:
  /// no code branched on it (login UI shows only the message;
  /// Google sign-in keeps its own separate path and messages).
  wrongCredentials,

  /// Transport failure (no connectivity, timeout, TLS).
  network,

  /// Anything else (5xx, malformed success, etc.).
  server,
}

extension on String {
  bool get isNotBlank => trim().isNotEmpty;
}
