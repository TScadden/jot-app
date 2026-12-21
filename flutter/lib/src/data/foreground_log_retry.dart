import 'dart:async';

import 'package:flutter/foundation.dart';

/// Schedules another foreground opportunity for durable, unsent log creates.
/// The outbox still owns all persistence, POSTs and confirmations. This
/// coordinator deliberately has no network-status dependency: a Wi-Fi icon
/// is not evidence that the app's own authenticated endpoint is reachable.
///
/// Sleeps whenever its queue is empty, stops when the app is backgrounded or
/// the session exits Home, and backs off on failure to avoid a request loop.
class ForegroundLogRetry {
  ForegroundLogRetry({
    required this.changes,
    required this.hasPending,
    required this.canRun,
    required this.retry,
    this.initialDelay = const Duration(seconds: 15),
    this.maxDelay = const Duration(minutes: 2),
  }) : _delay = initialDelay;

  final Listenable changes;
  final bool Function() hasPending;
  final bool Function() canRun;
  final Future<bool> Function() retry;
  final Duration initialDelay;
  final Duration maxDelay;
  Duration _delay;
  Timer? _timer;
  bool _active = false;
  bool _running = false;
  int _generation = 0;

  void start() {
    if (!_active) {
      _active = true;
      _delay = initialDelay;
      changes.addListener(_schedule);
    }
    _schedule();
  }

  void stop() {
    if (_active) changes.removeListener(_schedule);
    _active = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    _delay = initialDelay;
  }

  void dispose() => stop();

  void _schedule() {
    if (!_active || !canRun() || !hasPending()) {
      _timer?.cancel();
      _timer = null;
      if (!hasPending()) _delay = initialDelay;
      return;
    }
    if (_timer != null || _running) return;
    _timer = Timer(_delay, () {
      _timer = null;
      unawaited(_attempt());
    });
  }

  Future<void> _attempt() async {
    if (!_active || !canRun() || !hasPending() || _running) return;
    _running = true;
    final generation = _generation;
    bool confirmed = false;
    try {
      confirmed = await retry();
    } catch (_) {
      // A connection or credential read may throw; the existing outbox
      // stays intact. Schedule another attempt rather than losing this pump.
    } finally {
      _running = false;
      if (generation == _generation) {
        final doubled = _delay * 2;
        _delay = confirmed ? initialDelay :
            (doubled > maxDelay ? maxDelay : doubled);
      }
      _schedule();
    }
  }
}
