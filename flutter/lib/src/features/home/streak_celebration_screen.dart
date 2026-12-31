import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/features/home/streak_flame.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart'
    show kGemCountColor;
import 'package:tabs_lab/src/features/home/streak_share_card.dart';
import 'package:tabs_lab/src/theme/lab_black_colors.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

/// The display state one celebration renders from — a plain value,
/// built by the caller from a real [StreakCompletionResult] (the
/// completion path) or IN MEMORY by the Developer Terminal SIM
/// (which constructs the same shape without touching any store).
class StreakCelebrationData {
  /// The settled NEW streak count.
  final int count;

  /// The count as it stood BEFORE this completion — the ignition
  /// roll goes UP from this number to [count] (animation rebuild,
  /// Nov 18, 2026: the founder's "how it goes up from 20"). Null =
  /// derive [count] − 1 (the single-day completion step), so
  /// constructions that predate the field keep the right roll.
  final int? previousCount;

  /// The resolved roll start: [previousCount] when carried, else
  /// the one-step default, never negative.
  int get oldCount {
    final p = previousCount;
    if (p != null) return p;
    return count > 0 ? count - 1 : 0;
  }

  /// The week row: the Tabs days of the current week (Mon-first)
  /// with their counted state; today is the last counted day.
  /// [restored] marks a freeze-covered day (a subset of counted)
  /// — it renders with the freeze treatment, never a check.
  final List<({String label, bool counted, bool isToday, bool restored})> week;

  /// True when [count] is exactly a milestone ladder rung.
  final bool isMilestoneDay;

  /// Juno §5e freeze-used notice, when this completion's
  /// settlement bridged missed days; otherwise null.
  final String? freezeUsedNotice;

  /// Juno §5d earned-landed notice, when an earned freeze landed
  /// during this completion; otherwise null.
  final String? earnedLandedNotice;

  /// Gems — Juno §3 earn lines for THIS completion, in ruled
  /// order (daily, milestone, perfect week), each present ONLY
  /// when its grant was server-confirmed for this completion.
  /// Empty when the day's grants were already made (or none
  /// landed) — no line shows then. The SIM never sets this:
  /// simulated completions never earn.
  final List<String> gemLines;

  const StreakCelebrationData({
    required this.count,
    required this.week,
    required this.isMilestoneDay,
    this.previousCount,
    this.freezeUsedNotice,
    this.earnedLandedNotice,
    this.gemLines = const [],
  });

  /// Builds the display state from a settled completion: the count
  /// is the completion's settled count, the week is derived from
  /// the settled state's counted days, and the notices follow
  /// Juno §5d/§5e verbatim (counts read AFTER the settlement).
  factory StreakCelebrationData.fromCompletion({
    required StreakCompletionResult result,
    required StreakState state,
    required DateTime now,
    List<String> gemLines = const [],
  }) {
    final today = tabsDayStr(now);
    final todayDate = DateTime.parse(today);
    // Monday of today's week.
    final monday = todayDate.subtract(Duration(days: todayDate.weekday - 1));
    const labels = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];
    final week =
        <({String label, bool counted, bool isToday, bool restored})>[];
    for (var i = 0; i < 7; i++) {
      final d = monday.add(Duration(days: i));
      final ds = streakDayStr(d);
      week.add((
        label: labels[i],
        counted: state.countedDays.contains(ds),
        isToday: ds == today,
        restored: state.restoredDays.contains(ds),
      ));
    }
    // The roll starts from the run as it stood at yesterday's
    // close: the consecutive counted run ending the day before
    // today in the settled state.
    var previousCount = 0;
    // Calendar stepping (A1 M1) — see gemSettledStreakBefore.
    var cursor = DateTime(todayDate.year, todayDate.month, todayDate.day - 1);
    while (state.countedDays.contains(streakDayStr(cursor))) {
      previousCount++;
      cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
    }
    final available = totalAvailableCover(state, now);
    final max = streakCap(state);
    String? freezeNotice;
    if (result.bridgedDays.isNotEmpty) {
      if (result.bridgedDays.length == 1) {
        final d = DateTime.parse(result.bridgedDays.single);
        freezeNotice =
            'A freeze covered ${_monthNames[d.month - 1]} ${d.day} for you, so your streak is still going. You have $available of $max freezes available.';
      } else {
        freezeNotice =
            '${result.bridgedDays.length} freezes covered the missed days for you, so your streak is still going. You have $available of $max freezes available.';
      }
    }
    return StreakCelebrationData(
      count: result.newCount,
      previousCount: previousCount,
      week: week,
      isMilestoneDay: result.isMilestone,
      freezeUsedNotice: freezeNotice,
      earnedLandedNotice: result.earnedLanded
          ? 'Your earned freeze is here. You now have $available of $max freezes available.'
          : null,
      gemLines: gemLines,
    );
  }

  static const _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
}

/// The celebration screen (streak upgrade deliverable 2; entrance
/// rebuilt Nov 18, 2026; sequence redesigned Dec 19, 2026 — the
/// founder picked the "drop" option from the redesign mock, minus
/// the chain links and the confetti).
///
/// Fired ONCE per completion by the data layer's completion event
/// (the watcher's fired marker governs). The screen appears IN
/// PLACE (no slide — [InPlacePageRoute] on both the real and SIM
/// paths) and plays the drop sequence (~2.05 s): the week row
/// alone, today an open ring; a lit flame drops into today and
/// stamps it (fill, check, shockwave, sparks); a glow runs across
/// the counted days; the row settles as the hero fades in (grey
/// flame + the OLD count); ignition — the flame lights with a pop
/// and glow and the count rolls UP old → new; "day streak", the
/// gem lines, the milestone line and notices fade in; the buttons
/// fade in LAST. The lit flame's subtle flicker then continues. A tap
/// anywhere during the sequence skips to the final state;
/// MediaQuery.disableAnimations renders the final state from the
/// first frame.
///
/// The screen cannot be swiped or backed away from (Dec 31, 2026,
/// founder): it is wrapped in a `PopScope(canPop: false)`, so the
/// Android back button and the predictive-back / edge-swipe
/// gesture are swallowed and the only way out is the button —
/// which pops explicitly. Pinned by
/// test/streak_celebration_modal_test.dart.
///
/// Buttons: NORMAL days — a share icon button + "LET'S GO!"
/// (founder-dictated, Juno copy update §1 — no name), which
/// dismisses. MILESTONE days — the primary button is
/// "SHARE MILESTONE" (Juno §6b) and "Continue" is a demoted text
/// link, visible and tappable WITHOUT sharing first (Juno §6c —
/// never gated; the copy update §2 keeps "Continue" verbatim).
/// Both share actions hand the generated card PNG to the system
/// share sheet.
class StreakCelebrationScreen extends StatefulWidget {
  final StreakCelebrationData data;
  final String? nickname;

  /// True only for the Developer Terminal SIM preview (B-APP-1).
  /// The SIM's count is simulated (settled + 1), and Juno §10
  /// forbids generating a share card from a simulated count, so
  /// when this is set BOTH share affordances (the share icon
  /// button and the SHARE MILESTONE primary button) are suppressed
  /// entirely — not rendered — and [_share] is a no-op. The
  /// YAY/Continue dismissal is unchanged. Real celebrations leave
  /// this false and are unchanged.
  final bool isSimulation;

  /// Test seam: replaces the share-sheet invocation.
  final Future<bool> Function(GlobalKey boundaryKey, int count)? shareFn;

  const StreakCelebrationScreen({
    super.key,
    required this.data,
    this.nickname,
    this.shareFn,
    this.isSimulation = false,
  });

  static Future<void> show(
    BuildContext context, {
    required StreakCelebrationData data,
    String? nickname,
    bool isSimulation = false,
  }) async {
    if (!context.mounted) return;
    await Navigator.of(context).push(
      // In place, never a slide (Nov 18, 2026 fix): the founder's
      // celebration "just slid in from the side" on the shipped
      // build — the takeover moment must not travel.
      InPlacePageRoute<void>(
        builder: (_) => StreakCelebrationScreen(
          data: data,
          nickname: nickname,
          isSimulation: isSimulation,
        ),
      ),
    );
  }

  @override
  State<StreakCelebrationScreen> createState() =>
      _StreakCelebrationScreenState();
}

class _StreakCelebrationScreenState extends State<StreakCelebrationScreen>
    with SingleTickerProviderStateMixin {
  final GlobalKey _cardKey = GlobalKey();
  bool _sharing = false;

  /// The drop sequence clock (~2.05 s; phase map below).
  late final AnimationController _seq = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: _totalMs),
  );

  /// True once the sequence has finished (or was skipped, or
  /// reduced motion rendered the final state): the buttons become
  /// tappable only then — they fade in LAST.
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _seq.addStatusListener((status) {
      if (status == AnimationStatus.completed && !_done && mounted) {
        setState(() => _done = true);
      }
    });
    _seq.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion: the final state from the first frame — no
    // sequence at all.
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) {
      if (_seq.value != 1.0) _seq.value = 1.0;
      if (!_done) _done = true;
    }
  }

  @override
  void dispose() {
    _seq.dispose();
    super.dispose();
  }

  /// A tap during the sequence jumps straight to the final state.
  void _skip() {
    if (_done) return;
    _seq.value = 1.0;
    setState(() => _done = true);
  }

  Future<void> _share() async {
    // B-APP-1 defense in depth: a simulated preview never shares,
    // even if a share affordance were somehow reached.
    if (widget.isSimulation) return;
    if (_sharing) return;
    _sharing = true;
    try {
      final share =
          widget.shareFn ??
          (key, count) =>
              StreakShareService.shareFromBoundary(key, count: count);
      await share(_cardKey, widget.data.count);
    } catch (_) {
      // A share failure keeps the celebration up; the user can
      // retry or simply continue.
    } finally {
      _sharing = false;
    }
  }

  // Sequence phase map, in milliseconds of the ~2.05 s clock
  // (drop redesign, Dec 19, 2026 — founder picked option "B" from
  // the redesign mock, without the chain links and without
  // confetti):
  //
  //   0     the week row sits alone, a little high and a little
  //         large; today is an empty dashed ring
  //   260   a lit flame drops from above into today's ring
  //   620   impact: today's circle stamps in (fill + check +
  //         pulse), a shockwave ring and a burst of sparks
  //   870+  a glow runs across the counted days, left to right
  //   1060  the row settles into place while the hero (grey flame
  //         + the OLD count) fades in above it
  //   1180  ignition: the flame lights with a pop and the count
  //         rolls UP old → new
  //   1440  "day streak", then the gem lines, the milestone line
  //         and notices; the buttons fade in LAST and are
  //         tappable only once the sequence is done
  static const int _totalMs = 2050;
  static const double _dropAt = 260;
  static const double _hitAt = 620;
  static const double _riseAt = 1060;
  static const double _riseMs = 420;
  static const double _ignitionAt = 1180;
  static const double _rollStart = _ignitionAt + 40;
  static const double _rollEnd = _ignitionAt + 460;

  /// How far above its resting place the week row starts, and how
  /// far the dropping flame falls into today's circle.
  static const double _rowLift = 72;
  static const double _dropHeight = 260;

  static const Color _flameOrange = Color(0xFFFF6B4A);
  static const Color _unlitGrey = Color(0xFF5A5A62);
  static const Color _countedDay = Color(0xFF1C1C22);
  static const Color _upcomingDay = Color(0xFF141418);
  static const Color _openRing = Color(0xFF4A4A55);

  /// The warm flame gradient (yellow core → orange → red), used
  /// on the lit flame, the lit count and today's filled circle.
  static const LinearGradient _fireGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFFFD36B), Color(0xFFFF8A3D), Color(0xFFFF4E3A)],
    stops: [0.0, 0.45, 1.0],
  );

  double get _ms => _seq.value * _totalMs;

  static double _phase(double t, double start, double end) =>
      ((t - start) / (end - start)).clamp(0.0, 1.0);

  static double _lerp(double a, double b, double x) => a + (b - a) * x;

  static double _bump(double p) => math.sin(math.pi * p);

  /// Fades a block in while lifting it [dy] px into place.
  Widget _fadeUp(double p, Widget child, {double dy = 14}) {
    final e = Curves.easeOutCubic.transform(p);
    return Opacity(
      opacity: e,
      child: Transform.translate(offset: Offset(0, (1 - e) * dy), child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final next = nextMilestone(data.count);
    final distance = next - data.count;
    const lineStyle = TextStyle(
      fontSize: 16.5,
      fontWeight: FontWeight.w700,
      color: Color(0xFFD2D2DA),
    );
    // Dec 31, 2026 (founder): the celebration is a takeover the
    // user must acknowledge — it cannot be swiped or backed away
    // from. The only way out is the button ("LET'S GO!" on normal
    // days, "Continue" on milestone days), which pops explicitly.
    // canPop: false swallows the Android back button and the
    // predictive-back / edge-swipe gesture on this route; the
    // route itself is an InPlacePageRoute, which has no
    // swipe-to-pop transition of its own.
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: LabBlackColors.background,
        body: Stack(
          children: [
            StreakShareCardHost(boundaryKey: _cardKey, count: data.count),
            // A tap anywhere during the sequence skips to the final
            // state (after it, _skip is a no-op and buttons take
            // their own taps).
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _skip,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 60, 24, 24),
                  child: AnimatedBuilder(
                    animation: _seq,
                    builder: (context, _) {
                      final t = _ms;
                      final milestoneP = _phase(
                        t,
                        _ignitionAt + 500,
                        _ignitionAt + 740,
                      );
                      final noticeP = _phase(
                        t,
                        _ignitionAt + 520,
                        _ignitionAt + 760,
                      );
                      return Column(
                        children: [
                          _hero(data, t),
                          const SizedBox(height: 40),
                          _weekRow(data, t),
                          const SizedBox(height: 16),
                          if (data.isMilestoneDay)
                            _fadeUp(
                              milestoneP,
                              Text(
                                'You reached a milestone today: ${data.count} days.',
                                key: const Key('celebrationMilestoneLine'),
                                textAlign: TextAlign.center,
                                style: lineStyle,
                              ),
                            )
                          else if (distance > 0)
                            _fadeUp(
                              milestoneP,
                              Text(
                                distance == 1
                                    ? '1 day to your next milestone'
                                    : '$distance days to your next milestone',
                                key: const Key('celebrationMilestoneLine'),
                                textAlign: TextAlign.center,
                                style: lineStyle,
                              ),
                            ),
                          if (data.freezeUsedNotice != null) ...[
                            const SizedBox(height: 16),
                            _fadeUp(
                              noticeP,
                              Text(
                                data.freezeUsedNotice!,
                                key: const Key('celebrationFreezeNotice'),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  color: LabBlackColors.textSecondary,
                                ),
                              ),
                            ),
                          ],
                          if (data.earnedLandedNotice != null) ...[
                            const SizedBox(height: 12),
                            _fadeUp(
                              noticeP,
                              Text(
                                data.earnedLandedNotice!,
                                key: const Key('celebrationEarnedNotice'),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  color: LabBlackColors.textSecondary,
                                ),
                              ),
                            ),
                          ],
                          const Spacer(),
                          // Buttons fade in LAST and are tappable
                          // only once the sequence is done (a tap
                          // before then skips the sequence instead —
                          // the GestureDetector above gets it because
                          // the buttons ignore pointers until done).
                          _fadeUp(
                            _phase(t, _ignitionAt + 600, _ignitionAt + 860),
                            IgnorePointer(
                              ignoring: !_done,
                              child: _buttons(context, data),
                            ),
                            dy: 24,
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The hero block: hidden while the drop plays, it fades in as
  /// the week row settles — grey flame + the OLD count — then
  /// ignites: the flame lights with a pop and a warm glow, the
  /// count rolls UP to the new count, and "day streak" lands.
  Widget _hero(StreakCelebrationData data, double t) {
    final heroIn = Curves.easeOutCubic.transform(
      _phase(t, _riseAt - 80, _riseAt + 300),
    );
    final lit = t >= _ignitionAt;
    final pop = _phase(t, _ignitionAt, _ignitionAt + 160);
    final settle = _phase(t, _ignitionAt + 160, _ignitionAt + 600);
    final scale = !lit
        ? 1.0
        : pop < 1
        ? _lerp(0.9, 1.25, Curves.easeOutCubic.transform(pop))
        : _lerp(1.25, 1.0, Curves.elasticOut.transform(settle));
    const flameSize = 110.0;
    final flame = StreakFlame(lit: lit, size: flameSize);
    return Opacity(
      opacity: heroIn,
      child: Transform.translate(
        offset: Offset(0, (1 - heroIn) * -16),
        child: Column(
          children: [
            SizedBox(
              width: flameSize,
              height: flameSize,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  // The warm glow behind the lit flame.
                  if (lit)
                    Positioned(
                      left: -flameSize * 0.8,
                      right: -flameSize * 0.8,
                      top: -flameSize * 0.7,
                      bottom: -flameSize * 0.9,
                      child: IgnorePointer(
                        child: Opacity(
                          opacity:
                              0.6 *
                              Curves.easeOut.transform(
                                _phase(t, _ignitionAt, _ignitionAt + 300),
                              ),
                          child: const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                colors: [
                                  Color(0x8CFF783C),
                                  Color(0x2EFF5A32),
                                  Color(0x00FF5028),
                                ],
                                stops: [0.0, 0.4, 0.7],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Transform.scale(
                    scale: scale,
                    alignment: Alignment.bottomCenter,
                    child: lit
                        ? ShaderMask(
                            blendMode: BlendMode.srcIn,
                            shaderCallback: _fireGradient.createShader,
                            child: flame,
                          )
                        : flame,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _count(data, t),
            _fadeUp(
              _phase(t, _ignitionAt + 260, _ignitionAt + 520),
              const Text(
                'day streak',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                  color: _flameOrange,
                ),
              ),
            ),
            // Gems — Juno §3: the earn lines sit DIRECTLY UNDER the
            // line that confirms the day counted toward the streak,
            // as part of that same confirmation block (never a toast
            // or banner). Each line renders only when its own grant
            // was server-confirmed for this completion; the gem icon
            // sits beside the base line, as on the Home pill.
            if (data.gemLines.isNotEmpty) ...[
              const SizedBox(height: 16),
              _fadeUp(
                _phase(t, _ignitionAt + 420, _ignitionAt + 650),
                Column(
                  key: const Key('celebrationGemLines'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < data.gemLines.length; i++) ...[
                      if (i > 0) const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (i == 0) ...[
                            Image.asset(
                              GemCopy.iconAsset,
                              height: 18,
                              fit: BoxFit.contain,
                            ),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Text(
                              data.gemLines[i],
                              key: Key('celebrationGemLine$i'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: kGemCountColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The big count. Before ignition it reads the OLD count in the
  /// unlit grey; at ignition it turns to fire and the new count
  /// rolls UP into place with a small overshoot; after the roll —
  /// and always under reduced motion — it is the plain settled
  /// count text.
  Widget _count(StreakCelebrationData data, double t) {
    const style = TextStyle(
      fontSize: 96,
      fontWeight: FontWeight.w900,
      height: 1.05,
      color: Colors.white,
    );
    Widget fire(Widget child, double litP) {
      final lit = ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: _fireGradient.createShader,
        child: child,
      );
      if (litP >= 1) return lit;
      final grey = ColorFiltered(
        colorFilter: const ColorFilter.mode(_unlitGrey, BlendMode.srcIn),
        child: child,
      );
      if (litP <= 0) return grey;
      return Stack(
        children: [
          Opacity(opacity: 1 - litP, child: grey),
          Opacity(opacity: litP, child: lit),
        ],
      );
    }

    final litP = _phase(t, _ignitionAt, _ignitionAt + 160);
    final settled = Text(
      '${data.count}',
      key: const Key('celebrationCount'),
      style: style,
    );
    if (data.oldCount == data.count || t >= _rollEnd) return fire(settled, 1);
    final roll = Curves.easeOutBack.transform(_phase(t, _rollStart, _rollEnd));
    const lineBox = 96 * 1.05;
    return SizedBox(
      height: lineBox,
      child: ClipRect(
        // The roll stack is two line boxes tall inside a one-line
        // window: OverflowBox lets it exceed the window, ClipRect
        // crops it, and the translate rolls it up.
        child: OverflowBox(
          maxHeight: double.infinity,
          alignment: Alignment.topCenter,
          child: Transform.translate(
            offset: Offset(0, -lineBox * roll),
            child: fire(
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: lineBox,
                    child: Text(
                      '${data.oldCount}',
                      key: const Key('celebrationOldCount'),
                      style: style,
                    ),
                  ),
                  SizedBox(height: lineBox, child: settled),
                ],
              ),
              litP,
            ),
          ),
        ),
      ),
    );
  }

  /// The dismissal/share row. NORMAL days: the share icon (real
  /// path only) + the "LET'S GO!" primary. MILESTONE days: the
  /// "SHARE MILESTONE" primary (real path only) + the demoted
  /// "Continue" link, never gated (Juno §6c; copy update §2 keeps
  /// "Continue" verbatim).
  Widget _buttons(BuildContext context, StreakCelebrationData data) {
    if (data.isMilestoneDay) {
      return Column(
        children: [
          // B-APP-1: in the SIM preview the SHARE MILESTONE
          // primary button is suppressed entirely; only the
          // Continue dismissal below remains.
          if (!widget.isSimulation) ...[
            SizedBox(
              width: double.infinity,
              height: 58,
              child: ElevatedButton(
                key: const Key('celebrationShareMilestone'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: NotelColors.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed: () => _share(),
                child: const Text(
                  'SHARE MILESTONE',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
          ],
          TextButton(
            key: const Key('celebrationContinue'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(
              'Continue',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: LabBlackColors.textSecondary,
              ),
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        // B-APP-1: in the SIM preview the share icon button is
        // suppressed entirely; only the LET'S GO! dismissal
        // remains (expanded full width).
        if (!widget.isSimulation) ...[
          SizedBox(
            width: 58,
            height: 58,
            child: OutlinedButton(
              key: const Key('celebrationShareIcon'),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Color(0xFF2A3560), width: 2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                padding: EdgeInsets.zero,
              ),
              onPressed: () => _share(),
              child: const Icon(
                Icons.ios_share,
                color: NotelColors.primary,
                size: 24,
              ),
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: SizedBox(
            height: 58,
            child: ElevatedButton(
              key: const Key('celebrationYay'),
              style: ElevatedButton.styleFrom(
                backgroundColor: NotelColors.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text(
                // Founder-dictated (Juno copy update §1): exactly
                // this, no name, on normal days — real and SIM.
                "LET'S GO!",
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The week row: on screen from the first frame (it is context,
  /// not news), a little high and a little large, then it settles
  /// into place under the hero. Only TODAY animates: a lit flame
  /// drops into its open ring and stamps it, and a glow then runs
  /// across the counted days. Freeze days keep the icy-blue flame
  /// treatment.
  Widget _weekRow(StreakCelebrationData data, double t) {
    final r = Curves.easeInOutCubic.transform(
      _phase(t, _riseAt, _riseAt + _riseMs),
    );
    return Transform.translate(
      offset: Offset(0, -_rowLift * (1 - r)),
      child: Transform.scale(
        scale: _lerp(1.1, 1.0, r),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (var i = 0; i < data.week.length; i++)
              _weekDay(data.week[i], i, t),
          ],
        ),
      ),
    );
  }

  Widget _weekDay(
    ({String label, bool counted, bool isToday, bool restored}) day,
    int index,
    double t,
  ) {
    // The glow that runs across the counted days after impact.
    final wave = day.counted
        ? _bump(_phase(t, _hitAt + 250 + index * 55, _hitAt + 500 + index * 55))
        : 0.0;
    Widget circle;
    if (day.restored) {
      // Founder addition (Nov 18, 2026): a freeze-covered day
      // renders with the freeze treatment — icy-blue filled
      // circle + navy flame — never a check.
      circle = const StreakFreezeDayCircle(size: 40);
    } else if (day.isToday && day.counted) {
      circle = _todayCircle(t);
    } else {
      circle = Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: day.counted ? _countedDay : _upcomingDay,
        ),
        child: day.counted
            ? const Icon(Icons.check, size: 20, color: _flameOrange)
            : null,
      );
    }
    if (wave > 0) {
      circle = Transform.scale(
        scale: day.isToday ? 1.0 : 1 + 0.14 * wave,
        child: Stack(
          children: [
            circle,
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.28 * wave),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Opacity(
      key: Key('celebrationWeekDay_$index'),
      opacity: 1,
      child: Column(
        children: [
          Text(
            day.label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: day.isToday ? _flameOrange : LabBlackColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          circle,
        ],
      ),
    );
  }

  /// Today's circle: an open dashed ring until the dropping flame
  /// lands, then it stamps in — the fire fill pops with overshoot,
  /// the check draws on left to right, the circle pulses and glows,
  /// a shockwave ring spreads and sparks fly.
  Widget _todayCircle(double t) {
    final dropP = _phase(t, _dropAt, _hitAt);
    final fillP = _phase(t, _hitAt, _hitAt + 320);
    final checkP = Curves.easeOutCubic.transform(
      _phase(t, _hitAt + 160, _hitAt + 420),
    );
    final pulse = _bump(_phase(t, _hitAt, _hitAt + 380));
    final glow = _bump(_phase(t, _hitAt + 100, _hitAt + 900));
    final waveP = _phase(t, _hitAt, _hitAt + 480);
    final sparkMs = t - _hitAt;
    return SizedBox(
      key: const Key('celebrationTodayCircle'),
      width: 40,
      height: 40,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          if (fillP < 1)
            Opacity(
              opacity: 1 - fillP,
              child: const CustomPaint(
                size: Size(40, 40),
                painter: _DashedRingPainter(color: _openRing),
              ),
            ),
          Transform.scale(
            scale: 1 + 0.22 * pulse,
            child: Transform.scale(
              scale: fillP == 0 ? 0 : Curves.easeOutBack.transform(fillP),
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    begin: Alignment(-0.4, -1),
                    end: Alignment(0.4, 1),
                    colors: [Color(0xFFFF9A4A), Color(0xFFFF4E3A)],
                  ),
                  boxShadow: glow > 0
                      ? [
                          BoxShadow(
                            color: const Color(0xCCFF643C),
                            blurRadius: 18 * glow,
                          ),
                        ]
                      : null,
                ),
                // The check draws on left to right: a left-anchored
                // clip widens over the centered 20 px glyph box.
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ClipRect(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          widthFactor: checkP,
                          child: const Icon(
                            Icons.check,
                            size: 20,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (waveP > 0 && waveP < 1)
            IgnorePointer(
              child: CustomPaint(
                size: const Size(40, 40),
                painter: _ShockwavePainter(progress: waveP),
              ),
            ),
          if (sparkMs > 0 && sparkMs < 900)
            IgnorePointer(
              child: CustomPaint(
                size: const Size(40, 40),
                painter: _SparkBurstPainter(seconds: sparkMs / 1000),
              ),
            ),
          // The lit flame falling into the ring.
          if (dropP > 0 && dropP < 1)
            Transform.translate(
              offset: Offset(
                0,
                -_dropHeight * (1 - Curves.easeInCubic.transform(dropP)),
              ),
              child: Transform(
                alignment: Alignment.bottomCenter,
                transform: Matrix4.identity()
                  ..scaleByDouble(1 - 0.1 * dropP, 1 + 0.25 * dropP, 1, 1),
                child: ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: _fireGradient.createShader,
                  child: const Icon(
                    Icons.local_fire_department,
                    key: Key('celebrationDropFlame'),
                    size: 40,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The open ring today shows before the flame lands.
class _DashedRingPainter extends CustomPainter {
  final Color color;

  const _DashedRingPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final rect = Offset.zero & size;
    const dashes = 14;
    const sweep = 2 * math.pi / dashes;
    for (var i = 0; i < dashes; i++) {
      canvas.drawArc(rect.deflate(1), i * sweep, sweep * 0.55, false, paint);
    }
  }

  @override
  bool shouldRepaint(_DashedRingPainter old) => old.color != color;
}

/// The ring that spreads out from today's circle on impact.
class _ShockwavePainter extends CustomPainter {
  final double progress;

  const _ShockwavePainter({required this.progress});

  @override
  void paint(Canvas canvas, Size size) {
    final r = 22 + 38 * Curves.easeOutCubic.transform(progress);
    final paint = Paint()
      ..color = const Color(0xFFFF8C50).withValues(alpha: 0.9 * (1 - progress))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(size.center(Offset.zero), r, paint);
  }

  @override
  bool shouldRepaint(_ShockwavePainter old) => old.progress != progress;
}

/// The burst of sparks thrown up from today's circle on impact.
/// Deterministic (fixed seed), so every celebration and every test
/// frame draws the same burst.
class _SparkBurstPainter extends CustomPainter {
  final double seconds;

  const _SparkBurstPainter({required this.seconds});

  static const _colors = [
    Color(0xFFFFD36B),
    Color(0xFFFF9A4A),
    Color(0xFFFF6B4A),
  ];

  static final List<
    ({double angle, double speed, double size, double life, Color color})
  >
  _sparks = () {
    final rnd = math.Random(11);
    return [
      for (var i = 0; i < 18; i++)
        (
          angle: -math.pi / 2 + (rnd.nextDouble() - 0.5) * math.pi * 1.3,
          speed: 180 + rnd.nextDouble() * 200,
          size: 3 + rnd.nextDouble() * 3,
          life: 0.4 + rnd.nextDouble() * 0.4,
          color: _colors[rnd.nextInt(_colors.length)],
        ),
    ];
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    const gravity = 600.0;
    for (final s in _sparks) {
      if (seconds >= s.life) continue;
      final travel = s.speed * seconds * (1 - 0.35 * seconds);
      final pos =
          c +
          Offset(
            math.cos(s.angle) * travel,
            math.sin(s.angle) * travel + gravity * seconds * seconds,
          );
      final lifeP = seconds / s.life;
      final alpha = 1 - lifeP * lifeP * lifeP;
      final radius = s.size / 2 * (1 - 0.5 * lifeP);
      canvas.drawCircle(
        pos,
        radius * 1.8,
        Paint()
          ..color = s.color.withValues(alpha: 0.35 * alpha)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
      canvas.drawCircle(
        pos,
        radius,
        Paint()..color = s.color.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_SparkBurstPainter old) => old.seconds != seconds;
}
