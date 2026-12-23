import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/widget_sync.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/badges/badge_strings.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/body_info_screen.dart';
import 'package:tabs_lab/src/features/tools/food_screen.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';
import 'package:tabs_lab/src/features/tools/key_metrics_screen.dart';
import 'package:tabs_lab/src/features/tools/lists_screen.dart';
import 'package:tabs_lab/src/features/tools/notes_screen.dart';
import 'package:tabs_lab/src/features/tools/project_focus_screen.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';
import 'package:tabs_lab/src/features/tools/research_screen.dart';
import 'package:tabs_lab/src/features/tools/runs_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/tips_tricks_screen.dart';
import 'package:tabs_lab/src/features/tools/tool_placeholder_screen.dart';
import 'package:tabs_lab/src/features/tools/trends_screen.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';

import 'test_helpers.dart';

const _owner='journey@example.test';

/// Synthetic local test service. Every HTTP request stays in this MockClient.
/// No real account, production credentials, model, or health records.
class _Server {
  bool online=true;
  bool partialProfile=false;
  int entryWrites=0, profileWrites=0, habitWrites=0;
  final profile=<String,dynamic>{
    'reminders':'[]','userLists':'[]','medications':'[]','conditions':'[]',
    'manualBloodPressureLogs':'[]','focusState':'[]','eventCounters':'[]',
    'isUnlimited':true,'isAdmin':false,'labs_access':false,
  };
  final entries=<Map<String,dynamic>>[
    {'id':'28','categoryId':7,'body':'Synthetic walk',
      'timestamp':DateTime.now().millisecondsSinceEpoch},
  ];
  final habits=<Map<String,dynamic>>[];
  Map<String,dynamic> pull()=> {
    'profile': partialProfile?{'medications':'[]'}:Map.of(profile),
    'entries':entries,'categories':[
      {'id':7,'name':'General','colorHex':'#CCCCCC','isDefault':true,'sortOrder':0}
    ],
    'coachSessions':[],'coachMessages':[],'documents':[],'insights':[],
    'isUnlimited':true,'isAdmin':false,
  };
  http.Response json(Object body,[int status=200])=>http.Response(jsonEncode(body),status,headers:{'content-type':'application/json'});
  Future<http.Response> handle(http.Request r) async {
    if(!online)return json({'error':'offline fixture'},503);
    final path=r.url.path;
    if(path=='/api/sync/pull')return json(pull());
    if(path=='/api/membership/status')return json({'isUnlimited':true,'isAdmin':false});
    if(path=='/api/sync/profile'&&r.method=='POST'){
      profileWrites++;
      final raw=jsonDecode(r.body) as Map;
      for(final e in raw.entries){profile[e.key.toString()]=e.value;}
      return json({'saved':true});
    }
    if(path=='/api/sync/entries'&&r.method=='POST'){
      entryWrites++;
      final raw=jsonDecode(r.body) as Map;
      for(final item in raw['entries'] as List){
        final row=Map<String,dynamic>.from(item as Map);
        entries.removeWhere((e)=>e['id'].toString()==row['id'].toString());
        entries.add(row);
      }
      return json({'saved':true});
    }
    if(path=='/api/habits'&&r.method=='GET')return json({'habits':habits});
    if(path=='/api/habits'&&r.method=='POST'){
      habitWrites++;
      final raw=jsonDecode(r.body) as Map;
      final row=<String,dynamic>{'id':'habit-$habitWrites','title':raw['title'],
          'target_time':raw['target_time'],'color':raw['color'],'logs':[]};
      habits.add(row);
      return json({'habit':row});
    }
    return json({'error':'fixture endpoint unavailable'},404);
  }
  http.Client client()=>MockClient(handle);
}

Future<void> _frames(WidgetTester t,[int count=12]) async{
  final prior=FlutterError.onError;
  FlutterError.onError=(details){
    debugPrint(details.toString().split('\n').take(16).join('\n'));
    prior?.call(details);
  };
  try {
    for(var i=0;i<count;i++){await t.pump(const Duration(milliseconds:100));}
    expect(t.takeException(),isNull);
  } finally {
    FlutterError.onError=prior;
  }
}
Future<void> _dismissBadgeUnlock(WidgetTester t) async{
  if(find.byType(BadgeUnlockDialog).evaluate().isEmpty) return;
  await t.tap(find.descendant(of:find.byType(BadgeUnlockDialog),matching:find.text('Done')));
  await t.pump();
  await t.pump(const Duration(milliseconds:400));
  await t.pump();
}
Future<void> _tap(WidgetTester t, Finder f) async{
  expect(f,findsWidgets);
  await t.ensureVisible(f.first);
  await t.pump();
  await t.tap(f.first);
  await _frames(t);
}
/// The shell can open the badge-unlock dialog on its first frames
/// (a badge unlocks as Home's data lands). It is modal, so it
/// covers the dock — a real user dismisses it before navigating,
/// and so does this walkthrough.
Future<void> _dismissBadgeDialog(WidgetTester t) async{
  final done=find.widgetWithText(TextButton,BadgeStrings.dismiss);
  if(find.byType(BadgeUnlockDialog).evaluate().isEmpty) return;
  if(done.evaluate().isEmpty) return;
  await t.tap(done.first);
  await _frames(t);
}
Future<void> _back(WidgetTester t) async{
  await t.binding.handlePopRoute();
  await _frames(t);
}
Future<void> _openTool(WidgetTester t,String name,Type expected)async{
  expect(find.byType(ToolsScreen),findsOneWidget);
  final search=find.byType(TextField).first;
  await t.enterText(search,name);
  await _frames(t,3);
  await _tap(t,find.text(name).last);
  expect(find.byType(expected),findsOneWidget,reason:'opening $name');
  expect(find.byType(ToolPlaceholderScreen),findsNothing);
}

void main(){
  late _Server server;
  late Map<String,String> disk;
  late FakeSessionStore session;
  setUp((){
    server=_Server(); disk={};
    session=FakeSessionStore()..email=_owner..token='journey-fixture-token'..refreshToken='journey-fixture-refresh';
    FlutterSecureStorage.setMockInitialValues({
      'auth_token':'journey-fixture-token','refresh_token':'journey-fixture-refresh','user_email':_owner,
    });
    PatternsCacheSession.debugInProcessLocks=true;
    PatternsCacheSession.debugResetInProcessLocks();
    PatternsCacheSession.forget();
    TabsBackend.debugResetSharedCaches();
    mockHealthConnectUnavailable();
    // This file owns its notification test platform in an isolated test isolate.
    FlutterLocalNotificationsPlatform.instance=AndroidFlutterLocalNotificationsPlugin();
    NotificationBootstrap.debugReset();
    const notificationsChannel=MethodChannel('dexterous.com/flutter/local_notifications');
    const timezoneChannel=MethodChannel('flutter_timezone');
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notificationsChannel,(call)async{
      if(call.method=='initialize'||call.method=='canScheduleExactNotifications'||
          call.method=='areNotificationsEnabled') {
        return true;
      }
      if(call.method=='pendingNotificationRequests') {
        return <Map<String,dynamic>>[];
      }
      return null;
    });
    messenger.setMockMethodCallHandler(timezoneChannel,(call)async=>
        call.method=='getLocalTimezone'?<String,Object?>{'identifier':'America/Denver'}:null);
    addTearDown((){
      messenger.setMockMethodCallHandler(notificationsChannel,null);
      messenger.setMockMethodCallHandler(timezoneChannel,null);
      NotificationBootstrap.debugReset();
    });
    OfflineSyncSnapshot.instance
      ..debugReset()
      ..debugSetStore(read:(key)async=>disk[key],write:(key,value)async{disk[key]=value;},delete:(key)async{disk.remove(key);});
    LogEntryOutbox.instance
      ..debugReset()
      ..debugSetStore(read:(key)async=>disk[key],write:(key,value)async{disk[key]=value;},delete:(key)async{disk.remove(key);});
    QuickLogCache.instance
      ..debugReset()
      ..debugSetStore(read:(key)async=>disk[key],write:(key,value)async{disk[key]=value;},delete:(key)async{disk.remove(key);});
    HomeDataCache.instance
      ..debugReset()
      ..debugSetStore(read:(key)async=>disk[key],write:(key,value)async{disk[key]=value;},delete:(key)async{disk.remove(key);});
    WidgetSync.debugSetBridge(save:(key,value)async{},update:()async{});
  });
  tearDown((){
    WidgetSync.debugResetBridge();
    OfflineSyncSnapshot.instance.debugReset();
    LogEntryOutbox.instance.debugReset();
    QuickLogCache.instance.debugReset();
    HomeDataCache.instance.debugReset();
    PatternsCacheSession.forget();
    PatternsCacheSession.debugResetInProcessLocks();
    PatternsCacheSession.debugInProcessLocks=false;
  });
  Future<void> tools(WidgetTester t) async{
    final mem=<String,String>{};
    final order=ToolOrderStore()..debugSetIO(read:(k)async=>mem[k],write:(k,v)async{mem[k]=v;});
    await t.pumpWidget(MaterialApp(
      theme:ThemeData.dark(),
      home:ToolsScreen(orderStore:order,liveLoader:()async=>const {},
          membershipReader:()async=>{'isUnlimited':true,'isAdmin':false}),
    ));
    await _frames(t);
  }
  void phone(WidgetTester t,{double width=360}){
    t.view.physicalSize=Size(width,780);
    t.view.devicePixelRatio=1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
  }

  // Real screens entered through the actual searchable Tools grid. A
  // single journey opens, uses system Back, and re-enters every tool.
  testWidgets('returning user browses every standard tool and comes back', (t)async{
    phone(t);
    await http.runWithClient(()async{
      await tools(t);
      const routes=<String,Type>{
        'Habits':HabitsScreen,'Water':WaterScreen,'Blood Pressure':BloodPressureToolScreen,
        'Runs':RunsToolScreen,'Reminders':RemindersScreen,'Lists':ListsScreen,'Notes':NotesScreen,
        'Project Focus':ProjectFocusScreen,'Body Info':BodyInfoScreen,'Tips and Tricks':TipsTricksScreen,
        'Health Coach':HealthCoachScreen,'Key Metrics':KeyMetricsScreen,'Trends':TrendsScreen,
        'Food':FoodToolScreen,'Research':ResearchToolScreen,
      };
      for(final item in routes.entries){
        debugPrint('USER JOURNEY: open ${item.key}');
        await _openTool(t,item.key,item.value);
        await _frames(t);
        await _back(t);
        expect(find.byType(ToolsScreen),findsOneWidget);
      }
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('note create, discard, return and verify real synced note', (t)async{
    phone(t);
    await http.runWithClient(()async{
      await tools(t);
      await _openTool(t,'Notes',NotesScreen);
      await _tap(t,find.text('New note'));
      await t.enterText(find.byType(TextField).at(0),'Draft to discard');
      await t.enterText(find.byType(TextField).at(1),'Not saved');
      await _back(t);
      await _tap(t,find.text('Discard'));
      expect(server.profileWrites,0);
      await _tap(t,find.text('New note'));
      await t.enterText(find.byType(TextField).at(0),'Journey note');
      await t.enterText(find.byType(TextField).at(1),'Synthetic appointment questions');
      await _tap(t,find.text('Save'));
      await _frames(t);
      expect(find.text('Journey note'),findsOneWidget);
      expect(server.profileWrites,1);
      await _back(t);
      await _openTool(t,'Notes',NotesScreen);
      expect(find.text('Journey note'),findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('create habit through tool then revisit the saved habit', (t)async{
    phone(t);
    await http.runWithClient(()async{
      await tools(t);
      await _openTool(t,'Habits',HabitsScreen);
      await _tap(t,find.text('+ Add new routine habit...'));
      await t.enterText(find.byType(TextField).last,'Read for ten minutes');
      await _tap(t,find.text('Add habit'));
      await _frames(t);
      expect(server.habitWrites,1);
      expect(find.text('Read for ten minutes'),findsOneWidget);
      await _back(t);
      await _openTool(t,'Habits',HabitsScreen);
      expect(find.text('Read for ten minutes'),findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('incomplete profile response cannot invite a new Notes write', (t)async{
    phone(t);
    server.partialProfile=true;
    await http.runWithClient(()async{
      await tools(t);
      await _openTool(t,'Notes',NotesScreen);
      expect(find.text('New note'),findsNothing,
          reason:'missing userLists is unknown, not a confirmed empty notes list');
      expect(server.profileWrites,0);
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('server loses notes field mid-edit: do not overwrite and keep draft', (t)async{
    phone(t);
    await http.runWithClient(()async{
      await tools(t);
      await _openTool(t,'Notes',NotesScreen);
      await _tap(t,find.text('New note'));
      await t.enterText(find.byType(TextField).at(0),'Keep my note');
      await t.enterText(find.byType(TextField).at(1),'Keep my draft body');
      server.partialProfile=true;
      await _tap(t,find.text('Save'));
      expect(server.profileWrites,0);
      expect(find.text('Could not save this note. Your edits are still here. Try again.'),findsOneWidget);
      expect(t.widget<TextField>(find.byType(TextField).first).controller!.text,'Keep my note');
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('create list refuses partial fresh response and preserves existing notes', (t)async{
    phone(t);
    final original=jsonEncode([{'name':'__user_notes__','items':['fixture private note']}]);
    server.profile['userLists']=original;
    await http.runWithClient(()async{
      await tools(t);
      await _openTool(t,'Lists',ListsScreen);
      await _tap(t,find.text('New List'));
      await t.enterText(find.byType(TextField).last,'New checklist');
      server.partialProfile=true;
      await _tap(t,find.text('Create'));
      expect(server.profileWrites,0);
      expect(server.profile['userLists'],original);
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('partial response keeps previously saved lists visible read-only', (t)async{
    phone(t);
    server.profile['userLists']=jsonEncode([{'name':'Saved example','items':['Synthetic task']}]);
    await http.runWithClient(()async{
      await tools(t);
      await _openTool(t,'Lists',ListsScreen);
      expect(find.text('Saved example'),findsOneWidget);
      await _back(t);
      server.partialProfile=true;
      for(var visit=0;visit<2;visit++){
        TabsBackend.debugResetSharedCaches(); // next visit must query the partial live response
        await _openTool(t,'Lists',ListsScreen);
        expect(find.text('Saved example'),findsOneWidget);
        expect(find.textContaining('Showing saved data'),findsOneWidget);
        await _back(t);
      }
      expect(server.profileWrites,0);
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('missing fields in a successful profile cannot fake empty Tools', (t)async{
    phone(t);
    server.partialProfile=true;
    await http.runWithClient(()async{
      await tools(t);
      await _openTool(t,'Lists',ListsScreen);
      expect(find.text('No lists yet'),findsNothing);
      await _back(t);
      await _openTool(t,'Reminders',RemindersScreen);
      expect(find.text('No reminders yet'),findsNothing);
      await _back(t);
      await _openTool(t,'Project Focus',ProjectFocusScreen);
      expect(find.text('Try again'),findsOneWidget);
      expect(server.profileWrites,0);
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('compact Key Metrics cards grow with accessibility text', (t)async{
    phone(t,width:320);
    await http.runWithClient(()async{
      await t.pumpWidget(MaterialApp(
        theme:ThemeData.dark(),
        builder:(context,child)=>MediaQuery(
          data:MediaQuery.of(context).copyWith(textScaler:TextScaler.linear(1.4)),
          child:child!,
        ),
        home:const KeyMetricsScreen(),
      ));
      await _frames(t);
      expect(find.byType(KeyMetricsScreen),findsOneWidget);
      final list=find.byType(ListView).first;
      await t.drag(list,const Offset(0,-400));
      await _frames(t);
      expect(t.takeException(),isNull);
      await t.pumpWidget(const SizedBox());
      await _frames(t);
    },server.client);
  });

  testWidgets('real dock, quick log while offline, draft survives tab changes, history shows pending', (t)async{
    phone(t);
    await http.runWithClient(()async{
      await OfflineSyncSnapshot.instance.savePull(server.pull(),owner:_owner);
      final backend=TabsBackend(client:server.client(),sessionStore:session);
      final map=<String,String>{SettingsStore.navBarStyleKey:'liquid_glass'};
      final settings=SettingsStore.withStorage(read:(k)async=>map[k],write:(k,v)async{map[k]=v;},delete:(k)async{map.remove(k);});
      await t.pumpWidget(MaterialApp(theme:ThemeData.dark(),home:MainShell(email:_owner,
          settingsStore:settings,quickLogBackend:backend)));
      await _frames(t);
      await _dismissBadgeDialog(t);
      Finder dockIcon(IconData icon)=>find.descendant(of:find.byType(NavDock),matching:find.byIcon(icon));
      // The seeded history crosses badge rungs, so Home can raise
      // the one-time badge unlock dialog over itself — exactly the
      // production backfill case, and the same thing
      // home_redesign_test dismisses. Whether it appears depends on
      // the local date (this harness's seeded days land on a rung
      // under TZ=UTC but not under America/Denver), and while it is
      // up its modal barrier swallows every dock tap, which is what
      // made this case fail in UTC on main. Dismiss it first, as a
      // user would.
      await _dismissBadgeUnlock(t);
      await _tap(t,dockIcon(Icons.edit));
      expect(find.byType(QuickLogScreen),findsOneWidget);
      await t.enterText(find.byType(TextField).first,'Keep this draft');
      await _tap(t,dockIcon(Icons.assignment));
      expect(find.byType(ToolsScreen),findsOneWidget);
      await _tap(t,dockIcon(Icons.edit));
      expect(t.widget<TextField>(find.byType(TextField).first).controller!.text,'Keep this draft');
      server.online=false;
      await _tap(t,find.byTooltip('Log typed note'));
      expect(LogEntryOutbox.instance.records,hasLength(1));
      await _tap(t,find.byTooltip('History'));
      expect(find.byType(HistoryScreen),findsOneWidget);
      expect(find.text('Keep this draft'),findsOneWidget);
      expect(find.text('Not synced'),findsWidgets);
      await _back(t);
      await _tap(t,dockIcon(Icons.favorite));
      await _tap(t,dockIcon(Icons.home));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds:35));
      expect(t.takeException(),isNull);
    },server.client);
  });
}
