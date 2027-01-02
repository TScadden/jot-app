import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_anchors.dart';
import 'package:tabs_lab/src/features/home/checkin_summary_card.dart'
    show SummaryFlareOrigin, checkInSummaryLabel;
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart'
    show feelingButtonSemantics;
import 'package:tabs_lab/src/theme/notel_colors.dart';

// ════════════════════════════════════════════════════════════════════
// HOME CHECK-IN COPY — THE SINGLE SWAP POINT (Home polish round 4)
//
// Every NEW user-visible string for the relocated Home check-in
// lives HERE, as a named constant / single composition function.
// Juno's verbatim ruling (Nov 10, 2026, Home polish round 4, Part
// C) was swapped in at integration:
//
// - [kHomeCheckInPrompt] — the prompt over the 1–5 numbers in the
//   top strip (Juno §1, lowercase as ruled).
// - [kSheetCheckInLabel] / [kSheetCheckInUnscoredText] — the Today
//   Summary sheet's unscored display-only row (Juno §5).
// - [homeCheckInScoredLine] — the scored line shown on the Today
//   Summary CARD FACE and (through the same composition) the sheet's
//   summary row. It delegates to the merged flow's ruled Item 7
//   label composition (Oct 28, 2026), whose plain form is Juno's
//   Nov 10 §3 template `{n} · {Word}`.
//
// The per-number word captions and button semantics are NOT new
// copy: they reuse the merged flow's existing ruled vocabulary
// ([feelingWordForRanking] / [feelingButtonSemantics], Juno Items
// 1–3) so the tap stays an informed declaration on this surface too.
// ════════════════════════════════════════════════════════════════════

/// The top-area prompt (Juno ruling Nov 10, 2026, §1 — verbatim,
/// lowercase deliberate). The fallback `feeling today?` ships ONLY
/// if this string cannot fit on one line at 360dp; it fits (the
/// strip is 230dp wide, the string ~125dp at its 13sp size), so
/// the primary ships. The screen-reader label is the full
/// question in its §6 form, [kHomeCheckInPromptSemantics].
const String kHomeCheckInPrompt = 'how are you feeling?';

/// Screen-reader form of the prompt (Juno §6 — always the full
/// question, this casing, even if the visual fallback ever ships).
const String kHomeCheckInPromptSemantics = 'How are you feeling?';

/// The Today Summary sheet's UNSCORED display row (Juno §5 —
/// verbatim): label + supporting text. The row is display-only —
/// no numerals, no tap — it says where the one input lives.
/// Full-screen Daily Summary (Dec 19, 2026): the page now covers
/// Home, so "up top" became "on Home".
const String kSheetCheckInLabel = 'Morning Score';
const String kSheetCheckInUnscoredText =
    "one tap on Home, whenever you're ready";

/// Semantics for the sheet's unscored row (Juno §6, verbatim).
const String kSheetCheckInUnscoredSemantics =
    "Morning Score. One tap on Home, whenever you're ready.";

/// The Item 7.1 composition for a logged check-in (Oct 28, 2026):
/// the sheet summary card's label verbatim, and — with the
/// `Morning Score: ` prefix applied at the face only (Juno
/// reconciliation Q2, Nov 10, 2026) — the Today Summary card
/// face line. The prefix never enters this composition.
String homeCheckInScoredLine({
  required int ranking,
  String? flareSeverity,
  String? flareKind,
  required SummaryFlareOrigin flareOrigin,
  List<String> goodOptions = const [],
}) => checkInSummaryLabel(
  ranking: ranking,
  flareSeverity: flareSeverity,
  flareKind: flareKind,
  flareOrigin: flareOrigin,
  goodOptions: goodOptions,
);

/// Home polish round 4 (Part C) — the 1–5 check-in INPUT, relocated
/// from the Today Summary sheet to the open top-middle area of Home
/// (the corner band's center slot, between the streak stack and the
/// Daily Score face, above Bandit).
///
/// Presentation is FLAT by founder direction: no box, card, pill or
/// container background anywhere — the prompt and the numbers are
/// plain text directly on the app background, with the ruled word
/// caption under each number. Each number's tap target is an
/// invisible 44×44dp box (≥44dp per the round's floor).
///
/// The data path is UNCHANGED: [onSelect] is Home's existing
/// `_onFeelingSelect`, so a tap writes the same uneditable
/// 'Daily Ranking' entry through the same outbox path, with the
/// same 1–2 / 4–5 follow-up sheets. Home renders this strip only
/// while the day is unscored (the same `_feelingVisible` gate the
/// sheet-hosted card used); after scoring, the strip is gone and
/// the score shows on the Today Summary surface instead.
class HomeCheckInStrip extends StatelessWidget {
  final ValueChanged<int> onSelect;

  /// 0 → 1 while the answered strip falls out of the header
  /// ([HomeHeaderCenter]); null while it is waiting for an answer.
  final Animation<double>? drop;

  /// The answered level, held white while the strip falls.
  final int? selectedLevel;

  const HomeCheckInStrip({
    super.key,
    required this.onSelect,
    this.drop,
    this.selectedLevel,
  });

  /// How far (in strip units) a chip falls: well past the header's
  /// bottom hairline, where [HomeHeaderCenter] clips it away.
  static const double dropDistance = 110;

  /// Home mock redesign (Dec 18, 2026, founder: "the 1–5 numbers
  /// could look better"): the prompt over five black number chips
  /// with white numbers (founder, same night: no rainbow red-to-green,
  /// "just do black"); a pressed chip flips to white. Sized to sit
  /// in the 64dp header where the Bandit bar goes. The word captions moved into each chip's
  /// semantics label ([feelingButtonSemantics]) so the strip fits the
  /// header; the tap path and keys are unchanged.
  static const Color chipColor = Color(0xFF000000);

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('home_checkin_strip'),
      mainAxisSize: MainAxisSize.min,
      children: [
        // The prompt is the control's label, not a focusable
        // element (Juno §6): semantics carry the full question.
        _Falling(
          drop: drop,
          interval: const Interval(0, 0.45, curve: Curves.easeIn),
          fadeOnly: true,
          child: Semantics(
            label: kHomeCheckInPromptSemantics,
            child: ExcludeSemantics(
              child: Text(
                kHomeCheckInPrompt,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.3,
                  color: NotelColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var level = 1; level <= 5; level++)
              _Falling(
                drop: drop,
                // Staggered left to right, each accelerating down
                // like it was let go.
                interval: Interval(
                  (level - 1) * 0.07,
                  0.72 + (level - 1) * 0.07,
                  curve: Curves.easeInCubic,
                ),
                child: _CheckInChip(
                  level: level,
                  selected: level == selectedLevel,
                  onTap: () => onSelect(level),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// One number chip: a 36dp tinted circle inside a 44×44dp tap box.
/// Pressing flips it to white with a black number.
class _CheckInChip extends StatefulWidget {
  final int level;
  final bool selected;
  final VoidCallback onTap;

  const _CheckInChip({
    required this.level,
    required this.onTap,
    this.selected = false,
  });

  @override
  State<_CheckInChip> createState() => _CheckInChipState();
}

class _CheckInChipState extends State<_CheckInChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    const c = HomeCheckInStrip.chipColor;
    final lit = _pressed || widget.selected;
    return Semantics(
      button: true,
      label: feelingButtonSemantics(widget.level),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) {
          setState(() => _pressed = false);
          widget.onTap();
        },
        onTapCancel: () => setState(() => _pressed = false),
        child: SizedBox(
          key: ValueKey('home_checkin_number_${widget.level}'),
          width: 46,
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: lit ? Colors.white : c,
                border: Border.all(
                  // A white chip on a light header still needs an edge.
                  color: lit
                      ? Colors.black.withValues(alpha: 0.25)
                      : Colors.white.withValues(alpha: 0.16),
                  width: 1,
                ),
              ),
              alignment: Alignment.center,
              child: ExcludeSemantics(
                child: Text(
                  '${widget.level}',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: lit ? c : Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Moves [child] down by [HomeCheckInStrip.dropDistance] over
/// [interval] of [drop] (or only fades it when [fadeOnly]).
class _Falling extends StatelessWidget {
  final Animation<double>? drop;
  final Interval interval;
  final bool fadeOnly;
  final Widget child;

  const _Falling({
    required this.drop,
    required this.interval,
    required this.child,
    this.fadeOnly = false,
  });

  @override
  Widget build(BuildContext context) {
    final d = drop;
    if (d == null) return child;
    return AnimatedBuilder(
      animation: d,
      child: child,
      builder: (context, child) {
        final t = interval.transform(d.value);
        if (fadeOnly) return Opacity(opacity: 1 - t, child: child);
        return Transform.translate(
          offset: Offset(0, t * HomeCheckInStrip.dropDistance),
          child: child,
        );
      },
    );
  }
}

/// The header's center slot (Home mock redesign, Dec 18, 2026): the
/// 1–5 check-in while it is due, the "Talk with Bandit…" bar after.
///
/// When the check-in is answered (founder, same night): the chips
/// all drop, vanish as they pass the header's bottom hairline (this
/// slot clips at the header's edge), and then the Bandit bar fades
/// back in. With system animations off it swaps at once.
class HomeHeaderCenter extends StatefulWidget {
  final bool showCheckIn;
  final bool anchorCheckIn;
  final ValueChanged<int> onSelect;
  final Widget bandit;

  const HomeHeaderCenter({
    super.key,
    required this.showCheckIn,
    this.anchorCheckIn = false,
    required this.onSelect,
    required this.bandit,
  });

  static const Duration dropDuration = Duration(milliseconds: 650);
  static const Duration fadeDuration = Duration(milliseconds: 280);

  @override
  State<HomeHeaderCenter> createState() => _HomeHeaderCenterState();
}

class _HomeHeaderCenterState extends State<HomeHeaderCenter>
    with TickerProviderStateMixin {
  late final AnimationController _drop = AnimationController(
    vsync: this,
    duration: HomeHeaderCenter.dropDuration,
  );
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: HomeHeaderCenter.fadeDuration,
    value: 1,
  );
  bool _dropping = false;
  int? _selected;

  @override
  void didUpdateWidget(covariant HomeHeaderCenter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showCheckIn && !widget.showCheckIn) {
      _leave();
    } else if (!oldWidget.showCheckIn && widget.showCheckIn) {
      // A new day's check-in (or a rollback): show it straight away.
      _drop.stop();
      _fade.value = 1;
      _dropping = false;
      _selected = null;
    }
  }

  Future<void> _leave() async {
    if (_selected == null || (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      _fade.value = 1;
      return;
    }
    setState(() => _dropping = true);
    _fade.value = 0;
    try {
      await _drop.forward(from: 0).orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted || widget.showCheckIn) return;
    setState(() {
      _dropping = false;
      _selected = null;
    });
    unawaited(_fade.forward(from: 0));
  }

  @override
  void dispose() {
    _drop.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget child;
    if (widget.showCheckIn || _dropping) {
      final checks = HomeCheckInStrip(
          onSelect: (level) {
            _selected = level;
            widget.onSelect(level);
          },
          drop: _dropping ? _drop : null,
          selectedLevel: _dropping ? _selected : null,
      );
      final strip = FittedBox(
        fit: BoxFit.scaleDown,
        child: widget.anchorCheckIn && !_dropping
            ? WalkthroughAnchor(spot: WalkthroughSpot.feeling, child: checks)
            : checks,
      );
      child = _dropping
          ? IgnorePointer(child: ExcludeSemantics(child: strip))
          : strip;
    } else {
      child = FadeTransition(opacity: _fade, child: widget.bandit);
    }
    // Clip at the slot's edges, which are the header's: a falling
    // chip disappears as it crosses the bottom hairline.
    return ClipRect(child: Center(child: child));
  }
}
