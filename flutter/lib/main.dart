import 'dart:async';
import 'dart:ui' as ui;

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/analytics_consent.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/bootstrap_batch.dart';
import 'package:tabs_lab/src/data/billing_play_store.dart';
import 'package:tabs_lab/src/data/revenuecat_purchases_store.dart';
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/bandit_preference_store.dart';
import 'package:tabs_lab/src/data/coach_memory_store.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/data/crash_breadcrumb_store.dart';
import 'package:tabs_lab/src/data/crash_reporting.dart';
import 'package:tabs_lab/src/data/first_run_sync.dart';
import 'package:tabs_lab/src/data/reminder_alarm_sync.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart'
    show parseReminderModels;
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/badge_store.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/data/launch_trace.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/foreground_log_retry.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/water_derivation.dart';
import 'package:tabs_lab/src/data/water_log_mirror.dart';
import 'package:tabs_lab/src/data/water_reminders.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/medication_change_event_outbox.dart';
import 'package:tabs_lab/src/data/medication_change_events.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/location_service.dart';
import 'package:tabs_lab/src/data/daily_score_background.dart';
import 'package:tabs_lab/src/data/weekly_report_background.dart';
import 'package:tabs_lab/src/data/daily_score_refresh_owner.dart';
import 'package:tabs_lab/src/data/lean_test_session.dart';
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/migraine_notification.dart';
import 'package:tabs_lab/src/data/refresh_keep_alive.dart';
import 'package:tabs_lab/src/data/daily_summary_open_signal.dart';
import 'package:tabs_lab/src/data/friend_notification_surfacer.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/app_check_service.dart';
import 'package:tabs_lab/src/data/push_token_service.dart';
import 'package:tabs_lab/src/data/report_generation_service.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/labs_gate_verdict_store.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/shorebird_updater.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';
import 'package:tabs_lab/src/data/device_diagnostics_upload.dart';
import 'package:tabs_lab/src/data/widget_sync.dart';
import 'package:tabs_lab/src/features/auth/email_verification_screen.dart';
import 'package:tabs_lab/src/features/auth/login_screen.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/features/settings/report_generation_presenter.dart';
import 'package:tabs_lab/src/features/home/chest_drop_presenter.dart';
import 'package:tabs_lab/src/features/home/intake_logging.dart'
    show resolveIntakeCategoryId;
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_presenter.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_entry_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_presenter.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_video_store.dart';
import 'package:tabs_lab/src/features/home/daily_score_screen.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/shell/tablet_content_shell.dart';
import 'package:tabs_lab/src/features/tools/community_screen.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';
import 'package:tabs_lab/src/data/onboarding_resume_gate.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_flow.dart';
import 'package:tabs_lab/src/features/onboarding/post_onboarding_notification_card.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_overlay.dart';
import 'package:tabs_lab/src/features/onboarding/welcome_screen.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/app_background.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';
import 'package:tabs_lab/src/theme/theme_mode_controller.dart';
import 'package:sentry_flutter/sentry_flutter.dart'
    show SentryWidgetsFlutterBinding;

/// Crash-tracking bootstrap (Juno Ruling 2026-10-27, Ruling 4):
/// `main` delegates to [CrashReporting.run], which installs the
/// global error handlers and — only when a DSN was injected at
/// build time via --dart-define=SENTRY_DSN — initialises Sentry
/// around the existing bootstrap in [_bootstrap]. With an empty
/// DSN the SDK is never initialised and the app runs identically
/// (local debugPrint handlers only). See crash_reporting.dart.
Future<void> main() async {
  if (TabsEnvironment.isStaging || !TabsEnvironment.validBuild) {
    // Validate the separate Android package and exact route before touching
    // credentials, caches, diagnostics, or Firebase. No production fallback.
    SentryWidgetsFlutterBinding.ensureInitialized();
    var valid = false;
    if (TabsEnvironment.isStaging && TabsEnvironment.validBuild) {
      try {
        final package = await const MethodChannel('com.notel.notel/app_info')
            .invokeMethod<String>('getPackageName')
            .timeout(const Duration(seconds: 3));
        valid = package == TabsEnvironment.stagingPackage;
      } catch (_) {}
    }
    if (!valid) {
      runApp(const MaterialApp(
        home: Scaffold(body: Center(child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Tabs Staging configuration is not approved. No connection was opened.'),
        ))),
      ));
      return;
    }
    // Staging intentionally does not initialize production crash reporting.
    await _bootstrap();
    return;
  }
  await CrashReporting.run(_bootstrap);
}

/// Decodes the opening's note logo before the first frame. Silent and
/// bounded: any failure, or a decode slower than 300ms, just leaves
/// the opening to decode it the way it always did.
Future<void> _precacheOpeningLogo() async {
  try {
    final stream = const AssetImage(openingLogoAsset)
        .resolve(ImageConfiguration.empty);
    final done = Completer<void>();
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (image, synchronous) {
        if (!done.isCompleted) done.complete();
      },
      onError: (error, stack) {
        if (!done.isCompleted) done.complete();
      },
    );
    stream.addListener(listener);
    await done.future.timeout(const Duration(milliseconds: 300),
        onTimeout: () {});
    stream.removeListener(listener);
  } catch (_) {
    // A warm cache is an optimisation, never a requirement.
  }
}

Future<void> _bootstrap() async {
  // Round 60 — launch timeline starts here (see launch_trace.dart;
  // in-memory only, printed only under --dart-define=LAUNCH_TRACE).
  LaunchTrace.instance.mark(LaunchTrace.processStart);
  // Round 16 — warm the home-data cache before the first frame so a
  // cold start shows last-known numbers instantly instead of "--".
  // Never throws; a missing/corrupt cache just starts empty.
  // SentryWidgetsFlutterBinding is the Sentry-aware binding; when
  // the SDK was initialised by CrashReporting.run this is the
  // binding its integrations expect, and with no DSN it behaves as
  // the plain WidgetsFlutterBinding.
  SentryWidgetsFlutterBinding.ensureInitialized();
  // Shorebird Code Push (Dec 14, 2026) — fire-and-forget updater
  // initialization. Default auto-update stays on (shorebird.yaml sets
  // no auto_update key); this never blocks startup and is a no-op on
  // builds not produced by Shorebird's Flutter fork. See
  // lib/src/data/shorebird_updater.dart.
  if (!TabsEnvironment.isStaging) initShorebirdUpdater();
  // Round 19c fix (Vera BLOCKING 1) — account-bound warm: read the
  // stored session account first, and warm each cache against it.
  // A blob owned by a different account (or by no recorded account)
  // is dropped inside warmFromDisk instead of loaded, so a cold
  // start can never seed one account's rows into another's session.
  // The login-success hook enforces the same check again. Never
  // throws; an unreadable session just warms unbound.
  ({String? email, String? userId})? bootstrapSession;
  try {
    final sessionStore = SessionStore();
    final email = await sessionStore.readEmail();
    String? userId;
    try {
      userId = await sessionStore.readUserId();
    } catch (_) {
      // Fail-soft: an unreadable account ID must not discard a readable email.
    }
    bootstrapSession = (email: email, userId: userId);
  } catch (e, st) {
    // C7 allowlisted call site (CRASH_REPORTING_CALLSITES.md #1):
    // type + static message only — the store error can embed the
    // stored value, which is account data.
    CrashReporting.captureError(e,
        stackTrace: st, staticMessage: 'bootstrap session read failed');
    // Let restore retry a failed read. A successful null read is final.
  }
  final sessionEmail = bootstrapSession?.email;
  // Account-bound caches warm before the first frame. Independent
  // local settings and bounded Firebase startup share that wait.
  await runBootstrapBatch(
    initializeFirebase: PushBootstrap.initialize,
    firebaseAvailable: () => PushBootstrap.isAvailable,
    activateAppCheck: AppCheckService.activate,
    warm: () async {
      await Future.wait([
        HomeDataCache.instance.warmFromDisk(currentEmail: sessionEmail),
        // Owner-gate revision (Dec 9, 2026): the Heart cache
        // warms pre-frame only under a KNOWN account. A warm
        // run with no known account (the session-email read
        // failed or resolved null) adopts an owned blob
        // unchecked, and a restore that later recovers a
        // different account would find the residue already in
        // memory. With no account known the cache stays
        // unwarmed here; the restore claims and the screens'
        // own bound warms resolve it under the recovered
        // account instead (Vera COLDOPEN NO SIGN).
        if (sessionEmail != null)
          HeartDataCache.instance.warmFromDisk(currentEmail: sessionEmail),
        // Round 19c — same warm for Quick Log: cold starts seed last-known
        // categories / recents / count / membership instead of skeletons.
        QuickLogCache.instance.warmFromDisk(currentEmail: sessionEmail),
        // Offline-streak package (Dec 19, 2026): the offline copy of
        // the last pull, the offline habit check-in queue, and the
        // completion journal. Owner-bound like the caches above.
        OfflineSyncSnapshot.instance.warmFromDisk(currentEmail: sessionEmail),
        HabitLogOutbox.instance.warmFromDisk(currentEmail: sessionEmail),
        SummaryCompletionJournal.instance
            .warmFromDisk(currentEmail: sessionEmail),
        // R70 fix pass (Vera F1 / Juno C1) — same account-bound warm for
        // the historical health store: a blob owned by a different
        // account is dropped here instead of seeding another account's
        // all-time history + Daily Scores into this session.
        // Owner-gate revision (Dec 9, 2026): same known-account
        // gate as the Heart cache above — no pre-frame warm
        // under an unknown account (Vera VITALS NO SIGN).
        if (sessionEmail != null)
          HealthHistoryStore.instance.warmFromDisk(currentEmail: sessionEmail),
        // Optimistic logging (Oct 27, 2026) — same account-bound warm
        // for the log-entry outbox: entries staged locally but not yet
        // pushed (including by a session the OS killed mid-push) are in
        // memory before the first frame, ready to overlay the first
        // pull and retry on the first sync trigger.
        LogEntryOutbox.instance.warmFromDisk(currentEmail: sessionEmail),
        // Workout sync (Nov 27, 2026) — same account-bound warm for
        // the workout link/tombstone store: a previous account's
        // links must never suppress or resurrect this account's
        // workouts, and the tombstones must be in memory before the
        // first capture can create entries.
        WorkoutSyncStore.instance.warmFromDisk(currentEmail: sessionEmail),
        // Background Health Sync (Dec 1, 2026) — same account-bound
        // warm for the HC coverage store: the due-days pass reads
        // its marks from memory, so they must be loaded (and
        // owner-checked) before the first capture can run.
        HcCoverageStore.instance.warmFromDisk(currentEmail: sessionEmail),
        // Runs tool (Nov 29, 2026) — same account-bound warm for the
        // local-only runs store: a previous account's imported runs
        // must never surface in this session, and the tombstoned
        // windows must be in memory before the first workout sync
        // consults them.
        RunStore.instance.warmFromDisk(currentEmail: sessionEmail),
        // Water intake (Dec 5, 2026) — same account-bound warm for the
        // local water store: a previous account's drinks and goal must
        // never seed this session (Home's water row reads it on the
        // first frame).
        WaterStore.instance.warmFromDisk(currentEmail: sessionEmail),
        // Home First-Paint package (Nov 24, 2026) — same account-bound
        // warm for the Today Summary cache: its card seed reads memory
        // only, so without this the disk blob could never paint on a
        // cold start (PROFILE.md §1). The warm enforces the blob's
        // ownerEmail stamp against the session account inside
        // TodaySummaryCache.load — a foreign blob is wiped, never
        // seeded.
        TodaySummaryCache.instance.warmFromDisk(currentEmail: sessionEmail),
        // Bandit cosmetics cold-start fix (Nov 29, 2026) — same
        // account-bound warm for the cosmetics hydration blob: the
        // equipped Bandit/chair/book look from the last adopted
        // profile payload is seeded into CosmeticsService BEFORE the
        // first frame, so a cold start paints the real look instead
        // of the defaults while the profile pull is still in flight.
        // Local read first, never throws; a foreign-blob wipe may queue a recovery refresh.
        CosmeticsService.instance.hydrateFromDisk(
          currentEmail: sessionEmail,
          currentAccountId: bootstrapSession?.userId,
        ),
      ]);
      LaunchTrace.instance.mark(LaunchTrace.cachesWarmed);
    },
    load: [
      () async {
        // Dev-only app background override (Nov 19, 2026): load the
        // persisted device-local hex into the background token BEFORE
        // the first frame, so a device a dev re-skinned starts on the
        // chosen color with no flash of the default. Local prefs only
        // (SettingsStore) — never synced. Never throws: an unreadable
        // store resolves to the shipped default.
        try {
          await AppBackgroundController.instance.load();
        } catch (_) {
          // Keep the default already in the token; the app must start
          // identically without the override.
        }
      },
      () async {
        // Theme-mode package (Nov 27, 2026): load the persisted theme
        // mode BEFORE the first frame, next to the background load
        // above — a LIGHT/SYSTEM value stored before the Oct 2026
        // disabling takes effect on this first launch, with the
        // matching NotelColors palette already selected, so there is
        // no dark flash. Never throws (the controller's load resolves
        // unreadable stores to DARK, the shipped default).
        try {
          await ThemeModeController.instance.load();
          // Analytics `theme` global (Juno enum ruling, Nov 28, 2026,
          // §5): wire the provider only AFTER the stored preference has
          // been read, so the key is omitted — never defaulted — before
          // that read. The provider reads the controller's live mode,
          // which the Settings Appearance picker keeps current through
          // applyMode, so captures always carry the actual selection.
          Analytics.themeProvider = () => ThemeModeController.instance.mode;
        } catch (_) {
          // Keep the dark default already in the tokens.
        }
      },
      () async {
        // Boundary migration (Nov 19, 2026 founder decision): load the
        // persisted Tabs-day cutover BEFORE the first frame, next to
        // the background load above and in the same pattern — every
        // Tabs-day derivation in the app reads this singleton, so it
        // must be settled before any of them runs. On first load under
        // the new build it stamps the first midnight strictly after
        // now (the seam: instants before it keep the legacy 04:00 rule,
        // from it on the Tabs day is the calendar day). Never throws;
        // a failure leaves the legacy derivation, exactly the pre-
        // migration behavior.
        try {
          await TabsDayBoundary.instance.load();
        } catch (_) {
          // Keep the uninitialized (legacy) derivation; the app must
          // start identically without the cutover.
        }
      },
      () async {
        // Optional, explicit versioned consent, bound to the active local
        // auth generation. Native initialization stays hard-disabled pending
        // the separate privacy/activation review.
        try {
          PatternsCacheSession.authChanges.addListener(AnalyticsConsentController.revokeForSessionChange);
          await AnalyticsConsentController().bootstrap();
        } catch (_) {
          // App start continues identically without analytics.
        }
      },
    ],
  );
  // V-1 correction — the ONE app-level notification bootstrap:
  // plugin.initialize for the foreground isolate happens here,
  // once, with the dispatching response callback (score payloads
  // route to the Daily Score tap handler; anything else keeps
  // the reminder service's previous no-op behavior). Both
  // notification services join this initialization instead of
  // initializing on their own — a screen building a fresh
  // reminder service can no longer wipe score tap routing
  // in-session. Fire-and-forget: app start never blocks on it,
  // and a failure leaves the in-flight state cleared so the
  // first service use retries.
  unawaited(() async {
    try {
      await NotificationBootstrap.initialize(
          FlutterLocalNotificationsPlugin());
    } catch (e, st) {
      // Silent to the user: notifications are an enhancement; the
      // app must start identically without them. C7 allowlisted
      // call site (CRASH_REPORTING_CALLSITES.md #2): type + static
      // message only.
      CrashReporting.captureError(e,
          stackTrace: st, staticMessage: 'notification bootstrap failed');
    }
  }());
  // Round 52 — re-publish the widget on EVERY app start, once,
  // unawaited: a signed-in snapshot when a session exists and the
  // warmed cache holds one, the signed-out payload otherwise. This
  // closes the after-update orphan gap (a new build's first launch
  // re-binds a placed widget to current state) and the welcome-route
  // gap (a cold start that never mounts Home still refreshes the
  // widget). Fire-and-forget; WidgetSync never throws.
  unawaited(WidgetSync.republishAppStart(
    hasSession: sessionEmail != null,
    snapshot: HomeDataCache.instance.snapshot,
  ));
  // Device diagnostics upload (Dec 19, 2026): on in the real app only.
  DeviceDiagnosticsUpload.instance.enabled = !TabsEnvironment.isStaging;
  DailyScoreRefreshOwner.instance.onRefreshed = () {
    unawaited(WearCompanionSync.instance.pushToday());
  };
  // Opening logo decode (Dec 23, 2026): the splash's note logo is the
  // first thing the app draws, and an uncached asset decodes and
  // uploads on the frames of its own bloom — the one part of the
  // opening with no slack. Warm it here instead, bounded so a slow or
  // broken asset read can never hold app start; the opening draws it
  // at the same size, so this decode is the one it will use.
  // Crash breadcrumb (Dec 24, 2026): mark this run as in progress and
  // read what the previous one left behind, so the next diagnostics
  // upload can say what the last crash was — and, for a process the
  // system killed, that there was no Dart error at all. Bounded and
  // silent: a slow or failed disk read must not hold the opening.
  unawaited(() async {
    try {
      await CrashBreadcrumbStore.instance
          .markRunning(build: null)
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
  }());
  await _precacheOpeningLogo();
  runApp(
    TabsLabApp(
      bootstrapSession: bootstrapSession == null
          ? null
          : (email: bootstrapSession.email),
    ),
  );
  LaunchTrace.instance.mark(LaunchTrace.runAppCalled);
  unawaited(WearCompanionSync.instance.pushToday());
  WidgetsBinding.instance.addPostFrameCallback((_) {
    LaunchTrace.instance.mark(LaunchTrace.firstFrame);
  });
}

/// Home First-Paint package (Nov 24, 2026) — the ONE app-level
/// [WeatherApiClient] for production. The Round-15 weather cache
/// is per-instance in-memory, and production used to build
/// `const TabsLabApp()` with no client injected, so Home's header
/// load, the weather sheet, and the header GPS upgrade each built
/// a fresh client with an EMPTY cache (PROFILE.md §3.4). This
/// shared instance is the default [TabsLabApp] forwards into
/// [AppFlow] when no client is injected, so the cache survives
/// across header and sheet for the whole process. Tests that
/// inject their own client (here or at [AppFlow]) are unaffected.
final WeatherApiClient sharedWeatherApiClient = WeatherApiClient();

class TabsLabApp extends StatefulWidget {
  /// Injectable for tests; defaults to [sharedWeatherApiClient]
  /// (see its doc) — NOT a fresh client — so production shares one
  /// weather cache app-wide.
  final WeatherApiClient? weatherApi;

  /// Theme-mode package (Nov 27, 2026) — injectable for tests;
  /// defaults to the app-wide [ThemeModeController.instance] the
  /// bootstrap loads before the first frame.
  final ThemeModeController? themeModeController;

  final ({String? email})? bootstrapSession;

  const TabsLabApp({
    super.key,
    this.weatherApi,
    this.themeModeController,
    this.bootstrapSession,
  });

  @override
  State<TabsLabApp> createState() => _TabsLabAppState();
}

/// The app root's theme coordinator (theme-mode package, Nov 27,
/// 2026). Holds the APPLIED mode/brightness — the one the tree is
/// actually rendering — apart from the controller's target, so a
/// mode change can be sequenced as the founder's cross-fade:
///
/// 1. capture the current frame through the root
///    [RepaintBoundary] (the whole UI, every surface — including
///    per-widget `NotelColors` painters a ThemeData-only
///    transition could never fade);
/// 2. flip the [NotelColors] palette + the MaterialApp
///    theme/themeMode in one setState, so the new frame paints
///    complete under the captured image;
/// 3. fade the captured image out over 450ms ease-out, then
///    remove it. The overlay is non-interactive throughout.
///
/// Tap-driven changes and System-driven platform changes take
/// this same path (the controller notifies for both). Reduced
/// motion (MediaQuery.disableAnimations) skips the fade and
/// applies instantly, per the design audit's §8 absolute rule.
/// If a capture genuinely fails, the switch applies without the
/// fade rather than wedging the app on a stale frame.
class _TabsLabAppState extends State<TabsLabApp>
    with SingleTickerProviderStateMixin {
  static const _fadeDuration = Duration(milliseconds: 450);

  late final ThemeModeController _themeController;
  late String _appliedMode;
  late Brightness _appliedBrightness;

  final GlobalKey _boundaryKey = GlobalKey();
  late final AnimationController _fadeController;
  late final Animation<double> _fadeOpacity;
  ui.Image? _fadeImage;
  bool _switchInFlight = false;

  @override
  void initState() {
    super.initState();
    _themeController =
        widget.themeModeController ?? ThemeModeController.instance;
    _appliedMode = _themeController.mode;
    _appliedBrightness = _themeController.resolvedBrightness;
    // The palette must match the applied brightness from the
    // first frame this root ever paints (the bootstrap already
    // selected it for the production controller; an injected
    // controller in tests may not have).
    NotelColors.setBrightness(_appliedBrightness);
    _fadeController = AnimationController(
      vsync: this,
      duration: _fadeDuration,
    );
    _fadeOpacity = Tween<double>(begin: 1, end: 0).animate(
      CurvedAnimation(parent: _fadeController, curve: Curves.easeOut),
    );
    _fadeController.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _fadeImage?.dispose();
        if (mounted) setState(() => _fadeImage = null);
      }
    });
    _themeController.addListener(_onThemeTargetChanged);
    AppBackgroundController.instance.addListener(_onBackgroundChanged);
  }

  @override
  void dispose() {
    _themeController.removeListener(_onThemeTargetChanged);
    AppBackgroundController.instance.removeListener(_onBackgroundChanged);
    _fadeController.dispose();
    _fadeImage?.dispose();
    super.dispose();
  }

  void _onBackgroundChanged() {
    if (mounted) setState(() {});
  }

  void _onThemeTargetChanged() {
    final targetMode = _themeController.mode;
    final targetBrightness = _themeController.resolvedBrightness;
    if (targetMode == _appliedMode &&
        targetBrightness == _appliedBrightness) {
      return;
    }
    if (targetBrightness == _appliedBrightness) {
      // Mode changed but the rendered brightness did not (e.g.
      // DARK -> SYSTEM on a dark device): apply the mode label
      // only — there is nothing to fade.
      setState(() {
        _appliedMode = targetMode;
        _appliedBrightness = targetBrightness;
      });
      return;
    }
    unawaited(_switchWithFade(targetMode, targetBrightness));
  }

  Future<void> _switchWithFade(
      String targetMode, Brightness targetBrightness) async {
    if (_switchInFlight) {
      // A switch is already animating; land on the newest target
      // immediately rather than stacking captures.
      _applySwitch(targetMode, targetBrightness);
      return;
    }
    _switchInFlight = true;
    try {
      final reduceMotion =
          MediaQuery.maybeOf(context)?.disableAnimations ?? false;
      ui.Image? snapshot;
      if (!reduceMotion) {
        snapshot = await _captureFrame();
      }
      if (!mounted) {
        snapshot?.dispose();
        return;
      }
      if (snapshot == null) {
        // Reduced motion, or the capture genuinely failed:
        // apply now (see the class doc).
        _applySwitch(targetMode, targetBrightness);
        return;
      }
      _fadeImage?.dispose();
      _fadeImage = snapshot;
      _applySwitch(targetMode, targetBrightness);
      _fadeController.forward(from: 0);
    } finally {
      _switchInFlight = false;
    }
  }

  void _applySwitch(String mode, Brightness brightness) {
    // Palette first, then the rebuild: the frame the setState
    // paints must already read the new tokens.
    NotelColors.setBrightness(brightness);
    setState(() {
      _appliedMode = mode;
      _appliedBrightness = brightness;
    });
  }

  Future<ui.Image?> _captureFrame() async {
    try {
      final boundary = _boundaryKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final ratio =
          MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;
      // The capture rasterizes the CURRENT (pre-switch) layer
      // tree; nothing has rebuilt yet, so the image is the old
      // theme exactly as the user sees it. The timeout only
      // guards a wedged rasterizer — a miss applies the switch
      // unfaded instead of hanging the app.
      final image = await boundary
          .toImage(pixelRatio: ratio)
          .timeout(const Duration(milliseconds: 250),
              onTimeout: () => throw TimeoutException('theme capture'));
      return image;
    } catch (_) {
      return null;
    }
  }

  ThemeMode get _appliedThemeMode => switch (_appliedMode) {
        'LIGHT' => ThemeMode.light,
        'SYSTEM' => ThemeMode.system,
        _ => ThemeMode.dark,
      };

  @override
  Widget build(BuildContext context) {
    // Dev-only background override (Nov 19, 2026): the app rebuilds
    // its theme when AppBackgroundController notifies, so a change
    // in the Developer Terminal re-skins the base background
    // app-wide immediately, with no restart. With no override the
    // controller's color IS the active palette's background.
    final background = AppBackgroundController.instance.color;
    return MaterialApp(
      title: TabsEnvironment.isStaging ? 'Tabs Staging' : 'Tabs',
      debugShowCheckedModeBanner: false,
      // Round 22 — the app's first theme carried only the slide
      // pageTransitionsTheme (navigation flash fix) and the scaffold
      // background backstop. Round 28 — notelDarkTheme() (see
      // notel_theme.dart) keeps both and adds the full dark
      // ColorScheme + stock-surface sub-themes from the Notel
      // palette, so built-in Material surfaces (date picker, dialogs,
      // menus, snackbars) render dark instead of falling back to the
      // default light theme.
      // Theme-mode package (Nov 27, 2026): the light theme joins
      // as `theme`, the dark theme stays as `darkTheme`, and
      // `themeMode` is the APPLIED mode held by this root (see
      // _TabsLabAppState) — it moves only inside the cross-fade
      // sequence, together with the NotelColors palette flip.
      theme: notelLightTheme(background: background),
      darkTheme: notelDarkTheme(background: background),
      themeMode: _appliedThemeMode,
      // The root presenter's presentation channel (see
      // reportPresentationNavigatorKey): its dialogs must land
      // on THIS navigator.
      navigatorKey: reportPresentationNavigatorKey,
      // Report-generation root presenter (founder bug, Nov 9,
      // 2026): wraps the whole app above its Navigator so a
      // Progress Reports generation that completes while the
      // user is on any other in-app screen presents its share
      // confirmation there (see ReportGenerationPresenter /
      // ReportGenerationService). It renders its child unchanged.
      // Streak-celebration root presenter (founder bug, Nov 21,
      // 2026): wraps the app above its Navigator alongside the
      // report presenter so a Daily Summary completion presents
      // its celebration over whatever surface is current — the
      // Today Summary sheet included — even when Home itself has
      // unmounted, and holds it across a backgrounding until the
      // next foreground (see StreakCelebrationPresenter /
      // StreakCelebrationService). It renders its child unchanged.
      // Theme-mode package: the presenters + Navigator sit inside
      // the root RepaintBoundary the cross-fade captures, and the
      // captured frame overlays them while it fades (see
      // _TabsLabAppState).
      builder: (context, child) => Stack(
        children: [
          RepaintBoundary(
            key: _boundaryKey,
            child: StreakCelebrationPresenter(
              // Friend Streak goes-up presenter (Dec 3, 2026):
              // stage order celebration -> goes-up -> chest; it
              // pushes the goes-up screen on the root navigator
              // once the celebration clears. Renders its child
              // unchanged.
              child: FriendStreakGoesUpPresenter(
              // Chest drop prompt presenter (CHESTS, Nov 26, 2026):
              // presents a fresh chest drop on the root navigator once
              // the streak celebration has cleared (see
              // ChestDropPresenter / ChestDropService). Renders its
              // child unchanged.
              child: ChestDropPresenter(
                // Tabs Wrapped presenter (Dec 2026): stage order
                // celebration -> goes-up -> chest -> Wrapped; it
                // presents the Wrapped viewer once on first open
                // when a payload exists unviewed, and owns the
                // opportunistic device-aggregate upload. Renders
                // its child unchanged.
                child: WrappedPresenter(
                child: ReportGenerationPresenter(
                  service: ReportGenerationService.instance,
                  // Tablet width adaptation: the content shell wraps
                  // the navigator child INSIDE the presenter chain
                  // (and inside the theme cross-fade boundary), so
                  // presenter overlays stay full-screen while routes,
                  // dialogs, sheets and the dock lay out in the
                  // capped, centered column. Below the cap the shell
                  // is layout-identical to no shell at all.
                  child: TabletContentShell(
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
                ),
              ),
              ),
            ),
          ),
          if (TabsEnvironment.isStaging)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 4,
              right: 4,
              child: const IgnorePointer(
                child: Material(
                  color: Color(0xFF882C38),
                  borderRadius: BorderRadius.all(Radius.circular(6)),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    child: Text('STAGING', style: TextStyle(
                      color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                  ),
                ),
              ),
            ),
          if (_fadeImage != null)
            Positioned.fill(
              child: IgnorePointer(
                child: FadeTransition(
                  opacity: _fadeOpacity,
                  child: RawImage(
                    image: _fadeImage,
                    fit: BoxFit.fill,
                  ),
                ),
              ),
            ),
        ],
      ),
      home: AppFlow(
        weatherApi: widget.weatherApi ?? sharedWeatherApiClient,
        bootstrapSession: widget.bootstrapSession,
      ),
    );
  }
}

/// Round 5 app flow: the opening splash runs its own 3900ms timeline
/// (logo bloom, ECG trace, spin-return, fade-out — see SplashScreen),
/// then a 550ms exit (slide-up, easeInCubic, no fade) reveals the
/// welcome screen underneath.
/// Welcome Register -> login screen in register mode;
/// welcome Log In -> login screen in login mode; login back -> welcome.
/// Login "Log In" performs REAL authentication against
/// https://api.jottracker.com (see AuthApiClient); on success the session
/// is stored securely and the user lands on the home screen, which shows
/// a "Logged in as {email}" indicator.
///
/// Round 32 — onboarding. A real REGISTRATION (LoginScreen's
/// onRegisterSuccess) enters [OnboardingFlow] at the consent step —
/// native routes register success to `consent` because the new
/// account has not completed onboarding, while email/Google LOGIN
/// success marks onboarding complete and lands home (native
/// `LoginViewModel`). Cold start layers the same native splash rule
/// over Round 31's session restore: see [_AppFlowState._restoreSession].
class AppFlow extends StatefulWidget {
  /// Test hook: whether an app-open capture is parked behind the
  /// opening splash right now (see `_triggerAppOpenCapture`). True
  /// from the moment a cold start asks for the capture until
  /// `_onOpeningFinished` releases it. Production code never reads
  /// it.
  @visibleForTesting
  static bool debugAppOpenCaptureHeld = false;

  /// Injectable for tests; defaults to the real backend client.
  final AuthApiClient? authApi;

  final bool universalOnboarding;

  /// Release-controlled visual entry; does not change onboarding policy.
  final bool banditWelcome;

  /// Injectable for tests; defaults to flutter_secure_storage.
  final SessionStore? sessionStore;

  /// Injectable for tests; defaults to the real Open-Meteo client.
  final WeatherApiClient? weatherApi;

  /// Injectable for tests; defaults to the real geolocator wrapper.
  final LocationService? locationService;

  /// Injectable for tests; defaults to a real HealthConnectService.
  /// Shared with the connections screen (and future onboarding).
  final HealthConnectService? healthConnectService;

  /// Round 32 — injectable for tests; defaults to secure storage.
  final OnboardingStore? onboardingStore;
  final OnboardingSyncOutbox? onboardingSyncOutbox;

  /// Round 32 — injectable for tests; defaults to a real backend
  /// bound to the flow's session store.
  final TabsBackend? tabsBackend;

  /// Round 32 — injectable for tests; defaults to the real local
  /// notification service (Round 30).
  final ReminderNotificationService? notificationService;

  /// Migraine timer — injectable for tests; defaults to the shared
  /// app-level controller this flow creates in initState.
  final MigraineController? migraineController;

  /// RevenueCat (iOS) — injectable for tests; when provided,
  /// AppFlow uses this service instead of creating its own
  /// RevenueCatAppSync. When null, the real sync is created on
  /// iOS only; on Android nothing is ever created.
  final RevenueCatService? revenueCatService;

  /// An already-resolved bootstrap read, including a missing email.
  final ({String? email})? bootstrapSession;

  const AppFlow(
      {super.key,
      this.authApi,
      this.universalOnboarding =
          const bool.fromEnvironment('TABS_UNIVERSAL_ONBOARDING'),
      this.banditWelcome = const bool.fromEnvironment(
        'TABS_BANDIT_WELCOME',
        defaultValue: bool.fromEnvironment('dart.vm.product'),
      ),
      this.sessionStore,
      this.bootstrapSession,
      this.weatherApi,
      this.locationService,
      this.healthConnectService,
      this.onboardingStore,
      this.onboardingSyncOutbox,
      this.tabsBackend,
      this.notificationService,
      this.migraineController,
      this.revenueCatService});

  @override
  State<AppFlow> createState() => _AppFlowState();
}

enum _FlowStage { welcome, login, resolving, verifyEmail, onboarding, home }

/// VC 100134 — which door entered the verifyEmail stage; the
/// verify-success handler routes each origin to the destination
/// that door would have reached unverified-free.
enum _VerifyOrigin { register, login, restore, preAccountRegister, compactRegister }

class _AppFlowState extends State<AppFlow>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // Opening splash replacement (Dec 1, 2026): the splash runs its
  // own 3900ms internal timeline (see SplashScreen), then this exit
  // sweep slides the emptied splash up and off.
  static const _splashDismissMs = 3900;
  static const _exitMs = 550;

  late final AnimationController _exitController;
  late final Animation<double> _exit;
  bool _splashVisible = true;
  _FlowStage _stage = _FlowStage.welcome;
  bool _restoringStoredSession = true;
  bool _storedSessionReadFailed = false;
  bool _loginIsRegister = true;
  String? _loggedInEmail;

  // Round 32 — onboarding state for this flow (injected in tests).
  late final OnboardingStore _onboardingStore;

  /// The in-flight onboarding owner claim fired by [_onLoginSuccess].
  /// [_resolveLoginRoute] chains its onboarding flag writes
  /// (stamp-fresh / mark-complete) behind this future so a slow
  /// wipe's deletes can never land after them and undo the routing
  /// (Vera race (c), Oct 28, 2026).
  Future<bool>? _onboardingClaim;
  late final TabsBackend _tabsBackend;
  OnboardingStep _onboardingStep = OnboardingStep.consent;

  /// Flow3 — the current session's email-verification state,
  /// captured at login/register success and forwarded to the
  /// membership step's billing gate (defaults verified).
  bool _sessionEmailVerified = true;

  /// VC 100134 — set by whichever path entered the verifyEmail
  /// stage; consumed (and cleared) by the verify-success handler.
  _VerifyOrigin? _verifyOrigin;

  /// Onboarding reorder (Nov 27, 2026) — true while the
  /// onboarding stage is running the PRE-ACCOUNT value flow
  /// (Welcome "Get started" → consent → … → gems, no account yet).
  bool _preAccountMode = false;

  /// True when the login stage was entered from the gems →
  /// register handoff. Registration from here CARRIES the
  /// pre-account answers forward; a login from here WIPES them
  /// (Juno ruling 3). Cleared on any plain Welcome entry/exit.
  bool _loginPreAccountOrigin = false;

  void _goLogin(bool isRegister) {
    setState(() {
      _loginIsRegister = isRegister;
      _loginPreAccountOrigin = false;
      _stage = _FlowStage.login;
    });
  }

  void _goWelcome() {
    setState(() {
      _loginPreAccountOrigin = false;
      _stage = _FlowStage.welcome;
    });
  }

  /// The resume step for a pre-account run, from the persisted
  /// marker: Juno probe (marker past consent with
  /// hasConsented == false routes to CONSENT, never the marked
  /// step), the m1 clamp (past Profile without profile text
  /// clamps to Profile), and the pre-account ceiling (membership
  /// / setupLoading are unreachable pre-account — clamp to gems).
  Future<OnboardingStep> _computePreAccountResumeStep() async {
    try {
      if (!await _onboardingStore.getHasConsented()) {
        return OnboardingStep.consent;
      }
      if (await _onboardingStore.getOnboardingComplete()) {
        return OnboardingStep.consent;
      }
      final marker = await _onboardingStore.getStepMarker();
      if (marker == null) return OnboardingStep.profileSetup;
      if (marker < 0 || marker >= OnboardingStep.values.length) {
        return OnboardingStep.consent;
      }
      var step = OnboardingStep.values[marker];
      if (step.index > OnboardingStep.profileSetup.index) {
        final context = await _onboardingStore.getUserContext();
        if (context.trim().isEmpty) {
          step = OnboardingStep.profileSetup;
        }
      }
      if (step.index >= OnboardingStep.membership.index) {
        step = OnboardingStep.gems;
      }
      return step;
    } catch (_) {
      return OnboardingStep.consent;
    }
  }

  /// Welcome "Get started": enter (or resume) the pre-account
  /// value flow. The 30-day expiry sweep runs first, before any
  /// onboarding screen renders (Juno ruling 3).
  void _enterPreAccountFlow() {
    unawaited(() async {
      try {
        if (await _onboardingStore.isPreAccountExpired()) {
          await _onboardingStore.clearPreAccountState();
        }
      } catch (_) {}
      // Flag provenance (Vera F2 / Juno condition 7): resume is
      // permitted ONLY for a run the in-progress flag actually
      // marks. With the flag ABSENT, any payload already in the
      // store is foreign / unstamped — wipe it and start at
      // Consent BEFORE the flow's first marker write can mint
      // flag=true over it. Flag-present resume is unchanged.
      var flagPresent = false;
      try {
        flagPresent = await _onboardingStore.getPreAccountInProgress();
        if (!flagPresent) {
          await _onboardingStore.clearPreAccountState();
        }
      } catch (_) {}
      final step = flagPresent
          ? await _computePreAccountResumeStep()
          : OnboardingStep.consent;
      if (!mounted) return;
      setState(() {
        _preAccountMode = true;
        _loginPreAccountOrigin = false;
        _onboardingStep = step;
        _stage = _FlowStage.onboarding;
      });
    }());
  }

  /// Gems → Register handoff: the pre-account flow hands off to
  /// the login stage in register mode, flagged as pre-account
  /// origin so LoginScreen shows Juno's disclosures and
  /// _onRegisterSuccess carries the answers forward.
  void _onPreAccountGemsComplete() {
    setState(() {
      _preAccountMode = false;
      _loginPreAccountOrigin = true;
      _loginIsRegister = true;
      _stage = _FlowStage.login;
    });
  }

  /// Pre-account consent decline ("Leave setup"): NO session
  /// exists, so nothing is cleared — return to Welcome (Juno
  /// ruling 4). The post-account decline (_onConsentDecline) is
  /// untouched.
  void _onPreAccountDecline() {
    unawaited(AnalyticsConsentController().setAnonymousChoice(false).then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    if (!mounted) return;
    setState(() {
      _preAccountMode = false;
      _stage = _FlowStage.welcome;
    });
  }

  // Round 29 (minimal, additive): Settings logout / account deletion
  // has already cleared the session and every account-bound cache by
  // the time this fires; return to the welcome flow and drop the
  // in-memory email so no previous-account state can render.
  //
  // Round 32 (additive): also wipe the onboarding store. Native's
  // restartOnboarding (the Settings "Reset Account Status" path)
  // calls clearCredentials() — a FULL DataStore clear — before
  // logging out, so the next account on the device starts onboarding
  // from a clean slate; plain native logout leaves the flags, but a
  // Flutter re-login rewrites them all on success (see
  // _onLoginSuccess / _onRegisterSuccess), so wiping here is
  // outcome-identical and keeps reset behavior exact.
  void _onLogout() {
    AnalyticsConsentController.revokeForSessionChange();
    _foregroundLogRetry.stop();
    _foregroundHabitRetry.stop();
    // Push infrastructure (Dec 3, 2026) — logout token cleanup.
    // The AUTHED unregister runs earlier, in AccountActions.logout
    // (while the session still exists); by the time this funnel
    // runs the session is already cleared, so this call's server
    // DELETE fails silently and its deleteToken() is the operative
    // half — this device stops receiving the prior account's
    // pushes locally regardless. Session expiry reaches here too:
    // same local cleanup, and the server prunes the stale token
    // on FCM's not-registered verdicts.
    unawaited(PushTokenService.instance.unregisterCurrentToken());
    // Billing account-switch hygiene: the app-lifetime billing
    // singleton outlives this account — clear ONLY its error
    // message so a sticky refresh error never renders for the
    // next account (session expiry reaches here via _onLogout).
    _billingSync?.service.resetErrorMessageForAccountChange();
    // RevenueCat twin: clear ONLY its messages, and return the
    // SDK identity to anonymous so the next account never renders
    // under this account's entitlement.
    _revenueCat?.resetMessagesForAccountChange();
    final rcForLogout = _revenueCat;
    if (rcForLogout != null) {
      unawaited(rcForLogout.bindAccount(null));
    }
    unawaited(_onboardingStore.clear());
    // Founder fix (Oct 2026, Vera BLOCKER) — drop this flow's
    // backend pull cache too: TabsBackend.fetchSyncPull serves a
    // 5-minute TTL cache that is NOT keyed by account, so a stale
    // body from the account that just signed out could otherwise
    // answer the NEXT account's login routing (and, after a reset,
    // silently undo it). The resolver also invalidates before
    // reading; this is the defense-in-depth half.
    _tabsBackend.invalidateSyncPull();
    // Labs tile instant-paint (Dec 7, 2026): the persisted Labs
    // DISPLAY verdict is account-bound like the pull cache above —
    // it dies with the session so the next account never inherits
    // this account's tile. (SessionStore.clear() deletes the key
    // too; this is the same defense-in-depth pairing as the pull
    // cache. Display only: clearing it can never lock anyone out.)
    unawaited(LabsGateVerdictStore.shared.clear());
    setState(() {
      _loggedInEmail = null;
      _verifyOrigin = null;
      _preAccountMode = false;
      _loginPreAccountOrigin = false;
      _stage = _FlowStage.welcome;
    });
  }

  // Round 31 — the session store this flow reads for cold-start
  // restore (the injected one in tests, a real one otherwise).
  late final SessionStore _sessionStore;
  late final ForegroundLogRetry _foregroundLogRetry;
  late final ForegroundLogRetry _foregroundHabitRetry;

  // Round 31 — cold-start session restore, native parity
  // (SplashScreen.checkAuthState): stored session PRESENCE alone
  // routes to home. No network validation at startup, and the
  // splash is never blocked on this read — an offline cold start
  // lands in Main with the stored session, and the backend's
  // 401→refresh path (TabsBackend) sorts out token expiry on the
  // first real call. No stored token → current welcome behavior.
  //
  // Round 32 — onboarding gate, layered INSIDE this restore (the
  // restore's mechanics are unchanged: presence check, no network,
  // splash never blocked, welcome-stage guard). Native's full
  // splash rule (SplashScreen.checkAuthState reads loggedIn +
  // onboardingComplete; the MainActivity splash handler then checks
  // hasConsented / introConsultationSeen) routes a signed-in user:
  //   !hasConsented → consent · !introSeen → consultation_intro ·
  //   !onboardingComplete → profile_setup · else → today.
  // The gate applies only when onboarding state exists on this
  // device: a pre-Round-32 stored session has none, and native marks
  // such existing accounts complete (login and pull both set the
  // flag — register was a no-op before Round 32, so every stored
  // session came through login/Google). Legacy sessions therefore
  // keep Round 31's straight-to-home landing and are backfilled
  // complete, instead of dropping an existing user into onboarding.
  // Round 60 — the display-only email read, isolated in its own
  // try/catch (Round 31 fix pass, Vera NIT 2): a storage failure
  // reading it must not abort a restore backed by a valid token, so
  // route on with a null email.
  Future<String?> _readEmailOrNull() async {
    try {
      return await _sessionStore.readEmail();
    } catch (_) {
      return null;
    }
  }

  // RevenueCat identity binding — the stored server account ID,
  // isolated exactly like the email read above (the
  // _readEmailOrNull pattern): a storage failure returns null and
  // the caller SKIPS the bind rather than binding null (which
  // would log the SDK out). The ID is read from the store
  // login_screen.dart just wrote — never from the email.
  Future<String?> _readUserIdOrNull() async {
    try {
      return await _sessionStore.readUserId();
    } catch (_) {
      return null;
    }
  }

  /// The RevenueCat service the membership surfaces consume: the
  /// test-injected instance when AppFlow was given one, otherwise
  /// the app-lifetime sync's service (null until the sync arrives,
  /// and always null on Android).
  RevenueCatService? get _revenueCat =>
      widget.revenueCatService ?? _revenueCatSync?.service;

  /// Binds the RevenueCat identity to the account whose ID
  /// login_screen.dart just persisted. A null read (no ID stored,
  /// or a failed read) skips the bind: the sync's own start read
  /// covers the cold-start case, and binding null here would log
  /// the SDK out on a hiccup.
  Future<void> _bindRevenueCatToStoredAccount() async {
    final rc = _revenueCat;
    if (rc == null) return;
    final userId = await _readUserIdOrNull();
    if (userId == null) return;
    await rc.bindAccount(userId);
  }

  // VC 100134 — the stored verified flag, isolated exactly like
  // the email read above: a throwing read FAILS OPEN (null →
  // treated as verified), so a keystore hiccup can never lock an
  // existing user behind a code screen. Only an explicit stored
  // false gates.
  Future<bool?> _readEmailVerifiedOrNull() async {
    try {
      return await _sessionStore.readEmailVerified();
    } catch (_) {
      return null;
    }
  }

  // The Round 32 onboarding gate as one future, read SEQUENTIALLY
  // by the restore: email read → lean-test bind → pre-claim state
  // capture → onboarding owner claim → this gate, so the gate is
  // derived from POST-wipe state (Vera F1). Local reads only, no
  // network; any failure → Round 31 behavior (hasState false, no
  // resume step, straight home). The three flag reads are
  // independent of each other, so they run in parallel inside
  // the gate (sequential sum → parallel max).
  Future<({bool hasState, OnboardingStep? resumeStep})>
      _readOnboardingGate({bool? knownState}) async {
    try {
      final hasState = knownState ?? await _onboardingStore.hasAnyState();
      if (!hasState) return (hasState: false, resumeStep: null);
      final flags = await Future.wait([
        _onboardingStore.getHasConsented(),
        _onboardingStore.getIntroConsultationSeen(),
        _onboardingStore.getOnboardingComplete(),
      ]);
      // Flow3: the intro step is cut, so consented + incomplete
      // resumes at the persisted step marker when one exists,
      // else at Profile. (The intro-seen flag is still written by
      // the consent step for state coherence.)
      OnboardingStep? resumeStep;
      if (!flags[0]) {
        resumeStep = OnboardingStep.consent;
      } else if (!flags[2]) {
        final marker = await _onboardingStore.getStepMarker();
        if (marker != null && marker >= 0 && marker < OnboardingStep.values.length) {
          var step = OnboardingStep.values[marker];
          // The redesigned profile is optional; preserve it on resume.
          // Keep the legacy minimum for legacy markers.
          if (step.index > OnboardingStep.profileSetup.index &&
              step.index < OnboardingStep.trackingProfile.index) {
            final context = await _onboardingStore.getUserContext();
            if (context.trim().isEmpty) {
              step = OnboardingStep.profileSetup;
            }
          }
          resumeStep = step;
        } else {
          resumeStep = OnboardingStep.profileSetup;
        }
      }
      return (hasState: true, resumeStep: resumeStep);
    } catch (_) {
      // Unreadable flags → Round 31 behavior (home).
      return (hasState: false, resumeStep: null);
    }
  }

  Future<String?> _readLaunchToken() async {
    // A locked or temporarily unavailable keystore is not a sign-out.
    // Retry the read only; never refresh or delete credentials here.
    const readLimit = Duration(seconds: 3);
    try {
      return await _sessionStore.readToken().timeout(readLimit);
    } catch (_) {
      return _sessionStore.readToken().timeout(readLimit);
    }
  }

  Future<void> _restoreSession() async {
    if (_storedSessionReadFailed) {
      setState(() {
        _restoringStoredSession = true;
        _storedSessionReadFailed = false;
      });
    }
    try {
      // Onboarding reorder — the pre-account 30-day expiry sweep
      // runs on EVERY launch, before any onboarding screen can
      // render, token or not (Juno ruling 3).
      try {
        if (await _onboardingStore.isPreAccountExpired()) {
          await _onboardingStore.clearPreAccountState();
        }
      } catch (_) {}
      final token = await _readLaunchToken();
      if (!mounted || _stage != _FlowStage.welcome) return;
      if (token == null || token.trim().isEmpty) {
        // No session: a live pre-account run resumes where it
        // left off (marker + Juno probe + m1 clamp, computed by
        // _computePreAccountResumeStep). Anything else keeps the
        // fresh-install welcome behavior.
        try {
          if (await _onboardingStore.getPreAccountInProgress()) {
            final step = await _computePreAccountResumeStep();
            if (!mounted || _stage != _FlowStage.welcome) return;
            setState(() {
              _preAccountMode = true;
              _onboardingStep = step;
              _stage = _FlowStage.onboarding;
            });
          } else {
            // Flag provenance (Vera F2 / Juno condition 7): with
            // the in-progress flag ABSENT, any payload in the
            // store is foreign / unstamped — wipe it here, before
            // any onboarding screen can render, so a later Get
            // started can never mint the flag over it or carry
            // it into a new account. The app stays at Welcome.
            // Signed-out resumable steps were stamped for an account.
            // Keep them private until the next login's owner check.
            final keepOwnedStep = widget.universalOnboarding &&
                await _onboardingStore.hasOwnedStepMarkerAtOrAfter(
                  OnboardingStep.trackingProfile.index);
            if (!keepOwnedStep) await _onboardingStore.clearPreAccountState();
          }
        } catch (_) {}
        return;
      }
      // Push infrastructure (Dec 3, 2026) — session-restore token
      // registration: a stored session exists, so this device's
      // FCM token (re)registers against it. Fire-and-forget and
      // failure-silent (PushTokenService retries at the next
      // start); the restore's presence-only rule is unchanged —
      // this is a registration POST, not a validation.
      // Staging has restricted signup credentials. Read the recorded
      // proof state before running any signed-in startup work; a missing
      // flag is not authority to use a staging account's product data.
      final stageVerified = TabsEnvironment.isStaging
          ? await _sessionStore.readEmailVerified()
          : null;
      if (TabsEnvironment.isStaging && stageVerified == null) {
        if (mounted && _stage == _FlowStage.welcome) {
          setState(() {
            _sessionEmailVerified = false;
            _stage = _FlowStage.login;
          });
        }
        return;
      }
      if (!TabsEnvironment.isStaging || stageVerified == true) {
        unawaited(PushTokenService.instance.registerCurrentToken());
      }
      // The email read is isolated (see _readEmailOrNull). A token
      // read failure instead leaves the session intact and retryable.
      //
      // Restore order is SEQUENTIAL: email read → lean-test bind →
      // pre-claim state capture → onboarding owner claim →
      // onboarding gate. Session validation remains exactly what
      // Round 31 made it: stored-session PRESENCE only, no network
      // round-trip at launch, ever.
      final bootstrapSession = widget.bootstrapSession;
      final email = bootstrapSession == null
          ? await _readEmailOrNull()
          : bootstrapSession.email;
      final accountId = await _readUserIdOrNull();
      // Phase 1 item 6 (F2): bind the lean-test store's owner from
      // the restored session BEFORE any home landing can load,
      // retry, or serve a lean session. The binding is
      // SYNCHRONOUS (bindOwner): from this line, every store gate
      // compares against this owner, so a surviving blob from a
      // different account can never be served unbound. The bind
      // itself awaits no storage channel future. (Combine note:
      // placed at the first point the restored email is known,
      // ahead of the onboarding owner claim below — the two stores
      // are independent, and F2's earliest-bind ordering governs
      // for the lean-test store.)
      if (email != null) {
        LeanTestSessionStore.instance.bindOwner(email);
      }
      // Vera F1 (Oct 28, 2026): owner enforcement BEFORE the gate.
      // A cold-start restore never passes through the login/register
      // funnels, so without this claim a previous account's (or an
      // older build's) onboarding state resumed and prefilled under
      // this session — the founder seed class, reachable with no
      // login event in the process. The claim is awaited and the
      // gate is derived from POST-wipe state; the Round 60
      // email ∥ gate concurrency yields to that ordering. The
      // legacy decision keeps keying on PRE-claim state: the claim
      // stamps the owner key even on an empty store, which would
      // otherwise masquerade as Round 32 state and drop a legacy
      // session into onboarding. A null email makes the claim a
      // no-op (the house fail-open pattern).
      final claim = await _onboardingStore.claimForRestore(email);
      final hadStateBeforeClaim = claim.hadState;
      // Lab (streak screen package, Nov 4, 2026): same restore-claim
      // enforcement for the local streak record. UNAWAITED, like
      // every other cache claim: the claim stamp and any in-memory
      // wipe run synchronously inside the call, and the disk-side
      // enforcement completes in the background — a real platform
      // channel must never be awaited in this funnel (it stalls
      // fake-async-driven flows; the harness deadlock lesson).
      unawaited(StreakStore.instance.clearIfOwnerMismatch(email));
      unawaited(GemService.instance.clearIfOwnerMismatch(email));
      unawaited(CosmeticsService.instance.clearIfOwnerMismatch(
        email,
        accountId: accountId,
      ));
      unawaited(BadgeService.instance.clearIfOwnerMismatch(email));
      unawaited(MedicationChangeEventOutbox.instance.clearIfOwnerMismatch(email));
      // C-08: same restore-claim enforcement for the pending
      // onboarding-sync outbox — a previous account's staged
      // finalize payload is dropped unsent here, before the
      // gate routes anywhere.
      unawaited(OnboardingSyncOutbox.instance.clearIfOwnerMismatch(email));
      // Workout sync (Nov 27, 2026): same restore-claim
      // enforcement for the workout link/tombstone store — a
      // cold-start restore never passes through the login funnel,
      // so without this claim a previous account's links could
      // suppress this session's workout sync.
      unawaited(WorkoutSyncStore.instance.clearIfOwnerMismatch(email));
      // Background Health Sync (Dec 1, 2026): same restore-claim
      // enforcement for the HC coverage store — a previous
      // account's coverage marks must never close this
      // session's due days.
      unawaited(HcCoverageStore.instance.clearIfOwnerMismatch(email));
      // Runs tool (Nov 29, 2026): same restore-claim enforcement
      // for the local-only runs store.
      unawaited(RunStore.instance.clearIfOwnerMismatch(email));
      // Water intake (Dec 5, 2026): same restore-claim enforcement
      // for the local water store.
      unawaited(WaterStore.instance.clearIfOwnerMismatch(email));
      // Owner-gate revision (Dec 9, 2026): same restore-claim
      // enforcement for the Heart cache and the health history
      // store — both warm pre-frame, and a bootstrap warm that
      // ran with no known account can leave a previous account's
      // data in memory; the restore that recovers THIS account
      // must claim both before the shell mounts and any screen
      // seeds from them (Vera COLDOPEN/VITALS NO SIGNs).
      unawaited(HeartDataCache.instance.clearIfOwnerMismatch(email));
      unawaited(HealthHistoryStore.instance.clearIfOwnerMismatch(email));
      unawaited(
          KnowledgeExtractionStore.instance.clearIfOwnerMismatch(email));
      // Patterns surface (Dec 2026): the outcome-tab snapshot holds
      // named health aggregates — account-bound like its siblings.
      unawaited(PatternsCacheSession.claim(email));
      // VC 100134 — verification gate, AFTER the owner claims and
      // BEFORE the onboarding gate is consulted for routing: an
      // explicitly-unverified stored session restores INTO the
      // verify stage. Absent/null (every legacy session) and a
      // throwing read both pass through as verified.
      final storedVerified = TabsEnvironment.isStaging
          ? stageVerified
          : await _readEmailVerifiedOrNull();
      final hasState = hadStateBeforeClaim;
      final resumeStep = hasState
          ? (await _readOnboardingGate(knownState: claim.hasState)).resumeStep
          : null;
      // If the user already moved past welcome (or the widget is
      // gone), the restore has nothing to do.
      if (!mounted || _stage != _FlowStage.welcome) return;
      LaunchTrace.instance.mark(LaunchTrace.sessionRestored);
      if (storedVerified == false) {
        // Park on the code screen. NONE of the home-landing side
        // effects run (no first-run resync, no app-open capture,
        // no flushes) — they fire only on home landings, so the
        // stage gate suppresses them for free. Post-verify routing
        // re-consults the onboarding gate (see
        // _onVerificationSuccess).
        setState(() {
          _loggedInEmail = email;
          _sessionEmailVerified = false;
          _verifyOrigin = _VerifyOrigin.restore;
          _stage = _FlowStage.verifyEmail;
        });
        return;
      }
      if (!hasState) {
        // Legacy (pre-Round-32) session: backfill the flags complete,
        // mirroring native's login/pull marking (see the header).
        unawaited(_backfillLegacyOnboarding());
      }
      if (resumeStep != null) {
        // Native fires pullAllData in the background for a signed-in
        // cold start (SplashViewModel); its profile handling can
        // mark onboarding complete server-side truth — reconcile the
        // local flag for the NEXT launch (native does not re-route
        // mid-onboarding either).
        unawaited(_reconcileOnboardingFromServer());
        setState(() {
          _loggedInEmail = email;
          _onboardingStep = resumeStep;
          _stage = _FlowStage.onboarding;
        });
      } else {
        setState(() {
          _loggedInEmail = email;
          _stage = _FlowStage.home;
        });
        // TAKEOVER Phase 4 — a restored session landing home is a
        // first run after install/update until proven otherwise:
        // rebuild the reminder schedules once (see _kickFirstRunResync).
        _kickFirstRunResync();
        // App-open sync: a cold start landing home is an app open.
        unawaited(_triggerAppOpenCapture());
        // R4: re-seed the Connected Apps identity flags from the
        // profile pull's server truth (restore has no auth
        // response to seed from).
        unawaited(_seedIdentityFromProfilePull());
      }
    } catch (_) {
      // Don't mount sign-in on a failed read of an existing session.
      if (mounted && _stage == _FlowStage.welcome) {
        _storedSessionReadFailed = true;
      }
    } finally {
      if (mounted) setState(() => _restoringStoredSession = false);
    }
  }

  // R4 (Wrapped package, Dec 2026) — session-restore / login
  // identity seeding: the restore path has no auth response, so
  // the Connected Apps flags re-seed from the profile pull, which
  // carries the server truth (SettingsProfileData.googleConnected
  // / appleConnected). A field the pull does not carry is unknown
  // and keeps the current local flag (never false). Best-effort;
  // never blocks routing.
  Future<void> _seedIdentityFromProfilePull() async {
    try {
      final body = await _tabsBackend.fetchSyncPull();
      if (body == null) return;
      final data = SettingsProfileData.fromPull(body);
      await SettingsStore().seedIdentityFlags(
        googleConnected: data.googleConnected,
        appleConnected: data.appleConnected,
      );
    } catch (_) {}
  }

  // Round 32 — marks a pre-onboarding stored session complete, the
  // same end state native reaches via LoginViewModel.login (sets
  // onboardingComplete) and SyncManager.pullAllData (sets it when the
  // server profile says so, or when entries/categories exist).
  Future<void> _backfillLegacyOnboarding() async {
    try {
      await _onboardingStore.setHasConsented(true);
      await _onboardingStore.setIntroConsultationSeen(true);
      await _onboardingStore.setOnboardingComplete(true);
    } catch (_) {}
  }

  // Round 32 — background server reconciliation for a resumed
  // onboarding (native: SplashViewModel fires pullAllData when
  // logged in; SyncManager.pullAllData sets onboardingComplete=true
  // when the pulled profile has onboardingComplete=true, or when the
  // account already has entries/categories). Local-flag only; the
  // current routing decision is never revisited mid-flow.
  Future<void> _reconcileOnboardingFromServer() async {
    try {
      final body = await _tabsBackend.fetchSyncPull();
      if (body == null) return;
      final profile = body['profile'];
      // Founder fix (Oct 2026): an EXPLICIT server false is
      // authoritative — it means a reset account (Settings → Reset
      // Account Status) or an account still mid-onboarding. The
      // has-data heuristic below must not silently mark such an
      // account complete behind its back on a cold start, or a
      // reset user who pauses mid-setup would never finish it.
      if (profile is Map && profile['onboardingComplete'] == false) {
        return;
      }
      final serverComplete =
          profile is Map && profile['onboardingComplete'] == true;
      final entries = body['entries'];
      final categories = body['categories'];
      final hasData = (entries is List && entries.isNotEmpty) ||
          (categories is List && categories.isNotEmpty);
      if (serverComplete || hasData) {
        await _onboardingStore.setOnboardingComplete(true);
      }
    } catch (_) {}
  }

  // Round 31 — a definitive refresh failure discovered later by any
  // TabsBackend call. The backend wrapper has ALREADY cleared the
  // SessionStore (it is the single layer responsible for that);
  // here we only drop the account-bound in-memory caches and route
  // back to welcome via the existing logout mechanics.
  void _onSessionExpired() {
    _foregroundLogRetry.stop();
    _foregroundHabitRetry.stop();
    unawaited(HomeDataCache.instance.clear());
    unawaited(QuickLogCache.instance.clear());
    // Optimistic logging (F2): unconfirmed log entries are
    // account-bound health data, but session expiry must not
    // silently destroy them — the session is dead, so no push is
    // possible, yet the entries were never confirmed by the server.
    // The owner-bound blob is RETAINED: the same account's next
    // sign-in restores and flushes its own pending entries, and a
    // different account's sign-in drops them via the login
    // owner-mismatch wiring below before they can render or push.
    unawaited(LogEntryOutbox.instance.retainUnconfirmed());
    // R70 fix pass (Vera F1 / Juno C1) — the historical health store
    // is account-bound too: session expiry leaves none of the expired
    // account's all-time history or Daily Scores on device.
    unawaited(HealthHistoryStore.instance.clear());
    // Background Health Sync (Dec 1, 2026): the HC coverage
    // marks are account data too — session expiry leaves none
    // of the expired account's watermarks on device.
    unawaited(HcCoverageStore.instance.clear());
    // Daily Score server sync (Oct 28, 2026): the pending-push
    // queue is owner-stamped account data too — session expiry
    // wipes it, and its generation bump aborts any in-flight
    // hydration so wiped scores cannot be resurrected by a merge
    // that was already on the wire.
    unawaited(DailyScoreSync.instance.clear());
    // H1-07 — the medication change-event outbox is deliberately
    // NOT cleared here. Unlike Daily Scores (which are wiped
    // with the history store above, leaving a retained queue as
    // the only surviving copy), staged medication change events
    // exist NOWHERE else locally: wiping them on session expiry
    // would silently lose transitions the server never received
    // — the exact H1-07 loss. The owner-stamped blob is RETAINED
    // (the LogEntryOutbox treatment directly above): the same
    // account's next sign-in flushes its own staged events, and
    // a different account's sign-in drops them unsent via the
    // login owner-mismatch wiring below before any flush runs.
    // Explicit logout / account deletion DOES clear it, via
    // AccountActions.
    // C-08 — the onboarding-sync outbox is likewise deliberately
    // NOT cleared here: its staged categories/profile payload
    // exists nowhere else locally (the finalize posts failed),
    // so an expiry wipe would recreate the exact C-08 loss. The
    // owner-stamped blob is RETAINED: the same account's next
    // sign-in flushes it (merge-safely), and a different
    // account's sign-in drops it unsent via the owner-mismatch
    // wiring. Explicit logout RETAINS it too when its bounded
    // flush cannot confirm delivery (AccountActions); only
    // account deletion clears it.
    // Refresh-scope fix (Oct 20, 2026): the app-scoped Daily
    // Score refresh owner's pending outcomes are in-memory only,
    // but they are account-bound too — session expiry drops them
    // (and invalidates any in-flight refresh) alongside the store.
    DailyScoreRefreshOwner.instance.clear();
    // Session-cache fix (Oct 30, 2026): the Weekly Snapshot
    // app-session cache is account-bound too — session expiry drops
    // it like the other home caches (memory-only, synchronous).
    WeeklySnapshotCache.instance.clear();
    // Perf package (Nov 2, 2026): the Heart series cache is
    // account-bound too and, unlike its sibling caches, was only
    // cleared on explicit logout (AccountActions) and on
    // owner-mismatch at login — a session expiry left the expired
    // account's heart series (and its new per-date freshness
    // stamps) on device. Clear it here like the others.
    unawaited(HeartDataCache.instance.clear());
    // Vera R35 re-review HIGH 2: the Today Summary stores are
    // account-bound too — a session expiry must leave none of the
    // expired account's summary on device (R29b standard). Each
    // clear is independently best-effort, like the two above.
    unawaited(TodaySummaryCache.instance.clear());
    unawaited(TodayPlanStore.instance.clear());
    // Round 55: coach memory is account-bound too — session expiry
    // wipes it like the other caches.
    unawaited(CoachMemoryStore.instance.clear());
    unawaited(BanditPreferenceStore.instance.clearDevice().catchError((Object _) {
      // The store retries the pending wipe before its next access.
    }));
    // Audit 4e: migraine attack records are account-bound too —
    // session expiry wipes them like the other stores.
    unawaited(MigraineAttackStore.instance.clear());
    // Phase 1 item 6 (F1): the lean-test session is account-bound
    // too — but a completed-pending lean result gets the outbox's
    // treatment directly above, not a wipe: when the blob holds a
    // pending entry, the owner-bound blob is RETAINED (the same
    // account's next sign-in retries its pending entry; a
    // different account's sign-in drops it via owner mismatch
    // before any load or retry can serve it). With no pending
    // entry, retainUnconfirmed falls through to the ordinary wipe.
    unawaited(LeanTestSessionStore.instance.retainUnconfirmed());
    // Vera 4e follow-up: expiry mid-attack must not orphan the
    // ongoing notification; its tap would load a wiped store.
    unawaited(LocalMigraineNotifier.cancelPostedAttack());
    // Round 65: cached extracted document text is account-bound too.
    unawaited(KnowledgeExtractionStore.instance.clear());
    // Wrapped video on-device persistence (Dec 28, 2026): account-bound
    // local media — session expiry deletes the local copy too.
    unawaited(WrappedVideoStore.instance.clear());
    // SessionStore.clear invalidates the epoch and wipes both blobs before
    // the expiry callback. Drop the shell's cached view of the session too.
    PatternsCacheSession.forget();
    // Correction round (Juno C2): the SettingsStore counter-delete
    // TOMBSTONES are account-bound too, and this path previously
    // never touched SettingsStore — a forced expiry left the
    // expired account's tombstone keys on device, where an
    // email-less surface (Research → Settings) could read them
    // against a different account. Targeted wipe of just the two
    // tombstone keys: session expiry must not reset the device's
    // theme / nav preferences (the full SettingsStore.clear runs
    // on explicit logout / account deletion via AccountActions).
    unawaited(SettingsStore().clearDeletedCounterIds());
    // Founder seed findings (Oct 28, 2026): the same targeted-wipe
    // logic covers the SettingsStore account-identity keys (Google
    // account / calendar emails + connected flags, report
    // appointment prefs) — a forced expiry previously left them on
    // device for the next account's Settings → Connected Apps to
    // display. Device-level preferences stay, exactly as with the
    // tombstones above.
    unawaited(SettingsStore().clearAccountIdentity());
    // Round 52 — single widget-clear funnel: HomeDataCache.clear()
    // above IS the widget clear (it fire-and-forgets
    // WidgetSync.clear()); the Round 50 duplicate explicit call
    // here was removed so session expiry requests exactly ONE
    // widget update end-to-end.
    if (!mounted) return;
    _onLogout();
  }

  // Round 5: real login succeeded — the session is already in secure
  // storage (LoginScreen handles that); record the email for the home
  // indicator and navigate.
  //
  // Round 19c fix (Vera BLOCKING 1): BEFORE the shell can mount, drop
  // any cached snapshot owned by a different account. The memory wipe
  // inside clearIfOwnerMismatch runs synchronously before its first
  // await, so by the time setState mounts the shell below, a previous
  // account's Quick Log rows / home numbers are already gone and the
  // first frame can only show skeletons / honest empty states. The
  // disk wipe completes in the background. HomeDataCache gets the
  // same clear-on-mismatch for parity (Vera named it in the same
  // fix). Both calls also bind the new account, so subsequent loads
  // stamp their cache blobs with this owner.
  void _onLoginSuccess(String email, bool emailVerified,
      {bool acceptedSignupTerms = false}) async {
    final accountId = await _readUserIdOrNull();
    if (!mounted || _stage != _FlowStage.login) return;
    // Push infrastructure (Dec 3, 2026) — login token
    // registration: the session is already stored (LoginScreen),
    // so this device's FCM token registers against the account.
    // Fire-and-forget; never blocks the routing below.
    unawaited(PushTokenService.instance.registerCurrentToken());
    _sessionEmailVerified = emailVerified;
    // Billing account-switch hygiene: a new account signing in
    // clears ONLY the previous account's billing error message.
    _billingSync?.service.resetErrorMessageForAccountChange();
    // RevenueCat twin: clear the previous account's RC messages,
    // then bind the SDK identity to the account ID the login
    // screen just persisted (never the email).
    _revenueCat?.resetMessagesForAccountChange();
    unawaited(_bindRevenueCatToStoredAccount());
    unawaited(QuickLogCache.instance.clearIfOwnerMismatch(email));
    unawaited(HomeDataCache.instance.clearIfOwnerMismatch(email));
    unawaited(PatternsCacheSession.claim(email));
    // Lab (streak screen package, Nov 4, 2026): same enforcement
    // for the local streak record.
    unawaited(StreakStore.instance.clearIfOwnerMismatch(email));
    unawaited(GemService.instance.clearIfOwnerMismatch(email));
    unawaited(CosmeticsService.instance.clearIfOwnerMismatch(
      email,
      accountId: accountId,
    ));
      unawaited(BadgeService.instance.clearIfOwnerMismatch(email));
    // Optimistic logging: a previous account's unconfirmed entries
    // must never render under, or push into, the new account.
    unawaited(LogEntryOutbox.instance.clearIfOwnerMismatch(email));
    // Workout sync (Nov 27, 2026): same enforcement for the
    // workout link/tombstone store — retained for the SAME
    // account across logout (a deleted workout stays deleted
    // when he signs back in), dropped for a different account.
    unawaited(WorkoutSyncStore.instance.clearIfOwnerMismatch(email));
    // Background Health Sync (Dec 1, 2026): same enforcement
    // for the HC coverage store — retained for the SAME
    // account across logout, dropped for a different account.
    unawaited(HcCoverageStore.instance.clearIfOwnerMismatch(email));
    // Runs tool (Nov 29, 2026): same enforcement for the
    // local-only runs store — retained for the SAME account
    // across logout, dropped for a different account.
    unawaited(RunStore.instance.clearIfOwnerMismatch(email));
    // Water intake (Dec 5, 2026): same enforcement for the local
    // water store — retained for the SAME account across logout,
    // dropped for a different account.
    unawaited(WaterStore.instance.clearIfOwnerMismatch(email));
    // R70 fix pass (Vera F1 / Juno C1) — same owner-mismatch
    // enforcement for the historical health store.
    unawaited(HealthHistoryStore.instance.clearIfOwnerMismatch(email));
    // Daily Score server sync (Oct 28, 2026): same enforcement
    // for the pending-push queue — a previous account's queued
    // scores are dropped UNSENT before they can flush under this
    // session (the sync's flush/hydrate re-check the owner
    // themselves, so this unawaited drop cannot be raced into a
    // cross-account send).
    unawaited(DailyScoreSync.instance.clearIfOwnerMismatch(email));
    // H1-07: same enforcement for the medication change-event
    // outbox — a previous account's staged events are dropped
    // UNSENT before they can flush under this session (the
    // outbox's flush re-checks the owner itself, so this
    // unawaited drop cannot be raced into a cross-account send).
    unawaited(
        MedicationChangeEventOutbox.instance.clearIfOwnerMismatch(email));
    // C-08: same enforcement for the onboarding-sync outbox — a
    // previous account's staged finalize payload is dropped
    // UNSENT before it can flush under this session. The drop
    // is unawaited, so the guarantee is NOT that it always
    // lands before a flush: it is that the outbox's flush
    // re-checks slot identity, generation, and bound owner
    // after its server pull AND again after its attempts-
    // persist await, immediately before dispatch, while the
    // persist write itself is generation-guarded — so a drop
    // landing inside either flush window suppresses the post
    // rather than racing it into a cross-account send, and the
    // gated write cannot resurrect the dropped blob after this
    // drop's delete. (An earlier version of this comment
    // claimed the race impossible outright; Vera's E-review P2
    // probe proved the persist window unguarded and the claim
    // false — the re-checks above are the fix, E-condition 1.)
    unawaited(
        OnboardingSyncOutbox.instance.clearIfOwnerMismatch(email));
    // Refresh-scope fix (Oct 20, 2026): same enforcement for the
    // refresh owner's in-memory pending outcomes — synchronous,
    // so a previous account's deferred outcome is gone before the
    // shell mounts, exactly like the store's memory wipe above.
    DailyScoreRefreshOwner.instance.clearIfOwnerMismatch(email);
    // Session-cache fix (Oct 30, 2026): same owner-mismatch
    // enforcement for the Weekly Snapshot app-session cache —
    // synchronous, so a previous account's week is gone before the
    // shell mounts for the new account.
    WeeklySnapshotCache.instance.clearIfOwnerMismatch(email);
    // Vera R35 re-review HIGH 2: the Round 35 Today Summary stores
    // join the same owner-mismatch enforcement — a previous
    // account's cached summary / plan state must be gone before
    // the shell mounts for the new account.
    unawaited(TodaySummaryCache.instance.clearIfOwnerMismatch(email));
    unawaited(TodayPlanStore.instance.clearIfOwnerMismatch(email));
    unawaited(CoachMemoryStore.instance.clearIfOwnerMismatch(email));
    // Audit 4e: same owner-mismatch enforcement for migraine
    // attack records.
    unawaited(
        MigraineAttackStore.instance.clearIfOwnerMismatch(email));
    unawaited(
        LeanTestSessionStore.instance.clearIfOwnerMismatch(email));
    unawaited(
        KnowledgeExtractionStore.instance.clearIfOwnerMismatch(email));
    // Founder seed findings (Oct 28, 2026): the onboarding store
    // joins the same enforcement — it holds the account's profile
    // context + conditions and the onboarding screens prefill from
    // it local-first, but it predates the owner pattern and was
    // never wired in: a previous account's (or older app
    // generation's) context/conditions survived into the next
    // account's onboarding and were pushed into its server profile.
    // Onboarding reorder (Juno ruling 3): a login to an EXISTING
    // account wipes any pre-account answers + marker at login
    // success, BEFORE that account's state loads — no merge, no
    // post. The wipe chains ahead of the owner claim so its
    // deletes land first; with no pre-account run present the
    // chain is exactly the old claim.
    final hadPreAccountOrigin = _loginPreAccountOrigin;
    _loginPreAccountOrigin = false;
    final onboardingClaim = () async {
      try {
        if (hadPreAccountOrigin ||
            await _onboardingStore.getPreAccountInProgress()) {
          await _onboardingStore.clearPreAccountState();
        }
      } catch (_) {}
      return _onboardingStore.clearIfOwnerMismatch(email);
    }();
    _onboardingClaim = onboardingClaim;
    unawaited(onboardingClaim);
    // Audit gap (Oct 28, 2026): HeartDataCache implements the same
    // enforcement but was only wired into explicit logout; the login
    // funnel joins it — in a warm process this binds the cache and
    // wipes a foreign in-memory blob. In a fresh process the funnel
    // call binds without touching the disk blob; the blob is wiped
    // at the Heart screen's mount, whose clearIfOwnerMismatch is
    // awaited before warmFromDisk (Vera F5).
    unawaited(HeartDataCache.instance.clearIfOwnerMismatch(email));
    // Account-identity keys in SettingsStore (Google account /
    // calendar emails + connected flags, report appointment prefs)
    // are owner-checked the same way; device-level preferences
    // (theme, nav, check-in toggle) are NOT touched.
    unawaited(SettingsStore().clearIdentityIfOwnerMismatch(email));
    // R4: seed the Connected Apps flags from the profile pull's
    // server truth as well (the auth response seed in LoginScreen
    // covers the sign-in paths; this covers every login uniformly,
    // and the pull is TTL-cached so it costs no extra fetch in the
    // common case).
    if (!TabsEnvironment.isStaging || emailVerified) {
      unawaited(_seedIdentityFromProfilePull());
    }
    // Round 32 — native parity: email login and Google sign-in (both
    // modes) mark onboarding complete (LoginViewModel.login /
    // loginWithGoogleAccount call setOnboardingComplete(true)), and
    // MainActivity's onLoginSuccess(true) branch also sets
    // hasConsented + introConsultationSeen before navigating home.
    //
    // Founder fix (Oct 2026) — one deliberate exception: when the
    // account's server profile carries onboardingComplete EXPLICITLY
    // false, the account was reset (Settings → Reset Account Status)
    // or never finished setup, and the login routes into onboarding
    // like a fresh registration instead. The routing resolves in
    // _resolveLoginRoute; the owner-mismatch clears above have
    // already run synchronously, so no previous-account snapshot can
    // render on either destination. The stage moves to `resolving`
    // synchronously, unmounting the login form so nothing on it can
    // race the decision (Vera HIGH).
    if (!mounted) return;
    // VC 100134 — an explicitly-unverified LOGIN parks on the code
    // screen instead of resolving (this is also the return path
    // for a user who registered unverified, escaped, and signed
    // back in — without it, logout→login would bypass the gate).
    // The owner-mismatch clears above have already run, exactly as
    // for a verified login. Google never reaches this branch: its
    // flag is force-verified client-side.
    if (!emailVerified) {
      setState(() {
        _loggedInEmail = email;
        _verifyOrigin = _VerifyOrigin.login;
        _stage = _FlowStage.verifyEmail;
      });
      return;
    }
    setState(() => _stage = _FlowStage.resolving);
    unawaited(_resolveLoginRoute(email, acceptedSignupTerms: acceptedSignupTerms));
  }

  /// Founder fix (Oct 2026) — post-login routing. The reset state
  /// is read from the sync pull (the same body
  /// [_reconcileOnboardingFromServer] reconciles from): only an
  /// explicit boolean `false` counts. A profile with the flag true,
  /// null, or absent — every legacy account, including ones whose
  /// profile row predates the flag — keeps the historic
  /// mark-complete-and-go-home behavior, and a failed pull falls
  /// back to it too rather than locking the user out of their data.
  /// (On that fallback the local flags are stamped complete, so the
  /// reset takes effect at the next logout → login cycle instead —
  /// the server flag stays false until setup completes and pushes
  /// true, so the reset is deferred, never lost.)
  Future<void> _resolveLoginRoute(String email,
      {bool acceptedSignupTerms = false}) async {
    // Phase 1 item 6 (F2): the lean-test owner binding lands
    // SYNCHRONOUSLY here, ahead of the home landing below (whose
    // _kickFirstRunResync fires the pending-entry retry) — the
    // login-success handler's clearIfOwnerMismatch already bound
    // it in its synchronous prefix, and this re-asserts it at the
    // routing point itself. From the binding instant, the store's
    // gates refuse any blob stamped for a different account, so
    // no load or retry can serve or stage across accounts, in any
    // ordering; the binding awaits no channel future, so routing
    // can never park on one.
    LeanTestSessionStore.instance.bindOwner(email);
    // Vera BLOCKER: fetchSyncPull's TTL cache is per-instance and
    // not keyed by account — without this, a login within 5 minutes
    // of a previous session's pull reads the OLD account state (a
    // reset performed moments ago would be silently undone, and a
    // cached false could drop the next account into onboarding).
    _tabsBackend.invalidateSyncPull();
    final knowledgeStore = KnowledgeExtractionStore.instance;
    final knowledgeGeneration = knowledgeStore.generation;
    var documents = const <KnowledgeDocumentMeta>[];
    var serverReset = false;
    var serverComplete = false;
    try {
      final body = await _tabsBackend.fetchSyncPull();
      final profile = body?['profile'];
      serverReset =
          profile is Map && profile['onboardingComplete'] == false;
      serverComplete = profile is Map && profile['onboardingComplete'] == true;
      if (body != null) documents = KnowledgeDocumentMeta.listFromPull(body);
    } catch (_) {
      serverReset = false;
    }
    // Vera HIGH: while the pull was in flight the world can change
    // — a definitive refresh failure inside this very pull fires
    // _onSessionExpired → _onLogout (stage leaves `resolving`, the
    // session is destroyed); routing on regardless would resurrect
    // a dead session into home. Bail unless this login is still
    // the live one: stage unchanged and a session token still
    // stored.
    if (!mounted || _stage != _FlowStage.resolving) return;
    try {
      final token = await _sessionStore.readToken();
      if (token == null || token.trim().isEmpty) return;
    } catch (_) {
      return;
    }
    if (!mounted || _stage != _FlowStage.resolving) return;
    if (documents.isNotEmpty &&
        knowledgeGeneration == knowledgeStore.generation) {
      unawaited(KnowledgeDocumentService(
        backend: _tabsBackend,
        store: knowledgeStore,
      ).restorePending(email, documents));
    }
    if (widget.universalOnboarding && !serverComplete) {
      await _onboardingClaim;
      if (!mounted || _stage != _FlowStage.resolving) return;
      final marker = await _onboardingStore.getStepMarker() ?? -1;
      final hasPendingNewSetup = marker >= OnboardingStep.trackingProfile.index &&
          marker <= OnboardingStep.trackingConditions.index &&
          !await _onboardingStore.getOnboardingComplete() &&
          await _onboardingStore.getHasConsented();
      if (hasPendingNewSetup || (acceptedSignupTerms && serverReset)) {
        final step = hasPendingNewSetup
            ? OnboardingStep.values[marker]
            : OnboardingStep.trackingGoals;
        if (!hasPendingNewSetup) {
          await _stampFreshAccountOnboarding(acceptedTerms: true);
        }
        if (!mounted || _stage != _FlowStage.resolving) return;
        setState(() {
          _loggedInEmail = email;
          _onboardingStep = step;
          _stage = _FlowStage.onboarding;
        });
        return;
      }
    }
    if (serverReset) {
      // Chained behind the login claim (Vera race (c)): the stamp
      // writes onboarding flags the wipe deletes — they must land
      // strictly after it.
      unawaited(() async {
        await _onboardingClaim;
        await _stampFreshAccountOnboarding();
      }());
      // Flow3 one-shot resume (self-check caution a): a returning
      // user who left mid-flow resumes ONCE at the step they
      // left, via the session-scoped coordinator. If the marker
      // exists but this session's advance was already consumed
      // (the user backed out to Welcome and logged in again in
      // the same session), there is NO second auto-advance —
      // Welcome stays. With no marker this is a fresh start at
      // consent, as before.
      final marker = await _onboardingStore.getStepMarker();
      if (!mounted || _stage != _FlowStage.resolving) return;
      if (marker != null) {
        final resumeIndex =
            await OnboardingResumeCoordinator(_onboardingStore)
                .advanceOnLogin();
        if (!mounted || _stage != _FlowStage.resolving) return;
        if (resumeIndex == null) {
          setState(() {
            _loggedInEmail = email;
            _stage = _FlowStage.welcome;
          });
          return;
        }
        setState(() {
          _loggedInEmail = email;
          _onboardingStep = OnboardingStep.values[resumeIndex];
          _stage = _FlowStage.onboarding;
        });
        return;
      }
      setState(() {
        _loggedInEmail = email;
        _onboardingStep = OnboardingStep.consent;
        _stage = _FlowStage.onboarding;
      });
    } else {
      // Chained behind the login claim (Vera race (c)), same as the
      // stamp above: mark-complete's flag writes must land strictly
      // after the wipe's deletes.
      unawaited(() async {
        await _onboardingClaim;
        await _markOnboardingComplete();
      }());
      setState(() {
        _loggedInEmail = email;
        _stage = _FlowStage.home;
      });
      // TAKEOVER Phase 4 — signing in on a fresh install/update is
      // the other first-run door (see _kickFirstRunResync). The
      // onboarding branch needs no kick: landing home via
      // _onOnboardingComplete kicks it there.
      _kickFirstRunResync();
      // App-open sync: signing in lands home — an app open for
      // this session.
      unawaited(_triggerAppOpenCapture());
    }
  }

  // TAKEOVER Phase 4 — first-run reminder continuity (Ivy P0 §3.2):
  // scheduled notifications do not survive the package change, and
  // the resync (ReminderSync.syncAll + reconcileReminderAlarms) used
  // to run only when the user opened Settings/Reminders. Run it
  // ONCE per install, in the background, as soon as a session lands
  // home — by cold-start restore or by sign-in. Memoized so the two
  // doors can never double-run it in one process; the persisted
  // done-flag in FirstRunReminderResync makes it once per install,
  // and a failure leaves the flag unstamped so the next launch
  // retries. Never throws into the flow: landing home is never
  // blocked on notification scheduling.
  Future<void>? _firstRunResyncFuture;

  // App-open sync (founder directive, Oct 22, 2026: "we sync every
  // time the app is opened and every 30 minutes in the
  // background"). This flow is the SOLE app-open trigger: it fires
  // on every home landing (cold-start session restore, sign-in,
  // onboarding completion — the _kickFirstRunResync doors) and on
  // every resume while home (see didChangeAppLifecycleState). The
  // other foreground capture callers (Home's snapshot load, the
  // Daily Score history, HealthRepository) deliberately keep the
  // plain throttled capture: in the same open they either join
  // this run in flight through the sync's shared single-flight, or
  // are throttled by the stamp this run leaves — so one open
  // produces exactly ONE capture attempt, never stacked or chained
  // duplicates.
  //
  // FOREGROUND ONLY (Juno ruling, Oct 22, 2026, F1): the trigger
  // fires synchronously while the app is foregrounded and the
  // capture reads in that window; nothing is scheduled for later
  // execution, and the background runner never uses this path.
  // Fire-and-forget: capture never throws, and landing home is
  // never blocked on a sync.
  // Water intake (Dec 5, 2026) — startup wiring (SPEC "App startup
  // wiring"): the log derivation listens to the log-entry outbox,
  // the sync pushes changed day totals, and the reminder re-arms on
  // drinks and settings changes. All three are detached in dispose.
  WaterDerivation? _waterDerivation;
  WaterSync? _waterSync;
  WaterReminders? _waterReminders;
  WaterLogMirror? _waterLogMirror;

  void _startWater() {
    final store = WaterStore.instance;
    _waterDerivation =
        WaterDerivation(store: store, outbox: LogEntryOutbox.instance)
          ..attach();
    _waterSync = WaterSync(
      store: store,
      push: (rows) => _tabsBackend.postWaterDailyTotals(rows),
    )..attach();
    _waterReminders = WaterReminders(
      store: store,
      notifications: LocalReminderNotificationService(),
    )..attach();
    // Water log mirror (Dec 5, 2026): drinks logged on the Water
    // screen / quick adds also appear in the normal logs. Ports
    // follow the intake precedent: ids and staging go through the
    // outbox's backend-bound wrappers, deletes through the same
    // backend call History uses, and the category is the account's
    // Hydration category resolved by NAME only.
    _waterLogMirror = WaterLogMirror(
      store: store,
      outbox: LogEntryOutbox.instance,
      allocateId: () =>
          LogEntryOutbox.instance.allocateEntryIdForBackend(
            backend: _tabsBackend,
          ),
      stage: (entry, {required serverKnown}) => LogEntryOutbox.instance
          .stageForBackend(entry, backend: _tabsBackend, serverKnown: serverKnown),
      cancel: (id) =>
          LogEntryOutbox.instance.cancelForBackend(id, backend: _tabsBackend),
      restore: (record) async {
        String? email;
        try {
          email = await _tabsBackend.readEmail();
        } catch (_) {
          email = null;
        }
        return LogEntryOutbox.instance.restore(record, ownerEmail: email);
      },
      deleteRemote: (id) => _tabsBackend.deleteLogEntry(id),
      resolveCategoryId: () async {
        final categories = await _tabsBackend.fetchLogCategories();
        return resolveIntakeCategoryId(categories);
      },
    )..attach();
  }

  void _triggerWaterAppOpen() {
    unawaited(_waterSync?.syncNow().catchError((_) => false));
    unawaited(_waterReminders?.rearm().catchError((_) => null));
    // Water log mirror (Dec 5, 2026): an app open is an external
    // trigger — pending mirror deletes retry on it.
    unawaited(_waterLogMirror?.reconcileNow().catchError((_) => null));
  }

  /// Whether an app-open capture asked to run while the opening
  /// splash was up and is waiting for [_onOpeningFinished].
  bool _appOpenCaptureHeld = false;

  Future<bool> _triggerAppOpenCapture() {
    // Opening-splash hold (Dec 23, 2026) — the app-open capture is
    // the heaviest thing a cold start does on the UI isolate: it
    // walks Health Connect day by day and, since the today-salvage
    // (#360), a partial read of today now also summarises every
    // sample it got, merges a capture leg, and writes the day's
    // series to disk. On a device whose day holds tens of thousands
    // of readings — where today's read is partial on EVERY pass —
    // that work went from never running to running on every launch,
    // and the cold-start door fires it while the opening is still
    // playing. Nothing on screen needs it before Home is visible
    // (Home reloads when the capture settles), so it waits out the
    // opening the same way this flow's tap destinations do.
    // (Founder, Dec 23: "the intro splash screen is lagging out
    // now", and laggier still on 100317, which is the build the
    // salvage landed in.)
    if (_splashVisible) {
      _appOpenCaptureHeld = true;
      AppFlow.debugAppOpenCaptureHeld = true;
      return Future<bool>.value(false);
    }
    final capture = HealthHistorySync.instance.captureOnAppOpen();
    // HOTFIX wear-push-spikes (Dec 10, 2026): a wear push when
    // the app-open capture SETTLES. The launch push in main()
    // fires before this capture runs, so it can only publish
    // what the stores already held; this settle push is the
    // first moment the just-captured day — its persisted series,
    // its captured spike count — can reach the watch on a cold
    // start. (The resume path keeps its own post-capture push:
    // it adopts background-capture state before triggering,
    // which this settle push does not replace.) The push fires
    // even when a capture leg faults — the stores hold whatever
    // landed, and pushToday isolates its own failures.
    unawaited(capture.then(
      (_) => WearCompanionSync.instance.pushToday(),
      onError: (_) => WearCompanionSync.instance.pushToday(),
    ));
    unawaited(DeviceDiagnosticsUpload.instance.send('app-open'));
    // Spikes input send (S2, Dec 12, 2026): the light today-only
    // send rides every app open/resume — after this open's capture
    // settles, never overlapping its reads (DESIGN §4.1 trigger 2).
    unawaited(HealthHistorySync.instance
        .sendTodaySpikeInput(after: capture));
    // Water intake (Dec 5, 2026): an app open is a push trigger for
    // changed day totals and a re-arm point for the reminder (SPEC
    // water_sync / water_reminders). Both are silent here.
    _triggerWaterAppOpen();
    return capture;
  }

  /// Optimistic-logging retry trigger: every home landing is a
  /// normal sync opportunity for entries staged locally but not yet
  /// confirmed by the server. Fire-and-forget; the outbox is
  /// single-flight and its failures stay visible as Not synced in
  /// History rather than surfacing here.
  void _retryPendingLogEntries() {
    unawaited(WearCompanionSync.instance.drainPendingWatchNotes(_tabsBackend));
    unawaited(LogEntryOutbox.instance.flush(_tabsBackend));
    // Do not wait for a tab change or another app resume if Wi-Fi
    // recovers while the signed-in app stays open. The existing outbox
    // owns durable writes and single-flight posting; this adds only a
    // bounded-backoff opportunity while entries remain queued.
    if (_canRetryForegroundLogs()) {
      _foregroundLogRetry.start();
      _foregroundHabitRetry.start();
    }
    // Phase 1 item 6: a lean-test result that was built but never
    // staged (app killed at close) retries here with its persisted
    // allocated id, so the entry lands exactly once; the local
    // session is discarded only after the stage succeeds.
    unawaited(retryPendingLeanTestEntry(
      store: LeanTestSessionStore.instance,
      stage: (entry) => LogEntryOutbox.instance.stageForBackend(
        entry,
        backend: _tabsBackend,
        serverKnown: false,
      ),
    ));
  }

  bool _canRetryForegroundLogs() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return mounted && _stage == _FlowStage.home &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
  }

  Future<bool> _retryForegroundLogs() async {
    if (!_canRetryForegroundLogs()) return false;
    // Capture owner + auth generation in one read; do not dispatch
    // a retained queue anonymously or across a credential change.
    final session = await _tabsBackend.captureCoachActionSession();
    final outbox = LogEntryOutbox.instance;
    if (!_canRetryForegroundLogs() || session == null ||
        session.owner != outbox.ownerEmail) {
      return false;
    }
    final countBefore = outbox.records.length;
    final ok = await TabsBackend.forSession(session.generation,
        () => outbox.flush(_tabsBackend, createsOnly: true,
            mayContinue: _canRetryForegroundLogs));
    if (_canRetryForegroundLogs() && outbox.ownerEmail == session.owner &&
        (ok || outbox.records.length < countBefore)) {
      // A server receipt has removed entries from the durable queue. Ask
      // the ordinary authenticated pull to update the encrypted History
      // snapshot as well. Do not build a fake server row from an outbox
      // payload or block the retry schedule on another network request.
      unawaited(TabsBackend.forSession(session.generation, () async {
        try {
          await _tabsBackend.fetchSyncPull();
        } catch (_) {}
      }));
    }
    return ok;
  }

  Future<bool> _retryForegroundHabits() async {
    if (!_canRetryForegroundLogs()) return false;
    final session = await _tabsBackend.captureCoachActionSession();
    final outbox = HabitLogOutbox.instance;
    if (!_canRetryForegroundLogs() || session == null ||
        session.owner != outbox.ownerEmail) {
      return false;
    }
    final delivered = await TabsBackend.forSession(session.generation, () =>
        TodaySummaryLoader(backend: _tabsBackend, sessionStore: _sessionStore)
            .flushOfflineHabitLogs(mayContinue: _canRetryForegroundLogs));
    if (delivered > 0 && _canRetryForegroundLogs() &&
        await _tabsBackend.captureCoachActionSession() == session) {
      unawaited(TabsBackend.forSession(session.generation, () async {
        try {
          await _tabsBackend.fetchHabitsOrNull();
          await _tabsBackend.fetchSyncPull();
        } catch (_) {}
      }));
    }
    return !outbox.hasPending;
  }

  /// Daily Score server sync trigger (Oct 28, 2026): every home
  /// landing is a sign-in completion for sync purposes — flush
  /// the pending score queue, then hydrate the local history
  /// from the server. This one funnel covers cold-start session
  /// restore (a fresh install with a stored session is the same
  /// path), explicit sign-in, and onboarding completion, because
  /// all three land home through [_kickFirstRunResync].
  /// Fire-and-forget and silent: sync is invisible in v1, and the
  /// sync service's own owner checks keep a stale queue from ever
  /// flushing under a different account.
  void _triggerDailyScoreSync() {
    unawaited(() async {
      try {
        await DailyScoreSync.instance.flushAndHydrate();
      } catch (_) {
        // The sync service never throws; this guard is
        // defense-in-depth so a sync surprise can never break a
        // home landing.
      }
    }());
  }

  /// H1-07 flush trigger: every home landing (sign-in
  /// completion, cold-start session restore, onboarding
  /// completion — all funnel through [_kickFirstRunResync]) and
  /// every resume while home is a retry opportunity for
  /// medication change events staged by an earlier failed POST.
  /// Fire-and-forget and silent: the outbox never throws, an
  /// empty queue makes no call, and its owner checks keep a
  /// stale queue from ever flushing under a different account.
  void _triggerMedicationChangeEventFlush() {
    unawaited(flushMedicationChangeEvents(_tabsBackend));
  }

  /// C-08 flush trigger: every home landing (sign-in completion,
  /// cold-start session restore, onboarding completion — all
  /// funnel through [_kickFirstRunResync]) and every resume
  /// while home is a retry opportunity for an onboarding
  /// finalize payload staged by an earlier failed post. This is
  /// the app-start / session-restore trigger: a finalize that
  /// failed on an offline first run is retried on the next
  /// launch's home landing. Fire-and-forget and silent: the
  /// outbox never throws, an empty queue makes no call, and its
  /// merge-safe flush + owner checks keep a stale payload from
  /// clobbering newer data or flushing under a different
  /// account.
  void _triggerOnboardingSyncFlush() {
    unawaited(flushOnboardingSync(_tabsBackend));
  }

  void _kickFirstRunResync() {
    _retryPendingLogEntries();
    _triggerDailyScoreSync();
    _triggerMedicationChangeEventFlush();
    _triggerOnboardingSyncFlush();
    _firstRunResyncFuture ??= _runFirstRunResync();
    _reminderVerifyFuture ??= _runReminderVerification();
    // Every home landing funnels through here (cold-start restore,
    // sign-in, onboarding completion): a stashed Daily Score
    // notification tap is delivered on the same landing.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _deliverPendingScoreTap());
    // The same landing delivers a stashed Daily Summary tap
    // (rich streak reminder) — see _deliverPendingDailySummaryOpen.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _deliverPendingDailySummaryOpen());
    // The same landing delivers a stashed friend push tap — see
    // _deliverPendingCommunityOpen.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _deliverPendingCommunityOpen());
    // ...and a stashed Wrapped push tap — see
    // _deliverPendingWrappedOpen.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _deliverPendingWrappedOpen());
  }

  Future<void> _runFirstRunResync() async {
    try {
      await FirstRunReminderResync(
        resync: () => performReminderResync(
          backend: _tabsBackend,
          settingsStore: SettingsStore(),
          notifications:
              widget.notificationService ?? LocalReminderNotificationService(),
        ),
      ).runOnce();
    } catch (_) {
      // Unstamped → retried on the next launch. Silent by design:
      // the Settings Notifications page surfaces schedule errors
      // with their codes when the user goes there.
    }
  }

  // Reminders train, item 2 fix spec (d) — the every-cold-start
  // verification door. The once-per-install resync above is not
  // enough on its own: an arming loop interrupted AFTER that
  // run (a wipe-first reconcile, an app update, a plugin stall)
  // used to leave an enabled reminder disarmed forever, because
  // nothing ever read the pending set back. This door runs once
  // per process (memoized below, beside the first-run future):
  // it pulls the profile's reminders and the pending plugin ids,
  // and only when an enabled in-range reminder is missing an
  // expected slot does it run the full resync directly — which
  // re-arms and re-verifies (see performReminderResync).
  // Fire-and-forget and invisible by design (Juno condition 4):
  // it never blocks home, never surfaces an error, prompt, or
  // badge; a failed check simply leaves the next launch to try
  // again.
  Future<void>? _reminderVerifyFuture;

  Future<void> _runReminderVerification() async {
    try {
      // Delta fix (Dec 1, 2026): never race the first-run resync.
      // Both doors fire from _kickFirstRunResync, and a verification
      // that read the pending set while the resync was still
      // scheduling could launch a SECOND concurrent
      // performReminderResync — interleaved schedule/cancel loops,
      // the open-loop interleave class this package exists to kill.
      // Chain onto the SAME memoized future the resync uses and
      // run only after it settles, success or failure. This stays
      // fire-and-forget from the caller's side and never blocks
      // home landing.
      final resyncFuture = _firstRunResyncFuture;
      if (resyncFuture != null) {
        try {
          await resyncFuture;
        } catch (_) {
          // Settled with a failure: verification still runs — a
          // failed resync is exactly when the heal matters.
        }
      }
      final service =
          widget.notificationService ?? LocalReminderNotificationService();
      final owner = await _tabsBackend.captureCoachActionSession().catchError((_) => null);
      final profile = await _tabsBackend.fetchProfile();
      if (profile == null) return;
      final models = parseReminderModels(
          TabsBackend.decodeProfileList(profile['reminders']));
      final confirmed = confirmedReminderModels(profile);
      // The old check returned immediately when no reminders existed.
      // That left recurring alarms for a previously deleted reminder
      // firing forever. Sweep only from a complete same-owner read.
      if (confirmed != null && owner != null) {
        await pruneConfirmedOrphanedReminderAlarms(service, confirmed,
            isStillCurrent: () async =>
                await _tabsBackend.captureCoachActionSession() == owner);
      }
      if (!models.any((r) => r.isEnabled)) return;
      final pending = (await service.pendingRequests()).toSet();
      final missing = models.any((r) =>
          r.isEnabled &&
          isReminderIdSchedulable(r.id) &&
          expectedReminderPluginIds(r)
              .any((id) => !pending.contains(id)));
      if (!missing) return;
      await performReminderResync(
        backend: _tabsBackend,
        settingsStore: SettingsStore(),
        notifications: service,
      );
    } catch (_) {
      // Silent by design (see the doc above): the heal's only
      // failure consequence is a retry on the next launch.
    }
  }

  Future<void> _markOnboardingComplete() async {
    try {
      await _onboardingStore.setHasConsented(true);
      await _onboardingStore.setIntroConsultationSeen(true);
      await _onboardingStore.setOnboardingComplete(true);
    } catch (_) {}
  }

  // Round 32 — real registration succeeded. Native register leaves
  // onboarding incomplete (LoginViewModel.register never sets the
  // flag; onboardingCompleteByServer = false) and MainActivity
  // routes to `consent`. Stamp the fresh-account flags explicitly
  // (all false) so onboarding state EXISTS for this account — that
  // is what lets a later cold start resume onboarding instead of
  // taking the legacy-session home path — then enter the flow at
  // the consent step.
  void _onRegisterSuccess(String email, bool emailVerified) async {
    final accountId = await _readUserIdOrNull();
    if (!mounted || _stage != _FlowStage.login) return;
    // Push infrastructure (Dec 3, 2026) — registration is a login
    // for token purposes: the fresh session is stored, so the
    // device token registers now (it re-registers again at every
    // restore, so onboarding timing cannot strand it).
    unawaited(PushTokenService.instance.registerCurrentToken());
    _sessionEmailVerified = emailVerified;
    // Billing account-switch hygiene: as on login, a fresh
    // account clears ONLY the prior billing error message.
    _billingSync?.service.resetErrorMessageForAccountChange();
    // RevenueCat twin: as on login — clear messages, then bind to
    // the freshly persisted account ID.
    _revenueCat?.resetMessagesForAccountChange();
    unawaited(_bindRevenueCatToStoredAccount());
    unawaited(QuickLogCache.instance.clearIfOwnerMismatch(email));
    unawaited(HomeDataCache.instance.clearIfOwnerMismatch(email));
    unawaited(PatternsCacheSession.claim(email));
    // Lab (streak screen package, Nov 4, 2026): same enforcement
    // for the local streak record.
    unawaited(StreakStore.instance.clearIfOwnerMismatch(email));
    unawaited(GemService.instance.clearIfOwnerMismatch(email));
    unawaited(CosmeticsService.instance.clearIfOwnerMismatch(
      email,
      accountId: accountId,
    ));
      unawaited(BadgeService.instance.clearIfOwnerMismatch(email));
    unawaited(LogEntryOutbox.instance.clearIfOwnerMismatch(email));
    // Register-path wipe coverage (Dec 7, 2026): same enforcement
    // as login for the workout link/tombstone store and the
    // local-only runs store. Neither re-checks its owner on write,
    // so without these claims a previous account's links/runs stayed
    // live here and this account's first run persisted under the
    // previous owner — then the next cold start's owner-checked warm
    // deleted it (test/register_owner_claims_test.dart).
    unawaited(WorkoutSyncStore.instance.clearIfOwnerMismatch(email));
    unawaited(RunStore.instance.clearIfOwnerMismatch(email));
    // R70 fix pass (Vera F1 / Juno C1) — same owner-mismatch
    // enforcement for the historical health store.
    unawaited(HealthHistoryStore.instance.clearIfOwnerMismatch(email));
    // Background Health Sync (Dec 1, 2026): same enforcement
    // for the HC coverage store as login.
    unawaited(HcCoverageStore.instance.clearIfOwnerMismatch(email));
    // Water intake (Dec 5, 2026): same enforcement for the local
    // water store as login.
    unawaited(WaterStore.instance.clearIfOwnerMismatch(email));
    // Daily Score server sync (Oct 28, 2026): same owner-mismatch
    // enforcement for the pending-push queue as login.
    unawaited(DailyScoreSync.instance.clearIfOwnerMismatch(email));
    // H1-07: same enforcement for the medication change-event
    // outbox — a previous account's staged events are dropped
    // UNSENT before they can flush under this session (the
    // outbox's flush re-checks the owner itself, so this
    // unawaited drop cannot be raced into a cross-account send).
    unawaited(
        MedicationChangeEventOutbox.instance.clearIfOwnerMismatch(email));
    // C-08: same enforcement for the onboarding-sync outbox as
    // login (see _onLoginSuccess — the safety of the unawaited
    // drop rests on the flush's dispatch-window re-checks, not
    // on the drop being unraceable).
    unawaited(
        OnboardingSyncOutbox.instance.clearIfOwnerMismatch(email));
    // Refresh-scope fix (Oct 20, 2026): same enforcement for the
    // refresh owner's in-memory pending outcomes.
    DailyScoreRefreshOwner.instance.clearIfOwnerMismatch(email);
    // Session-cache fix (Oct 30, 2026): same owner-mismatch
    // enforcement for the Weekly Snapshot app-session cache.
    WeeklySnapshotCache.instance.clearIfOwnerMismatch(email);
    // Vera R35 re-review HIGH 2: same owner-mismatch enforcement
    // as login (see _onLoginSuccess).
    unawaited(TodaySummaryCache.instance.clearIfOwnerMismatch(email));
    unawaited(TodayPlanStore.instance.clearIfOwnerMismatch(email));
    unawaited(CoachMemoryStore.instance.clearIfOwnerMismatch(email));
    // Audit 4e: same owner-mismatch enforcement for migraine
    // attack records.
    unawaited(
        MigraineAttackStore.instance.clearIfOwnerMismatch(email));
    unawaited(
        LeanTestSessionStore.instance.clearIfOwnerMismatch(email));
    unawaited(
        KnowledgeExtractionStore.instance.clearIfOwnerMismatch(email));
    // Founder seed findings (Oct 28, 2026): a fresh registration
    // owns NO onboarding content, so any context/conditions on the
    // device are a previous account's — the owner-mismatch wipe runs
    // BEFORE the fresh-account flag stamp below (chained, so a wipe
    // delete can never land after a stamp write).
    unawaited(HeartDataCache.instance.clearIfOwnerMismatch(email));
    unawaited(SettingsStore().clearIdentityIfOwnerMismatch(email));
    // Onboarding reorder (Juno ruling 3/7): a registration that
    // came through the pre-account value flow CARRIES the answers
    // forward — the onboarding store is NOT wiped and NOT stamped
    // fresh; only its owner is stamped to the new account, the
    // resume marker moves to Membership, and the pre-account
    // phase ends. (Every OTHER store's owner-mismatch clear above
    // still ran.) A foreign unstamped state with no live
    // pre-account run never reaches this branch and is still
    // wiped by the plain-register path below.
    final isPreAccountRegister = _loginPreAccountOrigin;
    _loginPreAccountOrigin = false;
    if (isPreAccountRegister) {
      unawaited(
          _onboardingStore.preservePreAccountForRegistration(email));
      setState(() {
        _loggedInEmail = email;
        _preAccountMode = false;
        _onboardingStep = OnboardingStep.membership;
        if (emailVerified) {
          _stage = _FlowStage.onboarding;
        } else {
          _verifyOrigin = _VerifyOrigin.preAccountRegister;
          _stage = _FlowStage.verifyEmail;
        }
      });
      return;
    }
    if (widget.universalOnboarding) {
      await _onboardingStore.clearIfOwnerMismatch(email);
      await _stampFreshAccountOnboarding(acceptedTerms: true);
      if (!mounted || _stage != _FlowStage.login) return;
      setState(() {
        _loggedInEmail = email;
        _onboardingStep = OnboardingStep.trackingGoals;
        if (emailVerified) {
          _stage = _FlowStage.onboarding;
        } else {
          _verifyOrigin = _VerifyOrigin.compactRegister;
          _stage = _FlowStage.verifyEmail;
        }
      });
      return;
    }
    unawaited(_onboardingStore
        .clearIfOwnerMismatch(email)
        .then((_) => _stampFreshAccountOnboarding()));
    // VC 100134 — the register-time side effects above are
    // UNCHANGED (owner clears + the all-false onboarding stamp run
    // at register time as always); only the final stage differs:
    // an explicitly-unverified registration goes to the code
    // screen instead of onboarding. Because the flags were stamped
    // here, a user who closes the app mid-verification restores
    // with real onboarding state and resumes at consent after
    // verifying.
    setState(() {
      _loggedInEmail = email;
      _onboardingStep = OnboardingStep.consent;
      if (emailVerified) {
        _stage = _FlowStage.onboarding;
      } else {
        _verifyOrigin = _VerifyOrigin.register;
        _stage = _FlowStage.verifyEmail;
      }
    });
  }

  // VC 100134 — the code was accepted server-side. Persist the
  // verified flag FIRST (isolated: a storage failure must not
  // strand a user the server now considers verified — the next
  // login payload carries the flag again), then route by origin
  // to the destination that door would have reached.
  Future<void> _onVerificationSuccess() async {
    if (TabsEnvironment.isStaging) {
      // The staging backend wrapper commits the proof against the exact
      // submitting generation/token before reporting success. Never turn
      // a transport or disk failure into an authenticated app route.
      final expectedEmail = _loggedInEmail?.trim().toLowerCase();
      try {
        if (expectedEmail == null || expectedEmail.isEmpty) return;
        final verifiedForOwner = await _sessionStore.withCredentials(
          (generation) async => generation != null &&
              await _sessionStore.readEmailVerified() == true &&
              (await _sessionStore.readEmail())?.trim().toLowerCase() ==
                  expectedEmail,
        );
        if (!verifiedForOwner || !mounted ||
            _stage != _FlowStage.verifyEmail) {
          return;
        }
      } catch (_) {
        return;
      }
    } else {
      try {
        await _sessionStore.saveEmailVerified(true);
      } catch (_) {}
    }
    // Keep the in-memory session flag in step with the persisted
    // one: Membership's billing gate reads _sessionEmailVerified
    // (forwarded to OnboardingFlow below), so persisting alone
    // left a just-verified Register user gated at VerifyEmailGate
    // for the rest of the session.
    _sessionEmailVerified = true;
    if (!mounted || _stage != _FlowStage.verifyEmail) return;
    final origin = _verifyOrigin;
    _verifyOrigin = null;
    final email = _loggedInEmail;
    switch (origin) {
      case _VerifyOrigin.compactRegister:
        setState(() {
          _onboardingStep = OnboardingStep.trackingGoals;
          _stage = _FlowStage.onboarding;
        });
      case _VerifyOrigin.register:
        // The destination _onRegisterSuccess already computed:
        // onboarding at consent, flags stamped at register time.
        setState(() {
          _onboardingStep = OnboardingStep.consent;
          _stage = _FlowStage.onboarding;
        });
      case _VerifyOrigin.preAccountRegister:
        // Onboarding reorder: a pre-account registration resumes
        // at MEMBERSHIP after verification — the value steps are
        // already done and their answers are in the store.
        setState(() {
          _onboardingStep = OnboardingStep.membership;
          _stage = _FlowStage.onboarding;
        });
      case _VerifyOrigin.login:
        if (email == null) {
          setState(() => _stage = _FlowStage.welcome);
          return;
        }
        setState(() => _stage = _FlowStage.resolving);
        unawaited(_resolveLoginRoute(email));
      case _VerifyOrigin.restore:
      case null:
        // Re-run the routing the restore would have taken:
        // consult the onboarding gate from the post-claim flags —
        // a resume step lands onboarding there; otherwise home
        // with the standard home-landing kicks.
        final gate = await _readOnboardingGate();
        if (!mounted || _stage != _FlowStage.verifyEmail) return;
        final resumeStep = gate.resumeStep;
        if (resumeStep != null) {
          setState(() {
            _onboardingStep = resumeStep;
            _stage = _FlowStage.onboarding;
          });
        } else {
          setState(() => _stage = _FlowStage.home);
          _kickFirstRunResync();
          unawaited(_triggerAppOpenCapture());
        }
    }
  }

  // VC 100134 — escape from the code screen: sign out and return
  // to welcome, mirroring _onConsentDecline (the app's one
  // existing pre-home escape) — the LIGHTWEIGHT path, deliberately
  // NOT AccountActions.logout(): a minutes-old unverified
  // registration has no data to flush, and an escape hatch whose
  // network calls can stall on a dead connection is a failed
  // escape hatch. Local session destruction (token, refresh,
  // email, AND the verified flag — SessionStore.clear covers all
  // four), immediate welcome.
  Future<void> _onVerificationEscape({bool changeEmail = false}) async {
    try {
      await _sessionStore.clear();
    } catch (_) {}
    // _onConsentDecline's Juno-C2 rider, for parity: no
    // account-bound residue for the next account to trip over.
    unawaited(SettingsStore().clearDeletedCounterIds());
    if (!mounted) return;
    setState(() {
      _loggedInEmail = null;
      _verifyOrigin = null;
      _loginIsRegister = changeEmail;
      _stage = changeEmail ? _FlowStage.login : _FlowStage.welcome;
    });
  }

  Future<void> _stampFreshAccountOnboarding({bool acceptedTerms = false}) async {
    try {
      if (acceptedTerms) {
        await _onboardingStore.setStepMarker(OnboardingStep.trackingGoals.index);
      }
      await _onboardingStore.setHasConsented(acceptedTerms);
      await _onboardingStore.setIntroConsultationSeen(acceptedTerms);
      await _onboardingStore.setOnboardingComplete(false);
    } catch (_) {}
  }

  // Round 32 — onboarding finished (setup loading's "Start keeping
  // Tabs"): the completion flag is already written by the setup
  // step (native finalizeSetup); land home.
  void _onOnboardingComplete() {
    setState(() => _stage = _FlowStage.home);
    // TAKEOVER Phase 4 — landing home via a resumed onboarding is
    // also a first-run door (see _kickFirstRunResync).
    _kickFirstRunResync();
    // App-open sync: landing home from onboarding is an app open.
    unawaited(_triggerAppOpenCapture());
    // Flow3: the notification ask moved from a flow step to a
    // one-time card over this first post-onboarding Home landing.
    unawaited(_runFirstRunHomeIntros());
  }

  /// The first post-onboarding Home landing shows two one-time
  /// things, in this order and never at the same time: the
  /// notification permission card, then the walkthrough. Each
  /// gates itself, so a user who has already seen one still gets
  /// the other.
  Future<void> _runFirstRunHomeIntros() async {
    await _maybeShowPostOnboardingNotificationCard();
    await _maybeShowFirstRunWalkthrough();
  }

  /// Flow3 — shows the notification card exactly once, only for a
  /// user who completed the NEW flow (the flow3-completion flag
  /// the flow stamps at setup loading) and has not been shown it
  /// before. Existing users from older flows never carry the
  /// flag, so they are never nagged. "Allow" fires the real OS
  /// permission request through the existing notification
  /// service; the shown flag is stamped BEFORE the dialog opens
  /// so no path can show it twice.
  Future<void> _maybeShowPostOnboardingNotificationCard() async {
    try {
      if (!await shouldShowPostOnboardingNotificationCard(
          _onboardingStore)) {
        return;
      }
      await _onboardingStore.setFlow3NotifPromptShown(true);
    } catch (_) {
      return;
    }
    if (!mounted || _stage != _FlowStage.home) return;
    final service =
        widget.notificationService ?? LocalReminderNotificationService();
    await showPostOnboardingNotificationCard(
      context,
      onAllow: () => unawaited(() async {
        try {
          await service.requestNotificationsPermission();
        } catch (_) {
          // The OS prompt failing must never wedge Home; the user
          // can enable notifications later in Settings.
        }
      }()),
      onDontAllow: () {},
    );
  }

  /// First-run walkthrough — the one-time spotlight tour over
  /// Home. Gated exactly like the notification card: only a user
  /// who completed the NEW flow sees it, and the shown flag is
  /// stamped BEFORE the tour opens, so no path can run it twice
  /// (a tour that is skipped counts as shown).
  ///
  /// It runs AFTER the notification card and never beside it:
  /// two dimmed layers over the same Home would fight, and the OS
  /// permission sheet would land on top of a spotlight.
  Future<void> _maybeShowFirstRunWalkthrough() async {
    try {
      if (!await _onboardingStore.getFlow3Completed()) return;
      if (await _onboardingStore.getWalkthroughShown()) return;
      await _onboardingStore.setWalkthroughShown(true);
    } catch (_) {
      return;
    }
    if (!mounted || _stage != _FlowStage.home) return;
    await showFirstRunWalkthrough(context);
  }

  // Round 32 — consent declined (the decline dialog's "Log Out").
  // Native onDecline: setLoggedIn(false), setHasConsented(false),
  // setIntroConsultationSeen(false), navigate to welcome with the
  // stack cleared. The Flutter session's presence IS the token, so
  // clearing the session is the functional equivalent of
  // setLoggedIn(false); onboardingComplete is left untouched,
  // exactly as native leaves it.
  Future<void> _onConsentDecline() async {
    // Consent decline ends the session like a logout — the same
    // billing error-only reset applies.
    _billingSync?.service.resetErrorMessageForAccountChange();
    try {
      await _sessionStore.clear();
    } catch (_) {}
    // Correction round (Juno C2): consent decline ends the session
    // like a logout, and the counter-delete tombstones shared the
    // session-expiry gap on this path too — the same targeted wipe
    // runs here. (The sibling cache clears are expiry-path only,
    // matching native's decline, which likewise leaves them.)
    // Fire-and-forget, exactly like _onSessionExpired: the wipe is
    // best-effort and must never gate the route change on a
    // storage-channel round-trip (the method itself never throws).
    unawaited(SettingsStore().clearDeletedCounterIds());
    try {
      await _onboardingStore.setHasConsented(false);
      await _onboardingStore.setIntroConsultationSeen(false);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _loggedInEmail = null;
      _stage = _FlowStage.welcome;
    });
  }

  // Migraine timer — the ONE shared app-level controller (founder
  // spec, Oct 26, 2026): created here with the app wiring and
  // passed down MainShell → Home → Today Summary, so the card, the
  // collapsed header, and the notification tap handler share this
  // state. Owned by this flow unless injected.
  late final MigraineController _migraineController;
  bool _ownsMigraineController = false;

  @override
  void initState() {
    super.initState();
    // Opening-splash presentation hold (Dec 2, 2026): while the
    // opening is on screen, nothing presents over it. The report
    // generation service parks every presentation trigger until
    // _onOpeningFinished releases the hold onto the Home screen;
    // this flow's own tap destinations gate on _splashVisible in
    // their deliver methods below.
    ReportGenerationService.instance.setPresentationHeld(true);
    // Round 31 — wire the backend's session-expired callback and
    // kick off the cold-start restore (async; never blocks splash).
    _sessionStore = widget.sessionStore ?? SessionStore();
    // Round 32 — the onboarding store the restore gate reads.
    _onboardingStore = widget.onboardingStore ?? OnboardingStore();
    _tabsBackend =
        widget.tabsBackend ?? TabsBackend(sessionStore: _sessionStore);
    TabsBackend.onSessionExpired = _onSessionExpired;
    final logOutbox = LogEntryOutbox.instance;
    _foregroundLogRetry = ForegroundLogRetry(
      changes: logOutbox,
      hasPending: () => logOutbox.hasPendingCreates,
      canRun: _canRetryForegroundLogs,
      retry: _retryForegroundLogs,
    );
    final habitOutbox = HabitLogOutbox.instance;
    _foregroundHabitRetry = ForegroundLogRetry(
      changes: habitOutbox.retryChanges,
      hasPending: () => habitOutbox.hasPending,
      canRun: _canRetryForegroundLogs,
      retry: _retryForegroundHabits,
    );
    _startWater();
    _ownsMigraineController = widget.migraineController == null;
    _migraineController = widget.migraineController ??
        MigraineController.production(backend: _tabsBackend);
    unawaited(_initMigraine());
    unawaited(_restoreSession());
    // Daily Score background scoring (founder amendment #2) —
    // register the periodic WorkManager task and arm the
    // score-ready notification tap routing. Both are best-effort
    // and silent: neither may block or break app start.
    if (!TabsEnvironment.isStaging) unawaited(_initScoreBackground());
    // Rich streak reminder — arm the Daily Summary tap routing
    // (body tap + "Open Daily Summary" action) and consume a
    // terminated-state launch tap. Best-effort and silent, like
    // the score routing above.
    unawaited(_initDailySummaryTap());
    // Push infrastructure (Dec 3, 2026) — arm the friend push
    // wiring: FCM foreground arrivals feed the surfacer, push
    // taps run the D-6 bookkeeping and route to Community, and
    // local friend-notification taps route the same way through
    // the bootstrap's friend handler. Best-effort and silent,
    // like the tap routings above.
    unawaited(_initPushNotifications());
    // Takeover Phase 2 — production billing sync triggers (native
    // parity: sync on BillingClient connect + on ON_RESUME). Inert
    // unless the runtime package/flavor gate says this is the
    // production build; the Lab never touches Play Billing.
    WidgetsBinding.instance.addObserver(this);
    // Initialize only from a real foreground state (or a first-frame null
    // state). Later app lifecycle transitions, not Home landing, count opens.
    final initialLifecycle = WidgetsBinding.instance.lifecycleState;
    if (initialLifecycle == null || initialLifecycle == AppLifecycleState.resumed) {
      Analytics.observeLifecycle(AppLifecycleState.resumed);
    }
    unawaited(_startBillingSync());
    // RevenueCat (iOS only): Android never configures RevenueCat,
    // and a test-injected service replaces the sync entirely.
    if (widget.revenueCatService == null &&
        defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(_startRevenueCatSync());
    }
    _exitController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _exitMs),
    );
    _exit = CurvedAnimation(
      parent: _exitController,
      curve: Curves.easeInCubic,
    );
    // The splash's own 3900ms timeline runs first, then this exit
    // sweep slides it up and off.
    // Audit 6c (Oct 27, 2026) — reduced motion: skip the 550ms exit
    // sweep entirely and remove the splash instantly at the same
    // moment the sweep would have started (the central
    // [animationsDisabled] gate; final state rendered instantly,
    // matching StaggeredEntrance / SlidePageTransitionsBuilder).
    Future.delayed(
      const Duration(milliseconds: _splashDismissMs),
      () {
        if (!mounted) return;
        if (animationsDisabled(context)) {
          setState(() => _splashVisible = false);
          _onOpeningFinished();
          return;
        }
        _exitController.forward().whenComplete(() {
          if (!mounted) return;
          setState(() => _splashVisible = false);
          _onOpeningFinished();
        });
      },
    );
  }

  /// The opening has finished and the Home screen is up
  /// (Dec 2, 2026): everything that arrived during the splash
  /// and was held now lands — the report generation service
  /// replays its parked presentations, this flow's stashed tap
  /// destinations deliver, and the deferred migraine launch tap
  /// is consumed. Destinations are unchanged; only their timing
  /// moved behind the opening.
  void _onOpeningFinished() {
    ReportGenerationService.instance.setPresentationHeld(false);
    // The app-open capture a cold start asked for during the
    // opening runs now (see _triggerAppOpenCapture).
    if (_appOpenCaptureHeld) {
      _appOpenCaptureHeld = false;
      AppFlow.debugAppOpenCaptureHeld = false;
      unawaited(_triggerAppOpenCapture());
    }
    _deliverPendingScoreTap();
    _deliverPendingDailySummaryOpen();
    _deliverPendingCommunityOpen();
    _deliverPendingWrappedOpen();
    if (_pendingMigraineLaunchTap) {
      _pendingMigraineLaunchTap = false;
      unawaited(_consumeMigraineLaunchTap());
    }
  }

  Future<void> _consumeMigraineLaunchTap() async {
    try {
      await _migraineController.consumeLaunchTap();
    } catch (_) {
      // Silent by design (see _initMigraine).
    }
  }

  // ── Migraine timer (founder spec, Oct 26, 2026) ───────────────
  //
  // App-start sync: reconcile the notification with the store
  // (active attack → block active + notification (re)posted when
  // permission allows; no active attack → no stale 7303 remains),
  // retry any pending Trends entry, and consume a cold-start
  // launch tap (notification tap that launched the app ends the
  // attack first; Home then presents the details form once via the
  // controller's one-shot signal). Best-effort and silent: the
  // timer is an enhancement and must never break app start.
  /// A cold-start migraine launch tap whose consumption is
  /// deferred behind the opening splash (see _initMigraine).
  bool _pendingMigraineLaunchTap = false;

  Future<void> _initMigraine() async {
    try {
      await _migraineController.initialize();
      // Opening hold (Dec 2, 2026): consuming the launch tap
      // ends the attack (inside consumeLaunchTap) and raises
      // the details-form signal, and Home would present the
      // form over the opening splash. While the splash is up,
      // the consumption waits for _onOpeningFinished — the
      // recorded attack end shifts by up to the splash length
      // (~4.5s), and the one-shot signal raises a few seconds
      // later, onto Home.
      if (_splashVisible) {
        _pendingMigraineLaunchTap = true;
      } else {
        await _migraineController.consumeLaunchTap();
      }
    } catch (_) {
      // Silent by design (see above).
    }
  }

  // ── Daily Score background (founder amendment #2) ──────────────
  //
  // The score-ready notifier this flow owns for tap routing (the
  // background isolate owns its own posting-only instance). A tap
  // carries the scored day as its payload; it opens that day's
  // score detail once the flow is home — a tap that arrives during
  // welcome/login/onboarding is stashed and delivered on the home
  // landing, never dropped and never pushed over the auth flow.
  LocalDailyScoreReadyNotifier? _scoreNotifier;
  HealthConnectService? _healthWakeService;
  String? _pendingScoreTapDate;

  /// The app-open weekly catch-up's hold-off timer (Dec 27, 2026),
  /// cancelled in [dispose] so a disposed tree never leaves it
  /// pending.
  Timer? _weeklyCatchUpTimer;

  /// The app-open weekly catch-up (Dec 27, 2026). Never throws and
  /// never blocks the opening: the runner's own top level absorbs
  /// every failure, and a run with nothing due is an archive read.
  Future<void> _runWeeklyCatchUp() async {
    try {
      await WeeklyReportBackgroundRunner.production(
        engine: weeklyEngineForeground,
      ).run();
    } catch (_) {
      // Best-effort: the periodic task is the other retry surface.
    }
  }

  Future<void> _initScoreBackground() async {
    final health = widget.healthConnectService ?? HealthConnectService();
    if (health.isIOS) {
      _healthWakeService = health;
      health.onBackgroundHealthUpdate = (_) {
        unawaited(_captureOnHealthWake());
      };
    }
    // HEART RIDER 3 (F5): register, then read the scheduled
    // state back and repair a missing/cancelled schedule —
    // one fire-and-forget unit, startup order unchanged.
    unawaited(DailyScoreBackgroundScheduler.registerAndVerify().then((_) async {
      // The weekly report check's own periodic task (Dec 27, 2026),
      // registered AFTER the daily-score registration because that
      // call is what initializes WorkManager with the dispatcher
      // both tasks are routed through. Best-effort and silent.
      await WeeklyReportBackgroundScheduler.register();
    }));
    // App-open catch-up (Dec 27, 2026): the weekly automation's
    // documented fallback was "first app open", but the only
    // foreground check point ever wired was opening Settings →
    // Progress Reports, so a week the background task missed stayed
    // missed until someone visited that page. The runner is
    // page-free and gated (due week + archive read + entitlement),
    // so at most one generation a week ever starts here.
    // Held off the opening by a CANCELLED-ON-DISPOSE timer: the
    // generation reads the backend and renders a PDF, and the
    // opening frames are spoken for (see the splash work of Dec
    // 2026). Nothing here is time-critical — the week has been due
    // for hours by definition — and a dying tree leaves no timer
    // behind.
    _weeklyCatchUpTimer = Timer(
      const Duration(seconds: 45),
      () => unawaited(_runWeeklyCatchUp()),
    );
    try {
      _scoreNotifier =
          LocalDailyScoreReadyNotifier(onTap: _onScoreNotificationTap);
      // V-1: initialize() registers the tap handler with the
      // app-level NotificationBootstrap (which owns the plugin's
      // one dispatching callback) and joins its initialization —
      // it does not install a callback of its own.
      await _scoreNotifier!.initialize();
      final launchDate = await _scoreNotifier!.launchScorePayload();
      if (launchDate != null) _onScoreNotificationTap(launchDate);
    } catch (_) {
      // Silent: score notifications are an enhancement; the app
      // must start identically without them.
    }
    // Refresh keep-alive tap (Oct 20, 2026): the cold-start half
    // of the same consumption — a keep-alive notification tap
    // that launched the app left its date with the plugin
    // (MainActivity forwarded the intent extra in onCreate).
    // Consumed here, alongside the score-ready launch payload
    // above, and fed into the SAME tap destination. Best-effort:
    // the wrapper never throws, and no notification plugin is
    // initialized here (the bootstrap owns the one initialize).
    await _consumeKeepAliveTap();
  }

  /// Takes a pending keep-alive notification tap date from the
  /// plugin, if one is held, and routes it exactly like a
  /// score-ready tap: stashed until the flow is home, then the
  /// day's score detail opens (see _onScoreNotificationTap /
  /// _deliverPendingScoreTap).
  Future<void> _consumeKeepAliveTap() async {
    final date = await RefreshKeepAlive.instance.takePendingScoreTap();
    if (date != null) _onScoreNotificationTap(date);
  }

  void _onScoreNotificationTap(String date) {
    _pendingScoreTapDate = date;
    if (_stage == _FlowStage.home) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _deliverPendingScoreTap());
    }
  }

  void _deliverPendingScoreTap() {
    final date = _pendingScoreTapDate;
    if (date == null || !mounted || _stage != _FlowStage.home) return;
    // Opening hold (Dec 2, 2026): the stage is already home
    // under the splash, but the route push waits until the
    // opening finishes — the stash survives and
    // _onOpeningFinished delivers it.
    if (_splashVisible) return;
    _pendingScoreTapDate = null;
    unawaited(Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DailyScoreDayScreen(
          store: HealthHistoryStore.instance,
          date: date,
        ),
      ),
    ));
  }

  // ── Rich streak reminder — Daily Summary tap routing ─────────
  //
  // Mirrors the Daily Score tap flow above: the bootstrap's
  // dispatch routes this notification's body tap (payload
  // 'daily_summary') and its "Open Daily Summary" action tap to
  // the handler registered here; a tap that arrives before the
  // flow is home (welcome/login/onboarding, or the terminated
  // state) is stashed and delivered on the home landing, never
  // dropped and never pushed over the auth flow. Delivery raises
  // the app-level [DailySummaryOpenSignal]: MainShell selects
  // the Home tab and Home's TodaySummaryCard — the sheet's only
  // host — consumes the request and opens its sheet. When the
  // card is not mounted or has no data yet, the tap degrades to
  // landing on Home.
  bool _pendingDailySummaryOpen = false;

  Future<void> _initDailySummaryTap() async {
    NotificationBootstrap.registerDailySummaryTapHandler(
        _onDailySummaryNotificationTap);
    try {
      // Terminated-state tap: the plugin's launch details carry
      // it (the dispatching callback does not fire for the
      // launch that started the app).
      final launched = await NotificationBootstrap.launchedByDailySummaryTap(
          FlutterLocalNotificationsPlugin());
      if (launched) _onDailySummaryNotificationTap();
    } catch (_) {
      // Silent: the reminder is an enhancement; the app must
      // start identically without its tap routing.
    }
  }

  void _onDailySummaryNotificationTap() {
    _pendingDailySummaryOpen = true;
    if (_stage == _FlowStage.home) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _deliverPendingDailySummaryOpen());
    }
  }

  void _deliverPendingDailySummaryOpen() {
    if (!_pendingDailySummaryOpen || !mounted || _stage != _FlowStage.home) {
      return;
    }
    // Opening hold (Dec 2, 2026): raising the signal would open
    // the Today Summary sheet over the opening splash. The
    // stash survives; _onOpeningFinished delivers it.
    if (_splashVisible) return;
    _pendingDailySummaryOpen = false;
    DailySummaryOpenSignal.instance.requestOpen();
  }

  // ── Push notifications (Dec 3, 2026) ──────────────────────────
  //
  // Mirrors the Daily Score / Daily Summary tap flows above: a
  // friend tap (an FCM push tap after its D-6 bookkeeping, or a
  // local friend-notification tap through the bootstrap dispatch)
  // is stashed until the flow is home, then delivered as a push
  // of the Community screen — the same destination and slide
  // transition as Home's drawer entry. A tap that arrives during
  // welcome/login/onboarding (or the terminated state) is never
  // dropped and never pushed over the auth flow.
  bool _pendingCommunityOpen = false;

  Future<void> _initPushNotifications() async {
    // The bootstrap registration is independent of Firebase: local
    // friend taps route even when Firebase init failed.
    NotificationBootstrap.registerFriendTapHandler(_onFriendNotificationTap);
    try {
      if (!PushBootstrap.isAvailable) return;
      final handler = PushNotificationHandler(
        surfacer: FriendNotificationSurfacer.production(),
        markReadOne: _tabsBackend.markFriendNotificationReadOne,
        onTapRoute: NotificationBootstrap.dispatchFriendTap,
        onWrappedTap: _onWrappedNotificationTap,
      );
      FirebaseMessaging.onMessage.listen(
        (message) => unawaited(handler.handleForegroundMessage(message)),
      );
      FirebaseMessaging.onMessageOpenedApp.listen(
        (message) => unawaited(handler.handleTap(message)),
      );
      // Terminated-state tap: the launch message is delivered
      // here, not via onMessageOpenedApp.
      final initialMessage =
          await FirebaseMessaging.instance.getInitialMessage();
      if (initialMessage != null) {
        await handler.handleTap(initialMessage);
      }
    } catch (_) {
      // Silent: push is an enhancement; the app must start
      // identically without it (the Community poll is untouched).
    }
  }

  // Tabs Wrapped push tap (wrapped_ready, J-13): the same stash
  // + home-landing delivery as the friend tap above, but the
  // destination is the Wrapped entry screen (fetch → viewer),
  // never Community.
  bool _pendingWrappedOpen = false;

  void _onWrappedNotificationTap(int? year) {
    _pendingWrappedOpen = true;
    if (_stage == _FlowStage.home) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _deliverPendingWrappedOpen());
    }
  }

  void _deliverPendingWrappedOpen() {
    if (!_pendingWrappedOpen || !mounted || _stage != _FlowStage.home) {
      return;
    }
    // Opening hold: the stash survives; _onOpeningFinished
    // delivers it.
    if (_splashVisible) return;
    _pendingWrappedOpen = false;
    final route = WrappedEntryScreen.routeForPushTap(
      reducedMotion: animationsDisabled(context),
    );
    if (route != null) unawaited(Navigator.of(context).push(route));
  }

  void _onFriendNotificationTap(int notificationId) {
    _pendingCommunityOpen = true;
    if (_stage == _FlowStage.home) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _deliverPendingCommunityOpen());
    }
  }

  void _deliverPendingCommunityOpen() {
    if (!_pendingCommunityOpen || !mounted || _stage != _FlowStage.home) {
      return;
    }
    // Opening hold (Dec 2, 2026): the route push waits until the
    // opening finishes — the stash survives and
    // _onOpeningFinished delivers it.
    if (_splashVisible) return;
    _pendingCommunityOpen = false;
    unawaited(Navigator.of(context).push(
      SlidePageRoute<void>(
        reducedMotion: animationsDisabled(context),
        builder: (_) => CommunityToolScreen(backend: _tabsBackend),
      ),
    ));
  }

  // Takeover Phase 2 — app-lifetime billing sync (start + resume).
  // Null in the Lab and in tests (the production gate fails closed).
  //
  // SINGLE APP-OWNED INSTANCE (Vera takeover review): this flow
  // owns the one BillingService (inside _billingSync) for the
  // app's lifetime. It is threaded to the selling screens via
  // MainShell / OnboardingFlow below — screens consume it, never
  // construct or dispose their own. Ownership ends in this
  // State's dispose(), which disposes _billingSync (and with it
  // the service).
  BillingAppSync? _billingSync;

  /// RevenueCat (iOS only): the app-lifetime RC sync, mirroring
  /// [_billingSync]. Null on Android — Android never configures
  /// RevenueCat — and null when a test injected the service
  /// directly on the widget.
  RevenueCatAppSync? _revenueCatSync;

  Future<void> _startRevenueCatSync() async {
    try {
      final sync =
          await startRevenueCatAppSync(sessionStore: _sessionStore);
      if (!mounted) {
        // The flow is already gone: ownership ended before the
        // instance arrived, so dispose it here rather than leak
        // its customer-info subscription (the _startBillingSync
        // pattern).
        sync.dispose();
        return;
      }
      setState(() => _revenueCatSync = sync);
    } catch (_) {
      // RevenueCat must never block or crash app start; the iOS
      // Membership surfaces render their honest unavailable state
      // when no service is threaded.
      _revenueCatSync = null;
    }
  }

  Future<void> _startBillingSync() async {
    try {
      final sync = await startBillingAppSync(backend: _tabsBackend);
      if (!mounted) {
        // The flow is already gone: ownership ended before the
        // instance arrived, so dispose it here rather than leak
        // its purchase-updates subscription.
        sync?.dispose();
        return;
      }
      setState(() => _billingSync = sync);
    } catch (_) {
      // Billing must never block or crash app start; the Membership
      // screens surface billing errors visibly when opened.
      _billingSync = null;
    }
  }

  Future<void> _captureOnHealthWake() async {
    // Match resume's Home/session gate and use its single-flight
    // capture path. Landing Home already captures on cold starts.
    if (!mounted || _stage != _FlowStage.home) return;
    try {
      await HealthHistorySync.instance.captureOnAppOpen();
    } catch (_) {
      // A native wake is opportunistic, like background registration.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _foregroundLogRetry.stop();
      _foregroundHabitRetry.stop();
    }
    Analytics.observeLifecycle(state);
    // Crash breadcrumb: the app left the foreground under its own
    // steam, so the next launch must not read this run as killed.
    // Detached is the clean shutdown proper; paused is recorded too
    // because Android kills a backgrounded app without ever
    // delivering detached.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(CrashBreadcrumbStore.instance.markCleanExit());
    }
    // Forward resumes to the billing sync (native ON_RESUME →
    // checkSubscriptionStatus).
    if (state == AppLifecycleState.resumed) {
      // Email switching / background resume is not a product-data
      // trigger during the staging authentication/verification flow.
      // Transport guards also protect any app-level observers that run
      // independently of this lifecycle callback.
      if (TabsEnvironment.isStaging && _stage != _FlowStage.home) return;
      _billingSync?.onResumed();
      // Migraine timer: a resume refreshes the ongoing
      // notification's elapsed text and retries pending Trends
      // writes (Juno §B/§E).
      unawaited(_migraineController.onAppResumed());
      // Optimistic logging: a resume while home is likewise a retry
      // trigger for any unconfirmed log-entry upserts.
      if (_stage == _FlowStage.home) _retryPendingLogEntries();
      // H1-07: a resume while home is likewise a flush trigger
      // for staged medication change events.
      if (_stage == _FlowStage.home) _triggerMedicationChangeEventFlush();
      // C-08: a resume while home is likewise a flush trigger
      // for a staged onboarding finalize payload.
      if (_stage == _FlowStage.home) _triggerOnboardingSyncFlush();
      // App-open sync (founder directive, Oct 22, 2026): a return
      // from background while home is an app open — trigger the
      // open capture NOW, in the foreground (Juno F1), through
      // the shared single-flight. Resumes into welcome / login /
      // onboarding do not capture; those flows capture when they
      // land home.
      //
      // PACKAGE RESUME (Dec 9, 2026): the history store is
      // refreshed from disk BEFORE the capture is decided — if
      // the background isolate captured while the app was away,
      // its days are in memory for Home's paints and the
      // capture's cadence guard judges the fresh stamp, so the
      // redundant foreground capture never starts.
      final capture = _stage == _FlowStage.home
          ? () async {
              // VERA-RESUME revision: adopt the background's
              // coverage marks alongside its history (the
              // finality guard needs the marks to protect
              // the adopted fields), then re-check the
              // stage — a flow that left Home during the
              // refresh does not trigger a capture.
              //
              // RESUME round 3 (VERA-RESUME2): one chain —
              // disk marks read first (generation-pinned),
              // history adopted per field against them, and
              // marks adopted ONLY when the history
              // adoption was accepted, and only for the
              // (day, type) pairs whose values the
              // foreground now holds.
              await adoptBackgroundCaptureFromDisk(
                history: HealthHistoryStore.instance,
                coverage: HcCoverageStore.instance,
              );
              if (_stage != _FlowStage.home) return false;
              return _triggerAppOpenCapture();
            }()
          : null;
      // Refresh keep-alive tap, live half: a tap delivered to
      // the running singleTop MainActivity (onNewIntent) while
      // the app was backgrounded is consumed on resume and
      // routed to the same day-detail destination as a
      // score-ready tap.
      unawaited(_consumeKeepAliveTap());
      // Read the stored snapshot once the foreground health capture settles.
      unawaited(() async {
        await capture;
        await WearCompanionSync.instance.pushToday();
      }());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _weeklyCatchUpTimer?.cancel();
    _foregroundLogRetry.dispose();
    _foregroundHabitRetry.dispose();
    _healthWakeService?.onBackgroundHealthUpdate = null;
    // Opening hold teardown (Dec 2, 2026): never leave the
    // shared generation service held by a dead flow. No replay —
    // parked outcomes stay parked for the next launch rather
    // than presenting into a dying tree.
    ReportGenerationService.instance
        .setPresentationHeld(false, replay: false);
    if (_ownsMigraineController) _migraineController.dispose();
    // Ownership of the single billing service ends here (see
    // _startBillingSync): this is the only dispose of it.
    _billingSync?.dispose();
    _waterDerivation?.detach();
    _waterSync?.detach();
    _waterReminders?.detach();
    _waterLogMirror?.detach();
    // Same ownership end for the RevenueCat sync.
    _revenueCatSync?.dispose();
    // Round 31 — don't leave this flow's handler registered on the
    // backend after the flow is gone.
    if (TabsBackend.onSessionExpired == _onSessionExpired) {
      TabsBackend.onSessionExpired = null;
    }
    _exitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final useBanditWelcome = widget.banditWelcome &&
        defaultTargetPlatform == TargetPlatform.android;
    final preHomeTheme = useBanditWelcome && _stage != _FlowStage.home;
    final stack = Stack(
      children: [
        if (_stage == _FlowStage.welcome &&
            (_restoringStoredSession || _storedSessionReadFailed))
          Scaffold(
            backgroundColor: NotelColors.palette.background,
            body: SafeArea(
              child: Center(
                child: _storedSessionReadFailed
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Could not open your saved session',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: () => unawaited(_restoreSession()),
                              child: const Text('Try again'),
                            ),
                          ],
                        ),
                      )
                    : const CircularProgressIndicator(
                        color: NotelColors.primary,
                        semanticsLabel: 'Restoring your session',
                      ),
              ),
            ),
          )
        else if (_stage == _FlowStage.welcome &&
            !widget.universalOnboarding && !useBanditWelcome)
          WelcomeScreen(
            // "Get started" enters the pre-account value flow;
            // "Log In" is unchanged (plain login entry).
            onRegister: _enterPreAccountFlow,
            onLogin: () => _goLogin(false),
          )
        else if (_stage == _FlowStage.login || _stage == _FlowStage.welcome)
          LoginScreen(
            key: ValueKey(_stage),
            initialRegisterMode: _stage == _FlowStage.login && _loginIsRegister,
            showWelcomeInitially: _stage == _FlowStage.welcome &&
                useBanditWelcome,
            onWelcomeRegister: useBanditWelcome &&
                    _stage == _FlowStage.welcome &&
                    !widget.universalOnboarding
                ? _enterPreAccountFlow
                : null,
            isPreAccountRegister: _loginPreAccountOrigin,
            registrationTermsGate: widget.universalOnboarding,
            onProviderSignupSuccess: widget.universalOnboarding
                ? (s) {
                    if (_stage == _FlowStage.welcome) _stage = _FlowStage.login;
                    _onLoginSuccess(s.email, s.emailVerified,
                        acceptedSignupTerms: true);
                  }
                : null,
            onBack: _stage == _FlowStage.login ? _goWelcome : null,
            onLoginSuccess: (s) {
              if (_stage == _FlowStage.welcome) _stage = _FlowStage.login;
              _onLoginSuccess(s.email, s.emailVerified);
            },
            onRegisterSuccess: (s) {
              if (_stage == _FlowStage.welcome) _stage = _FlowStage.login;
              _onRegisterSuccess(s.email, s.emailVerified);
            },
            authApi: widget.authApi,
            sessionStore: widget.sessionStore,
          )
        else if (_stage == _FlowStage.verifyEmail)
          EmailVerificationScreen(
            email: _loggedInEmail ?? '',
            backend: _tabsBackend,
            sessionStore: _sessionStore,
            onVerified: () => unawaited(_onVerificationSuccess()),
            onEscape: () => unawaited(_onVerificationEscape()),
            onChangeEmail: widget.universalOnboarding &&
                    _verifyOrigin == _VerifyOrigin.compactRegister
                ? () => unawaited(_onVerificationEscape(changeEmail: true))
                : null,
          )
        else if (_stage == _FlowStage.resolving)
          // Founder fix (Oct 2026) — post-login routing is resolving
          // (see _resolveLoginRoute). A plain loading screen, on
          // purpose: the login form is unmounted so nothing on it
          // (back, a second submit) can race the routing decision.
          Scaffold(
            backgroundColor: NotelColors.palette.background,
            body: const Center(
              child: CircularProgressIndicator(color: NotelColors.primary),
            ),
          )
        else if (_stage == _FlowStage.onboarding)
          OnboardingFlow(
            initialStep: _onboardingStep,
            onboardingStore: _onboardingStore,
            onboardingSyncOutbox: widget.onboardingSyncOutbox,
            backend: _tabsBackend,
            healthConnectService: widget.healthConnectService,
            notificationService: widget.notificationService,
            sessionStore: _sessionStore,
            billingService: _billingSync?.service,
            revenueCatService: _revenueCat,
            emailVerified: _sessionEmailVerified,
            onVerifyEmail: () {
              setState(() {
                _verifyOrigin = _VerifyOrigin.login;
                _stage = _FlowStage.verifyEmail;
              });
            },
            preAccount: _preAccountMode,
            onPreAccountComplete: _onPreAccountGemsComplete,
            onComplete: _onOnboardingComplete,
            onDeclineConsent: _preAccountMode
                ? _onPreAccountDecline
                : () => unawaited(_onConsentDecline()),
          )
        else
          MainShell(email: _loggedInEmail,
              homeBackend: widget.tabsBackend,
              weatherApi: widget.weatherApi,
              locationService: widget.locationService,
              healthConnectService: widget.healthConnectService,
              billingService: _billingSync?.service,
              revenueCatService: _revenueCat,
              migraineController: _migraineController,
              onLogout: _onLogout),
        if (_splashVisible && animationsDisabled(context))
          // Audit 6c — reduced motion: the splash renders plain, with
          // no exit-sweep Transform/Opacity wrappers applied; it is
          // removed instantly when the 3900ms dismissal lands
          // (initState).
          const SplashScreen()
        else if (_splashVisible)
          AnimatedBuilder(
            animation: _exit,
            builder: (context, child) {
              // Opening splash replacement (Dec 1, 2026): pure
              // slide-up by exit progress × screenHeight — opacity
              // stays 1, NO alpha fade (the splash content has
              // already faded itself out by this point).
              return Transform.translate(
                offset: Offset(0, -_exit.value * screenHeight),
                child: child,
              );
            },
            child: const SplashScreen(),
          ),
      ],
    );
    if (!useBanditWelcome) return stack;
    return Theme(
      data: preHomeTheme
          ? BanditOnboardingStyle.apply(Theme.of(context))
          : Theme.of(context),
      child: stack,
    );
  }
}
