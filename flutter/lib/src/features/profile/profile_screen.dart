import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/badge_store.dart';
import '../../data/chest_service.dart';
import '../../data/gem_service.dart';
import '../../data/medications.dart';
import '../../data/onboarding_sync_outbox.dart';
import '../../data/settings_store.dart';
import '../../data/streak_engine.dart';
import '../../data/streak_store.dart';
import '../../data/tabs_backend.dart';
import '../../data/text_caps.dart';
import '../../data/xp_service.dart';
import '../../theme/notel_colors.dart';
import '../../widgets/user_avatar.dart';
import '../home/streak_flame.dart' show StreakFreezeDayCircle;

/// The Profile screen (founder, Dec 22, 2026).
///
/// Opened from the Home side menu's top row. It is the one place
/// in the app that is about the person rather than a feature: who
/// you are, the level you are on and how it moves, and the
/// Personal Context that used to sit on the Settings main page.
///
/// Levels come from the server ([XpService]) — the client never
/// computes XP. "How you earn XP" is on the screen on purpose: a
/// level system whose rules you can't see motivates nobody, and
/// the list doubles as the things worth going and doing.
///
/// What is deliberately NOT here: a "next level unlocks" card.
/// Tyson's rule (Dec 22, 2026) is that the app never promises a
/// reward it cannot hand over, and levels unlock nothing yet.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    this.backend,
    this.settingsStore,
    this.xpService,
    this.chestService,
    this.onboardingSyncOutbox,
    this.streakStore,
    this.gemService,
    this.onOpenUserProfile,
    this.onOpenStreak,
    this.onOpenGems,
  });

  final TabsBackend? backend;
  final SettingsStore? settingsStore;
  final XpService? xpService;
  final ChestService? chestService;

  /// The settled streak state the two streak tiles read.
  final StreakStore? streakStore;

  /// The gem balance the Gems card reads. The balance is SERVER
  /// state; this screen only displays what the service holds.
  final GemService? gemService;

  /// The onboarding outbox a landed context push supersedes against.
  /// Injectable so a test can watch the supersession.
  final OnboardingSyncOutbox? onboardingSyncOutbox;

  /// Opens Settings → User Profile, which still owns the health
  /// profile, medications and conditions.
  final VoidCallback? onOpenUserProfile;

  /// Opens the Streak screen (the Streak card's tap). Null hides
  /// the card's chevron and makes it inert.
  final VoidCallback? onOpenStreak;

  /// Opens the Gem Store (the Gems card's tap).
  final VoidCallback? onOpenGems;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final TabsBackend _backend = widget.backend ?? TabsBackend();
  late final SettingsStore _store = widget.settingsStore ?? SettingsStore();
  late final XpService _xp = widget.xpService ?? XpService.instance;
  late final GemService _gems = widget.gemService ?? GemService.instance;

  final _contextController = TextEditingController();
  Timer? _contextDebounce;

  bool _loaded = false;
  bool _contextHidden = true;
  String _nickname = '';
  String? _avatarId;
  int _currentStreak = 0;
  int _bestStreak = 0;
  int _freezesReady = 0;
  int _countedDaysTotal = 0;

  /// The last seven Tabs days, oldest first, as the Streak screen
  /// and the celebration draw them: counted, freeze-covered, or
  /// open. Empty until the streak state lands.
  List<_ProfileWeekDay> _week = const [];
  String _medicationsRaw = '[]';
  String _medHintDismissedKey = '';
  String? _saveError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    // A pending edit is flushed, not dropped: the debounce must
    // never be the reason someone's context is lost.
    final pending = _contextDebounce;
    if (pending != null && pending.isActive) {
      pending.cancel();
      unawaited(_pushContext(_contextController.text));
    }
    _contextController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final hidden = await _store.getUserContextHidden();
    final body = await _backend.fetchSyncPull();
    unawaited(_xp.sync());
    // The Gems card shows the SERVER balance; a failed pull leaves
    // the card at its placeholder rather than inventing a number.
    unawaited(_gems.refreshBalance());
    // The streak loads on its own, after this: a slow or missing
    // streak record must not hold the whole screen at its spinner.
    unawaited(_loadStreak());
    if (!mounted) return;
    setState(() {
      _contextHidden = hidden;
      if (body != null) {
        // The sync pull nests the profile fields under `profile`;
        // nickname and the streak sit at the top level.
        final profile = body['profile'];
        final p = profile is Map ? profile : const <String, dynamic>{};
        final ctx = p['userContext'];
        if (ctx is String && _contextController.text.isEmpty) {
          _contextController.text = ctx;
        }
        final nick = body['nickname'];
        if (nick is String) _nickname = nick;
        final avatar = p['avatarId'];
        if (avatar is String && avatar.isNotEmpty) _avatarId = avatar;
        final meds = p['medications'];
        if (meds is String) _medicationsRaw = meds;
      }
      _loaded = true;
    });
  }

  /// The two streak tiles. Read from the settled StreakState, the
  /// same source the Streak screen reads: the sync pull's profile
  /// carries no live count, and reading it there showed 0 beside a
  /// 61-day streak (Tyson, Dec 23 2026).
  Future<void> _loadStreak() async {
    final streak = await _streakState();
    if (!mounted || streak == null) return;
    final now = DateTime.now();
    setState(() {
      _currentStreak = streakCurrent(streak, now);
      _bestStreak = streakBest(streak);
      _freezesReady = totalAvailableCover(streak, now);
      _countedDaysTotal = streak.countedDays.length;
      _week = _buildWeek(streak, now);
    });
  }

  /// The seven days ending today, in the app's own day frame
  /// ([tabsDayAnchor]), so a day that is still "yesterday" before
  /// the Tabs boundary never shows as missed here while the
  /// Streak screen still counts it.
  static List<_ProfileWeekDay> _buildWeek(StreakState s, DateTime now) {
    const labels = ['S', 'M', 'T', 'W', 'T', 'F', 'S'];
    final today = tabsDayAnchor(now);
    final todayStr = streakDayStr(today);
    return [
      for (var i = 6; i >= 0; i--)
        () {
          final day = today.subtract(Duration(days: i));
          final key = streakDayStr(day);
          return _ProfileWeekDay(
            label: labels[day.weekday % 7],
            counted: s.countedDays.contains(key),
            restored: s.restoredDays.contains(key),
            isToday: key == todayStr,
          );
        }(),
    ];
  }

  /// The settled streak state, loaded if this is the first screen
  /// to ask for it. Null when there is no record at all, in which
  /// case the tiles keep their zeros rather than invent a run.
  Future<StreakState?> _streakState() async {
    final store = widget.streakStore ?? StreakStore.instance;
    var s = store.state;
    if (s == null || !s.seeded) {
      try {
        await store.ensureLoaded();
      } catch (_) {
        return null;
      }
      s = store.state;
    }
    return (s != null && s.seeded) ? s : null;
  }

  Future<void> _pushContext(String text) async {
    final result = await _backend.postSyncProfileDetailed({
      'userContext': text,
    });
    if (result.ok) {
      _backend.invalidateSyncPull();
      // The same supersession the Settings push does: a landed
      // edit is the newest intent for this field, so a later
      // onboarding outbox flush must not resurrect what was
      // replaced or cleared.
      unawaited(
        (widget.onboardingSyncOutbox ?? OnboardingSyncOutbox.instance)
            .supersedeStagedProfileFields(const ['userContext']),
      );
    }
    if (!mounted) return;
    setState(() {
      _saveError = result.ok
          ? null
          : (result.serverError ??
                'Could not save. Check your connection and try again.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final xp = _xp;
    return Scaffold(
      backgroundColor: NotelColors.background,
      appBar: AppBar(
        backgroundColor: NotelColors.background,
        elevation: 0,
        title: const Text(
          XpCopy.screenTitle,
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            key: const ValueKey('profile_earn_help'),
            icon: const Icon(Icons.help_outline),
            tooltip: XpCopy.earnHeading,
            onPressed: _showEarnSheet,
          ),
        ],
      ),
      body: AnimatedBuilder(
        animation: Listenable.merge([xp, BadgeService.instance, _gems]),
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              _hero(xp.state),
              const SizedBox(height: 12),
              _streakAndGems(),
              const SizedBox(height: 12),
              _tiles(),
              const SizedBox(height: 12),
              _contextCard(),
              const SizedBox(height: 12),
              _moreCard(),
            ],
          );
        },
      ),
    );
  }

  // ── Hero: the avatar in its level ring ─────────────────────────
  Widget _hero(XpState s) {
    return _card(
      key: const ValueKey('profile_hero'),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            height: 92,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                SizedBox.expand(
                  child: CustomPaint(painter: _LevelRing(s.progress)),
                ),
                UserAvatar(
                  avatarId: _avatarId,
                  size: 58,
                  fallback: Icon(
                    Icons.person,
                    size: 42,
                    color: NotelColors.textSecondary,
                  ),
                ),
                Positioned(
                  bottom: -6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: NotelColors.primary,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: NotelColors.background,
                        width: 2,
                      ),
                    ),
                    child: Text(
                      XpCopy.levelLabel(s.level),
                      key: const ValueKey('profile_level_badge'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _nickname.isEmpty ? 'Your profile' : _nickname,
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    key: const ValueKey('profile_xp_bar'),
                    value: s.progress,
                    minHeight: 11,
                    backgroundColor: NotelColors.surfaceHigh,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      NotelColors.primary,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      XpCopy.barLine(s.xpIntoLevel, s.xpForNextLevel),
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                    Flexible(
                      child: Text(
                        XpCopy.toNextLine(s.xpToNextLevel, s.level + 1),
                        textAlign: TextAlign.right,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Streak + Gems: the two cards (Tyson's option C, Dec 31) ───
  /// The pair that brings the Streak screen and the Gem Store onto
  /// Profile. Both are DISPLAY ONLY: the streak comes from the
  /// settled [StreakState] (never the sync pull — it carries no
  /// live count), the balance from [GemService]'s server value, and
  /// neither card promises anything the app cannot hand over.
  /// Icons are the app's own: the streak flame glyph, the bundled gem art
  /// ([GemCopy.iconAsset]) and the blue flame freeze marker.
  Widget _streakAndGems() {
    // IntrinsicHeight, not stretch: inside a ListView a stretched
    // Row is handed an infinite height and throws.
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _streakCard()),
          const SizedBox(width: 8),
          Expanded(child: _gemsCard()),
        ],
      ),
    );
  }

  bool get _todayCounted =>
      _week.isNotEmpty && (_week.last.counted || _week.last.restored);

  Widget _streakCard() {
    return _tapCard(
      key: const ValueKey('profile_streak_card'),
      onTap: widget.onOpenStreak,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHead(
            // The app's own streak flame glyph, in StreakFlame's
            // lit colour — drawn STATIC here. The animated
            // StreakFlame flickers forever, which would spin a
            // frame ticker on a screen that is mostly text and
            // hang every pumpAndSettle that opens Profile.
            icon: Icon(
              Icons.local_fire_department,
              size: 24,
              color: _todayCounted
                  ? const Color(0xFFFF6A3D)
                  : NotelColors.textSecondary.withValues(alpha: 0.45),
            ),
            showChevron: widget.onOpenStreak != null,
          ),
          const SizedBox(height: 10),
          _cardNumber('$_currentStreak'),
          _cardLabel('Day streak'),
          const SizedBox(height: 10),
          _weekRow(),
          _cardFooter(
            _bestStreak == 1 ? 'Best 1 day' : 'Best $_bestStreak days',
          ),
        ],
      ),
    );
  }

  Widget _gemsCard() {
    final balance = _gems.balance;
    return _tapCard(
      key: const ValueKey('profile_gems_card'),
      onTap: widget.onOpenGems,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHead(
            icon: Image.asset(
              GemCopy.iconAsset,
              width: 24,
              height: 24,
              filterQuality: FilterQuality.medium,
            ),
            showChevron: widget.onOpenGems != null,
          ),
          const SizedBox(height: 10),
          _cardNumber(
            balance == null ? '—' : '$balance',
            key: const ValueKey('profile_gems_balance'),
          ),
          _cardLabel('Gems'),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              key: const ValueKey('profile_freeze_pill'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: StreakFreezeDayCircle.fillColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.local_fire_department,
                    size: 13,
                    color: StreakFreezeDayCircle.fillColor,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _freezesReady == 1
                        ? '1 freeze ready'
                        : '$_freezesReady freezes ready',
                    style: const TextStyle(
                      color: StreakFreezeDayCircle.fillColor,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
          _cardFooter('5 gems for each daily summary'),
        ],
      ),
    );
  }

  /// The last seven days, drawn the way the Streak screen and the
  /// celebration draw them: a filled circle with an orange check
  /// for a counted day, the blue flame for a freeze-covered one,
  /// an open purple ring for today while it is still open.
  Widget _weekRow() {
    if (_week.isEmpty) return const SizedBox(height: 20);
    return Row(
      key: const ValueKey('profile_streak_week'),
      children: [
        for (var i = 0; i < _week.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Expanded(child: _weekDay(_week[i])),
        ],
      ],
    );
  }

  Widget _weekDay(_ProfileWeekDay day) {
    const size = 18.0;
    if (day.restored) {
      return const Center(child: StreakFreezeDayCircle(size: size));
    }
    return Center(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: day.counted ? const Color(0xFF2A2A33) : Colors.transparent,
          border: day.isToday && !day.counted
              ? Border.all(color: NotelColors.primary, width: 1.3)
              : null,
        ),
        child: day.counted
            ? const Icon(Icons.check, size: 11, color: Color(0xFFFF6A3D))
            : null,
      ),
    );
  }

  Widget _cardHead({required Widget icon, required bool showChevron}) {
    return Row(
      children: [
        icon,
        const Spacer(),
        if (showChevron)
          Icon(Icons.chevron_right, size: 18, color: NotelColors.textSecondary),
      ],
    );
  }

  Widget _cardNumber(String value, {Key? key}) => Text(
    value,
    key: key,
    style: TextStyle(
      color: NotelColors.textPrimary,
      fontSize: 22,
      fontWeight: FontWeight.w900,
      height: 1.1,
    ),
  );

  Widget _cardLabel(String label) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Text(
      label,
      style: TextStyle(
        color: NotelColors.textSecondary,
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _cardFooter(String text) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(height: 1, color: NotelColors.surfaceHigh),
        const SizedBox(height: 8),
        Text(
          text,
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 10.5),
        ),
      ],
    ),
  );

  Widget _tapCard({Key? key, VoidCallback? onTap, required Widget child}) {
    final card = _card(
      key: key,
      padding: const EdgeInsets.all(12),
      child: child,
    );
    if (onTap == null) return card;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: card,
    );
  }

  Widget _tiles() {
    final badges = BadgeService.instance.snapshot;
    return Row(
      children: [
        // Day streak lives on the Streak card above; repeating it
        // here would say the same number twice (Tyson, Dec 31
        // 2026), so this slot counts the days behind it instead.
        _tile('$_countedDaysTotal', 'Days logged'),
        const SizedBox(width: 8),
        _tile(badges.loaded ? '${badges.earnedBadgeCount}' : '—', 'Badges'),
        const SizedBox(width: 8),
        // Not a chest count: chests present themselves the moment
        // they drop, so a number here would almost always read 0
        // and tell nobody anything (Tyson, Dec 23 2026).
        _tile('$_bestStreak', 'Best streak'),
      ],
    );
  }

  Widget _tile(String value, String label) {
    return Expanded(
      child: _card(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 10,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// How you earn XP, behind the ? on the app bar (Tyson,
  /// Dec 23 2026): it is reference, read once, so it no longer
  /// sits between the tiles and the context editor.
  void _showEarnSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NotelColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: _earnCard(),
        ),
      ),
    );
  }

  Widget _earnCard() {
    return _card(
      key: const ValueKey('profile_earn_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            XpCopy.earnHeading,
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          for (final rule in XpCopy.earnRules)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      rule.label,
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  Text(
                    XpCopy.xpAmount(rule.amount),
                    style: TextStyle(
                      color: NotelColors.primary,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ── Personal Context, moved here from the Settings main page ───
  Widget _contextCard() {
    final showEditor = !_contextHidden || _contextController.text.isEmpty;
    return _card(
      key: const ValueKey('profile_context_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Personal Context',
                style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                ),
              ),
              IconButton(
                key: const ValueKey('profile_context_hide_toggle'),
                icon: Icon(
                  _contextHidden ? Icons.visibility_off : Icons.visibility,
                  color: NotelColors.primary,
                ),
                onPressed: () async {
                  final v = !_contextHidden;
                  setState(() => _contextHidden = v);
                  await _store.setUserContextHidden(v);
                },
              ),
            ],
          ),
          Text(
            'This text is quoted word for word as background in your '
            'clinical reports and is sent to the Health Coach with '
            'every message. Your medication list is authoritative '
            'for reports, so keep any medications mentioned here in '
            'sync with that list.',
            key: const ValueKey('personal_context_caption'),
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 10),
          if (!_loaded)
            const SizedBox(height: 72)
          else if (showEditor)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('personal_context_field'),
                  controller: _contextController,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: TextCaps.personalContext,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(TextCaps.personalContext),
                  ],
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 13,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Add background info here…',
                    hintStyle: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 12,
                    ),
                    border: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(12)),
                    ),
                    counterText: '',
                  ),
                  onChanged: (text) {
                    // Same 3 s debounce as the Settings editor this
                    // replaced, so the save behaviour people are
                    // used to is unchanged.
                    _contextDebounce?.cancel();
                    _contextDebounce = Timer(
                      const Duration(seconds: 3),
                      () => unawaited(_pushContext(text)),
                    );
                  },
                ),
                CapCounter(
                  controller: _contextController,
                  cap: TextCaps.personalContext,
                ),
                _medNameHint(),
              ],
            )
          else
            GestureDetector(
              key: const ValueKey('profile_context_reveal'),
              onTap: () async {
                setState(() => _contextHidden = false);
                await _store.setUserContextHidden(false);
              },
              child: Container(
                width: double.infinity,
                height: 80,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: NotelColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      'Hidden for your privacy',
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Click eye icon or tap here to reveal',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_saveError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _saveError!,
                key: const ValueKey('profile_context_error'),
                style: TextStyle(color: NotelColors.warning, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  /// The medication-name hint, moved here with the editor. It
  /// rebuilds off the controller alone, scans the LIVE text against
  /// the medication entries the profile pull already carried, and
  /// never changes the text or the entries — it only says the two
  /// should agree, because reports take the list over this text.
  Widget _medNameHint() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _contextController,
      builder: (context, value, _) {
        final entries = parseMedicationBlob(
          TabsBackend.decodeProfileList(_medicationsRaw),
        );
        final names = medicationNamesMentionedInContext(value.text, entries);
        if (names.isEmpty) return const SizedBox.shrink();
        final signature = names.map((n) => n.toLowerCase()).join('|');
        if (signature == _medHintDismissedKey) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Container(
            key: const ValueKey('personal_context_med_hint'),
            decoration: BoxDecoration(
              color: NotelColors.surfaceHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: NotelColors.warning.withValues(alpha: 0.45),
              ),
            ),
            padding: const EdgeInsets.only(left: 10, top: 4, bottom: 4),
            child: Row(
              children: [
                Icon(
                  Icons.medication_outlined,
                  size: 18,
                  color: NotelColors.warning,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Medication names in this text: ${names.join(', ')}. '
                    'For reports, your medication list wins over this '
                    'text, so keep the two in sync.',
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontSize: 12,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('personal_context_med_hint_dismiss'),
                  icon: Icon(
                    Icons.close,
                    size: 18,
                    color: NotelColors.textSecondary,
                  ),
                  tooltip: 'Dismiss',
                  onPressed: () =>
                      setState(() => _medHintDismissedKey = signature),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The health profile, medications and conditions still live on
  /// Settings → User Profile. One row to them beats a second copy
  /// of the same editors drifting out of step with the first.
  Widget _moreCard() {
    return _card(
      padding: EdgeInsets.zero,
      child: InkWell(
        key: const ValueKey('profile_open_user_profile'),
        borderRadius: BorderRadius.circular(18),
        onTap: widget.onOpenUserProfile,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(
                Icons.favorite_border,
                size: 20,
                color: NotelColors.textSecondary,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Health profile',
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Age, height, weight, medications and conditions',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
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
  }

  Widget _card({
    required Widget child,
    Key? key,
    EdgeInsets padding = const EdgeInsets.all(16),
  }) {
    return Container(
      key: key,
      padding: padding,
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: NotelColors.divider),
      ),
      child: child,
    );
  }
}

/// The ring around the avatar: how far through the current level.
class _LevelRing extends CustomPainter {
  _LevelRing(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.shortestSide / 2) - 4;
    final track = Paint()
      ..color = NotelColors.surfaceHigh
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..isAntiAlias = true;
    canvas.drawCircle(center, radius, track);
    if (progress <= 0) return;
    final fill = Paint()
      ..color = NotelColors.primary
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -1.5707963267948966,
      6.283185307179586 * progress.clamp(0.0, 1.0),
      false,
      fill,
    );
  }

  @override
  bool shouldRepaint(_LevelRing old) => old.progress != progress;
}

/// One day in the Profile streak card's seven-day row.
class _ProfileWeekDay {
  final String label;
  final bool counted;
  final bool restored;
  final bool isToday;

  const _ProfileWeekDay({
    required this.label,
    required this.counted,
    required this.restored,
    required this.isToday,
  });
}
