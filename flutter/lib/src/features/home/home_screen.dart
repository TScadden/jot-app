import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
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
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/midnight_grace.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/summary_completeness.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/water_store.dart';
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
import 'package:tabs_lab/src/features/home/bandit_reading_slot.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/daily_score_vocabulary.dart';
import 'package:tabs_lab/src/features/home/event_counter_rotator.dart';
import 'package:tabs_lab/src/features/home/daily_score_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/features/home/checkin_sheets.dart';
import 'package:tabs_lab/src/features/home/checkin_summary_card.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';
import 'package:tabs_lab/src/features/home/grace_band.dart';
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
import 'package:tabs_lab/src/features/home/water_summary_row.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/features/home/weather_sheet.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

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
  int? _temp;
  bool _weatherLoaded = false;


  /// The resolved Daily Score server sync (Oct 28, 2026): an
  /// injected one wins; production (no store injected — Home is
  /// on the shared store) resolves to [DailyScoreSync.instance];
  /// a test that injected a store without a sync gets NO sync.
  DailyScoreSync? get _scoreSync =>
      widget.dailyScoreSync ??
      (widget.healthHistoryStore == null ? DailyScoreSync.instance : null);

  /// Round 14 — condition fields for the living header icon.
  int? _weatherCode;
  bool _isDay = true;

  /// Country code from the IP fetch — reused for units when the user
  /// upgrades to GPS weather via the weather-icon tap.
  String _countryCode = 'US';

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

  /// Round 15c — once-per-day count-up gate. False until the gate
  /// resolves; true only on the first home view of the day. On later
  /// views the numbers render instantly (watching them count up again
  /// reads as "no data yet").
  bool _countUpsAnimate = false;

  // ── Round 21: feeling check-in ───────────────────────────────────
  /// False until the sync pull proves no check-in exists for the
  /// current energy day (native's view model also starts hidden and
  /// only shows the card once the entry flow says so). A failed pull
  /// keeps the card hidden — the honest state, never a guess.
  bool _feelingVisible = false;

  /// Round 5 (workstream f) — the band counters' fade-in
  /// generation. 0 means "no in-session log transition has
  /// happened" (a cold open, scored or not): the band counters
  /// render plainly. Each in-session visible→logged transition
  /// bumps it, and the band wraps the counters in a fresh
  /// fade-in keyed by it (see _bandCounters).
  int _bandRevealGen = 0;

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
  IntakePresets _intakePresets = IntakePresets.seed();

  /// True while the R4 seed label is in its first presentation.
  bool _intakeSeedLabelVisible = false;

  /// The most recent card-logged event (the Undo target). Session
  /// state only, like the counter interaction it mirrors.
  String? _intakeLastEntryId;

  /// Commit guard: a double-tap retries the stage, never duplicates.
  bool _intakeCommitInFlight = false;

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

  Future<void> _refreshEnergyBattery({
    Map<String, DailyBiometrics>? historyRows,
    EnergyBatteryStoreStamp? expectedBatteryStamp,
    bool isRebind = false,
  }) async {
    final batteryStore =
        widget.energyBatteryStore ?? EnergyBatteryStore.instance;
    final historyStore = widget.healthHistoryStore ?? HealthHistoryStore.instance;
    final today = historyDateStr(DateTime.now());
    final expectedOwner =
        (widget.email ?? historyStore.ownerEmail)?.trim().toLowerCase();
    if (expectedOwner == null || expectedOwner.isEmpty) {
      if (_batteryToday != null && mounted) {
        setState(() => _batteryToday = null);
      }
      return;
    }

    // If the battery store's owner stamp changed while the caller was awaiting
    // history rows, discard those rows so they can never be paired with a
    // different owner's battery store.
    var rows = historyRows;
    if (expectedBatteryStamp != null &&
        !batteryStore.stampIsCurrent(expectedBatteryStamp)) {
      rows = null;
      if (_batteryToday != null && mounted) {
        setState(() => _batteryToday = null);
      }
    }

    // Bind (or rebind) the battery store to the current owner before reading
    // any calibration, summaries, or starts.
    if (!batteryStore.isLoaded || batteryStore.ownerEmail != expectedOwner) {
      if (_batteryToday != null && mounted) {
        setState(() => _batteryToday = null);
      }
      try {
        await batteryStore.warmFromDisk(currentEmail: expectedOwner);
      } catch (_) {
        // Fail soft when secure storage is unavailable (e.g., widget tests).
        return;
      }
      if (!mounted) return;
    }

    final boundStamp = batteryStore.ownerStamp;
    if (!batteryStore.isLoaded || boundStamp.email != expectedOwner) {
      return;
    }

    BatteryScoreInputs? scoreInputs;
    if (rows != null) {
      if (historyStore.ownerEmail != null &&
          historyStore.ownerEmail != expectedOwner) {
        return;
      }
      scoreInputs = EnergyBatteryStore.scoreInputsFromHistory(rows, today);
    } else {
      final historyStamp = historyStore.ownerStamp;
      try {
        final all = await historyStore.readAll();
        if (!mounted) return;
        if (!batteryStore.stampIsCurrent(boundStamp) ||
            (historyStamp.email != null &&
                !historyStore.stampIsCurrent(historyStamp))) {
          if (!isRebind) {
            unawaited(_refreshEnergyBattery(isRebind: true));
          }
          return;
        }
        if (historyStore.ownerEmail != null &&
            historyStore.ownerEmail != expectedOwner) {
          return;
        }
        scoreInputs = EnergyBatteryStore.scoreInputsFromHistory(all, today);
      } catch (_) {
        scoreInputs = null;
      }
    }

    if (!mounted) return;
    if (!batteryStore.isLoaded ||
        !batteryStore.stampIsCurrent(boundStamp) ||
        batteryStore.ownerEmail != expectedOwner) {
      if (!isRebind) {
        unawaited(_refreshEnergyBattery(isRebind: true));
      }
      return;
    }

    final resolved = resolveTodayBattery(
      store: batteryStore,
      today: today,
      expectedOwnerEmail: expectedOwner,
      scoreInputs: scoreInputs,
    );
    if (mounted && batteryStore.stampIsCurrent(boundStamp)) {
      setState(() => _batteryToday = resolved);
    }
  }

  Future<void> _loadDailyScore() async {
    final store = widget.healthHistoryStore ?? HealthHistoryStore.instance;
    final batteryStore =
        widget.energyBatteryStore ?? EnergyBatteryStore.instance;
    final today = historyDateStr(DateTime.now());

    // Derives today's score + pending flag from a store read —
    // the exact expressions this load has always used — and
    // paints only when they actually changed (no flicker on
    // repeated calls). Display derivation only: writes nothing.
    void paintFrom(
      Map<String, DailyBiometrics> all, {
      EnergyBatteryStoreStamp? batteryStampBefore,
    }) {
      final row = all[today];
      final score = row?.hasMinimumScore == true ? row!.dailyScore : null;
      final provisional = score != null &&
          row!.scoreLegCount == dailyScoreMinimumLegs;
      final missing = provisional
          ? [
              if (row.scoreSleep == null) DailyScoreComponent.sleep,
              if (row.scoreHrv == null) DailyScoreComponent.hrv,
              if (row.scoreRestingHr == null) DailyScoreComponent.restingHr,
            ]
          : score == null
              ? missingScoreComponents(all, today)
              : const <DailyScoreComponent>[];
      final pending = provisional ||
          (score == null &&
              (missing.length < DailyScoreComponent.values.length ||
                  all.values.any((r) => r.hasMinimumScore)));
      var missingChanged = missing.length != _todayMissing.length;
      if (!missingChanged) {
        for (var i = 0; i < missing.length; i++) {
          if (missing[i] != _todayMissing[i]) {
            missingChanged = true;
            break;
          }
        }
      }
      if (score != _todayScore ||
          pending != _todayScorePending ||
          provisional != _todayScoreProvisional ||
          missingChanged) {
        setState(() {
          _todayScore = score;
          _todayScorePending = pending;
          _todayScoreProvisional = provisional;
          _todayMissing = missing;
        });
      }
      unawaited(
        _refreshEnergyBattery(
          historyRows: all,
          expectedBatteryStamp: batteryStampBefore,
        ),
      );
    }

    // BACKGROUND REFRESH: the existing snapshot → compute →
    // re-read chain, unchanged and in the same order, runs
    // behind the painted score and repaints on a change. Its
    // start is single-shot per load, kicked by whichever lands
    // first: the first paint completing (the normal case — the
    // chain then starts right after the paint), or the end of
    // the first frame. The frame kick exists so a first store
    // read that never lands cannot strand the chain behind it:
    // at base this load's first await WAS the snapshot, so the
    // capture (and its app-wide single-flight) always started
    // from this call even when the store read behind it wedged.
    Future<void>? chain;
    Future<void> startChain() => chain ??= _refreshDailyScoreChain(
        store: store, today: today, paintFrom: paintFrom);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(startChain());
    });

    // PAINT-FIRST (Oct 22, 2026): read the store and paint
    // today's stored score immediately, before the snapshot.
    // A due capture used to hold the header circle in its
    // no-number building state for the reads' full duration
    // even when today's score was already sitting in the store.
    // This paint performs NO computeMissingScores run and
    // persists nothing.
    final batteryStampBefore = batteryStore.ownerStamp;
    try {
      final all = await store.readAll();
      if (!mounted) return;
      paintFrom(all, batteryStampBefore: batteryStampBefore);
    } catch (_) {
      // The circle keeps its building state — never a fake number.
    }
    await startChain();
  }

  /// Repaints once the scalar phase lands. The full-capture continuation
  /// retains the snapshot-first ordering for write-once score computation.
  Future<void> _refreshDailyScoreChain({
    required HealthHistoryStore store,
    required String today,
    required void Function(
      Map<String, DailyBiometrics>, {
      EnergyBatteryStoreStamp? batteryStampBefore,
    }) paintFrom,
  }) async {
    Future<void> repaint() async {
      final batteryStore =
          widget.energyBatteryStore ?? EnergyBatteryStore.instance;
      final batteryStampBefore = batteryStore.ownerStamp;
      final all = await store.readAll();
      if (mounted) {
        paintFrom(all, batteryStampBefore: batteryStampBefore);
      }
    }

    Future<void> finish(Future<bool> snapshot,
        {Future<void>? scalarPaint}) async {
      try {
        await snapshot;
        // Home backfills past days only. The capture's post-walk
        // engine run is the only automatic path that can score today.
        await DailyScoreEngine(store: store, scoreSync: _scoreSync)
            .computeMissingScores(beforeDate: today);
        await scalarPaint;
        await repaint();
      } catch (_) {
        // The circle keeps its last painted state.
      }
    }

    final injectedCapture = widget.dailyScoreSnapshotCapture;
    if (injectedCapture != null) {
      await finish(Future.sync(() => injectedCapture(force: false)));
      return;
    }

    final capture = HealthHistorySync.withDeps(
      store: store,
      scoreSync: _scoreSync,
      batteryStore: widget.energyBatteryStore ??
          (widget.healthHistoryStore == null
              ? EnergyBatteryStore.instance
              : null),
    ).captureForScoreRepaint();
    final scalarPaint = capture.scalarLegs.then((landed) async {
      if (!landed) return;
      try {
        await repaint();
      } catch (_) {
        // The full-capture continuation can still repaint.
      }
    });
    unawaited(finish(capture.complete, scalarPaint: scalarPaint));
    await scalarPaint;
  }

  Future<void> _openEnergyBattery() async {
    final batteryToday = _batteryToday;
    if (batteryToday == null) return;
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => EnergyBatteryScreen(
          data: batteryToday.breakdownData,
        ),
      ),
    );
    if (mounted) unawaited(_refreshEnergyBattery());
  }

  Future<void> _openDailyScore() async {
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => DailyScoreScreen(
          store: widget.healthHistoryStore,
          // Thread Home's snapshot capture through: in production
          // both default to the same real sync; in tests the
          // injected capture governs the pushed screen too, so a
          // screen pump never falls back to a real-channel capture
          // (whose reads legitimately pend — and, since the V-2
          // read bound, would leave the bound's timer pending at
          // teardown).
          snapshotCapture: widget.dailyScoreSnapshotCapture,
          // Thread the resolved server sync through too: the
          // pushed screen's flush/hydration on open and its
          // engine run act on the same sync Home uses.
          scoreSync: _scoreSync,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_loadDailyScore());
  }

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

  void _onChestInventoryChanged() {
    final next = ChestService.instance.totalCount;
    if (!mounted || next == _chestCount) return;
    setState(() => _chestCount = next);
  }

  void _onGemBalanceChanged() {
    final next = GemService.instance.balance;
    if (!mounted || next == null || next == _gemBalance) return;
    setState(() => _gemBalance = next);
  }

  SummaryCompletionWatcher get _watcher => _completionWatcher ??=
      SummaryCompletionWatcher(
        onCompletion: (result, state) {
          if (!mounted) return;
          unawaited(_presentCompletion(result, state));
        },
      );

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
  SummaryResettlement get _resettler =>
      _resettlement ??= SummaryResettlement();

  /// One real Daily Summary completion (the post-PR-#115
  /// deterministic path — the ONLY earn entry point; the dev SIM
  /// and dev Restore paths never reach this): the pill/cache
  /// update and the celebration hold run from LOCAL state first
  /// (below), and the gem earn chain ([_runCompletionClaimChain])
  /// runs behind them — its grants are persisted before
  /// requesting, and a failure queues silently without breaking
  /// the flow.
  ///
  /// Celebration presentation fix (Nov 21, 2026): the pill/cache
  /// update below runs FIRST, synchronously, from the settled
  /// (result, state) the watcher handed over — no network await
  /// and no mounted guard can eat it (the founder's pill showed
  /// the new count with the flame unlit because this update used
  /// to sit behind the claim chain's `if (!mounted) return`).
  /// The claim chain then runs WITHOUT any mounted gate: a Home
  /// disposal mid-chain (tab switch) can no longer drop the
  /// celebration either — the built celebration is HELD by
  /// [StreakCelebrationService] and presented by the app-root
  /// presenter over whatever surface is current (see
  /// streak_celebration_presenter.dart).
  ///
  /// Celebration-delay fix (Nov 23, 2026): the hold itself no
  /// longer waits for the claim chain either — the celebration
  /// data is built from the settled state plus LOCALLY PROJECTED
  /// gem lines and held before any network await; the push →
  /// grant chain runs unawaited behind it (see the hold site).
  Future<void> _presentCompletion(
    StreakCompletionResult result,
    StreakState state,
  ) async {
    // Wave D (D2c): bounded haptic — the streak screen's exact
    // call, at the one real Daily Summary completion (the watcher
    // fires this exactly once per completed day, on the user's
    // own logged actions). Never on a timer or a reminder.
    HapticFeedback.lightImpact();
    // A completion IS a settlement: from here the settled
    // state owns the pills (Bug 3 unification).
    _streakSettleLanded = true;
    // Settlement hook (Community Added Scope #2): the day just
    // resolved, so re-project the evening nudges NOW — the
    // sync's cancel sweep takes down today's pending countdown
    // one-shot AND a countdown already posted at 20:00 (the
    // plugin cancels posted notifications by id), and the
    // completed day never re-arms.
    _syncCheckInReminderAfterSave(streakState: state);
    final now = DateTime.now();
    // Midnight Grace: a completion fired inside the grace window
    // counted the CLOSING day, not the wall-clock day — the firing
    // evaluation published it in _pendingCompletionDayStart. The
    // gem grants below validate against the counted day
    // server-side, so this attribution must name the closing day.
    final graceDayStart = _pendingCompletionDayStart;
    final isGraceCompletion = graceDayStart != null;
    final summaryTabsDay =
        graceDayStart != null ? dateStrOf(graceDayStart) : tabsDayStr(now);
    // The settled pill + cache update, FIRST (see the doc above):
    // the completion IS today's counted day in this settled
    // state — the pill flame lights from the same state, right
    // away, whatever surface the user is on.
    final cache = HomeDataCache.instance;
    if (cache.applyStreak(result.newCount, streakBest(state))) {
      unawaited(cache.persist());
    }
    if (mounted) {
      setState(() {
        _currentStreak = result.newCount;
        _bestStreak = streakBest(state);
        _streakTodayComplete = state.countedDays.contains(summaryTabsDay);
      });
    }
    unawaited(WidgetSync.pushStreak(
      state,
      signedIn: true,
      nickname: _nickname,
      now: DateTime.now(),
    ));
    // Celebration-delay fix (Nov 23, 2026): PRESENTATION FIRST.
    // The celebration data is built from LOCAL state — the
    // settled (result, state) plus the gem lines projected
    // locally for this completion's keys (deterministic amounts;
    // grace-completed days project NO lines) — and held with the
    // celebration service BEFORE any network await. The pre-fix
    // shape awaited the streak push and then the sequential gem
    // grant POSTs before this hold, so the founder's celebration
    // waited on 1 + up-to-3+ network round trips after the last
    // completing tap. The claim chain (below) now runs unawaited
    // BEHIND the held celebration with its order and discipline
    // unchanged. Juno §3a note: the projected lines carry the one
    // documented alreadyGranted-replay divergence — see
    // [GemService.projectedCompletionLines], flagged for
    // Vera/Juno ruling in the package stage log.
    final projectedLines =
        await GemService.instance.projectedCompletionLines(
      summaryTabsDay: summaryTabsDay,
      previousStreak: gemSettledStreakBefore(state, summaryTabsDay),
      newStreak: result.newCount,
      settledState: state,
    );
    final data = StreakCelebrationData.fromCompletion(
      result: result,
      state: state,
      // Under grace the celebration's week roll is anchored on the
      // counted (closing) day: a moment safely inside it.
      now: graceDayStart?.add(const Duration(hours: 2)) ?? now,
      gemLines: projectedLines,
    );
    StreakCelebrationService.instance.hold(PendingStreakCelebration(
      data: data,
      nickname: _nickname,
      dayKey: summaryTabsDay,
    ));
    // Goes-up DECIDING (D1): entered synchronously alongside the
    // celebration hold, keyed by the completion day - EXCEPT for
    // Midnight-Grace completions, which never present a goes-up.
    // The fetch itself runs later, in the claim chain after the
    // awaited push (see _runCompletionClaimChain).
    if (!isGraceCompletion) {
      FriendStreakGoesUpService.instance.beginDeciding(summaryTabsDay);
    }
    unawaited(_runCompletionClaimChain(
      result: result,
      state: state,
      summaryTabsDay: summaryTabsDay,
      now: now,
      presentGoesUp: !isGraceCompletion,
      isGraceCompletion: isGraceCompletion,
    ));
  }

  /// The gem claim chain for one completion, run BEHIND the held
  /// celebration (celebration-delay fix, Nov 23, 2026). Shape and
  /// discipline are exactly the pre-fix chain's: the settled
  /// record is pushed FIRST and awaited (Gems bound discipline,
  /// Vera server review, Nov 19, 2026 — the server validates
  /// grants against the PUSHED streak_state blob; the day must be
  /// in its summaryCompletedDays and milestone n must not exceed
  /// best_streak; recordSummaryComplete's own push is
  /// fire-and-forget, so the explicit push lives here), then the
  /// SINGLE [GemService.processCompletion] call site claims this
  /// completion's grants exactly once. A failed push does not
  /// block the claim: the grants then refuse retryably and land
  /// at the next app-open sync, after the record's re-push. The
  /// Home gem-pill mirror updates when the claim returns (the
  /// service's own listener also mirrors it; both are
  /// mounted-guarded Home-State writes). Nothing here is gated on
  /// the celebration: a dropped or delayed presentation can never
  /// eat a grant, and this chain's outcome never re-presents one.
  Future<void> _runCompletionClaimChain({
    required StreakCompletionResult result,
    required StreakState state,
    required String summaryTabsDay,
    required DateTime now,
    bool presentGoesUp = false,
    bool isGraceCompletion = false,
  }) async {
    var pushOk = true;
    try {
      await _healthRepo.pushStreakRecord(
        result.newCount,
        streakBest(state),
        jsonEncode(state.toJson()),
      );
    } catch (_) {
      pushOk = false;
      // Grants queue/retry; the celebration is unaffected.
    }
    // Goes-up fetch (D1): runs ONLY from _presentCompletion
    // (presentGoesUp) - the resettlement heal also runs this
    // chain and must never present. Grace is an explicit bool
    // (the _pendingCompletionDayStart field is already cleared
    // by chain time). Push + fetch are jointly bounded and
    // DECIDING always resolves in the finally.
    if (presentGoesUp && !isGraceCompletion) {
      final goesUpService = FriendStreakGoesUpService.instance;
      try {
        if (!pushOk) {
          goesUpService.skip(summaryTabsDay);
        } else {
          final dto = await _backend
              .fetchFriendStreaksOrNull(clientTabsDate: summaryTabsDay)
              .timeout(const Duration(seconds: 4));
          if (dto == null || dto.pairs.isEmpty) {
            goesUpService.skip(summaryTabsDay);
          } else {
            final active = dto.pairs
                .where((pair) => pair.status != 'ended')
                .toList();
            if (active.isEmpty ||
                active.every((pair) => !pair.viewerFinishedToday)) {
              goesUpService.skip(summaryTabsDay);
            } else {
              goesUpService.hold(PendingFriendStreakGoesUp(
                dto: dto,
                dayKey: summaryTabsDay,
                clientTabsDate: summaryTabsDay,
                backend: _backend,
              ));
            }
          }
        }
      } catch (_) {
        goesUpService.skip(summaryTabsDay);
      } finally {
        if (goesUpService.isDeciding &&
            goesUpService.decidingDayKey == summaryTabsDay &&
            goesUpService.pending == null) {
          goesUpService.skip(summaryTabsDay);
        }
      }
    }
    final gemResult = await GemService.instance.processCompletion(
      summaryTabsDay: summaryTabsDay,
      previousStreak: gemSettledStreakBefore(state, summaryTabsDay),
      newStreak: result.newCount,
      settledState: state,
      now: now,
    );
    if (mounted &&
        gemResult.balance != null &&
        gemResult.balance != _gemBalance) {
      setState(() => _gemBalance = gemResult.balance);
    }
    // Chests (Nov 26, 2026): the server rolls the chest drop at
    // THIS settlement (the pushed record above is what it
    // validates against) — sync the inventory with drop detection
    // armed and hand every fresh drop to the drop presenter,
    // which auto-presents the open flow (deferred mode) after the
    // celebration clears, one at a time in payload order. A grace
    // or freeze day never reaches this chain's completion path
    // with a counted day, and the server never rolls on one
    // anyway.
    try {
      final drops = await ChestService.instance.syncAfterSettlement();
      if (drops.isNotEmpty) {
        ChestDropService.instance.holdAll(drops);
      }
    } catch (_) {
      // A failed chest sync never touches the completion; the
      // chest (if any) surfaces at the next inventory sync.
    }
  }

  /// Evaluations are SERIALIZED through this chain: Home's
  /// triggers cluster (the load settle and the outbox listener
  /// can land in the same microtask burst), and the watcher's
  /// fired-marker guard is designed for one evaluation at a time
  /// — two concurrent evaluations could both pass the
  /// not-yet-fired check before either writes the marker and
  /// double-fire the celebration. The evaluation body never
  /// throws (fail-safe catch inside), so the chain never wedges.
  Future<void> _completionEvalChain = Future<void>.value();

  void _queueSummaryCompletionEvaluation() {
    _completionEvalChain =
        _completionEvalChain.then((_) => _evaluateSummaryCompletion());
  }

  /// Celebration-delay fix (Nov 23, 2026) — the Today Summary
  /// surface's direct completion trigger. The card reports every
  /// landed plan write (habit toggle, reminder toggle, med
  /// action); this handler chains a REFRESH + evaluation onto the
  /// same serialized chain as every other trigger, so the fire
  /// guards (chain serialization + the watcher's fired-day
  /// marker) govern it identically and it cannot double-fire.
  ///
  /// The refresh is load-bearing, not decorative: an evaluation
  /// resolves its plan evidence from [_mergedEntries], which a
  /// card write does NOT update (the card posts through its
  /// loader's direct backend writes, bypassing Home's outbox).
  /// The loader invalidated the sync pull around its post, so
  /// re-reading the entries here sees the landed write; deriving
  /// from them first is what lets the evaluation that follows
  /// actually observe the completion. The existing triggers
  /// (outbox commits, Home load settle, app resume) remain as
  /// backstops.
  void _onTodayPlanActionLanded() {
    _completionEvalChain = _completionEvalChain.then((_) async {
      await _refreshMergedEntriesForEvaluation();
      await _evaluateSummaryCompletion();
    });
  }

  /// Re-reads the pulled entries and re-derives Home's merged
  /// view (the [_loadCheckInState] derivation) so a completion
  /// evaluation reads post-write evidence. Fail-safe: on any
  /// failure the evaluation still runs against the last merged
  /// view and the backstop triggers retry later.
  Future<void> _refreshMergedEntriesForEvaluation() async {
    try {
      _backend.invalidateSyncPull();
      List<QuickLogEntry> entries;
      if (OfflineSyncSnapshot.instance.isEnabled &&
          await _backend.fetchSyncPull() == null) {
        // Offline-streak package: an empty failed read must not wipe
        // the merged view; fall back to the last answered pull.
        final saved = await OfflineSyncSnapshot.instance
            .entries(owner: await _backend.readEmail());
        if (saved == null) return;
        entries = saved;
      } else {
        entries = await _backend.fetchLogEntryDtos();
      }
      if (!mounted) return;
      _deriveCheckInState(entries);
    } catch (_) {
      // See the doc above: degrade to the last merged view.
    }
  }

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
    var profile = await _backend.fetchProfile();
    var categories = await _backend.fetchLogCategories();
    // P0 fix (Defect A2): the NULLABLE habits fetch — a failed
    // fetch (null) must not read as "no habits planned" in the
    // attestation below (fetchHabits collapses failure to []).
    var habits = await _backend.fetchHabitsOrNull();
    String? email;
    try {
      email = await _backend.readEmail();
    } catch (_) {
      email = null;
    }
    // Offline-streak package (Dec 19, 2026): with no connection the
    // plan inputs come from the last answered pull + habits list.
    // Those are real loaded values (not defaults), so they attest
    // the plan exactly as a live answer would; a phone that never
    // had an answer still attests nothing.
    final snap = OfflineSyncSnapshot.instance;
    if (snap.isEnabled) {
      profile ??= await snap.profile(owner: email);
      habits ??= await snap.habits(owner: email);
      if (categories.isEmpty) {
        categories = await snap.categories(owner: email) ?? categories;
      }
    }
    // Check-ins still waiting to be delivered read as made.
    if (habits != null && HabitLogOutbox.instance.hasPending) {
      habits = await HabitLogOutbox.instance.overlay(habits, owner: email);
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

  /// One completeness re-evaluation for the currently open
  /// feeling day. Fail-safe: any failure leaves the day un-fired
  /// and a later trigger retries.
  ///
  /// Midnight Grace: while a grace window is live, the operative
  /// day is the CLOSING day — the evaluation resolves its context
  /// for the closing day and passes the watcher the fireable-day +
  /// evidence-window overrides, so a completion inside the window
  /// counts for the closing day exactly once (the watcher's own
  /// fired-day marker governs). When the fire lands, the window
  /// resolves as completed.
  Future<void> _evaluateSummaryCompletion() async {
    try {
      final now = DateTime.now();
      final graceWindow = _grace?.activeWindow;
      final dayStart = graceWindow?.closingDayStart ?? feelingDayStart(now);
      final inputs = await _resolveCompletionInputs(
        dayStart: dayStart,
        evidenceWindowEnd: graceWindow?.deadline,
      );
      // Vera C2 (binding): the resolution above is awaited, and
      // the grace window can END while it is in flight — expiry at
      // the deadline, a backgrounding, any end reason — after
      // which _onGraceEnded has already re-run settlement for the
      // closing day. A fire from THIS stale evaluation would
      // create a completion after the window, which founder spec
      // §3 forbids ("Grace never creates a completion after the
      // window"). So re-check the window's identity here: a grace
      // evaluation may only fire while the exact window it was
      // captured under is still the controller's active window.
      // Dropping the fire loses nothing: the grace-end settle
      // queues a fresh evaluation for the now-open day. (The
      // watcher re-checks once more at the fire point via
      // graceStillActive — the same invariant at the last moment.)
      if (graceWindow != null &&
          !identical(_grace?.activeWindow, graceWindow)) {
        return;
      }
      // The watcher's onCompletion runs synchronously inside the
      // call below: publish the firing day first so
      // _presentCompletion attributes the celebration + gem grants
      // to the day that actually counted.
      _pendingCompletionDayStart = graceWindow?.closingDayStart;
      try {
        final fired = await _watcher.maybeFireSummaryCompletion(
          context: inputs.context,
          pullSucceeded: inputs.pullSucceeded,
          seedCurrent: inputs.seedCurrent,
          seedBest: inputs.seedBest,
          seedStateJson: inputs.seedStateJson,
          seedPurchasedFreezes: inputs.seedPurchasedFreezes,
          push: _healthRepo.pushStreakRecord,
          now: now,
          fireableDayStartOverride: graceWindow?.closingDayStart,
          evidenceWindowEnd: graceWindow?.deadline,
          graceStillActive: graceWindow == null
              ? null
              : () => identical(_grace?.activeWindow, graceWindow),
          journalOwner: SummaryCompletionJournal.instance.isEnabled
              ? await _backend.readEmail()
              : null,
        );
        if (fired && graceWindow != null) {
          _grace?.resolveCompleted();
        }
      } finally {
        _pendingCompletionDayStart = null;
      }
    } catch (_) {
      // A failed evaluation fires nothing; the next trigger
      // (commit / load / resume) re-evaluates.
    }
  }

  /// The Midnight Grace evaluator the controller consults at the
  /// crossing (and Home re-consults when it mounts into a
  /// provisional window): is the closing day's Daily Summary
  /// INCOMPLETE? Only a POSITIVELY complete day answers false —
  /// an unattested/unresolvable plan cannot prove the day
  /// complete, so grace opens (it fabricates nothing: settlement
  /// stays gated by the store's own anti-fabrication rules, and
  /// an uncompletable window simply expires into the normal
  /// rollover).
  Future<bool> _evaluateClosingDayIncomplete(
    DateTime closingDayStart,
    DateTime deadline,
  ) async {
    try {
      final inputs = await _resolveCompletionInputs(
        dayStart: closingDayStart,
        evidenceWindowEnd: deadline,
      );
      final attested = inputs.context.attestedPlan;
      if (attested == null || !attested.resolved) return true;
      return !isSummaryComplete(
        feelingDayStart: closingDayStart,
        attestedPlan: attested,
        entries: inputs.context.entries,
        moodCategoryId: inputs.context.moodCategoryId,
        evidenceWindowEnd: deadline,
      );
    } catch (_) {
      return true;
    }
  }

  /// The grace window this Home last reacted to (identity-compared)
  /// — the controller notifies on every 250ms tick, and only the
  /// open/close transitions concern Home's own state.
  GraceWindow? _graceSeenWindow;

  /// Whether the grace band element is mounted in the center slot.
  /// True from the window's open until its fade-out completes (the
  /// band reports that itself), so the counters return only after
  /// the fade — never underneath it.
  bool _graceBandMounted = false;

  void _onGraceChanged() {
    if (!mounted) return;
    final active = _grace?.activeWindow;
    if (identical(active, _graceSeenWindow)) return;
    _graceSeenWindow = active;
    if (active != null) _graceBandMounted = true;
    // The operative day flipped (window opened or closed): the
    // check-in derivation reads the closing day during grace and
    // the wall-clock day otherwise, so re-derive and repaint.
    _deriveFromMerged();
    if (mounted) setState(() {});
  }

  /// The controller reports a window end (after it has cleared):
  /// Home runs the normal post-window paths. Expiry / background /
  /// already-complete → the ordinary app-open settlement (the gate
  /// has lifted, so recordOpen settles the closing day exactly
  /// like a no-grace rollover) plus a check-in reload so the band
  /// and summary roll to the new day. Completion → the watcher
  /// already counted the day and celebrated; only the day display
  /// rolls.
  void _onGraceEnded(GraceEndReason reason, GraceWindow window) {
    if (!mounted) return;
    unawaited(_loadCheckInState());
    if (reason != GraceEndReason.completed) {
      _streakSettle = _settleStreakWithEngine();
      unawaited(_streakSettle!);
    }
  }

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
      _graceBandMounted = grace.isActive;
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
    _resolveCountUpGate();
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
      _loadWeather();
    });
  }

  // ── Migraine details form (Juno §C) ─────────────────────────────
  bool _migraineFormShowing = false;

  void _onMigraineChanged() {
    if (!mounted) return;
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _maybeShowMigraineDetails());
  }

  /// Presents the details form for a tap-ended attack, consuming
  /// the one-shot signal so it can never be presented twice. The
  /// signal is in-memory only: process death discards it, and the
  /// form is never re-presented on later opens (Juno §F).
  void _maybeShowMigraineDetails() {
    final controller = widget.migraineController;
    if (controller == null || !mounted || _migraineFormShowing) return;
    if (!controller.hasPendingDetails) return;
    final attack = controller.consumePendingDetails();
    if (attack == null) return;
    _migraineFormShowing = true;
    showMigraineDetailsForm(context, controller: controller, attack: attack)
        .whenComplete(() => _migraineFormShowing = false);
  }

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

  /// Derives the card state from [base] overlaid with the outbox's
  /// pending local entries. The merged result becomes the new local
  /// view (see [_intakeEntries]). When a derived entry is still
  /// pending — e.g. staged by a session the OS killed before its
  /// push — this also kicks the retry flush (the flare pattern).
  void _deriveIntakeState(List<QuickLogEntry> base) {
    _intakeEntries = _outbox.merge(base);
    final today = intakeEntriesForDay(_intakeEntries);
    final totals = intakeTotalsForDay(_intakeEntries);
    final targets = intakeTargetsInForce(
      _intakeTargetVersions,
      dayStart: totals.dayStart,
    );
    // Only a PENDING record kicks the retry flush here (a record
    // staged by a killed session loads as pending): a FAILED record
    // also sits in the outbox map, and re-kicking on every notify
    // would spin a retry loop — failed entries retry on the app's
    // normal sync triggers, per the outbox contract.
    var anyPending = false;
    for (final e in today) {
      if (_outbox.statusFor(e.id) == LogEntrySyncStatus.pending) {
        anyPending = true;
        break;
      }
    }
    if (anyPending) unawaited(_outbox.flush(_backend));
    if (!mounted) return;
    final changed =
        totals.fluidMl != _intakeTotals?.fluidMl ||
        totals.sodiumMg != _intakeTotals?.sodiumMg ||
        totals.eventCount != _intakeTotals?.eventCount ||
        today.map((e) => e.id).join(',') !=
            _intakeTodayEntries.map((e) => e.id).join(',') ||
        targets?.effectiveFromDayMs !=
            _intakeTargetsToday?.effectiveFromDayMs ||
        targets?.fluidTargetMl != _intakeTargetsToday?.fluidTargetMl ||
        targets?.sodiumTargetMg != _intakeTargetsToday?.sodiumTargetMg;
    _intakeTodayEntries = today;
    _intakeTotals = totals;
    _intakeTargetsToday = targets;
    if (changed) setState(() {});
  }

  /// The outbox changed (disk load landed, an entry was staged, a
  /// push settled): re-derive from the local merged view.
  void _onIntakeOutboxChanged() {
    if (!mounted || _intakeCategoryId == null) return;
    _deriveIntakeState(_intakeEntries);
  }

  /// Resolves the Hydration category + today's intake state from
  /// the REAL pulled data, and the targets/presets from the
  /// on-device settings store. Any failure leaves the card
  /// unrendered — the honest state, never a guess.
  Future<void> _loadIntakeState() async {
    try {
      String? email;
      try {
        email = await _backend.readEmail();
      } catch (_) {
        email = null;
      }
      await _outbox.load(ownerEmail: email);
      // Settings (targets + presets) are device-local; they load
      // independently of the pull.
      final versions = await _intakeSettings.loadTargets();
      final presets = await _intakeSettings.loadPresets();
      if (!mounted) return;
      _intakeTargetVersions = versions;
      _intakePresets = presets;
      final pull = await _backend.fetchSyncPull();
      if (pull == null) return;
      final nicknameRaw = pull['nickname'];
      if (nicknameRaw is String) _nickname = nicknameRaw;
      final entries = await _backend.fetchLogEntryDtos();
      final categories = await _backend.fetchLogCategories();
      final categoryId = resolveIntakeCategoryId(categories);
      if (!mounted) return;
      _intakeCategoryId = categoryId;
      if (categoryId == null) {
        // Name miss: the whole surface hides (spec §4.1/Q4). The
        // R4 seed label is NOT consumed here (Vera C3): the card
        // never presented, so the stored flag stays pending for
        // the first load that actually presents it.
        if (_intakeTodayEntries.isNotEmpty) {
          setState(() => _intakeTodayEntries = const []);
        }
        return;
      }
      _intakePullIds = entries.map((e) => e.id).toSet();
      _deriveIntakeState(entries);
      if (presets.seedLabelPending &&
          _intakeCategoryId != null &&
          _intakeTotals != null &&
          WaterStore.instance.featureEnabled) {
        // Vera C3 — R4: the seed label renders at the seed's FIRST
        // PRESENTATION, which is only proven now: the pull landed,
        // Hydration resolved, the derivation succeeded, AND a water
        // goal is in effect (the Dec 6, 2026 Home gate — without a
        // goal the card does not present, so the label must not be
        // consumed), so the card below actually presents the seeds.
        // The stored flag flips only here, so it never renders
        // again — and a first load that missed above leaves it
        // pending, unconsumed.
        _intakeSeedLabelVisible = true;
        unawaited(_intakeSettings.markSeedLabelShown());
      }
      // A plain setState so the card appears even on a no-data day
      // (the derivation only fires on a totals change; the category
      // resolving is itself a render change).
      if (mounted) setState(() {});
    } catch (_) {
      // Honest unrendered state — the card never renders on a guess.
    }
  }

  /// Whether [entry] is known to exist server-side: the outbox
  /// classifies it so, or the last pull carried it.
  bool _intakeServerKnown(QuickLogEntry entry) =>
      _outbox.isServerKnown(entry.id) || (_intakePullIds.contains(entry.id));

  /// Ids present in the most recent raw pull (before the outbox
  /// overlay) — refreshed by every intake load/commit re-pull.
  Set<String> _intakePullIds = const {};

  /// One quick-add tap on [kind]: a configured preset logs one
  /// event with the remembered amounts; an unconfigured kind opens
  /// the editor instead of logging an invented amount (spec §4.2).
  Future<void> _onIntakeQuickAdd(String kind) async {
    final preset = _intakePresets[kind];
    if (preset == null || !preset.isConfigured) {
      await _openIntakeEditor(initialKind: kind);
      return;
    }
    final draft = IntakeDraft(
      kind: kind,
      fluidMl: preset.fluidMl,
      sodiumMg: preset.sodiumMg,
      saltMg: preset.saltMg,
      time: DateTime.now(),
    );
    await _commitIntakeCreate(draft);
  }

  /// Creates one intake entry from [draft] through the outbox.
  /// Returns true only when the LOCAL stage succeeded — a failed
  /// push never un-logs (the entry stays staged with its sync
  /// badge in History), and totals include it throughout because
  /// derivation reads the merged local view.
  Future<bool> _commitIntakeCreate(IntakeDraft draft) async {
    if (_intakeCommitInFlight) return false;
    final categoryId = _intakeCategoryId;
    if (categoryId == null) return false;
    _intakeCommitInFlight = true;
    try {
      // Re-check against a FRESH pull before writing (the flare /
      // check-in precedent): fresh category resolution before the
      // outbox allocates the new entry's id (a v4 UUID since
      // GAP-18; the pull no longer feeds allocation).
      _backend.invalidateSyncPull();
      final pull = await _backend.fetchSyncPull();
      List<QuickLogEntry> entries = _intakeEntries;
      var resolvedCategoryId = categoryId;
      if (pull != null) {
        entries = await _backend.fetchLogEntryDtos();
        final categories = await _backend.fetchLogCategories();
        // Vera note 3: a FRESH pull that misses Hydration is a
        // miss — never file under the stale cached id.
        final freshCategoryId = resolveIntakeCategoryId(categories);
        if (freshCategoryId == null) {
          _intakeCategoryId = null;
          if (mounted) setState(() {});
          return false;
        }
        resolvedCategoryId = freshCategoryId;
        _intakeCategoryId = resolvedCategoryId;
        _intakePullIds = entries.map((e) => e.id).toSet();
      }
      final id = await _outbox.allocateEntryIdForBackend(
        backend: _backend,
      );
      final entry = buildIntakeEntry(
        id: id,
        categoryId: resolvedCategoryId,
        draft: draft,
      );
      // Local persistence FIRST; only a successful stage applies on
      // screen.
      final staged = await _outbox.stageForBackend(
        entry,
        backend: _backend,
        serverKnown: false,
      );
      if (!staged) return false;
      if (!mounted) return true;
      setState(() => _intakeLastEntryId = entry.id);
      _deriveIntakeState([...entries, entry]);
      unawaited(_outbox.flush(_backend));
      return true;
    } catch (_) {
      return false;
    } finally {
      _intakeCommitInFlight = false;
    }
  }

  /// The editor's save: create (through [_commitIntakeCreate]) or
  /// edit in place (same id, body + payload rewritten together).
  /// Either way the saved amounts become the kind's remembered
  /// preset (spec §4.2).
  Future<bool> _saveIntakeFromEditor(
    IntakeDraft draft,
    QuickLogEntry? existing,
  ) async {
    final bool ok;
    if (existing == null) {
      ok = await _commitIntakeCreate(draft);
    } else {
      final updated = editIntakeEntry(existing, draft: draft);
      final staged = await _outbox.stageForBackend(
        updated,
        backend: _backend,
        serverKnown: _intakeServerKnown(existing),
      );
      if (!staged) return false;
      if (mounted) _deriveIntakeState(_intakeEntries);
      unawaited(_outbox.flush(_backend));
      ok = true;
    }
    if (ok) {
      final presets = await _intakeSettings.rememberDraft(draft);
      if (mounted) setState(() => _intakePresets = presets);
    }
    return ok;
  }

  /// Vera C2 — deletes [kind]'s remembered preset amounts: the
  /// kind returns to the unconfigured state, so its quick-add
  /// button opens the editor instead of logging. Persisted by
  /// [IntakeSettings.forgetPreset] with the seed-label flag
  /// preserved — a deleted seed is never re-seeded.
  Future<void> _deleteIntakePreset(String kind) async {
    final presets = await _intakeSettings.forgetPreset(kind);
    if (!mounted) return;
    setState(() => _intakePresets = presets);
  }

  /// Opens the intake editor: blank (optionally kind-first), or
  /// prefilled from [entry] in edit mode with a delete action.
  /// Create mode also carries the preset-delete action for the
  /// selected kind (Vera C2).
  Future<void> _openIntakeEditor({
    String? initialKind,
    QuickLogEntry? entry,
  }) async {
    await showIntakeEditorSheet(
      context: context,
      existing: entry,
      initialKind: initialKind,
      presets: _intakePresets,
      onSave: _saveIntakeFromEditor,
      onDelete: entry == null
          ? null
          : () async {
              await _deleteIntakeEntry(entry);
            },
      onDeletePreset: entry == null
          ? (kind) async {
              await _deleteIntakePreset(kind);
            }
          : null,
    );
    if (!mounted) return;
    _deriveIntakeState(_intakeEntries);
  }

  /// Deletes an intake entry with History's semantics: a pending
  /// local-only upsert is cancelled (that IS the delete); a
  /// server-known row gets the server DELETE, and a failed DELETE
  /// restores the cancelled staged version. Used by the card's
  /// Undo (for the most recent card-logged event) and the editor's
  /// delete action.
  Future<void> _deleteIntakeEntry(QuickLogEntry entry) async {
    _outbox.markDeleting(entry.id);
    try {
      await _outbox.settleInFlightPush();
      if (!mounted) return;
      final pendingRecord = _outbox.recordFor(entry.id);
      LogEntryOutboxRecord? cancelledRecord;
      if (pendingRecord != null) {
        cancelledRecord =
            await _outbox.cancelForBackend(entry.id, backend: _backend);
        if (cancelledRecord == null) return;
        if (!pendingRecord.serverKnown) {
          _applyIntakeRemoval(entry.id);
          return;
        }
      }
      final ok = await _backend.deleteLogEntry(entry.id);
      if (!mounted) return;
      if (ok) {
        _applyIntakeRemoval(entry.id);
      } else if (cancelledRecord != null) {
        await _outbox.restoreForBackend(cancelledRecord, backend: _backend);
        if (mounted) _deriveIntakeState(_intakeEntries);
      }
    } finally {
      _outbox.unmarkDeleting(entry.id);
    }
  }

  /// Removes [id] from the local view and re-derives; clears the
  /// Undo target when it was the removed event.
  void _applyIntakeRemoval(String id) {
    _intakeEntries = _intakeEntries.where((e) => e.id != id).toList();
    if (_intakeLastEntryId == id) {
      setState(() => _intakeLastEntryId = null);
    }
    _deriveIntakeState(_intakeEntries);
  }

  /// The card's Undo (S8): removes exactly the most recent
  /// card-logged event.
  Future<void> _undoLastIntake() async {
    final id = _intakeLastEntryId;
    if (id == null) return;
    final entry =
        _intakeEntries.where((e) => e.id == id).firstOrNull ??
        _outbox.recordFor(id)?.entry;
    if (entry == null) {
      setState(() => _intakeLastEntryId = null);
      return;
    }
    await _deleteIntakeEntry(entry);
  }

  /// Opens the targets editor; saving appends a version effective
  /// the current energy day (past days keep their verdicts).
  Future<void> _openIntakeTargets() async {
    await showIntakeTargetsSheet(
      context: context,
      current: _intakeTargetsToday,
      onSave: ({int? fluidTargetMl, int? sodiumTargetMg}) async {
        final versions = await _intakeSettings.appendTarget(
          fluidTargetMl: fluidTargetMl,
          sodiumTargetMg: sodiumTargetMg,
        );
        if (!mounted) return;
        setState(() => _intakeTargetVersions = versions);
        _deriveIntakeState(_intakeEntries);
      },
    );
  }



  /// Round 34 — loads the ACTIVE event counters from the sync pull's
  /// profile — the exact source Settings round 29 reads and writes
  /// (`SettingsProfileData.eventCounters` →
  /// `TabsBackend.decodeProfileList`), never a second store. A failed
  /// pull keeps the cached counters (stale-while-revalidate); the
  /// completed load lands in the account-bound [HomeDataCache].
  Future<void> _loadCounters() async {
    try {
      final body = await _backend.fetchSyncPull();
      if (body == null) return;
      final data = SettingsProfileData.fromPull(body);
      // Drawer report gate (Nov 30, 2026): the "Generate Weekly
      // Report" entry's member state re-lands from THIS parse —
      // the Membership screen's own entitlement value — on every
      // counters load, so the drawer and the Membership screen
      // can never disagree (the founder's admin account rendered
      // dimmed when the gate was a separate one-shot check made
      // at first build). An injected test seam keeps sole
      // ownership of the state.
      if (widget.reportMembershipCheck == null &&
          mounted &&
          _reportMember != data.isUnlimited) {
        setState(() => _reportMember = data.isUnlimited);
      }
      final counters =
          data.eventCounters.map(EventCounterItem.fromMap).toList();
      final active = activeEventCounters(counters);
      final cache = HomeDataCache.instance;
      final changed = cache.applyCounters(active, ownerEmail: widget.email);
      unawaited(cache.persist());
      if (!mounted) return;
      if (changed) setState(() => _counters = active);
      // Counter-mutation durability (Oct 2026) — the delete
      // tombstones Settings records are applied on an isolated
      // post-pass (the same shared helpers, settings_profile.dart),
      // never awaited on this load path: the tombstone store is
      // secure storage, and a storage read must never block or
      // stall the counters render (the Round 51 lesson). The pass
      // filters a locally deleted id out of the just-loaded list,
      // prunes tombstones the server no longer carries, and
      // re-lands the filtered list in the cache + UI.
      unawaited(_filterCountersTombstones(
          allCounters: counters, activeCounters: active));
    } catch (_) {
      // Keep whatever the cache seeded — never invent counters.
    }
  }

  /// The [_loadCounters] tombstone post-pass. [allCounters] is the
  /// full pulled list (pruning judges against it — an archived
  /// tombstoned counter is not in the active list but still counts
  /// as carried by the server); [activeCounters] is what the load
  /// rendered. If a newer load has replaced the counters while this
  /// pass ran, the newer state wins and this pass does nothing.
  /// Best-effort throughout: any failure leaves the loaded list as
  /// it is.
  Future<void> _filterCountersTombstones({
    required List<EventCounterItem> allCounters,
    required List<EventCounterItem> activeCounters,
  }) async {
    try {
      final store = widget.settingsStore ?? SettingsStore();
      final tombstones =
          await store.getDeletedCounterIds(ownerEmail: widget.email);
      if (tombstones.isEmpty) return;
      final stillNeeded = pruneCounterTombstones(
          tombstones, allCounters.map((c) => c.id));
      if (stillNeeded.length != tombstones.length) {
        await store.setDeletedCounterIds(stillNeeded,
            ownerEmail: widget.email);
      }
      if (stillNeeded.isEmpty || !mounted) return;
      String idsOf(List<EventCounterItem> l) =>
          l.map((c) => c.id).join('|');
      if (idsOf(_counters) != idsOf(activeCounters)) return;
      final filtered =
          activeEventCounters(filterDeletedCounters(allCounters, stillNeeded));
      if (idsOf(filtered) == idsOf(activeCounters)) return;
      final cache = HomeDataCache.instance;
      cache.applyCounters(filtered, ownerEmail: widget.email);
      unawaited(cache.persist());
      if (!mounted) return;
      setState(() => _counters = filtered);
    } catch (_) {}
  }

  /// Round 5 (workstream f) — the band's post-log content: the
  /// active event counters in the slot the check-in strip
  /// occupied while unscored. The presentation is the old Home's
  /// own (EventCounterRotator: "Since/Until {name}" + days +
  /// page dots, swipeable, tap opens the Event Counters page);
  /// the band's auto-advance is the founder's ~3s, not the
  /// native 10s. On the in-session log transition the counters
  /// FADE in over 280ms — the reveal generation keys a fresh
  /// TweenAnimationBuilder, so the fade runs exactly once per
  /// transition; on a cold open the generation is 0 and the
  /// counters render plainly, no fade.
  Widget _bandCounters() {
    final rotator = EventCounterRotator(
      counters: _counters,
      advanceInterval: kHomeBandCounterRotationInterval,
      // Round 6 (founder defect, live VC 100124): the band's
      // counters center as one group in the center slot — the
      // rotator's legacy end alignment (kept for the streak
      // row in vitals_strip.dart) pushed the group against the
      // Daily Score. Only the band opts in.
      centerContent: true,
      onTap: () => unawaited(_openEventCounters()),
    );
    if (_bandRevealGen == 0) return rotator;
    return TweenAnimationBuilder<double>(
      key: ValueKey('home_band_counters_reveal_$_bandRevealGen'),
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOut,
      builder: (context, opacity, child) =>
          Opacity(opacity: opacity, child: child),
      child: rotator,
    );
  }

  /// Round 34 — the counter slot's tap: pushes Settings opened
  /// directly on its Event Counters page, via the round-22 app-wide
  /// slide transition. On return the pull cache is invalidated and
  /// the counters re-read, so an archive / end-and-save / edit made
  /// there reflects on Home immediately.
  Future<void> _openEventCounters() async {
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => SettingsScreen(
          email: widget.email,
          onLogout: widget.onLogout,
          backend: _backend,
          settingsStore: widget.settingsStore,
          healthConnectService: widget.healthConnectService,
          billingService: widget.billingService,
          revenueCatService: widget.revenueCatService,
          openEventCounters: true,
        ),
      ),
    );
    if (!mounted) return;
    _backend.invalidateSyncPull();
    unawaited(_loadCounters());
  }

  /// Settings-gear round — the header gear's tap: opens Tabs'
  /// settings. Settings-fullscreen round (V8, founder direction:
  /// "instead of the settings pop up it just changes to the
  /// settings screen we had before"): the bottom tray is REMOVED;
  /// the gear pushes the full-screen SettingsScreen as a standard
  /// route — the same SlidePageRoute idiom the counter slot's
  /// Settings push above uses — forwarding the same dependencies
  /// that push (and the retired tray call) received. On return the
  /// pull cache is invalidated and the counters re-read — the same
  /// refresh the counter-slot push runs on return — because
  /// Settings can archive / edit counters too.
  Future<void> _openSettings({
    bool openAiKnowledge = false,
    bool openProgressReports = false,
    bool openMembership = false,
  }) async {
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => SettingsScreen(
          email: widget.email,
          onLogout: widget.onLogout,
          backend: _backend,
          settingsStore: widget.settingsStore,
          healthConnectService: widget.healthConnectService,
          billingService: widget.billingService,
          revenueCatService: widget.revenueCatService,
          openAiKnowledge: openAiKnowledge,
          openProgressReports: openProgressReports,
          openMembership: openMembership,
        ),
      ),
    );
    if (!mounted) return;
    _backend.invalidateSyncPull();
    unawaited(_loadCounters());
  }

  /// Merged check-in — resolves ALL of today's check-in state
  /// (ranking visibility, flare record, good record) from the REAL
  /// pulled entries overlaid with the outbox. Any failure leaves
  /// the number card hidden and no summary shown — the honest
  /// state, never a guess.
  Future<void> _loadCheckInState() async {
    try {
      // Kick the outbox disk load against the session account, so a
      // record staged by a killed session is part of the derivation
      // (and of the retry flush the derivation kicks).
      String? email;
      try {
        email = await _backend.readEmail();
      } catch (_) {
        email = null;
      }
      await _outbox.load(ownerEmail: email);
      final pull = await _backend.fetchSyncPull();
      if (pull == null && OfflineSyncSnapshot.instance.isEnabled) {
        // Offline-streak package: no connection — derive from the
        // last answered pull so the check-in (a Daily Summary leg)
        // still reads and can be completed offline.
        final snap = OfflineSyncSnapshot.instance;
        final cats = await snap.categories(owner: email);
        final saved = await snap.entries(owner: email);
        if (cats == null || saved == null || !mounted) return;
        _feelingCategoryId = resolveFeelingCategoryId(cats);
        _flareCategoryId = resolveFlareCategoryId(cats);
        _deriveCheckInState(saved);
        if (mounted) setState(() {});
        return;
      }
      if (pull == null) return;
      final nicknameRaw = pull['nickname'];
      if (nicknameRaw is String) _nickname = nicknameRaw;
      final entries = await _backend.fetchLogEntryDtos();
      final categories = await _backend.fetchLogCategories();
      if (!mounted) return;
      _feelingCategoryId = resolveFeelingCategoryId(categories);
      _flareCategoryId = resolveFlareCategoryId(categories);
      _deriveCheckInState(entries);
      // A plain setState so the number card / flare slot appear
      // even when the derivation itself changed no record (the
      // category resolving is itself a render change).
      if (mounted) setState(() {});
    } catch (_) {
      // Honest hidden state — nothing renders on a guess.
    }
  }

  /// Derives today's three records from [base] overlaid with the
  /// outbox's pending local entries (a pending record counts).
  void _deriveCheckInState(List<QuickLogEntry> base) {
    _mergedEntries = _outbox.merge(base);
    _deriveFromMerged();
  }

  /// Re-derives from the stored merged view and paints on change.
  /// When a derived record is still pending in the outbox — e.g.
  /// staged in a session the OS killed before its push — this also
  /// kicks the retry flush (the _deriveFlareState pattern, now for
  /// all three records): Home may be the first surface to see that
  /// record, and derivation is the one place every path passes
  /// through.
  void _deriveFromMerged() {
    final feelingId = _feelingCategoryId;
    final flareId = _flareCategoryId;
    // Midnight Grace: while a window is live, the band's check-in
    // derivation reads the CLOSING day (a moment inside it names
    // its window) with the evidence window extended to the grace
    // deadline — the strip then shows whether the CLOSING day has
    // its check-in, and a check-in tapped during grace (timestamped
    // after midnight, inside the extended window) hides it. Only
    // this band/check-in surface is grace-scoped; every other
    // derivation keeps the wall-clock day.
    final graceWindow = _grace?.activeWindow;
    final checkIn = feelingId == null
        ? null
        : graceWindow != null
            ? findFeelingCheckInEntry(
                _mergedEntries,
                moodCategoryId: feelingId,
                now: graceWindow.closingDayStart
                    .add(const Duration(hours: 2)),
                windowEnd: graceWindow.deadline,
              )
            : findFeelingCheckInEntry(_mergedEntries,
                moodCategoryId: feelingId);
    final flare = flareId == null
        ? null
        : findFlareRecord(_mergedEntries, symptomsCategoryId: flareId);
    final good = feelingId == null
        ? null
        : findGoodRecord(_mergedEntries, moodCategoryId: feelingId);
    for (final record in [checkIn, flare, good]) {
      if (record != null && _outbox.isPending(record.id)) {
        unawaited(_outbox.flush(_backend));
        break;
      }
    }
    if (!mounted) return;
    final visible = feelingId != null && checkIn == null;
    bool changed(QuickLogEntry? a, QuickLogEntry? b) =>
        a?.id != b?.id || a?.chips != b?.chips || a?.body != b?.body;
    if (changed(checkIn, _checkInToday) ||
        changed(flare, _flareToday) ||
        changed(good, _goodToday) ||
        visible != _feelingVisible) {
      setState(() {
        // Round 5 (workstream f): the in-session log transition —
        // the strip was up and a ranking just landed — arms the
        // band counters' fade-in. A cold open that derives
        // scored on its first pass never passes through here with
        // _feelingVisible true, so those counters render plainly.
        if (_feelingVisible && !visible) _bandRevealGen++;
        _checkInToday = checkIn;
        _flareToday = flare;
        _goodToday = good;
        _feelingVisible = visible;
      });
    } else {
      // Keep the fields current even when no paint is needed (the
      // category ids may have resolved on this pass).
      _checkInToday = checkIn;
      _flareToday = flare;
      _goodToday = good;
      _feelingVisible = visible;
    }
  }

  /// The outbox changed: re-derive from the local merged view.
  void _onCheckInOutboxChanged() {
    if (!mounted) return;
    _deriveCheckInState(_mergedEntries);
    // Any log-entry commit is a D11 completion trigger (the
    // check-in commit rides this same listener).
    _queueSummaryCompletionEvaluation();
  }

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

  /// Whether [entry]'s id is server-known for staging: the outbox
  /// already classifies it so, or a FRESH pull carried it (a merged
  /// local view alone proves nothing).
  bool _serverKnownFor(
    QuickLogEntry entry,
    ({List<QuickLogEntry> fresh, List<QuickLogEntry> merged, bool pullOk}) ctx,
  ) =>
      _outbox.isServerKnown(entry.id) ||
      (ctx.pullOk && ctx.fresh.any((e) => e.id == entry.id));

  /// Stages [entry] through the outbox and, only on a successful
  /// LOCAL stage, applies it instantly on screen and kicks the
  /// background flush (Juno Item 11 per-record gate). Returns the
  /// stage result.
  Future<bool> _stageAndApply(
    QuickLogEntry entry, {
    required bool serverKnown,
    required List<QuickLogEntry> fresh,
  }) async {
    final staged = await _outbox.stageForBackend(
      entry,
      backend: _backend,
      serverKnown: serverKnown,
    );
    if (!staged) return false;
    if (!mounted) return true;
    _mergedEntries = _outbox.merge([...fresh, entry]);
    _deriveFromMerged();
    unawaited(_outbox.flush(_backend));
    unawaited(_loadHealthData());
    return true;
  }

  // GAP-18: ids for new entries are client-generated random
  // v4 UUIDs from the outbox allocator — the merged entry list
  // no longer feeds an allocation computation at all.
  Future<String> _allocateId() async {
    return _outbox.allocateEntryIdForBackend(backend: _backend);
  }

  /// VC 100138 — re-projects the check-in reminder after a
  /// check-in save, mirroring the habits completion re-sync
  /// (VC 100137): today's pending 20:00 one-shot must drop once
  /// today is checked in, without waiting for the next Settings
  /// load or first-run resync. Deliberately NOT awaited by the
  /// commit: the sync is a device-state side effect whose window
  /// sweep is dozens of plugin calls, and holding the tap flow
  /// open for it would delay the UI for bookkeeping the user
  /// never sees. Execution is serialized through
  /// [_checkInNotifSyncChain].
  ///
  /// Community Added Scope #2 — the same chain is the evening
  /// re-projection for the streak countdown: it also runs from
  /// the two settlement points (summary completion in
  /// [_presentCompletion], app-open settlement in
  /// [_settleStreakWithEngine]) with the freshly settled state,
  /// so a resolved day's countdown — pending or already
  /// posted — is cancelled at settlement, not at the next
  /// Settings visit.
  ///
  /// The checked-in labels derive from the LOCAL merged entry
  /// view ([_mergedEntries] — pulled entries overlaid with the
  /// outbox), NOT a fresh pull: a just-staged check-in counts
  /// here even before its server push lands, which is exactly
  /// the day that must drop. The derivation is the Daily
  /// Ranking identity (mood category + the reserved tag + a
  /// parseable ranking), attributed by [energyDayLabel] — the
  /// same labels [deriveFeelingByDay] would produce over this
  /// entry set for the resolved mood category.
  ///
  /// Failure handling (the habits rule): a
  /// [NotificationServiceException] is logged with its visible
  /// code and swallowed — never a reason to fail a save the
  /// outbox already accepted. A transient failure self-heals at
  /// the next sync.
  void _syncCheckInReminderAfterSave({StreakState? streakState}) {
    _checkInNotifSyncChain = _checkInNotifSyncChain.then((_) async {
      try {
        final enabled = await _settingsStore.getCheckInReminderEnabled();
        final moodId = _feelingCategoryId;
        final labels = <String>{
          if (moodId != null)
            for (final e in _mergedEntries)
              if (e.categoryId == moodId &&
                  chipsContainFeelingTag(e.chips) &&
                  feelingRankingOf(e) != null)
                energyDayLabel(e.timestamp),
        };
        await ReminderSync(_checkInNotifs).syncCheckInOnly(
          checkInEnabled: enabled,
          checkedInDayLabels: labels,
          // The evening projection also carries the streak
          // countdown (Community Added Scope #2): the settled
          // state comes from the caller when it just landed
          // (summary completion, app-open settlement), else
          // from the streak store's current settled state.
          streakState: streakState ?? StreakStore.instance.state,
        );
      } on NotificationServiceException catch (e) {
        debugPrint('CheckInReminderSync failed: $e');
      } catch (e) {
        debugPrint('CheckInReminderSync unexpected failure: $e');
      }
    });
  }

  // ── Ranking commit (the check-in write, on the outbox) ────────

  /// One tap logs the ranking through the shipped outbox —
  /// mirroring _commitFlare exactly: invalidate, fresh-pull
  /// re-check (hasFeelingCheckIn on merged entries), allocate,
  /// stage, instant apply, unawaited flush. The old await-first
  /// postLogEntries path is gone. Returns today's check-in entry
  /// (newly staged or pre-existing), or null when the local stage
  /// failed — in which case nothing about the logged state changes
  /// and no follow-up sheet opens.
  Future<({QuickLogEntry entry, bool created})?> _commitRanking(
      int level) async {
    final categoryId = _feelingCategoryId;
    if (categoryId == null) return null;
    final ctx = await _freshCommitContext();
    final resolvedId = _feelingCategoryId ?? categoryId;
    if (hasFeelingCheckIn(ctx.merged, moodCategoryId: resolvedId)) {
      _deriveCheckInState(ctx.fresh);
      final existing = findFeelingCheckInEntry(ctx.merged,
          moodCategoryId: resolvedId);
      return existing == null ? null : (entry: existing, created: false);
    }
    final id = await _allocateId();
    final entry = buildFeelingEntry(
      level: level,
      categoryId: resolvedId,
      id: id,
    );
    final ok = await _stageAndApply(entry,
        serverKnown: false, fresh: ctx.fresh);
    if (!ok) return null;
    // VC 100138 — the check-in just saved: re-project the 8 PM
    // reminder so today's one-shot drops (the merged view the
    // sync derives from already includes this entry — see
    // _stageAndApply).
    _syncCheckInReminderAfterSave();
    return (entry: entry, created: true);
  }

  /// The number tap: the single entry point of the merged flow.
  /// The ranking stages first; only after ITS local stage succeeds
  /// do the number's follow-ups run (1–2 flare, 4–5 good sheet, 3
  /// nothing further).
  Future<void> _onFeelingSelect(int level) async {
    if (level < 1 || level > 5 || _feelingTapInFlight) return;
    _feelingTapInFlight = true;
    try {
      final result = await _commitRanking(level);
      if (result == null || !mounted) return;
      // A pre-existing check-in (double-tap / logged elsewhere)
      // opens no follow-ups — its own flow already ran.
      if (!result.created) return;
      if (level <= 2) {
        await _runLowFollowUp(level);
      } else if (level >= 4) {
        await showCheckInGoodSheet(
          context: context,
          onCommit: _commitGood,
        );
        if (mounted) _deriveCheckInState(_mergedEntries);
      }
    } catch (_) {
      // The card/summary keep their derived state; a failed stage
      // changed no logged state.
    } finally {
      _feelingTapInFlight = false;
    }
  }

  /// The 1–2 follow-up: stage the severity-only flare record
  /// IMMEDIATELY (only when no flare record exists for the day — an
  /// existing one is left untouched), then open the kind sheet.
  /// A kind tap upserts the flare; `Just log this` and dismissal
  /// leave the severity-only record (dismissal = commit path,
  /// Juno Item 4). When the immediate stage failed, the summary
  /// keeps showing the ranking alone and a kind pick retries the
  /// creation as an upsert.
  ///
  /// Vera F5(a): the initial severity-only stage runs from the
  /// LOCAL merged view (outbox-overlaid) via
  /// `_commitFlare(localStage: true)` — it does NOT wait on a fresh
  /// network pull, so the kill window between the ranking stage and
  /// the flare stage is allocation + local stage only. The
  /// pull-based re-check stays for the kind amend that follows.
  ///
  /// Vera F1: when that pre-stage failed, the kind sheet opens
  /// already showing the generic failure copy, and DISMISSAL is no
  /// longer a silent loss: closing the sheet without a successful
  /// kind/`Just log this` commit retries the severity-only stage
  /// once here. If the retry also fails, the summary stays
  /// ranking-alone (the honest Item 11 state) and no announcement
  /// fires — `_commitFlare` only announces on a successful stage.
  Future<void> _runLowFollowUp(int level) async {
    final severity = severityForRanking(level);
    if (severity == null) return;
    final preExisting = _flareToday;
    var stagedOk = preExisting != null;
    if (preExisting == null) {
      stagedOk = await _commitFlare(
        severity: severity,
        type: null,
        localStage: true,
      );
    }
    if (!mounted) return;
    final effectiveSeverity =
        preExisting != null ? (flareSeverityOf(preExisting) ?? severity) : severity;
    var committedViaSheet = false;
    await showCheckInKindSheet(
      context: context,
      initialCommitFailed: preExisting == null && !stagedOk,
      onKind: (kind) async {
        final ok = await _commitFlare(
          severity: effectiveSeverity,
          type: kind,
        );
        if (ok) committedViaSheet = true;
        return ok;
      },
      onJustLog: () async {
        // The severity-only record is the commit: already staged
        // (nothing to do), a pre-existing record stays untouched,
        // and a failed immediate stage retries here.
        if (preExisting != null || stagedOk) {
          committedViaSheet = true;
          return true;
        }
        final ok = await _commitFlare(
          severity: severity,
          type: null,
          localStage: true,
        );
        if (ok) committedViaSheet = true;
        return ok;
      },
    );
    // F1 dismissal retry: the sheet closed without a successful
    // commit and the pre-stage had failed — dismissal is a commit
    // path (Item 4), so the declared severity-only flare gets one
    // more stage attempt now.
    if (!committedViaSheet && preExisting == null && !stagedOk) {
      await _commitFlare(severity: severity, type: null, localStage: true);
    }
    if (mounted) _deriveCheckInState(_mergedEntries);
  }

  // ── Flare commit (outbox upsert) ────────────────────────────────

  /// One flare record per energy day, amended in place. Returns
  /// true only when the LOCAL stage succeeded (Juno Item 11).
  ///
  /// [localStage] (Vera F5(a)) is ONLY for the initial severity-only
  /// stage of the 1–2 follow-up and its retries: the record is
  /// created from the local merged view (pulled entries overlaid
  /// with the outbox — the same view derivation renders from),
  /// without waiting on a fresh network pull. The per-record gate
  /// is identical: the announcement and the on-screen state change
  /// only on a successful local stage, the id comes from the
  /// outbox's post-load allocation, and the stage is a creation
  /// (serverKnown false). Every other commit — the kind upsert
  /// that follows the pre-stage — keeps the pull-based re-check
  /// below. (Round 5 removed the amend sheet's commits entirely;
  /// the only flare writes left are the at-logging follow-ups.)
  Future<bool> _commitFlare({
    required String severity,
    String? type,
    bool localStage = false,
  }) async {
    if (_flareCommitInFlight) return false;
    final categoryId = _flareCategoryId;
    if (categoryId == null) return false;
    _flareCommitInFlight = true;
    try {
      if (localStage) {
        final existing =
            findFlareRecord(_mergedEntries, symptomsCategoryId: categoryId);
        if (existing != null) {
          // A flare record for today already exists in the local
          // view: the severity-only stage's purpose is satisfied
          // and the existing record is left untouched.
          return true;
        }
        final id = await _allocateId();
        final entry = buildFlareEntry(
          id: id,
          categoryId: categoryId,
          severity: severity,
          type: type,
        );
        final ok = await _stageAndApply(entry,
            serverKnown: false, fresh: _mergedEntries);
        if (ok && mounted) {
          setState(() => _checkInAnnouncement =
              flareLoggedAnnouncement(severity, type: type));
        }
        return ok;
      }
      final ctx = await _freshCommitContext();
      final resolvedId = _flareCategoryId ?? categoryId;
      final existing =
          findFlareRecord(ctx.merged, symptomsCategoryId: resolvedId);
      final QuickLogEntry entry;
      final bool serverKnown;
      if (existing != null) {
        entry = amendFlareEntry(existing, severity: severity, type: type);
        serverKnown = _serverKnownFor(existing, ctx);
      } else {
        final id = await _allocateId();
        entry = buildFlareEntry(
          id: id,
          categoryId: resolvedId,
          severity: severity,
          type: type,
        );
        serverKnown = false;
      }
      final ok = await _stageAndApply(entry,
          serverKnown: serverKnown, fresh: ctx.fresh);
      if (ok && mounted) {
        setState(() => _checkInAnnouncement =
            flareLoggedAnnouncement(severity, type: type));
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      _flareCommitInFlight = false;
    }
  }

  // ── Good-day commit (outbox upsert) ─────────────────────────────

  /// One good-day record per energy day, amended in place, in the
  /// check-in's Mood & Energy category. Returns true only when the
  /// LOCAL stage succeeded (Juno Item 11).
  Future<bool> _commitGood(List<String> options) async {
    if (_goodCommitInFlight) return false;
    if (options.isEmpty) return false;
    final categoryId = _feelingCategoryId;
    if (categoryId == null) return false;
    _goodCommitInFlight = true;
    try {
      final ctx = await _freshCommitContext();
      final resolvedId = _feelingCategoryId ?? categoryId;
      final existing =
          findGoodRecord(ctx.merged, moodCategoryId: resolvedId);
      final ordered = goodOptionsInSheetOrder(options);
      final QuickLogEntry entry;
      final bool serverKnown;
      if (existing != null) {
        entry = amendGoodEntry(existing, options: ordered);
        serverKnown = _serverKnownFor(existing, ctx);
      } else {
        final id = await _allocateId();
        entry = buildGoodEntry(
          id: id,
          categoryId: resolvedId,
          options: ordered,
        );
        serverKnown = false;
      }
      final ok = await _stageAndApply(entry,
          serverKnown: serverKnown, fresh: ctx.fresh);
      if (ok && mounted) {
        setState(() => _checkInAnnouncement = goodBody(ordered));
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      _goodCommitInFlight = false;
    }
  }


  // ── Summary ─────────────────────────────────────────────

  int? get _todayRanking =>
      _checkInToday == null ? null : feelingRankingOf(_checkInToday!);

  /// Item 7 origin rule: ranking 1–2 + flare ⇒ number-origin;
  /// ranking 3–5 + flare ⇒ late-added.
  SummaryFlareOrigin get _summaryFlareOrigin {
    final ranking = _todayRanking;
    if (_flareToday == null || ranking == null) {
      return SummaryFlareOrigin.none;
    }
    return ranking <= 2
        ? SummaryFlareOrigin.numberOrigin
        : SummaryFlareOrigin.lateAdded;
  }


  /// Round 15c — resolves the once-per-day count-up gate from secure
  /// storage. The gate persists today's date BEFORE reporting true, so
  /// a rebuild mid-animation can never re-trigger it. Local read, so
  /// it resolves long before the health data arrives.
  Future<void> _resolveCountUpGate() async {
    const storage = FlutterSecureStorage();
    final animate = await CountUpGate.shouldAnimate(
      read: (key) => storage.read(key: key),
      write: (key, value) => storage.write(key: key, value: value),
    );
    if (!mounted) return;
    setState(() => _countUpsAnimate = animate);
  }

  /// Loads today's vitals + streaks once per mount. Everything is
  /// honest-empty on failure: the repository never throws, and any
  /// individual piece simply stays null/"--".
  ///
  /// Round 16 — stale-while-revalidate: the completed load is written
  /// into [HomeDataCache] (memory + disk) and the UI only rebuilds when
  /// the fresh data actually differs from what was seeded. A failed
  /// refresh keeps the old cache — the numbers never flash empty.
  /// Background updates never animate: the once-per-day count-up gate
  /// (round 15c) already fired for this view, so CountUp renders
  /// instantly.
  Future<void> _loadHealthData() async {
    // Round 60 — the streak load (a backend sync pull) is
    // INDEPENDENT of the Health Connect status/vitals chain, so its
    // future starts FIRST and runs concurrently with them. At base
    // it ran strictly after the vitals load completed — and because
    // this method set state only once at the end, the already-landed
    // vitals were held hostage behind the streak's second pull
    // (measured: fresh values at ~2× the pull latency; now ~1×).
    // The pull itself is single-flight app-wide (TabsBackend), so
    // this future, the counters load, the feeling load, and the
    // vitals log-count all share ONE network request.
    final streakFuture = _healthRepo.loadStreak();
    // Streak open-paint fix (Dec 6, 2026): the app-open settlement
    // starts off THIS pull's landing — not at this load's tail,
    // where it used to sit behind the Health Connect probe +
    // vitals awaits below. That sequencing starved the settled
    // write (the pill flame's lit flag is written on a plain open
    // ONLY by the settlement) for the whole length of any HC
    // stall: the founder's open showed the cached counters with
    // the flame grey until he navigated to the streak screen —
    // whose tap path starts this same settle directly — and back.
    // The settle runs its own gated record pull and is fail-soft
    // end to end; the terminal block below still reads the pull
    // for the provisional apply, and its _streakSettleLanded
    // guards arbitrate the two writers in either landing order.
    unawaited(streakFuture.then((_) {
      _streakSettle = _settleStreakWithEngine();
      unawaited(_streakSettle!);
    }));
    final hc = _healthRepo.hc;
    // Round 23 — track the full status enum, not just connected/not.
    // Phase 2 PR-2 — the status now comes from ONE
    // probeAvailability() snapshot (the snapshot never throws):
    // stale arrives as DATA ([HcAvailability.staleWedged]), and an
    // UNKNOWN grant layer (status null, bridge error) presents
    // exactly as the old generic catch did — the notConnected
    // fallback, no code anywhere. The bridge code goes to logs
    // only (Juno condition 1).
    final snapshot = await hc.probeAvailability();
    if (snapshot.bridgeErrorCode != null) {
      debugPrint(
          'Home HC status check failed [${snapshot.bridgeErrorCode}]');
    }
    // iOS surface truth (Juno Heart/Home addendum §3.0): the
    // banner's iOS state comes from the iOS probe ALONE — never
    // derived from the Android snapshot above (whose null-status →
    // notConnected fallback would paint State 3 as "isn't
    // connected"). The probe never throws by contract; the
    // catch-all keeps a platform surprise banner-silent.
    IosHealthAvailabilityState? iosHealthState;
    if (hc.isIOS) {
      try {
        iosHealthState = (await hc.probeIosAvailability()).state;
      } catch (_) {
        iosHealthState = null;
      }
    }
    final staleGrant = snapshot.staleWedged;
    final HealthConnectStatus status;
    if (staleGrant || snapshot.status == null) {
      // Stale and unknown both present through the notConnected
      // fallback status; the stale flag apart selects the ruled
      // stale copy for the wedged state.
      status = HealthConnectStatus.notConnected;
    } else {
      status = snapshot.status!;
    }
    // HC Grant Hardening §3.4 — the vitals load gates PER TYPE
    // off this same snapshot (no second probe, no global
    // verdict): a missing or wedged permission degrades only its
    // own type in the strip.
    // VERA-OWNERATOMIC V2 — the session account owner-qualifies
    // the repository's history-store sleep fallback.
    final vitals = await _healthRepo.loadTodayVitals(
        snapshot: snapshot, sessionEmail: widget.email);
    // §3.2 — Home's wedged state: the snapshot's stale-wedged
    // probe evidence, or this load's own core-read wedge
    // evidence.
    final wedged = staleGrant || vitals.coreReadWedged;
    // Home First-Paint package (Nov 24, 2026, F3) — the vitals
    // repaint is DECOUPLED from the streak pull: vitals (and the
    // status fields this load already knows) are applied in their
    // own setState as soon as loadTodayVitals lands, instead of
    // waiting for the single terminal setState that also awaits
    // streakFuture below (PROFILE.md §2.3(2)). PAINT TIMING ONLY:
    // the terminal block below is unchanged — the provisional
    // streak apply rule, the settled-writer exclusivity, the
    // unawaited settle start, and the Daily Score re-run all keep
    // their exact order and conditions. The terminal
    // cache.applyVitals re-apply is a no-op when this early apply
    // already landed (identical values report no change), so the
    // terminal setState still fires exactly when the streak
    // provisional apply or a not-yet-applied status change needs
    // it.
    if (mounted) {
      final vitalsChanged = HomeDataCache.instance.applyVitals(vitals);
      final statusChangedEarly = status != _hcStatus ||
          staleGrant != _hcStaleGrant ||
          wedged != _hcWedged ||
          iosHealthState != _iosHealthState;
      if (vitalsChanged || statusChangedEarly) {
        setState(() {
          _vitals = vitals;
          _iosHealthState = iosHealthState;
          _hcStatus = status;
          _hcStaleGrant = staleGrant;
          _hcWedged = wedged;
          if (!wedged) {
            _hcRepairSecondStep = false;
            _hcRepairError = null;
          }
        });
      }
    }
    final streak = await streakFuture;
    // Streak engine (Lab package Nov 4, 2026; authoritative
    // pipeline VC 100115) — the engine settles today against the
    // server profile record (including the monthly save for a
    // single missed day) OFF this load's critical path: the pulled
    // counters flow through exactly as before, and the engine's
    // settled values swap in silently when they land — the same
    // stale-while-revalidate idiom as the rest of this load. The
    // engine is NEVER awaited here: its store is a real platform
    // channel, and awaiting real I/O in this path stalls every
    // fake-async-driven flow (the harness deadlock lesson). The
    // settle itself was started off the streak pull's landing at
    // the top of this load (Dec 6, 2026 open-paint fix — it no
    // longer waits for the Health Connect chain above); its
    // future is kept in [_streakSettle] so the streak screen's
    // tap target can await the SAME settle instead of ever
    // evaluating on its own. See [_settleStreakWithEngine].
    final cache = HomeDataCache.instance;
    // C-02a — a FAILED streak pull (succeeded: false) is not data:
    // its nulls must not overwrite the cached streak (the cache's
    // own contract: a failed refresh keeps the old cache), in the
    // cache via applyStreak or on screen via the setState below.
    // Only a successful pull — including a confirmed-empty one —
    // applies. The engine settle may still swap in seeded values.
    final streakOk = streak.succeeded;
    // Streak-bugs fix (Bug 3): the pulled counters are
    // PROVISIONAL. They seed the pills only until this mount's
    // engine settlement lands; from then on the settled state is
    // the ONLY writer of the pills and the cache, so Home can
    // never sit on raw profile counters (27/68) that the streak
    // screen's settled evaluation disagrees with (0). One settled
    // state, read by Home, the streak screen, the celebration,
    // and the widget, refreshed at the same moments: app-open
    // settlement, summary completion, purchase grant, restore.
    final changed = cache.applyVitals(vitals) |
        (streakOk && !_streakSettleLanded
            ? cache.applyStreak(streak.current, streak.best)
            : false);
    // Persist in the background; never block the UI on storage.
    unawaited(cache.persist());
    // Round 60 — launch milestone: the background refresh has landed
    // (this fires on every Home load, but LaunchTrace keeps the
    // first mark only — the cold-start one).
    LaunchTrace.instance.mark(LaunchTrace.homeFreshData);
    if (!mounted) return;
    // Round 23 — a status-only change (e.g. the fresh load found the
    // same empty vitals the cache already held, but now we KNOW the
    // connection state) must also rebuild, or the banner never lands.
    final statusChanged = status != _hcStatus ||
        staleGrant != _hcStaleGrant ||
        wedged != _hcWedged ||
        iosHealthState != _iosHealthState;
    if (changed || statusChanged) {
      setState(() {
        _vitals = vitals;
        _iosHealthState = iosHealthState;
        // C-02a — on a failed streak pull the seeded pills stand.
        // Bug 3 — and once the settlement has landed, the settled
        // values stand: provisional counters never overwrite them.
        if (streakOk && !_streakSettleLanded) {
          _currentStreak = streak.current;
          _bestStreak = streak.best;
        }
        _hcStatus = status;
        _hcStaleGrant = staleGrant;
        _hcWedged = wedged;
        // The repair card's second step belongs to its incident:
        // a cleared wedge takes the second step with it.
        if (!wedged) {
          _hcRepairSecondStep = false;
          // A failed attempt's error line belongs to the same
          // incident: reads flowing again takes it too.
          _hcRepairError = null;
        }
      });
    }
    // R70 fix pass (Vera F2) — a completed health-data load re-runs
    // the Daily Score read: the load's fire-and-forget history
    // capture (HealthRepository._triggerHistoryCapture) lands
    // during/after this load, and its post-capture engine run is
    // what scores today — the circle must pick that score up
    // instead of staying frozen at whatever the initState race
    // read. Every refresh path that calls _loadHealthData (the
    // feeling check-in, the connections return) inherits this.
    unawaited(_loadDailyScore());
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

  /// The bounded re-settlement hook for [_settleStreakWithEngine]
  /// (Nov 25, 2026): resolves each candidate past day's inputs
  /// through the SAME resolution path as a live completeness
  /// evaluation ([_resolveCompletionInputs], per-day), and heals
  /// through [SummaryResettlement]. NO celebration is presented
  /// for a healed day — the resettlement calls the store directly,
  /// never the watcher, so [_presentCompletion] cannot run for it.
  /// The healed day's gem claim goes through the existing claim
  /// chain ([_runCompletionClaimChain]: awaited record push, then
  /// the single [GemService.processCompletion] call site) — that
  /// chain is day-agnostic (its keys are built from the counted
  /// day string and validated server-side against the pushed
  /// blob's summaryCompletedDays, which the heal just extended),
  /// so a past day's daily grant claims exactly like today's.
  /// Fail-soft: any failure leaves settlement to proceed exactly
  /// as shipped, and the version marker (advanced only on a
  /// definitive scan) lets a later start retry.
  Future<void> _maybeResettleSkippedDays(
    ({
      bool succeeded,
      int? current,
      int? best,
      String? stateJson,
      int? purchasedFreezes
    }) rec,
  ) async {
    try {
      final store = StreakStore.instance;
      await store.ensureLoaded();
      StreakState? recordState;
      final blob = rec.stateJson;
      if (blob != null && blob.isNotEmpty) {
        try {
          final decoded = jsonDecode(blob);
          if (decoded is Map<String, dynamic>) {
            recordState = StreakState.fromJson(decoded);
          }
        } catch (_) {
          recordState = null;
        }
      }
      // The merged-entries refresh is LAZY — paid only when the
      // resettlement actually resolves a candidate day (its cheap
      // gate returns first on gap-free launches, so the settle
      // path's pull discipline and first-paint latency are
      // untouched). A cold-start settle can race the check-in
      // load that fills [_mergedEntries]; the first candidate
      // resolution refreshes it (the same refresh the plan-action
      // completion trigger uses) before reading it.
      var refreshed = false;
      await _resettler.maybeResettle(
        recordState: recordState,
        now: DateTime.now(),
        resolveContext: (dayStart) async {
          if (!refreshed) {
            refreshed = true;
            await _refreshMergedEntriesForEvaluation();
          }
          final inputs = await _resolveCompletionInputs(dayStart: dayStart);
          return inputs.context;
        },
        pullSucceeded: rec.succeeded,
        seedCurrent: rec.current,
        seedBest: rec.best,
        seedStateJson: rec.stateJson,
        seedPurchasedFreezes: rec.purchasedFreezes,
        push: _healthRepo.pushStreakRecord,
        onResettled: (healed) async {
          await _runCompletionClaimChain(
            result: healed.result,
            state: healed.state,
            summaryTabsDay: healed.day,
            now: DateTime.now(),
          );
        },
      );
    } catch (_) {
      // Fail-soft: the rollover settlement proceeds as shipped.
    }
  }

  /// Offline-streak package (founder ask, Dec 19, 2026): delivers
  /// habit check-ins made offline, then counts every journaled Daily
  /// Summary completion the streak record does not show yet
  /// ([StreakStore.recordLateCompletions]: only a completion whose
  /// moment fell before its day's reset counts, and a freeze spent
  /// covering that day comes back). A day is marked reconciled only
  /// against a server-answered record, so a completion another
  /// device's settlement raced is re-checked once online.
  /// Fail-soft.
  Future<void> _reconcileLateCompletions(
    ({
      bool succeeded,
      int? current,
      int? best,
      String? stateJson,
      int? purchasedFreezes
    }) rec,
  ) async {
    try {
      final journal = SummaryCompletionJournal.instance;
      if (!journal.isEnabled) return;
      final email = await _backend.readEmail();
      if (rec.succeeded && HabitLogOutbox.instance.hasPending) {
        unawaited(TodaySummaryLoader(backend: _backend)
            .flushOfflineHabitLogs());
      }
      final pending = await journal.unreconciled(owner: email);
      if (pending.isEmpty) return;
      final now = DateTime.now();
      final outcome = await StreakStore.instance.recordLateCompletions(
        completions: pending,
        pullSucceeded: rec.succeeded,
        seedCurrent: rec.current,
        seedBest: rec.best,
        seedStateJson: rec.stateJson,
        seedPurchasedFreezes: rec.purchasedFreezes,
        now: now,
        push: _healthRepo.pushStreakRecord,
      );
      if (!rec.succeeded || !outcome.state.seeded) return;
      final today = tabsDayStr(now);
      await journal.markReconciled(
        [
          for (final c in pending)
            if (c.day.compareTo(today) < 0 &&
                outcome.state.summaryCompletedDays.contains(c.day))
              c.day,
        ],
        owner: email,
        now: now,
      );
    } catch (_) {
      // Fail-soft: the journal keeps the completions for next open.
    }
  }

  /// Settle the streak engine for this app open against the
  /// authoritative server record, off the load's critical path.
  /// The engine records today (consuming the monthly save for a
  /// single missed day), pushes the settled record back to the
  /// profile, and — when its values differ from what Home already
  /// shows — swaps them in silently (and through the home cache,
  /// so the Android widget follows). Honest-states guard: engine
  /// numbers apply ONLY when the state is seeded (adopted from a
  /// successful pull or an existing local record); an unseeded
  /// result (pull failed, no record anywhere) leaves the pulled
  /// values (nulls → "--") untouched. Any failure degrades to
  /// silence. Returns the settled state (or the store's current
  /// state on failure) for the streak screen's tap path.
  Future<StreakState?> _settleStreakWithEngine() async {
    try {
      // Midnight Grace gate: while a grace window is live, the
      // closing day's settlement is DEFERRED — a recordOpen here
      // (Home load / resume) would settle the closing day as
      // missed mid-window. Return the store's current state; the
      // grace-end handler re-runs this settle the moment the
      // window resolves, and the normal rollover then proceeds
      // exactly as if grace never existed.
      //
      // Vera C1 (binding): the gate is NOT check-once. The streak
      // pull below is awaited, and the world can cross the
      // boundary while it is in flight — race A: a settle starting
      // at 23:59:59.x passes an early check, its pull lands after
      // midnight, and an unrechecked recordOpen freeze-bridges the
      // closing day mid-grace; race C: a settle arriving while the
      // controller's crossing evaluation is still unresolved (no
      // window exists yet) settles ungated in the same way. So the
      // gate is re-checked IMMEDIATELY before recordOpen, after
      // the awaited pull; a settle deferred only by an unresolved
      // crossing WAITS for the evaluation and loops (the crossing
      // resolving with no window lets this settle proceed — it is
      // never silently stranded — and a window opening defers it
      // to the grace-end re-run). Invariant: no recordOpen for the
      // closing day at any moment in [boundary, deadline) while
      // the crossing is unresolved OR a window is active.
      final rec = await _pullStreakRecordGated();
      if (rec == null) {
        // Deferred by a live grace window: the grace-end handler
        // re-runs this settle when the window resolves.
        return StreakStore.instance.state;
      }
      // Bounded re-settlement (Nov 25, 2026): heal a settled-but-
      // uncounted skip-completed day (in practice the founder's
      // Nov 25) under the new resolved predicate BEFORE the
      // rollover below settles the gap since the last counted
      // day — otherwise recordOpen's settlement would bridge that
      // day with a freeze (or break the run) instead of counting
      // the summary the user actually completed. One-shot via the
      // predicate-version marker; fail-soft like everything here.
      await _maybeResettleSkippedDays(rec);
      // Offline-streak package: count Daily Summaries completed in
      // time whose completion has not reached the record yet, and
      // give back any freeze spent covering them — BEFORE the
      // rollover below would settle those days as missed.
      if (SummaryCompletionJournal.instance.isEnabled) {
        await _reconcileLateCompletions(rec);
      }
      final engineState = await StreakStore.instance.recordOpen(
        pullSucceeded: rec.succeeded,
        seedCurrent: rec.current,
        seedBest: rec.best,
        seedStateJson: rec.stateJson,
        seedPurchasedFreezes: rec.purchasedFreezes,
        now: DateTime.now(),
        push: _healthRepo.pushStreakRecord,
      );
      if (!engineState.seeded || !mounted) return engineState;
      _streakSettleLanded = true;
      // App-open settlement hook (Community Added Scope #2):
      // recordOpen IS the settlement point — freeze bridges for
      // missed days land here — so re-project the evening
      // nudges from the freshly settled state on every app
      // open (a day that gained freeze cover, completed, or
      // broke its streak re-projects accordingly).
      _syncCheckInReminderAfterSave(streakState: engineState);
      // Gems — app-open sync: adopt the pull's server balance
      // (the pill's and buy surface's one source), retry any
      // queued grants, and settle-check the perfect week. Runs
      // off the critical path; failures keep the last value.
      unawaited(_syncGemsOnOpen(engineState));
      unawaited(_syncBadgesOnOpen(engineState));
      // A7: Home display reads anchor on the Tabs day, never raw
      // wall-clock now.
      final engineCurrent =
          streakCurrent(engineState, tabsDayAnchor(DateTime.now()));
      final engineBest = streakBest(engineState);
      // D14: the widget's streak banner follows the settled state.
      unawaited(WidgetSync.pushStreak(
        engineState,
        signedIn: true,
        nickname: _nickname,
        now: DateTime.now(),
      ));
      // Home load is a D11 completion trigger.
      _queueSummaryCompletionEvaluation();
      // Added scope (Nov 19, 2026) — the pill flame's lit state
      // comes from THIS settled state (today counted in its
      // countedDays — the streak screen's todayDone rule), the
      // same source as the pill counts below.
      final engineTodayComplete =
          engineState.countedDays.contains(tabsDayStr(DateTime.now()));
      if (engineCurrent == _currentStreak && engineBest == _bestStreak) {
        if (engineTodayComplete != _streakTodayComplete) {
          setState(() => _streakTodayComplete = engineTodayComplete);
        }
        return engineState;
      }
      final cache = HomeDataCache.instance;
      if (cache.applyStreak(engineCurrent, engineBest)) {
        unawaited(cache.persist());
      }
      setState(() {
        _currentStreak = engineCurrent;
        _bestStreak = engineBest;
        _streakTodayComplete = engineTodayComplete;
      });
      return engineState;
    } catch (_) {
      // The pulled counters stand; the engine retries next load.
      return StreakStore.instance.state;
    }
  }

  /// The cosmetics service this Home refreshes (the injected one
  /// in tests, the app singleton otherwise).
  CosmeticsService get _cosmetics =>
      widget.cosmeticsService ?? CosmeticsService.instance;

  /// Gem Store cosmetics app-open refresh (Bandit cosmetics
  /// cold-start fix, Nov 29, 2026): fired from initState in
  /// parallel with everything else Home loads — NEVER sequenced
  /// behind the gems settle chain. The equipped look the Bandit
  /// slot renders comes from the profile payload (the shared TTL
  /// pull — no extra fetch). Fail-soft with its OWN try/catch:
  /// a failure here touches nothing else, and nothing else's
  /// failure can skip this refresh.
  Future<void> _refreshCosmeticsOnOpen() async {
    try {
      await _cosmetics.refreshFromProfile();
    } catch (e, st) {
      CrashReporting.captureError(
        e,
        stackTrace: st,
        staticMessage: 'cosmetics app-open refresh failed',
      );
    }
  }

  /// Gems app-open sync (see the settle call site): pull balance
  /// in, queued grants retried, perfect week settle-checked. The
  /// GemService listener mirrors any new balance into the pill.
  Future<void> _syncGemsOnOpen(StreakState engineState) async {
    try {
      // Bound discipline (Vera server review): retried grants are
      // validated against the pushed blob, so the settled record
      // is pushed (awaited) BEFORE the retry flush runs.
      try {
        await _healthRepo.pushStreakRecord(
          streakCurrent(engineState, tabsDayAnchor(DateTime.now())),
          streakBest(engineState),
          jsonEncode(engineState.toJson()),
        );
      } catch (_) {
        // The flush below still runs; refusals stay queued.
      }
      final pulled = await _healthRepo.loadGemBalance();
      GemService.instance.adoptServerBalance(pulled);
      await GemService.instance.onAppOpen(
        state: engineState,
        now: DateTime.now(),
      );
      // Chests app-open sync: refresh the pill badge + inventory.
      // R2 (Dec 3, 2026): the synced UNOPENED inventory is handed
      // to the chest presenter — this is the re-presentation
      // trigger for a chest backed out of unengaged in an earlier
      // run (the Gem Store "Your Chests" inbox it used to wait in
      // is removed). Presentation is deferred-start: showing the
      // chest never fires the open call (the engagement gate is
      // unchanged) and never consumes it. Within this run the
      // presenter's presented-set still blocks a second showing.
      final chestInventory = await ChestService.instance.syncInventory();
      if (chestInventory != null) {
        ChestDropService.instance.holdInventory(chestInventory);
      }
      // NOTE (Nov 29, 2026): the Gem Store cosmetics app-open
      // refresh no longer runs here — it fires independently at
      // Home init (see _refreshCosmeticsOnOpen) so this settle
      // chain can never block or skip it.
    } catch (e, st) {
      // The last server balance stands; the next open retries.
      // The failure is recorded in the service's diagnostics
      // state and reported — never swallowed silently (the
      // Nov 20, 2026 grants fix: this catch-all class hid the
      // dead grant path).
      GemService.instance.recordSyncError(e);
      CrashReporting.captureError(
        e,
        stackTrace: st,
        staticMessage: 'gems app-open sync failed',
      );
    }
  }

  /// Badges — settlement sync (BADGES package): the badge
  /// evaluation runs at the SAME app-open settlement point as the
  /// streak engine (this settle), never on a timer. The full
  /// inputs load (log pull + HC history scan) is day-gated inside
  /// the service hook below, so it costs once a day; queued gem
  /// grants retry at every settle. Newly granted rungs surface as
  /// ONE unlock dialog (Juno §8). Fail-soft throughout: a badge
  /// failure never touches the streak/gems flows.
  Future<void> _syncBadgesOnOpen(StreakState engineState) async {
    try {
      final svc = BadgeService.instance;
      if (!await svc.needsEvaluation(DateTime.now())) {
        await svc.retryPending();
        return;
      }
      final loaded = await loadBadgeInputs(
        backend: _backend,
        hc: _healthRepo.hc,
        streakState: engineState,
      );
      final batch = await svc.evaluate(
        inputs: loaded.inputs,
        blockedMetrics: loaded.blockedMetrics,
        now: DateTime.now(),
      );
      if (batch != null && mounted) {
        await showDialog<void>(
          context: context,
          builder: (_) => BadgeUnlockDialog(batch: batch),
        );
      }
    } catch (e, st) {
      // The next settle retries; nothing is fabricated. The
      // failure is recorded in the service's diagnostics state
      // and reported — never swallowed silently (Nov 20, 2026
      // grants fix).
      BadgeService.instance.recordSyncError(e);
      CrashReporting.captureError(
        e,
        stackTrace: st,
        staticMessage: 'badges app-open sync failed',
      );
    }
  }

  /// Badges screen refresh (its onRefresh): a forced evaluation
  /// against the store's current settled state. Grants made here
  /// render on the screen itself — no dialog from this path.
  Future<void> _refreshBadges() async {
    try {
      final loaded = await loadBadgeInputs(
        backend: _backend,
        hc: _healthRepo.hc,
        streakState: StreakStore.instance.state,
      );
      await BadgeService.instance.evaluate(
        inputs: loaded.inputs,
        blockedMetrics: loaded.blockedMetrics,
        now: DateTime.now(),
        force: true,
      );
    } catch (e) {
      // Recorded, never silent (Nov 20, 2026 grants fix).
      BadgeService.instance.recordSyncError(e);
    }
  }

  // ── Tabs Wrapped banner (Dec 2026, DESIGN §2) ──────────────
  WrappedPayload? _wrappedPayload;
  bool _wrappedViewed = true;

  WrappedService get _wrappedService =>
      widget.wrappedService ?? WrappedService();

  /// Loads the year's Wrapped (if one exists) and its viewed
  /// state; the banner renders only for an existing, unviewed
  /// payload. Failure-silent: no Wrapped, no banner.
  Future<void> _loadWrapped() async {
    try {
      final payload = await _wrappedService.fetchAvailable();
      if (!mounted) return;
      if (payload == null) {
        setState(() => _wrappedPayload = null);
        return;
      }
      final email = widget.email ?? '';
      final viewed =
          email.isEmpty ? true : await _wrappedService.isViewed(email, payload);
      if (!mounted) return;
      setState(() {
        _wrappedPayload = payload;
        _wrappedViewed = viewed;
      });
    } catch (_) {}
  }

  Future<void> _openWrappedFromBanner() async {
    final payload = _wrappedPayload;
    if (payload == null) return;
    final email = widget.email ?? '';
    await WrappedViewerScreen.show(
      context,
      payload: payload,
      onViewed: () {
        if (email.isNotEmpty) {
          unawaited(_wrappedService.markViewed(email, payload));
        }
        if (mounted) setState(() => _wrappedViewed = true);
      },
    );
  }

  /// Drawer entry destination: this year's Wrapped (the quiet
  /// permanent entry, DESIGN §2 — the entry screen fetches the
  /// payload and opens the viewer, or shows its not-ready state).
  Future<void> _openWrappedFromDrawer() async {
    Navigator.of(context).pop(); // close the drawer first
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => WrappedEntryScreen(
          wrappedService: widget.wrappedService,
        ),
      ),
    );
  }

  /// Drawer entry destination: the Badges collection screen.
  Future<void> _openBadgesFromDrawer() async {
    Navigator.of(context).pop(); // close the drawer first
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => BadgesScreen(onRefresh: _refreshBadges),
      ),
    );
  }

  /// Streak pills tap: open the Streak screen with the settled
  /// state. Awaits the load's own settle when it has not landed
  /// yet (starting one if Home has not loaded); when no seeded
  /// record exists anywhere the tap does nothing — the screen is
  /// never opened on a fabricated run (the Lab build's fresh-1
  /// bug, fixed by construction in VC 100115).
  Future<void> _openStreakScreen() async {
    var s = StreakStore.instance.state;
    if (s == null || !s.seeded) {
      _streakSettle ??= _settleStreakWithEngine();
      s = await _streakSettle;
    }
    if (!mounted || s == null || !s.seeded) return;
    await StreakScreen.openWith(context, state: s, nickname: _nickname);
    // A gem spend on the streak screen moves the balance (the
    // service listener already mirrors it); re-pull on return so
    // the pill and the settled state agree with the server.
    if (!mounted) return;
    unawaited(GemService.instance.refreshBalance());
    final settled = StreakStore.instance.state;
    if (settled != null && settled.seeded) {
      setState(() {
        _currentStreak =
            streakCurrent(settled, tabsDayAnchor(DateTime.now()));
        _bestStreak = streakBest(settled);
        _streakTodayComplete =
            settled.countedDays.contains(tabsDayStr(DateTime.now()));
      });
    }
  }

  /// Gem pill tap: GEM STORE (Nov 27, 2026) retargets the pill
  /// to the Gem Store screen, which carries the Streak Freeze
  /// card and the About-gems footer — so the scope-#6 surfaces
  /// (explainer, balance, freeze buy) are not orphaned. (R2,
  /// Dec 3, 2026: the store's "Your Chests" inbox row is gone —
  /// unopened chests re-present on app open instead.) The pill
  /// itself + its balance display and chest badge stay exactly
  /// as shipped. On close the gem balance re-pulls, mirroring
  /// [_openStreakScreen]'s return path.
  Future<void> _openGemStore() async {
    await GemStoreScreen.show(
      context,
      nickname: _nickname,
      streakState: StreakStore.instance.state,
    );
    if (!mounted) return;
    unawaited(GemService.instance.refreshBalance());
  }

  /// Opens the data-connections screen — the one destination/flow
  /// shared by the header watch icon and the round-23 Health Connect
  /// banner. On return, Home quietly re-checks the status + vitals in
  /// the background (stale-while-revalidate, no spinner), so a
  /// reconnect or permission fix made there clears the banner
  /// without a tab switch.
  Future<void> _openConnections() async {
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => ConnectionsScreen(
          healthConnectService: widget.healthConnectService,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_loadHealthData());
  }

  /// HC Grant Hardening §3.3 — the repair card's tap: runs the
  /// shared in-place repair flow (MF-3 disclosure first, then the
  /// permission request; see [runHcRepairFlow]). A cleared flow
  /// reloads Home's health data; if the wedge survives the
  /// reload, the card swaps to its second step (the remove-access
  /// directions). A failed request surfaces its plain-language
  /// message under the card (the Heart screen's error-line
  /// pattern) and is logged with its code — the code itself never
  /// renders (Juno condition 1). Before this, the failed case was
  /// a debugPrint only: the disclosure closed, the spinner
  /// stopped, and nothing rendered — the founder's Nov 21, 2026
  /// "Clicking this is doing nothing."
  Future<void> _onHcRepairTap() async {
    if (_hcRepairing) return;
    setState(() {
      _hcRepairing = true;
      _hcRepairError = null;
    });
    final result = await runHcRepairFlow(context, _healthRepo.hc);
    if (!mounted) return;
    setState(() => _hcRepairing = false);
    switch (result.outcome) {
      case HcRepairOutcome.aborted:
        break;
      case HcRepairOutcome.failed:
        debugPrint('Home HC repair failed [${result.errorCode}]');
        setState(() {
          _hcRepairError =
              result.errorMessage ?? 'Health Connect request failed.';
        });
      case HcRepairOutcome.stillWedged:
        setState(() {
          _hcRepairError = null;
          _hcRepairSecondStep = true;
        });
      case HcRepairOutcome.cleared:
        // Sync-settings package (Nov 23, 2026) — a cleared
        // repair is a fresh grant state: run the post-grant
        // capture (force — never floored/throttled out by the
        // run that wedged) alongside the reload.
        unawaited(HealthHistorySync.instance.captureAfterGrant(
            relevantPermissions:
                HealthConnectService.requiredPermissions));
        await _loadHealthData();
        if (!mounted) return;
        setState(() => _hcRepairError = null);
        if (_hcWedged) {
          setState(() => _hcRepairSecondStep = true);
        }
    }
  }

  Future<void> _loadWeather() async {
    final reading =
        await (widget.weatherApi ?? WeatherApiClient())
            .getCurrentWeatherCondition();
    if (!mounted) return;
    setState(() {
      _temp = reading.temp;
      _countryCode = reading.countryCode;
      _weatherCode = reading.weatherCode;
      _isDay = reading.isDay;
      // Loaded only when we have a real reading — a null temp means
      // "unavailable", and the header shows the icon alone.
      _weatherLoaded = reading.temp != null;
    });
  }

  /// MF-1 (Juno compliance, Oct 2026): the weather tap NEVER requests
  /// location permission — it only *checks* the current status.
  /// - Already granted → fetch the GPS position silently (no system
  ///   dialog can appear) and share it with the sheet; the header temp
  ///   upgrades in the background.
  /// - Not granted → the sheet opens with the in-app rationale card, and
  ///   only the card's "Share location" button may trigger the system
  ///   dialog. A grant there upgrades the header temp via
  ///   [showWeatherSheet]'s onLocationGranted.
  /// Any denial, disabled services, timeout, or error falls back SILENTLY
  /// to the IP-based fetch — the user never sees an error and the header
  /// never shows a fake reading. (Play prominent-disclosure rule: the
  /// in-app rationale must precede the system dialog.)
  ///
  /// Privacy: the position is used ONLY to build the Open-Meteo
  /// request below. It is never logged, stored, or sent anywhere
  /// except api.open-meteo.com (HTTPS).
  Future<void> _onWeatherTap() async {
    final location = widget.locationService ?? LocationService();
    Future<Position?>? gpsFuture;
    try {
      final permission = await location.checkPermission();
      if (permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always) {
        gpsFuture = location.getPosition();
        // Upgrade the header temp in the background; any failure keeps
        // the IP-based reading silently.
        gpsFuture.then((position) {
          if (position != null && mounted) _upgradeHeaderCondition(position);
        });
      }
    } catch (_) {
      gpsFuture = null;
    }
    if (!mounted) return;
    await showWeatherSheet(
      context: context,
      weatherApi: widget.weatherApi ?? WeatherApiClient(),
      locationService: location,
      gpsPositionFuture: gpsFuture,
      onLocationGranted: (position) {
        if (mounted) _upgradeHeaderCondition(position);
      },
    );
  }

  /// Fetches the current conditions at [position] and upgrades the
  /// header (temp + living icon). Silent on any failure — the IP-based
  /// reading stays.
  Future<void> _upgradeHeaderCondition(Position position) async {
    try {
      final condition = await (widget.weatherApi ?? WeatherApiClient())
          .getConditionAt(
        latitude: position.latitude,
        longitude: position.longitude,
        countryCode: _countryCode,
      );
      if (!mounted) return;
      setState(() {
        _temp = condition.temp;
        _weatherCode = condition.weatherCode;
        _isDay = condition.isDay;
        _weatherLoaded = condition.temp != null;
      });
    } catch (_) {
      // Keep the IP-based reading.
    }
  }

  /// Seventh founder ruling (Nov 9, 2026) — the header weather
  /// ELEMENT, in its exact production construction, now built here
  /// and passed into TodaySummaryCard as its header trailing widget
  /// (the AppBar action is gone; all weather machinery above is
  /// production-identical). Home rebuilds when weather state lands,
  /// and the card face lives in this build tree, so the element
  /// refreshes with it.
  Widget _buildWeatherElement() {
    return SizedBox(
      width: 64,
      child: IconButton(
        onPressed: _onWeatherTap,
        // Audit 6d (Oct 27, 2026) — house label.
        tooltip: 'Weather',
        padding: EdgeInsets.zero,
        // Weather Corner fix (Nov 23, 2026): shrinkWrap keeps the
        // button at its visual 40dp height — the M3 default pads
        // the tap target to 48dp and centers the visual button in
        // it, which would add a hidden 4dp inset above the cluster
        // and break the card-corner placement (see
        // TodaySummaryCard). Tap target stays 64x40.
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: SizedBox(
          width: 64,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            // Weather Corner fix (Nov 23, 2026): right-align the
            // visible cluster (temp text + icon) inside the 64dp
            // box. TodaySummaryCard overlays this element in the
            // card's top-right corner with the box's right edge
            // 10dp from the card's outer right edge, so
            // right-aligned ink is what hugs the corner — at any
            // temp width (a centered 3-digit temp would otherwise
            // sit ~7dp further in). The fixed-width SizedBox makes
            // the FittedBox actually fill the button; under loose
            // constraints it would shrink to the cluster's size
            // and the IconButton would center it instead.
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_weatherLoaded)
                  Text(
                    '${_temp!}°',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: NotelColors.textPrimary.withValues(alpha: 0.8),
                    ),
                  ),
                if (_weatherLoaded) const SizedBox(width: 4),
                // Round 14 — the condition icon is alive: rotating sun
                // rays, falling rain, drifting clouds, twinkling stars.
                // Before any condition loads it renders a static cloud
                // (the "no data yet" glyph).
                AnimatedWeatherIcon(
                  weatherCode: _weatherCode,
                  isDay: _isDay,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Home redesign — pushes Settings opened directly on its AI &
  /// Clinical Advocate page (the drawer entry's destination).
  Future<void> _openAiAdvocate() async {
    Navigator.of(context).pop(); // close the drawer first
    await _openSettings(openAiKnowledge: true);
  }

  /// Unified Report (Lane 2) — the drawer's bottom entry,
  /// "Generate Weekly Report" (founder's exact label). Members
  /// land on the unified generation flow (Progress Reports);
  /// non-members — and any unresolved check, fail-closed — land
  /// on Membership. The entry renders dimmed for non-members
  /// but stays tappable, with NO added copy (Juno §6).
  Future<void> _openGenerateReportFromDrawer() async {
    Navigator.of(context).pop(); // close the drawer first
    if (_reportMember == true) {
      await _openSettings(openProgressReports: true);
    } else {
      await _openSettings(openMembership: true);
    }
  }

  /// Resolves the drawer entry's membership state at first
  /// build; failures read as non-member (dimmed). The production
  /// check reads the SAME entitlement the Membership screen
  /// renders — [SettingsProfileData.fromPull] over the sync
  /// pull — never a parallel membership computation; the state
  /// is also re-landed from that same parse on every counters
  /// load (see [_loadCounters]), so a first-build check that
  /// raced the session/pull can never strand the entry dimmed
  /// for an entitled account.
  Future<void> _resolveReportMembership() async {
    try {
      final check = widget.reportMembershipCheck ??
          () async => SettingsProfileData.fromPull(
                await _backend.fetchSyncPull(),
              ).isUnlimited;
      final member = await check();
      if (!mounted) return;
      setState(() => _reportMember = member);
    } catch (_) {
      if (!mounted) return;
      setState(() => _reportMember = false);
    }
  }

  /// Home polish round 5 — pushes Settings opened directly on
  /// its Event Counters page (the drawer's second entry; the
  /// counters' entry point moved here from the Settings menu).
  Future<void> _openEventCountersFromDrawer() async {
    Navigator.of(context).pop(); // close the drawer first
    await _openEventCounters();
  }

  /// Added scope #7 (founder, Nov 20, 2026) — pushes the Community
  /// screen, the drawer's third entry (Community moved here from
  /// Tools). The destination is the SAME screen the Tools tile
  /// opened — [CommunityToolScreen] via the app-wide slide
  /// transition — forwarding Home's backend like the other drawer
  /// pushes forward theirs.
  Future<void> _openCommunityFromDrawer() async {
    Navigator.of(context).pop(); // close the drawer first
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => CommunityToolScreen(backend: _backend),
      ),
    );
  }

  /// Medications to the drawer (founder, Nov 23, 2026) — pushes
  /// the Medications screen, the drawer's fifth entry (Medications
  /// moved here from Tools). The destination is the SAME screen
  /// the Tools tile opened, constructed exactly as the Tools tap
  /// case constructed it — Home's app-owned billing service
  /// forwarded, the screen's backend defaulting inside the screen
  /// — via the app-wide slide transition.
  Future<void> _openMedicationsFromDrawer() async {
    Navigator.of(context).pop(); // close the drawer first
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) =>
            MedicationsScreen(billingService: widget.billingService),
      ),
    );
  }

  /// Home redesign — the check-in section the Today Summary sheet
  /// hosts. ALL state and commits stay here in _HomeScreenState; the
  /// builder re-reads them on every outbox change (the commit path's
  /// notify), so the sheet section reflects a ranking the moment it
  /// lands.
  ///
  /// Home polish round 4 (Part C) — the sheet no longer hosts the
  /// 1–5 INPUT (it lives in the Home top strip now, see
  /// [HomeCheckInStrip]). This section is DISPLAY-ONLY: the summary
  /// card once a ranking exists, or — while unscored — a flat
  /// prompt-only row carrying no input at all. There is exactly
  /// one 1–5 input in the app: the top strip.
  ///
  /// Round 5 (founder ruling, Nov 10, 2026): the summary card's
  /// former tap (the amend sheet) is removed — once the ranking
  /// is logged, the score is just shown on both scored surfaces.
  Widget _buildCheckInSection(BuildContext context) {
    return AnimatedBuilder(
      animation: _outbox,
      builder: (context, _) {
        if (_checkInToday != null && _todayRanking != null) {
          return CheckInSummaryCard(
            label: homeCheckInScoredLine(
              ranking: _todayRanking!,
              flareSeverity: _flareToday == null
                  ? null
                  : flareSeverityOf(_flareToday!),
              flareKind: _flareToday == null
                  ? null
                  : flareTypesOf(_flareToday!).firstOrNull,
              flareOrigin: _summaryFlareOrigin,
              goodOptions:
                  _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
            ),
            semanticsLabel: checkInSummarySemantics(
              ranking: _todayRanking!,
              flareSeverity: _flareToday == null
                  ? null
                  : flareSeverityOf(_flareToday!),
              flareKind: _flareToday == null
                  ? null
                  : flareTypesOf(_flareToday!).firstOrNull,
              flareOrigin: _summaryFlareOrigin,
              goodOptions:
                  _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
            ),
            announcement: _checkInAnnouncement,
            // Round 5: no onTap — the summary card is display-only
            // (founder ruling, Nov 10, 2026; see
            // checkin_summary_card.dart).
          );
        }
        if (_feelingVisible) {
          // Display-only unscored state (Juno Nov 10, 2026, §5 —
          // verbatim): label + supporting text saying where the
          // one input lives. No numerals, no checkbox, no tap
          // target — the input is the top strip on Home behind
          // this sheet.
          return Padding(
            key: const ValueKey('todaySheetCheckInDisplayOnly'),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Semantics(
              label: kSheetCheckInUnscoredSemantics,
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      kSheetCheckInLabel,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      kSheetCheckInUnscoredText,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return const SizedBox.shrink();
      },
    );
  }

  /// Round 4 (Part C) — the scored line for the Today Summary CARD
  /// FACE: Juno's reconciled Q2 form (Nov 10, 2026) — the
  /// `Morning Score: ` name prefix applied HERE, at the face only,
  /// over the same Item 7.1 composition the sheet's summary card
  /// shows bare (the single swap point, [homeCheckInScoredLine]).
  /// The prefix never enters the shared composition: the sheet
  /// card and every other Item 7 consumer keep the bare label.
  /// Null while the day is unscored.
  String? get _checkInScoredLine {
    if (_checkInToday == null || _todayRanking == null) return null;
    return 'Morning Score: ${homeCheckInScoredLine(
      ranking: _todayRanking!,
      flareSeverity:
          _flareToday == null ? null : flareSeverityOf(_flareToday!),
      flareKind: _flareToday == null
          ? null
          : flareTypesOf(_flareToday!).firstOrNull,
      flareOrigin: _summaryFlareOrigin,
      goodOptions: _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
    )}';
  }

  /// The face line's Item 7.2 semantics sentence — the same
  /// composition the sheet's summary card carries.
  String? get _checkInScoredSemantics {
    if (_checkInToday == null || _todayRanking == null) return null;
    return checkInSummarySemantics(
      ranking: _todayRanking!,
      flareSeverity:
          _flareToday == null ? null : flareSeverityOf(_flareToday!),
      flareKind: _flareToday == null
          ? null
          : flareTypesOf(_flareToday!).firstOrNull,
      flareOrigin: _summaryFlareOrigin,
      goodOptions: _goodToday == null ? const [] : goodOptionsOf(_goodToday!),
    );
  }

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
      // Home redesign — the drawer: surface panel ~300dp, modeled
      // on Settings' _menuRow construction. Round 5 (founder,
      // Nov 10, 2026) supersedes the redesign's one-entry rule:
      // the drawer holds AI Advocate and Event Counters, stacked
      // in the identical row style, no divider. Added scope #7
      // (founder, Nov 20, 2026) adds a third row in the same
      // construction UNDER Event Counters: Community (moved out
      // of Tools). BADGES package (Nov 20, 2026): a fourth row,
      // Badges, is appended LAST in the identical row style —
      // founder's final drawer order: AI Advocate, Event
      // Counters, Community, Badges. Medications package
      // (founder, Nov 23, 2026): a fifth row, Medications, is
      // appended LAST in the identical plain-row style —
      // Medications moved here from Tools; the drawer order is
      // now AI Advocate, Event Counters, Community, Badges,
      // Medications.
      drawer: Drawer(
        backgroundColor: NotelColors.surface,
        width: 300,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                key: const ValueKey('home_drawer_ai_advocate'),
                onTap: () => unawaited(_openAiAdvocate()),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome,
                          color: NotelColors.textSecondary, size: 22),
                      SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          'AI Advocate',
                          style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontWeight: FontWeight.w500,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      Icon(Icons.chevron_right,
                          size: 20, color: NotelColors.textSecondary),
                    ],
                  ),
                ),
              ),
              InkWell(
                key: const ValueKey('home_drawer_event_counters'),
                onTap: () => unawaited(_openEventCountersFromDrawer()),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  child: Row(
                    children: [
                      Icon(Icons.timer,
                          color: NotelColors.textSecondary, size: 22),
                      SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          'Event Counters',
                          style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontWeight: FontWeight.w500,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      Icon(Icons.chevron_right,
                          size: 20, color: NotelColors.textSecondary),
                    ],
                  ),
                ),
              ),
              InkWell(
                key: const ValueKey('home_drawer_community'),
                onTap: () => unawaited(_openCommunityFromDrawer()),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  child: Row(
                    children: [
                      Icon(Icons.people,
                          color: NotelColors.textSecondary, size: 22),
                      SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          'Community',
                          style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontWeight: FontWeight.w500,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      Icon(Icons.chevron_right,
                          size: 20, color: NotelColors.textSecondary),
                    ],
                  ),
                ),
              ),
              InkWell(
                key: const ValueKey('home_drawer_wrapped'),
                onTap: () => unawaited(_openWrappedFromDrawer()),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  child: Row(
                    children: [
                      Icon(Icons.celebration,
                          color: NotelColors.textSecondary, size: 22),
                      SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          'Wrapped',
                          style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontWeight: FontWeight.w500,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      Icon(Icons.chevron_right,
                          size: 20, color: NotelColors.textSecondary),
                    ],
                  ),
                ),
              ),
              InkWell(
                key: const ValueKey('home_drawer_medications'),
                onTap: () => unawaited(_openMedicationsFromDrawer()),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  child: Row(
                    children: [
                      Icon(Icons.medication,
                          color: NotelColors.textSecondary, size: 22),
                      SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          'Medications',
                          style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontWeight: FontWeight.w500,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      Icon(Icons.chevron_right,
                          size: 20, color: NotelColors.textSecondary),
                    ],
                  ),
                ),
              ),
              AnimatedBuilder(
                animation: BadgeService.instance,
                builder: (context, _) {
                  final snap = BadgeService.instance.snapshot;
                  return Semantics(
                    label: snap.loaded
                        ? BadgeStrings.drawerSemantics(
                            snap.earnedBadgeCount)
                        : BadgeStrings.drawerLabel,
                    child: InkWell(
                      key: const ValueKey('home_drawer_badges'),
                      onTap: () => unawaited(_openBadgesFromDrawer()),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                            horizontal: 16, vertical: 16),
                        child: Row(
                          children: [
                            // Drawer slot parity (founder, Nov 20,
                            // 2026): the badge renders at 22 — the
                            // SAME box as the plain Icon(size: 22)
                            // leading the three rows above — so its
                            // center sits on the shared icon column
                            // (x = 27dp), the label starts at 54dp
                            // like the others, and the row is 54dp
                            // tall like the others. At 28 the box
                            // center sat 3dp right, the label 6dp
                            // right, and the ring's ink spanned
                            // 26.3dp against the glyphs' ~17dp.
                            // Drawer usage only: BadgeWidget and
                            // the Badges screen's sizes are
                            // untouched.
                            BadgeWidget(
                              rungIndex: 6,
                              icon: Icons.star,
                              size: 22,
                            ),
                            SizedBox(width: 16),
                            Expanded(
                              child: Text(
                                BadgeStrings.drawerLabel,
                                style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontWeight: FontWeight.w500,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            Icon(Icons.chevron_right,
                                size: 20,
                                color: NotelColors.textSecondary),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
              // Unified Report (Lane 2): the BOTTOM entry, below
              // Medications — "Generate Weekly Report" (founder's
              // exact label). Non-members see it dimmed but
              // tappable (tap routes to Membership); NO badge,
              // lock label, or other added copy (Juno §6).
              const Spacer(),
              Opacity(
                opacity: _reportMember == true ? 1.0 : 0.45,
                child: InkWell(
                  key: const ValueKey('home_drawer_generate_weekly_report'),
                  onTap: () => unawaited(_openGenerateReportFromDrawer()),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                        horizontal: 16, vertical: 16),
                    child: Row(
                      children: [
                        Icon(Icons.description_outlined,
                            color: NotelColors.textSecondary, size: 22),
                        SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            'Generate Weekly Report',
                            style: TextStyle(
                              color: NotelColors.textPrimary,
                              fontWeight: FontWeight.w500,
                              fontSize: 16,
                            ),
                          ),
                        ),
                        Icon(Icons.chevron_right,
                            size: 20, color: NotelColors.textSecondary),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        // Same palette background as the Scaffold above (Light-
        // mode background fix, Nov 29, 2026) — the header strip
        // and the body behind Bandit are one page background.
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        automaticallyImplyLeading: false,
        // Header alignment package (Nov 10, 2026, founder
        // rulings) — the header row is laid out in flexibleSpace
        // instead of the toolbar's leading/title/actions slots.
        // Why: the toolbar caps the title at
        // width − leading − trailing − 2×titleSpacing, so the
        // stepped-up ≈251dp vitals pill cannot coexist with the
        // 62dp corner slots the axis ruling needs (measured: the
        // title slot squeezed the pill to 204dp at 360dp wide).
        // Here the pill centers on the full header width — the
        // exact midpoint of the two corner buttons, which sit in
        // symmetric 62dp slots (center axis 31dp from each edge,
        // the same axes the corner band below centers the streak
        // stack and the Daily Score face on). The buttons
        // themselves are the redesign's exact widgets: 48dp hit
        // target / 62dp gear slot, 40dp bordered circles, same
        // keys, tooltips, semantics and behavior.
        flexibleSpace: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 56,
            child: Stack(
              children: [
                Center(
                  child: VitalsStrip(
                    vitals: _vitals,
                    animateCountUps: _countUpsAnimate,
                    compact: true,
                  ),
                ),
                Row(
                  children: [
                    SizedBox(
                      width: 62,
                      child: Center(
                        child: Builder(
                          // Vera F3: the keyed InkWell covers the
                          // full 48x48 hit slot, with the 40dp
                          // circle centered in it.
                          builder: (drawerContext) => SizedBox(
                            width: 48,
                            height: 48,
                            child: Semantics(
                              label: 'Menu',
                              button: true,
                              child: Tooltip(
                                message: 'Menu',
                                child: InkWell(
                                  key: const ValueKey('home_drawer_button'),
                                  onTap: () =>
                                      Scaffold.of(drawerContext).openDrawer(),
                                  customBorder: const CircleBorder(),
                                  child: Center(
                                    child: Container(
                                      width: 40,
                                      height: 40,
                                      // Home finish (Dec 3, 2026):
                                      // the shared NotelGlass circle
                                      // in Dark; the flat surface
                                      // circle in Light (D-1).
                                      decoration:
                                          NotelGlass.circleDecoration(
                                        lightFallback: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: NotelColors.surface,
                                          border: Border.all(
                                              color: NotelColors
                                                  .legacyDarkHairline,
                                              width: 1),
                                        ),
                                      ),
                                      child: CustomPaint(
                                        foregroundPainter:
                                            NotelGlass.rimPainter(20),
                                        child: Center(
                                          child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Container(
                                              width: 18,
                                              height: 3,
                                              decoration: BoxDecoration(
                                                color:
                                                    NotelColors.textPrimary,
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                            const SizedBox(height: 5),
                                            Container(
                                              width: 12,
                                              height: 3,
                                              decoration: BoxDecoration(
                                                color:
                                                    NotelColors.textPrimary,
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                          ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      key: const ValueKey('home_settings_gear'),
                      onPressed: () => unawaited(_openSettings()),
                      // Vera F1: the glyph sits in the SAME 40dp
                      // circular construction as the leading
                      // hamburger (surface fill, 1dp
                      // legacyDarkHairline border), centered in
                      // this 62dp slot (minHeight 48); the glyph
                      // itself is textPrimary.
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 62,
                        minHeight: 48,
                      ),
                      icon: Container(
                        width: 40,
                        height: 40,
                        // Home finish (Dec 3, 2026): the SAME
                        // NotelGlass circle as the hamburger
                        // (flat surface circle in Light, D-1).
                        decoration: NotelGlass.circleDecoration(
                          lightFallback: BoxDecoration(
                            shape: BoxShape.circle,
                            color: NotelColors.surface,
                            border: Border.all(
                                color: NotelColors.legacyDarkHairline,
                                width: 1),
                          ),
                        ),
                        child: CustomPaint(
                          foregroundPainter: NotelGlass.rimPainter(20),
                          child: Center(
                            child: Icon(
                              Icons.settings,
                              size: 24,
                              color: NotelColors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      tooltip: 'Settings',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      body: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Corner band (stagger 0): streak stack left, event
            // counters center, bare Daily Score face right.
            // Header alignment package (Nov 10, 2026, founder
            // ruling): the band's two end slots are 62dp wide and
            // CENTER their columns, so the streak stack's pill axis
            // sits at 31dp and the Daily Score face's center at
            // width−31dp — the exact center axes of the AppBar
            // corner buttons above them (62dp slots). The band
            // therefore runs edge-to-edge (no 16dp side padding);
            // the counters keep their own 12dp horizontal padding.
            //
            // Gem pill fit package (Nov 23, 2026, founder
            // direction: "The gems don't really fit their box we
            // need to make sure it has enough room to look good"):
            // the 62dp slot SQUEEZED the pills — the gem pill's
            // intrinsic width is 66.40dp at his 415 balance
            // (RenderFlex overflow 4.4dp, the long-open VC 100146
            // flag), 73.54dp at 1,000 and 80.67dp at 10,000, so
            // the design's 8dp padding never landed. The band is
            // now a Stack: the Row below keeps the center slot
            // (62..width−62) and the Daily Score slot in their
            // exact layout boxes with a 62dp placeholder carrying
            // the left slot's height (34dp, or 34+8+34 with the
            // gem pill — the stack's own height, so the band's
            // height is unchanged in every state), and the streak
            // stack overlays it at Positioned(left: 0, top: 0) in
            // a ConstrainedBox(minWidth: 62). The pills therefore
            // render at intrinsic width with their padding
            // honored at any balance: the widest pill's left edge
            // sits at the screen edge, where the squeezed 415
            // pill already sat; pills that fit in 62dp keep the
            // Nov 10 axis verbatim (the column is 62 wide and
            // centers them on 31dp); wider pills share a center
            // axis defined by the widest pill and grow rightward
            // into the center slot's free space — the founder's
            // room-to-look-good direction supersedes the shared
            // drawer axis only past 62dp. An overlay at band
            // level (not an OverflowBox inside the slot) keeps
            // the widened pills fully tappable: every ancestor
            // spans the full band width, so no ancestor's bounds
            // prune their hit region.
            StaggeredEntrance(
              index: 0,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Left slot placeholder: width and height
                        // only. The streak stack itself is the
                        // Positioned overlay below.
                        SizedBox(
                          width: 62,
                          height: _gemBalance == null ? 34 : 76,
                        ),
                        Expanded(
                      // The center slot is the check-in BAND
                      // (round 4 Part C, round 5 workstream f).
                      // One tenant at a time, founder's state
                      // machine (Nov 10, 2026):
                      // - UNSCORED: the flat 1–5 check-in strip
                      //   owns the band; the event counters are
                      //   NOT in the tree at all.
                      // - LOGGED: the strip leaves (round 4) and
                      //   the active event counters take the same
                      //   slot — fading in on the in-session log
                      //   transition, simply present on a cold
                      //   open (see _bandCounters). No active
                      //   counters: the band is simply empty.
                      // The strip is 230dp wide (5 × 46dp columns),
                      // inside this slot's 236dp at 360dp wide, and
                      // the end slots are untouched — the header
                      // axes (31dp / width−31dp) hold exactly. The
                      // band's height is anchored by the 76dp
                      // streak stack, so Bandit below shifts only
                      // by the strip's excess over that anchor
                      // (~16dp), never by the strip's full height.
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Midnight Grace (Nov 21, 2026): while a
                          // grace window is live, the grace element
                          // takes this slot. Tenancy: with the
                          // counters as tenant it REPLACES them
                          // (the approved mock's state); with the
                          // check-in strip as tenant it stacks
                          // ABOVE the strip, so the check-in — the
                          // control grace exists to save — stays
                          // tappable for the whole window.
                          if (_graceBandMounted && _grace != null)
                            MidnightGraceBand(
                              controller: _grace!,
                              onFadeOutComplete: () {
                                if (mounted) {
                                  setState(() => _graceBandMounted = false);
                                }
                              },
                            ),
                          if (_feelingVisible)
                            HomeCheckInStrip(onSelect: _onFeelingSelect)
                          else if (!_graceBandMounted &&
                              _counters.isNotEmpty)
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              child: _bandCounters(),
                            ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 62,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Semantics(
                            button: true,
                            label: _todayScore == null
                                ? (_todayScorePending &&
                                        _todayMissing.isNotEmpty
                                    ? 'Daily Score, '
                                        '${homeWaitingOnLine(_todayMissing)}'
                                    // F1 (Vera, Dec 10, 2026): a
                                    // complete-but-unscored today is
                                    // pending with an EMPTY missing
                                    // list — never compose a Juno
                                    // line from it. Fall back to the
                                    // pre-fix generic pending label
                                    // (pre-existing app copy, also
                                    // DailyScoreCircle's pending
                                    // label); the visible state
                                    // shows no waiting line, so the
                                    // surfaces agree. A non-pending
                                    // null score keeps the building
                                    // label.
                                    : _todayScorePending
                                        ? 'Daily Score, waiting for '
                                            'today\'s health data'
                                        : 'Daily Score, building baseline')
                                : 'Daily Score $_todayScore, '
                                    '${bandForScore(_todayScore!).label}',
                            child: InkWell(
                              onTap: () => unawaited(_openDailyScore()),
                              borderRadius: BorderRadius.circular(12),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                    minWidth: 48, minHeight: 48),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 4),
                                  child: DailyScoreFace(
                                    score: _todayScore,
                                    size: 54,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (_todayScorePending &&
                              _todayMissing.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              homeWaitingOnLine(_todayMissing),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: NotelColors.textSecondary,
                              ),
                            ),
                          ],
                          if (_todayScoreProvisional) ...[
                            const SizedBox(height: 4),
                            Text(
                              provisionalMarker,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: NotelColors.textSecondary,
                              ),
                            ),
                          ],
                          if (_batteryToday != null)
                            EnergyBatteryStack(
                              state: _batteryToday!.stackState,
                              onTap: () => unawaited(_openEnergyBattery()),
                            ),
                        ],
                      ),
                    ),
                      ],
                    ),
                    // The streak stack overlay (gem pill fit
                    // package, Nov 23, 2026 — see the band comment
                    // above): intrinsic pill width, min 62dp so
                    // fitting pills keep the Nov 10 center axis.
                    Positioned(
                      left: 0,
                      top: 0,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 62),
                        child: HomeStreakStack(
                          currentStreak: _currentStreak,
                          animateCountUps: _countUpsAnimate,
                          onStreakTap: () => unawaited(_openStreakScreen()),
                          onGemTap: () => unawaited(_openGemStore()),
                          crossAxisAlignment: CrossAxisAlignment.center,
                          gemBalance: _gemBalance,
                          chestCount: _chestCount,
                          streakTodayComplete: _streakTodayComplete,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Health Connect banner directly UNDER the band.
            // HC Grant Hardening §3.3 — while wedged, the repair
            // card REPLACES the banner in this slot; the
            // not-connected and partial banner presentations are
            // untouched. The wedge is an Android grant state: the
            // card must remain unreachable on iOS (Juno Heart/Home
            // addendum §3.4), so the slot is Android-gated.
            if (_hcWedged && !_healthRepo.hc.isIOS)
              Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16.0, vertical: 2.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    HcRepairCard(
                      secondStep: _hcRepairSecondStep,
                      requesting: _hcRepairing,
                      onRepairTap: _hcRepairing
                          ? null
                          : () => unawaited(_onHcRepairTap()),
                    ),
                    // A failed repair attempt's message, under the
                    // card — the Heart screen's error line, same
                    // styling. Message only: the failure's code
                    // never renders (Juno condition 1).
                    if (_hcRepairError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _hcRepairError!,
                        style: TextStyle(
                            color: NotelColors.error, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              )
            // iOS surface truth (Juno Heart/Home addendum §3): on
            // iOS the gate is the iOS probe state alone — the
            // banner shows ONLY in State 1 with empty vitals; the
            // repair-card slot above is Android-wedge only and
            // unreachable on iOS (its gate derives from the Android
            // snapshot's stale evidence, which an iOS probe never
            // produces). Android's gate and copy are unchanged.
            else if (_healthRepo.hc.isIOS
                ? shouldShowIosHealthBanner(
                    state: _iosHealthState, vitals: _vitals)
                : shouldShowHealthConnectBanner(
                    status: _hcStatus, vitals: _vitals))
              HealthConnectBanner(
                status: _hcStatus ?? HealthConnectStatus.notConnected,
                staleGrant: _hcStaleGrant,
                iosState: _healthRepo.hc.isIOS ? _iosHealthState : null,
                onTap: () => unawaited(_openConnections()),
              ),
            // Tabs Wrapped banner (Dec 2026, DESIGN §2): in the
            // banner slot under the band, it persists until the
            // year's Wrapped is viewed; after viewing, the quiet
            // drawer + Tools entries remain.
            if (_wrappedPayload != null && !_wrappedViewed)
              Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16.0, vertical: 2.0),
                child: Material(
                  color: NotelColors.surface,
                  borderRadius: BorderRadius.circular(16),
                  child: InkWell(
                    key: const ValueKey('home_wrapped_banner'),
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => unawaited(_openWrappedFromBanner()),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 14),
                      child: Row(
                        children: [
                          Icon(Icons.celebration,
                              color: NotelColors.primary, size: 22),
                          SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Your Wrapped is here',
                              style: TextStyle(
                                color: NotelColors.textPrimary,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          Icon(Icons.chevron_right,
                              size: 20, color: NotelColors.textSecondary),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            // Home polish round 4 (Part B) — Bandit + Today Summary
            // OVERLAP STACK: the card layer paints AFTER (over) the
            // Bandit layer, and its column reserves
            // slotHeight − kBanditSummaryOverlap before the card,
            // so the card's box tucks up over the chair's bottom
            // edge by that overlap while the stack's total height
            // still ends at the card's bottom — Weekly Snapshot
            // below moves only by the net geometry change
            // (+slot growth 50.1dp, −overlap 32dp = +18.1dp vs the
            // base 240dp slot stack; round 5 raised the overlap
            // from 24 to 32 — see kBanditSummaryOverlap). Both
            // layers keep their own
            // stagger indices (1 and 2, as before).
            Stack(
              children: [
                // Home finish (Dec 3, 2026): the ambient glow
                // behind Bandit — the stack's bottom layer,
                // riding Bandit's own stagger index (1) so it
                // fades/rises with him. Geometry per the R8
                // mock's .stage::before: inset 15dp at the
                // sides, from the slot's top to 20dp below its
                // bottom edge (the tail tucks behind the Today
                // card). Pure paint: no layout participation —
                // slotHeight and the overlap are unchanged, and
                // BanditStageGlow is IgnorePointer + Light-
                // suppressed (D-1) internally.
                Positioned(
                  left: 15,
                  right: 15,
                  top: 0,
                  height: BanditReadingSlot.slotHeight + 20,
                  child: StaggeredEntrance(
                    index: 1,
                    child: const BanditStageGlow(),
                  ),
                ),
                StaggeredEntrance(
                  index: 1,
                  child: const BanditReadingSlot(),
                ),
                // The spacer sits OUTSIDE the card's stagger: the
                // entrance slide is a fraction (0.12) of its child's
                // height, and folding the 304dp spacer into that
                // child would throw the card ~49dp off its layout
                // position mid-entrance (and off its hit region —
                // the weather-button tap tests caught exactly that).
                // The card alone staggers, as it did at base.
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(
                      height: BanditReadingSlot.slotHeight -
                          kBanditSummaryOverlap,
                    ),
                    StaggeredEntrance(
                      index: 2,
                      child: TodaySummaryCard(
                        account: (email: widget.email),
                        // Celebration-delay fix (Nov 23, 2026):
                        // the card shares Home's resolved backend
                        // (one sync-pull session — the pull caches
                        // are static/shared, so this is the same
                        // data world the card's own default backend
                        // would reach, now the SAME instance Home
                        // evaluates against) and reports every
                        // landed plan write, so a completion whose
                        // last item is checked off in the summary
                        // sheet queues its evaluation immediately
                        // instead of waiting for an incidental
                        // trigger.
                        backend: _backend,
                        onPlanActionLanded: _onTodayPlanActionLanded,
                        notificationService: _checkInNotifs,
                        migraineController: widget.migraineController,
                        checkInBuilder: _buildCheckInSection,
                        headerTrailing: _buildWeatherElement(),
                        checkInScoredLine: _checkInScoredLine,
                        // Round 5: the face line takes no tap —
                        // display-only (founder ruling, Nov 10,
                        // 2026; see today_summary_card.dart).
                        checkInScoredSemantics: _checkInScoredSemantics,
                        checkInAnnouncement: _checkInAnnouncement,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            // Water / Liquid Intake (Dec 5, 2026, ACCEPTANCE D2):
            // the slim water row directly under the Today Summary
            // card. It hides itself when the feature is off and
            // until a goal is set or a drink is logged (D7).
            const WaterSummaryRow(),
            // Salt & water card (stagger 3): rendered only once the
            // Hydration category resolves BY NAME, as before, AND
            // only while a water goal is in effect — the goal is
            // the switch for every Home water surface (founder,
            // Dec 6, 2026). The gate reads the same predicate the
            // summary row uses, [WaterStore.featureEnabled], off
            // the same listenable, so set/clear transitions land
            // live on a mounted Home.
            ListenableBuilder(
              listenable: WaterStore.instance,
              builder: (context, _) {
                if (_intakeCategoryId == null ||
                    _intakeTotals == null ||
                    !WaterStore.instance.featureEnabled) {
                  return const SizedBox.shrink();
                }
                return StaggeredEntrance(
                  index: 3,
                  child: IntakeCard(
                    todayEntries: _intakeTodayEntries,
                    totals: _intakeTotals!,
                    targets: _intakeTargetsToday,
                    presets: _intakePresets,
                    showSeedLabel: _intakeSeedLabelVisible,
                    lastLoggedEntryId: _intakeLastEntryId,
                    onQuickAdd: (kind) =>
                        unawaited(_onIntakeQuickAdd(kind)),
                    onOpenEditor: () => unawaited(_openIntakeEditor()),
                    onEditEntry: (entry) =>
                        unawaited(_openIntakeEditor(entry: entry)),
                    onUndo: () => unawaited(_undoLastIntake()),
                    onOpenTargets: () => unawaited(_openIntakeTargets()),
                  ),
                );
              },
            ),
            StaggeredEntrance(
              index: 4,
              child: WeeklySnapshotCard(
                loadData: (metric) => _healthRepo.loadSnapshot(metric),
                // WSNAP: store-first paint (no HC wait on cold open).
                localData: (metric) =>
                    _healthRepo.peekLocalSnapshot(metric),
              ),
            ),
            // Clearance so the last content never hides behind the
            // floating nav dock (dock ≈ 56dp + 12dp + nav inset).
            const SizedBox(height: 110),
          ],
        ),
      ),
    );
  }
}
