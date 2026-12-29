import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/theme/notel_colors.dart';

/// The 2026 launch uses the same Denver date boundary as the server's
/// Wrapped generation tick. Reaching zero opens the launch day, not a
/// promise that this account already has a generated deck.
final wrapped2026Launch = DateTime.utc(2026, 12, 31, 7);
final _teaserStart = DateTime.utc(2026, 12, 1, 7);
final _launchDayEnd = DateTime.utc(2027, 1, 1, 7);

int wrappedSecondsUntilLaunch(DateTime now) {
  final milliseconds = wrapped2026Launch.difference(now).inMilliseconds;
  return math.max(0, (milliseconds + 999) ~/ 1000);
}

bool wrapped2026TeaserVisible(DateTime now) =>
    !now.isBefore(_teaserStart) && now.isBefore(_launchDayEnd);

const _navy = Color(0xff0b101c);
const _white = Color(0xfffaf8ff);
const _purple = Color(0xffb9a5ff);
const _muted = Color(0xffa69acb);

/// Shown only after the normal availability and owner-bound replay checks
/// return no deck/file. The visual loop never owns the countdown. There
/// is no video decoder, network poll or incrementing local time counter.
class WrappedLaunchTeaser extends StatefulWidget {
  final DateTime Function() now;

  const WrappedLaunchTeaser({super.key, required this.now});

  @override
  State<WrappedLaunchTeaser> createState() => _WrappedLaunchTeaserState();
}

class _WrappedLaunchTeaserState extends State<WrappedLaunchTeaser>
    with WidgetsBindingObserver {
  Timer? _timer;
  late DateTime _now;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _now = widget.now();
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (!wrapped2026TeaserVisible(_now)) return;
    // After zero, the copy is stable for the rest of launch day.
    final delay = _now.isBefore(wrapped2026Launch)
        ? Duration(milliseconds: 1000 - _now.millisecondsSinceEpoch % 1000)
        : _launchDayEnd.difference(_now);
    _timer = Timer(delay, _refresh);
  }

  void _refresh() {
    if (!mounted) return;
    setState(() => _now = widget.now());
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    } else {
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!wrapped2026TeaserVisible(_now)) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text(
          "Your Wrapped isn't ready yet. "
          'It arrives at the end of the year.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 15,
            height: 1.5,
          ),
        ),
      );
    }

    final seconds = wrappedSecondsUntilLaunch(_now);
    final accessible = MediaQuery.textScalerOf(context).scale(16) > 16.1;
    return ColoredBox(
      color: _navy,
      child: SizedBox.expand(
        child: accessible
            ? _AccessibleTeaser(seconds: seconds)
            : Center(
                child: FittedBox(
                  child: SizedBox(
                    width: 360,
                    height: 640,
                    child: Stack(
                      fit: StackFit.expand,
                      clipBehavior: Clip.hardEdge,
                      children: [
                        const _WrappedArtwork(),
                        _at(106, const Text('Tabs', style: _smallBrand)),
                        _at(
                          142,
                          Text(
                            seconds > 0 ? 'COMING SOON' : 'COMING TODAY',
                            style: _eyebrow,
                          ),
                        ),
                        _at(
                          220,
                          const Text('WRAPPED', style: _hero),
                        ),
                        _at(312, const Text('2026', style: _year)),
                        _at(
                          384,
                          const Text(
                            'Your year, one story.',
                            style: _subtitle,
                          ),
                        ),
                        _at(465, _Countdown(seconds: seconds)),
                        _at(
                          520,
                          const Text('DECEMBER 31', style: _date),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _at(double y, Widget child) => Positioned(
        top: y,
        left: 0,
        right: 0,
        child: FractionalTranslation(
          translation: const Offset(0, -.5),
          child: Center(child: child),
        ),
      );
}

const _smallBrand = TextStyle(
  fontFamily: 'Montserrat', fontSize: 13, fontWeight: FontWeight.w700,
  color: Color(0xffd9d3f8),
);
const _eyebrow = TextStyle(
  fontFamily: 'Montserrat', fontSize: 11, fontWeight: FontWeight.w700,
  letterSpacing: 2, color: Color(0xffb5a4f3),
);
const _hero = TextStyle(
  fontFamily: 'Anton', fontSize: 67, color: _white,
  height: 1.0, fontWeight: FontWeight.normal,
);
const _year = TextStyle(
  fontFamily: 'Anton', fontSize: 95, color: _purple,
  height: 1.0, fontWeight: FontWeight.normal,
);
const _subtitle = TextStyle(
  fontFamily: 'Montserrat', fontSize: 12, fontWeight: FontWeight.w700,
  color: Color(0xffd4cde9),
);
const _date = TextStyle(
  fontFamily: 'Montserrat', fontSize: 9, fontWeight: FontWeight.w700,
  letterSpacing: 2, color: Color(0xffc7b8fd),
);

/// Only the artwork is repainted on animation frames. The type is anchored
/// and remains separate from this transform. Reduced motion stops the loop.
class _WrappedArtwork extends StatefulWidget {
  const _WrappedArtwork();

  @override
  State<_WrappedArtwork> createState() => _WrappedArtworkState();
}

class _WrappedArtworkState extends State<_WrappedArtwork>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop;

  @override
  void initState() {
    super.initState();
    _loop = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) || !TickerMode.valuesOf(context).enabled) {
      _loop.stop();
      _loop.value = 0;
    } else if (!_loop.isAnimating) {
      _loop.repeat();
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _loop,
        child: Image.asset(
          'assets/wrapped/swirl_cover.webp',
          fit: BoxFit.cover,
          cacheWidth: 1080,
          excludeFromSemantics: true,
        ),
        builder: (context, child) {
          final phase = math.pi * 2 * _loop.value;
          return Transform.scale(
            scale: 1.012 + .023 * (1 - math.cos(phase)),
            child: Transform.translate(
              offset: Offset(0, 4.5 * math.sin(phase)),
              child: child,
            ),
          );
        },
      ),
    );
  }
}

class _Countdown extends StatelessWidget {
  final int seconds;
  final bool accessible;
  const _Countdown({required this.seconds, this.accessible = false});

  @override
  Widget build(BuildContext context) {
    if (seconds == 0) {
      return const Text(
        'Preparing your recap…',
        key: ValueKey('wrappedLaunchPending'),
        style: _subtitle,
        textAlign: TextAlign.center,
      );
    }
    final values = [
      seconds ~/ 86400, seconds % 86400 ~/ 3600,
      seconds % 3600 ~/ 60, seconds % 60,
    ];
    const labels = ['DAYS', 'HRS', 'MIN', 'SEC'];
    final parts = <Widget>[];
    for (var i = 0; i < values.length; i++) {
      parts.add(
        SizedBox(
          width: accessible ? 86 : 70,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                values[i].toString().padLeft(2, '0'),
                key: ValueKey('wrappedCountdown_${labels[i]}'),
                style: const TextStyle(
                  fontFamily: 'Anton', fontSize: 32.5, height: 1.15,
                  color: _white, fontWeight: FontWeight.normal,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                labels[i],
                style: const TextStyle(
                  fontFamily: 'Montserrat', fontSize: 9,
                  fontWeight: FontWeight.w700, color: _muted,
                ),
              ),
            ],
          ),
        ),
      );
      if (!accessible && i != values.length - 1) {
        parts.add(const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Text(':', style: TextStyle(
            fontFamily: 'Anton', fontSize: 25, color: Color(0xff7464ab),
          )),
        ));
      }
    }
    return Semantics(
      label: '${values[0]} days, ${values[1]} hours, '
          '${values[2]} minutes, ${values[3]} seconds until launch day',
      excludeSemantics: true,
      child: accessible
          ? Wrap(alignment: WrapAlignment.center, runSpacing: 16, children: parts)
          : Row(mainAxisSize: MainAxisSize.min, children: parts),
    );
  }
}

/// Large text uses an unscaled, scrollable layout instead of squeezing a
/// bigger system font into the fixed-ratio artwork.
class _AccessibleTeaser extends StatelessWidget {
  final int seconds;
  const _AccessibleTeaser({required this.seconds});

  @override
  Widget build(BuildContext context) {
    // Match the fixed-ratio artwork's centered composition when the
    // content fits. When large type or a short viewport requires more
    // room, keep the entire countdown reachable by scrolling.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0.0, constraints.maxHeight - 64),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text('Tabs', style: _smallBrand),
              const SizedBox(height: 24),
              Text(seconds > 0 ? 'COMING SOON' : 'COMING TODAY', style: _eyebrow),
              const SizedBox(height: 24),
              const FittedBox(child: Text('WRAPPED', style: _hero)),
              const FittedBox(child: Text('2026', style: _year)),
              const SizedBox(height: 24),
              const Text('Your year, one story.', style: _subtitle),
              const SizedBox(height: 32),
              _Countdown(seconds: seconds, accessible: true),
              const SizedBox(height: 24),
              const Text('DECEMBER 31', style: _date),
            ],
          ),
        ),
      ),
    );
  }
}
