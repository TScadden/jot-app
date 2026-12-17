import 'report_vocab.dart';

/// Immutable snapshot of a single breadcrumb ready for the wire payload.
class BreadcrumbEntry {
  const BreadcrumbEntry({
    required this.action,
    required this.offsetSeconds,
    required this.ok,
  });

  final Crumb action;
  final int offsetSeconds;
  final bool ok;

  Map<String, Object> toWire() => <String, Object>{
        'a': action.wire,
        's': offsetSeconds,
        'o': ok ? CrumbOutcome.ok.wire : CrumbOutcome.failed.wire,
      };
}

class _RecordedCrumb {
  const _RecordedCrumb({
    required this.action,
    required this.monotonicMs,
    required this.ok,
  });

  final Crumb action;
  final int monotonicMs;
  final bool ok;
}

/// Fixed-capacity in-memory ring buffer of recent actions and screens
/// (SPEC-P3-DESIGN.md Chapter 2 field 10 & Chapter 3 section 1.5).
///
/// Never persisted, serialized, or logged outside a built report.
/// Uses monotonic [Stopwatch] time so wall-clock changes cannot reorder it.
class Breadcrumbs {
  Breadcrumbs({int Function()? monotonicMs})
      : _monotonicMs = monotonicMs ?? _defaultStopwatchMs;

  static const int capacity = 20;
  static const int maxWindowSeconds = 15 * 60; // 900 seconds
  static const int maxWindowMs = maxWindowSeconds * 1000;

  static final Stopwatch _sharedStopwatch = Stopwatch()..start();
  static int _defaultStopwatchMs() => _sharedStopwatch.elapsedMilliseconds;

  final int Function() _monotonicMs;
  final List<_RecordedCrumb> _entries = <_RecordedCrumb>[];

  int get length => _entries.length;

  void add(Crumb action, {bool ok = true}) {
    final nowMs = _monotonicMs();
    if (_entries.length >= capacity) {
      _entries.removeAt(0);
    }
    _entries.add(
      _RecordedCrumb(
        action: action,
        monotonicMs: nowMs,
        ok: ok,
      ),
    );
  }

  /// Returns a snapshot ordered oldest-to-newest, excluding any entries older
  /// than 15 minutes (900 seconds) before [nowMs].
  List<BreadcrumbEntry> snapshot({int? nowMs}) {
    final refMs = nowMs ?? _monotonicMs();
    final result = <BreadcrumbEntry>[];
    for (final item in _entries) {
      final ageMs = refMs - item.monotonicMs;
      if (ageMs < 0 || ageMs > maxWindowMs) continue;
      final offsetSeconds = ageMs ~/ 1000;
      if (offsetSeconds < 0 || offsetSeconds > maxWindowSeconds) continue;
      result.add(
        BreadcrumbEntry(
          action: item.action,
          offsetSeconds: offsetSeconds,
          ok: item.ok,
        ),
      );
    }
    return result;
  }

  /// Clears all in-memory crumbs (called on sign-out / session expiry).
  void clear() {
    _entries.clear();
  }
}
