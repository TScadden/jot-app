import 'dart:async';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'crash_reporting.dart';

/// App Check (Dec 3, 2026) — the client half of Play Integrity
/// attestation for account creation (ACCEPTANCE AC-D2 / AC-D7).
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

  /// The client-version signal (`android/<versionCode>`, AC-D2):
  /// the platform's own record of the shipped build via
  /// PackageInfo — the existing version plumbing analytics.dart
  /// uses for its build_number global (Juno enum ruling §4.1).
  /// Never a hand-maintained literal.
  static Future<String> _readClientSignal() async {
    final info = await PackageInfo.fromPlatform();
    return 'android/${info.buildNumber}';
  }

  /// Activate App Check for this build's flavor (AC-D7): the
  /// prod flavor attests via Play Integrity; the Lab flavor uses
  /// the debug provider (its tokens are registered in the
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
    try {
      final lab = isLab ?? CrashReporting.isLabFlavor();
      // firebase_app_check 0.5.x API: the provider objects are
      // the successors of 0.4's AndroidProvider.playIntegrity /
      // AndroidProvider.debug enum values.
      await FirebaseAppCheck.instance.activate(
        providerAndroid: lab
            ? const AndroidDebugProvider()
            : const AndroidPlayIntegrityProvider(),
      );
      debugPrint('[$buildMarker] activated (${lab ? 'debug' : 'playIntegrity'})');
    } catch (_) {
      // Degrade silently to today's behavior (see class doc).
    }
  }

  /// Fetch an attestation token with ONE retry (AC-D7). Returns
  /// null when both attempts fail or answer empty — the caller
  /// proceeds without the header. NEVER throws.
  Future<String?> fetchTokenWithRetry() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final token = await _source.getToken();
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
