import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart'
    show TargetPlatform, compute, debugPrint, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/health_data.dart';

/// Round 12 — Health Connect service.
///
/// Standalone, onboarding-ready API with NO screen-specific coupling: both
/// the connections screen and the future onboarding connections step use
/// this same service. State is shared through persisted storage, so a
/// connection made in onboarding is already reflected here (and vice versa).
///
/// - [getStatus]: availability + live granted-permission check.
/// - [isConnected]: true when every required permission is granted.
/// - [requestPermissions]: launches the full Health Connect permission flow;
///   persists the granted set + timestamp on success.
/// - [disconnect]: Dart-side deactivation (clears persisted state; system
///   permissions can only be revoked in Health Connect settings, matching
///   the native app's behavior).
/// - [hasPersistedConnection]: fast storage-only read for first paint.
///
/// Scope: connection + permissions ONLY. No health data is read here.
enum RecentTrackerEvidence { unverified, noData, detected }

class HealthConnectService {
  static const String channelName =
      'com.notel.notel.playground.flutter/health_connect';

  /// Must stay in sync with MainActivity.hcPermissions (Kotlin):
  /// the 14 record-type reads + history. Never includes background access.
  static const Set<String> requiredPermissions = {
    'android.permission.health.READ_HEART_RATE',
    'android.permission.health.READ_SLEEP',
    'android.permission.health.READ_STEPS',
    'android.permission.health.READ_ACTIVE_CALORIES_BURNED',
    'android.permission.health.READ_TOTAL_CALORIES_BURNED',
    'android.permission.health.READ_BASAL_METABOLIC_RATE',
    'android.permission.health.READ_WEIGHT',
    'android.permission.health.READ_HEIGHT',
    'android.permission.health.READ_HEART_RATE_VARIABILITY',
    'android.permission.health.READ_RESPIRATORY_RATE',
    'android.permission.health.READ_OXYGEN_SATURATION',
    'android.permission.health.READ_RESTING_HEART_RATE',
    'android.permission.health.READ_POWER',
    'android.permission.health.READ_BLOOD_PRESSURE',
    'android.permission.health.READ_HEALTH_DATA_HISTORY',
  };

  /// Required permissions the Health Connect permission controller
  /// CANNOT grant, because they are absent from the requestable
  /// array (android/app/src/main/res/values/health_permissions.xml —
  /// the meta-data array the controller honours when deciding what
  /// an app may request; it lists 14 items). READ_HEALTH_DATA_HISTORY
  /// is declared in the manifest and stays in [requiredPermissions]
  /// and in the Kotlin request set (the app asks for history
  /// access), but no grant result can ever contain it — so a
  /// persisted grant set, which [_persist] writes from real grant
  /// results, can never contain it either. (Heart fix F2: the
  /// persisted-connection fallback required ALL of
  /// [requiredPermissions], so it was constant-false on every
  /// install and any unknown availability probe flipped a fully
  /// connected user to the Connect view.) The static consistency
  /// test (T1) fails the day a permission is in [requiredPermissions]
  /// but in neither the requestable array nor this constant.
  static const Set<String> nonRequestablePermissions = {
    'android.permission.health.READ_HEALTH_DATA_HISTORY',
  };

  /// [requiredPermissions] minus [nonRequestablePermissions] — the
  /// set a complete real-world grant actually contains, and the set
  /// persisted-grant checks judge against.
  static final Set<String> requestableRequiredPermissions =
      requiredPermissions.difference(nonRequestablePermissions);

  /// Plain-language label for every required permission (HRV grant
  /// visibility fix): a partial grant must be able to NAME the data
  /// type that is not shared, in words the founder recognizes —
  /// never the raw `android.permission.health.*` string.
  static const Map<String, String> permissionLabels = {
    'android.permission.health.READ_HEART_RATE': 'Heart rate',
    'android.permission.health.READ_SLEEP': 'Sleep',
    'android.permission.health.READ_STEPS': 'Steps',
    'android.permission.health.READ_ACTIVE_CALORIES_BURNED':
        'Active calories burned',
    'android.permission.health.READ_TOTAL_CALORIES_BURNED':
        'Total calories burned',
    'android.permission.health.READ_BASAL_METABOLIC_RATE':
        'Basal metabolic rate',
    'android.permission.health.READ_WEIGHT': 'Weight',
    'android.permission.health.READ_HEIGHT': 'Height',
    'android.permission.health.READ_HEART_RATE_VARIABILITY':
        'Heart rate variability',
    'android.permission.health.READ_RESPIRATORY_RATE': 'Respiratory rate',
    'android.permission.health.READ_OXYGEN_SATURATION': 'Oxygen saturation',
    'android.permission.health.READ_RESTING_HEART_RATE':
        'Resting heart rate',
    'android.permission.health.READ_POWER': 'Power',
    'android.permission.health.READ_BLOOD_PRESSURE': 'Blood pressure',
    'android.permission.health.READ_HEALTH_DATA_HISTORY':
        'Health data history',
  };

  /// The plain-language label for one permission; an unrecognized
  /// permission falls back to its raw name (visible, never silent).
  static String permissionLabel(String permission) =>
      permissionLabels[permission] ?? permission;

  /// The required permissions NOT in [granted] — the missing set
  /// behind a `partiallyConnected` status.
  static Set<String> missingPermissions(Set<String> granted) =>
      requiredPermissions.difference(granted);

  /// The missing permissions' plain-language labels, in
  /// [requiredPermissions] order (deterministic for display).
  static List<String> missingPermissionLabels(Set<String> granted) => [
        for (final p in requiredPermissions)
          if (!granted.contains(p)) permissionLabel(p),
      ];

  /// The partial-grant copy for the Connected Apps / Data
  /// Connections surfaces (HRV grant visibility fix), following
  /// the [staleGrantMessage] pattern: plain language naming what
  /// is missing and the exact remedy, no codes. One shared builder
  /// so every surface words it identically.
  static String missingPermissionsMessage(List<String> labels) {
    final names = labels.join(', ');
    return 'Some health data is not shared: $names. To fix it, '
        'open Health Connect, tap App permissions, tap Tabs, '
        'and turn on $names.';
  }

  static const String _kGrantedKey = 'hc_granted_permissions';
  static const String _kConnectedAtKey = 'hc_connected_at';

  /// iOS only (HealthKit chunks 5/6): the persisted record that a
  /// read-only authorization request has been made. HealthKit does
  /// not disclose read grants or denials, so "requested" is a fact
  /// Tabs itself must remember — it is one of the three facts the
  /// honest iOS availability model derives from (see
  /// [probeIosAvailability]). Written ONLY by the iOS branch of
  /// [requestPermissions], after the system authorization sheet
  /// completes without error. Never written on Android.
  static const String _kIosRequestedKey = 'hk_authorization_requested';
  static const String _kIosRequestedAtKey = 'hk_authorization_requested_at';

  /// Native allows up to 5 minutes in the HC UI; Dart gives up just before
  /// so it can cancel the native pending request and stay retryable.
  static const Duration requestTimeout = Duration(minutes: 4, seconds: 30);

  /// HC read hardening — the bound bridge reads are wrapped with
  /// (founder defect #3: the HR read had no timeout anywhere and
  /// wedged the Heart screen's "Updating sync data..." strip
  /// forever). Callers may still wrap with this duration (the Heart
  /// screen does, and surfaces READ_TIMEOUT on expiry).
  ///
  /// Heart store-first fix (Nov 24, 2026): [readHeartRateSamples]
  /// now ALSO carries this bound inside the service (see
  /// [_readTimeout]), because Home's vitals load called it with no
  /// caller-side bound at all and a starved bridge wedged that read
  /// forever. Subclass fakes override the method and are unaffected;
  /// the bound is injectable via the constructor's
  /// `readTimeoutOverride` so a wedged-read test does not wait the
  /// production 30 s — the same pattern as the probe bound.
  static const Duration readTimeout = Duration(seconds: 30);

  /// Error code thrown when Health Connect reports every required
  /// permission granted but a real read probe is blocked with a
  /// SecurityException — the stale/wedged grant state seen after an
  /// app update or reinstall, where the package previously belonged
  /// to another build. Grants report OK; reads throw.
  static const String staleGrantCode = 'STALE_GRANT';

  /// Plain-language recovery directions for [staleGrantCode]. No
  /// stack traces, no exception text — Juno-reviewed wording: it
  /// tells the user exactly how to clear the stale grant. The app
  /// never revokes access or opens settings on the user's behalf;
  /// removing the app inside Health Connect is the user's tap.
  static const String staleGrantMessage =
      'Tabs is disconnected from Health Connect. Health Connect lists '
      'Tabs as having permission, but a test read was blocked. This '
      'sometimes happens after an app update or reinstall. To fix it, '
      'open Health Connect, tap App permissions, tap Tabs, then tap '
      'Remove access. Return here and connect again.';

  final MethodChannel _channel;
  final SecureStore _store;

  /// Probe bound for this instance — [readTimeout] in production;
  /// tests inject a short override so a wedged-probe test does not
  /// wait 30 real seconds. Only the probe is timed inside the
  /// service (Vera F1); data reads are bounded by their callers.
  final Duration _probeTimeout;

  /// Bound for [readHeartRateSamples] inside the service (Heart
  /// store-first fix) — [readTimeout] in production; tests inject a
  /// short override so a wedged-read test does not wait 30 s.
  final Duration _readTimeout;

  HealthConnectService(
      {MethodChannel? channel,
      SecureStore? store,
      Duration? probeTimeoutOverride,
      Duration? readTimeoutOverride,
      bool? isIOSOverride})
      : _channel = channel ?? const MethodChannel(channelName),
        _store = store ?? const FlutterSecureStore(),
        _probeTimeout = probeTimeoutOverride ?? readTimeout,
        _readTimeout = readTimeoutOverride ?? readTimeout,
        _isIOS = isIOSOverride ??
            defaultTargetPlatform == TargetPlatform.iOS;

  final bool _isIOS;

  /// The platform gate for every HealthKit (iOS) path in this
  /// service and its consumers (chunks 4–6). True ONLY on iOS:
  /// every other platform — Android, and the Linux/macOS hosts the
  /// test suite runs on — takes the Android Health Connect paths
  /// exactly as before, so Android behavior is unchanged by
  /// construction. Tests inject the constructor's `isIOSOverride`
  /// to drive the iOS paths on a non-iOS host.
  bool get isIOS => _isIOS;

  /// The exact Home record methods exist only on the native Android bridge.
  /// Flutter's target platform can be themed or simulated; it doesn't
  /// guarantee that the Android channel is present on this host.
  bool get supportsExactHomeHealth => !_isIOS && !kIsWeb && Platform.isAndroid;

  /// Only the app lifecycle owner installs a callback. Ordinary service
  /// instances share this channel and must leave its handler alone.
  set onBackgroundHealthUpdate(void Function(Map<String, dynamic>)? callback) {
    if (!_isIOS) return;
    _channel.setMethodCallHandler(callback == null ? null : (call) async {
      if (call.method != 'onBackgroundHealthUpdate') return null;
      try {
        final payload = Map<String, dynamic>.from(call.arguments as Map);
        final count = payload['newSampleCount'];
        final latest = payload['latestEndMs'];
        if (payload['type'] is String &&
            count is int &&
            count >= 0 &&
            payload.containsKey('latestEndMs') &&
            (latest == null || latest is int)) {
          callback(payload);
        }
      } catch (_) {
        // Native wakes are best-effort. Drop malformed events and
        // isolate callback failures from the channel.
      }
      return null;
    });
  }

  Future<Map<String, dynamic>?> startBackgroundDelivery() =>
      _invokeIosBackgroundMethod('startBackgroundDelivery');

  Future<Map<String, dynamic>?> stopBackgroundDelivery() =>
      _invokeIosBackgroundMethod('stopBackgroundDelivery');

  /// Reports the app's persisted request, since HealthKit exposes no
  /// system enablement query.
  Future<Map<String, dynamic>?> getBackgroundDeliveryStatus() =>
      _invokeIosBackgroundMethod('getBackgroundDeliveryStatus');

  /// Only limited-history types have dates. An omitted type may have
  /// full or denied access, and pre-window data is unknown.
  Future<Map<String, dynamic>?> getEarliestAuthorizedSampleDate() =>
      _invokeIosBackgroundMethod('getEarliestAuthorizedSampleDate');

  Future<Map<String, dynamic>?> _invokeIosBackgroundMethod(String method) async {
    if (!_isIOS) return null;
    try {
      return await _channel.invokeMapMethod<String, dynamic>(method)
          .timeout(_probeTimeout);
    } on PlatformException catch (e) {
      _notePlatformError(e);
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
    } on TimeoutException {
      _noteReadError('READ_TIMEOUT');
    } catch (_) {
      _noteReadError('UNEXPECTED');
    }
    return null;
  }

  /// True when Health Connect is installed and available on this device.
  Future<bool> isAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ??
          false;
    } on PlatformException catch (e) {
      throw HealthConnectException(e.code, e.message ?? 'Availability check failed.');
    } on MissingPluginException {
      throw const HealthConnectException(
          'NO_CHANNEL', 'Health Connect bridge is not available.');
    }
  }

  /// Android foreground and WorkManager engines serialize workout sync
  /// independently of the larger Health History capture claim.
  Future<bool> withWorkoutRefreshClaim(Future<bool> Function() run) async {
    final lease = await _channel.invokeMethod<int>('acquireWorkoutRefreshClaim');
    if (lease == null) return false;
    try {
      return await run();
    } finally {
      await _channel.invokeMethod<void>('releaseWorkoutRefreshClaim', lease);
    }
  }

  /// A Runs-only prompt; never changes the required Health Connect grant set.
  Future<void> requestWorkoutPermissions() async {
    await _channel.invokeMethod<List>('requestWorkoutPermissions').timeout(
      const Duration(minutes: 4),
    );
  }

  /// A foreground, per-workout Health Connect consent flow. Coordinate pairs
  /// never pass through storage or upload APIs.
  Future<List<List<double>>?> readExerciseRoute(String recordId) async {
    final raw = await _channel.invokeMethod<List>('readExerciseRoute', {
      'recordId': recordId,
    }).timeout(const Duration(minutes: 4));
    if (raw == null || raw.length > 512) return null;
    final points = <List<double>>[];
    for (final pair in raw) {
      if (pair is! List || pair.length != 2) continue;
      final lat = pair[0], lon = pair[1];
      if (lat is! num || lon is! num ||
          !lat.isFinite || !lon.isFinite ||
          lat.abs() > 90 || lon.abs() > 180) {
        continue;
      }
      points.add(List.unmodifiable([lat.toDouble(), lon.toDouble()]));
    }
    return points.length < 2 ? null : List.unmodifiable(points);
  }

  /// The permissions currently granted to this app (empty when HC is
  /// unavailable or nothing was granted).
  Future<Set<String>> getGrantedPermissions() async {
    try {
      final granted = await _channel
          .invokeMethod<List>('getGrantedPermissions')
          ;
      return (granted ?? []).map((e) => e.toString()).toSet();
    } on PlatformException catch (e) {
      throw HealthConnectException(e.code, e.message ?? 'Could not read granted permissions.');
    } on MissingPluginException {
      throw const HealthConnectException(
          'NO_CHANNEL', 'Health Connect bridge is not available.');
    }
  }

  /// The background-read permission (founder amendment #2, Oct 20,
  /// 2026). DECLARED in the manifest so Health Connect can grant it,
  /// but NEVER part of [requiredPermissions] and never in the
  /// runtime request set: it is a Dart-side gate, granted by the
  /// user inside Health Connect settings (app permissions →
  /// additional access). Background scoring checks it via
  /// [hasBackgroundAccess] and stays silently off without it.
  static const String backgroundPermission =
      'android.permission.health.READ_HEALTH_DATA_IN_BACKGROUND';

  /// Whether the background-read grant is present in the live
  /// granted set. Throws [HealthConnectException] when the bridge
  /// read fails — background callers treat a failure as "unknown",
  /// never as granted.
  Future<bool> hasBackgroundAccess() async =>
      (await getGrantedPermissions()).contains(backgroundPermission);

  /// Report Reliability Phase 2 (§2) — the unified availability
  /// snapshot. NEVER throws and NEVER persists anything: every
  /// bridge failure is captured in the snapshot ([HcAvailability]
  /// .bridgeErrorCode, with the grant layer UNKNOWN) instead of
  /// propagating. A KNOWN state — including the stale/wedged
  /// state, which arrives as DATA ([HcAvailability.staleWedged]),
  /// not as an exception or a special case — is authoritative and
  /// is never overridden by the persisted flag; the persisted flag
  /// rides along as a first-paint hint only.
  ///
  /// The grant layer is read through [getMissingPermissions] (the
  /// live granted set's complement), so the granted set in the
  /// snapshot is `required − missing` — the same bridge read the
  /// legacy status path always made.
  Future<HcAvailability> probeAvailability() =>
      _probeAvailability(readPersisted: true);

  /// HC Grant Hardening — the same snapshot WITHOUT the
  /// persisted-flag storage read, for consumers that gate reads
  /// per type and never read the snapshot's persisted flag (the
  /// BP / Sleep / Key Metrics / Coach read gates): a slow or
  /// absent storage layer can never stall their grant verdict
  /// behind it. The snapshot's `persistedConnected` is false;
  /// every other field is the probe's.
  Future<HcAvailability> probeGrantState() =>
      _probeAvailability(readPersisted: false);

  /// Whether a HealthKit read-only authorization request has been
  /// made on this device (iOS only — see [_kIosRequestedKey]).
  /// Storage-only; false on any read failure (a storage failure is
  /// not evidence a request happened).
  Future<bool> iosAuthorizationRequested() async {
    try {
      final raw = await _store.read(_kIosRequestedKey);
      return raw != null && raw.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Chunk 5 — the honest iOS availability snapshot (design
  /// 2026-11-11 §1c/§4; Juno's signed copy in
  /// `build-apple-readiness/juno/ios-availability-copy.md`).
  ///
  /// HealthKit deliberately does not disclose read-permission
  /// denial: a denied type simply returns no data, indistinguishable
  /// from no data existing. The snapshot therefore derives from
  /// three SEPARATE facts and nothing else:
  /// - `HKHealthStore.isHealthDataAvailable()` (via [isAvailable]);
  /// - authorization requested (persisted by Tabs at request time,
  ///   [iosAuthorizationRequested]);
  /// - per-type has-data evidence from REAL reads
  ///   ([_iosHasDataEvidence]).
  ///
  /// Four states: unavailable / notYetRequested / noDataYet /
  /// connected. "Connected" is earned ONLY by requested AND a real
  /// read actually returning data — never from an authorization
  /// status (HealthKit's `authorizationStatus` is never consulted;
  /// it cannot speak for read types anyway). NEVER throws: a bridge
  /// failure before availability is answered maps to unavailable
  /// (HealthKit cannot be used on this device through this build),
  /// and every evidence read fails closed to "no evidence".
  Future<IosHealthAvailability> probeIosAvailability() async {
    bool available;
    try {
      available = await isAvailable();
    } catch (_) {
      available = false;
    }
    if (!available) {
      return const IosHealthAvailability(
        state: IosHealthAvailabilityState.unavailable,
        requested: false,
        hasData: false,
      );
    }
    final requested = await iosAuthorizationRequested();
    if (!requested) {
      return const IosHealthAvailability(
        state: IosHealthAvailabilityState.notYetRequested,
        requested: false,
        hasData: false,
      );
    }
    final hasData = await _iosHasDataEvidence();
    return IosHealthAvailability(
      state: hasData
          ? IosHealthAvailabilityState.connected
          : IosHealthAvailabilityState.noDataYet,
      requested: true,
      hasData: hasData,
    );
  }

  /// Grant-status-only iOS availability (onboarding reorder fix,
  /// Vera F1 / Juno condition 2): derives ONLY from availability
  /// and the persisted authorization-requested fact — it NEVER
  /// runs the data-evidence reads ([_iosHasDataEvidence]:
  /// readSteps / readHeartRateSamples / readRestingHeartRate /
  /// readHrvSdnnSamples / readSleepMinutes). For the pre-account
  /// connections step, where no health-data read may run before
  /// an account exists. A requested authorization therefore maps
  /// to [IosHealthAvailabilityState.noDataYet] with hasData false:
  /// "connected" is earned only by a real read returning data,
  /// and that read is deferred to post-account. Post-account
  /// callers keep using [probeIosAvailability] unchanged.
  Future<IosHealthAvailability> probeIosAvailabilityGrantOnly() async {
    bool available;
    try {
      available = await isAvailable();
    } catch (_) {
      available = false;
    }
    if (!available) {
      return const IosHealthAvailability(
        state: IosHealthAvailabilityState.unavailable,
        requested: false,
        hasData: false,
      );
    }
    final requested = await iosAuthorizationRequested();
    if (!requested) {
      return const IosHealthAvailability(
        state: IosHealthAvailabilityState.notYetRequested,
        requested: false,
        hasData: false,
      );
    }
    return const IosHealthAvailability(
      state: IosHealthAvailabilityState.noDataYet,
      requested: true,
      hasData: false,
    );
  }

  /// The has-data evidence for [probeIosAvailability]: at least one
  /// real read actually returning data. Steps for today is the
  /// primary probe (the analogue of the Android Steps probe);
  /// heart-rate samples, resting HR, recent SDNN samples, and
  /// today's sleep are checked too, because a type the user did
  /// not share must not condemn the types they did (per-permission
  /// isolation, team LESSONS Nov 20, 2026). Every read fails
  /// closed — an error is "no evidence from this read", never a
  /// verdict.
  Future<bool> _iosHasDataEvidence() async {
    final today = _localDateStr(DateTime.now());
    final steps = await readSteps(today);
    if (steps != null && steps > 0) return true;
    final hrSamples = await readHeartRateSamples(today);
    if (hrSamples.isNotEmpty) return true;
    final resting = await readRestingHeartRate(today);
    if (resting != null) return true;
    final sdnn = await readHrvSdnnSamples(30);
    if (sdnn.isNotEmpty) return true;
    final sleep = await readSleepMinutes(today);
    if (sleep != null && sleep > 0) return true;
    return false;
  }

  static String _localDateStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// The probe core. [readPersisted] controls only the
  /// first-paint hint: [getStatus] runs the same probe WITHOUT
  /// the storage read, because its legacy contract is exactly the
  /// bridge-call sequence it has always made (availability,
  /// grants, steps probe) — an extra awaited storage read on
  /// that path is an observable behavior change for its
  /// un-migrated consumers.
  ///
  /// [stopOnAvailabilityError] is [getStatus]'s half of the same
  /// legacy contract (Vera Item 3): base `getStatus()` called
  /// `isAvailable()` FIRST and propagated its throw, so the grant
  /// layer was never consulted on an availability failure. The
  /// public probe passes false and keeps reading the grant layer
  /// for its snapshot; [getStatus] passes true and rethrows the
  /// recorded availability failure from the short-circuited
  /// snapshot before any grant-derived return or persist.
  Future<HcAvailability> _probeAvailability(
      {required bool readPersisted,
      bool stopOnAvailabilityError = false}) async {
    var persisted = false;
    if (readPersisted) {
      try {
        persisted = await hasPersistedConnection();
      } catch (_) {
        // A storage failure is not availability evidence.
        persisted = false;
      }
    }
    String? bridgeErrorCode;
    HealthConnectException? availabilityError;
    HealthConnectException? grantError;
    bool? available;
    try {
      available = await isAvailable();
    } catch (e) {
      availabilityError = e is HealthConnectException
          ? e
          : HealthConnectException('UNKNOWN', e.toString());
      bridgeErrorCode = availabilityError.code;
      available = null;
    }
    if (available == false) {
      return HcAvailability(
        serviceAvailable: false,
        grantedPermissions: null,
        bridgeErrorCode: bridgeErrorCode,
        availabilityError: availabilityError,
        grantError: grantError,
        stepsProbe: null,
        persistedConnected: persisted,
      );
    }
    if (available == null && stopOnAvailabilityError) {
      // Availability errored and the caller is getStatus():
      // short-circuit with the failure recorded — the grant
      // layer stays unread, exactly as base's throw left it.
      return HcAvailability(
        serviceAvailable: false,
        grantedPermissions: null,
        bridgeErrorCode: bridgeErrorCode,
        availabilityError: availabilityError,
        grantError: grantError,
        stepsProbe: null,
        persistedConnected: persisted,
      );
    }
    Set<String>? granted;
    try {
      final missing = await getMissingPermissions();
      granted = requiredPermissions.difference(missing);
    } catch (e) {
      grantError = e is HealthConnectException
          ? e
          : HealthConnectException('UNKNOWN', e.toString());
      bridgeErrorCode ??= grantError.code;
      granted = null;
    }
    // The Steps read probe runs whenever READ_STEPS itself is
    // granted (HC Grant Hardening §3.2): it is the stale/wedged
    // evidence for the Steps type. The legacy rule ran it ONLY on
    // a full grant, so a wedged Steps grant inside a partial grant
    // was invisible; now any grant containing Steps is probed. The
    // legacy [HealthConnectService.getStatus] contract is
    // unaffected: its stale throw keys on [HcAvailability
    // .staleWedged], which still requires a FULL grant — a partial
    // grant's probe outcome lands in the snapshot as data
    // ([HcAvailability.wedgedPermissions]) and never throws.
    HcReadProbeOutcome? stepsProbe;
    if (granted != null &&
        granted.contains('android.permission.health.READ_STEPS')) {
      stepsProbe = await probeReadAccess();
    }
    return HcAvailability(
      serviceAvailable: available ?? false,
      grantedPermissions: granted,
      bridgeErrorCode: bridgeErrorCode,
      availabilityError: availabilityError,
      grantError: grantError,
      stepsProbe: stepsProbe,
      persistedConnected: persisted,
    );
  }

  /// Live status: availability + granted-set check. Persists the granted
  /// set when everything required is granted.
  ///
  /// Phase 2: re-implemented OVER [probeAvailability] with the
  /// EXACT legacy contract preserved for un-migrated consumers
  /// (onboarding, background): a bridge failure propagates
  /// EXACTLY as the legacy direct calls threw it — the recorded
  /// availability failure first (code AND native message, before
  /// any grant-derived return or persist; the grant layer is not
  /// even read, per [stopOnAvailabilityError]), then the recorded
  /// grant failure (again code AND native message, nothing
  /// persisted); a stale/wedged full grant throws
  /// [staleGrantCode] and persists NOTHING (Juno J3); a full
  /// healthy grant persists the granted set before returning
  /// [HealthConnectStatus.connected].
  Future<HealthConnectStatus> getStatus() async {
    final snapshot = await _probeAvailability(
        readPersisted: false, stopOnAvailabilityError: true);
    // Vera Item 3 parity: base getStatus() threw the isAvailable()
    // failure before touching the grant layer, and the
    // getGrantedPermissions() failure in place of any status.
    // The probe recorded both failures verbatim (the actual
    // HealthConnectException each bridge call threw); rethrow
    // them in base's order, before deriving or persisting
    // anything.
    final availabilityError = snapshot.availabilityError;
    if (availabilityError != null) throw availabilityError;
    final grantError = snapshot.grantError;
    if (grantError != null) throw grantError;
    final status = snapshot.status;
    if (status == null) {
      throw HealthConnectException(
          snapshot.bridgeErrorCode ?? 'NO_CHANNEL',
          'Health Connect status check failed.');
    }
    if (snapshot.staleWedged) {
      throw const HealthConnectException(
          staleGrantCode, staleGrantMessage);
    }
    if (status == HealthConnectStatus.connected) {
      await _persist(snapshot.grantedPermissions!);
    }
    return status;
  }

  /// Grant-status-only status (onboarding reorder fix, Vera F1 /
  /// Juno condition 2): availability + the live granted-permission
  /// set ONLY — it NEVER runs [probeReadAccess] (the StepsRecord
  /// probe read inside [_probeAvailability]) and never reads any
  /// health data. For the pre-account connections step, where no
  /// health-data read may run before an account exists; Juno
  /// allows pre-account only the disclosure dialog, the OS
  /// permission UI, and grant-status read-back — this method is
  /// exactly that read-back. It does not persist and does not
  /// detect the stale/wedged grant (that verdict needs the probe
  /// read, deferred to post-account). Post-account callers keep
  /// using [getStatus] unchanged. Throws [HealthConnectException]
  /// exactly as the underlying availability / grant reads throw.
  Future<HealthConnectStatus> getGrantStatusOnly() async {
    final available = await isAvailable();
    if (!available) return HealthConnectStatus.unavailable;
    final granted = await getGrantedPermissions();
    if (granted.isEmpty) return HealthConnectStatus.notConnected;
    if (granted.containsAll(requiredPermissions)) {
      return HealthConnectStatus.connected;
    }
    return HealthConnectStatus.partiallyConnected;
  }

  /// The required permissions not currently granted (live bridge
  /// read, like [getGrantedPermissions]). Empty when fully granted.
  /// Throws [HealthConnectException] when the bridge read fails —
  /// callers surface it visibly, never swallow it.
  Future<Set<String>> getMissingPermissions() async =>
      missingPermissions(await getGrantedPermissions());

  /// Plain-language labels for [getMissingPermissions] — the names
  /// a partial-grant message shows.
  Future<List<String>> getMissingPermissionLabels() async =>
      missingPermissionLabels(await getGrantedPermissions());

  /// True when every required permission is currently granted.
  Future<bool> isConnected() async =>
      await getStatus() == HealthConnectStatus.connected;

  /// Fast storage-only read — for first paint before the live check lands.
  /// Shared with onboarding: a connection persisted there reads true here.
  ///
  /// Heart fix F2: judged against [requestableRequiredPermissions],
  /// not [requiredPermissions] — the persisted set is written from
  /// real grant results and can never contain a non-requestable
  /// permission (see [nonRequestablePermissions]), so the old check
  /// was constant-false. An empty/absent persisted set still reads
  /// false: genuinely-unconnected installs are unchanged.
  Future<bool> hasPersistedConnection() async {
    final raw = await _store.read(_kGrantedKey);
    if (raw == null || raw.isEmpty) return false;
    final persisted = raw.split(',').toSet();
    return persisted.containsAll(requestableRequiredPermissions);
  }

  /// Launches the Health Connect permission UI. Returns the granted set
  /// (possibly partial or empty if the user declined). Throws
  /// [HealthConnectException] with a visible code on failure/timeout.
  /// Safe to call from the connections screen OR onboarding — no UI coupling.
  ///
  /// On iOS this is the SAME surface with a different, honest
  /// contract (chunk 6, [_requestIosAuthorization]): the read-only
  /// HealthKit authorization sheet runs in context, and the return
  /// is the empty set — HealthKit discloses no grant list, so there
  /// is nothing truthful to return; the availability model
  /// ([probeIosAvailability]) carries the truth instead.
  Future<Set<String>> requestPermissions() =>
      _requestPermissionsImpl(skipProbe: false);

  /// Grant-status-only permission request (onboarding reorder
  /// fix, Vera F1 / Juno condition 2): identical to
  /// [requestPermissions] — disclosure / OS permission UI and
  /// grant-status read-back are the pre-account-allowed acts —
  /// EXCEPT the post-grant [probeReadAccess] real-read probe is
  /// skipped, so no health-data read runs pre-account. The
  /// granted set is still persisted exactly as the normal path
  /// persists it. On iOS this is the same authorization request
  /// (that path never read data). Post-account callers keep
  /// using [requestPermissions] unchanged.
  Future<Set<String>> requestPermissionsGrantOnly() =>
      _requestPermissionsImpl(skipProbe: true);

  /// Bounded best-effort cancel of a wedged native permission
  /// request (Heart fix F3): the cancel is housekeeping so a retry
  /// is never wedged by a stale pending request — it must never
  /// itself become the hang, so it carries a short bound and every
  /// failure is swallowed (the caller throws REQUEST_TIMEOUT
  /// regardless of how the cancel lands).
  Future<void> _cancelRequestBounded() async {
    try {
      await _channel
          .invokeMethod('cancelRequest')
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  Future<Set<String>> _requestPermissionsImpl(
      {required bool skipProbe}) async {
    if (isIOS) return _requestIosAuthorization();
    try {
      final granted = await _channel
          .invokeMethod<List>('requestPermissions')
          .timeout(requestTimeout);
      final set = (granted ?? []).map((e) => e.toString()).toSet();
      if (!skipProbe && set.containsAll(requiredPermissions)) {
        // Grant-state probe: grants reporting OK is not proof reads
        // work (stale grant after update/reinstall — reads throw
        // SecurityException while the grant list looks complete).
        // Verify with one lightweight REAL read before persisting
        // the connection, so a blocked grant is never stored as a
        // healthy "connected" state.
        final probe = await probeReadAccess();
        if (probe == HcReadProbeOutcome.securityFailure) {
          throw const HealthConnectException(
              staleGrantCode, staleGrantMessage);
        }
      }
      await _persist(set);
      return set;
    } on TimeoutException {
      // Keep native + Dart in sync so a retry is never wedged.
      await _cancelRequestBounded();
      throw const HealthConnectException('REQUEST_TIMEOUT',
          'The permission request timed out. Please try again.');
    } on PlatformException catch (e) {
      throw HealthConnectException(
          e.code, e.message ?? 'Permission request failed.');
    } on MissingPluginException {
      throw const HealthConnectException(
          'NO_CHANNEL', 'Health Connect bridge is not available.');
    }
  }

  /// Chunk 6 — the iOS authorization request: the Swift bridge runs
  /// `HKHealthStore.requestAuthorization(toShare: [], read:
  /// healthReadTypes)` — read-only, in context, no write types ever
  /// (the app ships no `NSHealthUpdateUsageDescription`). The
  /// channel answers a Bool (the HealthKit completion's success
  /// flag); there is deliberately NO granted-permission list in the
  /// reply, because HealthKit never discloses one.
  ///
  /// On success the REQUEST itself is persisted
  /// ([_kIosRequestedKey]) — that fact, plus later real-read
  /// evidence, is what the availability model derives from — and
  /// the empty set is returned (see [requestPermissions]).
  ///
  /// Timeout discipline mirrors the Android path exactly (the
  /// team's stuck-request lesson): the call is bounded by
  /// [requestTimeout], expiry attempts `cancelRequest` (a no-op on
  /// iOS — HealthKit has no cancellation API — whose failure is
  /// swallowed) and throws REQUEST_TIMEOUT, so a request that never
  /// returns can never wedge a later one.
  Future<Set<String>> _requestIosAuthorization() async {
    try {
      final ok = await _channel
          .invokeMethod<bool>('requestPermissions')
          .timeout(requestTimeout);
      if (ok != true) {
        throw const HealthConnectException('AUTHORIZATION_FAILED',
            'Apple Health authorization did not complete.');
      }
      await _store.write(_kIosRequestedKey, '1');
      await _store.write(_kIosRequestedAtKey,
          DateTime.now().toUtc().toIso8601String());
      return const <String>{};
    } on TimeoutException {
      // Keep native + Dart in sync so a retry is never wedged.
      await _cancelRequestBounded();
      throw const HealthConnectException('REQUEST_TIMEOUT',
          'The permission request timed out. Please try again.');
    } on PlatformException catch (e) {
      throw HealthConnectException(
          e.code, e.message ?? 'Permission request failed.');
    } on MissingPluginException {
      throw const HealthConnectException(
          'NO_CHANNEL', 'Health bridge is not available.');
    }
  }

  /// Details of the most recent probe failure (exception class only — never health values), for diagnostics.
  String? lastProbeErrorDetails;

  /// Lightweight REAL read probe over the bridge (Kotlin
  /// `probeReadAccess`: one tiny record-path StepsRecord read, first
  /// page only, results discarded). Distinguishes a working
  /// connection from a stale grant: when Health Connect reports
  /// every permission granted but the probe is blocked with a
  /// SecurityException, the grant is wedged and only removing +
  /// re-granting the app inside Health Connect settings clears it.
  /// A successful probe means THIS record read worked — it is not
  /// proof every read works.
  ///
  /// NEVER throws — an unexpected probe failure is a soft [failed]
  /// outcome, not a blocked connection.
  Future<HcReadProbeOutcome> probeReadAccess() async {
    try {
      // Internally timeout-bounded (Vera F1): every caller
      // (requestPermissions, getStatus) inherits the bound, so a
      // wedged probe can never wedge the permission flow. Expiry is
      // a SOFT timedOut — never a stale-grant verdict.
      await _channel
          .invokeMethod<bool>('probeReadAccess')
          .timeout(_probeTimeout);
      lastProbeErrorDetails = null;
      return HcReadProbeOutcome.ok;
    } on TimeoutException {
      lastProbeErrorDetails = 'Probe read timed out.';
      return HcReadProbeOutcome.timedOut;
    } on PlatformException catch (e) {
      final details = _detailsOf(e);
      lastProbeErrorDetails = details ?? e.code;
      return (details != null && details.contains('SecurityException'))
          ? HcReadProbeOutcome.securityFailure
          : HcReadProbeOutcome.failed;
    } catch (_) {
      // MissingPluginException and anything unexpected: the probe
      // could not run — never a stale-grant verdict on its own.
      lastProbeErrorDetails = 'Probe read could not run.';
      return HcReadProbeOutcome.failed;
    }
  }

  /// Checks a recent window for readable data attributable to [sourceKey].
  /// Call only in the signed-in, consented connection screen. This check
  /// does not request access, persist values, or imply complete sync.
  Future<RecentTrackerEvidence> readRecentTrackerEvidence(
    String sourceKey,
  ) async {
    if (!const {'phone', 'oura', 'googleHealth', 'garmin', 'galaxy', 'withings'}
        .contains(sourceKey)) {
      return RecentTrackerEvidence.unverified;
    }
    try {
      final status = await _channel
          .invokeMethod<String>('readRecentTrackerEvidence', {
            'source': sourceKey,
          })
          .timeout(_probeTimeout);
      return switch (status) {
        'detected' => RecentTrackerEvidence.detected,
        'noData' => RecentTrackerEvidence.noData,
        _ => RecentTrackerEvidence.unverified,
      };
    } catch (_) {
      return RecentTrackerEvidence.unverified;
    }
  }

  /// Dad's field reports package (Dec 6, 2026) — ship marker for
  /// the repair-verdict probe below. Consumed on the live path:
  /// [coreWedgeProbeMarker] is read by [probeCoreWedgePermissions]
  /// on every verdict run.
  static const String dadFieldReportsMarker = 'dad_field_reports_v1';

  /// The marker-dependent value the verdict probe consumes (see
  /// [dadFieldReportsMarker]).
  String get coreWedgeProbeMarker => dadFieldReportsMarker;

  /// The repair-verdict probe (Dad's field reports, Dec 6, 2026):
  /// the set of CORE permissions whose data type is full-granted
  /// AND whose tiny real read just failed with a SecurityException
  /// — the same evidence the Home/Heart wedge derivations convict
  /// on (`TodayVitals.coreReadWedged`, the Heart read path).
  ///
  /// Why this exists: the repair flow's verdict was previously
  /// taken from the Steps probe alone ([probeReadAccess] via the
  /// availability snapshot), but Steps is not one of the vitals
  /// core reads that raises the repair card. A grant stale for
  /// heart rate (or sleep, or calories) with a healthy Steps read
  /// certified a "cleared" repair that the host's reload
  /// immediately contradicted — the card came straight back, which
  /// is exactly what the field report described. The verdict now
  /// measures the reads that raised the card:
  ///
  /// - heart rate: a one-hour outcome read (bounded, tiny next to
  ///   a day read) judged by its OWN outcome object;
  /// - sleep and calories: the value reads, run one at a time with
  ///   the shared error slots reset first, so each read's
  ///   SecurityException evidence is attributable to it alone (the
  ///   repository's attribution discipline);
  /// - steps: the existing probe read.
  ///
  /// A type is attempted only when its grant is full; when the
  /// grant layer is unknown, every type is attempted (the
  /// `hcShouldAttemptRead` unknown⇒attempt rule). A type whose
  /// read fails any other way is NOT wedge evidence. Never throws.
  Future<Set<String>> probeCoreWedgePermissions() async {
    final wedged = <String>{};
    try {
      Set<String>? granted;
      try {
        granted = (await probeAvailability()).grantedPermissions;
      } catch (_) {
        granted = null;
      }
      bool grantedOrUnknown(String permission) =>
          granted == null || granted.contains(permission);
      final today = _localDateStr(DateTime.now());

      if (grantedOrUnknown('android.permission.health.READ_STEPS')) {
        if (await probeReadAccess() ==
            HcReadProbeOutcome.securityFailure) {
          wedged.add('android.permission.health.READ_STEPS');
        }
      }
      if (grantedOrUnknown('android.permission.health.READ_HEART_RATE')) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final outcome = await readHrSamplesRangeWithOutcome(
            startMs: nowMs - 3600000, endMs: nowMs);
        if (outcome.failedWithSecurityException) {
          wedged.add('android.permission.health.READ_HEART_RATE');
        }
      }
      if (grantedOrUnknown('android.permission.health.READ_SLEEP')) {
        lastReadErrorCode = null;
        lastReadErrorDetails = null;
        // Bounded like every probe leg: the value reads carry no
        // bound of their own, and a verdict probe behind a user
        // tap must never hang on a dead channel — expiry is a
        // soft no-evidence outcome, never a wedge verdict.
        await readSleepMinutes(today)
            .timeout(_probeTimeout, onTimeout: () => null);
        if (lastReadErrorDetails?.contains('SecurityException') ??
            false) {
          wedged.add('android.permission.health.READ_SLEEP');
        }
      }
      if (grantedOrUnknown(
              'android.permission.health.READ_ACTIVE_CALORIES_BURNED') ||
          grantedOrUnknown(
              'android.permission.health.READ_TOTAL_CALORIES_BURNED')) {
        lastReadErrorCode = null;
        lastReadErrorDetails = null;
        await readActiveCalories(today)
            .timeout(_probeTimeout, onTimeout: () => null);
        if (lastReadErrorDetails?.contains('SecurityException') ??
            false) {
          // The read is a pair (active ?: total); either leg can
          // be the wedged one, so the pair is reported together —
          // the verdict consumes only non-emptiness.
          wedged.add('android.permission.health.READ_ACTIVE_CALORIES_BURNED');
          wedged.add('android.permission.health.READ_TOTAL_CALORIES_BURNED');
        }
      }
    } catch (_) {
      // A probe that cannot run reports the evidence it gathered;
      // it never manufactures a wedge and never throws into the
      // repair flow.
    }
    debugPrint('core wedge probe [$coreWedgeProbeMarker]: '
        '${wedged.length} core type(s) wedged');
    return wedged;
  }

  /// Dart-side deactivation: clears persisted state. System permissions can
  /// only be revoked in Health Connect settings (same as the native app).
  ///
  /// HC connection-honesty package: no in-app control calls this any
  /// more — the Connections sheet's "Deactivate in Tabs" control was
  /// removed (Juno ruling #8) because clearing these two keys never
  /// stopped any read and the status re-verified straight back to
  /// "Connected". The method is retained as the service's
  /// persisted-state clear and is exercised directly by a test of
  /// record (health_connect_test.dart, "disconnect clears persisted
  /// state"); the keys it clears are still written by [_persist] and
  /// read by [hasPersistedConnection].
  Future<void> disconnect() async {
    await _store.delete(_kGrantedKey);
    await _store.delete(_kConnectedAtKey);
    if (isIOS) {
      // The iOS persisted state is the authorization-requested
      // record (there is no granted set to clear on iOS).
      await _store.delete(_kIosRequestedKey);
      await _store.delete(_kIosRequestedAtKey);
    }
  }

  /// Opens the Health Connect system settings screen.
  Future<void> openHealthConnectSettings() async {
    try {
      await _channel.invokeMethod('openHealthConnectSettings');
    } on PlatformException catch (e) {
      throw HealthConnectException(
          e.code, e.message ?? 'Could not open Health Connect settings.');
    } on MissingPluginException {
      throw const HealthConnectException(
          'NO_CHANNEL', 'Health Connect bridge is not available.');
    }
  }

  // ── Round 13: thin typed reads over the same channel ────────────────────
  //
  // Kotlin side (MainActivity.kt) ports the native
  // `HealthConnectManager.kt` query patterns: mock records (priority
  // ≤ -100) are dropped natively, pagination is handled natively, and no
  // health values are logged there.
  //
  // Each method returns null (or an empty list) on PlatformException /
  // MissingPluginException — the UI's "--"/empty states are the visible,
  // honest outcome. The failing exception's code is kept in
  // [lastReadErrorCode] and the native exception class only in
  // [lastReadErrorDetails] (Kotlin passes them through the channel
  // error details — instrument, don't swallow), so a screenshot of
  // the surfaced error identifies the real failure. Health VALUES
  // are never logged or retained beyond the returned objects.
  //
  // HC read hardening: reads record their failures here instead of
  // swallowing them; callers bound the wait with [readTimeout] (see
  // its doc) so a wedged bridge call surfaces as READ_TIMEOUT at the
  // screen instead of a permanent spinner.
  String? lastReadErrorCode;
  String? lastReadErrorDetails;

  /// Code of the most recent PARTIAL read (`HR_SAMPLES_PARTIAL` /
  /// `SLEEP_HISTORY_PARTIAL`): the read returned real data with some
  /// chunks missing. Kept separate from [lastReadErrorCode] so
  /// failure checks never discard partial data as an outage (F2).
  String? lastPartialErrorCode;

  void _noteReadError(String code, [String? details]) {
    lastReadErrorCode = code;
    lastReadErrorDetails = details;
  }

  // ── Phase 2 (§1): outcome-carrying reads ─────────────────────
  //
  // Each of the five history reads has ONE implementation (its
  // `_...Core` method below), which returns an [HcReadOutcome]
  // carrying the read's OWN failure/partial signals alongside its
  // fail-closed value — errors travel with their own read's
  // result, so concurrent readers on one shared instance cannot
  // cross-talk attribution through the legacy slot fields. The
  // core still writes the legacy slot fields as a best-effort
  // diagnostic side channel for the screens that display a read
  // error immediately after their own read (Heart, Sleep, Key
  // Metrics, HealthRepository diagnostics) — but no availability
  // attribution reads the slots. (The capture path claimed from
  // the slots under its legacy protocol until PR-3 migrated it
  // to the outcome objects, health_history_sync.dart.)
  //
  // The public legacy method delegates to the outcome variant and
  // returns `.value`, byte-identical to the pre-Phase-2 returns.
  //
  // [_outcomeOf] is the delegation bridge: the legacy method calls
  // the outcome variant, whose outer frame re-enters the legacy
  // method inside a Zone carrying a per-call capture box. When
  // the re-entered call is THIS class's legacy method, it
  // delegates back into the outcome variant, the Zone marks that
  // inner frame, and the inner frame runs the core and stashes
  // its outcome in the box — the outer frame returns the stashed
  // outcome untouched (never reconstructed from the shared
  // slots), so concurrent outcome reads attribute EXACTLY. When
  // a subclass overrides the legacy method instead (the existing
  // test fakes), the box stays empty and the outcome is
  // reconstructed from the slot fields the override set — since
  // VC 100133 (Phase 5 parallel union reads) that reconstruction
  // runs under a per-instance gate until the read's box shape
  // is proven (see [_outcomeOf]), because the shared slots
  // cannot attribute concurrent reads; the union's loaders
  // claim ONLY from outcome objects after this change.
  static final Object _sdnnOutcomeZoneKey = Object();
  static final Object _restingHrOutcomeZoneKey = Object();
  static final Object _sleepOutcomeZoneKey = Object();
  static final Object _hrvOutcomeZoneKey = Object();
  static final Object _caloriesOutcomeZoneKey = Object();
  static final Object _spikesOutcomeZoneKey = Object();
  static final Object _hrSamplesOutcomeZoneKey = Object();
  static final Object _heartRateSamplesOutcomeZoneKey = Object();

  /// Heart store-first fix — the LEGACY [readHeartRateSamples]
  /// frame's own capture-box key. The legacy method normally
  /// delegates to the outcome variant, but a direct legacy call
  /// must run an UNBOUNDED core (see [_readHeartRateSamplesCore]),
  /// so it carries its own box: when no outcome-variant box is
  /// present in the Zone, the legacy method runs its own
  /// [_outcomeOf] frame under this key instead of delegating.
  static final Object _heartRateSamplesLegacyZoneKey = Object();
  static final Object _stepsOutcomeZoneKey = Object();
  static final Object _totalCaloriesOutcomeZoneKey = Object();

  /// VC 100133 (Phase 5 follow-up) — the gate serializing
  /// UNPROVEN reads in [_outcomeOf] (see there). Chained-future
  /// mutex: each holder appends its gate to the chain and runs
  /// when the previous gate completes. A read whose Zone-box
  /// shape is proven never waits on it.
  Future<void> _slotGate = Future<void>.value();

  Future<HcReadOutcome<T>> _withSlotGate<T>(
      Future<HcReadOutcome<T>> Function() body) {
    final previous = _slotGate;
    final gate = Completer<void>();
    _slotGate = gate.future;
    return previous.then((_) => body()).whenComplete(gate.complete);
  }

  /// Zone keys (one per read) whose outcome is KNOWN to arrive
  /// through the per-call Zone box on this instance — i.e. the
  /// legacy method is this class's own delegation, not a
  /// subclass override reporting through the shared slots.
  /// Proven once, on the read's first (gated) run; see
  /// [_outcomeOf].
  final Set<Object> _boxProvenReads = <Object>{};

  Future<HcReadOutcome<T>> _outcomeOf<T>(
    Object zoneKey,
    Future<T> Function() virtualRead,
    Future<HcReadOutcome<T>> Function() coreRead,
  ) async {
    final box = Zone.current[zoneKey];
    if (box is List<HcReadOutcome<T>>) {
      // Inner frame (reached via this class's legacy delegation):
      // run the single implementation and hand its outcome to the
      // outer frame through the per-call box. The diagnostic slots
      // are cleared HERE (VC 100133: the outer frame clears them
      // only on its gated path — see below), preserving the slot
      // lifecycle the screens rely on: cleared at read start,
      // set by the core on failure, untouched by a successful
      // core.
      lastReadErrorCode = null;
      lastReadErrorDetails = null;
      lastPartialErrorCode = null;
      final outcome = await coreRead();
      box.add(outcome);
      return outcome;
    }
    if (_boxProvenReads.contains(zoneKey)) {
      // Proven box shape: attribution rides the per-call box and
      // never touches the shared slots, so this read runs at
      // full concurrency with no gate and no slot clearing.
      final capture = <HcReadOutcome<T>>[];
      final value = await runZoned<Future<T>>(
        () => virtualRead(),
        zoneValues: {zoneKey: capture},
      );
      if (capture.isNotEmpty) return capture.single;
      // Defensive: a proven read whose delegation is somehow
      // conditional left the box empty — fall back to the slot
      // reconstruction rather than throwing.
      return HcReadOutcome<T>(
        value: value,
        errorCode: lastReadErrorCode,
        errorDetails: lastReadErrorDetails,
        partialCode: lastPartialErrorCode,
      );
    }
    // Unproven shape: run under the gate — clear → read →
    // claim, atomically with respect to every other unproven
    // read on this instance. Before VC 100133 the outer frame
    // did exactly this WITHOUT a gate, which was sound only
    // while outcome reads on one instance ran sequentially
    // (the union's loaders did); Phase 5 runs the union's five
    // reads concurrently, and for a subclass override — which
    // reports through the shared slot fields — concurrent
    // frames clear and write the slots under each other, so a
    // reconstruction could claim a NEIGHBOUR read's signals
    // (cross-attribution: a metric marked failed/partial by
    // another metric's slot writes). The gate restores the
    // sequential soundness for that shape with each read issued
    // exactly once. If this run's outcome arrives through the
    // box (this class's own legacy delegation), the read is
    // marked proven and every later run takes the ungated path
    // above — so the production service pays the gate only for
    // the first read of each metric per instance, and override
    // subclasses (today: test fakes only; no production code
    // overrides the legacy reads) stay serialized, as their
    // slot contract requires. Residual, documented: a proven
    // core's diagnostic slot writes can still land inside an
    // unproven read's gated window on a MIXED instance (some
    // reads overridden, some not) — the slots are a diagnostic
    // side channel, and attribution for proven reads never
    // reads them.
    return _withSlotGate(() async {
      // Re-check inside the gate: a queued same-metric read may
      // have proven the shape while this frame waited.
      if (_boxProvenReads.contains(zoneKey)) {
        final capture = <HcReadOutcome<T>>[];
        final value = await runZoned<Future<T>>(
          () => virtualRead(),
          zoneValues: {zoneKey: capture},
        );
        if (capture.isNotEmpty) return capture.single;
        return HcReadOutcome<T>(
          value: value,
          errorCode: lastReadErrorCode,
          errorDetails: lastReadErrorDetails,
          partialCode: lastPartialErrorCode,
        );
      }
      // Slot reconstruction (the subclass-override path) must
      // see ONLY this read's signals: clear the diagnostic
      // slots before the read, exactly as the union's deleted
      // entry drain did.
      lastReadErrorCode = null;
      lastReadErrorDetails = null;
      lastPartialErrorCode = null;
      final capture = <HcReadOutcome<T>>[];
      final value = await runZoned<Future<T>>(
        () => virtualRead(),
        zoneValues: {zoneKey: capture},
      );
      if (capture.isNotEmpty) {
        _boxProvenReads.add(zoneKey);
        return capture.single;
      }
      return HcReadOutcome<T>(
        value: value,
        errorCode: lastReadErrorCode,
        errorDetails: lastReadErrorDetails,
        partialCode: lastPartialErrorCode,
      );
    });
  }

  void _notePlatformError(PlatformException e) =>
      _noteReadError(e.code, _detailsOf(e));

  /// The exception info Kotlin attached to a channel error: the
  /// details slot carries the exception CLASS ONLY (Juno J1 — raw
  /// exception messages never reach the UI). Returns the details
  /// string, or null when no details crossed; there is deliberately
  /// NO fallback to the raw error message.
  static String? _detailsOf(PlatformException e) {
    final d = e.details;
    if (d is String && d.isNotEmpty) return d;
    return null;
  }

  /// Raw intraday HR samples `[{t: epochMs, bpm}]`, distinct by time,
  /// sorted ascending. Empty when unreadable.
  ///
  /// Kotlin reads the day in 6-hour chunks: when some chunks fail,
  /// the bridge returns `{samples: [...], partialError: "<details>"}`
  /// instead of a bare list — the samples that DID read are returned
  /// and the partial failure is recorded in [lastPartialErrorCode]
  /// (code `HR_SAMPLES_PARTIAL`, details in [lastReadErrorDetails])
  /// so the UI can show both the partial data and the warning.
  ///
  /// Entry-point contract (Heart store-first fix): when an
  /// outcome-variant frame is already delegating (its capture box
  /// is in the Zone), this delegates to the outcome variant as
  /// every Phase-2 read does, and the core that runs is the
  /// BOUNDED one. A DIRECT legacy call instead runs its own
  /// [_outcomeOf] frame under [_heartRateSamplesLegacyZoneKey]
  /// with the UNBOUNDED core — see [_readHeartRateSamplesCore]
  /// for why the legacy path must not carry a timeout Timer.
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    if (Zone.current[_heartRateSamplesOutcomeZoneKey] != null) {
      return (await readHeartRateSamplesWithOutcome(dateStr)).value;
    }
    return (await _outcomeOf(
      _heartRateSamplesLegacyZoneKey,
      () => readHeartRateSamples(dateStr),
      () => _readHeartRateSamplesCore(dateStr, bounded: false),
    ))
        .value;
  }

  /// Outcome-carrying variant of [readHeartRateSamples] (Heart
  /// store-first fix): the outcome carries THIS read's own
  /// error/partial signals, so a caller running it in parallel with
  /// sibling reads (Home's vitals load) claims the HR read's outcome
  /// from the outcome object instead of the shared slot fields its
  /// parallel siblings also write. Routed through [_outcomeOf] like
  /// every other Phase-2 read, so subclass overrides of the legacy
  /// method (the existing test fakes) keep working: their outcome
  /// is reconstructed from the slots they set, under the gate until
  /// the read's box shape is proven. The core still writes the
  /// legacy slots as a diagnostic side channel, exactly as before.
  Future<HcReadOutcome<List<HrSample>>> readHeartRateSamplesWithOutcome(
          String dateStr) =>
      _outcomeOf(
        _heartRateSamplesOutcomeZoneKey,
        () => readHeartRateSamples(dateStr),
        () => _readHeartRateSamplesCore(dateStr, bounded: true),
      );

  Future<HcReadOutcome<List<HrSample>>> _readHeartRateSamplesCore(
      String dateStr, {required bool bounded}) async {
    try {
      // Bounded on the OUTCOME path only (Heart store-first fix):
      // a run entered through [readHeartRateSamplesWithOutcome]
      // bounds its channel call by [_readTimeout] inside the
      // service — Home's vitals load previously called this read
      // with NO timeout anywhere, so a bridge starved by the
      // capture pipeline wedged it forever. On expiry the read
      // fails closed as READ_TIMEOUT with the code recorded in
      // the slots AND the outcome, preserving the Heart screen's
      // error-code semantics (its own caller-side bound produces
      // the identical code/shape).
      //
      // The LEGACY path deliberately stays unbounded, as before
      // this fix: a Future.timeout Timer outlives a wedged
      // channel call, and existing legacy callers whose reads
      // never answer in widget tests (KeyMetrics on an unmocked
      // channel — tools_team_c_test) newly failed teardown on
      // the pending Timer when the bound applied there. Legacy
      // callers bound at their call sites, exactly as the Heart
      // screen does; new callers should take the outcome variant
      // and inherit the bound.
      final call = _channel.invokeMethod<dynamic>(
          'readHeartRateSamples', {'dateStr': dateStr});
      final raw = bounded ? await call.timeout(_readTimeout) : await call;
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['samples'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          // Partial is NOT a failure (Vera F2): it gets its own
          // field so union/callers never mistake partial data for
          // an outage. Details stay available for the UI warning.
          partialCode = 'HR_SAMPLES_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final out = <HrSample>[];
      for (final item in items) {
        if (item is Map) {
          final t = item['t'];
          final bpm = item['bpm'];
          if (t is num && bpm is num) {
            out.add(HrSample(timeMs: t.toInt(), bpm: bpm.toInt()));
          }
        }
      }
      return HcReadOutcome(
          value: out, errorDetails: partialDetails, partialCode: partialCode);
    } on TimeoutException {
      _noteReadError('READ_TIMEOUT',
          'Health Connect did not respond in time. Please try again.');
      return HcReadOutcome(
        value: const [],
        errorCode: 'READ_TIMEOUT',
        errorDetails: lastReadErrorDetails,
      );
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Active calories (kcal) for the day — `active ?: total`, native rule.
  /// Null when unavailable.
  Future<int?> readActiveCalories(String dateStr) =>
      _readInt('readActiveCalories', {'dateStr': dateStr});

  /// Exact Android reads for the Home rings. A null means a clean
  /// read with no record, or verified access denial; transient failures
  /// stay distinct so Home can keep a reading it already displayed.
  /// The request owner bounds this call and cancels its deadline on disposal.
  Future<int?> readHomeHealthValue(String dateStr,
      {required bool totalCalories}) async {
    final method = totalCalories ? 'readTotalCalories' : 'readRestingHeartRate';
    try {
      return await _channel.invokeMethod<int>(method, {'dateStr': dateStr});
    } on PlatformException catch (e) {
      if (_detailsOf(e) == 'SecurityException') return null;
      rethrow;
    }
  }

  /// Sleep minutes for the day (duration − merged awake stages).
  /// Null when no session.
  Future<int?> readSleepMinutes(String dateStr) =>
      _readInt('readSleepMinutes', {'dateStr': dateStr});

  /// Round 18b — per-stage sleep breakdown for the Sleep Profile screen.
  /// Null when no session. Zero stage values are possible from the
  /// bridge (a stage with no intervals); the UI treats them as missing
  /// per the founder's biometric rule, same as elsewhere.
  Future<SleepStages?> readSleepStages(String dateStr) async {
    try {
      final raw = await _channel
          .invokeMethod<Map>('readSleepStages', {'dateStr': dateStr})
          ;
      if (raw == null) return null;
      int? asInt(dynamic v) {
        if (v is num) return v.toInt();
        if (v is String) return int.tryParse(v);
        return null;
      }

      return SleepStages(
        minutesAsleep: asInt(raw['minutesAsleep']),
        deepMinutes: asInt(raw['deepMinutes']),
        lightMinutes: asInt(raw['lightMinutes']),
        remMinutes: asInt(raw['remMinutes']),
        efficiency: asInt(raw['efficiency']),
      );
    } on PlatformException catch (e) {
      // Was catch-all swallow: a failed sleep read looked identical
      // to "no session" and the Sleep Profile rendered blank with no
      // diagnosable error. Now the failure is recorded like every
      // other read (the null return contract is unchanged).
      _notePlatformError(e);
      return null;
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return null;
    }
  }

  /// Resting heart rate (bpm): non-mock records, highest package priority,
  /// latest by time. Null when none.
  Future<int?> readRestingHeartRate(String dateStr) =>
      _readInt('readRestingHeartRate', {'dateStr': dateStr});

  /// Steps for the day. Null when unavailable.
  Future<int?> readSteps(String dateStr) =>
      _readInt('readSteps', {'dateStr': dateStr});

  /// Per-day resting HR history `[{date: "YYYY-MM-DD", bpm}]` over
  /// `[now - days, tomorrow start)`; per-day aggregate BPM_AVG fallback
  /// when a day has no RestingHeartRateRecord (native rule).
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      (await readRestingHrHistoryWithOutcome(days)).value;

  /// Outcome-carrying variant of [readRestingHrHistory] (Phase 2
  /// §1): the single implementation is [_readRestingHrHistoryCore];
  /// this variant returns its outcome object.
  Future<HcReadOutcome<List<({String date, int bpm})>>>
      readRestingHrHistoryWithOutcome(int days) => _outcomeOf(
            _restingHrOutcomeZoneKey,
            () => readRestingHrHistory(days),
            () => _readRestingHrHistoryCore(days),
          );

  Future<HcReadOutcome<List<({String date, int bpm})>>>
      _readRestingHrHistoryCore(int days) async {
    try {
      final raw = await _channel
          .invokeMethod<List>('readRestingHrHistory', {'days': days});
      final out = <({String date, int bpm})>[];
      for (final item in raw ?? const []) {
        if (item is Map) {
          final d = item['date'];
          final v = item['bpm'];
          if (d is String && v is num) out.add((date: d, bpm: v.toInt()));
        }
      }
      return HcReadOutcome(value: out);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Per-day active calories `[{date: "YYYY-MM-DD", kcal}]`, `active ?:
  /// total` per day (native rule). Empty when unreadable.
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days) async =>
      (await readCaloriesHistoryWithOutcome(days)).value;

  /// Outcome-carrying variant of [readCaloriesHistory] (Phase 2 §1).
  Future<HcReadOutcome<List<({String date, int kcal})>>>
      readCaloriesHistoryWithOutcome(int days) => _outcomeOf(
            _caloriesOutcomeZoneKey,
            () => readCaloriesHistory(days),
            () => _readCaloriesHistoryCore(days),
          );

  /// Calorie salvage (Dec 28, 2026) — the same per-day calorie read
  /// over a window that ENDS [endOffsetDays] days before today, so a
  /// caller can walk a wide window in bounded chunks when the
  /// whole-window read times out on a large Health Connect dataset
  /// (the founder's device: 180/180 days failed on every pass).
  /// `endOffsetDays: 0` is the whole-window read itself and
  /// delegates to [readCaloriesHistory], so a subclass that
  /// overrides only the legacy method keeps serving it.
  Future<List<({String date, int kcal})>> readCaloriesHistoryWindow(int days,
          {int endOffsetDays = 0}) async =>
      (await readCaloriesHistoryWindowWithOutcome(days,
              endOffsetDays: endOffsetDays))
          .value;

  /// Outcome-carrying variant of [readCaloriesHistoryWindow].
  ///
  /// An offset chunk runs its CORE directly, with no [_outcomeOf]
  /// frame: the frame's unproven path serializes behind
  /// [_slotGate], and the read this salvage exists to recover from
  /// is a whole-window call that never returns — a Dart timeout
  /// does not cancel it, so its frame holds that gate and every
  /// gated read behind it would time out without ever reaching
  /// the bridge. The chunk needs no frame anyway: its outcome
  /// comes straight from the core it calls. A subclass that wants
  /// to serve chunks overrides THIS method (the legacy
  /// [readCaloriesHistoryWindow] delegates to it).
  Future<HcReadOutcome<List<({String date, int kcal})>>>
      readCaloriesHistoryWindowWithOutcome(int days,
              {int endOffsetDays = 0}) =>
          endOffsetDays <= 0
              ? readCaloriesHistoryWithOutcome(days)
              : _readCaloriesHistoryCore(days, endOffsetDays: endOffsetDays);

  Future<HcReadOutcome<List<({String date, int kcal})>>>
      _readCaloriesHistoryCore(int days, {int endOffsetDays = 0}) async {
    try {
      final raw = await _channel.invokeMethod<List>('readCaloriesHistory', {
        'days': days,
        if (endOffsetDays > 0) 'endOffsetDays': endOffsetDays,
      });
      final out = <({String date, int kcal})>[];
      for (final item in raw ?? const []) {
        if (item is Map) {
          final d = item['date'];
          final v = item['kcal'];
          if (d is String && v is num) out.add((date: d, kcal: v.toInt()));
        }
      }
      return HcReadOutcome(value: out);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Per-day step totals `[{date: "YYYY-MM-DD", count}]` over the
  /// last [days] days (bridge aggregate read; BADGES package).
  /// Raw values pass through — callers apply the founder zero
  /// rule. Empty when unreadable.
  Future<List<({String date, int count})>> readStepsHistory(
      int days) async =>
      (await readStepsHistoryWithOutcome(days)).value;

  /// Outcome-carrying variant of [readStepsHistory].
  Future<HcReadOutcome<List<({String date, int count})>>>
      readStepsHistoryWithOutcome(int days) => _outcomeOf(
            _stepsOutcomeZoneKey,
            () => readStepsHistory(days),
            () => _readStepsHistoryCore(days),
          );

  Future<HcReadOutcome<List<({String date, int count})>>>
      _readStepsHistoryCore(int days) async {
    try {
      final raw = await _channel
          .invokeMethod<List>('readStepsHistory', {'days': days});
      final out = <({String date, int count})>[];
      for (final item in raw ?? const []) {
        if (item is Map) {
          final d = item['date'];
          final v = item['count'];
          if (d is String && v is num) out.add((date: d, count: v.toInt()));
        }
      }
      return HcReadOutcome(value: out);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Per-day TOTAL calories `[{date: "YYYY-MM-DD", kcal}]` over
  /// the last [days] days — the TotalCaloriesBurnedRecord energy
  /// total ONLY (resting + active), NOT the active-preferred
  /// figure [readCaloriesHistory] returns (BADGES package: the
  /// Monthly calories ladder is calibrated on totals, per the
  /// spec of record). Raw values pass through — callers apply
  /// the founder zero rule. Empty when unreadable.
  Future<List<({String date, int kcal})>> readTotalCaloriesHistory(
      int days) async =>
      (await readTotalCaloriesHistoryWithOutcome(days)).value;

  /// Outcome-carrying variant of [readTotalCaloriesHistory].
  Future<HcReadOutcome<List<({String date, int kcal})>>>
      readTotalCaloriesHistoryWithOutcome(int days) => _outcomeOf(
            _totalCaloriesOutcomeZoneKey,
            () => readTotalCaloriesHistory(days),
            () => _readTotalCaloriesHistoryCore(days),
          );

  Future<HcReadOutcome<List<({String date, int kcal})>>>
      _readTotalCaloriesHistoryCore(int days) async {
    try {
      final raw = await _channel.invokeMethod<List>(
          'readTotalCaloriesHistory', {'days': days});
      final out = <({String date, int kcal})>[];
      for (final item in raw ?? const []) {
        if (item is Map) {
          final d = item['date'];
          final v = item['kcal'];
          if (d is String && v is num) out.add((date: d, kcal: v.toInt()));
        }
      }
      return HcReadOutcome(value: out);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Blood pressure records `[{t, sys, dia}]` over `[now - days, now)`,
  /// sorted desc. Empty when unreadable.
  Future<List<BpRecord>> readBloodPressure(int days) async =>
      await _readBloodPressure(days, strict: false) ?? const [];

  /// A clean empty response is different from a failed or missing read.
  Future<List<BpRecord>?> readConfirmedBloodPressure(int days) =>
      _readBloodPressure(days, strict: true);

  Future<List<BpRecord>?> _readBloodPressure(int days,
      {required bool strict}) async {
    try {
      final raw = await _channel
          .invokeMethod<List>('readBloodPressure', {'days': days})
          .timeout(readTimeout);
      if (raw == null) return null;
      final out = <BpRecord>[];
      for (final item in raw) {
        final t = item is Map ? item['t'] : null;
        final sys = item is Map ? item['sys'] : null;
        final dia = item is Map ? item['dia'] : null;
        if (t is num && t.isFinite && sys is num && sys.isFinite &&
            dia is num && dia.isFinite) {
          out.add(BpRecord(
            systolic: sys.toInt(),
            diastolic: dia.toInt(),
            timeEpochMs: t.toInt(),
          ));
        } else if (strict) {
          return null;
        }
      }
      return out;
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return null;
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return null;
    } on TimeoutException {
      return null;
    }
  }

  // ── Round 48: Key Metrics reads + range reads + CSV export ──────────

  /// Respiratory rate (breaths/min): native lookback rule — best
  /// record in the 30 days ending on [dateStr]. Null when none.
  Future<double?> readRespiratoryRate(String dateStr) =>
      _readDouble('readRespiratoryRate', {'dateStr': dateStr});

  /// Blood oxygen (%): same 30-day lookback + best record; the bridge
  /// already scales fraction values (≤ 1.0) to percent, native-style.
  /// Null when none.
  Future<double?> readOxygenSaturation(String dateStr) =>
      _readDouble('readOxygenSaturation', {'dateStr': dateStr});

  /// HRV RMSSD (ms) for the day: average of the day's highest-priority
  /// tier (native `readHeartRateVariability` daily rule). Null when
  /// none.
  Future<double?> readHrvRmssd(String dateStr) =>
      _readDouble('readHrvRmssd', {'dateStr': dateStr});

  /// R71 — raw HRV RMSSD samples `[{t: epochMs, ms, tier}]` over
  /// `[tomorrowStart - days, tomorrowStart)` (bridge range read,
  /// native `readHeartRateVariability` mechanism: ≤31-day chunks,
  /// paginated, mock records dropped natively). `tier` is the
  /// record origin's package-priority VALUE — no package names
  /// cross the bridge. Sorted ascending by `t`. Day attribution
  /// (local calendar date, top-tier average) lives in Dart:
  /// see [attributeDailyHrv]. Empty when unreadable.
  ///
  /// Defect 0 — the bridge reads each chunk in isolation (the
  /// readSleepHistory contract): when some chunks fail, it returns
  /// `{items: [...], partialError: "<details>"}` instead of a bare
  /// list or a total failure — the samples that DID read are
  /// returned and the partial failure is recorded in
  /// [lastPartialErrorCode] (code `HRV_SAMPLES_PARTIAL`, details in
  /// [lastReadErrorDetails]), exactly as the sleep history read
  /// does. Only a failure of EVERY chunk errors the call.
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
      int days) async =>
      (await readHrvSamplesWithOutcome(days)).value;

  /// Outcome-carrying variant of [readHrvSamples] (Phase 2 §1).
  Future<HcReadOutcome<List<({int t, double ms, int tier})>>>
      readHrvSamplesWithOutcome(int days) => _outcomeOf(
            _hrvOutcomeZoneKey,
            () => readHrvSamples(days),
            () => _readHrvSamplesCore(days),
          );

  Future<HcReadOutcome<List<({int t, double ms, int tier})>>>
      _readHrvSamplesCore(int days) async {
    try {
      final raw = await _channel
          .invokeMethod<dynamic>('readHrvSamples', {'days': days});
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          // Partial is NOT a failure: its own field, like
          // HR_SAMPLES_PARTIAL / SLEEP_HISTORY_PARTIAL.
          partialCode = 'HRV_SAMPLES_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final out = <({int t, double ms, int tier})>[];
      for (final item in items) {
        if (item is Map) {
          final t = item['t'];
          final ms = item['ms'];
          final tier = item['tier'];
          if (t is num && ms is num && tier is num) {
            out.add((t: t.toInt(), ms: ms.toDouble(), tier: tier.toInt()));
          }
        }
      }
      return HcReadOutcome(
          value: out, errorDetails: partialDetails, partialCode: partialCode);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Chunk 4 (design §5) — raw HRV SDNN samples `[{t: epochMs, ms}]`
  /// over `[tomorrowStart - days, tomorrowStart)` from the iOS
  /// HealthKit bridge (`readHrvSdnnSamples`). SDNN is a SEPARATE
  /// series from RMSSD end to end: its own method name, its own
  /// type ([HrvSdnnSample] — no `tier`, because HealthKit SDNN has
  /// no record-origin tiering in this payload), and its own store
  /// field (`hrvSdnnMs`). It is NEVER routed through
  /// [readHrvSamples] / [attributeDailyHrv], and no conversion
  /// factor between SDNN and RMSSD exists or may be invented.
  /// On Android the bridge does not implement this method, so the
  /// read fails closed to empty — and the Android capture never
  /// calls it (see `health_history_sync.dart`). Empty when
  /// unreadable.
  Future<List<HrvSdnnSample>> readHrvSdnnSamples(int days) async =>
      (await readHrvSdnnSamplesWithOutcome(days)).value;

  /// Outcome-carrying variant of [readHrvSdnnSamples] (Phase 2 §1).
  Future<HcReadOutcome<List<HrvSdnnSample>>> readHrvSdnnSamplesWithOutcome(
          int days) =>
      _outcomeOf(
        _sdnnOutcomeZoneKey,
        () => readHrvSdnnSamples(days),
        () => _readHrvSdnnSamplesCore(days),
      );

  Future<HcReadOutcome<List<HrvSdnnSample>>> _readHrvSdnnSamplesCore(
      int days) async {
    try {
      final raw = await _channel
          .invokeMethod<dynamic>('readHrvSdnnSamples', {'days': days});
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          partialCode = 'HRV_SDNN_SAMPLES_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final out = <HrvSdnnSample>[];
      for (final item in items) {
        if (item is Map) {
          final t = item['t'];
          final ms = item['ms'];
          if (t is num && ms is num) {
            out.add(HrvSdnnSample(t: t.toInt(), ms: ms.toDouble()));
          }
        }
      }
      return HcReadOutcome(
          value: out, errorDetails: partialDetails, partialCode: partialCode);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Parses one raw interval list from the bridge (`[[startMs,
  /// endMs], ...]`). Malformed entries are skipped; a non-list
  /// value yields no intervals.
  static List<({int startMs, int endMs})> _parseSleepIntervals(
      dynamic v) {
    if (v is! List) return const [];
    final out = <({int startMs, int endMs})>[];
    for (final entry in v) {
      if (entry is List && entry.length >= 2) {
        final s = entry[0];
        final e = entry[1];
        if (s is num && e is num) {
          out.add((startMs: s.toInt(), endMs: e.toInt()));
        }
      }
    }
    return out;
  }

  /// Parses one session map from the `readSleepHistory` bridge
  /// payload into a [SleepSessionRaw]. Returns null for a malformed
  /// entry (missing/invalid date, startMs or endMs) — malformed
  /// entries are skipped, never thrown.
  static SleepSessionRaw? _parseSleepSession(dynamic item) {
    if (item is! Map) return null;
    final d = item['date'];
    final start = item['startMs'];
    final end = item['endMs'];
    if (d is! String || d.isEmpty) return null;
    if (start is! num || end is! num) return null;
    return SleepSessionRaw(
      date: d,
      startMs: start.toInt(),
      endMs: end.toInt(),
      awake: _parseSleepIntervals(item['awake']),
      deep: _parseSleepIntervals(item['deep']),
    );
  }

  /// Per-day sleep totals `[{date, mins, deep}]` over the last [days]
  /// days (bridge range read). The bridge now returns per-SESSION
  /// maps (`{date, startMs, endMs, awake, deep}`); the per-day
  /// totals are the union of all the night's bouts, computed in
  /// Dart by [summarizeSleepSessions] (founder decision Oct 28,
  /// 2026: a night's total is all of its bouts added up, overlaps
  /// never double-counted).
  /// Raw values pass through — callers apply the founder zero rule.
  /// Empty when unreadable.
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async =>
      (await readSleepHistoryWithOutcome(days)).value;

  /// Outcome-carrying variant of [readSleepHistory] (Phase 2 §1).
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) => _outcomeOf(
            _sleepOutcomeZoneKey,
            () => readSleepHistory(days),
            () => _readSleepHistoryCore(days),
          );

  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      _readSleepHistoryCore(int days) async {
    // Re-expressed on the sessions core (Daily Score morning
    // fix, Dec 10, 2026): the totals are the sessions core's
    // sessions summarized — same parsing, same partial
    // semantics, byte-identical behavior — and the sessions
    // ride the outcome as its [HcReadOutcome.sleepSessions]
    // sidecar for the capture's night-shaped HRV attribution.
    final outcome = await _readSleepSessionsCore(days);
    return HcReadOutcome(
      value: summarizeSleepSessions(outcome.value),
      errorCode: outcome.errorCode,
      errorDetails: outcome.errorDetails,
      partialCode: outcome.partialCode,
      windowsTotal: outcome.windowsTotal,
      windowsLanded: outcome.windowsLanded,
      windowsMissing: outcome.windowsMissing,
      elapsedMs: outcome.elapsedMs,
      coveredThroughMs: outcome.coveredThroughMs,
      budgetExhausted: outcome.budgetExhausted,
      windowUnanswered: outcome.windowUnanswered,
      sleepSessions: outcome.value,
    );
  }

  /// The single bridge implementation behind the sleep history
  /// read: parses the `readSleepHistory` payload into raw
  /// sessions. [_readSleepHistoryCore] summarizes them into the
  /// per-day totals every existing consumer reads.
  Future<HcReadOutcome<List<SleepSessionRaw>>> _readSleepSessionsCore(
      int days) async {
    try {
      final raw = await _channel
          .invokeMethod<dynamic>('readSleepHistory', {'days': days})
          ;
      // Kotlin reads the range in chunks: partial chunk failure
      // returns {items: [...], partialError: "<details>"} — keep the
      // days that read and record the failure (code SLEEP_HISTORY_PARTIAL).
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          partialCode = 'SLEEP_HISTORY_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final sessions = <SleepSessionRaw>[];
      for (final item in items) {
        final session = _parseSleepSession(item);
        if (session != null) sessions.add(session);
      }
      return HcReadOutcome(
          value: sessions,
          errorDetails: partialDetails,
          partialCode: partialCode);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Raw sleep sessions over the last [days] days (BADGES
  /// package): the same `readSleepHistory` bridge payload
  /// [readSleepHistory] summarizes, kept per-session — each
  /// session's span plus its genuinely-asleep minutes (the
  /// session interval minus its merged awake stages, the
  /// founder's summed-bouts rule computed per session via
  /// [_asleepPieces]). The badges engine needs session onsets
  /// (Early to bed), which the per-day totals discard. Fail-closed:
  /// empty when unreadable; raw values pass through and callers
  /// apply the founder zero rule.
  Future<List<({int startMs, int endMs, int asleepMinutes})>>
      readSleepSessions(int days) async {
    try {
      final raw = await _channel
          .invokeMethod<dynamic>('readSleepHistory', {'days': days});
      List<dynamic> items = const [];
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          lastPartialErrorCode = 'SLEEP_HISTORY_PARTIAL';
          lastReadErrorDetails = partial;
        }
      }
      final out = <({int startMs, int endMs, int asleepMinutes})>[];
      for (final item in items) {
        final session = _parseSleepSession(item);
        if (session == null) continue;
        var asleepMs = 0;
        for (final iv in _mergeSleepIntervals(_asleepPieces(session))) {
          asleepMs += iv.endMs - iv.startMs;
        }
        out.add((
          startMs: session.startMs,
          endMs: session.endMs,
          asleepMinutes: asleepMs ~/ 60000,
        ));
      }
      return out;
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return const [];
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return const [];
    }
  }

  /// Raw exercise sessions `[{startMs, endMs}]` over the last
  /// [days] days (BADGES package: the Active week metric's
  /// active/exercise minutes). Fail-closed: empty when
  /// unreadable.
  Future<List<({int startMs, int endMs})>> readExerciseSessions(
      int days) async {
    try {
      final raw = await _channel
          .invokeMethod<List>('readExerciseSessions', {'days': days});
      final out = <({int startMs, int endMs})>[];
      for (final item in raw ?? const []) {
        if (item is Map) {
          final st = item['startMs'];
          final en = item['endMs'];
          if (st is num && en is num) {
            out.add((startMs: st.toInt(), endMs: en.toInt()));
          }
        }
      }
      return out;
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return const [];
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return const [];
    }
  }

  /// Workout sync (Nov 27, 2026) — the RICH exercise-session read
  /// behind the native sibling method `readExerciseSessionsRich`
  /// (NATIVE.md §5): per session the full field set (type int,
  /// title, HC identity, writer package, per-window calorie + HR
  /// aggregates), sorted ascending by start. Outcome-carrying
  /// (the [HcReadOutcome] pattern of [readSpikeCountsWithOutcome])
  /// because the sync service must distinguish a WHOLE-READ error
  /// (abort, create nothing, stamp nothing) from genuinely zero
  /// sessions (stamp the sync) and from a PARTIAL enrichment
  /// (proceed; the missing fields stay missing — a partial is not
  /// a failure, exactly like the spike-counts contract).
  ///
  /// The existing [readExerciseSessions] keeps its signature and
  /// its `[]`-on-error contract for badges — untouched.
  Future<HcReadOutcome<List<WorkoutSession>>>
      readExerciseSessionsRich(int days) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>(
          'readExerciseSessionsRich', {'days': days});
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          // Partial enrichment: real sessions, some aggregates
          // missing. Its own field, never a failure (house
          // contract, same as SPIKE_COUNTS_PARTIAL).
          partialCode = 'EXERCISE_SESSIONS_RICH_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final out = items.length >= 64
          ? await compute(_parseRichWorkoutRows, items)
          : _parseRichWorkoutRows(items);
      return HcReadOutcome(
          value: out, errorDetails: partialDetails, partialCode: partialCode);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    } catch (e) {
      // ROUND 3 (FM-3): this read's outcome contract is TOTAL —
      // any other throw (a TimeoutException from the Dart-side
      // request timeout, a cast error, …) becomes a failed
      // outcome with a code, never an escape into the sync
      // service's catch-all. Details carry the exception's
      // runtimeType only (the J1 class-only rule).
      _noteReadError('UNEXPECTED');
      return HcReadOutcome(
        value: const [],
        errorCode: 'UNEXPECTED',
        errorDetails: e.runtimeType.toString(),
      );
    }
  }

  /// Per-day HR spike counts `[{date, count}]` over the last [days]
  /// days (bridge range read, native spike rule). A count of 0 is
  /// REAL (a sampled day with no spikes) and is kept. Empty when
  /// unreadable.
  ///
  /// Perf-lag fix (Nov 23, 2026) — the bridge reads each 30-day
  /// chunk in isolation (the readHrvSamples contract): when some
  /// chunks fail, it returns an `{items, partialError}` map
  /// instead of a bare list or a total failure — the counts that
  /// DID read are returned and the partial failure is recorded
  /// in [lastPartialErrorCode] (code `SPIKE_COUNTS_PARTIAL`,
  /// details in [lastReadErrorDetails]). Only a failure of
  /// EVERY chunk errors the call.
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      (await readSpikeCountsWithOutcome(days)).value;

  /// Outcome-carrying variant of [readSpikeCounts] (Phase 2 §1).
  Future<HcReadOutcome<List<({String date, int count})>>>
      readSpikeCountsWithOutcome(int days) => _outcomeOf(
            _spikesOutcomeZoneKey,
            () => readSpikeCounts(days),
            () => _readSpikeCountsCore(days),
          );

  Future<HcReadOutcome<List<({String date, int count})>>>
      _readSpikeCountsCore(int days) async {
    try {
      final raw = await _channel
          .invokeMethod<dynamic>('readSpikeCounts', {'days': days});
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          // Partial is NOT a failure: its own field, like
          // HRV_SAMPLES_PARTIAL / SLEEP_HISTORY_PARTIAL.
          partialCode = 'SPIKE_COUNTS_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final out = <({String date, int count})>[];
      for (final item in items) {
        if (item is Map) {
          final d = item['date'];
          final c = item['count'];
          if (d is String && c is num) out.add((date: d, count: c.toInt()));
        }
      }
      return HcReadOutcome(
          value: out, errorDetails: partialDetails, partialCode: partialCode);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// MCP spike-data package (Nov 23, 2026) — raw intraday HR
  /// samples `[{t: epochMs, bpm}]` over `[tomorrowStart - days,
  /// tomorrowStart)`, sorted ascending — the range companion to
  /// [readSpikeCounts]: the bridge ships the samples faithfully
  /// (mock-origin records excluded, exactly as in the count read)
  /// and ALL reduction lives in Dart
  /// (`computeDailyHrSpikeSummary`), mirroring the
  /// [readHrvSamples] precedent. Samples are NOT zero-filtered
  /// here — the computation applies the founder's zero rule, like
  /// every other Dart-side reduction.
  Future<List<HrSample>> readHrSamples(int days) async =>
      (await readHrSamplesWithOutcome(days)).value;

  /// Outcome-carrying variant of [readHrSamples] (Phase 2 §1).
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesWithOutcome(
          int days) =>
      _outcomeOf(
        _hrSamplesOutcomeZoneKey,
        () => readHrSamples(days),
        () => _readHrSamplesCore(days),
      );

  Future<HcReadOutcome<List<HrSample>>> _readHrSamplesCore(int days) async {
    try {
      final raw =
          await _channel.invokeMethod<dynamic>('readHrSamples', {'days': days});
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          // Partial is NOT a failure: its own field, like
          // HRV_SAMPLES_PARTIAL.
          partialCode = 'HR_SAMPLES_RANGE_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final out = <HrSample>[];
      for (final item in items) {
        if (item is Map) {
          final t = item['t'];
          final bpm = item['bpm'];
          if (t is num && bpm is num) {
            out.add(HrSample(timeMs: t.toInt(), bpm: bpm.toInt()));
          }
        }
      }
      out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
      return HcReadOutcome(
          value: out, errorDetails: partialDetails, partialCode: partialCode);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// MCP HR-spike fix package (Nov 23, 2026) — raw intraday HR
  /// samples over an EXPLICIT epoch-ms range `[startMs, endMs)`,
  /// sorted ascending: the range-capable sibling of
  /// [readHrSamples]. The trailing-window read forced the spike
  /// summary leg to pull the whole window (up to 180 days of raw
  /// samples) as ONE MethodChannel list under one 30 s bound —
  /// a single slow/failed stretch voided every day's summary.
  /// Callers chunk the window themselves (the capture leg uses
  /// 7-day chunks) so each chunk is its own bounded read with its
  /// own outcome. The bridge ships the range faithfully (same
  /// nonMock discipline as [readHrSamples]); ALL reduction stays
  /// in Dart. Samples are NOT zero-filtered here.
  Future<List<HrSample>> readHrSamplesRange(
          {required int startMs, required int endMs}) async =>
      (await readHrSamplesRangeWithOutcome(
              startMs: startMs, endMs: endMs))
          .value;

  /// Outcome-carrying variant of [readHrSamplesRange] (Phase 2 §1).
  ///
  /// Deliberately NOT routed through [_outcomeOf]: that bridge
  /// exists so a LEGACY method and its outcome variant can share
  /// one implementation while legacy slot-reporting overrides
  /// (test fakes) keep working — and its unproven path serializes
  /// reads behind the shared slot gate. This read is new (no
  /// legacy slot consumers, no slot-reporting overrides in
  /// production) and its one caller issues MANY chunk reads per
  /// capture: a wedged chunk must never serialize-block the
  /// chunks behind it, or one hang would re-create the shipped
  /// all-or-nothing failure one level down. So the legacy method
  /// delegates to this variant (the _ConcurrentHc fake pattern),
  /// this variant runs the core directly, and the outcome needs
  /// no reconstruction — it IS the core's own. The core still
  /// writes the legacy slots as a diagnostic side channel,
  /// exactly like every other core.
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
          {required int startMs, required int endMs}) =>
      _readHrSamplesRangeCore(startMs: startMs, endMs: endMs);

  Future<HcReadOutcome<List<HrSample>>> _readHrSamplesRangeCore(
      {required int startMs, required int endMs}) async {
    try {
      // Bounded INSIDE the service (Heart fix F4), mirroring the
      // single-day outcome path: this read previously carried no
      // bound of its own and its one caller wrapped it in a
      // Future.timeout — a Timer that outlives a wedged channel
      // call (the store-first lesson). On expiry the read fails
      // closed as READ_TIMEOUT, in the outcome and the slots,
      // exactly like _readHrSamplesCore. The capture leg's own
      // boundedRead wrapper now simply receives this outcome.
      final raw = await _channel
          .invokeMethod<dynamic>(
              'readHrSamplesRange', {'startMs': startMs, 'endMs': endMs})
          .timeout(_readTimeout);
      List<dynamic> items = const [];
      String? partialCode;
      String? partialDetails;
      if (raw is List) {
        items = raw;
      } else if (raw is Map) {
        final s = raw['items'];
        if (s is List) items = s;
        final partial = raw['partialError'];
        if (partial is String && partial.isNotEmpty) {
          // Partial is NOT a failure: its own field, exactly as
          // in _readHrSamplesCore.
          partialCode = 'HR_SAMPLES_RANGE_PARTIAL';
          partialDetails = partial;
          lastPartialErrorCode = partialCode;
          lastReadErrorDetails = partial;
        }
      }
      final out = <HrSample>[];
      for (final item in items) {
        if (item is Map) {
          final t = item['t'];
          final bpm = item['bpm'];
          if (t is num && bpm is num) {
            out.add(HrSample(timeMs: t.toInt(), bpm: bpm.toInt()));
          }
        }
      }
      out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
      return HcReadOutcome(
          value: out, errorDetails: partialDetails, partialCode: partialCode);
    } on TimeoutException {
      _noteReadError('READ_TIMEOUT',
          'Health Connect did not respond in time. Please try again.');
      return HcReadOutcome(
        value: const [],
        errorCode: 'READ_TIMEOUT',
        errorDetails: lastReadErrorDetails,
      );
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Ship marker for the chunked day-reader below (intraday
  /// heart-read fix, Dec 4, 2026): referenced by the reader's
  /// ledger so the string lands in the shipped binary.
  static const String chunkedReadMarker = 'hr_chunked_read_v1';

  /// Past-Day Heart Read Truncation Fix (Dec 7, 2026) — the
  /// ship marker for the reader completion contract
  /// (ACCEPTANCE B): a fill read runs to completion and the
  /// outcome says whether its budget cut it short. Consumed
  /// on the live path by [HcReadOutcome.attemptedWholeRange]
  /// through the [HcReadOutcome.completionMarker] runtime
  /// getter — the LabsGateDecision shape (ruling book §4).
  static const String heartReadCompletionMarker =
      'heart_read_completion_v1';

  /// Ship marker for HEART RIDER 3 (Dec 5, 2026): referenced by
  /// the capture's pass-diagnostics log line in
  /// health_history_sync.dart so the string lands in the
  /// shipped binary.
  static const String heartRider3Marker = 'heart_rider3_v1';

  /// The coarse WorkManager state codes the bridge's
  /// `getDailyScoreWorkState` read-back may return (HEART
  /// RIDER 3, F5 — codes only, no payloads, no timestamps).
  static const Set<String> dailyScoreWorkStateCodes = {
    'ENQUEUED',
    'RUNNING',
    'BLOCKED',
    'CANCELLED',
    'FAILED',
    'NONE',
    'UNKNOWN',
  };

  /// HEART RIDER 3 (Dec 5, 2026, F5) — the scheduled-state
  /// read-back for the Daily Score periodic work
  /// (`tabs-daily-score-background`): asks the bridge plugin
  /// for the WorkManager state of that unique work and returns
  /// one coarse code from [dailyScoreWorkStateCodes]. Any
  /// failure — no channel, a platform error, an unrecognized
  /// payload — reads as UNKNOWN: the read-back is best-effort
  /// assurance, never a foreground failure (ACCEPTANCE D3).
  Future<String> dailyScoreWorkState() async {
    try {
      final raw =
          await _channel.invokeMethod<dynamic>('getDailyScoreWorkState');
      final code = raw?.toString();
      if (code != null && dailyScoreWorkStateCodes.contains(code)) {
        return code;
      }
      return 'UNKNOWN';
    } catch (_) {
      return 'UNKNOWN';
    }
  }

  /// Per-window Dart timeout of the chunked day-reader.
  ///
  /// Heart today-truncation fix (Dec 8, 2026) — ALIGNED to the
  /// bounds beneath it. This timeout used to be 12 s, on the
  /// theory that a window that cannot land in 12 s should be
  /// retried smaller. The theory ignored the stack below: the
  /// range core bounds its channel call at [readTimeout]
  /// (30 s, [_readHrSamplesRangeCore]) and the native read
  /// itself paginates to a 25 s deadline
  /// (HealthConnectBridgePlugin.readHrSamplesRange). A
  /// Dart-side `.timeout` does NOT cancel the native call —
  /// the plugin's engine-scope coroutine runs to its own
  /// deadline regardless — so every window abandoned at 12 s
  /// left a zombie native read competing with every window
  /// behind it, and the reader's sequential discipline
  /// existed only on paper. On the founder's dense days those
  /// zombies are why later slices crawled: slices timed out
  /// BECAUSE earlier slices were still running natively.
  ///
  /// At 30 s — the service's own per-read bound, which sits
  /// past the native 25 s deadline by the codebase's
  /// established pattern — this timeout is the LONGEST bound
  /// in the stack and never pre-empts the core's own terminal
  /// outcome: each window settles through the core (data,
  /// partial, or the core's READ_TIMEOUT at its bound)
  /// before the next window starts, so at most one native
  /// range read is ever in flight from this reader. A window
  /// that cannot land is still retried smaller — by the
  /// reader, once the window has actually settled.
  static const Duration chunkedWindowTimeout = Duration(seconds: 30);

  /// Whole-load budget of the chunked day-reader: after this the
  /// reader stops starting windows and finalizes with what
  /// landed — partial, never a hang.
  static const Duration chunkedDayBudget = Duration(seconds: 90);

  /// Intraday heart-read fix (Dec 4, 2026) — the chunked
  /// day-reader: reads ONE calendar day's HR samples as 12
  /// sequential 2-hour windows over the EXISTING
  /// [readHrSamplesRangeWithOutcome] channel path (no new channel
  /// methods, no Kotlin changes).
  ///
  /// Why this shape (diagnosis of record,
  /// build-intraday-read-diagnosis/STAGE-LOG.md): every prior read
  /// shape bet the whole day on one deadline — the single-day
  /// read's 4 × 6-hour chunks under one shared 25 s native
  /// deadline, the summary leg's 7-day chunks under one 25 s
  /// deadline each, 13 at once. A slow stretch voided everything.
  /// Here no window is large enough to blow a deadline and no
  /// shared deadline exists to starve:
  ///
  /// - each window call carries a per-window Dart timeout of
  ///   [windowTimeout] (30 s in production — aligned past the
  ///   native 25 s deadline, see [chunkedWindowTimeout]);
  /// - a window that errors, partials, or times out retries ONCE
  ///   as two 1-hour half-windows (same per-call timeout); a
  ///   half that still fails marks its hour missing — the landed
  ///   half's samples are kept;
  /// - [onProgress] fires after every resolved window with the
  ///   accumulated samples and the window ledger so far;
  /// - after [budget] (90 s in production) no new window or half
  ///   is started; unread windows are marked missing and the read
  ///   finalizes with what landed.
  ///
  /// Terminal classification (in the returned [HcReadOutcome],
  /// which also carries the ledger):
  /// - every window landed → clean (no codes), even with zero
  ///   samples: an honestly-empty day;
  /// - some data landed, some windows missing → samples kept,
  ///   `partialCode` set (`HR_SAMPLES_PARTIAL`);
  /// - nothing landed at all → the first error's code as
  ///   `errorCode` (or the partial code when windows only
  ///   partialled, or `READ_TIMEOUT` when the budget alone
  ///   stopped the read).
  ///
  /// [clock] is injectable so budget behaviour is testable on a
  /// fake clock; production callers leave it null (wall clock).
  ///
  /// Past-Day Heart Read Truncation Fix (Dec 7, 2026) —
  /// COMPLETION READS: with [runToCompletion] the whole-read
  /// budget never stops the read — every slice is attempted,
  /// each still bounded by [windowTimeout] and the one
  /// half-window retry, so the read still always terminates
  /// (at most 24 slices + 48 halves of bounded calls). The
  /// one-time fill of a finished day uses this mode: the
  /// day never changes, so a fill that stops early would
  /// freeze a subset as the day's truth. The Heart screen's
  /// TODAY load uses it too (Dec 8, 2026): a budgeted today
  /// read landed slice 0 only and its terminal apply froze
  /// the subset as the day — today never FINALIZES from a
  /// screen load, but its read no longer finalizes on
  /// unattempted slices either. The outcome's
  /// `budgetExhausted` reports whether a budgeted read was
  /// in fact stopped early — some part of the range never
  /// attempted — as opposed to attempted everywhere with
  /// some windows genuinely failing. Diagnosis 2 (same
  /// day): completion reads slice at one hour, not two
  /// (the bridge answers the smaller window; see the slice
  /// construction), and a window no call ever answered —
  /// timeouts at both granularities — reports through
  /// `windowUnanswered`, which [attemptedWholeRange]
  /// treats exactly like a budget cut: not attempted.
  ///
  /// Heart Instant Load (Dec 6, 2026) — DELTA READS: [fromMs] /
  /// [untilMs] bound the read to a span of the day (the span
  /// since the day-series store's watermark, plus overlap).
  /// The span is sliced into the same ≤2-hour windows with the
  /// same per-window timeout, half-window retry, budget, and
  /// terminal classification; the ledger's total is the span's
  /// slice count. The outcome's `coveredThroughMs` reports the
  /// end of the longest clean prefix of the span — the bound a
  /// watermark may honestly advance to. With both bounds null
  /// the read is the original full-day read, window for window
  /// (clock-hour boundaries, DateTime-constructed).
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)?
        onProgress,
    Duration windowTimeout = chunkedWindowTimeout,
    Duration budget = chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
    // Capture-only: settle the raw window before requesting another.
    // The supplied bound is the longest contiguous examined prefix,
    // not the largest sample timestamp.
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
  }) async {
    final now = clock ?? DateTime.now;
    final startedAt = now();
    int elapsedMs() => now().difference(startedAt).inMilliseconds;
    bool budgetSpent() =>
        !runToCompletion && elapsedMs() >= budget.inMilliseconds;

    final accumulated = <HrSample>[];
    // Set only at the two budget breaks below: the reader,
    // not the data, decided what was read (ACCEPTANCE B2).
    var budgetCut = false;
    String? firstErrorCode;
    String? firstErrorDetails;
    String? firstPartialCode;
    var landedWindows = 0;
    var missingWindows = 0;
    var anyHourLanded = false;

    // The read's slices and their retry halves. The unbounded
    // read reproduces the original 12 clock-hour windows
    // exactly (DateTime-constructed, so a DST day keeps its
    // calendar shape); a bounded (delta) read slices its span
    // into ≤2-hour windows from the span start, halves split
    // at the slice midpoint.
    //
    // Diagnosis 2 (Dec 7, 2026): a COMPLETION read slices at
    // ONE hour (30-minute halves) instead. The founder's
    // bridge has already proven it cannot answer a 2-hour
    // raw window inside the window timeout — every 2-hour
    // call burned the full timeout before the read fell
    // back to the 1-hour halves that land, ~30 s per slice,
    // ~6 minutes for a full-day fill. Slicing the fill at
    // the granularity that lands removes the discovery cost
    // from every slice (scripted shape: ~216 s for the full
    // day) without touching any derivation — the same
    // samples merge. Budgeted reads keep the 2-hour slicing
    // byte-for-byte.
    final sliceStepH = runToCompletion || onCaptureWindow != null ? 1 : 2;
    final dayStartMs =
        DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
    final dayEndMs = DateTime(day.year, day.month, day.day + 1)
        .millisecondsSinceEpoch;
    final rangeStartMs =
        math.max(dayStartMs, fromMs ?? dayStartMs);
    final rangeEndMs = math.min(dayEndMs, untilMs ?? dayEndMs);
    final slices = <(int, int)>[];
    final sliceHalves = <List<(int, int)>>[];
    if (fromMs == null && untilMs == null) {
      for (var h = 0; h < 24; h += sliceStepH) {
        slices.add((
          DateTime(day.year, day.month, day.day, h)
              .millisecondsSinceEpoch,
          DateTime(day.year, day.month, day.day, h + sliceStepH)
              .millisecondsSinceEpoch,
        ));
        // Halves are DateTime-constructed too (never epoch
        // stepping — ruling book §6): the 2-hour slicing's
        // midpoint is the next clock hour, exactly as before
        // this package; the 1-hour slicing's is the half
        // hour.
        final mid = sliceStepH == 2
            ? DateTime(day.year, day.month, day.day, h + 1)
            : DateTime(day.year, day.month, day.day, h, 30);
        sliceHalves.add([
          (
            DateTime(day.year, day.month, day.day, h)
                .millisecondsSinceEpoch,
            mid.millisecondsSinceEpoch,
          ),
          (
            mid.millisecondsSinceEpoch,
            DateTime(day.year, day.month, day.day, h + sliceStepH)
                .millisecondsSinceEpoch,
          ),
        ]);
      }
    } else {
      var s = rangeStartMs;
      while (s < rangeEndMs) {
        final e = math.min(s + sliceStepH * 3600 * 1000, rangeEndMs);
        slices.add((s, e));
        final mid = s + (e - s) ~/ 2;
        sliceHalves.add([(s, mid), (mid, e)]);
        s = e;
      }
    }

    if (slices.isEmpty) {
      // A delta whose span is already covered: nothing to
      // read, clean by construction.
      return HcReadOutcome<List<HrSample>>(
        value: const [],
        windowsTotal: 0,
        windowsLanded: 0,
        windowsMissing: 0,
        elapsedMs: elapsedMs(),
        coveredThroughMs: rangeStartMs,
      );
    }

    HrWindowLedger ledger() => HrWindowLedger(
          total: slices.length,
          landed: landedWindows,
          missing: missingWindows,
          elapsedMs: elapsedMs(),
          firstErrorCode: firstErrorCode,
          firstPartialCode: firstPartialCode,
        );

    // One bounded range read: a wedged call fails closed as
    // READ_TIMEOUT at [windowTimeout]; a core that throws (a
    // channel that cannot be reached at all) degrades to a
    // failed outcome — never an escape from the reader.
    Future<HcReadOutcome<List<HrSample>>> readWindow(
        int startMs, int endMs) async {
      try {
        return await readHrSamplesRangeWithOutcome(
                startMs: startMs, endMs: endMs)
            .timeout(windowTimeout);
      } on TimeoutException {
        return HcReadOutcome<List<HrSample>>(
            value: const [], errorCode: 'READ_TIMEOUT');
      } catch (_) {
        return HcReadOutcome<List<HrSample>>(
            value: const [], errorCode: 'HR_SAMPLES_READ_FAILED');
      }
    }

    bool clean(HcReadOutcome<List<HrSample>> o) =>
        (o.errorCode == null || o.errorCode!.isEmpty) &&
        (o.partialCode == null || o.partialCode!.isEmpty);

    void noteSignals(HcReadOutcome<List<HrSample>> o) {
      if (o.errorCode != null && o.errorCode!.isNotEmpty) {
        firstErrorCode ??= o.errorCode;
        firstErrorDetails ??= o.errorDetails;
      } else if (o.partialCode != null && o.partialCode!.isNotEmpty) {
        firstPartialCode ??= o.partialCode;
        firstErrorDetails ??= o.errorDetails;
      }
    }

    // The clean-prefix coverage bound: advances across a
    // slice only while every slice so far landed fully clean
    // (directly or via both halves). The first miss closes the
    // prefix for good — a later clean slice does not extend
    // coverage past a hole.
    var coveredThrough = rangeStartMs;
    var prefixOpen = true;

    // Diagnosis 2 (Dec 7, 2026): a slice is ANSWERED when any
    // call in its chain produced a definitive signal from the
    // bridge — a landing, a partial outcome, or a non-timeout
    // error. A slice that ends missing with no answered call
    // (every call READ_TIMEOUT) was never examined: the
    // bridge simply never replied about that span.
    var anyUnansweredWindow = false;
    bool answered(HcReadOutcome<List<HrSample>> o) =>
        (o.partialCode != null && o.partialCode!.isNotEmpty) ||
        (o.errorCode != null &&
            o.errorCode!.isNotEmpty &&
            o.errorCode != 'READ_TIMEOUT');

    for (var i = 0; i < slices.length; i++) {
      if (budgetSpent()) {
        // Budget end: every unread slice is missing; the read
        // finalizes with what landed (partial, never a hang).
        missingWindows += slices.length - i;
        budgetCut = true;
        break;
      }
      final (windowStartMs, windowEndMs) = slices[i];
      final sampleStart = accumulated.length;
      final outcome = await readWindow(windowStartMs, windowEndMs);
      var sliceLanded = false;
      var sliceAnswered = answered(outcome);
      if (clean(outcome)) {
        landedWindows++;
        sliceLanded = true;
        accumulated.addAll(outcome.value);
      } else {
        noteSignals(outcome);
        // Retry once as two half-windows.
        var windowMissing = false;
        for (final (halfStartMs, halfEndMs) in sliceHalves[i]) {
          if (budgetSpent()) {
            windowMissing = true;
            budgetCut = true;
            break;
          }
          final halfOutcome =
              await readWindow(halfStartMs, halfEndMs);
          if (answered(halfOutcome)) sliceAnswered = true;
          if (clean(halfOutcome)) {
            anyHourLanded = true;
            accumulated.addAll(halfOutcome.value);
            // Even when the second half fails, the first half is
            // a genuine clean continuation of the previous prefix.
            // Never advance across an earlier missing half/window.
            if (prefixOpen && coveredThrough == halfStartMs) {
              coveredThrough = halfEndMs;
            }
          } else {
            noteSignals(halfOutcome);
            windowMissing = true;
          }
        }
        if (windowMissing) {
          missingWindows++;
          if (!sliceAnswered) anyUnansweredWindow = true;
        } else {
          landedWindows++;
          sliceLanded = true;
        }
      }
      if (sliceLanded && prefixOpen) {
        coveredThrough = windowEndMs;
      } else if (!sliceLanded) {
        prefixOpen = false;
      }
      if (onCaptureWindow != null) {
        await onCaptureWindow(accumulated.sublist(sampleStart),
            windowStartMs, coveredThrough);
      }
      if (onProgress != null) {
        accumulated.sort((a, b) => a.timeMs.compareTo(b.timeMs));
        onProgress(List.unmodifiable(accumulated), ledger());
      }
    }

    final sorted = accumulated..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    final elapsed = elapsedMs();
    HcReadOutcome<List<HrSample>> terminal(
            {String? errorCode,
            String? partialCode,
            String? errorDetails}) =>
        HcReadOutcome<List<HrSample>>(
          value: sorted,
          errorCode: errorCode,
          partialCode: partialCode,
          errorDetails: errorDetails,
          windowsTotal: slices.length,
          windowsLanded: landedWindows,
          windowsMissing: missingWindows,
          elapsedMs: elapsed,
          coveredThroughMs: coveredThrough,
          budgetExhausted: budgetCut,
          windowUnanswered: anyUnansweredWindow,
        );
    if (missingWindows == 0) {
      // Clean — including a clean zero-sample (honestly-empty) day.
      return terminal();
    }
    if (landedWindows > 0 || anyHourLanded || sorted.isNotEmpty) {
      // Landed data with missing windows: an honest partial.
      return terminal(
          partialCode: 'HR_SAMPLES_PARTIAL',
          errorDetails: firstErrorDetails);
    }
    // Nothing landed at all.
    if (firstErrorCode != null) {
      return terminal(
          errorCode: firstErrorCode, errorDetails: firstErrorDetails);
    }
    if (firstPartialCode != null) {
      return terminal(
          partialCode: firstPartialCode, errorDetails: firstErrorDetails);
    }
    // No window ever answered and no signal was recorded: the
    // budget alone stopped the read.
    return terminal(errorCode: 'READ_TIMEOUT');
  }

  /// Heart Instant Load (Dec 6, 2026) — the query-layer
  /// aggregate read: one channel call returns Health Connect's
  /// own 1-minute BPM_AVG / BPM_MIN / BPM_MAX buckets for
  /// [startMs, endMs) via the bridge's
  /// `readHrMinuteAggregates` (aggregateGroupByDuration), in
  /// place of ~37k raw samples for a day. CHART-ONLY (see
  /// [HrMinuteBucket]): the Heart screen paints the pattern
  /// chart from these buckets while a day has no local raw
  /// series; no card value or spike figure is ever derived
  /// from them. Failures ride the outcome exactly like the
  /// range core's.
  ///
  /// NO Dart-side timeout on this call, deliberately: its only
  /// caller fires it as a background enhancement, so a wedged
  /// bridge strands a future and nothing else — the buckets
  /// simply never paint and the raw read governs (the
  /// dailyScoreWorkState precedent). A .timeout would strand
  /// a 30 s timer behind every call whose channel never
  /// answers. The native side is a single aggregate query —
  /// it answers or throws; it does not paginate.
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>(
          'readHrMinuteAggregates', {'startMs': startMs, 'endMs': endMs});
      final out = <HrMinuteBucket>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            final t = item['t'];
            final avg = item['avg'];
            final min = item['min'];
            final max = item['max'];
            if (t is num && avg is num && min is num && max is num) {
              // A bucket whose stats are not positive is a
              // failed-read artifact, never charted (the
              // biometric zero rule, applied at the boundary).
              if (avg > 0 && min > 0 && max > 0) {
                out.add(HrMinuteBucket(
                  timeMs: t.toInt(),
                  avgBpm: avg.toDouble(),
                  minBpm: min.toInt(),
                  maxBpm: max.toInt(),
                ));
              }
            }
          }
        }
      }
      out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
      return HcReadOutcome(value: out);
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return HcReadOutcome(
          value: const [], errorCode: e.code, errorDetails: _detailsOf(e));
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return HcReadOutcome(value: const [], errorCode: 'NO_CHANNEL');
    }
  }

  /// Round 48 — CSV export hand-off (native `exportMetricsCsvAsync`):
  /// the bridge writes the file to Downloads and opens the share
  /// sheet. True only when the share sheet was launched.
  Future<bool> exportCsvFile({
    required String fileName,
    required String content,
  }) async {
    try {
      return await _channel.invokeMethod<bool>(
            'exportCsvFile',
            {'fileName': fileName, 'content': content},
          ) ??
          false;
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return false;
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return false;
    }
  }

  Future<double?> _readDouble(String method, Map<String, Object> args) async {
    try {
      // VITALS scope revision (Dec 9, 2026): the double scalar
      // reads (respiratory rate, oxygen saturation, HRV) carry
      // the same [readTimeout] bound as _readInt — an unbounded
      // scalar read could hang its caller forever. A timeout
      // degrades to the same honest null as a failed read.
      final v = await _channel
          .invokeMethod<dynamic>(method, args)
          .timeout(readTimeout);
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
      return null;
    } on TimeoutException {
      return null;
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return null;
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return null;
    }
  }

  Future<int?> _readInt(String method, Map<String, Object> args) async {
    try {
      // PACKAGE VITALS (Dec 9, 2026) — scalar reads carry the
      // service-wide [readTimeout] like every other read path: an
      // unbounded scalar read could hang its caller forever (the
      // Home vitals load waited on it). A timeout degrades to the
      // same honest null as a failed read; the native one-shot
      // query settles on its own.
      return await _channel
          .invokeMethod<int>(method, args)
          .timeout(readTimeout);
    } on TimeoutException {
      return null;
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return null;
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return null;
    }
  }

  /// Round 30 — latest Health Connect weight in kilograms, for the
  /// User Profile Auto-Fill. Port of native
  /// `HealthConnectManager.readLatestWeight` (records from the last
  /// ~90 days, best record by package priority then recency, mock
  /// records dropped). Native's bridge returns pounds because its
  /// DataStore is imperial; the Flutter profile is metric end-to-end,
  /// so this bridge returns kilograms. Null when no record exists —
  /// Auto-Fill never invents a value.
  Future<double?> readLatestWeightKg() async {
    try {
      return await _channel.invokeMethod<double>('readLatestWeightKg');
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return null;
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return null;
    }
  }

  /// Round 30 — latest Health Connect height in centimetres. Port of
  /// native `HealthConnectManager.readLatestHeight` (records from the
  /// last 365 days, same best-record rule). Null when no record.
  Future<double?> readLatestHeightCm() async {
    try {
      return await _channel.invokeMethod<double>('readLatestHeightCm');
    } on PlatformException catch (e) {
      _notePlatformError(e);
      return null;
    } on MissingPluginException {
      _noteReadError('NO_CHANNEL');
      return null;
    }
  }

  Future<void> _persist(Set<String> granted) async {
    await _store.write(_kGrantedKey, granted.join(','));
    await _store.write(
        _kConnectedAtKey, DateTime.now().toUtc().toIso8601String());
  }
}

/// One raw HRV SDNN sample from the iOS HealthKit bridge
/// (chunk 4, design §5): [t] is the sample's epoch milliseconds,
/// [ms] its SDNN value in milliseconds. A deliberately separate
/// type from the RMSSD sample shape (`{t, ms, tier}`): SDNN points
/// keep their own type end to end and can never be attributed by
/// [attributeDailyHrv] or stored as RMSSD.
class HrvSdnnSample {
  final int t;
  final double ms;

  const HrvSdnnSample({required this.t, required this.ms});

  @override
  bool operator ==(Object other) =>
      other is HrvSdnnSample && other.t == t && other.ms == ms;

  @override
  int get hashCode => Object.hash(t, ms);

  @override
  String toString() => 'HrvSdnnSample(t=$t, ms=$ms)';
}

/// One raw sleep session as returned by the `readSleepHistory`
/// bridge: the session interval plus its raw (unmerged) awake and
/// deep stage intervals. [date] is the session's wake/end date
/// ("YYYY-MM-DD") as attributed natively.
class SleepSessionRaw {
  final String date;
  final int startMs;
  final int endMs;
  final List<({int startMs, int endMs})> awake;
  final List<({int startMs, int endMs})> deep;

  const SleepSessionRaw({
    required this.date,
    required this.startMs,
    required this.endMs,
    this.awake = const [],
    this.deep = const [],
  });
}

/// Merges [intervals] with Kotlin `mergeIntervals` semantics:
/// degenerate intervals (end <= start) are dropped, the rest are
/// sorted by start and merged whenever the next interval starts at
/// or before the current merged interval ends
/// (`next.start <= current.end`).
List<({int startMs, int endMs})> _mergeSleepIntervals(
    Iterable<({int startMs, int endMs})> intervals) {
  final cleaned = [
    for (final iv in intervals)
      if (iv.endMs > iv.startMs) iv,
  ]..sort((a, b) {
      final byStart = a.startMs.compareTo(b.startMs);
      return byStart != 0 ? byStart : a.endMs.compareTo(b.endMs);
    });
  final merged = <({int startMs, int endMs})>[];
  for (final iv in cleaned) {
    if (merged.isEmpty || iv.startMs > merged.last.endMs) {
      merged.add(iv);
    } else if (iv.endMs > merged.last.endMs) {
      merged[merged.length - 1] =
          (startMs: merged.last.startMs, endMs: iv.endMs);
    }
  }
  return merged;
}

/// The asleep pieces of one session: its merged awake intervals,
/// clamped to the session interval, subtracted from it.
List<({int startMs, int endMs})> _asleepPieces(SleepSessionRaw session) {
  if (session.endMs <= session.startMs) return const [];
  final clampedAwake = <({int startMs, int endMs})>[];
  for (final iv in _mergeSleepIntervals(session.awake)) {
    final start = iv.startMs < session.startMs ? session.startMs : iv.startMs;
    final end = iv.endMs > session.endMs ? session.endMs : iv.endMs;
    if (end > start) clampedAwake.add((startMs: start, endMs: end));
  }
  final pieces = <({int startMs, int endMs})>[];
  var cursor = session.startMs;
  for (final iv in clampedAwake) {
    if (iv.startMs > cursor) {
      pieces.add((startMs: cursor, endMs: iv.startMs));
    }
    if (iv.endMs > cursor) cursor = iv.endMs;
  }
  if (cursor < session.endMs) {
    pieces.add((startMs: cursor, endMs: session.endMs));
  }
  return pieces;
}

/// Sleep-bouts-summed (founder decision Oct 28, 2026): a night's
/// sleep total is ALL of that night's sleep bouts added up, with
/// overlaps never double-counted. Per date (sessions grouped by
/// their wake/end [SleepSessionRaw.date]):
/// - each session's asleep time is the session interval minus its
///   merged awake stages (clamped to the session);
/// - `mins` is the duration of the UNION of every session's asleep
///   pieces for the date, in whole minutes;
/// - `deep` is the duration of the UNION of every session's deep
///   stage intervals for the date, in whole minutes.
///
/// Returns one entry per date that has at least one session,
/// sorted ascending by date — INCLUDING a date whose union totals
/// 0: raw values pass through and callers apply the founder zero
/// rule, exactly as the per-day totals always have.
List<({String date, int mins, int deep})> summarizeSleepSessions(
    Iterable<SleepSessionRaw> sessions) {
  final asleepByDate = <String, List<({int startMs, int endMs})>>{};
  final deepByDate = <String, List<({int startMs, int endMs})>>{};
  for (final session in sessions) {
    asleepByDate
        .putIfAbsent(session.date, () => [])
        .addAll(_asleepPieces(session));
    deepByDate.putIfAbsent(session.date, () => []).addAll(session.deep);
  }
  final dates = asleepByDate.keys.toList()..sort();
  final out = <({String date, int mins, int deep})>[];
  for (final date in dates) {
    var asleepMs = 0;
    for (final iv in _mergeSleepIntervals(asleepByDate[date]!)) {
      asleepMs += iv.endMs - iv.startMs;
    }
    var deepMs = 0;
    for (final iv in _mergeSleepIntervals(deepByDate[date]!)) {
      deepMs += iv.endMs - iv.startMs;
    }
    out.add((date: date, mins: asleepMs ~/ 60000, deep: deepMs ~/ 60000));
  }
  return out;
}

/// Nap-window bounds (founder decision, Dec 5, 2026 —
/// 2026-12-05-sleep-need-nap-window.md): a sleep session
/// STARTING at or after [napWindowStartHour] and before
/// [napWindowEndHour] local counts as a nap; a nap ending at or
/// after [lateNapHour] local raises the late-nap banner.
const int napWindowStartHour = 10;
const int napWindowEndHour = 19;
const int lateNapHour = 17;

/// Classifies raw sleep sessions into per-date nap totals
/// (founder nap decision): for each session whose local START
/// falls in the nap window, its asleep minutes land on the
/// session's local start date; a start date is in
/// [lateNapDates] when any of its naps ends at or after
/// [lateNapHour] local (an end on a later calendar date is
/// always late). Pure and local-time based, like the HRV day
/// attribution below. Sessions with no asleep minutes carry no
/// nap (founder zero rule).
({Map<String, int> napMinutesByDate, Set<String> lateNapDates})
    classifyNapSessions(
  Iterable<({int startMs, int endMs, int asleepMinutes})> sessions,
) {
  String keyOf(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
  final minutes = <String, int>{};
  final late = <String>{};
  for (final s in sessions) {
    if (s.asleepMinutes <= 0) continue;
    final start = DateTime.fromMillisecondsSinceEpoch(s.startMs);
    if (start.hour < napWindowStartHour || start.hour >= napWindowEndHour) {
      continue;
    }
    final key = keyOf(start);
    minutes[key] = (minutes[key] ?? 0) + s.asleepMinutes;
    final end = DateTime.fromMillisecondsSinceEpoch(s.endMs);
    if (keyOf(end) != key || end.hour >= lateNapHour) late.add(key);
  }
  return (napMinutesByDate: minutes, lateNapDates: late);
}

/// The wake date a timestamp attributes to under the
/// night-shaped rule (Daily Score morning fix, Dec 10, 2026):
/// when [t] falls inside a sleep session's window
/// (`startMs <= t < endMs`), the sample belongs to that
/// session's [SleepSessionRaw.date] — the same bridge-attributed
/// wake/end date the sleep totals key to. A sample inside
/// multiple sessions attributes to the session with the greatest
/// `endMs` (tie: greatest `startMs`). A sample inside no session
/// keeps its own local calendar date.
String _hrvAttributedDate(
  int t,
  Iterable<SleepSessionRaw> sessions,
  String Function(DateTime) dateStr,
) {
  SleepSessionRaw? best;
  for (final s in sessions) {
    if (t < s.startMs || t >= s.endMs) continue;
    if (best == null ||
        s.endMs > best.endMs ||
        (s.endMs == best.endMs && s.startMs > best.startMs)) {
      best = s;
    }
  }
  if (best != null) return best.date;
  return dateStr(DateTime.fromMillisecondsSinceEpoch(t));
}

/// R71 — attribute raw HRV samples to local calendar days and
/// reduce each day to its daily RMSSD value (the native
/// `readHeartRateVariability` daily rule, moved into Dart where it
/// is testable):
/// - a sample belongs to the LOCAL calendar date of its timestamp
///   (`DateTime.fromMillisecondsSinceEpoch`) — unless it falls
///   inside a sleep session in [sessions], in which case it
///   attributes to that session's wake date (night-shaped
///   attribution, Daily Score morning fix, Dec 10, 2026; see
///   [_hrvAttributedDate]). The default empty [sessions] is the
///   pre-fix behavior exactly;
/// - samples with `ms <= 0` are failed reads (founder zero rule)
///   and are dropped;
/// - only dates in [dates] are kept;
/// - per date, only the highest tier present that day counts, and
///   the value is that tier's average.
///
/// Returns a map of "YYYY-MM-DD" → daily RMSSD (ms); days with no
/// usable sample are absent, never zero-filled.
Map<String, double> attributeDailyHrv(
  Iterable<({int t, double ms, int tier})> samples,
  Set<String> dates, {
  Iterable<SleepSessionRaw> sessions = const [],
}) {
  String dateStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  // date → tier → (sum, count)
  final byDate = <String, Map<int, (double, int)>>{};
  for (final s in samples) {
    if (s.ms <= 0) continue;
    final date = _hrvAttributedDate(s.t, sessions, dateStr);
    if (!dates.contains(date)) continue;
    final tiers = byDate.putIfAbsent(date, () => {});
    final prev = tiers[s.tier];
    tiers[s.tier] = prev == null ? (s.ms, 1) : (prev.$1 + s.ms, prev.$2 + 1);
  }
  final out = <String, double>{};
  for (final entry in byDate.entries) {
    var bestTier = entry.value.keys.first;
    for (final tier in entry.value.keys) {
      if (tier > bestTier) bestTier = tier;
    }
    final (sum, count) = entry.value[bestTier]!;
    out[entry.key] = sum / count;
  }
  return out;
}

/// Chunk 4 — attribute raw SDNN samples to local calendar days and
/// reduce each day to its daily SDNN value: the MEAN of the day's
/// usable samples. The SDNN analogue of [attributeDailyHrv], with
/// the differences the data forces: SDNN samples carry no tier, so
/// there is no top-tier rule — every usable sample of the day
/// counts. Samples with `ms <= 0` are failed reads (founder zero
/// rule) and are dropped; only dates in [dates] are kept; days with
/// no usable sample are absent, never zero-filled. No conversion
/// between SDNN and RMSSD is applied anywhere in this reduction.
/// Like [attributeDailyHrv], a sample inside a sleep session in
/// [sessions] attributes to that session's wake date (night-shaped
/// attribution, Daily Score morning fix, Dec 10, 2026); the default
/// empty [sessions] is the pre-fix behavior exactly.
Map<String, double> attributeDailySdnn(
  Iterable<HrvSdnnSample> samples,
  Set<String> dates, {
  Iterable<SleepSessionRaw> sessions = const [],
}) {
  String dateStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  // date → (sum, count)
  final byDate = <String, (double, int)>{};
  for (final s in samples) {
    if (s.ms <= 0) continue;
    final date = _hrvAttributedDate(s.t, sessions, dateStr);
    if (!dates.contains(date)) continue;
    final prev = byDate[date];
    byDate[date] = prev == null ? (s.ms, 1) : (prev.$1 + s.ms, prev.$2 + 1);
  }
  return {
    for (final entry in byDate.entries) entry.key: entry.value.$1 / entry.value.$2,
  };
}

enum HealthConnectStatus {
  unavailable,
  notConnected,
  partiallyConnected,
  connected,
}

/// Chunk 5 — the four honest iOS availability states (design
/// 2026-11-11 §1c/§4; copy signed by Juno, 2026-11-22). There is no
/// iOS analogue of Android's partially-connected or stale-grant
/// states: HealthKit does not disclose per-type grants, so those
/// states are unknowable on iOS and are never derived.
enum IosHealthAvailabilityState {
  /// Authorization has not been requested yet.
  notYetRequested,

  /// Authorization was requested AND at least one real read has
  /// actually returned data. The ONLY state that may render
  /// "Connected".
  connected,

  /// Authorization was requested, but no real read has returned
  /// data yet — a full decline, no Apple Watch, and a not-yet-synced
  /// watch are indistinguishable here, by HealthKit's design.
  noDataYet,

  /// HealthKit is not available on this device.
  unavailable,
}

/// Chunk 5 — one iOS availability snapshot from
/// [HealthConnectService.probeIosAvailability]. Carries the three
/// facts the state was derived from, separately, so consumers can
/// see exactly what the state rests on.
class IosHealthAvailability {
  final IosHealthAvailabilityState state;

  /// Tabs has persisted a completed authorization request.
  final bool requested;

  /// A real read has actually returned data for at least one type.
  final bool hasData;

  const IosHealthAvailability({
    required this.state,
    required this.requested,
    required this.hasData,
  });

  bool get serviceAvailable =>
      state != IosHealthAvailabilityState.unavailable;
}

/// Phase 2 (§1) — one history read's result WITH its own signals:
/// errors travel with their own read's result, so attribution
/// never depends on the shared legacy slot fields and concurrent
/// readers on one service instance cannot cross-talk.
class HcReadOutcome<T> {
  /// The fail-closed value — identical to the legacy method's
  /// return for the same read.
  final T value;

  /// THIS read's failure code; null on success (and on a partial
  /// read — a partial is not a failure).
  final String? errorCode;

  /// THIS read's detail: the native exception CLASS only (Juno
  /// J1), for a failure the failing exception's class, for a
  /// partial read the partial failure's class — mirroring exactly
  /// what the read leaves in `lastReadErrorDetails`.
  final String? errorDetails;

  /// THIS read's partial code; null unless the read returned real
  /// data with some chunks missing.
  final String? partialCode;

  /// Intraday chunked day-reader (Dec 4, 2026) — the window
  /// ledger of a [HealthConnectService.readHrDayChunked] read:
  /// how many windows the day was divided into, how many landed,
  /// how many are missing, and the whole load's elapsed ms.
  /// Null on every non-chunked read. Counts only — the ledger
  /// reaches persisted diagnostics as these three aggregate
  /// integers plus the elapsed (Juno Ruling 3, Dec 4, 2026:
  /// no per-window breakdown, no sample data, no timestamps of
  /// readings).
  final int? windowsTotal;
  final int? windowsLanded;
  final int? windowsMissing;
  final int? elapsedMs;

  /// Chunked day-reader (Heart Instant Load, Dec 6, 2026) —
  /// the end of the longest CLEAN prefix of the read's range,
  /// as epoch ms: every sample with a timestamp in
  /// [range start, coveredThroughMs) was read and landed. The
  /// day-series store advances a day's watermark to exactly
  /// this bound after a delta read — never past a window that
  /// did not land clean. Null on non-chunked reads.
  final int? coveredThroughMs;

  /// Past-Day Heart Read Truncation Fix (Dec 7, 2026) — true
  /// iff a chunked day-read stopped starting slices or
  /// halves because its whole-read budget ran out: some part
  /// of the requested range was NEVER attempted, so the
  /// landed samples are a reader-chosen subset, not the
  /// day's examined truth. A read that attempted every
  /// slice — however many windows genuinely failed —
  /// reports false. False on every non-chunked read. The
  /// finalization writers (Heart screen, history backfill)
  /// refuse to freeze a day on a true outcome: the verdict
  /// is recorded refillable instead (ACCEPTANCE C).
  final bool budgetExhausted;

  /// Diagnosis 2 (Dec 7, 2026) — true iff a chunked day-read
  /// left at least one window UNANSWERED: every call in the
  /// window's chain (the slice call and both half calls)
  /// ended in READ_TIMEOUT, so the bridge never replied
  /// about that span at all. A timeout carries no
  /// information about the day's data — the native call may
  /// still be running past the Dart window bound — so an
  /// unanswered window is not an examined window, whatever
  /// the read's mode: a completion fill that leaves windows
  /// unanswered has NOT attempted the whole day in the sense
  /// finalization requires, and the writers record its
  /// verdict refillable (see [attemptedWholeRange]). A
  /// window that produced any definitive signal — landed,
  /// a partial outcome, or a non-timeout error — is
  /// answered, and keeps the B2 semantics (attempted;
  /// its partial is finalizable). False on every
  /// non-chunked read and on reads that answered every
  /// window. NOT part of the persisted diagnostics key set
  /// (Juno Ruling 3 stands).
  final bool windowUnanswered;

  /// Sleep sessions sidecar (Daily Score morning fix,
  /// Dec 10, 2026): set ONLY by the sleep history totals read —
  /// the parsed [SleepSessionRaw]s its totals were summarized
  /// from, carried on the SAME outcome so the capture's HRV
  /// legs can attribute night-shaped without a second bridge
  /// read. Null on every other read and on any sleep outcome
  /// that did not run the core (a subclass override's slot
  /// reconstruction, a failed read): consumers treat null as
  /// "no sessions known" and degrade to calendar attribution.
  final List<SleepSessionRaw>? sleepSessions;

  const HcReadOutcome({
    required this.value,
    this.errorCode,
    this.errorDetails,
    this.partialCode,
    this.windowsTotal,
    this.windowsLanded,
    this.windowsMissing,
    this.elapsedMs,
    this.coveredThroughMs,
    this.budgetExhausted = false,
    this.windowUnanswered = false,
    this.sleepSessions,
  });

  /// The truncation fix's ship marker, carried on every
  /// outcome object the read paths produce. Consumption
  /// follows the full proven shape (ruling book §4; the
  /// LabsGateDecision / LabsSharingDecision pattern, whose
  /// comments record the two earlier tree-shake losses): this
  /// runtime getter, a dependent value consumed on the live
  /// path ([attemptedWholeRange], read by both finalization
  /// writers on every past-day fill), and the [toString]
  /// interpolation below — an uncalled getter alone is
  /// tree-shaken, as Vera's M1 trace showed (Dec 7, 2026).
  String get completionMarker =>
      HealthConnectService.heartReadCompletionMarker;

  /// Whether this read ATTEMPTED its whole requested range —
  /// the finalization writers' `readComplete` input
  /// (ACCEPTANCE C1). Evaluated through the runtime
  /// [completionMarker] getter (the LabsGateDecision.on
  /// shape: `marker.isNotEmpty && …`) so the AOT compiler
  /// cannot const-fold the marker away; the marker is a
  /// non-empty const, so on every outcome this is exactly
  /// `!budgetExhausted && !windowUnanswered` (Diagnosis 2:
  /// a window the bridge never answered was not attempted
  /// in the sense finalization requires, even when the
  /// budget never engaged).
  bool get attemptedWholeRange => completionMarker.isNotEmpty &&
      !budgetExhausted &&
      !windowUnanswered;

  @override
  String toString() => 'HcReadOutcome($completionMarker '
      'error=$errorCode partial=$partialCode '
      'windows=$windowsLanded/$windowsTotal '
      'budgetExhausted=$budgetExhausted '
      'windowUnanswered=$windowUnanswered)';

  bool get failed => errorCode != null;
  bool get partial => partialCode != null;
  bool get failedWithSecurityException =>
      errorDetails?.contains('SecurityException') ?? false;
}

/// The window ledger of one chunked day-read
/// ([HealthConnectService.readHrDayChunked]): aggregate counts
/// only — windows total / landed / missing, the load's elapsed
/// ms, and the first error / partial codes seen. This is the
/// ONLY form in which the ledger reaches consumers and persisted
/// diagnostics (Juno Ruling 3, Dec 4, 2026): never a per-window
/// breakdown, never sample data.
class HrWindowLedger {
  final int total;
  final int landed;
  final int missing;
  final int elapsedMs;
  final String? firstErrorCode;
  final String? firstPartialCode;

  const HrWindowLedger({
    required this.total,
    required this.landed,
    required this.missing,
    required this.elapsedMs,
    this.firstErrorCode,
    this.firstPartialCode,
  });

  /// The reader that produced this ledger — the ship marker,
  /// referenced here so the string is part of the shipped code
  /// path (binary marker gate, ACCEPTANCE C5).
  String get marker => HealthConnectService.chunkedReadMarker;

  @override
  String toString() => 'HrWindowLedger($marker total=$total '
      'landed=$landed missing=$missing elapsedMs=$elapsedMs '
      'firstError=$firstErrorCode firstPartial=$firstPartialCode)';
}

/// Phase 2 (§2) — one availability snapshot from
/// [HealthConnectService.probeAvailability]. A KNOWN state
/// (including [staleWedged]) is authoritative and is never
/// overridden by [persistedConnected]; the persisted flag is a
/// first-paint hint only, and for the unknown-grant case.
class HcAvailability {
  /// `isAvailable()` answered true. False both when it answered
  /// false and when the bridge errored before answering.
  final bool serviceAvailable;

  /// The live granted set; null = the bridge errored and the
  /// grant layer is UNKNOWN.
  final Set<String>? grantedPermissions;

  /// The bridge failure's code when any probe layer errored —
  /// for logs only, never rendered.
  final String? bridgeErrorCode;

  /// The availability layer's actual failure, verbatim (the
  /// [HealthConnectException] `isAvailable()` threw — code AND
  /// native message), when that step errored; null when it
  /// answered. Recorded so [HealthConnectService.getStatus] can
  /// propagate the failure EXACTLY as base did (Vera Item 3):
  /// probing stays throw-free, but the legacy status contract
  /// throws, and it throws THIS, not a synthesized generic.
  final HealthConnectException? availabilityError;

  /// The grant layer's actual failure, verbatim (the
  /// [HealthConnectException] the granted-permissions read
  /// threw — code AND native message), when that step errored;
  /// null when the grant layer answered (or was never read).
  /// Rides the same getStatus() rethrow as [availabilityError],
  /// after it.
  final HealthConnectException? grantError;

  /// The Steps read probe's outcome; null when not run
  /// (READ_STEPS not in the granted set, so the probe could
  /// prove nothing).
  final HcReadProbeOutcome? stepsProbe;

  /// The persisted-connection flag — first-paint hint ONLY.
  final bool persistedConnected;

  const HcAvailability({
    required this.serviceAvailable,
    required this.grantedPermissions,
    required this.bridgeErrorCode,
    this.availabilityError,
    this.grantError,
    required this.stepsProbe,
    required this.persistedConnected,
  });

  bool get grantKnown => grantedPermissions != null;

  /// Required − granted. Meaningful ONLY when [grantKnown]; when
  /// the grant layer is unknown this is empty and callers must
  /// consult [grantKnown] instead of treating it as a full grant.
  Set<String> get missingPermissions => grantKnown
      ? HealthConnectService.missingPermissions(grantedPermissions!)
      : const {};

  /// The missing set when the grant layer is known; null when it
  /// is unknown. The exact input the grant-state derivations in
  /// hc_availability.dart consume (`hcGrantStateFor` /
  /// `hcShouldAttemptRead`): null keeps every derivation at
  /// `unknown` instead of letting an unread grant layer pose as a
  /// full grant.
  Set<String>? get missingIfKnown => grantKnown ? missingPermissions : null;

  /// HC Grant Hardening §3.2 — the permissions with positive wedge
  /// evidence in THIS snapshot: the probe's own type (Steps) when
  /// the probe read was blocked with a SecurityException while
  /// its grant reports present. Per-type wedge evidence for OTHER
  /// types comes from the reads themselves (an outcome's
  /// `failedWithSecurityException` while that type is granted) and
  /// is derived by the consuming surface, not stored here.
  Set<String> get wedgedPermissions =>
      stepsProbe == HcReadProbeOutcome.securityFailure &&
              (grantedPermissions
                      ?.contains('android.permission.health.READ_STEPS') ??
                  false)
          ? const {'android.permission.health.READ_STEPS'}
          : const {};

  bool get fullGrant =>
      grantKnown &&
      grantedPermissions!
          .containsAll(HealthConnectService.requiredPermissions);

  /// Full grant, but the real read probe was blocked with a
  /// SecurityException — the stale/wedged grant state, as DATA.
  bool get staleWedged =>
      fullGrant && stepsProbe == HcReadProbeOutcome.securityFailure;

  /// The derived legacy status; null ONLY when the bridge errored
  /// and the grant layer is unknown. A confirmed-unavailable
  /// device (isAvailable answered false, no bridge error, grant
  /// layer unread) derives [HealthConnectStatus.unavailable];
  /// every known grant layer derives its status from the grant
  /// itself (a full grant whose probe is wedged still derives
  /// [HealthConnectStatus.connected] here — the wedge is carried
  /// by [staleWedged], and [HealthConnectService.getStatus]
  /// translates it back into the legacy throw).
  HealthConnectStatus? get status {
    final granted = grantedPermissions;
    if (granted == null) {
      if (!serviceAvailable && bridgeErrorCode == null) {
        return HealthConnectStatus.unavailable;
      }
      return null;
    }
    if (granted.isEmpty) return HealthConnectStatus.notConnected;
    if (granted.containsAll(HealthConnectService.requiredPermissions)) {
      return HealthConnectStatus.connected;
    }
    return HealthConnectStatus.partiallyConnected;
  }
}

/// Outcome of the grant-state read probe ([HealthConnectService.probeReadAccess]).
enum HcReadProbeOutcome {
  /// The probe read succeeded — reads genuinely work.
  ok,

  /// The probe was blocked with a SecurityException while grants
  /// report OK — the stale/wedged grant state.
  securityFailure,

  /// The probe failed for another reason (or could not run).
  failed,

  /// Reserved: the probe could not complete in time.
  timedOut,
}

class HealthConnectException implements Exception {
  final String code;
  final String message;

  const HealthConnectException(this.code, this.message);

  @override
  String toString() => 'HealthConnectException[$code]: $message';
}

/// Round 18b — per-stage sleep breakdown from the `readSleepStages`
/// bridge call (ports native `HealthConnectManager.readSleepSession`).
/// All fields nullable; null means the bridge had no session.
/// A 0 stage value is a missing reading per the founder's biometric
/// rule (never displayed as real data) — the UI maps 0 → null.
class SleepStages {
  final int? minutesAsleep;
  final int? deepMinutes;
  final int? lightMinutes;
  final int? remMinutes;
  final int? efficiency; // percent 0–100

  const SleepStages({
    this.minutesAsleep,
    this.deepMinutes,
    this.lightMinutes,
    this.remMinutes,
    this.efficiency,
  });
}

/// Minimal storage abstraction so tests can inject an in-memory fake.
/// Production uses Android Keystore-backed flutter_secure_storage.
abstract class SecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureStore implements SecureStore {
  final FlutterSecureStorage _storage;

  const FlutterSecureStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Workout sync (Nov 27, 2026) — one Health Connect exercise
/// session as shipped by the native `readExerciseSessionsRich`
/// method (NATIVE.md §5). All enrichment fields are nullable:
/// null means Health Connect held no such data for the session
/// window — an aggregate of 0 is a failed/absent read under the
/// founder's biometric zero-value rule, so 0 parses to null here
/// and is never rendered downstream.
enum WorkoutDistanceStatus {
  notShared, notRecorded, pending, readFailed;

  static WorkoutDistanceStatus? parse(Object? value) =>
      values.where((status) => status.name == value).firstOrNull;
}

class WorkoutSession {
  final int startMs;
  final int endMs;

  /// Raw Health Connect `EXERCISE_TYPE_*` int. Labels are a Dart
  /// presentation concern ([workoutExerciseTypeLabel]); the int
  /// is the stored truth.
  final int exerciseType;

  /// Writer-supplied session title (often null from passive
  /// writers). User health text — never logged.
  final String? title;

  /// Writer-supplied notes. Parsed for contract completeness;
  /// v1 displays nothing from it.
  final String? notes;

  /// HC-assigned record id (`metadata.id`); '' only when the
  /// bridge shipped none (defense-in-depth — read records carry
  /// a real id in practice).
  final String hcId;

  /// Writer-supplied client record id — unique only WITHIN one
  /// writer app, never globally (NATIVE.md §1).
  final String? clientRecordId;
  final int clientRecordVersion;

  /// The writer app's package name (`metadata.dataOrigin`).
  final String dataOrigin;
  final int lastModifiedMs;

  /// 0 unknown / 1 actively recorded / 2 automatically recorded /
  /// 3 manual entry.
  final int recordingMethod;
  final int? startZoneOffsetSec;
  final int? endZoneOffsetSec;

  /// Per-window aggregates (one combined native `aggregate()`
  /// over `[startMs, endMs)`): active calories, total calories
  /// (INCLUDES resting burn — see the label rule in
  /// workout_sync.dart), HR average / maximum.
  final int? kcalActive;
  final int? kcalTotal;
  final int? hrAvg;
  final int? hrMax;

  /// Distance from recorded laps or same-source Health Connect metrics.
  final double? distanceMeters;
  final WorkoutDistanceStatus? distanceStatus;

  /// Measured ascent. A reported zero is valid; absence is null.
  final double? elevationGainM;

  const WorkoutSession({
    required this.startMs,
    required this.endMs,
    required this.exerciseType,
    this.title,
    this.notes,
    this.hcId = '',
    this.clientRecordId,
    this.clientRecordVersion = 0,
    this.dataOrigin = '',
    this.lastModifiedMs = 0,
    this.recordingMethod = 0,
    this.startZoneOffsetSec,
    this.endZoneOffsetSec,
    this.kcalActive,
    this.kcalTotal,
    this.hrAvg,
    this.hrMax,
    this.distanceMeters,
    this.distanceStatus,
    this.elevationGainM,
  });

  /// Parses one bridge map (NATIVE.md §5 return shape — all keys
  /// always present, null = data absent). Returns null when the
  /// row lacks a usable start/end pair. Aggregate values <= 0
  /// parse to null (biometric zero-value rule).
  static WorkoutSession? tryParse(dynamic item) {
    if (item is! Map) return null;
    int? asInt(dynamic v) => v is num ? v.toInt() : int.tryParse('$v');
    int? positiveOrNull(dynamic v) {
      final n = asInt(v);
      return (n == null || n <= 0) ? null : n;
    }

    double? metric(String key, {bool allowZero = false}) {
      final value = item[key];
      if (value is! num || !value.isFinite ||
          value < 0 || (!allowZero && value == 0)) {
        return null;
      }
      return value.toDouble();
    }
    final startMs = asInt(item['startMs']);
    final endMs = asInt(item['endMs']);
    if (startMs == null || endMs == null) return null;
    final title = item['title'];
    final notes = item['notes'];
    final clientRecordId = item['clientRecordId'];
    return WorkoutSession(
      startMs: startMs,
      endMs: endMs,
      exerciseType: asInt(item['exerciseType']) ?? 0,
      title: title is String && title.isNotEmpty ? title : null,
      notes: notes is String && notes.isNotEmpty ? notes : null,
      hcId: '${item['hcId'] ?? ''}',
      clientRecordId:
          clientRecordId is String && clientRecordId.isNotEmpty
              ? clientRecordId
              : null,
      clientRecordVersion: asInt(item['clientRecordVersion']) ?? 0,
      dataOrigin: '${item['dataOrigin'] ?? ''}',
      lastModifiedMs: asInt(item['lastModifiedMs']) ?? 0,
      recordingMethod: asInt(item['recordingMethod']) ?? 0,
      startZoneOffsetSec: asInt(item['startZoneOffsetSec']),
      endZoneOffsetSec: asInt(item['endZoneOffsetSec']),
      kcalActive: positiveOrNull(item['kcalActive']),
      kcalTotal: positiveOrNull(item['kcalTotal']),
      hrAvg: positiveOrNull(item['hrAvg']),
      hrMax: positiveOrNull(item['hrMax']),
      distanceMeters: metric('distanceMeters'),
      distanceStatus: WorkoutDistanceStatus.parse(item['distanceStatus']),
      elevationGainM: metric('elevationGainM', allowZero: true),
    );
  }

  /// Display label for [exerciseType] ([workoutExerciseTypeLabel]).
  String get typeLabel => workoutExerciseTypeLabel(exerciseType);

  /// Wall-clock duration in whole minutes, rounded (DECISIONS
  /// decision 5: HC alpha09 has no active-duration field; the
  /// number is never labelled "active").
  int get durationMinutes => ((endMs - startMs) / 60000).round();

  /// The dedup key (DECISIONS decision 3 — Mason's §1 chain,
  /// hardened): `hc:` + metadata.id → `hc:cr:` + writer pkg +
  /// clientRecordId → `hc:fp:` + the sha256 hex of
  /// `pkg|startMs|endMs|exerciseType`. The tier-3 key is HASHED
  /// so a stored key never retains readable type/duration
  /// values (Juno privacy condition).
  String get dedupKey {
    if (hcId.isNotEmpty) return 'hc:$hcId';
    final crid = clientRecordId;
    if (crid != null && crid.isNotEmpty) return 'hc:cr:$dataOrigin:$crid';
    final fingerprint =
        sha256.convert(utf8.encode('$dataOrigin|$startMs|$endMs|$exerciseType'));
    return 'hc:fp:$fingerprint';
  }
}

/// The full Health Connect exercise-type label table (NATIVE.md
/// §2 — the complete 1.1.0-alpha09 constant list, labels in Dart
/// so a label fix never needs a native release). Int 0
/// (OTHER_WORKOUT) is an EXPLICIT entry, not the fallback, and
/// any int not in the table falls back to 'Workout' — the SDK's
/// own rule folds unknown future types into 0 anyway.
const Map<int, String> kWorkoutExerciseTypeLabels = {
  0: 'Workout',
  2: 'Badminton',
  4: 'Baseball',
  5: 'Basketball',
  8: 'Cycling',
  9: 'Stationary Cycling',
  10: 'Boot Camp',
  11: 'Boxing',
  13: 'Calisthenics',
  14: 'Cricket',
  16: 'Dancing',
  25: 'Elliptical',
  26: 'Exercise Class',
  27: 'Fencing',
  28: 'American Football',
  29: 'Australian Football',
  31: 'Frisbee',
  32: 'Golf',
  33: 'Guided Breathing',
  34: 'Gymnastics',
  35: 'Handball',
  36: 'HIIT',
  37: 'Hiking',
  38: 'Ice Hockey',
  39: 'Ice Skating',
  44: 'Martial Arts',
  46: 'Paddling',
  47: 'Paragliding',
  48: 'Pilates',
  50: 'Racquetball',
  51: 'Rock Climbing',
  52: 'Roller Hockey',
  53: 'Rowing',
  54: 'Rowing Machine',
  55: 'Rugby',
  56: 'Running',
  57: 'Treadmill Running',
  58: 'Sailing',
  59: 'Scuba Diving',
  60: 'Skating',
  61: 'Skiing',
  62: 'Snowboarding',
  63: 'Snowshoeing',
  64: 'Soccer',
  65: 'Softball',
  66: 'Squash',
  68: 'Stair Climbing',
  69: 'Stair Climber',
  70: 'Strength Training',
  71: 'Stretching',
  72: 'Surfing',
  73: 'Open Water Swimming',
  74: 'Swimming',
  75: 'Table Tennis',
  76: 'Tennis',
  78: 'Volleyball',
  79: 'Walking',
  80: 'Water Polo',
  81: 'Weightlifting',
  82: 'Wheelchair',
  83: 'Yoga',
};

/// Display label for a raw HC exercise-type int; unknown ints
/// (and 0, explicitly) render 'Workout'.
String workoutExerciseTypeLabel(int exerciseType) =>
    kWorkoutExerciseTypeLabels[exerciseType] ?? 'Workout';

List<WorkoutSession> _parseRichWorkoutRows(List<dynamic> items) => [
  for (final item in items)
    ?WorkoutSession.tryParse(item),
];
