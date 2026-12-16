import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';

/// In-memory breadcrumb ring buffer (design §1.5, J-C 11): 20
/// entries, monotonic timestamps. Never persisted, serialized or
/// logged — the only on-disk copy is inside a queued report.
class Breadcrumbs {
  static const capacity = 20;
  static const maxAge = Duration(minutes: 15);

  /// Monotonic milliseconds (a Stopwatch by default, so wall-clock
  /// changes cannot reorder the trail); injectable for tests.
  final int Function() _nowMs;
  final List<(Crumb, int, bool)> _ring = [];

  Breadcrumbs({int Function()? nowMs}) : _nowMs = nowMs ?? _monotonic();

  static int Function() _monotonic() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  void add(Crumb crumb, {bool ok = true}) {
    if (_ring.length == capacity) _ring.removeAt(0);
    _ring.add((crumb, _nowMs(), ok));
  }

  /// Entries from the last 15 minutes (at most the 20 the ring
  /// holds), as whole seconds before now — the failure.
  List<CrumbEntry> snapshot() {
    final now = _nowMs();
    return [
      for (final (crumb, at, ok) in _ring)
        if (now - at <= maxAge.inMilliseconds)
          CrumbEntry(crumb, (now - at) ~/ 1000, ok),
    ];
  }

  void clear() => _ring.clear();
}
