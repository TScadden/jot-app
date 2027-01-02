import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/billing_service.dart';
import 'package:tabs_lab/src/data/daily_summary_open_signal.dart';
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/midnight_grace.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/location_service.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/shell/heart_sleep_mode.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_anchors.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_glass_light.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';
import 'package:tabs_lab/src/features/shell/tab_reentry.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/app_background.dart';

/// Round 9 — the post-login shell: tab state, the bottom nav dock, and
/// placeholder screens.
///
/// - Home tab → the real home screen we've been building (Today header,
///   vitals strip, summary, weekly snapshot).
/// - Tools → the tools grid (round 17, UI only — cards open blank
///   placeholders for now).
/// - Quick-log → the real Quick Log screen (round 19): details field,
///   real categories, AI suggestions, history view.
/// - Heart → the real Heart screen (round 25): native FitbitScreen
///   port (summary, today's pattern chart, spikes, spike review).
/// - Settings is NOT a dock tab anymore (settings-gear round,
///   Lab): it opens from the Home header gear as a bottom tray
///   hosting the real Settings screen (round 29's port, unchanged),
///   and stays reachable as a push from Home's counter slot and
///   from Research. The shell no longer builds a Settings tab.
/// - The dock stays visible on every tab. The active icon highlights in
///   `NotelPrimary`, matching the native dock's selected state.
/// - The dock is NOT shown on splash / welcome / login — same as native
///   (those stages never reach this shell).
///
/// Keep-alive tabs (Dec 22, 2026) — tab screens now live for the
/// life of the shell. Until this change the shell had NEVER
/// preserved per-tab state: leaving a tab disposed its State and
/// returning remounted it fresh, so every switch paid for building
/// the whole incoming screen inside the frame that handled the tap.
/// Measured on a throwaway widget-test probe (tap a dock cell, time
/// the frames), that frame cost 78-95ms on a return visit against
/// 4-7ms for a frame of the slide that follows it — the lag the
/// founder reported ("the app is lagging every time I switch tabs",
/// Dec 22). Keeping the screens alive brings it to ~9ms.
///
/// What that means for the body:
/// - Each tab that has been visited owns a permanent, keyed slot in
///   the body Stack, in DockTab order. Screens mount lazily on the
///   first visit (a cold start still builds Home alone) and are
///   never disposed afterwards, so no switch rebuilds a screen.
/// - A tab that is neither settled nor sliding sits Offstage with
///   its tickers off: not laid out, not painted, not animating.
/// - Shell rebuilds do not reach the screens. `_screenFor` hands out
///   a CACHED widget instance per tab, so a `setState` for a
///   nav-label change or a slide frame does not rebuild all four
///   screens (which, measured, made the switch worse than before the
///   change). The cache is dropped when an input a screen is built
///   from changes.
/// - Returning to a tab no longer restarts its loads for free, so
///   the shell fires a per-tab [TabReentrySignal] instead and each
///   screen re-runs its own open-time refresh behind the painted
///   cached UI. It fires once the slide has settled, so the refresh
///   never lands mid-animation.
/// - The per-tab state hacks this makes redundant (HomeDataCache /
///   QuickLogCache seeding, ToolsBrowseState's scroll snapshot,
///   QuickLogTabDraft) all stay: they still serve cold start, and
///   the caches still back the first paint.
///
/// The slide itself is unchanged in feel — the two participating
/// screens travel as a pair:
/// - Direction is pure index comparison (DockTab order IS the spec
///   order 0 Home, 1 Tools, 2 Quick Log, 3 Heart):
///   target index > current → incoming enters from the right and the
///   outgoing exits left; target < current → mirror image. Both use
///   the same eased progress, so the two screens tile exactly (their
///   offsets always sum to one full width) — one direction of travel,
///   no fade, no overlap, no ghosting (Round 22 opacity rules: both
///   screens stay fully opaque).
/// - 300ms + Curves.easeOut, matching Round 22's SlidePageRoute feel.
/// - Same-tab tap is a no-op (no transition), as before.
/// - Rapid taps never queue: a tap mid-slide leaves the stale
///   outgoing screen parked at rest (Offstage, and no longer
///   disposed), the currently-entering screen becomes the new
///   outgoing FROM ITS CAPTURED mid-slide offset (no positional
///   snap), and the new target slides in from its own slot.
/// - Reduced motion (`animationsDisabled`): instant swap, as before —
///   no controller run, no second screen on stage.
/// - The dock is untouched: `_tab` (its `selected:` source) updates in
///   the same setState that starts the slide, so the Round 19c pill
///   spring and the quick-log ring stay in sync on multi-tab jumps.
class MainShell extends StatefulWidget {
  final String? email;
  final WeatherApiClient? weatherApi;
  final TabsBackend? quickLogBackend;
  /// Optional injected backend for the actual Home entrypoint tests.
  final TabsBackend? homeBackend;

  /// Injectable for tests; defaults to the real geolocator wrapper.
  final LocationService? locationService;

  /// Injectable for tests; defaults to a real HealthConnectService.
  final HealthConnectService? healthConnectService;

  /// Round 29 — called by Settings after a completed logout or
  /// account deletion (session + caches already cleared) so the app
  /// returns to the welcome flow.
  final VoidCallback? onLogout;

  /// Injectable for tests (Round 30 nav-labels preference source).
  final SettingsStore? settingsStore;

  /// Injectable for tests (Heart/Sleep toggle, Nov 23, 2026): the
  /// persisted heart-slot mode source.
  final HeartSleepModeStore? heartSleepModeStore;

  /// The app-owned billing service (single instance), forwarded
  /// to Settings (pushed / tray routes via Home/Tools) — consumed
  /// there, never constructed or disposed by the shell or screens.
  final BillingService? billingService;

  /// The app-owned RevenueCat service (single instance, iOS),
  /// forwarded beside [billingService] along the same routes to
  /// Settings — consumed there, never constructed or disposed by
  /// the shell or screens.
  final RevenueCatService? revenueCatService;

  /// The shared app-level migraine controller (app wiring in
  /// main.dart), forwarded to Home.
  final MigraineController? migraineController;

  /// Midnight Grace (Nov 21, 2026) — injectable for tests; when
  /// null the shell creates, starts, and owns one. The controller
  /// lives at shell level (above Home) so the midnight crossing is
  /// detected wherever the user is in the app; Home consumes it.
  final MidnightGraceController? graceController;

  const MainShell(
      {super.key,
      this.email,
      this.weatherApi,
      this.quickLogBackend,
      this.homeBackend,
      this.locationService,
      this.healthConnectService,
      this.onLogout,
      this.settingsStore,
      this.heartSleepModeStore,
      this.billingService,
      this.revenueCatService,
      this.graceController,
      this.migraineController});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell>
    with SingleTickerProviderStateMixin {
  // Round 19c audit: this single field is the ONLY source of truth
  // for both the body switch below and the dock's `selected:` — they
  // cannot disagree. (The founder-reported wrong highlight lived one
  // level down, in NavDock's pill controller bounds; see nav_dock.dart.)
  DockTab _tab = DockTab.home;
  ToolsBrowseState _toolsBrowseState = ToolsBrowseState();
  late QuickLogTabDraft _quickLogDraft = QuickLogTabDraft(
    owner: widget.email?.trim().toLowerCase(),
  );

  // Heart/Sleep toggle (founder, Nov 23, 2026) — the mode of the
  // DockTab.heart slot: heart (the Heart screen) or sleep (the Sleep
  // screen, moved out of Tools). This field is the single source of
  // truth: _screenFor renders the slot's screen from it and the dock
  // renders the heart cell's glyph from it, so they cannot disagree.
  // It starts at heart (the default) and the persisted value lands
  // a frame later, exactly like the nav-labels preference above.
  HeartSleepMode _heartSleepMode = HeartSleepMode.heart;
  late final HeartSleepModeStore _heartSleepModeStore;

  // Keep-alive tabs (Dec 22, 2026) — this replaces Round 40's pair
  // of ping-ponging slide slots, which mounted only the settled tab
  // and disposed each outgoing screen as its slide finished.
  //
  // Each visited tab now owns a permanent slot in the body Stack,
  // so a switch no longer rebuilds the incoming screen from scratch
  // inside the tap frame (the measured cost of that rebuild, 78-95ms
  // per switch, was the lag the founder reported on Dec 22; it is
  // ~9ms now). `_mounted` is the set of tabs that have been visited
  // (screens mount lazily on first visit, so a cold start still
  // builds Home alone); a mounted tab that is neither the settled
  // tab nor a slide participant sits Offstage with its tickers
  // off, so it is neither laid out, painted, nor animated.
  final Set<DockTab> _mounted = {DockTab.home};

  // The tab sliding OUT of view, non-null only while `_sliding`.
  DockTab? _slideFrom;
  bool _sliding = false;

  /// Keep-alive tabs — the tab whose reentry refresh is waiting for
  /// the slide to finish (see [_fireReentry]). A retarget overwrites
  /// it, so only the tab actually landed on refreshes.
  DockTab? _pendingReentry;

  /// Keep-alive tabs — per-tab reentry signals. A tab that is
  /// entered while already mounted gets its signal fired so its
  /// screen can re-run its open-time loads behind the painted UI
  /// (what the old destroy-and-rebuild got for free).
  final Map<DockTab, TabReentrySignal> _reentry = {
    for (final tab in DockTab.values) tab: TabReentrySignal(),
  };

  // Slide geometry for the in-flight transition. The incoming screen
  // always travels `_inBegin → Offset.zero`; the outgoing travels
  // `_outBegin → _outEnd`. For a fresh switch `_outBegin` is zero; for
  // a mid-slide retarget it is the entering screen's captured offset,
  // so its motion stays continuous.
  Offset _inBegin = const Offset(1, 0);
  Offset _outBegin = Offset.zero;
  Offset _outEnd = const Offset(-1, 0);

  late final AnimationController _slideController;
  late final Animation<double> _slideCurve;

  // Round 30 — the dock's label preference, read from the same
  // device store the Settings toggle writes. Native collects the
  // DataStore flow with initial = true (MainActivity.kt:137), so the
  // first frame assumes the native default and the stored value
  // lands a frame later.
  //
  // Customize-wiring fix (Oct 2026): the refresh is LIVE, not
  // tab-switch-timed. The shell listens to the shared SettingsStore
  // (see [_screenFor] — Home receives THIS instance and forwards it
  // into every Settings surface it opens, tray included, not a
  // fresh one), and setShowNavLabels notifies after its write
  // lands, so flipping the Customize toggle while sitting in
  // Settings updates the visible dock on that same screen, in both
  // directions. The dock-tap re-read below stays as a belt-and-
  // braces reseed for writes that bypass the setter (there are
  // none in production; a Round 30 test mutates storage directly).
  bool _showNavLabels = true;

  // Nav Bar Style (Nov 24, 2026): wired EXACTLY like
  // _showNavLabels above — seeded from the shared SettingsStore,
  // refreshed live when the store notifies (setNavBarStyle
  // notifies after its write, same as setShowNavLabels), and
  // re-read on dock taps as the same belt-and-braces reseed.
  // Default SOLID for everyone (the style supersedes the
  // PR #170 liquid-glass bool; see SettingsStore.getNavBarStyle).
  NavBarStyle _navBarStyle = NavBarStyle.solid;
  late final SettingsStore _settingsStore;

  // Drawer nav fade (founder, Nov 20, 2026) — true while the Home
  // drawer is open. The dock below is an overlay sibling ABOVE the
  // tab bodies, so it paints over the drawer's scrim and would sit
  // lit on top of the dimmed screen; while this is true the dock
  // fades out and stops taking touches. Reported by HomeScreen's
  // Scaffold.onDrawerChanged through the callback wired in
  // [_screenFor]. Only Home has a drawer and the drawer is modal,
  // so this can only be true while Home is mounted; [_selectTab]
  // also clears it defensively so no stale fade can leak onto
  // another tab.
  bool _homeDrawerOpen = false;

  /// Midnight Grace — the shell's grace controller (injected or
  /// owned) and whether this shell created it (owned → disposed
  /// here; injected → the caller owns its lifecycle).
  late final MidnightGraceController _graceController;
  late final bool _ownsGraceController;

  @override
  void initState() {
    super.initState();
    _graceController = widget.graceController ?? MidnightGraceController();
    _ownsGraceController = widget.graceController == null;
    _graceController.start();
    _settingsStore = widget.settingsStore ?? SettingsStore();
    _settingsStore.addListener(_onSettingsStoreChanged);
    _heartSleepModeStore =
        widget.heartSleepModeStore ?? HeartSleepModeStore();
    _loadHeartSleepMode();
    // Analytics (Nov 28, 2026): the shell mounts on Home — the
    // first allowlisted screen visibility of the session.
    _trackTabScreen(DockTab.home);
    // Dev-only app background (Nov 19, 2026): when the background
    // controller notifies, repaint the shell so the ACTIVE tab
    // body re-reads the resolved NotelColors.background token on
    // this same frame — the change applies app-wide immediately,
    // no tab switch, no restart. Inert for non-dev users: the
    // controller only ever notifies on a dev-screen change or the
    // bootstrap load (which lands before the shell exists).
    AppBackgroundController.instance
        .addListener(_onAppBackgroundChanged);
    // Rich streak reminder: a Daily Summary open request (see
    // DailySummaryOpenSignal) shows the Home tab — the card
    // that hosts the sheet exists only there. The shell never
    // consumes the request; the card does, once it is mounted
    // with data.
    DailySummaryOpenSignal.instance
        .addListener(_onDailySummaryOpenSignal);
    // Round 40 — one controller for the paired slide; Round 22's
    // 300ms duration and easeOut curve.
    _slideController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    )..addStatusListener(_onSlideStatus);
    _slideCurve =
        CurvedAnimation(parent: _slideController, curve: Curves.easeOut);
    _refreshNavLabels();
    _refreshNavBarStyle();
  }

  @override
  void didUpdateWidget(covariant MainShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.email?.trim().toLowerCase() !=
        widget.email?.trim().toLowerCase()) {
      _toolsBrowseState = ToolsBrowseState();
      _quickLogDraft.invalidate();
      _quickLogDraft = QuickLogTabDraft(owner: widget.email?.trim().toLowerCase());
    }
    // Keep-alive tabs: the cached tab widgets were built from this
    // widget's fields, so any change to them must be rebuilt in.
    if (oldWidget != widget) _invalidateScreenCache();
  }

  @override
  void dispose() {
    _quickLogDraft.invalidate();
    // The grace controller: an owned one is disposed (cancelling
    // its crossing/tick timers and its lifecycle observation); an
    // injected one belongs to the caller.
    if (_ownsGraceController) _graceController.dispose();
    // The store is NOT disposed here: when it was injected the
    // caller owns it, and when the shell created it nothing else
    // disposes stores anywhere in this codebase — only the
    // listener registration is the shell's to undo.
    _settingsStore.removeListener(_onSettingsStoreChanged);
    DailySummaryOpenSignal.instance
        .removeListener(_onDailySummaryOpenSignal);
    AppBackgroundController.instance
        .removeListener(_onAppBackgroundChanged);
    _slideController.dispose();
    for (final signal in _reentry.values) {
      signal.dispose();
    }
    super.dispose();
  }

  /// Store-change callback (Customize-wiring fix): the write has
  /// already landed in storage, so a plain re-read is the refresh.
  void _onSettingsStoreChanged() {
    _refreshNavLabels();
    _refreshNavBarStyle();
  }

  /// Background-change callback: the token already holds the new
  /// color; a bare setState re-runs the shell build (and with it
  /// the active tab's build) so the new base background paints
  /// immediately.
  void _onAppBackgroundChanged() {
    if (mounted) setState(() {});
  }

  /// Daily Summary open-signal callback (rich streak reminder):
  /// a pending request selects the Home tab through the ordinary
  /// tab-switch path. When Home is already showing this is a
  /// no-op — the mounted card hears the same notification and
  /// opens its sheet itself. A request raised before this shell
  /// exists (cold start) is not lost: the pending flag survives
  /// and the card polls it when its data lands.
  void _onDailySummaryOpenSignal() {
    if (!mounted) return;
    if (!DailySummaryOpenSignal.instance.hasPendingRequest) return;
    if (_tab != DockTab.home) _selectTab(DockTab.home);
  }

  void _onSlideStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !_sliding) return;
    // Slide finished: the outgoing screen stays mounted (keep-alive)
    // and simply goes Offstage with its tickers off.
    setState(() {
      _slideFrom = null;
      _sliding = false;
    });
    _flushPendingReentry();
  }

  Future<void> _refreshNavLabels() async {
    final v = await _settingsStore.getShowNavLabels();
    if (mounted && v != _showNavLabels) {
      setState(() => _showNavLabels = v);
    }
  }

  Future<void> _refreshNavBarStyle() async {
    final v = await _settingsStore.getNavBarStyle();
    if (mounted && v != _navBarStyle) {
      setState(() => _navBarStyle = v);
    }
  }

  /// Heart/Sleep toggle — cold-start restore: the founder's last
  /// mode is what the heart slot (and its dock glyph) shows when
  /// they swipe out and back in.
  Future<void> _loadHeartSleepMode() async {
    final mode = await _heartSleepModeStore.loadMode();
    if (mounted && mode != _heartSleepMode) {
      setState(() {
        _heartSleepMode = mode;
        _invalidateScreenCache(DockTab.heart);
      });
    }
  }

  /// Heart/Sleep toggle — a tap on either screen's switch button.
  /// The mode flips in this setState (screen + dock glyph together)
  /// and the write lands behind it; a failed write never breaks
  /// the switch (the store swallows it).
  void _setHeartSleepMode(HeartSleepMode mode) {
    if (mode == _heartSleepMode) return;
    setState(() {
      _heartSleepMode = mode;
      _invalidateScreenCache(DockTab.heart);
    });
    unawaited(_heartSleepModeStore.saveMode(mode));
  }

  /// Drawer nav fade: Home's drawer reported a state change. A
  /// plain rebuild flips the dock's fade target and its
  /// IgnorePointer gate together (see the dock mount in [build]).
  void _onHomeDrawerOpenChanged(bool open) {
    if (!mounted || open == _homeDrawerOpen) return;
    setState(() => _homeDrawerOpen = open);
  }

  /// Round 40 — a dock tap. Same-tab is a no-op; reduced motion swaps
  /// instantly; otherwise the paired directional slide starts (or
  /// retargets, if one is already in flight — nothing ever queues).
  /// Analytics (Nov 28, 2026): an allowlisted tab screen becomes
  /// visible. The heart slot (Heart / Sleep screens) is NOT in the
  /// screen enum — its name would disclose health content — so it
  /// gets no screen_viewed event, per the allowlist's own rule.
  void _trackTabScreen(DockTab tab) {
    final screen = switch (tab) {
      DockTab.home => AnalyticsScreen.home,
      DockTab.quickLog => AnalyticsScreen.log,
      DockTab.tools => AnalyticsScreen.tools,
      DockTab.heart => null,
    };
    if (screen == null) return;
    Analytics.capture(AnalyticsEvent.screenViewed, properties: {
      'screen': screen.wireName,
    });
  }

  void _selectTab(DockTab tab) {
    if (tab == _tab) return; // Tapping the active tab: no transition.
    _trackTabScreen(tab);
    // Drawer nav fade: leaving Home always restores the dock. The
    // modal drawer makes this unreachable in practice (its scrim
    // blocks dock taps), but a stale true here would strand the
    // dock invisible on the next tab. Both paths below setState,
    // so this plain mutation rides along.
    _homeDrawerOpen = false;
    // Keep-alive tabs: a tab already mounted is being shown again,
    // so its screen refreshes behind the painted UI. Fired after
    // the frame so the switch itself stays cheap, and never on a
    // first visit (initState has just run the same loads).
    final reentered = _mounted.contains(tab);
    // Keep-alive tabs: disposing the outgoing screen used to drop
    // its focus for free, taking the keyboard down with it. The
    // screen now survives the switch, so a focused field (Tools'
    // search, Quick Log's note) would hold the keyboard up over
    // the tab being entered and raise it again on return. Dropping
    // focus here restores the old behaviour exactly; the field's
    // text is untouched, so the restore assertions still hold.
    FocusManager.instance.primaryFocus?.unfocus();
    if (animationsDisabled(context)) {
      // Instant swap, as before Round 40 — the screens stay mounted
      // either way, so this is just the settled tab changing.
      _slideController.stop();
      setState(() {
        _mounted.add(tab);
        _slideFrom = null;
        _sliding = false;
        _tab = tab;
      });
      _fireReentry(tab, reentered);
      return;
    }
    // Direction: purely by tab index (DockTab declaration order is
    // the spec order). Right jump → travel leftwards: incoming starts
    // at +1 width, outgoing ends at −1 width. Left jump mirrors.
    final dir = tab.index > _tab.index ? 1.0 : -1.0;
    // If a slide is in flight, the screen currently entering (the
    // settled-to-be `_tab`) becomes the new outgoing — from its
    // CURRENT offset, captured through the same eased curve, so it
    // never snaps.
    final fromTab = _tab;
    final eased = _sliding ? _slideCurve.value : 0.0;
    final currentOffset =
        _sliding ? Offset.lerp(_inBegin, Offset.zero, eased)! : Offset.zero;
    // Bounce-back: the target IS the screen currently sliding out.
    // It re-enters from its captured mid-exit offset — which is
    // always on the correct entry side, since a bounce-back
    // reverses the travel direction — instead of snapping to a
    // full width out and starting over.
    final returning = _sliding && _slideFrom == tab;
    final inBegin = returning
        ? Offset.lerp(_outBegin, _outEnd, eased)!
        : Offset(dir, 0);
    setState(() {
      _outBegin = currentOffset;
      _outEnd = Offset(-dir, 0);
      _inBegin = inBegin;
      // Keep-alive tabs: a retarget leaves any third screen that was
      // mid-slide mounted and Offstage at rest, instead of disposing
      // it — only the two participants move.
      _slideFrom = fromTab;
      _mounted.add(tab);
      _sliding = true;
      _tab = tab;
    });
    _slideController.forward(from: 0);
    _fireReentry(tab, reentered);
  }

  /// Keep-alive tabs — fire the entered tab's reentry signal, so its
  /// screen re-runs its open-time loads. [wasMounted] is false on a
  /// tab's first visit, where the screen's own `initState` runs the
  /// same loads instead.
  ///
  /// The refresh waits for the slide to finish: its `setState`s land
  /// in whatever frame their data arrives in, and fired at tap time
  /// they land mid-slide, which cost a measured 44-62ms frame right
  /// in the middle of the 300ms animation. Deferred, the slide runs
  /// clean and the refresh starts on a settled screen.
  void _fireReentry(DockTab tab, bool wasMounted) {
    if (!wasMounted) {
      _pendingReentry = null;
      return;
    }
    _pendingReentry = tab;
    if (!_sliding) _flushPendingReentry();
  }

  /// Fires the deferred reentry refresh, if the tab it was raised
  /// for is still the one on screen.
  void _flushPendingReentry() {
    final tab = _pendingReentry;
    if (tab == null) return;
    _pendingReentry = null;
    if (!mounted || _tab != tab) return;
    _reentry[tab]!.notifyReentered();
  }

  /// Keep-alive tabs — the live widget instance for each mounted
  /// tab. Reusing the SAME widget object across shell builds is what
  /// stops a shell `setState` (a nav-label change, a background
  /// repaint, every frame of a slide) from rebuilding all four tab
  /// screens: an element whose new widget is identical to its old
  /// one short-circuits the rebuild. The cache is dropped whenever
  /// an input a screen is constructed from changes — see
  /// [_invalidateScreenCache].
  final Map<DockTab, Widget> _screenCache = {};

  /// Drops cached tab widgets so the next build reconstructs them
  /// with current inputs. Screen State is untouched (same type, same
  /// key, same position), so this is a rebuild, never a remount.
  void _invalidateScreenCache([DockTab? tab]) {
    if (tab == null) {
      _screenCache.clear();
    } else {
      _screenCache.remove(tab);
    }
  }

  Widget _screenFor(DockTab tab) =>
      _screenCache[tab] ??= _buildScreenFor(tab);

  Widget _buildScreenFor(DockTab tab) {
    return switch (tab) {
      DockTab.home => HomeScreen(
          key: const ValueKey('home_screen'),
          email: widget.email,
          weatherApi: widget.weatherApi,
          locationService: widget.locationService,
          healthConnectService: widget.healthConnectService,
          tabsBackend: widget.homeBackend,
          // Drawer nav fade (founder, Nov 20, 2026): Home reports
          // its drawer's open/close so the dock can fade.
          onDrawerOpenChanged: _onHomeDrawerOpenChanged,
          // The shell's shared instance: Home forwards it into
          // every Settings surface it opens (the Event Counters
          // push and the header-gear settings tray), so a
          // Customize change made there notifies this shell too.
          settingsStore: _settingsStore,
          billingService: widget.billingService,
          revenueCatService: widget.revenueCatService,
          graceController: _graceController,
          migraineController: widget.migraineController,
          // Round 34 — so a logout started in the Settings screen
          // pushed from Home's counter slot exits the shell too.
          onLogout: widget.onLogout,
          reentry: _reentry[DockTab.home],
        ),
      DockTab.tools => KeyedSubtree(
          key: ObjectKey(_toolsBrowseState),
          child: ToolsScreen(
            key: const ValueKey('tools_screen'),
            browseState: _toolsBrowseState,
            clinicalRecordsOwner: widget.email,
            billingService: widget.billingService,
            migraineController: widget.migraineController,
            revenueCatService: widget.revenueCatService,
            reentry: _reentry[DockTab.tools],
          ),
        ),
      DockTab.quickLog => KeyedSubtree(
          key: ObjectKey(_quickLogDraft),
          child: QuickLogScreen(
            key: const ValueKey('quicklog_screen'),
            tabDraft: _quickLogDraft,
            backend: widget.quickLogBackend,
            weatherApi: widget.weatherApi,
            reentry: _reentry[DockTab.quickLog],
          ),
        ),
      // Heart/Sleep toggle (founder, Nov 23, 2026): the heart slot
      // hosts Heart or Sleep by mode. Each screen gets the switch
      // callback for its own toggle button; Sleep is hosted (no
      // back button — there is nothing to pop to in the shell).
      DockTab.heart => _heartSleepMode == HeartSleepMode.sleep
          ? SleepScreen(
              key: const ValueKey('sleep_screen'),
              healthConnect: widget.healthConnectService,
              reentry: _reentry[DockTab.heart],
              onShowHeart: () =>
                  _setHeartSleepMode(HeartSleepMode.heart),
            )
          : HeartScreen(
              key: const ValueKey('heart_screen'),
              email: widget.email,
              healthConnectService: widget.healthConnectService,
              reentry: _reentry[DockTab.heart],
              onShowSleep: () =>
                  _setHeartSleepMode(HeartSleepMode.sleep),
            ),
    };
  }

  Animation<Offset> _positionFor(DockTab tab) {
    if (!_sliding) return const AlwaysStoppedAnimation<Offset>(Offset.zero);
    if (tab == _tab) {
      return Tween<Offset>(begin: _inBegin, end: Offset.zero)
          .animate(_slideCurve);
    }
    if (tab == _slideFrom) {
      return Tween<Offset>(begin: _outBegin, end: _outEnd).animate(_slideCurve);
    }
    // A tab left over from a retarget: parked at rest, Offstage.
    return const AlwaysStoppedAnimation<Offset>(Offset.zero);
  }

  /// Keep-alive tabs — one permanent slot per visited tab. The slot's
  /// key never changes and its position in the body Stack is fixed
  /// (DockTab declaration order), so a screen keeps its element (and
  /// State) for the life of the shell: entering a tab is a repaint,
  /// not a rebuild.
  ///
  /// Only the settled tab and, during a slide, the outgoing tab are
  /// on stage. Everything else is Offstage (not laid out, not
  /// painted) with [TickerMode] off, so a backgrounded screen's
  /// animations neither run nor schedule frames.
  Widget _tabSlot(DockTab tab) {
    final onStage = tab == _tab || (_sliding && tab == _slideFrom);
    return Offstage(
      key: ValueKey('tab_slot_${tab.name}'),
      offstage: !onStage,
      child: TickerMode(
        enabled: onStage,
        child: SlideTransition(
          position: _positionFor(tab),
          // One ScaffoldMessenger per tab. A messenger shows a
          // SnackBar in EVERY Scaffold registered with it, and each
          // tab screen has its own Scaffold — which was harmless
          // while only the settled tab was mounted, but with the
          // screens kept alive one `showSnackBar` reached all four
          // at once (duplicate SnackBar Hero tags, a thrown
          // assertion, and three invisible copies). Scoping the
          // messenger to the slot keeps a tab's snackbars in that
          // tab, exactly as disposing the screen used to. Pushed
          // routes sit above the shell and keep using the app's own
          // messenger, so this does not reach them, and the floating
          // inset theme above still applies.
          child: ScaffoldMessenger(child: _screenFor(tab)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ambient = Theme.of(context);
    final body = Stack(
      children: [
        // Snackbar clearance: the dock below is an overlay SIBLING
        // of the tab bodies, not any tab Scaffold's
        // bottomNavigationBar, so a Scaffold knows nothing about
        // it — and a fixed (M3 default) SnackBar anchors to its own
        // Scaffold's bottom edge, where the opaque dock pill paints
        // over its lower half. Scoping a FLOATING snackbar theme
        // around the body slot only (never the dock) parks the
        // visible card above the pill instead: a floating bar sits
        // at its base (the Scaffold's bottom, capped at the
        // viewPadding line the dock also resolves against) minus
        // the theme's insetPadding.bottom, which is derived from
        // the shared dock geometry in nav_dock.dart (Phase 2
        // replica: 62dp height in all states + the
        // max(27, viewPadding + 4) float rule), so the inset
        // tracks the dock exactly in every state.
        // Left/right stay 0, so the bar keeps its full-width look;
        // colors / shape / text style / duration come untouched
        // from the ambient theme. Screens outside the shell
        // (welcome / login, pushed routes) are not under this
        // Theme, so they get no phantom gap. Do not "simplify"
        // this wrapper away — the defect returns with it.
        Theme(
          data: ambient.copyWith(
            snackBarTheme: ambient.snackBarTheme.copyWith(
              behavior: SnackBarBehavior.floating,
              insetPadding: EdgeInsets.fromLTRB(
                0,
                5,
                0,
                // Per-style inset (Nav Bar Style package): the
                // glass dock's geometry when a Liquid Glass style
                // is active — dark OR light (Nav Bar Style Fixes
                // package: the light glass is the same NavDock
                // geometry family, 62dp + the glass float rule) —
                // the Solid dock's (58dp + its own float rule)
                // when Solid is.
                _navBarStyle == NavBarStyle.solid
                    ? navDockSolidSnackBarBottomInset(
                        viewPaddingBottom:
                            MediaQuery.viewPaddingOf(context).bottom,
                      )
                    : navDockSnackBarBottomInset(
                        showLabels: _showNavLabels,
                        viewPaddingBottom:
                            MediaQuery.viewPaddingOf(context).bottom,
                      ),
              ),
            ),
          ),
          // Tab body. This inner Stack is the slot wrappers' parent in
          // EVERY state (rest and sliding alike) — if the wrappers'
          // parent changed between states, their screens would remount
          // at each transition boundary. Keep-alive tabs (Dec 22,
          // 2026): every visited tab keeps a slot here for the life
          // of the shell, in a fixed order, so no switch ever
          // rebuilds a screen. The two sliding screens tile exactly
          // (their offsets always sum to one full width) and are
          // fully opaque, so their relative paint order — now fixed
          // by tab index rather than by travel direction — is not
          // observable.
          child: Stack(
            children: [
              for (final tab in DockTab.values)
                if (_mounted.contains(tab)) _tabSlot(tab),
            ],
          ),
        ),
        // Dock floats above every tab.
        //
        // Drawer nav fade (founder, Nov 20, 2026): while the Home
        // drawer is open, the dock fades out over 200ms (the app's
        // easeOut family; the drawer's own slide is 250ms) and is
        // removed from the hit path — it paints ABOVE the drawer
        // scrim in this Stack, so left alone it would stay lit over
        // the dimmed screen and swallow the scrim taps that close
        // the drawer along the bottom edge. IgnorePointer flips
        // with the same state change that starts the fade, so the
        // dock is inert for the whole fade-out and live again the
        // moment the drawer starts closing. The Positioned slot is
        // unchanged, so nothing shifts layout in either state.
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            key: const ValueKey('nav_dock_drawer_ignore_pointer'),
            ignoring: _homeDrawerOpen,
            child: AnimatedOpacity(
              key: const ValueKey('nav_dock_drawer_fade'),
              opacity: _homeDrawerOpen ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              // Nav Bar Style: Solid mounts the new NavDockSolid;
              // Dark Liquid Glass mounts the shipped PR #170
              // NavDock with liquidGlass: true (always true on
              // this path — nav_dock.dart itself is untouched);
              // Light Liquid Glass mounts NavDockLightGlass,
              // which builds the same NavDock on its legacy
              // (liquidGlass: false) path — the pre-#170 milky
              // glass by construction. The onSelect reseed is
              // shared by all three docks.
              child: switch (_navBarStyle) {
                NavBarStyle.liquidGlass => NavDock(
                    pillKey: WalkthroughAnchors.keyFor(WalkthroughSpot.dock),
                    selected: _tab,
                    showLabels: _showNavLabels,
                    liquidGlass: true,
                    heartSleepMode: _heartSleepMode,
                    onSelect: (tab) {
                      _selectTab(tab);
                      _refreshNavLabels();
                      _refreshNavBarStyle();
                    },
                  ),
                NavBarStyle.liquidGlassLight => NavDockLightGlass(
                    pillKey: WalkthroughAnchors.keyFor(WalkthroughSpot.dock),
                    selected: _tab,
                    showLabels: _showNavLabels,
                    heartSleepMode: _heartSleepMode,
                    onSelect: (tab) {
                      _selectTab(tab);
                      _refreshNavLabels();
                      _refreshNavBarStyle();
                    },
                  ),
                NavBarStyle.solid => NavDockSolid(
                    pillKey: WalkthroughAnchors.keyFor(WalkthroughSpot.dock),
                    selected: _tab,
                    showLabels: _showNavLabels,
                    heartSleepMode: _heartSleepMode,
                    onSelect: (tab) {
                      _selectTab(tab);
                      _refreshNavLabels();
                      _refreshNavBarStyle();
                    },
                  ),
              },
            ),
          ),
        ),
      ],
    );
    // A dock tab is state, not a pushed Navigator route. At the
    // shell root, Android back (including the edge gesture) returns
    // every secondary tab to Home using the ordinary tab switch.
    // At Home, keep the Navigator's normal back behavior. A pushed
    // detail route or modal handles its own back before this scope.
    return PopScope<Object?>(
      canPop: _tab == DockTab.home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _tab != DockTab.home) {
          _selectTab(DockTab.home);
        }
      },
      child: body,
    );
  }
}
