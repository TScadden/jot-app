import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/features/quicklog/history_log_health.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const owner = 'fixture@example.test';
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day - 1);
  final end = DateTime(start.year, start.month, start.day + 1);
  final log = start.add(const Duration(hours: 12)).millisecondsSinceEpoch;
  final key = tabsDayFormat(start);

  test('nearest real measurement, exact or up to five minutes; earlier wins tie', () {
    final a = HrSample(timeMs: log - 60000, bpm: 82);
    final b = HrSample(timeMs: log + 60000, bpm: 90);
    expect(HistoryLogHealth.nearestSample([a,b], log), same(a));
    expect(HistoryLogHealth.nearestSample([a,b], b.timeMs), same(b));
    expect(HistoryLogHealth.nearestSample([a,b], log + 360001), isNull);
    expect(HistoryLogHealth.nearestSample([], log), isNull);
    expect(HistoryLogHealth.nearestSample([HrSample(timeMs: log, bpm: 0)], log), isNull);
  });

  test('read only actual owned day records; zero spikes is not missing', () async {
    final h = HealthHistoryStore.testInstance();
    final disk = <String,String>{};
    h.debugSetStore(
      read: (key) async => disk[key],
      write: (key,value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    await h.warmFromDisk(currentEmail: owner);
    await h.mergeRefresh([DailyBiometrics(date: key, caloriesKcal: 1240, spikeCount: 0)]);
    final s = HeartDaySeriesStore.testInstance();
    final days = <String,String>{};
    String? index;
    s.debugSetIO(
      readDay: (key) async => days[key],
      writeDay: (key,value) async { days[key] = value; },
      deleteDay: (key) async { days.remove(key); },
      readIndex: () async => index,
      writeIndex: (value) async { index = value; },
    );
    await s.writeDay(
      dateStr: key,
      samples: [HrSample(timeMs: log, bpm: 82)],
      coveredThroughMs: end.millisecondsSinceEpoch,
      complete: true,
      ownerEmail: owner,
      verifiedFromMs: start.millisecondsSinceEpoch,
    );
    await s.pendingWrites;
    Future<HistoryLogHealth> read(String email, {bool current = true, int? timestamp}) =>
        HistoryLogHealth.read(logMs: timestamp ?? log, owner: email,
            isCurrent: () async => current, history: h, heart: s);
    final found = await read(owner);
    expect(found.heartRate?.bpm, 82);
    expect(found.calories, 1240);
    expect(found.spikes, 0);
    expect((await read(owner, timestamp: log + 360000)).heartRate, isNull);
    final missing = await read(owner, timestamp: start.subtract(const Duration(days: 1)).millisecondsSinceEpoch);
    expect(missing.calories, isNull);
    expect(missing.spikes, isNull);
    final wrong = await read('someone-else@example.test');
    expect(wrong.stamp, isNull);
    expect(wrong.heartRate, isNull);
    expect(wrong.calories, isNull);
    final expired = await read(owner, current: false);
    expect(expired.stamp, isNull);
    h.bindToAccount('someone-else@example.test');
    expect(h.stampIsCurrent(found.stamp!), isFalse);
  });
}
