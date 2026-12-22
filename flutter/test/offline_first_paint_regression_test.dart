import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';

import 'test_helpers.dart';

const _owner = 'offline@example.test';
FakeSessionStore _session() => FakeSessionStore()..token = 'offline-test'..email = _owner;

Map<String, dynamic> _pull({bool empty = false}) => {
  'entries': [if (!empty) {
    'id': '123', 'categoryId': '1', 'body': 'Last synced demo log',
    'chips': '[]', 'manualText': '', 'timestamp': DateTime.now().millisecondsSinceEpoch,
  }],
  'categories': [{'id': '1', 'name': 'Symptoms'}],
  'profile': {'medications': [], 'reminders': []},
};

Future<void> _prime() async {
  await OfflineSyncSnapshot.instance.savePull(_pull(), owner: _owner);
  await OfflineSyncSnapshot.instance.saveHabits([
    {'id':'habit-1','title':'Demo habit','target_time':'Anytime','logs':<String>[]}
  ], owner: _owner);
}

void main() {
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    mockHealthConnectUnavailable();
    final disk = <String,String>{};
    OfflineSyncSnapshot.instance.debugSetStore(
      read: (k) async => disk[k], write: (k,v) async { disk[k] = v; },
      delete: (k) async { disk.remove(k); });
    HomeDataCache.instance.debugReset();
  });
  tearDown(() async {
    await OfflineSyncSnapshot.instance.clear();
    HomeDataCache.instance.debugReset();
  });

  testWidgets('History paints saved logs while full sync is held open, keeps them on failure',
      (tester) async {
    await _prime();
    final gate = Completer<http.Response>();
    final backend = TabsBackend(client: MockClient((_) => gate.future), sessionStore: _session());
    await tester.pumpWidget(MaterialApp(home: HistoryScreen(backend: backend)));
    for (var i=0;i<12;i++) { await tester.pump(const Duration(milliseconds: 50)); }
    expect(find.text('Last synced demo log'), findsOneWidget);
    expect(gate.isCompleted, isFalse);
    expect(find.textContaining('Showing saved logs'), findsOneWidget);
    gate.complete(http.Response('offline', 503));
    await tester.pumpAndSettle();
    expect(find.text('Last synced demo log'), findsOneWidget);
    expect(find.byTooltip('Retry sync'), findsOneWidget);
  });

  testWidgets('History never paints another account cache', (tester) async {
    await _prime();
    final gate = Completer<http.Response>();
    final other = _session()..email = 'other@example.test'..token = 'other-token';
    final backend = TabsBackend(client: MockClient((_) => gate.future), sessionStore: other);
    await tester.pumpWidget(MaterialApp(home:HistoryScreen(backend:backend)));
    for (var i=0;i<12;i++) { await tester.pump(const Duration(milliseconds: 50)); }
    expect(find.text('Last synced demo log'), findsNothing);
    gate.complete(http.Response('offline', 503));
    await tester.pumpAndSettle();
    expect(find.text('Last synced demo log'), findsNothing);
  });

  test('failed pull is unknown without history, fallback counted with history, real zero from successful pull', () async {
    final session = _session();
    var offline = true;
    final backend = TabsBackend(client: MockClient((_) async => offline
      ? http.Response('offline', 503)
      : http.Response(jsonEncode(_pull(empty:true)), 200)), sessionStore:session);
    final hc = HealthConnectService();
    final repo = HealthRepository(backend:backend,hc:hc);
    final snapshot = await hc.probeAvailability();
    final unknown = await repo.loadTodayVitals(snapshot:snapshot, sessionEmail:_owner);
    expect(unknown.logCountKnown, isFalse);
    await _prime();
    final retained = await repo.loadTodayVitals(snapshot:snapshot, sessionEmail:_owner);
    expect(retained.logCountKnown, isTrue);
    expect(retained.logCountToday, 1);
    offline = false;
    backend.invalidateSyncPull();
    final zero = await repo.loadTodayVitals(snapshot:snapshot, sessionEmail:_owner);
    expect(zero.logCountKnown, isTrue);
    expect(zero.logCountToday, 0);
  });

  test('same day count is preserved on unknown refresh; yesterday never reused', () {
    final cache = HomeDataCache.instance;
    final today = DateTime.now();
    cache.applyVitals(const TodayVitals(logCountToday: 8), now:today, ownerEmail:_owner);
    cache.applyVitals(const TodayVitals(logCountKnown:false), now:today, ownerEmail:_owner);
    expect(cache.snapshot.vitals?.logCountToday, 8);
    expect(cache.snapshot.vitals?.logCountKnown, isTrue);
    final yesterday = today.subtract(const Duration(days:1));
    cache.applyVitals(const TodayVitals(logCountToday: 9), now:yesterday, ownerEmail:_owner);
    cache.applyVitals(const TodayVitals(logCountKnown:false), now:today, ownerEmail:_owner);
    expect(cache.snapshot.vitals?.logCountKnown, isFalse);
  });

  test('failed habits never attests a false empty plan; cached roster remains', () async {
    final session = _session();
    final backend = TabsBackend(client:MockClient((request) async {
      if (request.url.path == '/api/habits') return http.Response('offline',503);
      return http.Response(jsonEncode(_pull()),200);
    }), sessionStore:session);
    final mem = <String,String>{};
    final plan = TodayPlanStore.testInstance()..debugSetStore(
      read:(k) async=>mem[k],write:(k,v)async{mem[k]=v;},delete:(k)async{mem.remove(k);});
    final cache = TodaySummaryCache.testInstance()..debugSetStore(
      read:(k) async=>mem[k],write:(k,v)async{mem[k]=v;},delete:(k)async{mem.remove(k);});
    final loader = TodaySummaryLoader(backend:backend, sessionStore:session,
      planStore:plan,cache:cache);
    final missing = await loader.loadPlan();
    expect(missing.planKnown,isFalse);
    await _prime();
    final recovered = await loader.loadCachedPlan();
    expect(recovered?.planKnown,isTrue);
    expect(recovered?.plan.items.any((item)=>item.title=='Demo habit'),isTrue);
  });

  testWidgets('Today Summary shows saved planned tasks before network answers', (tester) async {
    await _prime();
    final gate = Completer<http.Response>();
    final session = _session();
    final backend = TabsBackend(client:MockClient((_)=>gate.future),sessionStore:session);
    final mem = <String,String>{};
    final plan = TodayPlanStore.testInstance()..debugSetStore(
      read:(k)async=>mem[k],write:(k,v)async{mem[k]=v;},delete:(k)async{mem.remove(k);});
    final cache = TodaySummaryCache.testInstance()..debugSetStore(
      read:(k)async=>mem[k],write:(k,v)async{mem[k]=v;},delete:(k)async{mem.remove(k);});
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:TodaySummaryCard(
      backend:backend,sessionStore:session,planStore:plan,summaryCache:cache,
      healthConnectService:HealthConnectService(),account:(email:_owner),
    ))));
    for (var i=0;i<10;i++) { await tester.pump(const Duration(milliseconds:50)); }
    await tester.tap(find.text('Today Summary'));
    await tester.pumpAndSettle();
    expect(find.text('Demo habit'),findsOneWidget);
    expect(gate.isCompleted,isFalse);
    gate.complete(http.Response('offline',503));
    await tester.pumpAndSettle();
    expect(find.text('Demo habit'),findsOneWidget);
  });
}
