import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:posthog_flutter/posthog_flutter.dart';

/// PostHog product analytics — the ONE capture wrapper (Juno ruling
/// Nov 27, 2026, §1.4; clean-room build Nov 28, 2026).
///
/// Every analytics event in the app goes through [Analytics.capture].
/// Direct `Posthog().capture(...)` calls anywhere else in `lib/` are
/// a review violation (see flutter/ANALYTICS_EVENTS.md, maintained
/// like CRASH_REPORTING_CALLSITES.md; the source-scan test in
/// test/analytics_test.dart enforces it — the pre-existing Sentry
/// `Sentry.captureException` in crash_reporting.dart is a different
/// SDK and is NOT a violation).
///
/// Posture, by construction:
/// - Production gate: the SDK initialises ONLY when the build carries
///   BOTH `--dart-define=POSTHOG_ENABLED=true` and a non-empty
///   `--dart-define=POSTHOG_API_KEY=...`. The key is read from the
///   dart-define ONLY — never committed, never logged. Default builds
///   (and every test) run with the wrapper as a no-op.
/// - The SDK starts OPTED OUT (`optOut: true` in the config, plus the
///   AndroidManifest `com.posthog.posthog.AUTO_INIT=false` meta-data
///   so the native SDK cannot auto-init before this gate). It opts in
///   only after the stored Settings → Privacy preference is read in
///   [Analytics.bootstrap].
/// - Autocapture OFF (including lifecycle autocapture and the
///   rage-click autocapture whose SDK default is ON), session
///   replay OFF, surveys OFF, push-notification capture OFF, feature
///   flags unused, exception autocapture OFF (Sentry stays the error
///   pipeline; `captureException` is never called here).
/// - Person profiles: `PostHogPersonProfiles.never` (verified in the
///   pinned posthog_flutter 5.58.4 source, posthog_config.dart:47) —
///   no `identify()`, no person properties, ever.
/// - Zero health content: events, keys, and values are validated
///   against the fixed allowlist in ANALYTICS_EVENTS.md (wrapper-side
///   schema validation), and a [scrubEvent] beforeSend second pass
///   re-validates anything the SDK itself originates.
/// - Opt-out closes this wrapper's gate AND calls the SDK opt-out.
///   Events still sitting in the wrapper's pending queue when the
///   gate closes are dropped, never sent — "off" means off.

/// The 15 allowlisted events (ANALYTICS_EVENTS.md §1.2). Fixed enum;
/// no dynamic interpolation of any user-derived string into a name.
enum AnalyticsEvent {
  appOpened('app_opened'),
  appBackgrounded('app_backgrounded'),
  screenViewed('screen_viewed'),
  onboardingStepCompleted('onboarding_step_completed'),
  accountCreated('account_created'),
  loginCompleted('login_completed'),
  quickLogStarted('quick_log_started'),
  quickLogCompleted('quick_log_completed'),
  dailySummaryViewed('daily_summary_viewed'),
  reportGenerated('report_generated'),
  coachOpened('coach_opened'),
  paywallViewed('paywall_viewed'),
  subscriptionStarted('subscription_started'),
  syncCompleted('sync_completed'),
  settingsChanged('settings_changed');

  const AnalyticsEvent(this.wireName);
  final String wireName;
}

/// Screen enum for `screen_viewed.screen` (ANALYTICS_EVENTS.md §1.2).
enum AnalyticsScreen {
  home('home'),
  log('log'),
  summary('summary'),
  reports('reports'),
  coach('coach'),
  settings('settings'),
  paywall('paywall'),
  onboarding('onboarding'),
  tools('tools');

  const AnalyticsScreen(this.wireName);
  final String wireName;
}

/// `method` enum for account_created / login_completed.
enum AnalyticsAuthMethod {
  email('email'),
  google('google');

  const AnalyticsAuthMethod(this.wireName);
  final String wireName;
}

/// `method` enum for quick_log_started / quick_log_completed.
enum AnalyticsQuickLogMethod {
  typed('typed'),
  voice('voice'),
  template('template');

  const AnalyticsQuickLogMethod(this.wireName);
  final String wireName;
}

/// `step` enum for onboarding_step_completed — populated by Bram
/// (Nov 28, 2026) under Juno's binding advisory, from the real
/// OnboardingStep sequence in onboarding_flow.dart at this head.
enum AnalyticsOnboardingStep {
  consent('consent'),
  profileSetup('profile_setup'),
  conditions('conditions'),
  connections('connections'),
  gems('gems'),
  membership('membership'),
  setupLoading('setup_loading');

  const AnalyticsOnboardingStep(this.wireName);
  final String wireName;
}

/// `placement` enum for paywall_viewed — the two real paywall
/// surfaces at this head.
enum AnalyticsPaywallPlacement {
  settingsMembership('settings_membership'),
  onboardingMembership('onboarding_membership');

  const AnalyticsPaywallPlacement(this.wireName);
  final String wireName;
}

/// `report_kind` enum for report_generated.
enum AnalyticsReportKind {
  weekly('weekly'),
  progress('progress');

  const AnalyticsReportKind(this.wireName);
  final String wireName;
}

/// `plan` enum for subscription_started.
enum AnalyticsPlan {
  monthly('monthly'),
  yearly('yearly');

  const AnalyticsPlan(this.wireName);
  final String wireName;
}

/// `result` enum for sync_completed.
enum AnalyticsSyncResult {
  success('success'),
  partial('partial'),
  failed('failed');

  const AnalyticsSyncResult(this.wireName);
  final String wireName;
}

/// `setting_key` enum for settings_changed — non-health settings
/// with a LIVE call site only (populated by Bram, Nov 28, 2026,
/// under Juno's binding advisory; `theme_mode` admitted by Juno's
/// enum ruling, Nov 28, 2026, §3.2, after the Appearance picker
/// shipped in VC 100199; see ANALYTICS_EVENTS.md §1.2).
enum AnalyticsSettingKey {
  navLabels('nav_labels'),
  navBarStyle('nav_bar_style'),
  checkinReminder('checkin_reminder'),
  userContextHidden('user_context_hidden'),
  themeMode('theme_mode');

  const AnalyticsSettingKey(this.wireName);
  final String wireName;
}

/// Test seam: where validated events are delivered. Production uses
/// the PostHog SDK; tests inject a recorder.
typedef AnalyticsSink = FutureOr<void> Function(
    String event, Map<String, Object> properties);

/// Test seam: the SDK opt-in/opt-out calls, so gate tests can prove
/// the SDK side of the gate without a platform channel.
typedef AnalyticsSdkGate = FutureOr<void> Function(bool enabled);

/// Test seam: the app-version source for the `app_version` /
/// `build_number` global properties (Juno enum ruling §4.1).
/// Production reads [PackageInfo.fromPlatform] — the platform's
/// own record of the shipped build; tests inject a fixed source.
typedef AnalyticsVersionProvider = FutureOr<
    ({String version, String buildNumber})?> Function();

class Analytics {
  Analytics._();

  /// Production enablement gate (Juno condition: code ships with
  /// analytics DISABLED by default; only a build that explicitly
  /// sets the define — the Tabs Lab canary — enables it).
  static const bool buildEnabled = !TabsEnvironment.isStaging &&
      bool.fromEnvironment('POSTHOG_ENABLED', defaultValue: false);

  /// The project key, from the build-time dart-define ONLY.
  static const String _apiKey =
      String.fromEnvironment('POSTHOG_API_KEY', defaultValue: '');

  static const String _host = String.fromEnvironment('POSTHOG_HOST',
      defaultValue: 'https://us.posthog.com');

  // ── Allowlist schema (mirrors ANALYTICS_EVENTS.md §1.2) ────────

  /// Global keys ADMITTED BY CODE. This is deliberately one key
  /// narrower than the filed allowlist set (ANALYTICS_EVENTS.md
  /// §1.2): `device_model` is filed as permitted-but-unsent (Juno
  /// enum ruling §4.2/§4.3 — it is never sourced; no device-info
  /// plugin is added), so validation does NOT admit it at all.
  /// Admitting a never-sent free-string key would leave a
  /// free-string channel guarded only by caller behaviour (Vera
  /// review Finding 2, Nov 28, 2026); dropping it in code is
  /// inside the filed ceiling.
  static const Set<String> _globalKeys = {
    'app_version',
    'build_number',
    'os',
    'os_version',
    'language',
    'theme',
    'premium',
  };

  static const Map<String, Set<String>> _globalEnumValues = {
    'os': {'android', 'ios'},
    'theme': {'light', 'dark', 'system'},
  };

  // ── Shape bindings for the non-enum global keys (Vera Finding 2)
  //
  // Each shape is derived from the key's REAL source format, so the
  // wrapper's own source-built values pass and arbitrary text is
  // dropped in BOTH enforcement layers (validateProperties is
  // shared by the wrapper and scrubEvent):
  //
  // - app_version: PackageInfo.version — the platform record of
  //   the shipped build's versionName / CFBundleShortVersionString,
  //   a dotted numeric version (`1.2.3`; two-part `1.2` also
  //   occurs). No suffixes, no letters, no spaces.
  // - build_number: PackageInfo.buildNumber — the versionCode /
  //   CFBundleVersion, a digit string (Play versionCodes are at
  //   most 10 digits). An integer num with the same digit shape is
  //   also admitted; fractional / signed values are not.
  // - language: PlatformDispatcher locale.languageCode — an
  //   ISO 639 code: 2–3 lowercase ASCII letters (`en`, `es`).
  // - os_version: Platform.operatingSystemVersion. Dart's API doc
  //   states the format "will vary by operating system" and is
  //   "not suitable for parsing", and the real strings are NOT
  //   bare versions on either shipping platform:
  //     * Android (POSIX uname path, verified against the Dart
  //       VM's behaviour on Linux, same code path): a kernel
  //       uname string, e.g. `Linux 5.10.149-android13-4-00001
  //       #1 SMP PREEMPT Tue Jan 10 12:34:56 UTC 2023` — `Linux `
  //       prefix, dotted kernel release, `#<build>` token, build
  //       descriptors, and a trailing 4-digit year.
  //     * iOS (Dart API doc example): `Version 14.5 (Build
  //       18E182)`.
  //   The binding therefore admits exactly three shapes: a bare
  //   dotted version, the Apple `Version … (Build …)` shape, and
  //   the `Linux … #… … <year>` uname shape (charset-restricted,
  //   length-capped) — each requires the version digits. A bare
  //   word, a medication-style string, or a sentence matches none.
  static final RegExp _appVersionShape =
      RegExp(r'^\d{1,3}\.\d{1,3}(\.\d{1,3})?$');
  static final RegExp _buildNumberShape = RegExp(r'^\d{1,10}$');
  static final RegExp _languageShape = RegExp(r'^[a-z]{2,3}$');
  static final RegExp _osVersionBareShape =
      RegExp(r'^\d{1,3}(\.\d{1,3}){0,3}$');
  static final RegExp _osVersionAppleShape = RegExp(
      r'^Version \d{1,3}(\.\d{1,3}){0,3} \(Build [A-Za-z0-9]{1,20}\)$');
  static final RegExp _osVersionUnameShape = RegExp(
      r'^Linux \d+\.\d+(\.\d+)?[-A-Za-z0-9._+]* #\d+ '
      r'[A-Za-z0-9 .\-_+:~#]+ \d{4}$');
  static const int _osVersionMaxLength = 200;

  /// Whether [value] carries the bound shape for the non-enum
  /// global [key]. String-only, except build_number's integer form.
  static bool _isShapedGlobalValue(String key, Object value) {
    switch (key) {
      case 'app_version':
        return value is String && _appVersionShape.hasMatch(value);
      case 'build_number':
        if (value is String) return _buildNumberShape.hasMatch(value);
        return value is int &&
            value >= 0 &&
            _buildNumberShape.hasMatch(value.toString());
      case 'language':
        return value is String && _languageShape.hasMatch(value);
      case 'os_version':
        if (value is! String || value.length > _osVersionMaxLength) {
          return false;
        }
        return _osVersionBareShape.hasMatch(value) ||
            _osVersionAppleShape.hasMatch(value) ||
            _osVersionUnameShape.hasMatch(value);
      default:
        return false;
    }
  }

  /// Per-event permitted keys beyond the global set, with the enum
  /// values each key may carry. Every string value in the taxonomy
  /// is an enum — there are no free-string properties anywhere.
  static final Map<String, Map<String, Set<String>>> eventSchema = {
    for (final e in AnalyticsEvent.values) e.wireName: const {},
    'screen_viewed': {
      'screen': {for (final s in AnalyticsScreen.values) s.wireName},
    },
    'onboarding_step_completed': {
      'step': {for (final s in AnalyticsOnboardingStep.values) s.wireName},
    },
    'account_created': {
      'method': {for (final m in AnalyticsAuthMethod.values) m.wireName},
    },
    'login_completed': {
      'method': {for (final m in AnalyticsAuthMethod.values) m.wireName},
    },
    'quick_log_started': {
      'method': {for (final m in AnalyticsQuickLogMethod.values) m.wireName},
    },
    'quick_log_completed': {
      'method': {for (final m in AnalyticsQuickLogMethod.values) m.wireName},
    },
    'report_generated': {
      'report_kind': {for (final k in AnalyticsReportKind.values) k.wireName},
    },
    'paywall_viewed': {
      'placement': {
        for (final p in AnalyticsPaywallPlacement.values) p.wireName
      },
    },
    'subscription_started': {
      'plan': {for (final p in AnalyticsPlan.values) p.wireName},
    },
    'sync_completed': {
      'result': {for (final r in AnalyticsSyncResult.values) r.wireName},
      'duration_bucket': {'lt_1s', '1_5s', '5_30s', 'gt_30s'},
    },
    'settings_changed': {
      'setting_key': {for (final k in AnalyticsSettingKey.values) k.wireName},
    },
  };

  /// Denylist substrings (ANALYTICS_EVENTS.md §1.3, non-exhaustive).
  /// A key containing any of these is dropped by validation and by
  /// the scrubber. `id` is enforced as its §1.3 gloss: any key
  /// ending in `_id` (there are no permitted ID keys).
  static const List<String> denylistSubstrings = [
    'symptom',
    'med',
    'drug',
    'dose',
    'note',
    'text',
    'title',
    'name',
    'score',
    'value',
    'amount',
    'query',
    'search',
    'url',
    'path',
    'file',
    'email',
    'account',
    'user_id',
    'health',
    'hr',
    'hrv',
    'sleep',
    'weight',
    'spo2',
    'bp',
    'calendar',
    'document',
    'token',
  ];

  static bool _isDenylisted(String key) {
    final k = key.toLowerCase();
    if (k == 'id' || k.endsWith('_id')) return true;
    return denylistSubstrings.any(k.contains);
  }

  // ── State ───────────────────────────────────────────────────────

  static bool _bootstrapped = false;
  static bool _gateOpen = false;
  static bool _sdkReady = false;
  static AnalyticsSink? _sink;
  static AnalyticsSdkGate? _sdkGate;
  static final List<(String, Map<String, Object>)> _pending = [];

  /// Premium verdict provider for the `premium` global property.
  /// Set by surfaces that learn the verdict (billing / RevenueCat /
  /// Settings load); null = unknown, and the key is omitted.
  static bool? Function()? premiumProvider;

  /// Selected-theme-mode provider for the `theme` global property
  /// (Juno enum ruling, Nov 28, 2026, §5). Wired in main.dart only
  /// AFTER ThemeModeController.load() has read the stored
  /// preference; returns the STORED mode ('DARK' / 'LIGHT' /
  /// 'SYSTEM') from the same SettingsStore state the app renders
  /// from, which the wrapper maps to the taxonomy's dark / light /
  /// system. Null (never wired — the preference has not been read)
  /// → the `theme` key is OMITTED, never defaulted.
  static String? Function()? themeProvider;

  /// Cached build facts for the `app_version` / `build_number`
  /// global properties (Juno enum ruling §4.1: mandatory, from a
  /// real source tied to the shipped build). Resolved once in
  /// [bootstrap]; null until resolved → the keys are omitted.
  static String? _appVersion;
  static String? _buildNumber;

  /// Test-visible gate state.
  @visibleForTesting
  static bool get gateOpenForTesting => _gateOpen;

  @visibleForTesting
  static int get pendingCountForTesting => _pending.length;

  // ── Bootstrap + gate ────────────────────────────────────────────

  /// Cold-start bootstrap. Called from main.dart AFTER the stored
  /// Settings → Privacy preference has been read. The SDK is set up
  /// opted-out and is opted in only when [usageEnabled] is true and
  /// the build gate ([buildEnabled] + a non-empty key) passes.
  /// With no sink injected and the build gate closed, this is a
  /// no-op beyond closing the wrapper gate.
  static Future<void> bootstrap({
    required bool usageEnabled,
    AnalyticsSink? sink,
    AnalyticsSdkGate? sdkGate,
    AnalyticsVersionProvider? versionProvider,
  }) async {
    _sink = sink;
    _sdkGate = sdkGate;
    _gateOpen = false;
    _pending.clear();
    // Juno enum ruling §4.1: resolve app_version / build_number
    // from a real source tied to the shipped build. Production
    // (no injected sink) reads PackageInfo — the platform's own
    // record of THIS build; tests inject a provider through the
    // seam. A failed read leaves both null and the keys are
    // omitted — never a hand-maintained literal.
    _appVersion = null;
    _buildNumber = null;
    if (sink == null && (!buildEnabled || _apiKey.isEmpty)) {
      // Production gate closed: SDK never initialises, wrapper
      // stays a no-op. (Tests inject a sink to exercise the logic.)
      _bootstrapped = true;
      return;
    }
    final resolveVersion =
        versionProvider ?? (sink == null ? _readPackageVersion : null);
    if (resolveVersion != null) {
      try {
        final info = await resolveVersion();
        _appVersion = info?.version;
        _buildNumber = info?.buildNumber;
      } catch (_) {
        // Version context is an enhancement: app start and the
        // gate proceed identically without it.
      }
    }
    if (sink == null) {
      final config = buildPostHogConfig(_apiKey);
      await Posthog().setup(config);
      _sdkReady = true;
      _sdkGate ??= (enabled) async {
        if (enabled) {
          await Posthog().optIn();
        } else {
          await Posthog().optOut();
        }
      };
    }
    _bootstrapped = true;
    await setEnabled(usageEnabled);
  }

  /// The SDK config construction, extracted as a
  /// @visibleForTesting seam so the test suite can pin EVERY
  /// OFF switch in one place — a future SDK default flip (or a
  /// dropped line in this cascade) turns the config test red
  /// instead of silently re-enabling an autocapture class.
  /// Production calls this from [bootstrap] only.
  @visibleForTesting
  static PostHogConfig buildPostHogConfig(String projectToken) {
    final config = PostHogConfig(
      projectToken,
      beforeSend: [scrubEvent],
    )
      ..host = _host
      // Starts opted out; [setEnabled] opts in only after the
      // stored preference has been read (in [bootstrap]).
      ..optOut = true
      // Juno condition 3: no person profiles from anonymous-only
      // events. `never` verified in the pinned 5.58.4 source.
      ..personProfiles = PostHogPersonProfiles.never
      // Juno condition 1: autocapture OFF, including the Flutter
      // SDK's default-on lifecycle autocapture. app_opened /
      // app_backgrounded are captured explicitly via the wrapper.
      ..captureApplicationLifecycleEvents = false
      // Juno condition 4: session replay OFF at SDK config.
      ..sessionReplay = false
      // Juno condition 7: surveys OFF (SDK default is on),
      // feature flags unused, push-notification capture OFF
      // (both default ON in 5.58.4 and would send device tokens).
      ..surveys = false
      ..sendFeatureFlagEvent = false
      ..preloadFeatureFlags = false
      ..capturePushNotificationSubscriptions = false
      ..capturePushNotificationOpened = false
      ..debug = false;
    // Vera Finding 1 (Nov 28, 2026): rage-click autocapture OFF.
    // In pinned 5.58.4, PostHogRageClickConfig.enabled defaults
    // TRUE (posthog_config.dart:737) and toMap() forwards it to
    // native (:485); the resulting `$rageclick` events are
    // SDK-originated, non-enum, and native-initiated on iOS, so
    // the Dart beforeSend scrub cannot intercept them. Same
    // style as the other OFF switches: set explicitly so a
    // default flip cannot enable it silently.
    config.rageClickConfig.enabled = false;
    // Juno condition 5: exception autocapture OFF — every
    // sub-flag stays false (they default false in 5.58.4; set
    // explicitly so a future SDK default flip cannot enable
    // them silently). Sentry remains the error pipeline.
    config.errorTrackingConfig.captureFlutterErrors = false;
    config.errorTrackingConfig.capturePlatformDispatcherErrors = false;
    config.errorTrackingConfig.captureNativeExceptions = false;
    config.errorTrackingConfig.captureNativeCrashes = false;
    config.errorTrackingConfig.captureIsolateErrors = false;
    config.errorTrackingConfig.captureSilentFlutterErrors = false;
    return config;
  }

  /// The opt-out gate, wired at cold start (via [bootstrap]) and at
  /// runtime (the Settings → Privacy toggle). Closing the gate
  /// drops every event still pending in the wrapper queue AND calls
  /// the SDK opt-out, so nothing further is queued or sent.
  static Future<void> setEnabled(bool enabled) async {
    if (!_bootstrapped) {
      _gateOpen = false;
      return;
    }
    if (!enabled) {
      _pending.clear();
      _gateOpen = false;
      final gate = _sdkGate;
      if (gate != null) await gate(false);
      return;
    }
    _gateOpen = true;
    final gate = _sdkGate;
    if (gate != null) await gate(true);
  }

  // ── Capture ─────────────────────────────────────────────────────

  /// The single capture entry point. Validates [properties] against
  /// the allowlist schema for [event]; a non-conforming key is
  /// dropped, a non-conforming event is not sent. No-ops unless the
  /// bootstrap ran and the opt-out gate is open.
  static void capture(AnalyticsEvent event,
      {Map<String, Object> properties = const {}}) {
    if (!_bootstrapped || !_gateOpen) return;
    final clean = validateProperties(event.wireName, properties);
    if (clean == null) return;
    _pending.add((event.wireName, {..._globalProperties(), ...clean}));
    scheduleMicrotask(_flush);
  }

  static void _flush() {
    if (!_gateOpen) {
      // The gate closed after these were queued: they never send.
      _pending.clear();
      return;
    }
    final items = List.of(_pending);
    _pending.clear();
    for (final (name, props) in items) {
      final sink = _sink;
      if (sink != null) {
        unawaited(Future.sync(() => sink(name, props)));
      } else if (_sdkReady) {
        unawaited(Posthog().capture(eventName: name, properties: props));
      }
    }
  }

  // ── Validation + scrub (pure; unit-tested) ─────────────────────

  /// Wrapper-side schema validation (ANALYTICS_EVENTS.md §1.4
  /// layer 2). Returns the cleaned property map, or null when the
  /// event itself is not in the enum. Keys outside the event's
  /// schema + the global set are dropped; denylisted keys are
  /// dropped; enum-typed values outside their enum are dropped;
  /// non-enum string values are dropped (no free strings anywhere);
  /// the non-enum global keys (app_version / build_number /
  /// os_version / language) admit ONLY their source-derived
  /// shapes (see the shape bindings above — Vera Finding 2), and
  /// the only non-string value allowed is the `premium` boolean
  /// (plus build_number's integer form, under its digit shape).
  @visibleForTesting
  static Map<String, Object>? validateProperties(
      String eventName, Map<String, Object> properties) {
    final schema = eventSchema[eventName];
    if (schema == null) return null;
    final out = <String, Object>{};
    for (final entry in properties.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key.startsWith('\$')) continue;
      if (_isDenylisted(key)) continue;
      final enumValues = schema[key];
      if (enumValues != null) {
        if (value is String && enumValues.contains(value)) {
          out[key] = value;
        }
        continue;
      }
      if (_globalKeys.contains(key)) {
        final globalEnum = _globalEnumValues[key];
        if (globalEnum != null) {
          if (value is String && globalEnum.contains(value)) {
            out[key] = value;
          }
        } else if (key == 'premium') {
          if (value is bool) out[key] = value;
        } else if (_isShapedGlobalValue(key, value)) {
          out[key] = value;
        }
      }
      // Anything else is not on the allowlist: dropped.
    }
    return out;
  }

  /// beforeSend second-pass scrub (ANALYTICS_EVENTS.md §1.4
  /// layer 3; the SDK's BeforeSendCallback shape in pinned
  /// posthog_flutter 5.58.4: a function taking a PostHogEvent and
  /// returning a FutureOr of it, or null to drop). Drops any
  /// event whose name is not in the enum — including
  /// SDK-originated events that bypass the
  /// wrapper — strips every non-allowlisted property, drops `$ip`,
  /// sets `$geoip_disable`, and removes all person properties
  /// ($set / $set_once can never ride an event).
  static PostHogEvent? scrubEvent(PostHogEvent event) {
    final clean = validateProperties(
        event.event, event.properties ?? const <String, Object>{});
    if (clean == null) return null;
    event.properties = {...clean, '\$geoip_disable': true};
    event.userProperties = null;
    event.userPropertiesSetOnce = null;
    return event;
  }

  /// The `duration_bucket` enum value for a sync run's elapsed
  /// time — buckets only, never a raw duration.
  static String durationBucket(Duration elapsed) {
    if (elapsed < const Duration(seconds: 1)) return 'lt_1s';
    if (elapsed < const Duration(seconds: 5)) return '1_5s';
    if (elapsed < const Duration(seconds: 30)) return '5_30s';
    return 'gt_30s';
  }

  /// The production version source (Juno enum ruling §4.1): the
  /// platform's own record of the shipped build, read through
  /// package_info_plus. Never a hand-maintained literal.
  static Future<({String version, String buildNumber})?>
      _readPackageVersion() async {
    final info = await PackageInfo.fromPlatform();
    return (version: info.version, buildNumber: info.buildNumber);
  }

  static Map<String, Object> _globalProperties() {
    final out = <String, Object>{};
    // os / os_version / language are honestly knowable in pure
    // Dart. app_version / build_number come from the build facts
    // resolved in bootstrap (Juno enum ruling §4.1: a package-info
    // read of the shipped build — never a hand-maintained
    // literal); unresolved → omitted. device_model stays NOT
    // collected (ruling §4.2: a permitted-but-unsent key; no
    // device-info plugin is added to source it) — and, per Vera
    // Finding 2, validateProperties no longer admits it at all,
    // so it cannot ride any event through either layer.
    String? os;
    if (Platform.isAndroid) os = 'android';
    if (Platform.isIOS) os = 'ios';
    if (os != null) {
      out['os'] = os;
      out['os_version'] = Platform.operatingSystemVersion;
    }
    final language = PlatformDispatcher.instance.locale.languageCode;
    if (language.isNotEmpty) out['language'] = language;
    final version = _appVersion;
    if (version != null && version.isNotEmpty) {
      out['app_version'] = version;
    }
    final buildNumber = _buildNumber;
    if (buildNumber != null && buildNumber.isNotEmpty) {
      out['build_number'] = buildNumber;
    }
    // theme (Juno enum ruling §5): the app's ACTUAL selected mode,
    // read through [themeProvider] from the same SettingsStore
    // state the app renders from (stored DARK / LIGHT / SYSTEM →
    // wire dark / light / system). Until the preference has been
    // read the provider is unset and the key is OMITTED — never
    // defaulted to 'dark'.
    final theme = switch (themeProvider?.call()) {
      'DARK' => 'dark',
      'LIGHT' => 'light',
      'SYSTEM' => 'system',
      _ => null,
    };
    if (theme != null) out['theme'] = theme;
    final premium = premiumProvider?.call();
    if (premium != null) out['premium'] = premium;
    return validateProperties('app_opened', out) ?? const {};
  }

  /// Test-only reset between cases.
  @visibleForTesting
  static void resetForTesting() {
    _bootstrapped = false;
    _gateOpen = false;
    _sdkReady = false;
    _sink = null;
    _sdkGate = null;
    _pending.clear();
    premiumProvider = null;
    themeProvider = null;
    _appVersion = null;
    _buildNumber = null;
  }
}
