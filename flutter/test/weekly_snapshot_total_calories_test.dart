import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'test_helpers.dart';

class _CaloriesHc extends HealthConnectService {
  int totalReads=0, activeReads=0;
  bool fails=false;
  final String today;
  final String yesterday;
  _CaloriesHc(this.today,this.yesterday);
  @override
  Future<HcAvailability> probeAvailability() async => fakeHcSnapshot();
  @override
  Future<HcReadOutcome<List<({String date,int kcal})>>> readTotalCaloriesHistoryWithOutcome(int days) async {
    totalReads++;
    expect(days,7);
    return fails ? HcReadOutcome(value:const [],errorCode:'FAILED') :
        HcReadOutcome(value:[(date:yesterday,kcal:2200),(date:today,kcal:1400)]);
  }
  @override
  Future<List<({String date,int kcal})>> readCaloriesHistory(int days) async {
    activeReads++;
    return [(date:today,kcal:200),(date:yesterday,kcal:300)];
  }
}

String dateKey(DateTime date) => date.toIso8601String().substring(0,10);

void main() {
  test('Weekly Snapshot uses actual total energy, not relabeled active calories', () async {
    final now=DateTime.now();
    final today=dateKey(now);
    final yesterday=dateKey(DateTime(now.year,now.month,now.day-1));
    final hc=_CaloriesHc(today,yesterday);
    final repo=HealthRepository(hc:hc);
    final data=await repo.loadSnapshot(SnapshotMetric.calories);
    expect(data.metric.displayName,'Total Calories');
    expect(data.points.last.value,1400);
    expect(data.points[data.points.length-2].value,2200);
    expect(data.points.where((p)=>p.value!=null).length,2);
    expect(data.averageOrTotalText,contains('3600'));
    expect(hc.totalReads,1);
    expect(hc.activeReads,0);
  });

  test('old active cache cannot appear as totals; new total cache survives offline and isolates owner',() async {
    final now=DateTime.now();
    final today=dateKey(now);
    final yesterday=dateKey(DateTime(now.year,now.month,now.day-1));
    final disk=OfflineSyncSnapshot.instance;
    final values=<String,String>{};
    disk.debugSetStore(read:(key) async=>values[key],
        write:(key,value) async{values[key]=value;},
        delete:(key) async{values.remove(key);});
    disk.debugReset();
    addTearDown(disk.debugReset);
    const owner='calories@example.test';
    await disk.warmFromDisk(currentEmail:owner);
    final hc=_CaloriesHc(today,yesterday);
    final health=HealthHistoryStore.testInstance();
    final mem=<String,String>{};
    health.debugSetStore(read:(key) async=>mem[key],
        write:(key,value) async{mem[key]=value;},delete:(key) async{mem.remove(key);});
    await health.warmFromDisk();
    await health.mergeRefresh([DailyBiometrics(date:today,caloriesKcal:200)]);
    final repo=HealthRepository(hc:hc,historyQueries:HealthHistoryQueries(hc:hc,store:health));
    expect(repo.peekLocalSnapshot(SnapshotMetric.calories,owner:owner),isNull);
    await repo.loadHomeSnapshot(SnapshotMetric.calories,owner:owner);
    await Future<void>.delayed(Duration.zero);
    expect(repo.peekLocalSnapshot(SnapshotMetric.calories,owner:owner)!.points.last.value,1400);
    expect(repo.peekLocalSnapshot(SnapshotMetric.calories,owner:'other@example.test'),isNull);
    disk.debugReset();
    await disk.warmFromDisk(currentEmail:owner);
    hc.fails=true;
    final data=await repo.loadHomeSnapshot(SnapshotMetric.calories,owner:owner);
    expect(data.points.last.value,1400);
    expect(hc.activeReads,0);
  });
}
