import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/billing_service.dart';
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart'
    show energyDayLabel;
import 'package:tabs_lab/src/data/crash_reporting.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/daily_score_refresh.dart'
    show ScoreCapture;
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/badge_store.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart'
    show historyDateStr;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/midnight_grace.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/summary_completeness.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_presenter.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_entry_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_screen.dart';
import 'package:tabs_lab/src/data/launch_trace.dart';
import 'package:tabs_lab/src/data/location_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/widget_sync.dart';
import 'package:tabs_lab/src/features/badges/badge_strings.dart';
import 'package:tabs_lab/src/features/badges/badge_widget.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/connections/connections_screen.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/daily_score_vocabulary.dart';
import 'package:tabs_lab/src/features/home/daily_score_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/features/home/home_mock_widgets.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';
import 'package:tabs_lab/src/features/home/checkin_sheets.dart';
import 'package:tabs_lab/src/features/home/checkin_summary_card.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';
import 'package:tabs_lab/src/features/home/flare_day_logging.dart';
import 'package:tabs_lab/src/features/home/intake_logging.dart';
import 'package:tabs_lab/src/features/home/good_day_logging.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/tools/community_screen.dart';
import 'package:tabs_lab/src/features/tools/medications_screen.dart';
import 'package:tabs_lab/src/features/home/hc_repair_card.dart';
import 'package:tabs_lab/src/features/home/health_connect_banner.dart';
import 'package:tabs_lab/src/features/home/home_checkin_strip.dart';
import 'package:tabs_lab/src/features/home/migraine_block.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_drop_presenter.dart';
import 'package:tabs_lab/src/features/home/gem_store_screen.dart';
import 'package:tabs_lab/src/features/home/streak_screen.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

part 'home_screen_daily_score.dart';
part 'home_screen_completion.dart';
part 'home_screen_checkin.dart';
part 'home_screen_intake.dart';
part 'home_screen_health_streak.dart';
part 'home_screen_rewards.dart';
part 'home_screen_navigation.dart';
part 'home_screen_drawer.dart';
part 'home_screen_layout.dart';

/// Home polish round 4 (Part B) — how far the Today Summary card's
/// widget box tucks UP over the Bandit slot's bottom edge in the
/// overlap stack (see the body build). The card carries a 6dp top
/// margin, so the card's OPAQUE surface covers the bottom
/// 32 − 6 = 26dp of the chair — 26 / 336.2 ≈ 7.7% of the enlarged
/// slot's height, inside the founder's 5–8% tuck band. The stack's
/// flow height still ends at the card's bottom edge, so nothing
/// below the card moves.
///
/// Round 5 (founder, Nov 10, 2026, from his own phone at the round-4
/// value of 24): the chair's bottom rim still read as sitting ON the
/// card's top border — at 24 the opaque surface began within ~0.4dp
/// of the chair's lowest rendered edge (frame y=940 of 992 →
/// ≈318.6dp in slot coordinates, vs the opaque top at ≈318.2dp).
/// At 32 the opaque top lands at ≈310.2dp, so the border line
/// crosses the chair ~8dp above its bottom rim and no chair bottom
/// edge shows in front of the card.
const double kBanditSummaryOverlap = 32;

/// Home polish round 5 (workstream f) — the check-in band's
/// event-counter auto-advance interval. The founder asked for
/// the band's events to cycle "every couple seconds" (Nov 10,
/// 2026): 3 seconds, founder-tunable. The rotator's native
/// default stays 10s on its other surface (the legacy streak
/// row); only the band overrides it.
const Duration kHomeBandCounterRotationInterval = Duration(seconds: 3);

/// Round 4 — home screen, background only (native `today` route).
///
/// Round 5: after a real login, shows a small centered
/// "Logged in as {email}" indicator. TEMPORARY — it exists only so the
/// founder can verify login worked; it goes away when real home content
/// lands.
///
/// Round 6 — Today header (native `TodayScreen.kt` topBar):
/// - AppBar, container `NotelBackground`, title "Today" (22sp Black,
///   `NotelTextPrimary`), no navigation icon.
/// - Weather action (64dp wide): `"{temp}°"` (14sp Bold, textPrimary 80%)
///   + cloud icon (20dp, primary 70%). The temp renders ONLY when real
///   data has loaded — never placeholder zeros; icon alone until then.
///   Tap is a no-op for now (the native weather sheet doesn't exist yet).
/// - Watch action: watch icon (24dp, `NotelPrimary`). Native calls
///   `onNavigateToConnections` here; that screen doesn't exist yet, so
///   the tap is a no-op for now.
/// Round 8 — Today Summary + Weekly Snapshot cards sit under the streak
/// row (native `TodayScreen.kt` items 3 and 3B). Data sources aren't wired
/// yet, so both cards show their native empty states; the snapshot metric
/// switcher is live across all 7 metrics. The "Logged in as" indicator
/// stays below them until real home content lands.
/// Round 10 — tapping the weather icon asks for the device location
/// (system permission dialog) and upgrades the IP-based temp to a
/// GPS-based one. Denial or disabled services fall back silently to
/// the IP fetch — never an error, never a fake zero.
/// Round 12 — the watch icon opens the data-connections screen
/// (Health Connect permission flow + retired-Fitbit notice).
/// Round 21 — the "How are you feeling?" check-in card is the FIRST
/// item on Home (native `TodayScreen.kt` item 0, above the vitals
/// strip). Its visibility and writes run through the sync pull +
/// `POST /api/sync/entries`, mirroring native `EnergyCheckInViewModel`:
/// shown only while no check-in entry exists for the current energy
/// day (04:00 local boundary); one tap logs the uneditable
/// 'Daily Ranking' entry and the card slides away. See
/// `feeling_checkin_card.dart` for the full native trace.
/// Round 23 — Home tracks the Health Connect STATUS ENUM (not just a
/// bool): when the status is not fully connected AND the biometrics
/// are empty, a slim banner under the vitals strip explains the "--"
/// cells and deep-links to Connections (partial grants get their own
/// wording). Connected-but-empty keeps the plain "--", no banner.
/// See `health_connect_banner.dart`.
/// Round 34 — the streak row's right slot is the native rotating
/// event-counter pager (native `TodayScreen.kt` section 2 — native
/// DOES surface its Settings event counters on Today; the
/// `📅 ${firstEvent.title}` line at TodayScreen.kt:461 is only the
/// zero-counter FALLBACK and its `firstEvent` is an
/// `UpcomingEventItem` built from today's reminders in
/// `TodayViewModel`, not a counter). Counters come from the SAME
/// profile-synced source Settings round 29 uses (the sync pull's
/// `profile.eventCounters`, decoded via [SettingsProfileData]), so
/// archiving in Settings removes a counter from Home and vice versa.
/// Cached counters render instantly (account-bound [HomeDataCache],
/// stale-while-revalidate); zero active counters render no slot.
/// Round 38 — the temporary "Logged in as {email}" label (Rounds 5/8,
/// founder verification only) is REMOVED from Home at the founder's
/// request: the signed-in email is no longer rendered anywhere on
/// this screen. The [HomeScreen.email] value itself stays — it is
/// internal plumbing (account-binding for the counters cache and
/// the email forwarded to the Settings screen pushed from Home),
/// never visible text here. The email still belongs on Settings.
class HomeScreen extends StatefulWidget {
  /// The signed-in account email. INTERNAL ONLY (Round 38): used to
  /// account-bind the Home counters cache and forwarded to the
  /// Settings screen pushed from Home. Never rendered on Home.
  final String? email;
  final WeatherApiClient? weatherApi;

  /// Injectable for tests; defaults to the real geolocator wrapper.
  final LocationService? locationService;

  /// Injectable for tests; defaults to a real HealthConnectService.
  /// Shared with the connections screen (and future onboarding) — state
  /// is persisted, so any instance sees the same connection.
  final HealthConnectService? healthConnectService;

  /// Injectable for tests; defaults to [CosmeticsService.instance].
  /// Home fires this service's app-open profile refresh from
  /// initState, independently of the gems settle chain (Bandit
  /// cosmetics cold-start fix, Nov 29, 2026).
  final CosmeticsService? cosmeticsService;

  /// Injectable for tests; defaults to a real repository built from
  /// [healthConnectService]. Lets tests control (or stall) the
  /// background health-data load.
  final HealthRepository? healthRepository;

  /// Injectable for tests (round 21 check-in); defaults to the
  /// [HealthRepository]'s backend so Home shares one sync-pull cache.
  final TabsBackend? tabsBackend;

  /// Injectable for tests (counter-mutation durability, Oct 2026);
  /// defaults to the real on-device store. Home's counter load reads
  /// the locally persisted deleted-counter tombstones from here (the
  /// same store Settings writes at delete time) so a pulled list
  /// that still carries a deleted id cannot resurrect it on Home
  /// either. Forwarded to the Settings screen pushed from the
  /// counter slot so both surfaces share one store in tests.
  final SettingsStore? settingsStore;

  /// Round 34 — forwarded to the Settings screen pushed from the
  /// counter slot, so a logout started there still exits to the
  /// welcome flow (the shell owns that callback).
  final VoidCallback? onLogout;

  /// R70 Daily Score — injectable for tests; defaults to the
  /// shared history store singleton.
  final HealthHistoryStore? healthHistoryStore;

  /// Energy Battery v1 — injectable for tests; defaults to the
  /// shared battery store singleton.
  final EnergyBatteryStore? energyBatteryStore;

  /// Daily Score snapshot capture (founder amendment, Oct 20,
  /// 2026) — injectable for tests; defaults to a non-forced capture
  /// through a [HealthHistorySync] bound to the score store, run
  /// before the score load computes anything.
  final ScoreCapture? dailyScoreSnapshotCapture;

  /// Daily Score server sync (Oct 28, 2026) — injectable for
  /// tests; forwarded to Home's engine run, its snapshot sync,
  /// and the pushed Daily Score screen. When null, production
  /// resolution applies (see [_HomeScreenState._scoreSync]): the
  /// shared instance when Home is on the shared store, no sync
  /// when a test injected a store.
  final DailyScoreSync? dailyScoreSync;

  /// The app-owned billing service (single instance), forwarded
  /// to the Settings screen pushed from the counter slot.
  final BillingService? billingService;

  /// The app-owned RevenueCat service (single instance, iOS),
  /// forwarded beside [billingService] to the same Settings
  /// pushes.
  final RevenueCatService? revenueCatService;

  /// The shared app-level migraine controller (app wiring in
  /// main.dart). Home consumes its one-shot pending-details signal
  /// (notification tap → attack ended → details form, Juno §C) and
  /// forwards the controller to the Today Summary card.
  final MigraineController? migraineController;

  /// Phase 1 item 1 — the entry outbox the flare-day commit stages
  /// through (the shipped VC 100107 optimistic mechanism). Injectable
  /// for tests; defaults to the shared singleton every other entry
  /// writer uses.
  final LogEntryOutbox? logEntryOutbox;

  /// VC 100138 — injectable for tests; defaults to the real
  /// on-device service. Used ONLY for the check-in reminder
  /// re-projection that runs after a feeling check-in is saved
  /// (see [_HomeScreenState._syncCheckInReminderAfterSave]).
  final ReminderNotificationService? notificationService;

  /// Drawer nav fade (founder, Nov 20, 2026) — reports this
  /// screen's drawer opening/closing to the shell, which owns the
  /// bottom nav dock: the dock fades out while the drawer is open
  /// and back in when it closes. The dock is a shell-level overlay
  /// sibling ABOVE this Scaffold, so it cannot hear the drawer on
  /// its own. Optional: standalone hosts (tests, pushed routes)
  /// have no dock to fade and simply pass nothing.
  final ValueChanged<bool>? onDrawerOpenChanged;

  /// Midnight Grace (Nov 21, 2026) — the shell-owned grace
  /// controller. Optional: standalone hosts (tests, pushed routes)
  /// have no shell above them and simply never see grace. When
  /// present, Home registers its closing-day completeness
  /// evaluator with the controller, gates its app-open settlement
  /// while a window is live, and renders the band element.
  final MidnightGraceController? graceController;

  /// Unified Report (Lane 2) test seam: the membership check
  /// behind the drawer's "Generate Weekly Report" entry.
  /// Production defaults to the Membership screen's own
  /// entitlement value — [SettingsProfileData.fromPull]'s
  /// `isUnlimited` parsed from the sync pull (the exact factory
  /// and field Settings renders its Membership page from, so
  /// the two can never disagree; an admin-only account, whose
  /// pull carries `isAdmin` with `isUnlimited` unset, reads as
  /// a member) — fail-closed: an unresolved or failed check
  /// leaves the entry dimmed and routing to Membership.
  final Future<bool> Function()? reportMembershipCheck;

  /// Tabs Wrapped (Dec 2026) — injectable for tests; defaults to
  /// the real payload service. Home reads it for the Wrapped
  /// banner (shown until the year's Wrapped is viewed) and
  /// forwards it to the drawer's Wrapped entry screen.
  final WrappedService? wrappedService;

  const HomeScreen(
      {super.key,
      this.email,
      this.weatherApi,
      this.locationService,
      this.healthConnectService,
      this.cosmeticsService,
      this.healthRepository,
      this.tabsBackend,
      this.settingsStore,
      this.onLogout,
      this.healthHistoryStore,
      this.energyBatteryStore,
      this.dailyScoreSnapshotCapture,
      this.dailyScoreSync,
      this.billingService,
      this.revenueCatService,
      this.migraineController,
      this.logEntryOutbox,
      this.notificationService,
      this.graceController,
      this.reportMembershipCheck,
      this.wrappedService,
      this.onDrawerOpenChanged});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with WidgetsBindingObserver {

  /// The resolved Daily Score server sync (Oct 28, 2026): an
  /// injected one wins; production (no store injected — Home is
  /// on the shared store) resolves to [DailyScoreSync.instance];
  /// a test that injected a store without a sync gets NO sync.
  DailyScoreSync? get _scoreSync =>
      widget.dailyScoreSync ??
      (widget.healthHistoryStore == null ? DailyScoreSync.instance : null);

  // ── Round 13: real health data ──────────────────────────────────────────
  late final HealthRepository _healthRepo;
  TodayVitals? _vitals;
  int? _currentStreak;
  int? _bestStreak;

  /// Added scope (Nov 19, 2026) — whether today is complete per
  /// the SETTLED streak state (its countedDays contain today, the
  /// streak screen's todayDone rule). Written ONLY where the
  /// settled state writes [_currentStreak]/[_bestStreak] (app-open
  /// settlement, summary completion, streak-screen return), from
  /// that same state — the pill flame's lit source. False until a
  /// settled state lands: the flame renders grey, never lit on the
  /// provisional pulled counters or the cache seed.
  bool _streakTodayComplete = false;

  // ── Round 23: Health Connect status (enum, not just a bool) ────────────
  /// Null until the first live status check lands — the banner never
  /// shows on a guess, and cached vitals render first regardless.
  HealthConnectStatus? _hcStatus;

  /// iOS surface truth (Juno Heart/Home addendum §3.0) — on iOS the
  /// banner gate reads THIS probe state alone; the Android status
  /// derivation ([_hcStatus], the stale flag, the null→notConnected
  /// fallback) never reaches the banner on iOS. Null until the
  /// first iOS probe lands (no banner on a guess, as on Android).
  IosHealthAvailabilityState? _iosHealthState;

  /// Phase 2 PR-2 — the stale/wedged half of the availability
  /// snapshot: true when `probeAvailability()` reports
  /// [HcAvailability.staleWedged] (full grant, real read probe
  /// blocked). [_hcStatus] then carries the presentation status
  /// (notConnected — the same fallback the old caught stale throw
  /// produced) and this flag selects the banner's plain-language
  /// stale copy. Stale is DATA in the snapshot, never a throw and
  /// never a rendered code (Juno ruling, condition 1).
  bool _hcStaleGrant = false;

  /// HC Grant Hardening §3.2/§3.3 — the wedged state for the
  /// repair card: the probe reports the stale wedge
  /// ([HcAvailability.staleWedged]) OR this load's own core reads
  /// failed with a SecurityException while granted
  /// ([TodayVitals.coreReadWedged]). While true, the repair card
  /// REPLACES the banner in its slot under the vitals strip; the
  /// flag is re-derived on every load, so the card's dismissal is
  /// state-derived (reads flowing again ⇒ gone), never latched.
  bool _hcWedged = false;

  /// The repair card's second step (remove-access directions),
  /// set when an in-place repair attempt did not clear the wedge;
  /// cleared whenever the wedge itself clears.
  bool _hcRepairSecondStep = false;
  bool _hcRepairing = false;

  /// The plain-language message of the last FAILED repair attempt
  /// ([HcRepairOutcome.failed]), rendered under the repair card —
  /// the Heart screen's error-line pattern (§3.3). The failure's
  /// CODE never renders (Juno condition 1); it goes to the log
  /// only. Cleared when a new attempt starts, when an attempt ends
  /// in any other outcome, and whenever the wedge itself clears.
  String? _hcRepairError;

  // ── Round 21: feeling check-in ───────────────────────────────────
  /// False until the sync pull proves no check-in exists for the
  /// current energy day (native's view model also starts hidden and
  /// only shows the card once the entry flow says so). A failed pull
  /// keeps the card hidden — the honest state, never a guess.
  bool _feelingVisible = false;

  /// Home mock redesign (Dec 18, 2026): the three vitals rings'
  /// metrics, left to right; swapped by tapping a ring and kept in
  /// [SettingsStore.homeRingMetricsKey].
  List<SnapshotMetric> _ringMetrics = kDefaultHomeRingMetrics;

  /// Double-tap guard (native `tapInFlight`): one tap, one entry.
  bool _feelingTapInFlight = false;
  String? _feelingCategoryId;

  // ── Merged check-in flow (Juno ruling Oct 28, 2026) ─────────────
  /// Null until the sync pull resolves the Symptoms category (spec
  /// §4.2 honesty pattern: hide rather than misfile). The good-day
  /// record files under the Mood & Energy category — the check-in's
  /// own category, [_feelingCategoryId].
  String? _flareCategoryId;

  /// Today's three records, each DERIVED from the entry set (pulled
  /// entries overlaid with the outbox's pending local entries) —
  /// never persisted as separate state. Per-record gate (Juno
  /// Item 11): a record appears here only after ITS local stage
  /// succeeded, so a failed flare/good stage leaves the summary
  /// showing the ranking alone.
  QuickLogEntry? _checkInToday;
  QuickLogEntry? _flareToday;
  QuickLogEntry? _goodToday;

  /// The latest Item 11 live-region announcement label (a flare or
  /// good-day commit label), carried by the summary card. Null
  /// until a flare/good record commits this session.
  String? _checkInAnnouncement;

  /// The last known entry set AS MERGED with the outbox overlay —
  /// the Quick Log pattern (an entry whose push has landed stays in
  /// the local view even after its queue record leaves the outbox,
  /// until the next pull confirms it). Re-deriving against a stale
  /// raw pull instead would un-log a just-committed record.
  List<QuickLogEntry> _mergedEntries = const [];

  /// Commit guards: a double-tap or retry amends, never duplicates.
  bool _flareCommitInFlight = false;
  bool _goodCommitInFlight = false;

  // ── Phase 1 item 4: salt & fluid tracking ───────────────────────
  /// Null until the sync pull resolves the Hydration category BY
  /// NAME (no fallback — spec §4.1/Q4): the intake card renders
  /// only once it resolves, and never on a miss.
  String? _intakeCategoryId;

  /// The last known entry set AS MERGED with the outbox overlay —
  /// the local view intake derivation reads, so a just-pushed entry
  /// stays counted even after its queue record leaves the outbox,
  /// until the next pull confirms it.
  List<QuickLogEntry> _intakeEntries = const [];

  /// Today's intake rows + totals, DERIVED from [_intakeEntries]
  /// on every change (never persisted as separate state).
  List<QuickLogEntry> _intakeTodayEntries = const [];
  IntakeDayTotals? _intakeTotals;

  /// Target versions + the version in force today, and the
  /// remembered quick-add presets — device-local settings
  /// (SettingsStore), loaded by [_loadIntakeState].
  List<IntakeTargetVersion> _intakeTargetVersions = const [];
  IntakeTargetVersion? _intakeTargetsToday;

  LogEntryOutbox get _outbox => widget.logEntryOutbox ?? LogEntryOutbox.instance;

  SettingsStore get _settingsStore => widget.settingsStore ?? SettingsStore();

  IntakeSettings get _intakeSettings => IntakeSettings(_settingsStore);

  // ── Round 34: event counters ─────────────────────────────────────
  /// Active counters in Settings list order. Empty until the cache or
  /// the first pull proves otherwise — the slot renders nothing while
  /// empty (honest state, no placeholder).
  List<EventCounterItem> _counters = const [];

  TabsBackend get _backend => widget.tabsBackend ?? _healthRepo.backend;

  // ── R70 Daily Score ─────────────────────────────────────────────
  /// Today's persisted Daily Score; null while no score exists
  /// for today (the header circle renders its building or pending
  /// state — never a number from nothing). Paint-first (Oct 22,
  /// 2026): today's row is read from the store and painted as
  /// soon as it lands; the snapshot capture + compute trigger
  /// then refresh it in the background (see [_loadDailyScore]).
  int? _todayScore;

  /// Today's score, or its third component, is still waiting for data.
  bool _todayScorePending = false;

  List<DailyScoreComponent> _todayMissing = const [];

  /// A two-leg score is provisional until the third component counts.
  bool _todayScoreProvisional = false;

  BatteryResolvedToday? _batteryToday;

  /// VC 100138 — the reminder service for the check-in
  /// re-projection; see [HomeScreen.notificationService].
  late final ReminderNotificationService _checkInNotifs;

  /// The check-in notification-sync chain (the habits pattern,
  /// VC 100137): re-projections execute strictly in initiation
  /// order and no caller ever awaits them. Every link catches
  /// its own failures, so the chain never completes with an
  /// error.
  Future<void> _checkInNotifSyncChain = Future<void>.value();

  // ── Streak upgrade: Daily Summary completion → celebration ────
  /// The completion watcher (D11): re-evaluated on check-in
  /// commit, any log-entry commit (the outbox listener), Home
  /// load, and app resume; fires recordSummaryComplete exactly
  /// once per open feeling day and hands the result to the
  /// celebration screen. The nickname (Juno §6a/§9a source) comes
  /// from the pull's top level, loaded with the check-in state.
  SummaryCompletionWatcher? _completionWatcher;
  String? _nickname;

  // ── Midnight Grace (Nov 21, 2026) ─────────────────────────────
  /// The shell-owned grace controller (widget.graceController),
  /// resolved once at initState. Null on standalone hosts — every
  /// grace touchpoint below is then inert and behavior is exactly
  /// the shipped one.
  MidnightGraceController? _grace;

  /// The closing day of the completion the watcher is ABOUT to
  /// present, set by the grace evaluation branch immediately
  /// before it calls the watcher (whose onCompletion runs
  /// synchronously inside that call, ahead of its first await, so
  /// [_presentCompletion] can read this). [_presentCompletion]
  /// otherwise derives the completed day from the wall clock —
  /// which under grace is the NEW day, while the day that counted
  /// is the closing one (the gem grants validate against the
  /// counted day server-side). Null for every non-grace fire.
  DateTime? _pendingCompletionDayStart;

  /// This Home's evaluator registration on the controller (kept so
  /// dispose can unregister exactly this closure).
  Future<bool> Function(DateTime, DateTime)? _graceEvaluator;

  /// The controller's previous onGraceEnded (restored on dispose).
  void Function(GraceEndReason, GraceWindow)? _graceEndedBefore;

  /// Gems — the server gem balance for the Home gem pill. Null
  /// until a server payload lands (pull / grant / spend); the pill
  /// renders only on a real value, never a local guess. Kept in
  /// step by the [GemService] listener (the service adopts every
  /// server payload) plus the streak-record pulls below.
  int? _gemBalance;

  /// Chests — the unopened-chest count for the gem pill badge.
  /// Kept in step by the [ChestService] listener; 0 hides the
  /// badge (the pre-chests pill exactly).
  int _chestCount = 0;

  // ── Bounded re-settlement (skip-counts-complete, Nov 25, 2026) ──
  /// The one-shot predicate-transition heal (see
  /// [SummaryResettlement]): runs inside the app-open settlement,
  /// after the streak record is pulled and BEFORE [recordOpen]'s
  /// rollover settlement — a skip-completed past day must count
  /// through its summary, not be freeze-bridged by the rollover
  /// that follows. It never presents a celebration; its only
  /// follow-on is the gem claim chain (see
  /// [_maybeResettleSkippedDays]).
  SummaryResettlement? _resettlement;
  /// Evaluations are SERIALIZED through this chain: Home's
  /// triggers cluster (the load settle and the outbox listener
  /// can land in the same microtask burst), and the watcher's
  /// fired-marker guard is designed for one evaluation at a time
  /// — two concurrent evaluations could both pass the
  /// not-yet-fired check before either writes the marker and
  /// double-fire the celebration. The evaluation body never
  /// throws (fail-safe catch inside), so the chain never wedges.
  Future<void> _completionEvalChain = Future<void>.value();

  /// The resolved inputs of one completeness evaluation for the
  /// feeling day starting at [dayStart]: the watcher context (the
  /// day's attested plan + the merged entries + the mood category)
  /// and the streak-record seeds the watcher call mirrors. Shared
  /// by the D11 evaluation below and the Midnight Grace closing-day
  /// evaluator — one resolution path, so a grace evaluation reads
  /// exactly the evidence a normal evaluation would.
  /// [evidenceWindowEnd] is the grace override (the deadline);
  /// null keeps the day's own +24h evidence window.
  Future<
      ({
        SummaryCompletionContext context,
        bool pullSucceeded,
        int? seedCurrent,
        int? seedBest,
        String? seedStateJson,
        int? seedPurchasedFreezes,
      })> _resolveCompletionInputs({
    required DateTime dayStart,
    DateTime? evidenceWindowEnd,
  }) async {
    final rec = await _healthRepo.loadStreakRecord();
    final profile = await _backend.fetchProfile();
    final categories = await _backend.fetchLogCategories();
    // P0 fix (Defect A2): the NULLABLE habits fetch — a failed
    // fetch (null) must not read as "no habits planned" in the
    // attestation below (fetchHabits collapses failure to []).
    final habits = await _backend.fetchHabitsOrNull();
    String? email;
    try {
      email = await _backend.readEmail();
    } catch (_) {
      email = null;
    }
    final localState = await TodayPlanStore.instance.load(
      email: email,
      todayStr: dateStrOf(dayStart),
    );
    AttestedPlan? attestedPlan;
    if (profile != null) {
        final meds = <SummaryMedication>[];
        for (final row
            in TabsBackend.decodeProfileList(profile['medications'])) {
          final med = SummaryMedication.fromBlobRow(row);
          if (med != null) meds.add(med);
        }
        final reminders = <SummaryReminder>[];
        final rows = TabsBackend.decodeProfileList(profile['reminders']);
        for (var i = 0; i < rows.length; i++) {
          final rem =
              SummaryReminder.fromBlobRow(rows[i], fallbackId: -(i + 1));
          if (rem != null) reminders.add(rem);
        }
        final plan = buildPlanForFeelingDay(
          feelingDayStart: dayStart,
          medications: meds,
          reminders: reminders,
          habits: habits ?? const [],
          localState: localState,
          entries: _mergedEntries,
          medicationCategoryId: resolveSummaryCategoryId(
            categories,
            name: 'Medication',
            fallbackId: 8,
          ),
          goalsCategoryId: resolveSummaryCategoryId(
            categories,
            name: 'Goals & Habits',
            fallbackId: 4,
          ),
          evidenceWindowEnd: evidenceWindowEnd,
        );
        // P0 fix (Defect A2): AUTHORITATIVE attestation — each
        // plan input attests ITSELF at the decode layer (field
        // present + decodable; habits fetch answered). The pre-fix
        // proxy `profile != null` let an absent/partial payload
        // read plannedCount == 0 and fire on the check-in alone.
        attestedPlan = AttestedPlan(
          plan: plan,
          attestation: PlanAttestation(
            medicationsResolved:
                profileListFieldResolved(profile, 'medications'),
            remindersResolved:
                profileListFieldResolved(profile, 'reminders'),
            habitsResolved: habits != null,
          ),
        );
      }
    return (
      context: SummaryCompletionContext(
        attestedPlan: attestedPlan,
        entries: _mergedEntries,
        moodCategoryId:
            resolveFeelingCategoryId(categories) ?? _feelingCategoryId,
      ),
      pullSucceeded: rec.succeeded,
      seedCurrent: rec.current,
      seedBest: rec.best,
      seedStateJson: rec.stateJson,
      seedPurchasedFreezes: rec.purchasedFreezes,
    );
  }

  /// The grace window this Home last reacted to (identity-compared)
  /// — the controller notifies on every 250ms tick, and only the
  /// open/close transitions concern Home's own state.
  GraceWindow? _graceSeenWindow;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // App resume is a D11 re-evaluation trigger (and a widget
    // re-sync point: the pose/state refresh at existing sync
    // points is the recorded D14 contract).
    if (state == AppLifecycleState.resumed && mounted) {
      _queueSummaryCompletionEvaluation();
    }
  }

  /// Unified Report (Lane 2): the drawer's report-entry
  /// membership state — null while the check runs (renders
  /// dimmed), true for members.
  bool? _reportMember;

  /// `setState` for the part-file extensions, which may not call the
  /// protected member directly.
  void _update(VoidCallback fn) => setState(fn);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_resolveReportMembership());
    unawaited(_loadWrapped());
    // Midnight Grace: register this Home's closing-day evaluator +
    // end handler with the shell's controller. Home is the only
    // surface that can answer "is the closing day incomplete?" —
    // the controller owns the window, Home owns the evidence.
    _grace = widget.graceController;
    final grace = _grace;
    if (grace != null) {
      _graceEvaluator = _evaluateClosingDayIncomplete;
      grace.closingDayIncompleteEvaluator = _graceEvaluator;
      _graceEndedBefore = grace.onGraceEnded;
      grace.onGraceEnded = _onGraceEnded;
      grace.addListener(_onGraceChanged);
      _graceSeenWindow = grace.activeWindow;
      // Provisional window (the crossing happened while Home was
      // not mounted — e.g. the user was on another tab): resolve
      // it against the real evidence now that Home is here. If the
      // closing day is in fact complete, the window closes as
      // alreadyComplete; if incomplete, it simply runs on.
      final active = grace.activeWindow;
      if (active != null) {
        unawaited(() async {
          final incomplete = await _evaluateClosingDayIncomplete(
            active.closingDayStart,
            active.deadline,
          );
          if (!incomplete && grace.activeWindow == active) {
            grace.resolveAlreadyComplete();
          }
        }());
      }
    }
    GemService.instance.addListener(_onGemBalanceChanged);
    ChestService.instance.addListener(_onChestInventoryChanged);
    // A cached server balance from an earlier payload paints the
    // gem pill on the first frame; the settle below refreshes it.
    _gemBalance = GemService.instance.balance;
    _chestCount = ChestService.instance.totalCount;
    _checkInNotifs =
        widget.notificationService ?? LocalReminderNotificationService();
    _healthRepo = widget.healthRepository ??
        HealthRepository(
          hc: widget.healthConnectService ?? HealthConnectService(),
        );
    // Round 16 — stale-while-revalidate: seed the numbers from the
    // cache so they render on the first frame (no "--" flash on tab
    // switches or cold start). The refresh below runs in the background
    // and swaps in silently when it differs.
    final cached = HomeDataCache.instance.snapshot;
    if (cached.vitalsLoaded) _vitals = cached.vitals;
    // PACKAGE VITALS (Dec 9, 2026) — first-open-of-the-day seed:
    // HomeDataCache vitals are date-bound, so the day's first open
    // painted "--" for sleep until the live read landed. Last
    // night's sleep is settled data the history store already
    // holds; seed the pill from it (memory-only peek, no disk, no
    // Health Connect). The live load replaces the seed when it
    // lands. The zero rule applies (0 = failed read, never seed).
    if (_vitals?.sleepMinutes == null) {
      final store = widget.healthHistoryStore ?? HealthHistoryStore.instance;
      // Owner gate (VERA-VITALS revision): the seed serves
      // only the session's own rows — a store bound to a
      // different account (or to any account, when this
      // session's account is unknown) never seeds this
      // screen. The restore claims the store for the session
      // account before the shell mounts; this gate is the
      // display-side half of that discipline.
      final storeOwner = store.ownerEmail;
      final sessionEmail = widget.email?.trim().toLowerCase();
      final seedAllowed = storeOwner == null || storeOwner == sessionEmail;
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final stored = seedAllowed
          ? store
              .peekDay('${now.year}-${two(now.month)}-${two(now.day)}')
              ?.sleepMinutes
          : null;
      if (stored != null && stored > 0) {
        _vitals = TodayVitals(
          heartRate: _vitals?.heartRate,
          activeCalories: _vitals?.activeCalories,
          sleepMinutes: stored,
          logCountToday: _vitals?.logCountToday ?? 0,
          coreReadWedged: _vitals?.coreReadWedged ?? false,
        );
      }
    }
    if (cached.streakLoaded) {
      _currentStreak = cached.currentStreak;
      _bestStreak = cached.bestStreak;
    }
    // Round 34 — cached counters seed the first frame the same way;
    // day counts recompute from the target dates at render time, so
    // a cached counter never shows a stale count.
    if (cached.countersLoaded) _counters = cached.counters;
    // Round 60 — launch milestone: Home's first frame is seeded
    // from the on-device snapshot (the paint-before-network proof
    // lives in launch_perf_r60_test.dart: this seed is synchronous
    // and the refresh below is entirely behind it).
    if (cached.vitalsLoaded || cached.streakLoaded || cached.countersLoaded) {
      LaunchTrace.instance.mark(LaunchTrace.homeSeededFromCache);
    }
    // Bandit cosmetics cold-start fix (Nov 29, 2026): the app-open
    // cosmetics refresh fires HERE, at Home init, independently of
    // the gems settle chain — parallel and fail-soft, with its own
    // try/catch (see _refreshCosmeticsOnOpen). It used to run as
    // the tail of _syncGemsOnOpen, after three awaited network
    // steps inside one shared try/catch, so a throw or stall
    // upstream skipped it for the whole session and Home sat on
    // the default Bandit/chair/book until a Gem Store visit landed
    // the store's own pull. The cold-start look itself is seeded
    // even earlier, from the locally persisted profile blob at
    // app init (CosmeticsService.hydrateFromDisk in main.dart).
    unawaited(_refreshCosmeticsOnOpen());
    _loadHealthData();
    unawaited(_loadRingMetrics());
    _loadCheckInState();
    _outbox.addListener(_onCheckInOutboxChanged);
    _loadIntakeState();
    _outbox.addListener(_onIntakeOutboxChanged);
    _loadCounters();
    _loadDailyScore();
    // Round 60 — non-essentials defer until AFTER the first frame:
    // the widget publish never competes with first paint. It was
    // already fire-and-forget; it now also STARTS after the frame.
    // (Round 59 discipline holds: the widget
    // push still goes through WidgetSync's serialized latest-wins
    // drain, and the refresh re-pushes through
    // HomeDataCache.persist() when it lands.)
    // Migraine details form (Juno §C): consume the controller's
    // one-shot pending-details signal — raised when a notification
    // tap ended the attack — exactly once, here on Home. Checked on
    // mount (cold-start launch tap) and on every controller change
    // (foreground/background tap while Home is alive).
    widget.migraineController?.addListener(_onMigraineChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _maybeShowMigraineDetails();
      // Round 50 — push the cached snapshot to the home-screen
      // widget, so the widget matches what the strip shows even
      // before the background refresh completes. Signed-in when
      // this Home is account-bound (session email or a cache owner)
      // or the cache actually holds a completed load; a completely
      // empty, unbound cache pushes the signed-out payload instead,
      // so a previous account's numbers never linger.
      unawaited(WidgetSync.pushSnapshot(
        cached,
        signedIn: widget.email != null ||
            cached.ownerEmail != null ||
            cached.vitalsLoaded ||
            cached.streakLoaded,
      ));
    });
  }

  // ── Migraine details form (Juno §C) ─────────────────────────────
  bool _migraineFormShowing = false;

  @override
  void dispose() {
    final grace = _grace;
    if (grace != null) {
      grace.removeListener(_onGraceChanged);
      if (identical(
          grace.closingDayIncompleteEvaluator, _graceEvaluator)) {
        grace.closingDayIncompleteEvaluator = null;
      }
      if (grace.onGraceEnded == _onGraceEnded) {
        grace.onGraceEnded = _graceEndedBefore;
      }
    }
    WidgetsBinding.instance.removeObserver(this);
    GemService.instance.removeListener(_onGemBalanceChanged);
    ChestService.instance.removeListener(_onChestInventoryChanged);
    _completionWatcher?.dispose();
    widget.migraineController?.removeListener(_onMigraineChanged);
    _outbox.removeListener(_onCheckInOutboxChanged);
    _outbox.removeListener(_onIntakeOutboxChanged);
    super.dispose();
  }
  // ── Phase 1 item 4: salt & fluid tracking ──────────────────────
  //
  // Writes ride the shipped VC 100107 optimistic mechanism
  // (LogEntryOutbox): allocate the id through the outbox's post-load
  // allocation, stage durably on device FIRST, apply on screen, and
  // flush in the background through the existing /api/sync/entries
  // upsert. This flow never calls postLogCategories and never
  // writes the profile blob — it only reads the pulled category set
  // and resolves `Hydration` BY NAME (no fallback, no creation:
  // a miss hides the whole surface, spec §4.1/Q4).

  /// Fresh-pull context for a commit: invalidates the pull,
  /// re-reads entries + categories when the pull succeeds, and
  /// returns the merged view commits must re-check against (the
  /// check-in's re-check precedent, mirrored from _commitFlare).
  /// A failed pull falls back to the local merged view — the
  /// outbox allocation + stage still guard the write, exactly as
  /// the shipped flare commit behaved on a null pull.
  Future<({List<QuickLogEntry> fresh, List<QuickLogEntry> merged, bool pullOk})>
      _freshCommitContext() async {
    _backend.invalidateSyncPull();
    final pull = await _backend.fetchSyncPull();
    if (pull == null) {
      return (fresh: _mergedEntries, merged: _mergedEntries, pullOk: false);
    }
    final entries = await _backend.fetchLogEntryDtos();
    final categories = await _backend.fetchLogCategories();
    final feelingId = resolveFeelingCategoryId(categories);
    if (feelingId != null) _feelingCategoryId = feelingId;
    final flareId = resolveFlareCategoryId(categories);
    if (flareId != null) _flareCategoryId = flareId;
    return (fresh: entries, merged: _outbox.merge(entries), pullOk: true);
  }

  /// The in-flight (or last) streak settle for this Home mount.
  /// The streak screen's tap target awaits this future — it never
  /// evaluates the engine itself (VC 100115 anti-fabrication rule).
  Future<StreakState?>? _streakSettle;

  /// True once a settled streak state (app-open settlement or a
  /// summary completion) has landed on this mount. From then on
  /// the settled state is the only writer of the streak pills and
  /// cache (Bug 3 unification); raw pulled counters are
  /// provisional seed values only.
  bool _streakSettleLanded = false;

  /// The streak-record pull for [_settleStreakWithEngine], taken
  /// under the Midnight Grace gate (Vera C1): returns the pulled
  /// record only when settlement is not deferred at the moment
  /// the pull LANDS, and null when a live grace window defers the
  /// settle (the grace-end handler re-runs it). When the only
  /// deferral is an unresolved crossing evaluation, this waits
  /// for the evaluation and loops — re-checking, then re-pulling
  /// fresh — so the settle proceeds in this same call when the
  /// crossing resolves with no window, and defers (null) when a
  /// window opened. The loop is bounded by the crossing itself:
  /// evaluations resolve in seconds and happen once per boundary.
  Future<
      ({
        bool succeeded,
        int? current,
        int? best,
        String? stateJson,
        int? purchasedFreezes
      })?> _pullStreakRecordGated() async {
    while (true) {
      final grace = _grace;
      if (grace?.settlementDeferred ?? false) {
        if (grace!.isActive) return null;
        await grace.waitForCrossingEvaluation();
        continue;
      }
      final pulled = await _healthRepo.loadStreakRecord();
      // TOCTOU re-check: the boundary may have been crossed while
      // this pull was in flight (a window opened, or a crossing
      // evaluation started). Never hand a record to recordOpen
      // while the gate has since closed.
      final graceAfter = _grace;
      if (graceAfter?.settlementDeferred ?? false) {
        if (graceAfter!.isActive) return null;
        await graceAfter.waitForCrossingEvaluation();
        continue;
      }
      return pulled;
    }
  }

  // ── Tabs Wrapped banner (Dec 2026, DESIGN §2) ──────────────
  WrappedPayload? _wrappedPayload;
  bool _wrappedViewed = true;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Light-mode background fix (Nov 29, 2026): Home's page
      // background reads the ACTIVE PALETTE's background, not
      // NotelColors.background. That getter resolves through the
      // dev-only background override, whose every preset is a
      // dark color — with one persisted on the founder's device
      // it pinned Home black in Light mode while the cards
      // (surface tokens, which never follow the override) went
      // light. The palette value follows the active brightness
      // exactly like the rest of the screen; in Dark it is the
      // same 0xFF0A0A0B the resolved getter returns with no
      // override in effect, so Dark rendering is unchanged.
      backgroundColor: NotelColors.palette.background,
      // Drawer nav fade (founder, Nov 20, 2026): forward the
      // drawer's open/close state to the shell so its nav dock can
      // fade (see [HomeScreen.onDrawerOpenChanged]).
      onDrawerChanged: (isOpened) =>
          widget.onDrawerOpenChanged?.call(isOpened),
      drawer: _buildHomeDrawer(context),
      appBar: _buildHomeAppBar(context),
      body: _buildHomeBody(context),
    );
  }
}
