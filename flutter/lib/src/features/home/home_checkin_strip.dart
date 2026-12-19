import 'package:flutter/material.dart';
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
const String kSheetCheckInLabel = 'Morning Score';
const String kSheetCheckInUnscoredText =
    "one tap up top, whenever you're ready";

/// Semantics for the sheet's unscored row (Juno §6, verbatim).
const String kSheetCheckInUnscoredSemantics =
    "Morning Score. One tap up top, whenever you're ready.";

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

  const HomeCheckInStrip({super.key, required this.onSelect});

  /// Home mock redesign (Dec 18, 2026, founder: "the 1–5 numbers
  /// could look better"): the prompt over five tinted number chips,
  /// red (1) to green (5), sized to sit in the 64dp header where the
  /// Bandit bar goes. The word captions moved into each chip's
  /// semantics label ([feelingButtonSemantics]) so the strip fits the
  /// header; the tap path and keys are unchanged.
  static Color levelColor(int level) => switch (level) {
        1 => const Color(0xFFEF5350),
        2 => const Color(0xFFFF9F43),
        3 => const Color(0xFFFFD166),
        4 => const Color(0xFF7BD88F),
        _ => const Color(0xFF3DDC84),
      };

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('home_checkin_strip'),
      mainAxisSize: MainAxisSize.min,
      children: [
        // The prompt is the control's label, not a focusable
        // element (Juno §6): semantics carry the full question.
        Semantics(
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
        const SizedBox(height: 1),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var level = 1; level <= 5; level++)
              _CheckInChip(
                level: level,
                color: levelColor(level),
                onTap: () => onSelect(level),
              ),
          ],
        ),
      ],
    );
  }
}

/// One number chip: a 36dp tinted circle inside a 44×44dp tap box.
/// Pressing fills it with its level color.
class _CheckInChip extends StatefulWidget {
  final int level;
  final Color color;
  final VoidCallback onTap;

  const _CheckInChip({
    required this.level,
    required this.color,
    required this.onTap,
  });

  @override
  State<_CheckInChip> createState() => _CheckInChipState();
}

class _CheckInChipState extends State<_CheckInChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.color;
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
                color: _pressed ? c : c.withValues(alpha: 0.16),
                border: Border.all(color: c.withValues(alpha: 0.7), width: 1.5),
              ),
              alignment: Alignment.center,
              child: ExcludeSemantics(
                child: Text(
                  '${widget.level}',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: _pressed ? const Color(0xFF111111) : c,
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
