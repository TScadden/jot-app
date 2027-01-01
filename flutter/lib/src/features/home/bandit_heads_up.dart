import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/theme/animations.dart';

/// A heads-up is a factual, already-computed observation, never a new AI
/// request or a diagnosis. Only the stable kind (not the score/text) is stored.
class BanditHeadsUpInsight {
  final String kind;
  final String message;
  final String draft;

  const BanditHeadsUpInsight(this.kind, this.message, this.draft);
}

/// Today's persisted Daily Score sleep leg has already passed the score
/// engine's data and personal-need gates. A substantially low component
/// (64/100 or lower) is worth a quiet nudge; missing, provisional-without-
/// sleep, stale or foreign rows are not. The threshold is a presentation
/// choice, not a clinical threshold.
BanditHeadsUpInsight? banditHeadsUpInsight({
  required String? owner,
  required String? historyOwner,
  required String date,
  required DailyBiometrics? row,
}) {
  final score = row?.scoreSleep;
  if (owner == null || owner.isEmpty || owner != historyOwner ||
      row?.date != date || row?.hasMinimumScore != true ||
      (row?.sleepMinutes ?? 0) <= 0 || score == null ||
      score < 0 || score > 64) {
    return null;
  }
  return BanditHeadsUpInsight(
    'sleep-score-v1',
    'Your sleep score is $score/100 today. Want to take a closer look?',
    'What contributed to my sleep score today?',
  );
}

/// A one-shot slot under the header. It claims its persistent receipt only
/// after the check-in flow and header animation have settled and Home is
/// visible. Hidden or dismissed bubbles never reappear in this widget.
class BanditHeadsUp extends StatefulWidget {
  final BanditHeadsUpInsight? insight;
  final String? receipt;
  final bool eligible;
  final Future<bool> Function() claim;
  final Future<void> Function(String draft) onOpen;

  const BanditHeadsUp({
    super.key,
    required this.insight,
    required this.receipt,
    required this.eligible,
    required this.claim,
    required this.onOpen,
  });

  @override
  State<BanditHeadsUp> createState() => _BanditHeadsUpState();
}

class _BanditHeadsUpState extends State<BanditHeadsUp>
    with WidgetsBindingObserver {
  static const _settle = Duration(seconds: 1);
  Timer? _delay;
  Timer? _expiry;
  ScrollPosition? _scroll;
  String? _attempted;
  bool _shown = false;
  bool _claiming = false;
  bool _foreground = true;
  bool _stageVisible = false;
  bool _scheduled = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final life = WidgetsBinding.instance.lifecycleState;
    _foreground = life == null || life == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stageVisible = TickerMode.valuesOf(context).enabled &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    final nextScroll = Scrollable.maybeOf(context)?.position;
    if (!identical(_scroll, nextScroll)) {
      _scroll?.removeListener(_reconcile);
      _scroll = nextScroll;
      _scroll?.addListener(_reconcile);
    }
    _schedule();
  }

  @override
  void didUpdateWidget(covariant BanditHeadsUp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.receipt != widget.receipt) {
      _generation++;
      _delay?.cancel();
      _delay = null;
      _expiry?.cancel();
      _shown = false;
      _attempted = null;
      _claiming = false;
    }
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _reconcile();
  }

  bool get _visible => _foreground && _stageVisible &&
      widget.eligible && widget.insight != null && widget.receipt != null &&
      (_scroll == null || !_scroll!.hasPixels || _scroll!.pixels <= 1);

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _reconcile();
    });
  }

  void _reconcile() {
    if (!mounted) return;
    debugPrint('HEADS reconcile foreground=$_foreground stage=$_stageVisible eligible=${widget.eligible} insight=${widget.insight != null} receipt=${widget.receipt != null} visible=$_visible claim=$_claiming attempted=${_attempted != null} delay=${_delay != null}');
    if (!_visible) {
      _delay?.cancel();
      _delay = null;
      if (_shown) _dismiss();
      return;
    }
    if (_shown || _claiming || _attempted == widget.receipt ||
        _delay != null) {
      return;
    }
    _delay = Timer(MediaQuery.maybeDisableAnimationsOf(context) == true
        ? Duration.zero : _settle, () {
      _delay = null;
      unawaited(_present());
    });
  }

  Future<void> _present() async {
    debugPrint('HEADS present mounted=$mounted visible=$_visible claiming=$_claiming');
    if (!mounted || !_visible || _claiming) return;
    final receipt = widget.receipt;
    final generation = _generation;
    _claiming = true;
    _attempted = receipt;
    bool claimed = false;
    try {
      claimed = await widget.claim();
    } catch (_) {
      // Fail closed: no durable receipt, no bubble.
    }
    debugPrint('HEADS claimed=$claimed mounted=$mounted visible=$_visible');
    if (!mounted || generation != _generation) return;
    _claiming = false;
    if (!claimed || !_visible || receipt != widget.receipt) return;
    setState(() => _shown = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _generation || !_shown) return;
      if (!_visible) {
        _dismiss();
        return;
      }
      _expiry = Timer(const Duration(seconds: 5), _dismiss);
    });
  }

  void _dismiss() {
    _expiry?.cancel();
    _expiry = null;
    if (mounted && _shown) setState(() => _shown = false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll?.removeListener(_reconcile);
    _delay?.cancel();
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final insight = widget.insight;
    final reduced = animationsDisabled(context);
    final show = _visible && _shown;
    return AnimatedSize(
      duration: reduced ? Duration.zero : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: !show || insight == null ? const SizedBox.shrink() : Padding(
        padding: const EdgeInsets.fromLTRB(64, 0, 24, 8),
        child: Dismissible(
          key: ValueKey(_generation),
          direction: DismissDirection.horizontal,
          movementDuration: reduced
              ? Duration.zero : const Duration(milliseconds: 180),
          resizeDuration: null,
          onDismissed: (_) => _dismiss(),
          child: Semantics(
            key: const ValueKey('bandit_heads_up'),
            liveRegion: true,
            button: true,
            customSemanticsActions: {
              const CustomSemanticsAction(label: 'Dismiss Bandit heads-up'):
                  _dismiss,
            },
            hint: 'Open Bandit or swipe horizontally to dismiss.',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () {
                  _dismiss();
                  unawaited(widget.onOpen(insight.draft));
                },
                borderRadius: BorderRadius.circular(16),
                child: CustomPaint(
                  painter: const _SpeechTail(),
                  child: Container(
                    margin: const EdgeInsets.only(top: 7),
                    decoration: BoxDecoration(
                      color: const Color(0xFF30214B),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    child: Text(insight.message,
                      style: const TextStyle(
                        color: Color(0xFFF4EEFF),
                        fontSize: 13,
                        height: 1.3,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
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

class _SpeechTail extends CustomPainter {
  const _SpeechTail();

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width < 30 ? size.width / 2 : 21.0;
    final path = Path()
      ..moveTo(x - 7, 8)
      ..lineTo(x, 0)
      ..lineTo(x + 7, 8)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFF30214B));
  }

  @override
  bool shouldRepaint(covariant _SpeechTail oldDelegate) => false;
}
