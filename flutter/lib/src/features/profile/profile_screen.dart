import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/badge_store.dart';
import '../../data/chest_service.dart';
import '../../data/medications.dart';
import '../../data/onboarding_sync_outbox.dart';
import '../../data/health_connect_service.dart';
import '../../data/settings_store.dart';
import '../../data/streak_engine.dart';
import '../../data/streak_store.dart';
import '../../data/tabs_backend.dart';
import '../../data/text_caps.dart';
import '../../data/xp_service.dart';
import '../../theme/notel_colors.dart';
import '../../widgets/user_avatar.dart';
import '../settings/account_actions.dart';
import '../settings/settings_profile.dart';
import '../settings/user_profile_panel.dart';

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
///
/// Profile consolidation (Dec 27, 2026): this screen is now the
/// ONE profile destination. The User Profile editors that used to
/// live inside Settings (avatar, nickname, health fields,
/// medications, conditions, Privacy & Deletion) are embedded
/// below as a [UserProfilePanel] in this same scroll; Settings no
/// longer carries a User Profile page, and nothing routes through
/// Settings to reach them. The panel owns the single sync pull
/// for the profile document and reports it up through
/// [UserProfilePanel.onDataChanged], so the hero's nickname and
/// avatar and the context editor below all read the SAME state
/// the editors write — no second pull, no drift.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    this.backend,
    this.settingsStore,
    this.xpService,
    this.chestService,
    this.onboardingSyncOutbox,
    this.streakStore,
    this.accountActions,
    this.healthConnectService,
    this.onLogout,
  });

  final TabsBackend? backend;
  final SettingsStore? settingsStore;
  final XpService? xpService;
  final ChestService? chestService;

  /// The settled streak state the two streak tiles read.
  final StreakStore? streakStore;

  /// The onboarding outbox a landed context push supersedes against.
  /// Injectable so a test can watch the supersession.
  final OnboardingSyncOutbox? onboardingSyncOutbox;

  /// Forwarded to the embedded [UserProfilePanel] (account
  /// deletion). Injectable so tests can drive the delete flow.
  final AccountActions? accountActions;

  /// Forwarded to the embedded [UserProfilePanel] (Auto-Fill).
  final HealthConnectService? healthConnectService;

  /// Called after a successful account deletion in the embedded
  /// panel — the app-level sign-out hand-off.
  final VoidCallback? onLogout;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final TabsBackend _backend = widget.backend ?? TabsBackend();
  late final SettingsStore _store = widget.settingsStore ?? SettingsStore();
  late final XpService _xp = widget.xpService ?? XpService.instance;

  final _contextController = TextEditingController();
  Timer? _contextDebounce;

  bool _loaded = false;
  bool _contextHidden = true;

  /// Set once the panel's first data report has seeded the
  /// context editor; later panel reports (a medication push, a
  /// nickname save) must never overwrite text the user may have
  /// edited here since.
  bool _contextSeeded = false;
  String _nickname = '';
  String? _avatarId;
  int _currentStreak = 0;
  int _bestStreak = 0;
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
    unawaited(_xp.sync());
    // The streak loads on its own, after this: a slow or missing
    // streak record must not hold the whole screen at its spinner.
    unawaited(_loadStreak());
    if (!mounted) return;
    setState(() => _contextHidden = hidden);
    // The profile document itself (nickname, avatar, context,
    // medications) arrives through the embedded panel's single
    // pull — see [_onPanelData]. This screen deliberately does
    // NOT fetch its own copy any more.
  }

  /// The embedded [UserProfilePanel]'s data report: the panel's
  /// pull is the one source for the profile document, and every
  /// landed editor change there re-reports, so the hero's
  /// nickname/avatar and the context editor's medication hint
  /// track the editors immediately.
  void _onPanelData(SettingsProfileData data) {
    if (!mounted) return;
    setState(() {
      _nickname = data.nickname;
      _avatarId = data.avatarId.isEmpty ? null : data.avatarId;
      _medicationsRaw = data.medicationsRaw;
      if (!_contextSeeded) {
        _contextSeeded = true;
        if (_contextController.text.isEmpty && data.userContext.isNotEmpty) {
          _contextController.text = data.userContext;
        }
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
    setState(() {
      _currentStreak = streakCurrent(streak, DateTime.now());
      _bestStreak = streakBest(streak);
    });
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
        animation: Listenable.merge([xp, BadgeService.instance]),
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              _hero(xp.state),
              const SizedBox(height: 12),
              _tiles(),
              const SizedBox(height: 12),
              _contextCard(),
              const SizedBox(height: 12),
              UserProfilePanel(
                key: const ValueKey('profile_user_profile_panel'),
                backend: _backend,
                settingsStore: _store,
                accountActions: widget.accountActions,
                healthConnectService: widget.healthConnectService,
                onboardingSyncOutbox: widget.onboardingSyncOutbox,
                onLogout: widget.onLogout,
                onDataChanged: _onPanelData,
              ),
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
                    // Large-text guard (profile consolidation,
                    // Dec 27, 2026): at 2x text scale on a narrow
                    // screen this line overflowed the row; it now
                    // flexes and ellipsizes like its partner.
                    Flexible(
                      child: Text(
                        XpCopy.barLine(s.xpIntoLevel, s.xpForNextLevel),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 11,
                        ),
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

  Widget _tiles() {
    final badges = BadgeService.instance.snapshot;
    return Row(
      children: [
        _tile('$_currentStreak', 'Day streak'),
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
              // Large-text guard (profile consolidation,
              // Dec 27, 2026): the title flexes (and wraps) instead
              // of overflowing the row at 2x text scale.
              Expanded(
                child: Text(
                  'Personal Context',
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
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
