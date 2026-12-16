import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../settings_store.dart';
import '../uuid_v4.dart';
import 'breadcrumbs.dart';
import 'install_id.dart';
import 'report_builder.dart';
import 'report_queue.dart';
import 'report_sender.dart';
import 'report_vocab.dart';

/// Handle returned by synchronous capture calls so UI surfaces can offer
/// a one-tap "Send report" action for that specific queued report.
class ReportHandle {
  const ReportHandle(this.ref);

  final ReportRef ref;

  String get wireRef => ref.wire;
  String get formattedRef => ref.formatted;

  @override
  bool operator ==(Object other) => other is ReportHandle && other.ref == ref;

  @override
  int get hashCode => ref.hashCode;
}

/// Immutable UI settings snapshot for Settings > Support reports.
class SupportReporterSettingsState {
  const SupportReporterSettingsState({
    required this.autoSend,
    this.lastReportRef,
  });

  final bool autoSend;
  final String? lastReportRef;

  @override
  bool operator ==(Object other) =>
      other is SupportReporterSettingsState &&
      other.autoSend == autoSend &&
      other.lastReportRef == lastReportRef;

  @override
  int get hashCode => Object.hash(autoSend, lastReportRef);
}

/// Result of an explicit user-triggered send action ([SupportReporter.sendNow]
/// or [SupportReporter.sendFromSettings]).
class SendActionResult {
  const SendActionResult({
    required this.sent,
    this.formattedRef,
  });

  final bool sent;
  final String? formattedRef;
}

typedef ReportBuilderFn = Map<String, Object?>? Function({
  required FailureInput input,
  required ReportContext context,
  required ReportRef ref,
  required List<BreadcrumbEntry> breadcrumbs,
});

typedef AppVersionLoader =
    Future<({String version, String buildNumber})?> Function();

typedef DeviceInfoLoader =
    Future<({ReportPlatform platform, String? osVersion, String? deviceModel})?>
        Function();

typedef ConnectivityCurrentLoader = Future<Transport> Function();
typedef ConnectivityStreamProvider = Stream<Transport> Function();

/// Facade for the P3 client diagnostics ("support report") reporter
/// (SPEC-P3-DESIGN.md Chapter 2 & Chapter 3 sections 1.1-1.9 and failure modes).
///
/// This is the only API call sites touch. Every public method is wrapped so
/// nothing throws across the boundary, and every background future ends in a
/// handler so zero unhandled zone errors can ever escape.
class SupportReporter {
  SupportReporter._({
    required this._queue,
    required this._installIdStore,
    required this._sender,
    required this._breadcrumbs,
    required this._settingsStore,
    required this._builder,
    required this._now,
    required this._appVersionLoader,
    required this._deviceInfoLoader,
    required this._connectivityLoader,
    required this._connectivityStream,
    ReportPlatform? platformOverride,
    bool initialSignedIn = true,
    this._bootstrapped = true,
  })  : _platform = platformOverride ?? _defaultPlatform(),
        _signedIn = initialSignedIn;

  factory SupportReporter._default() {
    return SupportReporter._(
      queue: ReportQueue(),
      installIdStore: InstallIdStore(),
      sender: ReportSender(),
      breadcrumbs: Breadcrumbs(),
      settingsStore: SettingsStore(),
      builder: ReportBuilder.build,
      now: _defaultNow,
      appVersionLoader: _defaultAppVersionLoader,
      deviceInfoLoader: _defaultDeviceInfoLoader,
      connectivityLoader: _defaultConnectivityLoader,
      connectivityStream: _defaultConnectivityStream,
      bootstrapped: false,
    );
  }

  /// Singleton instance used by app call sites.
  static SupportReporter instance = SupportReporter._default();

  @visibleForTesting
  factory SupportReporter.forTesting({
    ReportQueue? queue,
    InstallIdStore? installIdStore,
    ReportSender? sender,
    Breadcrumbs? breadcrumbs,
    SettingsStore? settingsStore,
    ReportBuilderFn? builder,
    DateTime Function()? now,
    AppVersionLoader? appVersionLoader,
    DeviceInfoLoader? deviceInfoLoader,
    ConnectivityCurrentLoader? connectivityLoader,
    ConnectivityStreamProvider? connectivityStream,
    ReportPlatform? platformOverride,
    bool initialSignedIn = true,
    bool bootstrapped = true,
  }) {
    return SupportReporter._(
      queue: queue ?? ReportQueue(),
      installIdStore: installIdStore ?? InstallIdStore(),
      sender: sender ?? ReportSender(),
      breadcrumbs: breadcrumbs ?? Breadcrumbs(),
      settingsStore: settingsStore ?? SettingsStore(),
      builder: builder ?? ReportBuilder.build,
      now: now ?? _defaultNow,
      appVersionLoader: appVersionLoader ?? _defaultAppVersionLoader,
      deviceInfoLoader: deviceInfoLoader ?? _defaultDeviceInfoLoader,
      connectivityLoader: connectivityLoader ?? _defaultConnectivityLoader,
      connectivityStream: connectivityStream ?? _defaultConnectivityStream,
      platformOverride: platformOverride,
      initialSignedIn: initialSignedIn,
      bootstrapped: bootstrapped,
    );
  }

  static const Duration _recentHttpWindow = Duration(seconds: 60);
  static const Duration _outboxDedupeWindow = Duration(hours: 24);
  static const int _maxOutboxDedupeKeys = 50;

  static DateTime _defaultNow() => DateTime.now().toUtc();

  static ReportPlatform _defaultPlatform() {
    try {
      if (Platform.isIOS) return ReportPlatform.ios;
    } catch (_) {}
    return ReportPlatform.android;
  }

  static Future<({String version, String buildNumber})?>
      _defaultAppVersionLoader() async {
    final info = await PackageInfo.fromPlatform();
    return (version: info.version, buildNumber: info.buildNumber);
  }

  static Future<
      ({ReportPlatform platform, String? osVersion, String? deviceModel})?>
      _defaultDeviceInfoLoader() async {
    final plugin = DeviceInfoPlugin();
    if (Platform.isAndroid) {
      final info = await plugin.androidInfo;
      // Ruled fields only (J-field 2 & 3): Android version.release and model.
      return (
        platform: ReportPlatform.android,
        osVersion: info.version.release,
        deviceModel: info.model,
      );
    }
    if (Platform.isIOS) {
      final info = await plugin.iosInfo;
      // Ruled fields only (J-field 2 & 3): iOS systemVersion and utsname.machine.
      return (
        platform: ReportPlatform.ios,
        osVersion: info.systemVersion,
        deviceModel: info.utsname.machine,
      );
    }
    return null;
  }

  static Transport _mapConnectivityResults(List<ConnectivityResult> results) {
    if (results.isEmpty) return Transport.none;
    if (results.contains(ConnectivityResult.wifi)) return Transport.wifi;
    if (results.contains(ConnectivityResult.mobile)) return Transport.cellular;
    if (results.every((r) => r == ConnectivityResult.none)) {
      return Transport.none;
    }
    return Transport.other;
  }

  static Future<Transport> _defaultConnectivityLoader() async {
    final results = await Connectivity().checkConnectivity();
    return _mapConnectivityResults(results);
  }

  static Stream<Transport> _defaultConnectivityStream() {
    return Connectivity().onConnectivityChanged.map(_mapConnectivityResults);
  }

  final ReportQueue _queue;
  final InstallIdStore _installIdStore;
  final ReportSender _sender;
  final Breadcrumbs _breadcrumbs;
  final SettingsStore _settingsStore;
  final ReportBuilderFn _builder;
  final DateTime Function() _now;
  final AppVersionLoader _appVersionLoader;
  final DeviceInfoLoader _deviceInfoLoader;
  final ConnectivityCurrentLoader _connectivityLoader;
  final ConnectivityStreamProvider _connectivityStream;

  final ValueNotifier<SupportReporterSettingsState> _settingsNotifier =
      ValueNotifier<SupportReporterSettingsState>(
    const SupportReporterSettingsState(autoSend: false),
  );

  final List<Future<void>> _pendingAsync = <Future<void>>[];
  final Map<String, DateTime> _outboxDedupe = <String, DateTime>{};

  Future<void>? _initFuture;
  bool _initialized = false;
  bool _bootstrapped;
  bool _disposed = false;
  bool _flushing = false;

  bool _autoSend = false;
  String? _lastReportRef;
  bool _signedIn;
  AppState _appState = AppState.foreground;
  ReportPlatform _platform;
  String? _appVersion;
  String? _appBuild;
  String? _osVersion;
  String? _deviceModel;
  String? _cachedInstallId;
  DateTime? _cachedInstallIdCreatedAt;
  Transport _transport = Transport.unknown;
  DateTime? _lastHttpResponseAt;

  StreamSubscription<Transport>? _connectivitySub;
  Timer? _retryTimer;

  bool get isInitialized => _initialized;
  bool get autoSend => _autoSend;
  String? get lastReportRef => _lastReportRef;

  SupportReporterSettingsState get settingsState => _settingsNotifier.value;

  ValueListenable<SupportReporterSettingsState> get settingsListenable =>
      _settingsNotifier;

  /// Idempotent initialization safe to call unawaited from `_bootstrap`.
  /// Never throws across the boundary.
  Future<void> init() {
    try {
      if (_disposed) return Future<void>.value();
      final existing = _initFuture;
      if (existing != null) return existing;

      _bootstrapped = true;
      final future = _runInit().catchError((_) {});
      _initFuture = future;
      _trackAsync(future);
      return future;
    } catch (_) {
      return Future<void>.value();
    }
  }

  Future<void> _runInit() async {
    await Future.wait<void>(<Future<void>>[
      _loadSettingsSafe(),
      _loadInstallIdSafe(),
      _initQueueSafe(),
      _loadAppVersionSafe(),
      _loadDeviceInfoSafe(),
      _initConnectivitySafe(),
    ]);
    _initialized = true;
  }

  Future<void> _loadSettingsSafe() async {
    try {
      _autoSend = await _settingsStore.getSupportReportAutoSend();
    } catch (_) {
      _autoSend = false;
    }
    try {
      _lastReportRef = await _settingsStore.getSupportReportLastRef();
    } catch (_) {
      _lastReportRef = null;
    }
    _publishSettings();
  }

  Future<void> _loadInstallIdSafe() async {
    try {
      _cachedInstallId = await _installIdStore.getOrCreate();
      _cachedInstallIdCreatedAt = _installIdStore.cachedCreatedAt;
    } catch (_) {
      // Fallback ephemeral UUIDv4 will be used if needed.
    }
  }

  Future<void> _initQueueSafe() async {
    try {
      await _queue.init();
    } catch (_) {
      // Queue errors never propagate.
    }
  }

  Future<void> _loadAppVersionSafe() async {
    try {
      final info = await _appVersionLoader();
      if (info != null) {
        _appVersion = info.version.isNotEmpty ? info.version : null;
        _appBuild = info.buildNumber.isNotEmpty ? info.buildNumber : null;
      }
    } catch (_) {}
  }

  Future<void> _loadDeviceInfoSafe() async {
    try {
      final info = await _deviceInfoLoader();
      if (info != null) {
        _platform = info.platform;
        _osVersion =
            (info.osVersion != null && info.osVersion!.isNotEmpty)
                ? info.osVersion
                : null;
        _deviceModel =
            (info.deviceModel != null && info.deviceModel!.isNotEmpty)
                ? info.deviceModel
                : null;
      }
    } catch (_) {}
  }

  Future<void> _initConnectivitySafe() async {
    try {
      _transport = await _connectivityLoader();
    } catch (_) {
      _transport = Transport.unknown;
    }
    if (_disposed) return;
    try {
      await _connectivitySub?.cancel();
      _connectivitySub = _connectivityStream().listen(
        _onTransportChanged,
        onError: (_) {},
        cancelOnError: false,
      );
    } catch (_) {}
  }

  void _onTransportChanged(Transport next) {
    try {
      final previous = _transport;
      _transport = next;
      if (previous == Transport.none &&
          next != Transport.none &&
          next != Transport.unknown) {
        _trackAsync(tryFlush());
      }
    } catch (_) {}
  }

  /// Records an in-memory breadcrumb. Synchronous and never throws.
  void crumb(Crumb action, {bool ok = true}) {
    try {
      _breadcrumbs.add(action, ok: ok);
    } catch (_) {}
  }

  /// Notes that a backend HTTP response was received recently so [Reachability]
  /// reflects `online` within the 60 s window (design section 1.4).
  void noteHttpResponse() {
    try {
      _lastHttpResponseAt = _now().toUtc();
    } catch (_) {}
  }

  /// Updates app foreground/background state and triggers a flush on foreground.
  void setAppState(AppState state) {
    try {
      final previous = _appState;
      _appState = state;
      if (state == AppState.foreground && previous != AppState.foreground) {
        _breadcrumbs.add(Crumb.appForeground);
        _trackAsync(tryFlush());
      } else if (state == AppState.background &&
          previous != AppState.background) {
        _breadcrumbs.add(Crumb.appBackground);
      }
    } catch (_) {}
  }

  /// Design section 1.2 alias for [captureFailure].
  ReportHandle? recordFailure(
    FailureInput input, {
    AuthState? authStateOverride,
  }) =>
      captureFailure(input, authStateOverride: authStateOverride);

  /// Synchronously builds a privacy-sealed report in memory and schedules
  /// bounded async persistence (and upload when auto-send is ON).
  /// Never throws across the boundary.
  ReportHandle? captureFailure(
    FailureInput input, {
    AuthState? authStateOverride,
  }) {
    try {
      if (_disposed) return null;
      if (input.httpStatus != null) {
        _lastHttpResponseAt = _now().toUtc();
      }
      if (!_bootstrapped) return null;

      final ref = ReportRef.generate();
      final context = _buildContext(
        hadHttpResponse: input.httpStatus != null,
        errorCode: input.errorCode,
        authStateOverride: authStateOverride,
      );
      final crumbs = _breadcrumbs.snapshot();
      final payload = _builder(
        input: input,
        context: context,
        ref: ref,
        breadcrumbs: crumbs,
      );
      if (payload == null) return null;

      final consent =
          _autoSend ? QueuedReportConsent.auto : QueuedReportConsent.none;
      _trackAsync(_enqueueAndMaybeSend(payload, consent));
      return ReportHandle(ref);
    } catch (_) {
      return null;
    }
  }

  /// Convenience wrapper for sync-revert failures (H2 Daily Summary).
  /// Synchronous and never throws.
  ReportHandle? captureRevert({
    required Operation operation,
    required RevertDetail revert,
    required ErrorClass errorClass,
    required ClientErrorCode errorCode,
    required int attempts,
    int? httpStatus,
    ServerCode? serverCode,
    int? durationMs,
    RequestId? requestId,
    DateTime? failedAt,
    AuthState? authStateOverride,
  }) {
    try {
      return captureFailure(
        FailureInput(
          operation: operation,
          failureKind: FailureKind.syncRevert,
          errorClass: errorClass,
          errorCode: errorCode,
          httpStatus: httpStatus,
          serverCode: serverCode,
          durationMs: durationMs,
          requestId: requestId,
          attempts: attempts,
          revert: revert,
          failedAt: failedAt ?? _now().toUtc(),
        ),
        authStateOverride: authStateOverride,
      );
    } catch (_) {
      return null;
    }
  }

  /// H3 outbox 4xx refusal capture with 24 h in-memory dedupe per
  /// `(op, status, serverCode)`, capped at 50 keys (design section 1.3 & 2 #5).
  ReportHandle? captureOutboxRefusal({
    required int httpStatus,
    ServerCode? serverCode,
    int? durationMs,
    RequestId? requestId,
    int attempts = 1,
    DateTime? failedAt,
  }) {
    try {
      if (_disposed || !_bootstrapped) return null;
      if (httpStatus < 400 || httpStatus >= 500 || httpStatus == 401) return null;
      final nowUtc = (failedAt ?? _now()).toUtc();
      final key =
          '${Operation.entrySync.wire}:$httpStatus:${serverCode?.wire ?? ''}';
      final lastSeen = _outboxDedupe[key];
      if (lastSeen != null &&
          nowUtc.difference(lastSeen) < _outboxDedupeWindow) {
        return null;
      }
      if (_outboxDedupe.length >= _maxOutboxDedupeKeys &&
          !_outboxDedupe.containsKey(key)) {
        final oldestKey = _outboxDedupe.keys.first;
        _outboxDedupe.remove(oldestKey);
      }
      _outboxDedupe[key] = nowUtc;

      return captureFailure(
        FailureInput(
          operation: Operation.entrySync,
          failureKind: httpStatus == 401
              ? FailureKind.authRejected
              : FailureKind.httpError,
          errorClass: ErrorClass.none,
          errorCode: httpStatus == 401
              ? ClientErrorCode.authExpired
              : ClientErrorCode.httpRefused,
          httpStatus: httpStatus,
          serverCode: serverCode,
          durationMs: durationMs,
          requestId: requestId,
          attempts: attempts,
          failedAt: nowUtc,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _enqueueAndMaybeSend(
    Map<String, Object?> payload,
    QueuedReportConsent consent,
  ) async {
    try {
      final enqueued = await _queue.enqueue(payload, consent: consent);
      if (enqueued != null && consent == QueuedReportConsent.auto && _autoSend) {
        await tryFlush();
      }
    } catch (_) {
      // Persistence/send errors only drop the report.
    }
  }

  /// Marks [handle] as manually consented and attempts to send immediately.
  /// Never throws across the boundary.
  Future<SendActionResult> sendNow(ReportHandle handle) async {
    try {
      if (_disposed || !_bootstrapped) {
        return SendActionResult(sent: false, formattedRef: handle.formattedRef);
      }
      await _drainPendingEnqueuesSafe();
      await _queue.markConsent(handle.wireRef, QueuedReportConsent.manual);
      final sentRef = await _flushInternal(
        ignoreBackoffForRef: handle.wireRef,
        targetRefOnly: handle.wireRef,
      );
      if (sentRef != null) {
        return SendActionResult(sent: true, formattedRef: sentRef);
      }
      return SendActionResult(sent: false, formattedRef: handle.formattedRef);
    } catch (_) {
      return SendActionResult(sent: false, formattedRef: handle.formattedRef);
    }
  }

  /// Settings > "Send support report" (design section 1.8):
  /// Marks all queued reports as `manual` and sends oldest-first. If the queue
  /// is empty, builds and sends a `user_initiated` report with breadcrumbs only.
  /// Returns the formatted ref of the last report sent. Never throws.
  Future<SendActionResult> sendFromSettings() async {
    try {
      if (_disposed || !_bootstrapped) {
        return const SendActionResult(sent: false);
      }
      await _drainPendingEnqueuesSafe();
      final existing = await _queue.listEntries();
      if (existing.isNotEmpty) {
        await _queue.markAllManual();
        final lastSent = await _flushInternal(ignoreBackoff: true);
        return SendActionResult(sent: lastSent != null, formattedRef: lastSent);
      }

      // Queue is empty: build a user_initiated report with breadcrumbs only.
      final ref = ReportRef.generate();
      final input = FailureInput(
        operation: Operation.userReport,
        failureKind: FailureKind.userInitiated,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.userReport,
        attempts: 0,
        failedAt: _now().toUtc(),
      );
      final context = _buildContext(
        hadHttpResponse: false,
        errorCode: ClientErrorCode.userReport,
      );
      final payload = _builder(
        input: input,
        context: context,
        ref: ref,
        breadcrumbs: _breadcrumbs.snapshot(),
      );
      if (payload == null) {
        return const SendActionResult(sent: false);
      }
      final enqueued = await _queue.enqueue(
        payload,
        consent: QueuedReportConsent.manual,
      );
      if (enqueued == null) {
        return const SendActionResult(sent: false);
      }
      final lastSent = await _flushInternal(
        ignoreBackoffForRef: enqueued.ref.wire,
      );
      return SendActionResult(
        sent: lastSent != null,
        formattedRef: lastSent ?? enqueued.formattedRef,
      );
    } catch (_) {
      return const SendActionResult(sent: false);
    }
  }

  /// Attempts to flush all consented, due reports in FIFO order.
  /// Stops at the first retryable network failure. Never throws.
  Future<void> tryFlush() async {
    try {
      await _flushInternal();
    } catch (_) {}
  }

  Future<String?> _flushInternal({
    bool ignoreBackoff = false,
    String? ignoreBackoffForRef,
    String? targetRefOnly,
  }) async {
    if (_disposed || !_bootstrapped || _flushing) return null;
    _flushing = true;
    String? lastSentFormattedRef;
    try {
      await _queue.pruneExpired();
      final entries = await _queue.listEntries();
      final nowUtc = _now().toUtc();

      for (final entry in entries) {
        if (_disposed) break;
        if (targetRefOnly != null && entry.ref.wire != targetRefOnly) {
          continue;
        }
        final eligible = entry.consent == QueuedReportConsent.manual ||
            (entry.consent == QueuedReportConsent.auto && _autoSend);
        if (!eligible) continue;

        final bypassBackoff =
            ignoreBackoff || ignoreBackoffForRef == entry.ref.wire;
        if (!bypassBackoff &&
            entry.nextTryAt != null &&
            nowUtc.isBefore(entry.nextTryAt!)) {
          continue;
        }

        final result = await _sender.send(entry.payload);

        if (result.shouldDelete) {
          await _queue.removeByRef(entry.ref.wire);
          if (result.isSent) {
            lastSentFormattedRef = entry.formattedRef;
            _lastReportRef = entry.formattedRef;
            _publishSettings();
            _breadcrumbs.add(Crumb.reportSent);
            _trackAsync(_persistLastRefSafe(entry.formattedRef));
          }
          continue;
        }

        // Keep + backoff; stop this pass on the first network/retryable failure.
        final nextTry = _sender.nextTryAt(
          entry.attempts,
          retryAfter: result.retryAfter,
        );
        await _queue.recordSendResult(
          entry.ref.wire,
          statusCode: result.statusCode,
          nextTryAt: nextTry,
        );
        break;
      }
    } catch (_) {
      // Never throw across the reporter boundary.
    } finally {
      _flushing = false;
    }
    return lastSentFormattedRef;
  }

  Future<void> _persistLastRefSafe(String? formattedRef) async {
    try {
      await _settingsStore.setSupportReportLastRef(formattedRef);
    } catch (_) {}
  }

  /// Toggles automatic sending (J-C 9).
  /// - Turning ON does NOT change consent of already-queued reports.
  /// - Turning OFF cancels any timer, aborts in-flight uploads, and downgrades
  ///   auto-consented queued reports to `none`.
  Future<void> setAutoSend(bool enabled) async {
    try {
      _autoSend = enabled;
      _publishSettings();
      if (!enabled) {
        // OFF stops automatic sending immediately: the timer and any
        // in-flight upload are cut synchronously, before any await.
        _retryTimer?.cancel();
        _retryTimer = null;
        _sender.abortInFlight();
      }
      if (_bootstrapped) {
        try {
          await _settingsStore.setSupportReportAutoSend(enabled);
        } catch (_) {}
      }
      if (!enabled && _bootstrapped) {
        try {
          await _queue.downgradeAutoToNone();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Called after sign-in completes. Updates auth state and records a crumb.
  void onSignedIn() {
    try {
      _signedIn = true;
      _breadcrumbs.add(Crumb.authSignIn);
      if (_bootstrapped && _cachedInstallId == null) {
        _trackAsync(_loadInstallIdSafe());
      }
    } catch (_) {}
  }

  /// Design section 1.2 alias for [onSignedOut].
  void onSignOut() => onSignedOut();

  /// Called on explicit sign-out or forced session expiry.
  /// Deletes `queue.json` and `install.json`, clears breadcrumbs, aborts
  /// in-flight uploads, and clears the last-report footnote. Never throws.
  void onSignedOut() {
    try {
      _signedIn = false;
      _retryTimer?.cancel();
      _retryTimer = null;
      _sender.abortInFlight();
      _breadcrumbs.clear();
      _cachedInstallId = null;
      _cachedInstallIdCreatedAt = null;
      _lastReportRef = null;
      _outboxDedupe.clear();
      _publishSettings();

      if (_bootstrapped) {
        _trackAsync(_clearPersistedOnSignOutSafe());
      }
    } catch (_) {}
  }

  Future<void> _clearPersistedOnSignOutSafe() async {
    try {
      await _queue.clearOnSignOut();
    } catch (_) {}
    try {
      await _installIdStore.clearOnSignOut();
    } catch (_) {}
    try {
      await _settingsStore.setSupportReportLastRef(null);
    } catch (_) {}
  }

  ReportContext _buildContext({
    required bool hadHttpResponse,
    required ClientErrorCode errorCode,
    AuthState? authStateOverride,
  }) {
    final nowUtc = _now().toUtc();

    // Rotate if the id is >= 30 days old by created_at (J-C 10), checked every build.
    if (_cachedInstallId == null ||
        (_cachedInstallIdCreatedAt != null &&
            nowUtc.difference(_cachedInstallIdCreatedAt!) >=
                InstallIdStore.rotationInterval)) {
      _cachedInstallId = generateUuidV4();
      _cachedInstallIdCreatedAt = nowUtc;
      if (_bootstrapped) {
        _trackAsync(_loadInstallIdSafe());
      }
    }

    final reachability = _computeReachability(
      hadHttpResponse: hadHttpResponse,
      nowUtc: nowUtc,
    );
    final authState = authStateOverride ?? _deriveAuthState(errorCode);

    return ReportContext(
      appVersion: _appVersion,
      appBuild: _appBuild,
      platform: _platform,
      osVersion: _osVersion,
      deviceModel: _deviceModel,
      installId: _cachedInstallId!,
      reachability: reachability,
      transport: _transport,
      authState: authState,
      appState: _appState,
    );
  }

  Reachability _computeReachability({
    required bool hadHttpResponse,
    required DateTime nowUtc,
  }) {
    if (_transport == Transport.none) return Reachability.offline;
    if (hadHttpResponse) return Reachability.online;
    final last = _lastHttpResponseAt;
    if (last != null && nowUtc.difference(last) <= _recentHttpWindow) {
      return Reachability.online;
    }
    return Reachability.unknown;
  }

  AuthState _deriveAuthState(ClientErrorCode code) {
    switch (code) {
      case ClientErrorCode.authNoSession:
        return AuthState.signedOut;
      case ClientErrorCode.authExpired:
        return AuthState.tokenExpired;
      case ClientErrorCode.authRefreshFailed:
        return AuthState.tokenRefreshFailed;
      default:
        return _signedIn ? AuthState.signedIn : AuthState.signedOut;
    }
  }

  void _publishSettings() {
    if (_disposed) return;
    _settingsNotifier.value = SupportReporterSettingsState(
      autoSend: _autoSend,
      lastReportRef: _lastReportRef,
    );
  }

  void _trackAsync(Future<void> future) {
    late final Future<void> guarded;
    guarded = future.catchError((_) {}).whenComplete(() {
      _pendingAsync.remove(guarded);
    });
    _pendingAsync.add(guarded);
  }

  Future<void> _drainPendingEnqueuesSafe() async {
    try {
      while (_pendingAsync.isNotEmpty) {
        final snapshot = List<Future<void>>.from(_pendingAsync);
        await Future.wait<void>(snapshot);
      }
    } catch (_) {}
  }

  @visibleForTesting
  Future<void> flushPendingWorkForTest() => _drainPendingEnqueuesSafe();

  @visibleForTesting
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    try {
      unawaited(_connectivitySub?.cancel().catchError((_) {}));
    } catch (_) {}
    _connectivitySub = null;
    _sender.dispose();
    _settingsNotifier.dispose();
  }
}
