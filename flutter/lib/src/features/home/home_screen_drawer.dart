part of 'home_screen.dart';

/// Home's drawer slot, split out of [_HomeScreenState.build]
/// verbatim (Dec 19, 2026).
extension _HomeDrawer on _HomeScreenState {
  /// The Home drawer.
  ///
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
  // Medications. CHEST SET package (founder, Dec 22, 2026): a
  // Profile row is inserted FIRST, above AI Advocate, in the same
  // plain-row style — it opens the Profile screen (level, XP,
  // Personal Context).
  Widget _buildHomeDrawer(BuildContext context) {
    return Drawer(
      backgroundColor: NotelColors.surface,
      width: 300,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The rows scroll: with Profile added the stack is taller
            // than a short screen, and the report stays pinned below.
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // CHEST SET package (founder, Dec 22, 2026): Profile is
                    // the TOP row, above AI Advocate. It is the one entry
                    // here that is about the person rather than a feature,
                    // and it carries the level, so the level is visible
                    // every time the menu opens.
                    InkWell(
                      key: const ValueKey('home_drawer_profile'),
                      onTap: () => unawaited(_openProfileFromDrawer()),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.account_circle_outlined,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
                            SizedBox(width: 16),
                            Expanded(
                              child: Text(
                                'Profile',
                                style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontWeight: FontWeight.w500,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      key: const ValueKey('home_drawer_ai_advocate'),
                      onTap: () => unawaited(_openAiAdvocate()),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.auto_awesome,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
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
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      key: const ValueKey('home_drawer_event_counters'),
                      onTap: () => unawaited(_openEventCountersFromDrawer()),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.timer,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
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
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      key: const ValueKey('home_drawer_community'),
                      onTap: () => unawaited(_openCommunityFromDrawer()),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.people,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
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
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      key: const ValueKey('home_drawer_wrapped'),
                      onTap: () => unawaited(_openWrappedFromDrawer()),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.celebration,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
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
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Home mock redesign (Dec 18, 2026): the streak and gem
                    // pills left Home's face; their screens stay one tap
                    // away here.
                    InkWell(
                      key: const ValueKey('home_drawer_streak'),
                      onTap: () {
                        Navigator.of(context).pop(); // close the drawer first
                        unawaited(_openStreakScreen());
                      },
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.local_fire_department,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
                            SizedBox(width: 16),
                            Expanded(
                              child: Text(
                                'Streak',
                                style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontWeight: FontWeight.w500,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      key: const ValueKey('home_drawer_gems'),
                      onTap: () {
                        Navigator.of(context).pop(); // close the drawer first
                        unawaited(_openGemStore());
                      },
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.diamond_outlined,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
                            SizedBox(width: 16),
                            Expanded(
                              child: Text(
                                'Gems',
                                style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontWeight: FontWeight.w500,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      key: const ValueKey('home_drawer_medications'),
                      onTap: () => unawaited(_openMedicationsFromDrawer()),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.medication,
                              color: NotelColors.textSecondary,
                              size: 22,
                            ),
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
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: NotelColors.textSecondary,
                            ),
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
                                  snap.earnedBadgeCount,
                                )
                              : BadgeStrings.drawerLabel,
                          child: InkWell(
                            key: const ValueKey('home_drawer_badges'),
                            onTap: () => unawaited(_openBadgesFromDrawer()),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 16,
                              ),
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
                                  Icon(
                                    Icons.chevron_right,
                                    size: 20,
                                    color: NotelColors.textSecondary,
                                  ),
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
                  ],
                ),
              ),
            ),
            Opacity(
              opacity: _reportMember == true ? 1.0 : 0.45,
              child: InkWell(
                key: const ValueKey('home_drawer_generate_weekly_report'),
                onTap: () => unawaited(_openGenerateReportFromDrawer()),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  child: Row(
                    children: [
                      Icon(
                        Icons.description_outlined,
                        color: NotelColors.textSecondary,
                        size: 22,
                      ),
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
                      Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: NotelColors.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
