part of 'home_screen.dart';

/// Drawer entries, pushed routes, event counters and the Health
/// Connect repair tap.
///
/// Split out of [_HomeScreenState] verbatim (Dec 19, 2026); state
/// fields stay on the State class, and `setState` goes through
/// [_HomeScreenState._update]. Methods used as tear-offs (listeners,
/// callbacks) stay on the State class: extension tear-offs are not
/// equal to each other, so removeListener would miss them.
extension _HomeNavigation on _HomeScreenState {
  /// The header's Bandit bar — opens the coach (Bandit), replacing
  /// the old Tools-only entry point. Membership gating stays inside
  /// [HealthCoachScreen].
  Future<void> _openCoach() async {
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: animationsDisabled(context)
            ? Duration.zero : const Duration(milliseconds: 300),
        reverseTransitionDuration: animationsDisabled(context)
            ? Duration.zero : const Duration(milliseconds: 180),
        pageBuilder: (_, _, _) => HealthCoachScreen(
          backend: _backend,
          notificationService: _checkInNotifs,
          accountEmail: widget.email,
          openInChat: true,
          billingService: widget.billingService,
          revenueCatService: widget.revenueCatService,
        ),
        transitionsBuilder: (_, animation, _, child) {
          final eased = animation.drive(CurveTween(curve: Curves.easeOutCubic));
          return FadeTransition(
            opacity: eased,
            child: SlideTransition(
              position: eased.drive(Tween(
                begin: const Offset(0, 0.025), end: Offset.zero,
              )),
              child: child,
            ),
          );
        },
      ),
    );
  }

  /// The LOGS tile — today's log history; the count refreshes on
  /// return (an entry may have been edited or deleted there).
  Future<void> _openLogHistory() async {
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => HistoryScreen(backend: _backend),
      ),
    );
    if (mounted) unawaited(_loadHealthData());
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
        _update(() => _reportMember = data.isUnlimited);
      }
      final counters =
          data.eventCounters.map(EventCounterItem.fromMap).toList();
      final active = activeEventCounters(counters);
      final cache = HomeDataCache.instance;
      final changed = cache.applyCounters(active, ownerEmail: widget.email);
      unawaited(cache.persist());
      if (!mounted) return;
      if (changed) _update(() => _counters = active);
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
      _update(() => _counters = filtered);
    } catch (_) {}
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
    final owner = widget.email?.trim().toLowerCase();
    // Capture the auth epoch at entry without delaying the Settings
    // transition. A replay cannot cross a sign-out/sign-in.
    final session = owner == null || owner.isEmpty
        ? Future<({String owner, int generation})?>.value()
        : _captureWalkthroughSession();
    final route = SlidePageRoute<SettingsResult>(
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
        allowOnboardingReplay: owner != null && owner.isNotEmpty,
      ),
    );
    final result = await Navigator.of(context).push(route);
    if (!mounted) return;
    _backend.invalidateSyncPull();
    unawaited(_loadCounters());
    if (result != SettingsResult.replayOnboardingWalkthrough) return;

    // A push result arrives before the reverse slide completes.
    // Only the fully visible, still-current Home can present a tour.
    await route.completed;
    final captured = await session;
    if (!mounted ||
        captured == null ||
        captured.owner != owner ||
        captured != await _captureWalkthroughSession() ||
        !mounted ||
        widget.email?.trim().toLowerCase() != owner ||
        ModalRoute.of(context)?.isCurrent != true ||
        _replayRoute != null) {
      return;
    }
    if (_homeScrollController.hasClients) {
      _homeScrollController.jumpTo(
        _homeScrollController.position.minScrollExtent,
      );
    }
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted ||
        captured != await _captureWalkthroughSession() ||
        !mounted ||
        widget.email?.trim().toLowerCase() != owner ||
        ModalRoute.of(context)?.isCurrent != true ||
        _replayRoute != null) {
      return;
    }
    final replay = WalkthroughReplayRoute();
    _replayRoute = replay;
    try {
      await Navigator.of(context, rootNavigator: true).push(replay);
    } finally {
      if (identical(_replayRoute, replay)) _replayRoute = null;
    }
  }

  Future<({String owner, int generation})?> _captureWalkthroughSession() async {
    try {
      return await _backend.captureCoachActionSession();
    } catch (_) {
      return null;
    }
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
        if (mounted) _update(() => _wrappedViewed = true);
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
  /// CHEST SET package (founder, Dec 22, 2026): the drawer's top
  /// row. The Profile screen owns the level, the XP bar and the
  /// Personal Context that used to sit on the Settings main page;
  /// its "Health profile" row pushes Settings straight to the
  /// User Profile page, so those editors keep one home.
  Future<void> _openProfileFromDrawer() async {
    Navigator.of(context).pop(); // close the drawer first
    await Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (routeContext) => ProfileScreen(
          backend: _backend,
          settingsStore: widget.settingsStore,
          onOpenUserProfile: () => Navigator.of(routeContext).push(
            SlidePageRoute(
              reducedMotion: animationsDisabled(routeContext),
              builder: (_) => SettingsScreen(
                email: widget.email,
                onLogout: widget.onLogout,
                backend: _backend,
                settingsStore: widget.settingsStore,
                healthConnectService: widget.healthConnectService,
                billingService: widget.billingService,
                revenueCatService: widget.revenueCatService,
                openUserProfile: true,
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    // The Personal Context edit lands through a profile push, so
    // the next Home read must not serve the stale pull.
    _backend.invalidateSyncPull();
  }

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
      _update(() {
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
    _update(() {
      _hcRepairing = true;
      _hcRepairError = null;
    });
    final result = await runHcRepairFlow(context, _healthRepo.hc);
    if (!mounted) return;
    _update(() => _hcRepairing = false);
    switch (result.outcome) {
      case HcRepairOutcome.aborted:
        break;
      case HcRepairOutcome.failed:
        debugPrint('Home HC repair failed [${result.errorCode}]');
        _update(() {
          _hcRepairError =
              result.errorMessage ?? 'Health Connect request failed.';
        });
      case HcRepairOutcome.stillWedged:
        _update(() {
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
        _update(() => _hcRepairError = null);
        if (_hcWedged) {
          _update(() => _hcRepairSecondStep = true);
        }
    }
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
      _update(() => _reportMember = member);
    } catch (_) {
      if (!mounted) return;
      _update(() => _reportMember = false);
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
}
