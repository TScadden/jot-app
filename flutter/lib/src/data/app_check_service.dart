import 'dart:async';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'crash_reporting.dart';

/// App Check (Dec 3, 2026) — client attestation for account
/// creation (ACCEPTANCE AC-D2 / AC-D7).
///
/// Posture, mirroring the server's monitor doctrine:
/// - Tokens are fetched ONLY for the three account-creation calls
///   (see auth_api.dart's attach points). Sign-in never carries
///   an attestation header.
/// - A token fetch is retried ONCE; if it still fails, the
///   creation call proceeds WITHOUT the token header and the
///   server decides — the client never hard-blocks signup on an
///   attestation hiccup.
/// - Activation failure degrades to today's behavior (no tokens),
///   never a startup wedge.
/// - The token value is never logged, printed, or included in
///   any error (the Vera rule for credentials, applied here).

/// The token source seam: production binds [FirebaseAppCheck];
/// tests inject a fake (no Firebase app, no platform channels).
abstract class AppCheckTokenSource {
  Future<String?> getToken();
}

/// The production [AppCheckTokenSource] over Firebase App Check.
class FirebaseAppCheckTokenSource implements AppCheckTokenSource {
  @override
  Future<String?> getToken() => FirebaseAppCheck.instance.getToken();
}

/// App Check activation + token fetch + the client-version
/// signal. Construct via [AppCheckService.instance] in the app;
/// tests inject a fake source + version loader.
class AppCheckService {
  /// Ship marker (AC-9): the executed literal the shipped-binary
  /// grep requires in both AABs. Referenced by the activation
  /// log line below so it survives into the shipped binary.
  static const String buildMarker = 'appcheck_v1';

  final AppCheckTokenSource _source;
  final Future<String> Function() _loadClientSignal;

  AppCheckService({
    required AppCheckTokenSource source,
    required Future<String> Function() loadClientSignal,
  })  :
        // ignore: prefer_initializing_formals
        _source = source,
        // ignore: prefer_initializing_formals
        _loadClientSignal = loadClientSignal;

  /// The app-wide production service.
  static final AppCheckService instance = AppCheckService(
    source: FirebaseAppCheckTokenSource(),
    loadClientSignal: _readClientSignal,
  );

  /// The last resolved client-version signal, and whether its
  /// platform read has been kicked off (see [_readClientSignal]).
  static String? _cachedClientSignal;
  static bool _clientSignalLoadStarted = false;

  /// The client-version signal (`android/<versionCode>`, AC-D2):
  /// the platform's own record of the shipped build via
  /// PackageInfo — the existing version plumbing analytics.dart
  /// uses for its build_number global (Juno enum ruling §4.1).
  /// Never a hand-maintained literal.
  ///
  /// The signal is a CACHED platform fact (the same shape as
  /// analytics.dart's cached `_buildNumber`), never an inline
  /// await in front of a creation call: `PackageInfo.fromPlatform`
  /// is a platform-channel read whose future only completes when
  /// the platform answers, so awaiting it inside
  /// [creationHeaders] put an unbounded platform await ahead of
  /// the register POST — in any environment where the channel
  /// never answers (no Firebase/plugin, widget-test FakeAsync)
  /// the creation call never fired at all (the Dec 3 gate
  /// failure: 12 registration-flow tests, register never reached
  /// the backend). Instead the read is kicked off ONCE in the
  /// background — warmed by [activate] at startup, self-started
  /// on first use — and until it lands the signal degrades to
  /// `android/unknown`, the documented legacy-lane shape the
  /// server already handles. NEVER throws, NEVER blocks.
  static Future<String> _readClientSignal() async {
    final cached = _cachedClientSignal;
    if (cached != null) return cached;
    if (!_clientSignalLoadStarted) {
      _clientSignalLoadStarted = true;
      unawaited(_resolveClientSignal());
    }
    return 'android/unknown';
  }

  /// The one background platform read behind [_readClientSignal].
  /// A failed or empty read leaves the cache unset, so the
  /// signal stays `android/unknown` (legacy lane) — the same
  /// degrade [creationHeaders] already applied to a failing
  /// loader. NEVER throws.
  static Future<void> _resolveClientSignal() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.buildNumber.isNotEmpty) {
        _cachedClientSignal = 'android/${info.buildNumber}';
      }
    } catch (_) {
      // Degrade silently to the legacy-lane signal (see above).
    }
  }

  /// Activate App Check for this build's flavor (AC-D7): the
  /// prod flavor attests via Play Integrity on Android and App
  /// Attest on iOS. The Lab flavor uses the debug provider on
  /// both platforms (its tokens are registered in the
  /// Firebase console). The flavor signal is the codebase's
  /// existing one — `appFlavor` via [CrashReporting.isLabFlavor]
  /// (prod flavor == 'prod', Lab flavor == 'lab').
  ///
  /// Called from main.dart inside the Push package's Firebase
  /// init sequence, after [PushBootstrap.initialize]. NEVER
  /// throws: any failure degrades to today's behavior (no
  /// tokens are obtainable, creation calls proceed without the
  /// header, the server decides).
  static Future<void> activate({bool? isLab}) async {
    // Warm the client-version signal cache NOW (startup), so by
    // the time any creation call runs the platform read has long
    // landed and the real signal is what ships (see
    // _readClientSignal). Fire-and-forget: never awaited, never
    // throws.
    unawaited(_readClientSignal());
    try {
      final lab = isLab ?? CrashReporting.isLabFlavor();
      // firebase_app_check 0.5.x API: the provider objects are
      // the successors of 0.4's AndroidProvider.playIntegrity /
      // AndroidProvider.debug enum values.
      await FirebaseAppCheck.instance.activate(
        providerAndroid: lab
            ? const AndroidDebugProvider()
            : const AndroidPlayIntegrityProvider(),
        providerApple: lab
            ? const AppleDebugProvider()
            : const AppleAppAttestProvider(),
      );
      debugPrint('[$buildMarker] activated (${lab ? 'debug' : 'playIntegrity'})');
    } catch (_) {
      // Degrade silently to today's behavior (see class doc).
    }
  }

  /// Per-attempt bound on one token fetch (Vera C-V3). A
  /// stalled App Check channel (Firebase initialized, channel
  /// never answering) must not hold a creation call hostage:
  /// a timeout consumes the attempt exactly like a failure, so
  /// the worst case is two bounded attempts — 20s, the same
  /// bound the creation POST itself carries in auth_api.dart —
  /// then the call proceeds without the header.
  static const Duration tokenAttemptTimeout = Duration(seconds: 10);

  /// Fetch an attestation token with ONE retry (AC-D7). Each
  /// attempt is bounded by [tokenAttemptTimeout]. Returns null
  /// when both attempts fail, time out, or answer empty — the
  /// caller proceeds without the header. NEVER throws, NEVER
  /// hangs.
  Future<String?> fetchTokenWithRetry() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final token = await _source.getToken().timeout(tokenAttemptTimeout);
        if (token != null && token.isNotEmpty) return token;
      } catch (_) {
        // Fall through to the single retry, then to null.
      }
    }
    return null;
  }

  /// The headers for ONE account-creation call (AC-D2):
  /// `X-Tabs-Client` always (the fleet/version signal), plus
  /// `X-Firebase-AppCheck` when a token was obtained. A failing
  /// version read degrades the signal to `android/unknown`
  /// (absent-version shape server-side: the legacy lane), and a
  /// failing token fetch simply omits the token header. NEVER
  /// throws.
  Future<Map<String, String>> creationHeaders() async {
    String signal;
    try {
      signal = await _loadClientSignal();
      if (signal.isEmpty) signal = 'android/unknown';
    } catch (_) {
      signal = 'android/unknown';
    }
    final headers = <String, String>{'X-Tabs-Client': signal};
    final token = await fetchTokenWithRetry();
    if (token != null) headers['X-Firebase-AppCheck'] = token;
    return headers;
  }
}
