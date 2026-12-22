import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/body_info_screen.dart';
import 'package:tabs_lab/src/features/tools/project_focus_screen.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/lists_screen.dart';
import 'package:tabs_lab/src/features/tools/medications_screen.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';

import 'test_helpers.dart';

class _Backend extends TabsBackend {
  _Backend(this.credentials) : super(sessionStore: credentials);
  final FakeSessionStore credentials;
  Completer<Map<String, dynamic>?>? pull;
  int writes = 0;

  @override
  Future<Map<String, dynamic>?> fetchProfile() async => await pull?.future;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async {
    final profile = await pull?.future;
    return profile == null ? null : {'profile':profile,'entries':<dynamic>[]};
  }

  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    writes++;
    return false;
  }
}

class _NoHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeGrantState() async =>
    fakeHcSnapshot(serviceAvailable:false, granted:const {}, persistedConnected:false);

  @override
  Future<List<BpRecord>> readBloodPressure(int days) async => const [];
}

const _owner = 'same@example.invalid';
final _profile = <String, dynamic>{
  'conditions': jsonEncode(['Saved condition']),
  'medications': jsonEncode([
    {'id':'saved-med', 'name':'Saved med', 'startDate':'Sep 1, 2026', 'endDate':'Present',
     'isPresent':true,'dose':'10mg','frequency':'Daily','updatedAt':1000,'isDeleted':false},
  ]),
  'reminders':jsonEncode([
    {'id':1,'title':'Saved reminder','type':'FIXED','fixedHour':12,
     'fixedMinute':0,'isEnabled':true,'daysOfWeekConfig':''},
  ]),
  'manualBloodPressureLogs':jsonEncode([
    {'systolic':123,'diastolic':81,'timeEpochMs':1000},
  ]),
  'userLists':jsonEncode([
    {'name':'Saved list','items':['Saved item']},
    {'name':'__user_notes__','items':['private note']},
  ]),
  'focusState':jsonEncode([
    {'tests':[{'id':'saved-focus','title':'Saved focus','durationDays':7,
       'startTimestamp': 1700000000000, 'logs':{}}]},
  ]),
};

Future<OfflineSyncSnapshot> _restartedSnapshot() async {
  final disk = <String,String>{};
  OfflineSyncSnapshot make() => OfflineSyncSnapshot.testInstance()
    ..debugSetStore(
      read:(key) async => disk[key],
      write:(key,value) async { disk[key]=value; },
      delete:(key) async { disk.remove(key); },
    );
  final writer = make();
  await writer.warmFromDisk(currentEmail:_owner);
  await writer.savePull({'profile': _profile, 'entries': <dynamic>[]}, owner:_owner);
  final reader = make();
  await reader.warmFromDisk(currentEmail:_owner);
  return reader;
}

_Backend _backend({String email = _owner}) => _Backend(
  FakeSessionStore()..token='fake-token'..email=email,
)..pull=Completer<Map<String,dynamic>?>();

Future<void> _pump(WidgetTester tester, Widget screen) async {
  await tester.pumpWidget(MaterialApp(home: screen));
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  test('restarted projection retains only own ordinary lists, not note text', () async {
    final store = await _restartedSnapshot();
    final projection = store.peekSnapshotProfile(_owner)!;
    expect(projection['userLists'], [
      {'name':'Saved list','items':['Saved item']},
    ]);
    expect(jsonEncode(projection), isNot(contains('private note')));
    expect(store.peekSnapshotProfile('other@example.invalid'), isNull);
    expect(store.peekSnapshotProfile(null), isNull);
    expect(projection['manualBloodPressureLogs'], contains('123'));
    expect(projection['medications'], contains('Saved med'));
    expect(projection['reminders'], contains('Saved reminder'));
    // The copy is display-only; mutating it cannot poison the stored value.
    (projection['userLists'] as List).clear();
    expect(store.peekSnapshotProfile(_owner)!['userLists'], isNotEmpty);
  });

  test('acknowledged profile changes merge locally and never rebind another account', () async {
    final store=await _restartedSnapshot();
    await store.applyConfirmedProfileFields({'reminders':'[]'},owner:'wrong@example.invalid');
    expect(store.peekSnapshotProfile(_owner)!['reminders'],contains('Saved reminder'));
    await store.applyConfirmedProfileFields({'reminders':'[]',
      'userLists':jsonEncode([
        {'name':'Updated list','items':['a']},
        {'name':'__user_notes__','items':['new note']},
      ]),
      'unknownPrivateField':'never cache this',
    },owner:_owner);
    await store.applyConfirmedProfileFields({'medications':null, 'userLists':null},owner:_owner);
    final p=store.peekSnapshotProfile(_owner)!;
    expect(p['reminders'],'[]');
    expect(p['medications'],contains('Saved med'));
    expect(p['userLists'], [{'name':'Updated list','items':['a']}]);
    expect(jsonEncode(p),isNot(contains('new note')));
    expect(p.containsKey('unknownPrivateField'),isFalse);
    expect(store.peekSnapshotProfile('wrong@example.invalid'),isNull);
  });

  testWidgets('Reminders paint saved data before network; offline cannot edit or reconcile alarms', (tester) async {
    final store = await _restartedSnapshot();
    final backend = _backend();
    final alarms = FakeReminderNotificationService();
    await _pump(tester, RemindersScreen(backend:backend, snapshot:store,
      notificationService:alarms));
    expect(find.text('Saved reminder'), findsOneWidget);
    expect(find.textContaining('Showing saved data'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    expect(alarms.cancelled, isEmpty);
    backend.pull!.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Saved reminder'), findsOneWidget);
    expect(find.text('No reminders yet'), findsNothing);
    expect(alarms.cancelled, isEmpty);
    expect(backend.writes,0);
  });

  testWidgets('Lists show saved items before network; retry replaces with confirmed empty', (tester) async {
    final store=await _restartedSnapshot();
    final backend=_backend();
    await _pump(tester,ListsScreen(backend:backend,snapshot:store));
    expect(find.text('Saved list'),findsOneWidget);
    expect(find.text('Saved item'),findsOneWidget);
    backend.pull!.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Saved item'),findsOneWidget);
    expect(backend.writes,0);
    backend.pull=Completer<Map<String,dynamic>?>();
    await tester.tap(find.text('Try again'));
    await tester.pump();
    backend.pull!.complete({'userLists':'[]'});
    await tester.pumpAndSettle();
    expect(find.text('No lists yet'),findsOneWidget);
    expect(find.text('Saved list'),findsNothing);
    expect(find.textContaining('Showing saved data'),findsNothing);
  });

  testWidgets('Medications unavailable is not an empty profile; saved data renders and editing stays off', (tester) async {
    final store=await _restartedSnapshot();
    final backend=_backend();
    await _pump(tester,MedicationsScreen(backend:backend,snapshot:store));
    expect(find.textContaining('Showing saved data'),findsOneWidget);
    final add=find.byKey(const ValueKey('add_medication'));
    expect(tester.widget<ElevatedButton>(add).onPressed,isNull);
    await tester.scrollUntilVisible(find.text('Saved med'),150);
    backend.pull!.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Saved med'),findsOneWidget);
    expect(find.text('No Active Medications'),findsNothing);
    expect(backend.writes,0);
  });

  testWidgets('Blood pressure paints saved manual readings before a network answer', (tester) async {
    final store=await _restartedSnapshot();
    final backend=_backend();
    await _pump(tester,BloodPressureToolScreen(backend:backend,
      snapshot:store,healthConnect:_NoHc()));
    expect(find.text('123 / 81'),findsOneWidget);
    expect(find.textContaining('Showing saved data'),findsOneWidget);
    expect(tester.widget<FloatingActionButton>(find.byType(FloatingActionButton)).onPressed,isNull);
    backend.pull!.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('123 / 81'),findsOneWidget);
    expect(backend.writes,0);
  });

  testWidgets('Project Focus shows saved project and recorded check-in summary offline', (tester) async {
    final store=await _restartedSnapshot();
    final backend=_backend();
    await _pump(tester,ProjectFocusScreen(backend:backend,snapshot:store));
    expect(find.text('Saved focus'),findsOneWidget);
    backend.pull!.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Saved focus'),findsOneWidget);
    expect(find.text('Create Project'),findsNothing);
    expect(find.textContaining('Showing saved data'),findsOneWidget);
    expect(backend.writes,0);
  });

  testWidgets('Body Info never declares an offline account normal', (tester) async {
    final store=await _restartedSnapshot();
    final backend=_backend();
    await _pump(tester,BodyInfoScreen(backend:backend,snapshot:store));
    for (var i=0; i<10; i++) {
      await tester.pump(const Duration(milliseconds:100));
    }
    expect(find.textContaining('Showing saved data'),findsOneWidget);
    expect(find.text('No active zones in saved records'),findsOneWidget);
    expect(find.text('All body zones normal'),findsNothing);
    backend.pull!.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('No active zones in saved records'),findsOneWidget);
    expect(backend.writes,0);
  });

  testWidgets('Different account never displays saved lists', (tester) async {
    final store=await _restartedSnapshot();
    final backend=_backend(email:'other@example.invalid');
    await _pump(tester,ListsScreen(backend:backend,snapshot:store));
    expect(find.text('Saved list'),findsNothing);
    backend.pull!.complete(null);
    await tester.pumpAndSettle();
    expect(find.textContaining("Couldn't load lists"),findsOneWidget);
    expect(find.text('No lists yet'),findsNothing);
  });

  testWidgets('Account switch discards a mounted cached list before applying a stale answer', (tester) async {
    final store=await _restartedSnapshot();
    final backend=_backend();
    await _pump(tester,ListsScreen(backend:backend,snapshot:store));
    expect(find.text('Saved list'),findsOneWidget);
    await backend.credentials.saveSession(token:'other-fake-token',
      refreshToken:'other-fake-refresh',email:'other@example.invalid');
    backend.pull!.complete({'userLists':_profile['userLists']});
    await tester.pumpAndSettle();
    expect(find.text('Saved list'),findsNothing);
    expect(find.textContaining("Couldn't load lists"),findsOneWidget);
    expect(backend.writes,0);
  });
}
