import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/daily_summary_open_signal.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/migraine_time_format.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/daily_summary_groups.dart';
import 'package:tabs_lab/src/features/home/migraine_block.dart';
import 'package:tabs_lab/src/features/home/guided_migraine_flow.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/tools/habit_strings.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

/// Today Summary card — port of the native "Expandable Today Summary
/// Section" (`TodayScreen.kt` item 3, `TodayViewModel`).
///
/// Round 35 — WIRED FOR REAL. The round-8 version of this card was a
/// visual shell: subtitle, plan list, and trends were hardcoded empty
/// states and the Trends refresh button was a no-op. The audit found
/// that defect and this rewrite computes everything from today's real
/// data via [TodaySummaryLoader] (see `today_summary.dart` for the
/// full native trace and the data-source mapping):
/// - subtitle: the native `summaryText` ("N items remaining ·
///   M overdue" / "Everything planned for today is complete" /
///   "No plans recorded today");
/// - Today's Plan: medications (Daily slot) and habits with
///   native's sort, overdue badges, and working complete / take /
///   skip actions. (Native also listed enabled reminders;
///   the Reminders train, Dec 1, 2026, removed them — reminders
///   are notifications only, never plan items.);
/// - Trends: Sleep / Resting HR / Symptom comparisons with native's
///   exact strings; the refresh button re-runs the comparison load.
///
/// Behavior rules:
/// - Starts COLLAPSED on every mount — the founder's standing rule
///   for the Flutter rebuild (native persists an expanded pref that
///   defaults to expanded; round 13c divergence, kept deliberately).
///   The toggle itself is plain session state and flips reliably.
/// - Failure is honest and quiet: a failed sync pull renders the
///   last-known (account-bound, date-bound) summary from
///   [TodaySummaryCache], never an error and never a blank section;
///   Health Connect gaps simply omit their trend sections, matching
///   native's per-section fail-safe repository.
/// - Plan actions are optimistic (founder fix, Nov 2, 2026 —
///   supersedes the R35 no-optimism rule for plan rows): a
///   check-off slides the row away the same frame it is tapped,
///   and the loader write + reconciling reload run in the
///   background through a serialized chain (see [_actionChain]),
///   so a slow or stalled connection never leaves a tapped row
///   sitting motionless and rapid back-to-back taps on different
///   rows all register. A habit write that reports
///   failure restores its row on the reconciling reload — no
///   phantom completions. (Still no spinner and no count-up
///   replay — there are no animated numbers in this card.)
/// - Plan and trends load in two phases (native's flows are likewise
///   independent): the plan never waits on Health Connect. One
///   micro-divergence from native: the trends area shows its empty
///   text while the first comparison load is in flight instead of
///   native's Loading spinner — the load is one bridge round-trip,
///   the card starts collapsed, and live comparisons replace the
///   text the moment they land.
/// - Check-off slide-away (founder directive, Oct 20, 2026 —
///   supersedes the R35 check-off dissolve effect, which is
///   REMOVED; native has NO per-item check-off exit animation at
///   all — its only AnimatedVisibility wraps the whole expanded
///   section, TodayScreen.kt:550-554, and completed items stay
///   visible at 0.5 alpha): checking an item off IN THIS CARD
///   slides the row out to the right while its height collapses
///   (see [_SlideAwayRowSlot]: 300ms, the app's standard slide
///   duration; slide eased with easeIn — the app's exit curve —
///   and the height collapse with easeInOut), then the item is
///   gone from this card instance's view. The slide starts FIRST
///   (optimistic, the same frame as the tap); the check-off then
///   persists through the exact same loader writes as before,
///   in the background through the serialized [_actionChain],
///   and the reconciling reload that follows the chain's drain
///   (Nov 20, 2026: coalesced from per-write) keeps the view
///   honest. Reduced motion
///   (animationsDisabled) removes the item instantly, no slide.
///   Section rule (founder): the card auto-collapses ONLY when a
///   check-off removes the LAST remaining plan item, and only after
///   the slide finishes; otherwise the section stays open.
/// - Round 41 (founder, supersedes the R35 completed-row display):
///   a completed/resolved item NEVER renders — not dimmed, not
///   struck through, no Undo affordance. `buildTodayPlan` already
///   excludes them from the plan, so a dose or habit completed
///   before this card mounted is simply absent, and the founder's
///   undo is deleting the check-off's log entry in History (the
///   next load restores the item). Because the reload after a
///   check-off already excludes the item, the slide-away slot is
///   inserted at the row's captured index rather than substituted
///   for a rendered row. When nothing remains but things were
///   planned, the expanded plan area shows the completed message
///   ("Everything planned for today is complete") — the same copy
///   as the subtitle — instead of an empty void; a day with
///   nothing planned shows "No plans recorded today".
class TodaySummaryCard extends StatefulWidget {
  /// Injectable for tests; production defaults are real instances.
  final TabsBackend? backend;
  final HealthConnectService? healthConnectService;

  /// Reminder scheduling surface forwarded to the loader: a
  /// habit check-off from this card re-projects the habit daily
  /// aggregate reminder through it. Home passes its app-level
  /// service; standalone mounts leave it null (no re-projection).
  final ReminderNotificationService? notificationService;
  final TodayPlanStore? planStore;
  final TodaySummaryCache? summaryCache;
  final SessionStore? sessionStore;

  /// The shared app-level migraine controller (created with the app
  /// wiring in main.dart). When null the card creates and owns one,
  /// so the migraine block works in every mount; the app passes its
  /// instance so the card, the collapsed header, and the
  /// notification tap handler share ONE state.
  final MigraineController? migraineController;
  final bool showIdleMigraineControl;

  /// Home redesign — optional builder for the check-in section hosted
  /// inside this card's summary SHEET. Home passes a builder returning
  /// its FeelingCheckInCard / CheckInSummaryCard; ALL check-in state
  /// and commits stay in Home — the card only hosts the widget. Null
  /// (standalone card mounts) renders no check-in section.
  final Widget Function(BuildContext context)? checkInBuilder;

  /// Seventh founder ruling (Nov 9, 2026) — a plain widget rendered
  /// in the card's TOP-RIGHT CORNER (Home passes its weather
  /// element). It is overlaid on the card as a SIBLING of the
  /// header's tappable region, never inside it, so its own tap
  /// target keeps its own behavior and never triggers the summary
  /// sheet. Weather Corner fix (Nov 23, 2026): the overlay is
  /// positioned so the trailing's visible content hugs the corner
  /// ~11dp from the card's outer top and right edges (see build()).
  final Widget? headerTrailing;

  /// Outer margin of the card face. Home mock redesign (Dec 18,
  /// 2026): Home places the card in a two-column row and passes
  /// [EdgeInsets.zero]; other mounts keep the original 16/6 margin.
  final EdgeInsetsGeometry margin;

  /// Width kept clear on the right of the subtitle and the scored
  /// line, so a [headerTrailing] placed beside them (Home's Daily
  /// Score ring, see [headerTrailingTop]) never sits on the text.
  /// 0 by default.
  final double headerTrailingReserve;

  /// Top offset of [headerTrailing] inside the card. 1 by default
  /// (the weather corner); Home's narrow two-column card drops the
  /// Daily Score ring beside the subtitle so the title keeps the
  /// full width.
  final double headerTrailingTop;

  /// Home polish round 4 (Part C) — the scored check-in line shown
  /// on the card FACE once today's ranking is logged (Home composes
  /// it via `homeCheckInScoredLine`, the single copy swap point in
  /// home_checkin_strip.dart). Null (unscored, or a standalone card
  /// mount) renders no line.
  ///
  /// Round 5 (founder ruling, Nov 10, 2026): the line is
  /// DISPLAY-ONLY. Round 4 gave it a tap target opening the
  /// check-in amend flow; the founder ruled the "why it was good"
  /// explanation must not reopen after the ranking is logged, so
  /// the tap is removed entirely — no handler, no ripple, no
  /// button semantics. The score is just shown.
  final String? checkInScoredLine;

  /// The scored line's accessibility sentence (the merged flow's
  /// Item 7.2 semantics composition, supplied by Home alongside
  /// [checkInScoredLine]) and the latest Item 11 commit
  /// announcement, carried as a zero-size live region exactly as
  /// the sheet's CheckInSummaryCard carries it — a flare/good
  /// commit announces identically on both summary surfaces.
  final String? checkInScoredSemantics;
  final String? checkInAnnouncement;

  /// Celebration-delay fix (Nov 23, 2026) — invoked after each
  /// plan write lands, either a serialized habit write or a locally
  /// staged medication log. Home passes this so a
  /// write from THIS surface queues a Home completion evaluation
  /// immediately: before this seam, the card's writes bypassed
  /// Home's outbox listener and no other Home trigger knew the
  /// plan had changed, so the last completing tap's celebration
  /// waited for an incidental trigger (load / resume / an
  /// unrelated log commit). Null on standalone mounts — the card
  /// then behaves exactly as before.
  final VoidCallback? onPlanActionLanded;

  /// The account already resolved by the Home flow, including a null email.
  final ({String? email})? account;

  const TodaySummaryCard({
    super.key,
    this.backend,
    this.healthConnectService,
    this.planStore,
    this.summaryCache,
    this.sessionStore,
    this.account,
    this.notificationService,
    this.migraineController,
    this.showIdleMigraineControl = true,
    this.checkInBuilder,
    this.headerTrailing,
    this.margin = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    this.headerTrailingReserve = 0,
    this.headerTrailingTop = 1,
    this.checkInScoredLine,
    this.checkInScoredSemantics,
    this.checkInAnnouncement,
    this.onPlanActionLanded,
  });

  @override
  State<TodaySummaryCard> createState() => _TodaySummaryCardState();
}

class _TodaySummaryCardState extends State<TodaySummaryCard> {
  late final TodaySummaryLoader _loader;

  // Migraine timer (Juno §D): the shared controller drives the
  // block + the collapsed-header subtitle; a 30s tick (Lab cadence)
  // refreshes the elapsed text in both while an attack runs and
  // re-posts the ongoing notification with the same elapsed text.
  late final MigraineController _migraine;
  bool _ownsMigraine = false;
  Timer? _migraineTimer;

  TodaySummaryData? _data;
  int _planLoadGeneration = 0;
  bool _trendsRefreshing = false;

  /// Home redesign — the card no longer expands in place; its tap
  /// opens a modal sheet (hosted here so the sheet shares [_loader],
  /// [_actionChain], and the reconciling reload). While the sheet is
  /// open, card setStates bump [_sheetTick] (see the [setState]
  /// override) so the sheet re-reads the card's current data.
  bool _sheetOpen = false;
  bool _habitWriteRefused = false;
  bool _medicationSaveFailed = false;
  final Set<String> _medicationSaves = {};
  Timer? _medicationReload;
  List<(String, String)> _observedMedicationRows = const [];
  final ValueNotifier<int> _sheetTick = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    if (_sheetOpen && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_sheetOpen && mounted) _sheetTick.value++;
      });
    }
  }

  /// Home redesign (coordinator ruling R1) — finish-line progress:
  /// resolved = taken + skipped + completed, i.e. everything that is
  /// no longer an OPEN item. `buildTodayPlan` already excludes
  /// resolved items (skipped doses included) from `items`, so
  /// progress = (plannedCount − items.length) / plannedCount.
  /// Null when there is no honest value (no data, or nothing planned).
  double? get _progress {
    final data = _data;
    if (data == null) return null;
    final planned = data.plan.plannedCount;
    if (planned == 0) return null;
    final resolved = planned - data.plan.items.length;
    return (resolved / planned).clamp(0.0, 1.0);
  }

  /// Background write chain for plan actions (Nov 2, 2026 fix).
  /// Taps NEVER wait on this chain — the slide-away is optimistic
  /// and starts the same frame — but the writes themselves must
  /// execute sequentially in tap order: the loader allocates each
  /// new log entry's id as server-max+1 from a fresh fetch, so two
  /// concurrent writes could collide on the same id and clobber
  /// each other's entry. Each link runs one write and swallows its
  /// own errors so a failed link never wedges the chain. There is
  /// deliberately NO global acting lock: the pre-fix `_actingItemId`
  /// guard silently ate taps on every other row for the whole
  /// in-flight window, which is what broke the founder's rapid
  /// back-to-back med routine. Idempotency is per item instead: an
  /// item already in [_goneItemIds] (sliding, slid, or vanished)
  /// ignores further taps, and once tapped its row is replaced by
  /// the inert slide slot, so a same-row double-tap cannot
  /// re-fire.
  ///
  /// Nov 20, 2026 (Daily Summary race): the reconciling reload no
  /// longer runs after EVERY link. Each link's reload cost a full
  /// sync pull, so a burst of N taps paid N pulls of pure
  /// reconciliation on top of the N write fetches, and the last
  /// tap's state settled only after the sum of every cycle — the
  /// founder's "delayed logging". The reload now runs ONCE, when
  /// the chain drains (see [_queuedActions]): intermediate links
  /// skip straight to the next write, and the visible state
  /// settles promptly after the final write lands.
  Future<void> _actionChain = Future<void>.value();

  /// Links currently queued on [_actionChain] whose writes have
  /// not yet landed. Incremented at enqueue time, decremented as
  /// each link's write completes; the reconciling reload runs
  /// when the count returns to zero (chain drain), so a burst of
  /// taps pays exactly one reload no matter how many links it
  /// queued — and a lone tap still reloads exactly as before.
  int _queuedActions = 0;

  /// Slide-away exit state (see the class doc). At most one row
  /// slides out at a time; a second check-off finalizes the
  /// active slide instantly before its own slide begins.
  final Set<String> _goneItemIds = <String>{};
  String? _exitingItemId;

  /// The exiting row's data (Round 41's post-check-off reload
  /// already excludes it from the plan data) and its index in the
  /// rendered list, captured before the check-off write, so the
  /// slide slot is INSERTED at the row's position rather than
  /// substituted for a rendered row.
  TodayPlanItem? _exitingItem;
  int _exitingIndex = 0;

  /// Key of the ACTIVE exit slot. Replaced with a fresh key for
  /// every exit (see _slideOrVanish): a finalized slot's State is
  /// spent (its gone latch is set, its controller stopped), and a
  /// rapid second check-off can arrive before that slot has left
  /// the tree — reusing its key would inherit the spent State and
  /// freeze the new exit in place, unanimated, never completing.
  GlobalKey<_SlideAwayRowSlotState> _exitSlotKey =
      GlobalKey<_SlideAwayRowSlotState>();

  /// First step of a check-off (Nov 2, 2026 fix): slide the row
  /// out NOW, the same frame as the tap, or remove it instantly
  /// when reduced motion is on. The loader write has NOT landed
  /// yet — it runs in the background through [_actionChain] and
  /// the reconciling reload follows it; a failed habit
  /// write restores the row via [_restoreItem]. [index] is the
  /// row's position in the currently rendered list (plan items
  /// minus [_goneItemIds]), captured at tap time so back-to-back
  /// exits slot correctly; the item is marked gone immediately
  /// so a stale plan that still carries it never double-renders
  /// it alongside its slide slot.
  void _slideOrVanish(TodayPlanItem item, int index) {
    if (!mounted || _goneItemIds.contains(item.id)) return;
    if (animationsDisabled(context)) {
      _vanishItem(item.id);
      return;
    }
    // One exit at a time: finalize the active one instantly.
    _exitSlotKey.currentState?.finalizeNow();
    // Fresh slot State for THIS exit (see _exitSlotKey).
    _exitSlotKey = GlobalKey<_SlideAwayRowSlotState>();
    setState(() {
      _goneItemIds.add(item.id);
      _exitingItem = item;
      _exitingItemId = item.id;
      _exitingIndex = index;
    });
  }

  /// Instant removal (reduced motion): the item leaves the view
  /// now, and the last-item collapse rule applies immediately.
  void _vanishItem(String itemId) {
    _exitSlotKey.currentState?.finalizeNow();
    if (!mounted) return;
    setState(() {
      _goneItemIds.add(itemId);
      if (_exitingItemId == itemId) {
        _exitingItem = null;
        _exitingItemId = null;
      }
    });
  }

  /// Slot callback: the slide + gap-close finished.
  void _onExitGone(String itemId) {
    if (!mounted) return;
    setState(() {
      _goneItemIds.add(itemId);
      if (_exitingItemId == itemId) {
        _exitingItem = null;
        _exitingItemId = null;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _loader = TodaySummaryLoader(
      backend: widget.backend,
      hc: widget.healthConnectService,
      planStore: widget.planStore,
      cache: widget.summaryCache,
      sessionStore: widget.sessionStore,
      notificationService: widget.notificationService,
    );
    _ownsMigraine = widget.migraineController == null;
    _migraine = widget.migraineController ??
        MigraineController.production(backend: widget.backend);
    _migraine.addListener(_onMigraineChanged);
    _observedMedicationRows = _queuedMedicationRows();
    LogEntryOutbox.instance.addListener(_onMedicationQueueChanged);
    // Rich streak reminder: subscribe to the app-level Daily
    // Summary open signal (see DailySummaryOpenSignal) — a
    // notification tap asks this card, the sheet's only host,
    // to open its sheet. A request already pending at mount
    // (cold start) is honored when the first data lands below.
    DailySummaryOpenSignal.instance
        .addListener(_onDailySummaryOpenSignal);
    unawaited(_migraine.initialize());
    _syncMigraineTimer();
    // First frame: the in-memory last-known snapshot for this account
    // + day, when one exists — values render instantly, then the
    // fresh load below swaps in quietly if it differs.
    final account = widget.account;
    if (account == null) {
      unawaited(_seedStandaloneCard());
    } else {
      _data = _cachedData(account.email);
      if (_data != null) {
        // The sheet needs the mounted Navigator after the first frame.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _maybeOpenSheetFromSignal();
        });
      }
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _sheetTick.dispose();
    _migraineTimer?.cancel();
    _medicationReload?.cancel();
    LogEntryOutbox.instance.removeListener(_onMedicationQueueChanged);
    DailySummaryOpenSignal.instance
        .removeListener(_onDailySummaryOpenSignal);
    _migraine.removeListener(_onMigraineChanged);
    if (_ownsMigraine) _migraine.dispose();
    super.dispose();
  }

  void _onMigraineChanged() {
    if (!mounted) return;
    setState(() {});
    _syncMigraineTimer();
  }

  /// Rich streak reminder — the [DailySummaryOpenSignal]
  /// listener, also polled directly wherever this card's data
  /// lands (the cache seed and the plan load below), because a
  /// request raised before the card mounted or before its data
  /// arrived notifies nobody at the moment it becomes
  /// honorable. Honors a pending request only once data is
  /// present: with no data yet the request stays pending (the
  /// user has still landed on Home — the ruled degrade), and
  /// the data-landing polls below pick it up. Consuming is
  /// one-shot, and [_openSheet] itself refuses to stack a
  /// second sheet, so a request can never double-open.
  void _onDailySummaryOpenSignal() => _maybeOpenSheetFromSignal();

  void _maybeOpenSheetFromSignal() {
    if (!mounted || _data == null) return;
    if (!DailySummaryOpenSignal.instance.consumePendingRequest()) {
      return;
    }
    unawaited(_openSheet());
  }

  /// The 30s elapsed tick runs only while an attack is active.
  void _syncMigraineTimer() {
    if (_migraine.isActive) {
      _migraineTimer ??= Timer.periodic(const Duration(seconds: 30), (_) {
        if (!mounted) return;
        unawaited(_migraine.refreshNotification());
      });
    } else {
      _migraineTimer?.cancel();
      _migraineTimer = null;
    }
  }

  TodaySummaryData? _cachedData(String? email) {
    final snap = (widget.summaryCache ?? TodaySummaryCache.instance)
        .snapshot(email: email, todayStr: dateStrOf(DateTime.now()));
    if (snap == null) return null;
    return TodaySummaryData(plan: snap.plan, trends: snap.trends, fromCache: true);
  }

  Future<void> _seedStandaloneCard() async {
    try {
      final email = await (widget.sessionStore ?? SessionStore()).readEmail();
      if (!mounted || _data != null) return;
      final cached = _cachedData(email);
      if (cached == null) return;
      setState(() => _data = cached);
      _maybeOpenSheetFromSignal();
    } catch (_) {
      // Cache seeding is best-effort; the live load follows anyway.
    }
  }

  /// Two-phase load, mirroring native's independent flows: the plan
  /// (subtitle + rows) lands as soon as the sync pull resolves, then
  /// the trends phase swaps in the live Health Connect comparisons
  /// whenever they land. Neither phase blocks the other, and a
  /// failed phase leaves the other phase's values untouched.
  Future<void> _load({bool includeTrends = true}) async {
    final generation = ++_planLoadGeneration;
    bool current() => mounted && generation == _planLoadGeneration;
    var liveLanded = false;
    final live = _loader.loadPlan();
    unawaited(() async {
      try {
        final cached = await _loader.loadCachedPlan();
        if (!current() || liveLanded || cached == null) return;
        if (_data == null || _data!.fromCache || !_data!.planKnown) {
          setState(() {
            _data = TodaySummaryData(plan: cached.plan,
              trends: _data?.trends ?? cached.trends, fromCache: true);
          });
          _maybeOpenSheetFromSignal();
        }
      } catch (_) {}
    }());
    final data = await live;
    liveLanded = true;
    if (!current()) return;
    if (data.planKnown || _data?.planKnown != true) {
      setState(() {
        _data = TodaySummaryData(
          plan: data.plan,
          trends: _data?.trends ?? data.trends,
          fromCache: data.fromCache,
          pullSucceeded: data.pullSucceeded,
          planKnown: data.planKnown,
        );
      });
    }
    _maybeOpenSheetFromSignal();
    if (includeTrends) {
      final trends = await _loader.loadLiveTrends();
      if (!current()) return;
      setState(() {
        final currentData = _data;
        if (currentData != null) {
          _data = TodaySummaryData(
            plan: currentData.plan,
            trends: trends.isNotEmpty ? trends : currentData.trends,
            fromCache: currentData.fromCache,
            pullSucceeded: currentData.pullSucceeded,
            planKnown: currentData.planKnown,
          );
        }
      });
    }
  }

  Future<void> _refreshTrends() async {
    if (_trendsRefreshing) return;
    setState(() => _trendsRefreshing = true);
    final trends = await _loader.refreshTrends();
    if (!mounted) return;
    setState(() {
      _trendsRefreshing = false;
      final current = _data;
      if (current != null) {
        _data = TodaySummaryData(
          plan: current.plan,
          // Native keeps the previous items when a refresh produces
          // nothing (it marks them stale); never blank out on a blip.
          trends: trends.isNotEmpty ? trends : current.trends,
          fromCache: current.fromCache,
          pullSucceeded: current.pullSucceeded,
          planKnown: current.planKnown,
        );
      }
    });
  }

  /// The public path to this card's Daily Summary sheet, for
  /// cross-widget callers (the rich streak reminder's tap
  /// plumbing, via [DailySummaryOpenSignal]). It only ever
  /// delegates to [_openSheet] — this card remains the sheet's
  /// ONLY host, with its one loader and action chain; no caller
  /// can open a second, competing sheet through here.
  Future<void> openSheet() => _openSheet();

  /// Home redesign — the card tap opens the summary sheet, hosted
  /// BY this state so the sheet shares [_loader], the serialized
  /// [_actionChain], the optimistic exit machinery, and the
  /// reconciling reload (a second loader would risk the documented
  /// entry-id collision and would never refresh the card behind).
  Future<void> _openSheet() async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    _habitWriteRefused = false;
    // Reconcile against writes made OUTSIDE this card (Dec 10,
    // 2026 founder report): an archive on the Medications screen
    // (or a Habits-screen edit) must reach the summary. Fire the
    // same reconciling reload the action-chain drain uses; when it
    // lands, the page rebuilds off the card's setState via
    // [_sheetTick]. Cheap when nothing changed (epoch+TTL cache).
    unawaited(_load(includeTrends: false));
    // Analytics (Nov 28, 2026): the Daily Summary opens — this is
    // its ONLY open path (card tap and the notification-tap signal
    // both delegate here).
    Analytics.capture(AnalyticsEvent.dailySummaryViewed);
    Analytics.capture(AnalyticsEvent.screenViewed, properties: {
      'screen': AnalyticsScreen.summary.wireName,
    });
    try {
      // Full-screen Daily Summary (Dec 19, 2026, Tyson): the tap
      // opens a full page of everything left to do, replacing the
      // 80% bottom sheet. Pushed on the ROOT navigator so it covers
      // the nav dock. The page is still hosted BY this state (same
      // loader, action chain and optimistic exits) and rebuilds off
      // [_sheetTick] exactly as the sheet did.
      await Navigator.of(context, rootNavigator: true).push<void>(
        SlidePageRoute<void>(
          reducedMotion: animationsDisabled(context),
          builder: (pageContext) => AnimatedBuilder(
            animation: _sheetTick,
            builder: (context, _) => _sheetContent(context),
          ),
        ),
      );
    } finally {
      _sheetOpen = false;
    }
  }

  Widget _subtitle(TextStyle style) => ListenableBuilder(
    listenable: _migraine.elapsedTick,
    builder: (_, _) => Text(_subtitleText, style: style),
  );

  String get _subtitleText {
    final attack = _migraine.activeAttack;
    if (attack == null) {
      return _data?.planKnown == false
          ? 'Plan unavailable · retry' : _data?.plan.summaryText ?? 'Loading your plan…';
    }
    if (attack.guidedEndTimestamp != null) return 'Finish migraine log';
    return 'Migraine attack · ${formatElapsedDuration(_migraine.elapsedMinutes())}';
  }

  void _openHistory() {
    Navigator.of(context, rootNavigator: true).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => HistoryScreen(backend: widget.backend),
      ),
    );
  }

  /// The full-screen page (rebuilt whenever [_sheetTick] bumps, which
  /// the [setState] override schedules after every card setState
  /// while the page is open — so plan actions and the check-in swap
  /// are reflected here and the card behind stays current too).
  Widget _sheetContent(BuildContext context) {
    final data = _data;
    final now = DateTime.now();
    final visibleItems = (data?.plan.items ?? const <TodayPlanItem>[])
        .where((i) => !_goneItemIds.contains(i.id))
        .toList();
    final exiting = _exitingItem;

    // The rendered order with the exiting row's slide slot inserted
    // at its captured index (Round 41: the reload already excludes
    // it), THEN grouped by time of day, so the slot slides out of
    // the group it was tapped in.
    final ordered = <(TodayPlanItem, bool)>[];
    for (var idx = 0; idx < visibleItems.length; idx++) {
      if (exiting != null && idx == _exitingIndex) {
        ordered.add((exiting, true));
      }
      ordered.add((visibleItems[idx], false));
    }
    if (exiting != null && _exitingIndex >= visibleItems.length) {
      ordered.add((exiting, true));
    }
    final groups = <DailySummaryGroup, List<Widget>>{};
    for (final (item, isExit) in ordered) {
      final g = dailySummaryGroupOf(item, now);
      groups.putIfAbsent(g, () => []).add(
            isExit
                ? _SlideAwayRowSlot(
                    key: _exitSlotKey,
                    onGone: () => _onExitGone(_exitingItemId!),
                    child: _PlanItemRow(
                      item: item,
                      busy: true,
                      onToggle: () {},
                      onMedAction: (_) {},
                    ),
                  )
                : _PlanItemRow(
                    item: item,
                    busy: false,
                    onToggle: () => _onToggleItem(item),
                    onMedAction: (s) => _onMedAction(item, s),
                  ),
          );
    }

    // Done = resolved items plus anything checked off optimistically
    // whose reconciling reload hasn't landed yet.
    final resolved = data?.plan.resolvedItems ?? const <TodayPlanItem>[];
    final done = <TodayPlanItem>[
      ...resolved,
      for (final i in data?.plan.items ?? const <TodayPlanItem>[])
        if (_goneItemIds.contains(i.id) &&
            !_medicationSaves.contains(i.id) &&
            !resolved.any((r) => r.id == i.id))
          i,
    ];
    final open = [
      ...visibleItems,
      for (final item in data?.plan.items ?? const <TodayPlanItem>[])
        if (_medicationSaves.contains(item.id) &&
            _goneItemIds.contains(item.id)) item,
    ];
    final overdueRows = open.where((i) => i.isOverdue(now)).length;
    final nextUp = dailySummaryNextUp(open, now);

    return Scaffold(
      backgroundColor: NotelColors.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _DailySummaryTopBar(
              dateLabel: dailySummaryDateLabel(now),
              onBack: () => Navigator.of(context).maybePop(),
              onHistory: _openHistory,
            ),
            Divider(height: 1, color: NotelColors.divider),
            Expanded(
              child: ListView(
                key: const ValueKey('dailySummaryFullList'),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
                children: [
                  _DailySummaryHero(
                    planned: data?.plan.plannedCount ?? 0,
                    planKnown: data?.planKnown == true,
                    open: open,
                    done: done,
                    overdueRows: overdueRows,
                    nextUp: nextUp,
                    subtitleOverride: _migraine.isActive ? _subtitle : null,
                  ),
                  // Check-in section — hosted through Home's builder;
                  // StatefulBuilder so the section re-reads the builder
                  // when this page rebuilds after a commit.
                  if (widget.checkInBuilder != null) ...[
                    const SizedBox(height: 16),
                    StatefulBuilder(
                      builder: (context, setSheetState) =>
                          widget.checkInBuilder!(context),
                    ),
                  ],
                  const SizedBox(height: 24),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      "Today's Plan",
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                  ),
                  if (_medicationSaveFailed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          'Could not save a medication check-off. Check History before logging it again.',
                          style: TextStyle(color: NotelColors.textSecondary),
                        ),
                      ),
                    ),
                  if (_habitWriteRefused)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          HabitStrings.toggleRefusedMessage,
                          style: TextStyle(color: NotelColors.textSecondary),
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  if (data?.planKnown != true)
                    Padding(padding: const EdgeInsets.all(12), child: Row(children: [
                      Expanded(child: Text('Your plan hasn’t loaded yet. Saved tasks have not been changed.',
                          style: TextStyle(color: NotelColors.textSecondary))),
                      TextButton(onPressed: () => unawaited(_load(includeTrends: false)), child: const Text('Retry')),
                    ]))
                  else if (groups.isEmpty && _medicationSaves.isNotEmpty)
                    const Center(child: Text('Saving check-offs…'))
                  else if (groups.isEmpty)
                    _DailySummaryEmptyPlan(
                      allDone: data!.plan.plannedCount > 0,
                    )
                  else
                    for (final g in DailySummaryGroup.values)
                      if (groups[g] != null) ...[
                        _DailySummaryGroupHeader(
                          group: g,
                          count: groups[g]!.length,
                        ),
                        const SizedBox(height: 8),
                        ...groups[g]!,
                        const SizedBox(height: 16),
                      ],
                  if (done.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    _DailySummaryDoneStrip(done: done),
                  ],
                  if (widget.showIdleMigraineControl || _migraine.isActive ||
                      _migraine.lastLoggedAttack != null) ...[
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      decoration: _dailySummaryCardDecoration(),
                      child: _migraine.activeAttack?.isGuided == true
                          ? TextButton(
                              onPressed: () => openGuidedMigraineFlow(context,
                                  controller: _migraine, onOpenLoggedEntry: _openLoggedEntry),
                              child: Text(_migraine.activeAttack?.guidedEndTimestamp != null
                                  ? 'Finish migraine log' : 'Resume migraine attack'),
                            )
                          : MigraineBlock(
                              controller: _migraine,
                              onOpenLoggedEntry: _openLoggedEntry,
                              showIdleStart: widget.showIdleMigraineControl,
                            ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Row(
                      children: [
                        Icon(Icons.trending_up,
                            size: 18, color: NotelColors.textSecondary),
                        const SizedBox(width: 6),
                        Text(
                          'Trends',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: NotelColors.textPrimary,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          onPressed: _trendsRefreshing
                              ? null
                              : () => unawaited(_refreshTrends()),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          tooltip: 'Refresh Trends',
                          icon: Icon(
                            Icons.refresh,
                            size: 18,
                            color: NotelColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (data == null || data.trends.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 4),
                      child: Text(
                        'Not enough data yet',
                        style: TextStyle(
                          fontSize: 13,
                          color: NotelColors.textSecondary,
                        ),
                      ),
                    )
                  else
                    for (final trend in data.trends) _TrendRow(trend: trend),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Home redesign — the finish-line progress bar under the card's
  /// subtitle. Track = the card's divider tint family; fill =
  /// primary; the traveling marker is the Tabs logo
  /// (`assets/images/ic_tabs_note.png`, the splash/logo asset) in a
  /// 26dp circle at the fill's leading edge; the finish is the
  /// checkered flag in a 30dp circle at the right end. Changes
  /// animate over 220ms easeInOut (the allowed set); reduced
  /// motion renders the final state instantly. No data or
  /// plannedCount == 0 renders NO bar — never a fake 0.
  ///
  /// Flag legibility fix (Nov 10, 2026, founder report — the flag
  /// rendered see-through on the live build): the badge was
  /// primary at 18% alpha with the flag glyph in full primary, so
  /// the glyph's checker holes showed the 18% tint and the badge
  /// itself measured 1.25:1 against the card (sampled badge fill
  /// RGB 35,33,61 over the card). The badge became SOLID primary
  /// with the glyph in [NotelColors.onPrimary] — the measured
  /// 5.21:1 ink-on-primary — so the checker read dark squares on
  /// solid purple at full opacity in every progress state (the
  /// badge is state-independent; only the fill/marker move).
  /// Badge size (30dp) and position are unchanged.
  ///
  /// Home finish (Dec 3, 2026): the badge takes the R8 mock's
  /// finish treatment — a vertical gradient (#9A87FF → #6D57EE)
  /// with a soft purple glow, and the glyph in the mock's dark
  /// ink #14102A (5.9:1 on the gradient's light stop, 3.1:1 on
  /// the dark stop; the glyph is decorative beside the bar's own
  /// fill state). The Nov 10 legibility invariant still holds:
  /// the badge is fully opaque in every progress state, so the
  /// checker never shows the card through its holes.
  Widget _progressBar(BuildContext context) {
    final progress = _progress;
    if (progress == null) return const SizedBox.shrink();
    final disabled = animationsDisabled(context);
    return Padding(
      key: const ValueKey('todaySummaryProgressBar'),
      padding: const EdgeInsets.only(top: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return SizedBox(
            height: 30,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: progress),
              duration:
                  disabled ? Duration.zero : const Duration(milliseconds: 220),
              curve: Curves.easeInOut,
              builder: (context, t, _) {
                final fillWidth = (width * t).clamp(0.0, width);
                final markerLeft = (fillWidth - 13).clamp(0.0, width - 26);
                return Stack(
                  alignment: Alignment.centerLeft,
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      child: Container(
                        key: const ValueKey('todaySummaryProgressTrack'),
                        height: 6,
                        decoration: BoxDecoration(
                          color: NotelColors.legacyDarkDivider,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      child: Container(
                        width: fillWidth,
                        height: 6,
                        decoration: BoxDecoration(
                          color: NotelColors.primary,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    Positioned(
                      left: markerLeft,
                      child: Container(
                        key: const ValueKey('todaySummaryProgressMarker'),
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: NotelColors.surfaceHigh,
                          shape: BoxShape.circle,
                        ),
                        padding: const EdgeInsets.all(4),
                        child: Image.asset(
                          'assets/images/ic_tabs_note.png',
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      child: Container(
                        key: const ValueKey('todaySummaryProgressFinish'),
                        width: 30,
                        height: 30,
                        // Home finish (Dec 3, 2026): the R8
                        // mock's finish badge — vertical
                        // gradient + purple glow, dark glyph.
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xFF9A87FF), Color(0xFF6D57EE)],
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF7D64FF)
                                  .withValues(alpha: 0.55),
                              blurRadius: 14,
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.sports_score,
                          size: 18,
                          color: Color(0xFF14102A),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }

  /// Migraine log trio fix 1 (Juno 2026-10-27 §A condition 3):
  /// the completion line's tap opens THAT attack's entry in
  /// History. HistoryScreen's initial load invalidates the
  /// sync-pull cache first (fix 2), so the entry is present on
  /// arrival, and [HistoryScreen.focusEntryId] opens it directly.
  /// Same SlidePageRoute pattern as Quick Log's history push.
  void _openLoggedEntry(String entryId) {
    Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => HistoryScreen(
          backend: widget.backend,
          focusEntryId: entryId,
        ),
      ),
    );
  }

  /// The row's index in the CURRENTLY RENDERED list (plan items
  /// minus [_goneItemIds]) — the list the slide slot is inserted
  /// into at build time. Captured at tap time, so back-to-back
  /// exits slot correctly even while earlier rows are still
  /// sliding out.
  int _renderedIndexOf(TodayPlanItem item) {
    final visible = (_data?.plan.items ?? const <TodayPlanItem>[])
        .where((i) => !_goneItemIds.contains(i.id))
        .toList();
    final index = visible.indexOf(item);
    return index < 0 ? visible.length : index;
  }

  /// Queues one background write on the serialized
  /// [_actionChain]. The UI never waits on this: the caller has
  /// already started the slide. Errors are swallowed per link so
  /// one failure never wedges later writes. The reconciling
  /// reload runs once, when the last queued link's write has
  /// landed (chain drain — see [_queuedActions]), not after
  /// every link.
  ///
  /// The next link starts when this one calls `release` (its check-in
  /// landed), not when its History mirror, reminder projection or
  /// reload ends. Those each cost network round trips, and the last
  /// task of the day used to wait for all of them for every task
  /// before it. The loader still orders the History writes.
  void _enqueueAction(Future<void> Function(VoidCallback release) write) {
    _queuedActions++;
    _actionChain = _actionChain.then((_) {
      final landed = Completer<void>();
      void release() {
        if (!landed.isCompleted) landed.complete();
      }

      unawaited(_runAction(write, release));
      return landed.future;
    });
  }

  Future<void> _runAction(
    Future<void> Function(VoidCallback release) write,
    VoidCallback release,
  ) async {
    try {
      await write(release);
    } catch (_) {
      // A background write failure must never wedge the chain
      // or surface as a crash; the drain reload below (or the
      // next mount's load) re-reads the truth.
    } finally {
      release();
    }
    // Celebration-delay fix: the write has landed (or failed —
    // a failed write simply evaluates against unchanged
    // evidence and fires nothing). Notify the host NOW, before
    // the drain reload, so a completing write queues its Home
    // completion evaluation at the earliest honest moment.
    widget.onPlanActionLanded?.call();
    _queuedActions--;
    if (_queuedActions == 0) {
      try {
        await _load(includeTrends: false);
      } catch (_) {
        // Same contract as the write above: a failed reload
        // leaves the last honest state on screen; the next
        // mount's load re-reads the truth.
      }
    }
  }

  /// If local persistence fails, restore the row rather than leaving
  /// an optimistic check-off visible as a completed action.
  void _restoreItem(TodayPlanItem item) {
    if (!mounted) return;
    setState(() {
      _goneItemIds.remove(item.id);
      if (_exitingItemId == item.id) {
        _exitingItem = null;
        _exitingItemId = null;
      }
    });
  }

  void _onToggleItem(TodayPlanItem item) {
    // Per-item idempotency (replaces the pre-fix global acting
    // lock): a tap on an item already exiting or gone is a no-op;
    // taps on OTHER rows always register, instantly.
    if (_goneItemIds.contains(item.id) || _exitingItemId == item.id) {
      return;
    }
    if (item.kind == PlanItemKind.medication) {
      return; // Meds use the Take/Skip controls, not a toggle.
    }
    // Round 41: rendered rows are never completed, so a toggle is
    // always a check-off. Optimistic order (Nov 2, 2026 fix):
    // slide FIRST, the same frame as the tap; the write runs in
    // the background through the serialized chain, then the
    // reconciling reload. A write that returns false restores
    // the row — no slide-and-stay, no phantom completion.
    _habitWriteRefused = false;
    _slideOrVanish(item, _renderedIndexOf(item));
    _enqueueAction((release) async {
      var habitNotFound = false;
      final ok = switch (item.kind) {
        // Reminders train (Dec 1, 2026): reminder rows are never
        // produced or rendered anymore (notifications only), so
        // this arm is unreachable — it exists only to keep the
        // switch exhaustive over the stored-state kind enum.
        PlanItemKind.reminder => true,
        PlanItemKind.habit => await _loader.setHabitCompleted(
            item, true, onHabitNotFound: () => habitNotFound = true,
            onPrimaryLanded: () {
              release();
              widget.onPlanActionLanded?.call();
            }),
        PlanItemKind.medication => true, // unreachable (guard above)
      };
      if (!ok) {
        _habitWriteRefused = habitNotFound;
        _restoreItem(item);
      }
    });
  }

  List<(String, String)> _queuedMedicationRows() => [
    for (final entry in LogEntryOutbox.instance.entries)
      if (entry.body.startsWith('Took ') ||
          entry.body.startsWith('[Corrected to Skipped] Took '))
        (entry.id, entry.body),
  ];

  void _scheduleMedicationReload() {
    _medicationReload?.cancel();
    _medicationReload = Timer(const Duration(milliseconds: 120), () {
      if (mounted) unawaited(_load(includeTrends: false));
    });
  }

  void _onMedicationQueueChanged() {
    final previous = _observedMedicationRows;
    final next = _queuedMedicationRows();
    if (listEquals(previous, next)) return;
    _observedMedicationRows = next;
    // A tap can finish disk staging after the first card has unmounted.
    // The replacement card still learns about the durable result.
    _scheduleMedicationReload();
  }

  void _onMedAction(TodayPlanItem item, DoseStatus status) {
    if (_goneItemIds.contains(item.id) || _exitingItemId == item.id) return;
    final at = DateTime.now();
    final owner = widget.account?.email;
    final onLanded = widget.onPlanActionLanded;
    _medicationSaveFailed = false;
    _medicationReload?.cancel();
    _medicationSaves.add(item.id);
    _slideOrVanish(item, _renderedIndexOf(item));
    unawaited(() async {
      final ok = await _loader.stageMedicationTap(
        item, status, at: at, expectedOwner: owner,
      );
      if (!mounted) return;
      setState(() {
        _medicationSaves.remove(item.id);
        if (!ok) _medicationSaveFailed = true;
      });
      if (ok) {
        onLanded?.call();
      } else {
        _restoreItem(item);
      }
      if (_medicationSaves.isEmpty) _scheduleMedicationReload();
    }());
  }

  @override
  Widget build(BuildContext context) {
    // Home redesign — while the sheet is open, every rebuild of
    // this card (its own reloads AND Home's rebuilds above it —
    // Home settling after a check-in commit rebuilds this card
    // through the column) re-reads the sheet's hosted sections
    // one frame later. The setState-driven tick alone raced
    // Home's longer feeling-reload path (an edit-sheet delete
    // settles in Home AFTER this card's last reload), leaving
    // the sheet's check-in section stale; keying off build()
    // covers both orders because the section builder reads
    // Home's CURRENT state whenever it runs.
    if (_sheetOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_sheetOpen && mounted) _sheetTick.value++;
      });
    }
    // The card face is header + subtitle + the
    // finish-line progress bar ONLY. It never expands in place;
    // tapping it (or the chevron, a second tap target) opens the
    // summary sheet (see [_openSheet]).
    return Container(
      margin: widget.margin,
      // Home finish (Dec 3, 2026): the card face takes the
      // shared NotelGlass treatment in Dark; in Light it keeps
      // the flat surface construction below (D-1).
      decoration: NotelGlass.decoration(
        radius: 18,
        lightFallback: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: NotelColors.legacyDarkDivider, width: 1),
        ),
      ),
      child: Stack(
        children: [
          // Home finish (Dec 3, 2026): the glass rim (lit top
          // edge) as a paint overlay — first Stack child, so it
          // paints over the card's glass fill but under the
          // content (the content's 16dp padding never enters
          // the rim's top band). Null painter in Light (D-1).
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: NotelGlass.rimPainter(18),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header row: the tappable title region (48dp min
              // height, opens the sheet). The trailing widget
              // (Home's weather element) is NOT in this row — it is
              // overlaid in the card's top-right corner below, as a
              // SIBLING outside the InkWell, so its gesture wins
              // inside its own bounds. The header chevron is
              // dropped: the whole card tap opens the sheet, so it
              // was a duplicate.
              Padding(
                padding: EdgeInsets.zero,
                child: Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        onTap: () => unawaited(_openSheet()),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Row(
                                children: [
                                  // Home finish (Dec 3, 2026):
                                  // the title icon takes the
                                  // mock's accent treatment —
                                  // lavender tint (D-5: the
                                  // primaryText token, not the
                                  // mock's raw hex) + a soft
                                  // glow of the same hue.
                                  Stack(
                                    children: [
                                      ImageFiltered(
                                        imageFilter: ui.ImageFilter.blur(
                                            sigmaX: 2.2, sigmaY: 2.2),
                                        child: Icon(
                                          Icons.today,
                                          size: 20,
                                          color: NotelColors.primaryText
                                              .withValues(alpha: 0.5),
                                        ),
                                      ),
                                      Icon(
                                        Icons.today,
                                        size: 20,
                                        color: NotelColors.primaryText,
                                      ),
                                    ],
                                  ),
                                  SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      'Today Summary',
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                        color: NotelColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Padding(
                                padding: EdgeInsets.only(
                                    right: widget.headerTrailingReserve),
                                child: _subtitle(TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: NotelColors.textSecondary,
                                )),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              ),
              // Round 4 scored line (Part C): the day's recorded
              // check-in, flat on the card face under the header row.
              // Round 5: display-only — no tap target (see the field
              // doc); the line is a sibling of the header's
              // sheet-opening region and a tap here lands on nothing.
              if (widget.checkInScoredLine != null) ...[
                const SizedBox(height: 2),
                Semantics(
                  label: widget.checkInScoredSemantics,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 40),
                    child: Padding(
                    padding:
                        EdgeInsets.only(right: widget.headerTrailingReserve),
                    child: Row(
                      key: const ValueKey('todaySummaryCheckInLine'),
                      children: [
                        // Juno reconciliation Q2 (Nov 10, 2026):
                        // NO icon on the face line — a check glyph
                        // here would read as a completed plan item
                        // (Condition 3 presentation). Flat
                        // secondary text, the subtitle's own
                        // style; the Item 7.2 semantics sentence
                        // is descriptive only (round 5).
                        Flexible(
                          child: Text(
                            widget.checkInScoredLine!,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: NotelColors.textSecondary,
                            ),
                          ),
                        ),
                        // Item 11 announcement live region
                        // (zero-size, never visible), mirroring
                        // CheckInSummaryCard.
                        if (widget.checkInAnnouncement != null)
                          Semantics(
                            liveRegion: true,
                            label: widget.checkInAnnouncement,
                            child: const SizedBox.shrink(),
                          ),
                      ],
                    ),
                    ),
                  ),
                ),
              ],
              _progressBar(context),
            ],
          ),
        ),
          // Weather Corner fix (Nov 23, 2026, founder direction):
          // the trailing widget (Home's weather element) hugs the
          // card's TOP-RIGHT CORNER instead of sitting centered in
          // the header row. The Stack's origin is the card's
          // content box (inside the 1dp border), so top: 1 /
          // right: 9 puts the trailing's box 2dp below the card's
          // outer top edge and 10dp in from its outer right edge.
          // Home's weather element right-aligns its visible
          // cluster (temp text + icon) inside its 64dp box and
          // centers it vertically in its 40dp height (10dp
          // internal top inset), and the icon's own ink sits
          // ~1.7dp inside its box's right edge — so the VISIBLE
          // cluster lands ~11dp from the top edge and ~11–12dp
          // from the right edge at any temp width (pixel-measured
          // on the package's rendered captures). It stays a
          // sibling of the header InkWell — painted and
          // hit-tested above it — so its tap keeps its own
          // behavior and never opens the summary sheet. Nothing
          // else in the card moves: the padded column above is
          // laid out exactly as before.
          if (widget.headerTrailing != null)
            Positioned(
              top: widget.headerTrailingTop,
              right: 9,
              child: widget.headerTrailing!,
            ),
        ],
      ),
    );
  }
}
/// One plan row — native's per-type layout. Round 41: only OPEN
/// items ever render (completed/resolved items are excluded from
/// the plan data), so there is no dimmed/struck-through state and
/// no Undo affordance here:
/// - habit: a toggle button (unchecked circle; Round 49:
///   48dp hit area, glyph unchanged);
/// - medication: a status icon, "{dose} · {slot}" line, and the
///   Take/Skip buttons (a pending or snoozed dose).
class _PlanItemRow extends StatelessWidget {
  final TodayPlanItem item;
  final bool busy;
  final VoidCallback onToggle;
  final void Function(DoseStatus status) onMedAction;

  const _PlanItemRow({
    required this.item,
    required this.busy,
    required this.onToggle,
    required this.onMedAction,
  });

  IconData get _icon {
    if (item.kind == PlanItemKind.medication) {
      return item.status == DoseStatus.snoozed
          ? Icons.access_time
          : Icons.medication;
    }
    return Icons.check_circle_outline;
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final overdue = item.isOverdue(now);
    final isMed = item.kind == PlanItemKind.medication;
    final snoozed = isMed && item.status == DoseStatus.snoozed;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: overdue
              ? NotelColors.error.withValues(alpha: 0.55)
              : NotelColors.cardBorder,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: (snoozed ? const Color(0xFFFFA500) : NotelColors.primary)
                    .withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                _icon,
                size: 22,
                color: snoozed ? const Color(0xFFFFA500) : NotelColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: NotelColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    overdue
                        ? 'Overdue · ${dailySummaryRowDetail(item)}'
                        : dailySummaryRowDetail(item),
                    style: TextStyle(
                      fontSize: 12,
                      color: overdue
                          ? NotelColors.error
                          : NotelColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (isMed) ...[
              Tooltip(
                message: 'Skip Medication',
                excludeFromSemantics: true,
                child: TextButton(
                  onPressed:
                      busy ? null : () => onMedAction(DoseStatus.skipped),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    foregroundColor: NotelColors.textSecondary,
                  ),
                  child: Semantics(
                    label: 'Skip Medication',
                    excludeSemantics: true,
                    child: const Text(
                      'Skip',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
              Tooltip(
                message: 'Take Medication',
                excludeFromSemantics: true,
                child: SizedBox(
                  height: 48,
                  child: Center(
                    child: FilledButton(
                      onPressed:
                          busy ? null : () => onMedAction(DoseStatus.taken),
                      style: FilledButton.styleFrom(
                        backgroundColor: NotelColors.primary,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(64, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        shape: const StadiumBorder(),
                        tapTargetSize: MaterialTapTargetSize.padded,
                      ),
                      child: Semantics(
                        label: 'Take Medication',
                        excludeSemantics: true,
                        child: const Text(
                          'Take',
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ] else
              IconButton(
                onPressed: busy ? null : onToggle,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
                tooltip: 'Mark complete',
                icon: Icon(
                  Icons.radio_button_unchecked,
                  size: 30,
                  color: NotelColors.checkboxBorderIdle,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

BoxDecoration _dailySummaryCardDecoration() => BoxDecoration(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: NotelColors.cardBorder),
    );

/// Full-screen Daily Summary top bar: back, title + date, History
/// (History is where a check-off is undone — Round 41).
class _DailySummaryTopBar extends StatelessWidget {
  final String dateLabel;
  final VoidCallback onBack;
  final VoidCallback onHistory;

  const _DailySummaryTopBar({
    required this.dateLabel,
    required this.onBack,
    required this.onHistory,
  });

  Widget _circle(IconData icon, String tooltip, VoidCallback onTap) =>
      Material(
        color: NotelColors.surface,
        shape: CircleBorder(side: BorderSide(color: NotelColors.cardBorder)),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          onPressed: onTap,
          tooltip: tooltip,
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: Icon(icon, size: 22, color: NotelColors.textPrimary),
        ),
      );

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Row(
          children: [
            _circle(Icons.arrow_back, 'Back', onBack),
            Expanded(
              child: Column(
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Today Summary',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    dateLabel,
                    style: TextStyle(
                        fontSize: 13, color: NotelColors.textSecondary),
                  ),
                ],
              ),
            ),
            _circle(Icons.history, 'History', onHistory),
          ],
        ),
      );
}

/// Progress ring + "N things left" + Meds/Habits pills.
class _DailySummaryHero extends StatelessWidget {
  final bool planKnown;
  final int planned;
  final List<TodayPlanItem> open;
  final List<TodayPlanItem> done;
  final int overdueRows;
  final ({String title, String time})? nextUp;

  /// The migraine elapsed line replaces the detail while an attack
  /// runs (same rule as the card face subtitle).
  final Widget Function(TextStyle)? subtitleOverride;

  const _DailySummaryHero({
    required this.planned,
    required this.planKnown,
    required this.open,
    required this.done,
    required this.overdueRows,
    required this.nextUp,
    required this.subtitleOverride,
  });

  @override
  Widget build(BuildContext context) {
    final total = open.length + done.length;
    final left = open.length;
    final String headline;
    final String detail;
    if (!planKnown) {
      headline = 'Plan unavailable';
      detail = 'Waiting for synced tasks';
    } else if (planned == 0 && total == 0) {
      headline = 'Nothing planned';
      detail = 'No plans recorded today';
    } else if (left == 0) {
      headline = 'All done';
      detail = 'Everything planned for today is complete';
    } else {
      headline = '$left thing${left == 1 ? '' : 's'} left';
      detail = [
        if (overdueRows > 0) '$overdueRows overdue',
        if (nextUp != null) 'next: ${nextUp!.title} at ${nextUp!.time}',
      ].join(' · ');
    }
    int count(Iterable<TodayPlanItem> items, PlanItemKind kind) =>
        items.where((i) => i.kind == kind).length;
    final medsDone = count(done, PlanItemKind.medication);
    final medsTotal = medsDone + count(open, PlanItemKind.medication);
    final habitsDone = count(done, PlanItemKind.habit);
    final habitsTotal = habitsDone + count(open, PlanItemKind.habit);
    final progress = total == 0 ? 0.0 : done.length / total;
    final disabled = animationsDisabled(context);
    final detailStyle = TextStyle(fontSize: 13, color: NotelColors.textSecondary);

    return Container(
      key: const ValueKey('dailySummaryHero'),
      padding: const EdgeInsets.all(16),
      decoration: _dailySummaryCardDecoration(),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            height: 92,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: progress),
              duration:
                  disabled ? Duration.zero : const Duration(milliseconds: 220),
              curve: Curves.easeInOut,
              builder: (context, t, child) => CustomPaint(
                painter: _DailySummaryRingPainter(
                  progress: t,
                  track: NotelColors.primary.withValues(alpha: 0.18),
                  color: NotelColors.primary,
                ),
                child: child,
              ),
              child: Center(
                child: Semantics(
                  label: '${done.length} of $total done',
                  excludeSemantics: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${done.length}/$total',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: NotelColors.textPrimary,
                        ),
                      ),
                      Text(
                        'done',
                        style: TextStyle(
                            fontSize: 12, color: NotelColors.textSecondary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headline,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.textPrimary,
                  ),
                ),
                if (subtitleOverride != null || detail.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  subtitleOverride?.call(detailStyle) ?? Text(detail, style: detailStyle),
                ],
                if (medsTotal > 0 || habitsTotal > 0) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (medsTotal > 0)
                        _DailySummaryCountPill(
                            Icons.medication, 'Meds $medsDone/$medsTotal'),
                      if (habitsTotal > 0)
                        _DailySummaryCountPill(Icons.check_circle_outline,
                            'Habits $habitsDone/$habitsTotal'),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DailySummaryCountPill extends StatelessWidget {
  final IconData icon;
  final String label;
  const _DailySummaryCountPill(this.icon, this.label);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: NotelColors.surfaceHigh,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: NotelColors.primary),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: NotelColors.textPrimary,
              ),
            ),
          ],
        ),
      );
}

class _DailySummaryRingPainter extends CustomPainter {
  final double progress;
  final Color track;
  final Color color;

  _DailySummaryRingPainter({
    required this.progress,
    required this.track,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 10.0;
    final r = (Offset.zero & size).deflate(stroke / 2);
    canvas.drawArc(
      r,
      0,
      math.pi * 2,
      false,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
    if (progress <= 0) return;
    canvas.drawArc(
      r,
      -math.pi / 2,
      math.pi * 2 * progress.clamp(0.0, 1.0),
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = stroke,
    );
  }

  @override
  bool shouldRepaint(_DailySummaryRingPainter old) =>
      old.progress != progress || old.track != track || old.color != color;
}

class _DailySummaryGroupHeader extends StatelessWidget {
  final DailySummaryGroup group;
  final int count;

  const _DailySummaryGroupHeader({required this.group, required this.count});

  IconData get _icon => switch (group) {
        DailySummaryGroup.overdue => Icons.error_outline,
        DailySummaryGroup.morning => Icons.wb_twilight,
        DailySummaryGroup.afternoon => Icons.wb_sunny_outlined,
        DailySummaryGroup.evening => Icons.nights_stay_outlined,
        DailySummaryGroup.anytime => Icons.all_inclusive,
      };

  @override
  Widget build(BuildContext context) {
    final overdue = group == DailySummaryGroup.overdue;
    final hint = group.hint.isEmpty
        ? '$count item${count == 1 ? '' : 's'}'
        : group.hint;
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            Icon(_icon,
                size: 16,
                color:
                    overdue ? NotelColors.error : NotelColors.textSecondary),
            const SizedBox(width: 6),
            Text(
              group.label.toUpperCase(),
              style: TextStyle(
                fontSize: 12,
                letterSpacing: 1.1,
                fontWeight: FontWeight.w800,
                color: overdue ? NotelColors.error : NotelColors.textPrimary,
              ),
            ),
            const Spacer(),
            Text(
              hint,
              style:
                  TextStyle(fontSize: 12, color: NotelColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _DailySummaryEmptyPlan extends StatelessWidget {
  final bool allDone;
  const _DailySummaryEmptyPlan({required this.allDone});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: _dailySummaryCardDecoration(),
        child: Row(
          children: [
            Icon(
              allDone ? Icons.celebration_outlined : Icons.event_note,
              color: allDone ? NotelColors.success : NotelColors.textSecondary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                allDone
                    ? 'Nothing left. Nice work today.'
                    : 'Add habits or medications to plan your day.',
                style: TextStyle(
                  fontSize: 14,
                  color: NotelColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      );
}

/// "3 done today: Morning walk, Journal, Lisinopril" (Tyson approved
/// the named strip in the Dec 19 mock). The finished items are listed
/// by name only here, never as plan rows.
class _DailySummaryDoneStrip extends StatelessWidget {
  final List<TodayPlanItem> done;
  const _DailySummaryDoneStrip({required this.done});

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('dailySummaryDoneStrip'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: NotelColors.success.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(Icons.check_circle, size: 20, color: NotelColors.success),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '${done.length} done today: '
                '${done.map((i) => i.title).join(', ')}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: NotelColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      );
}

/// The checked-off row's exit slot: holds the row's position in
/// the list while the row slides out to the right and its height
/// collapses, so the rows below settle up smoothly. One transition
/// drives both: 300ms (the app's standard slide duration,
/// slide_page_route.dart) — the slide uses Curves.easeIn (the app's
/// exit curve for slides: "easeOut in / easeIn back") and the
/// height collapse uses Curves.easeInOut (the card's own
/// expand/collapse curve). No bounce, no spring. [finalizeNow] ends
/// it instantly (a second check-off supersedes it) — presentation
/// only: the superseded check-off's write is already queued on
/// the serialized background chain, so ending early loses nothing.
class _SlideAwayRowSlot extends StatefulWidget {
  final Widget child;
  final VoidCallback onGone;

  const _SlideAwayRowSlot({
    super.key,
    required this.child,
    required this.onGone,
  });

  @override
  State<_SlideAwayRowSlot> createState() => _SlideAwayRowSlotState();
}

class _SlideAwayRowSlotState extends State<_SlideAwayRowSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(1, 0),
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeIn));
  late final Animation<double> _size = Tween<double>(
    begin: 1,
    end: 0,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) finalizeNow();
    });
    _controller.forward();
  }

  /// Ends the slide-away immediately (superseded by a newer
  /// check-off). Idempotent.
  void finalizeNow() {
    if (_gone) return;
    _gone = true;
    _controller.stop();
    widget.onGone();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizeTransition(
      key: const Key('slide-away-slot'),
      sizeFactor: _size,
      alignment: Alignment.topCenter,
      child: ClipRect(
        child: SlideTransition(
          key: const Key('slide-away-transition'),
          position: _slide,
          child: widget.child,
        ),
      ),
    );
  }
}

/// One trend row — native renders metric name + data source on the
/// first line and the difference text beneath (the current/comparison
/// period strings exist in the data but native's card doesn't show
/// them; parity keeps it that way).
class _TrendRow extends StatelessWidget {
  final TrendComparison trend;

  const _TrendRow({required this.trend});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  trend.metricName,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.textPrimary,
                  ),
                ),
              ),
              Text(
                trend.dataSource,
                style: TextStyle(
                  fontSize: 11,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            trend.differenceText,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: NotelColors.primaryText,
            ),
          ),
        ],
      ),
    );
  }
}
