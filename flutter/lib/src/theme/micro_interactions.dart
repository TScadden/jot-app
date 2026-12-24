import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/theme/animations.dart';

/// Tap micro-interactions (Dec 2026).
///
/// Four techniques taken from a motion reference the founder sent, each
/// one giving a tap its own payoff frame instead of a silent state
/// change:
///
/// 1. [PopCheck] — overshoot, then click into place (habit check-in).
/// 2. [ConfirmInPlaceIconButton] — confirm in the same spot, no toast
///    (share buttons).
/// 3. [ProgressInPlaceButton] — show progress where they tapped, then
///    a tick (Export PDF).
/// 4. [AttentionBell] — swing first, badge second (community alerts).
///
/// House rules, same as `animations.dart`: every widget here renders its
/// final state instantly when [animationsDisabled] is true, controllers
/// are disposed with their widget, and nothing ticks when idle.

/// Standard payoff curve: pushes a little past the target, then settles.
const Curve kPayoffCurve = Curves.easeOutBack;

/// ── 1. Overshoot, then click into place ─────────────────────────────
///
/// A check mark that scales up past full size and settles when [checked]
/// turns true, and simply disappears when it turns false. Used by the
/// habit check-in pill, whose tick used to appear with no transition.
class PopCheck extends StatefulWidget {
  const PopCheck({
    super.key,
    required this.checked,
    required this.color,
    this.size = 14,
  });

  /// Whether the tick is showing.
  final bool checked;

  /// Tick color.
  final Color color;

  /// Tick size in logical pixels.
  final double size;

  @override
  State<PopCheck> createState() => _PopCheckState();
}

class _PopCheckState extends State<PopCheck>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
    reverseDuration: const Duration(milliseconds: 140),
    value: widget.checked ? 1 : 0,
  );

  @override
  void didUpdateWidget(PopCheck old) {
    super.didUpdateWidget(old);
    if (widget.checked == old.checked) return;
    if (widget.checked) {
      _c.forward(from: 0);
    } else {
      _c.reverse();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(Icons.check_rounded,
        size: widget.size, color: widget.color, semanticLabel: 'Done');
    if (animationsDisabled(context)) {
      return widget.checked ? icon : const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        // Fully hidden takes no space and no semantics, so "Check in"
        // stays centred and nothing announces "Done".
        if (_c.value == 0) return const SizedBox.shrink();
        final t = kPayoffCurve.transform(_c.value.clamp(0.0, 1.0));
        return SizedBox(
          width: widget.size,
          child: Opacity(
            // Fades in over the first third, so the overshoot reads as
            // a pop rather than a shape growing out of nothing.
            opacity: (_c.value * 3).clamp(0.0, 1.0),
            child: Transform.scale(scale: t, child: child),
          ),
        );
      },
      child: icon,
    );
  }
}

/// ── 2. Confirm in the same spot ─────────────────────────────────────
///
/// An [IconButton] that turns into a tick for [holdFor] after its action
/// resolves, then turns back. The confirmation lands where the finger
/// already is instead of as a snack bar at the other end of the screen.
class ConfirmInPlaceIconButton extends StatefulWidget {
  const ConfirmInPlaceIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.confirmIcon = Icons.check_rounded,
    this.tooltip,
    this.confirmTooltip,
    this.size = 22,
    this.color,
    this.confirmColor,
    this.holdFor = const Duration(milliseconds: 1400),
  });

  /// The resting icon.
  final IconData icon;

  /// The icon shown while confirming.
  final IconData confirmIcon;

  /// The action. The tick shows once this future completes without
  /// throwing; a thrown error leaves the resting icon in place, so a
  /// failed share never reads as a successful one.
  final Future<void> Function() onPressed;

  final String? tooltip;
  final String? confirmTooltip;
  final double size;
  final Color? color;
  final Color? confirmColor;
  final Duration holdFor;

  @override
  State<ConfirmInPlaceIconButton> createState() =>
      _ConfirmInPlaceIconButtonState();
}

class _ConfirmInPlaceIconButtonState extends State<ConfirmInPlaceIconButton> {
  bool _confirming = false;
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    _busy = true;
    try {
      await widget.onPressed();
      if (!mounted) return;
      setState(() => _confirming = true);
      await Future<void>.delayed(widget.holdFor);
      if (!mounted) return;
      setState(() => _confirming = false);
    } catch (_) {
      // Leave the resting icon: nothing to confirm.
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? IconTheme.of(context).color;
    final confirmColor = widget.confirmColor ?? color;
    final instant = animationsDisabled(context);
    return IconButton(
      tooltip: _confirming
          ? (widget.confirmTooltip ?? 'Done')
          : widget.tooltip,
      onPressed: _confirming ? null : () => _run(),
      icon: AnimatedSwitcher(
        duration: instant ? Duration.zero : const Duration(milliseconds: 220),
        transitionBuilder: (child, anim) => ScaleTransition(
          scale: instant
              ? const AlwaysStoppedAnimation(1.0)
              : CurvedAnimation(parent: anim, curve: kPayoffCurve),
          child: FadeTransition(opacity: anim, child: child),
        ),
        child: Icon(
          _confirming ? widget.confirmIcon : widget.icon,
          key: ValueKey<bool>(_confirming),
          size: widget.size,
          color: _confirming ? confirmColor : color,
          semanticLabel: _confirming ? 'Done' : widget.tooltip,
        ),
      ),
    );
  }
}

/// ── 3. Show progress where they tapped ──────────────────────────────
///
/// An outlined button whose label is replaced by a spinner while its
/// action runs and by a tick when it finishes, so a slow export reports
/// itself inside the control the user pressed.
class ProgressInPlaceButton extends StatefulWidget {
  const ProgressInPlaceButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.color,
    this.doneLabel = 'Done',
    this.holdFor = const Duration(milliseconds: 1600),
  });

  final String label;
  final String doneLabel;

  /// Null disables the button, as on any button.
  final Future<void> Function()? onPressed;

  final Color color;
  final Duration holdFor;

  @override
  State<ProgressInPlaceButton> createState() => _ProgressInPlaceButtonState();
}

enum _Phase { rest, working, done }

class _ProgressInPlaceButtonState extends State<ProgressInPlaceButton> {
  _Phase _phase = _Phase.rest;

  Future<void> _run() async {
    final action = widget.onPressed;
    if (action == null || _phase != _Phase.rest) return;
    setState(() => _phase = _Phase.working);
    try {
      await action();
      if (!mounted) return;
      setState(() => _phase = _Phase.done);
      await Future<void>.delayed(widget.holdFor);
    } catch (_) {
      // Fall through: back to rest, the caller reports the failure.
    }
    if (!mounted) return;
    setState(() => _phase = _Phase.rest);
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
        color: widget.color, fontSize: 13, fontWeight: FontWeight.bold);
    final Widget child = switch (_phase) {
      _Phase.rest => Text(widget.label, style: style),
      _Phase.working => SizedBox(
          key: const Key('progressInPlaceSpinner'),
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
              strokeWidth: 2.2, color: widget.color),
        ),
      _Phase.done => Row(
          key: const Key('progressInPlaceDone'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_rounded, size: 17, color: widget.color),
            const SizedBox(width: 5),
            Text(widget.doneLabel, style: style),
          ],
        ),
    };
    final instant = animationsDisabled(context);
    return OutlinedButton(
      onPressed:
          widget.onPressed == null || _phase != _Phase.rest ? null : _run,
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: widget.color),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: AnimatedSwitcher(
        duration: instant ? Duration.zero : const Duration(milliseconds: 200),
        transitionBuilder: (c, anim) => ScaleTransition(
          scale: instant
              ? const AlwaysStoppedAnimation(1.0)
              : CurvedAnimation(parent: anim, curve: kPayoffCurve),
          child: FadeTransition(opacity: anim, child: c),
        ),
        child: child,
      ),
    );
  }
}

/// ── 4. Swing first, badge second ────────────────────────────────────
///
/// A bell that rocks once when [hasUnread] turns true and drops its dot
/// in afterwards, instead of the dot appearing with no warning. The
/// swing plays once per arrival, not on every rebuild.
class AttentionBell extends StatefulWidget {
  const AttentionBell({
    super.key,
    required this.hasUnread,
    required this.onPressed,
    required this.color,
    this.dotColor = const Color(0xFFFF5E62),
    this.tooltip = 'Notifications',
  });

  final bool hasUnread;
  final VoidCallback? onPressed;
  final Color color;
  final Color dotColor;
  final String tooltip;

  @override
  State<AttentionBell> createState() => _AttentionBellState();
}

class _AttentionBellState extends State<AttentionBell>
    with SingleTickerProviderStateMixin {
  /// 0 → 1 drives the swing; the dot lands over the last third.
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 820),
    value: widget.hasUnread ? 1 : 0,
  );

  @override
  void didUpdateWidget(AttentionBell old) {
    super.didUpdateWidget(old);
    if (widget.hasUnread == old.hasUnread) return;
    if (widget.hasUnread) {
      _c.forward(from: 0);
    } else {
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// Damped rock: right, back past centre, right again, settle.
  static double _swing(double t) {
    if (t >= 0.72) return 0;
    final p = t / 0.72;
    return 0.28 * (1 - p) * math.sin(p * 3 * math.pi);
  }

  @override
  Widget build(BuildContext context) {
    final instant = animationsDisabled(context);
    final dot = Positioned(
      top: 10,
      right: 10,
      child: SizedBox(
        width: 8,
        height: 8,
        child: DecoratedBox(
          decoration:
              BoxDecoration(color: widget.dotColor, shape: BoxShape.circle),
        ),
      ),
    );
    final button = IconButton(
      icon: Icon(Icons.notifications,
          color: widget.color, semanticLabel: widget.tooltip),
      onPressed: widget.onPressed,
    );
    if (instant) {
      return Stack(
        alignment: Alignment.center,
        children: [button, if (widget.hasUnread) dot],
      );
    }
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = _c.value;
        // Badge rides in over the tail of the swing.
        final badge = ((t - 0.58) / 0.3).clamp(0.0, 1.0);
        return Stack(
          alignment: Alignment.center,
          children: [
            Transform.rotate(angle: _swing(t), child: child),
            if (widget.hasUnread && badge > 0)
              Positioned(
                top: 10,
                right: 10,
                child: Transform.scale(
                  scale: kPayoffCurve.transform(badge),
                  child: SizedBox(
                    width: 8,
                    height: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                          color: widget.dotColor, shape: BoxShape.circle),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
      child: button,
    );
  }
}
