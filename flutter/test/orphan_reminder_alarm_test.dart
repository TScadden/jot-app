import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/first_run_sync.dart';
import 'package:tabs_lab/src/data/reminder_alarm_sync.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'test_helpers.dart';

Map<String,dynamic> row(int id,{bool enabled=true}) => {
  'id':id,'title':'Example reminder','type':'FIXED',
  'fixedHour':9,'fixedMinute':0,'isEnabled':enabled,'daysOfWeekConfig':'',
};

void main(){
  test('confirmed empty list removes orphan daily reminders only',() async{
    final f=FakeReminderNotificationService();
    final stale=reminderSlotId(9,0);
    f.daily[stale]='9:0';
    f.daily[1003]='19:0';
    f.daily[770002]='9:0';
    f.daily[800000]='20:0';
    final confirmed=confirmedReminderModels({'reminders':'[]'})!;
    await pruneConfirmedOrphanedReminderAlarms(f,confirmed,isStillCurrent:()async=>true);
    expect(f.daily.containsKey(stale),isFalse);
    expect(f.daily.keys,containsAll([1003,770002,800000]));
    expect(f.cancelled,[stale]);
  });
  test('valid daily and weekly slots survive a remote delete or disable',() async{
    final f=FakeReminderNotificationService();
    final active=reminderSlotId(3,0), removed=reminderSlotId(4,0), disabled=reminderSlotId(5,0);
    f.daily[active]='9:0'; f.daily[removed]='9:0'; f.daily[disabled]='9:0';
    final confirmed=confirmedReminderModels({'reminders':[row(3),row(5,enabled:false)]})!;
    await pruneConfirmedOrphanedReminderAlarms(f,confirmed,isStillCurrent:()async=>true);
    expect(f.daily.keys,[active]);
    expect(f.cancelled.toSet(),{removed,disabled});
  });
  test('missing, malformed, partially unknown profiles cannot authorize sweep',(){
    expect(confirmedReminderModels({}),isNull);
    expect(confirmedReminderModels({'reminders':'malformed'}),isNull);
    expect(confirmedReminderModels({'reminders':[row(3),42]}),isNull);
    expect(confirmedReminderModels({'reminders':[row(0)]}),isNull);
  });
  test('superseded session cannot cancel pending reminders',() async{
    final f=FakeReminderNotificationService();
    final alarm=reminderSlotId(9,0);
    f.daily[alarm]='9:0';
    var checks=0;
    await pruneConfirmedOrphanedReminderAlarms(f,[],isStillCurrent:()async=>++checks==1);
    expect(f.daily.containsKey(alarm),isTrue);
    expect(f.cancelled,isEmpty);
  });
  test('confirmed server empty list clears orphan on resync, even when no visible reminders',() async{
    TabsBackend.debugResetSharedCaches();
    final session=FakeSessionStore()
      ..token='fixture-token'
      ..email='owner@example.test';
    final client=MockClient((r) async=>http.Response(jsonEncode(
       r.url.path=='/api/habits' ? {'habits':[]} :
       {'profile':{'reminders':'[]'},'entries':[],'categories':[]}),200));
    final backend=TabsBackend(client:client,sessionStore:session);
    final settings=SettingsStore.withStorage(read:(_)async=>null,
        write:(_,__)async{},delete:(_)async{});
    final f=FakeReminderNotificationService();
    final stale=reminderSlotId(9,0);
    f.daily[stale]='9:0';
    await performReminderResync(backend:backend,settingsStore:settings,notifications:f);
    expect(f.daily.containsKey(stale),isFalse);
    expect(f.cancelled,contains(stale));
  });
}
