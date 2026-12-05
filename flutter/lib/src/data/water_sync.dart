/// Water / Liquid Intake — pushes changed Tabs-day totals to the
/// server (SPEC water_sync; server contract POST
/// /api/water/daily-totals, session auth via TabsBackend).
///
/// - Debounced on store change, plus an explicit [syncNow] on app
///   resume / home landing.
/// - Rows are computed at push time by summing entries (D9); the
///   store only tracks WHICH days changed, with a revision, so a day
///   changed mid-push stays dirty.
/// - Failures keep the days dirty and retry on the next trigger.
///   Never blocks logging; never surfaces to the user.
/// - Feature off (D12) → nothing is pushed.
library;

import 'dart:async';

import 'package:tabs_lab/src/data/water_store.dart';

typedef WaterTotalsPush = Future<bool> Function(
    List<Map<String, dynamic>> rows);

class WaterSync {
  /// Server batch ceiling (SPEC: max 366 rows per request).
  static const int maxRowsPerBatch = 366;

  final WaterStore store;
  final WaterTotalsPush push;
  final Duration debounce;

  WaterSync({
    required this.store,
    required this.push,
    this.debounce = const Duration(seconds: 2),
  });

  Timer? _timer;
  bool _attached = false;
  Future<bool>? _inFlight;

  void attach() {
    if (_attached) return;
    _attached = true;
    store.addListener(_onStoreChanged);
  }

  void detach() {
    _attached = false;
    store.removeListener(_onStoreChanged);
    _timer?.cancel();
    _timer = null;
  }

  void _onStoreChanged() {
    if (!_attached || !store.hasDirtyDays) return;
    _timer?.cancel();
    _timer = Timer(debounce, () {
      _timer = null;
      unawaited(syncNow());
    });
  }

  /// Pushes every dirty day. Single-flight: concurrent triggers join
  /// the running push. True when nothing is left to push.
  Future<bool> syncNow() {
    final inFlight = _inFlight;
    if (inFlight != null) return inFlight;
    late final Future<bool> f;
    f = _syncImpl().whenComplete(() {
      if (identical(_inFlight, f)) _inFlight = null;
    });
    _inFlight = f;
    return f;
  }

  Future<bool> _syncImpl() async {
    if (!store.isWarmed || !store.featureEnabled) return false;
    final snapshot = store.dirtySnapshot();
    if (snapshot.isEmpty) return true;
    final days = snapshot.keys.toList()..sort();
    var allOk = true;
    for (var i = 0; i < days.length; i += maxRowsPerBatch) {
      final batch = days.sublist(
          i,
          i + maxRowsPerBatch > days.length
              ? days.length
              : i + maxRowsPerBatch);
      final rows = [for (final d in batch) store.dayTotal(d).toServerRow()];
      bool ok;
      try {
        ok = await push(rows);
      } catch (_) {
        ok = false;
      }
      if (!ok) {
        allOk = false;
        continue;
      }
      await store.markSynced({for (final d in batch) d: snapshot[d]!});
    }
    return allOk && !store.hasDirtyDays;
  }
}
