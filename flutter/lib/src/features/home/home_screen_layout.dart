part of 'home_screen.dart';

/// The header bar and body slots of Home's [Scaffold], split out of
/// [_HomeScreenState.build] verbatim (Dec 19, 2026).
extension _HomeLayout on _HomeScreenState {
  /// The Home header bar.
  PreferredSizeWidget _buildHomeAppBar(BuildContext context) {
    return AppBar(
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
      // Home mock redesign (Dec 18, 2026): a 64dp header (the
      // Bandit bar / check-in strip needs the extra height) over
      // a hairline, as in the mock.
      toolbarHeight: 64,
      shape: Border(
        bottom: BorderSide(color: NotelColors.legacyDarkHairline),
      ),
      flexibleSpace: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 64,
          child: Stack(
            children: [
              // Home mock redesign (Dec 18, 2026): the header's
              // center is the "Talk with Bandit…" bar between the
              // two 62dp corner slots. While the morning check-in
              // is due, the 1–5 strip takes the bar's place until
              // it is answered (founder ruling). The vitals moved
              // to the rings in the body.
              WalkthroughAnchor(
                spot: WalkthroughSpot.feeling,
                child: Padding(
                key: const ValueKey('home_header_center'),
                padding: const EdgeInsets.symmetric(horizontal: 64),
                // Answering drops the chips out of the header,
                // then the bar fades back in (HomeHeaderCenter).
                child: HomeHeaderCenter(
                  showCheckIn: _feelingVisible,
                  onSelect: _onFeelingSelect,
                  bandit: HomeBanditBar(
                    onTap: () => unawaited(_openCoach()),
                  ),
                ),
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
                        builder: (drawerContext) => WalkthroughAnchor(
                          spot: WalkthroughSpot.menu,
                          child: SizedBox(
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
                                          const SizedBox(height: 4),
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
    );
  }

  /// The Home body: check-in band, banners, Today Summary and
  /// Weekly Snapshot.
  ///
  // Home mock redesign (Dec 18, 2026, founder: "exactly the
  // mock-up"): rings → Today Summary + LOGS / BATTERY →
  // Weekly Snapshot, sized to fit one screen. The streak/gem
  // pills, event counters, grace band, Bandit's reading slot,
  // weather corner and the water surfaces leave Home (streak
  // and gems stay reachable from the drawer; water lives in
  // Tools → Water). The scroll view stays only as a fallback
  // for short screens and the transient banners.
  Widget _buildBanditHeadsUp() {
    final owner = widget.email?.trim().toLowerCase();
    final session = _headsUpCheckInSession;
    final date = historyDateStr(DateTime.now());
    final store = widget.healthHistoryStore ?? HealthHistoryStore.instance;
    final checkedIn = _checkInToday != null &&
        _todayRanking != null && !_feelingVisible &&
        energyDayLabel(_checkInToday!.timestamp) == date &&
        _grace?.activeWindow == null &&
        session != null && session.owner == owner;
    final insight = checkedIn ? banditHeadsUpInsight(
      owner: owner,
      historyOwner: store.ownerEmail,
      date: date,
      row: store.peekDay(date),
    ) : null;
    final receipt = insight == null ? null : '$owner/$date/${insight.kind}';

    Future<bool> current() async {
      if (!mounted || session == null || owner == null) return false;
      ({String owner, int generation})? active;
      try {
        active = await _backend.captureCoachActionSession();
      } catch (_) {
        return false;
      }
      return mounted && active == session &&
          _headsUpCheckInSession == session &&
          widget.email?.trim().toLowerCase() == owner &&
          store.ownerEmail == owner &&
          historyDateStr(DateTime.now()) == date &&
          _checkInToday != null && _todayRanking != null &&
          energyDayLabel(_checkInToday!.timestamp) == date &&
          _grace?.activeWindow == null && !_feelingTapInFlight &&
          !_headsUpDrawerOpen;
    }

    return BanditHeadsUp(
      insight: insight,
      receipt: receipt,
      eligible: checkedIn && !_feelingTapInFlight && !_headsUpDrawerOpen,
      claim: () async {
        if (owner == null || insight == null || !await current()) return false;
        final claimed = await _settingsStore.claimBanditHeadsUp(
          owner: owner, date: date, insightKey: insight.kind,
        );
        return claimed && await current();
      },
      onOpen: (draft) async {
        if (await current()) await _openCoach(initialDraft: draft);
      },
    );
  }

  Widget _buildHomeBody(BuildContext context) {
    final cache = HomeDataCache.instance;
    final owner = widget.email;
    final generation = cache.ringGeneration;
    final exactHealth = _healthRepo.hc.supportsExactHomeHealth;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildBanditHeadsUp(),
          const SizedBox(height: 16),
          StaggeredEntrance(
            index: 0,
            child: WalkthroughAnchor(
              spot: WalkthroughSpot.rings,
              child: HomeVitalsRings(
              key: ValueKey(widget.email?.trim().toLowerCase()),
              readTodayHealth: exactHealth
                  ? (metric, date) => _healthRepo.hc.readHomeHealthValue(
                        date,
                        totalCalories: metric == SnapshotMetric.calories,
                      )
                  : null,
              cachedRing: (metric, date) => cache.peekRing(metric, date, owner),
              saveRing: (metric, date, reading) =>
                  cache.applyRing(metric, date, owner, generation, reading),
              readTodaySpikes: exactHealth
                  ? (date) => _healthRepo.readTodayHomeSpikes(date, owner)
                  : null,
              peekTodaySpikes: exactHealth
                  ? (date) => _healthRepo.peekTodayHeartSpikes(date, owner)
                  : null,
              metrics: _ringMetrics,
              vitals: _vitals,
              totalEnergyReference: _energyReference,
              localHealthRevision: _localHealthRevision,
              onMetricChanged: _onRingMetricChanged,
              loadData: (metric) => _healthRepo.loadSnapshot(metric),
              localData: (metric) =>
                  _healthRepo.peekLocalSnapshot(metric, owner: widget.email),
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
                  horizontal: 16, vertical: 2),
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
                  horizontal: 16, vertical: 2),
              child: Material(
                color: NotelColors.surface,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  key: const ValueKey('home_wrapped_banner'),
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => unawaited(_openWrappedFromBanner()),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 16),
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
          const SizedBox(height: 16),
          StaggeredEntrance(
            index: 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: LayoutBuilder(
                builder: (context, c) {
                  const gap = 12.0;
                  final tilesWidth = (c.maxWidth - gap) * 0.45;
                  // The card sets the row's height; the two tiles
                  // split that height on the right.
                  return Stack(
                    children: [
                      Padding(
                        padding: EdgeInsets.only(right: tilesWidth + gap),
                        // At least two tiles tall, so LOGS and
                        // BATTERY always fit beside a short card.
                        child: ConstrainedBox(
                          constraints:
                              const BoxConstraints(minHeight: 142),
                          child: WalkthroughAnchor(
                            spot: WalkthroughSpot.dailyScore,
                            child: TodaySummaryCard(
                          margin: EdgeInsets.zero,
                          headerTrailingReserve: 44,
                          headerTrailingTop: 44,
                          account: (email: widget.email),
                          backend: _backend,
                          onPlanActionLanded: _onTodayPlanActionLanded,
                          notificationService: _checkInNotifs,
                          migraineController: widget.migraineController,
                          showIdleMigraineControl: widget.migraineController == null,
                          checkInBuilder: _buildCheckInSection,
                          headerTrailing: _buildDailyScoreCorner(),
                          checkInScoredLine: _checkInScoredLine,
                          checkInScoredSemantics: _checkInScoredSemantics,
                          checkInAnnouncement: _checkInAnnouncement,
                        ),
                        ),
                        ),
                      ),
                      Positioned(
                        top: 0,
                        bottom: 0,
                        right: 0,
                        width: tilesWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: WalkthroughAnchor(
                                spot: WalkthroughSpot.logs,
                                child: HomeMiniTile(
                                key: const ValueKey('home_logs_tile'),
                                icon: Icon(Icons.assignment_rounded,
                                    size: 22,
                                    color: NotelColors.primaryText),
                                tint: NotelColors.primary,
                                label: 'LOGS',
                                value: _vitals?.logCountKnown == true ? '${_vitals!.logCountToday}' : '—',
                                detail: 'Entries today',
                                semanticsLabel:
                                    _vitals?.logCountKnown == true
                                    ? 'Logs, ${_vitals!.logCountToday} entries today. Open log history'
                                    : 'Log count unavailable. Open log history',
                                onTap: () => unawaited(_openLogHistory()),
                              ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Expanded(
                              child: HomeMiniTile(
                                key: const ValueKey('home_battery_tile'),
                                icon: HomeBatteryGlyph(
                                    state: _batteryToday?.stackState),
                                tint: _batteryToday?.stackState.mode ==
                                        BatteryStackMode.active
                                    ? EnergyBatteryColors.bandColorFor(
                                        _batteryToday!.stackState
                                                .remainingPercent ??
                                            0)
                                    : NotelColors.textSecondary,
                                label: 'BATTERY',
                                detail: homeBatteryDetail(
                                    _batteryToday?.stackState),
                                semanticsLabel: 'Energy battery, '
                                    '${homeBatteryDetail(_batteryToday?.stackState)}',
                                onTap: _batteryToday == null
                                    ? null
                                    : () =>
                                        unawaited(_openEnergyBattery()),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 10),
          // The chart is already ready when cached; don't hide it behind
          // another entrance fade while the person starts scrolling.
          WeeklySnapshotCard(
            key: ValueKey(widget.email?.trim().toLowerCase()),
            localHealthRevision: _localHealthRevision,
            loadData: (metric) =>
                _healthRepo.loadHomeSnapshot(metric, owner: widget.email),
            localData: (metric) =>
                _healthRepo.peekLocalSnapshot(metric, owner: widget.email),
          ),
          // Clearance so the last content never hides behind the
          // floating nav dock (dock ≈ 56dp + 12dp + nav inset).
          const SizedBox(height: 112),
        ],
      ),
    );
  }
}
