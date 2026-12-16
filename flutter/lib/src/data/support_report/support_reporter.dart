import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/support_report/breadcrumbs.dart';
import 'package:tabs_lab/src/data/support_report/install_id.dart';
import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// What a failure UI holds to offer `Send report`: the built payload
/// and its reference code.
class ReportHandle {
  final Map<String, Object?> payload;
  const ReportHandle(this.payload);
  String get ref => payload['ref'] as String;

  /// `XXXX-XXXX`.
  String get code => displayRef(ref);
}

/// Maps an observed write to typed report inputs (design §1.4's
/// FailureKind mapping). The HTTP status is the OBSERVED one only.
FailureInput failureFromOutcome(
  WriteOutcome o,
  Operation op, {
  FailureKind? kind,
  ClientErrorCode? code,
  RevertDetail? revert,
  bool dedupe24h = false,
}) {
  final status = o.status;
  final (FailureKind k, ClientErrorCode c) = switch (o.failure) {
    AiTransportFailure.timeout => (FailureKind.timeout, ClientErrorCode.netTimeout),
    AiTransportFailure.noResponse =>
      (FailureKind.noResponse, ClientErrorCode.netNoResponse),
    AiTransportFailure.noSession =>
      (FailureKind.authRejected, ClientErrorCode.authNoSession),
    AiTransportFailure.preDispatch =>
      (FailureKind.localValidation, ClientErrorCode.clientPreDispatch),
    null when status == 401 => (
        FailureKind.authRejected,
        o.refreshFailed
            ? ClientErrorCode.authRefreshFailed
            : ClientErrorCode.authExpired
      ),
    null when status != null && status >= 500 =>
      (FailureKind.httpError, ClientErrorCode.httpServerError),
    null => (FailureKind.httpError, ClientErrorCode.httpRefused),
  };
  final auth = o.failure == AiTransportFailure.noSession
      ? AuthState.signedOut
      : status == 401
          ? (o.refreshFailed ? AuthState.tokenRefreshFailed : AuthState.tokenExpired)
          : AuthState.signedIn;
  return FailureInput(
    operation: op,
    kind: kind ?? k,
    errorCode: code ?? c,
    errorClass: o.errorClass,
    httpStatus: status,
    serverCode: o.serverCode,
    durationMs: o.durationMs,
    requestId: RequestId.tryParse(o.requestId),
    attempts: o.attempts,
    revert: revert,
    authState: auth,
    dedupe24h: dedupe24h,
  );
}

enum _Trigger { tap, enqueue, foreground, connectivity, timer }

/// The facade (design §1.2): the ONLY API call sites touch. Every
/// public method is wrapped so nothing throws across the boundary,
/// and every future it starts ends in a handler (§2): building,
/// queueing and sending can only ever DROP a report, never delay,
/// change or break the observed operation.
class SupportReporter {
  static SupportReporter _instance = SupportReporter();
  static SupportReporter get instance => _instance;
  @visibleForTesting
  static set instance(SupportReporter r) => _instance = r;

  static const _backoff = [
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 30),
    Duration(hours: 2),
    Duration(hours: 6),
  ];

  final ReportQueue queue;
  final InstallId installId;
  final Breadcrumbs crumbs;
  final ReportBuilder builder;
  final ReportSender sender;
  final SettingsStore _settings;
  final DateTime Function() _now;
  final bool Function() _recentResponse;
  final int Function() _pendingWrites;

  /// Platform, cached once; the rest arrives from [init] (nulls are
  /// schema-legal until it finishes).
  String? platform;
  String? appVersion;
  String? appBuild;
  String? osVersion;
  String? deviceModel;
  Transport transport = Transport.unknown;
  AppState appState = AppState.foreground;

  /// "Send reports automatically" — default OFF (J-C 9).
  bool autoSend = false;

  /// The Settings footnote's code (`XXXX-XXXX`), or null.
  final ValueNotifier<String?> lastCode = ValueNotifier(null);

  final Map<String, DateTime> _dedupe = {};
  Timer? _timer;
  Future<String?>? _pass;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  AppLifecycleListener? _lifecycle;

  SupportReporter({
    ReportFiles? files,
    ReportSender? sender,
    SettingsStore? settings,
    ReportBuilder? builder,
    Breadcrumbs? crumbs,
    DateTime Function()? now,
    bool Function()? recentResponse,
    int Function()? pendingWrites,
    String? platform,
  })  : sender = sender ?? ReportSender(),
        _settings = settings ?? SettingsStore(),
        builder = builder ?? ReportBuilder(now: now),
        crumbs = crumbs ?? Breadcrumbs(),
        _now = now ?? DateTime.now,
        _recentResponse = recentResponse ??
            (() => TabsBackend.hadResponseWithin(const Duration(seconds: 60))),
        _pendingWrites =
            pendingWrites ?? (() => LogEntryOutbox.instance.records.length),
        platform = platform ?? _platformOf(defaultTargetPlatform),
        queue = ReportQueue(files ?? _disk, _lock, now: now),
        installId = InstallId(files ?? _disk, _lock, now: now);

  static final _disk = DiskReportFiles();
  static final _lock = ReportLock();

  static String? _platformOf(TargetPlatform p) => switch (p) {
        TargetPlatform.iOS => 'ios',
        TargetPlatform.android => 'android',
        _ => null,
      };

  /// The unsynced local writes field 16 counts (outbox records).
  int get pendingWrites => _guard(_pendingWrites, 0);

  static T _guard<T>(T Function() f, T fallback) {
    try {
      return f();
    } catch (_) {
      return fallback;
    }
  }

  static void _quiet(Future<void> Function() f) {
    try {
      unawaited(f().catchError((Object _) {}));
    } catch (_) {}
  }

  /// Called UNAWAITED from `_bootstrap`. Caches package/device/
  /// transport info once and installs the lifecycle and
  /// connectivity listeners. Every step is independent and silent.
  Future<void> init() async {
    Future<void> step(Future<void> Function() f) async {
      try {
        await f();
      } catch (_) {}
    }

    await step(() async {
      autoSend = await _settings.getSupportAutoSend();
      lastCode.value = await _settings.getSupportLastCode();
    });
    await step(installId.load);
    await step(() async => queue.snapshot()); // prunes > 7 days
    await step(() async {
      final p = await PackageInfo.fromPlatform();
      appVersion = p.version;
      appBuild = p.buildNumber;
    });
    await step(() async {
      final info = DeviceInfoPlugin();
      if (platform == 'android') {
        final a = await info.androidInfo;
        osVersion = a.version.release;
        deviceModel = a.model;
      } else if (platform == 'ios') {
        final i = await info.iosInfo;
        osVersion = i.systemVersion;
        deviceModel = i.utsname.machine;
      }
    });
    await step(() async {
      final c = Connectivity();
      transport = _transportOf(await c.checkConnectivity());
      _connectivity = c.onConnectivityChanged.listen((r) {
        final was = transport;
        transport = _transportOf(r);
        if (was == Transport.none && transport != Transport.none) {
          _kick(_Trigger.connectivity);
        }
      }, onError: (Object _) {});
    });
    await step(() async {
      _lifecycle = AppLifecycleListener(onStateChange: onAppLifecycle);
    });
  }

  static Transport _transportOf(List<ConnectivityResult> r) {
    if (r.contains(ConnectivityResult.wifi)) return Transport.wifi;
    if (r.contains(ConnectivityResult.mobile)) return Transport.cellular;
    if (r.isEmpty || r.every((x) => x == ConnectivityResult.none)) {
      return Transport.none;
    }
    return Transport.other;
  }

  /// Foreground/background crumbs, app state, and a send pass on
  /// every foreground.
  void onAppLifecycle(AppLifecycleState s) {
    try {
      if (s == AppLifecycleState.resumed) {
        appState = AppState.foreground;
        crumb(Crumb.appForeground);
        _kick(_Trigger.foreground);
      } else if (s == AppLifecycleState.paused ||
          s == AppLifecycleState.hidden) {
        if (appState == AppState.background) return;
        appState = AppState.background;
        crumb(Crumb.appBackground);
      }
    } catch (_) {}
  }

  void crumb(Crumb action, {bool ok = true}) {
    try {
      crumbs.add(action, ok: ok);
    } catch (_) {}
  }

  Reachability _reachability(int? status) {
    if (transport == Transport.none) return Reachability.offline;
    if (status != null || _recentResponse()) return Reachability.online;
    return Reachability.unknown;
  }

  /// Synchronous, in-memory: builds the report and enqueues it in the
  /// background. Null (no report, no `Send report` action) on any
  /// schema mismatch, a 24 h dedupe hit, or any internal fault.
  ReportHandle? recordFailure(FailureInput input) {
    try {
      final now = _now();
      if (input.dedupe24h) {
        final key =
            '${input.operation.wire}|${input.httpStatus}|${input.serverCode?.wire}';
        final seen = _dedupe[key];
        if (seen != null && now.difference(seen) < const Duration(hours: 24)) {
          return null;
        }
        if (_dedupe.length >= 50) _dedupe.remove(_dedupe.keys.first);
        _dedupe[key] = now;
      }
      final payload = builder.build(
        input,
        ReportContext(
          platform: platform,
          appVersion: appVersion,
          appBuild: appBuild,
          osVersion: osVersion,
          deviceModel: deviceModel,
          installId: installId.current(),
          reachability: _reachability(input.httpStatus),
          transport: transport,
          appState: appState,
        ),
        breadcrumbs: crumbs.snapshot(),
      );
      if (payload == null) return null;
      final auto = autoSend;
      _quiet(() async {
        await queue.enqueue(QueuedReport(
            payload: payload,
            queuedAt: now,
            consent: auto ? Consent.auto : Consent.none));
        if (auto) _kick(_Trigger.enqueue);
      });
      return ReportHandle(payload);
    } catch (_) {
      return null;
    }
  }

  /// The sheet's `Send`: marks the report manual and uploads it.
  /// Returns its code on success, null on failure (the report stays
  /// queued with manual consent for the next pass).
  Future<String?> sendNow(ReportHandle h) async {
    try {
      final result = await sender.send(h.payload);
      if (result == SendResult.failed) {
        _quiet(() => queue.update(h.ref,
            (r) => r.copyWith(consent: Consent.manual)));
        return null;
      }
      _quiet(() => queue.remove(h.ref));
      if (result == SendResult.rejected) return null;
      _sent(h.ref);
      return h.code;
    } catch (_) {
      return null;
    }
  }

  /// Settings `Send support report` (after the sheet): every queued
  /// report is marked manual and sent oldest first; an empty queue
  /// sends one `user_initiated` report (breadcrumbs only). Returns
  /// the LAST sent code, or null when anything failed.
  Future<String?> sendFromSettings() async {
    try {
      var items = await queue.snapshot();
      if (items.isEmpty) {
        final h = recordFailure(const FailureInput(
          operation: Operation.userReport,
          kind: FailureKind.userInitiated,
          errorCode: ClientErrorCode.userReport,
        ));
        if (h == null) return null;
        // recordFailure enqueues in the background; wait for it.
        await queue.update(h.ref, (r) => r);
        items = await queue.snapshot();
        if (items.isEmpty) return await sendNow(h);
      }
      await queue.updateAll((r) => r.copyWith(consent: Consent.manual));
      return await _runPass(_Trigger.tap);
    } catch (_) {
      return null;
    }
  }

  /// The toggle. ON never retro-consents queued reports. OFF stops
  /// automatic sending now: cancels the timer, aborts an in-flight
  /// auto upload, and downgrades auto-consented reports to none.
  void setAutoSend(bool on) {
    try {
      autoSend = on;
      _quiet(() => _settings.setSupportAutoSend(on));
      if (!on) {
        _timer?.cancel();
        _timer = null;
        sender.abortAuto();
        _quiet(() => queue.updateAll((r) =>
            r.consent == Consent.auto ? r.copyWith(consent: Consent.none) : r));
      }
    } catch (_) {}
  }

  /// Sign-out (logout, account deletion, session expiry): deletes the
  /// queue and the install id, clears the breadcrumbs and the footnote.
  void onSignOut() {
    try {
      crumbs.clear();
      _dedupe.clear();
      _timer?.cancel();
      _timer = null;
      sender.abortAuto();
      lastCode.value = null;
      _quiet(queue.clear);
      _quiet(installId.reset);
      _quiet(() => _settings.setSupportLastCode(null));
    } catch (_) {}
  }

  void _sent(String ref) {
    crumb(Crumb.reportSent);
    lastCode.value = displayRef(ref);
    _quiet(() => _settings.setSupportLastCode(displayRef(ref)));
  }

  void _kick(_Trigger t) => _quiet(() => _runPass(t));

  /// One send pass at a time, sequential, one report per request,
  /// stopping at the first network failure.
  Future<String?> _runPass(_Trigger t) {
    final running = _pass;
    if (running != null) {
      // A tap must not be swallowed by a background pass in flight.
      return t == _Trigger.tap ? running.then((_) => _runPass(t)) : running;
    }
    final pass = _passBody(t).whenComplete(() => _pass = null);
    _pass = pass;
    return pass;
  }

  Future<String?> _passBody(_Trigger t) async {
    final now = _now();
    String? lastSent;
    var failed = false;
    for (final r in await queue.snapshot()) {
      final consented = r.consent == Consent.manual ||
          (r.consent == Consent.auto && autoSend);
      if (!consented) continue;
      final due = t == _Trigger.tap ||
          (r.nextTryAt == null
              ? r.attempts == 0 || t == _Trigger.foreground
              : !r.nextTryAt!.isAfter(now));
      if (!due) continue;
      final result =
          await sender.send(r.payload, auto: r.consent == Consent.auto);
      if (result == SendResult.failed) {
        final n = r.attempts + 1;
        await queue.update(
            r.ref,
            (q) => q.copyWith(
                attempts: n,
                nextTryAt: () =>
                    n <= _backoff.length ? now.add(_backoff[n - 1]) : null));
        failed = true;
        break;
      }
      await queue.remove(r.ref);
      if (result == SendResult.sent) {
        _sent(r.ref);
        lastSent = displayRef(r.ref);
      } else if (t == _Trigger.tap) {
        failed = true;
      }
    }
    _schedule();
    return failed ? null : lastSent;
  }

  /// Arms one timer for the earliest backoff deadline still pending.
  void _schedule() {
    _timer?.cancel();
    _timer = null;
    final items = queue.cachedItems;
    DateTime? next;
    for (final r in items) {
      final at = r.nextTryAt;
      final consented = r.consent == Consent.manual ||
          (r.consent == Consent.auto && autoSend);
      if (at != null && consented && (next == null || at.isBefore(next))) {
        next = at;
      }
    }
    if (next == null) return;
    final wait = next.difference(_now());
    _timer = Timer(wait.isNegative ? Duration.zero : wait,
        () => _kick(_Trigger.timer));
  }

  /// Tests: stop listeners and timers.
  @visibleForTesting
  void dispose() {
    _timer?.cancel();
    unawaited(_connectivity?.cancel());
    _lifecycle?.dispose();
  }
}
