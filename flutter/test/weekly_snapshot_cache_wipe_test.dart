import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';

/// Vera BLOCKING fix (Oct 30, 2026): the Weekly Snapshot session
/// cache is account-bound health data, so the AccountActions
/// logout / reset / delete wipe (`_clearDefaultCaches`, which all
/// three funnels route through) must purge it — a departed
/// account's cached week must not survive logout in app-session
/// memory behind the login/register owner-mismatch guard.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cache = WeeklySnapshotCache.instance;

  WeeklySnapshotMetricData dataFor(SnapshotMetric metric) {
    final now = DateTime.now();
    return WeeklySnapshotMetricData(
      metric: metric,
      points: List.generate(7, (i) {
        final d = now.subtract(Duration(days: 6 - i));
        return DailySnapshotPoint(
          dateStr: d.toIso8601String().substring(0, 10),
          dayLabel: 'D$i',
          value: 6.0 + i * 0.25,
        );
      }),
      averageOrTotalText: 'Avg for ${metric.displayName}',
    );
  }

  setUp(() => cache.clear());
  tearDown(() => cache.clear());

  test(
      'logout wipe (AccountActions.clearDefaultCaches) empties a '
      'populated WeeklySnapshotCache and drops its owner binding',
      () async {
    // Bind the singleton to account A (the login-funnel call on an
    // empty, unowned cache binds without dropping anything), then
    // populate it as account A's Home visit would.
    expect(cache.clearIfOwnerMismatch('a@example.com'), isFalse);
    expect(cache.ownerEmail, 'a@example.com');
    cache.store(
        SnapshotMetric.sleepHours, dataFor(SnapshotMetric.sleepHours));
    cache.store(SnapshotMetric.restingHeartRate,
        dataFor(SnapshotMetric.restingHeartRate));
    expect(cache.lookup(SnapshotMetric.sleepHours), isNotNull);
    expect(cache.lookup(SnapshotMetric.restingHeartRate), isNotNull);

    await AccountActions.clearDefaultCaches();

    expect(cache.lookup(SnapshotMetric.sleepHours), isNull);
    expect(cache.lookup(SnapshotMetric.restingHeartRate), isNull);
    expect(cache.ownerEmail, isNull);
  });

  test('the real logout cache wipe leaves the next owner no Logs or Battery state',
      () async {
    const first = 'cache-owner-a@example.com';
    const second = 'cache-owner-b@example.com';
    final now = DateTime.now();
    final today = batteryDateKey(now);
    final storage = <String, String>{};
    Future<String?> read(String key) async => storage[key];
    Future<void> write(String key, String value) async {
      storage[key] = value;
    }
    Future<void> remove(String key) async {
      storage.remove(key);
    }

    final offline = OfflineSyncSnapshot.instance;
    offline.debugSetStore(read: read, write: write, delete: remove);
    addTearDown(offline.debugReset);
    await offline.warmFromDisk(currentEmail: first);
    await offline.savePull({
      'entries': [
        {'timestamp': now.millisecondsSinceEpoch},
      ],
    }, owner: first);
    cache.clearIfOwnerMismatch(first);
    cache.store(SnapshotMetric.logs, dataFor(SnapshotMetric.logs));

    final battery = EnergyBatteryStore.instance;
    battery.debugSetStore(read: read, write: write, delete: remove);
    addTearDown(battery.clear);
    await battery.warmFromDisk(currentEmail: first);
    final departedStamp = battery.ownerStamp;
    battery.noteRecentHistoryCheck(
        stamp: departedStamp, date: today, complete: true);
    expect(offline.peekLogWeek(first)?.timestamps, hasLength(1));
    expect(battery.recentHistoryCompleteFor(today), isTrue);

    // The app's real cache teardown, then the new account's owner bindings.
    await AccountActions.clearDefaultCaches();
    cache.clearIfOwnerMismatch(second);
    await offline.warmFromDisk(currentEmail: second);
    await battery.warmFromDisk(currentEmail: second);
    battery.noteRecentHistoryCheck(
        stamp: departedStamp, date: today, complete: true);

    expect(cache.lookup(SnapshotMetric.logs), isNull);
    expect(offline.peekLogWeek(first), isNull);
    expect(offline.peekLogWeek(second), isNull);
    expect(battery.ownerEmail, second);
    expect(battery.recentHistoryCompleteFor(today), isNull);
    expect(resolveTodayBattery(
        store: battery, today: today, expectedOwnerEmail: first,
        ).stackState.mode, BatteryStackMode.noData);
  });

}
