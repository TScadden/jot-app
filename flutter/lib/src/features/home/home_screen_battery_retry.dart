part of 'home_screen.dart';

typedef _BatteryRetryKey = ({
  EnergyBatteryStoreStamp stamp,
  String date,
});

/// Shared for this store across short Home mounts. It does not keep a widget,
/// timer or health data alive after navigation.
final _batteryRetryBudgets = Expando<_BatteryRetryBudget>();

class _BatteryRetryBudget {
  static const _delays = [
    Duration(seconds: 75),
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(minutes: 30),
  ];

  _BatteryRetryKey? _key;
  DateTime? _nextAt;
  int _attempts = 0;

  Duration delay(_BatteryRetryKey key, DateTime now) {
    if (_key != key) {
      _key = key;
      _attempts = 0;
      _nextAt = now.add(_delays.first);
    }
    final remaining = _nextAt!.difference(now);
    // Never resume by immediately starting potentially heavy provider work.
    return remaining <= Duration.zero ? const Duration(seconds: 5) : remaining;
  }

  void noteAttempt(_BatteryRetryKey key, DateTime now) {
    delay(key, now);
    if (_attempts < _delays.length - 1) _attempts++;
    _nextAt = now.add(_delays[_attempts]);
  }
}

extension _HomeBatteryRetry on _HomeScreenState {
  EnergyBatteryStore get _energyBattery =>
      widget.energyBatteryStore ?? EnergyBatteryStore.instance;

  _BatteryRetryKey? _batteryRetryKey() {
    if (!mounted ||
        !_batteryRetryForeground ||
        _batteryToday?.breakdownData.canRetryHistory != true ||
        _batteryRetryPermissionBlocked ||
        (defaultTargetPlatform != TargetPlatform.android &&
            !widget.debugEnableBatteryAutoRetry) ||
        (!widget.debugEnableBatteryAutoRetry &&
            (widget.dailyScoreSnapshotCapture != null ||
                widget.healthHistoryStore != null ||
                widget.energyBatteryStore != null))) {
      return null;
    }
    final expectedOwner = widget.email?.trim().toLowerCase();
    final store = _energyBattery;
    final stamp = store.ownerStamp;
    if (expectedOwner == null ||
        expectedOwner.isEmpty ||
        !store.isLoaded ||
        stamp.email != expectedOwner) {
      return null;
    }
    return (stamp: stamp, date: historyDateStr(DateTime.now()));
  }

  void _cancelBatteryRetryTimer() {
    _batteryRetryTimer?.cancel();
    _batteryRetryTimer = null;
  }

  void _scheduleBatteryHistoryRetry() {
    final key = _batteryRetryKey();
    if (key == null) {
      _cancelBatteryRetryTimer();
      return;
    }
    if (_batteryRetryTimer != null || _batteryRetryInProgress) return;
    final budget = _batteryRetryBudgets[_energyBattery] ??= _BatteryRetryBudget();
    _batteryRetryTimer = Timer(budget.delay(key, DateTime.now()), () {
      _batteryRetryTimer = null;
      unawaited(_autoRetryBatteryHistory(key, budget));
    });
  }

  Future<void> _autoRetryBatteryHistory(
    _BatteryRetryKey key,
    _BatteryRetryBudget budget,
  ) async {
    final currentKey = _batteryRetryKey();
    if (currentKey != key) {
      if (currentKey != null) unawaited(_refreshEnergyBattery());
      return;
    }
    if (_batteryRetryInProgress) return;
    _batteryRetryInProgress = true;
    try {
      final hc = widget.healthConnectService ?? _healthRepo.hc;
      final available = await hc.isAvailable().timeout(
        const Duration(seconds: 5),
      );
      final granted = available
          ? await hc.getGrantedPermissions().timeout(const Duration(seconds: 5))
          : const <String>{};
      if (_batteryRetryKey() != key) return;
      if (!granted.contains('android.permission.health.READ_HEART_RATE')) {
        _batteryRetryPermissionBlocked = true;
        return;
      }
      budget.noteAttempt(key, DateTime.now());
      await _retryBatteryHistory();
    } catch (_) {
      // Transport errors are not "no data"; delay before any next attempt.
      if (_batteryRetryKey() == key) {
        budget.noteAttempt(key, DateTime.now());
      }
    } finally {
      _batteryRetryInProgress = false;
      if (mounted) _scheduleBatteryHistoryRetry();
    }
  }
}
