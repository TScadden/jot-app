import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/key_metrics_screen.dart';

import 'test_helpers.dart';

class _Profile extends TabsBackend {
  _Profile(this.credentials) : super(sessionStore: credentials);
  final FakeSessionStore credentials;
  Completer<Map<String, dynamic>?> pull = Completer();
  int reads = 0;

  @override
  Future<Map<String, dynamic>?> fetchProfile() {
    reads++;
    return pull.future;
  }
}

class _Device extends HealthConnectService {
  _Device({this.weight,this.resting=58});
  final double? weight;
  final int? resting;
  int probes = 0;
  int heartReads = 0;
  int weightReads = 0;

  @override
  Future<HcAvailability> probeGrantState() async {
    probes++;
    return fakeHcSnapshot();
  }

  @override
  Future<List<HrSample>> readHeartRateSamples(String date) async {
    heartReads++;
    final now = DateTime.now();
    return [
      HrSample(timeMs: DateTime(now.year,now.month,now.day,8).millisecondsSinceEpoch,bpm:70),
      HrSample(timeMs: DateTime(now.year,now.month,now.day,20).millisecondsSinceEpoch,bpm:90),
    ];
  }

  @override
  Future<int?> readRestingHeartRate(String date) async => resting;

  @override
  Future<double?> readLatestWeightKg() async {
    weightReads++;
    return weight;
  }

  @override
  Future<double?> readRespiratoryRate(String date) async => 14.5;
  @override
  Future<double?> readOxygenSaturation(String date) async => 98.0;
  @override
  Future<double?> readHrvRmssd(String date) async => 42.4;
}

/// The screen reads history twice: the stored slice
/// (fetchFromHealthConnect false), which is local and feeds the day
/// selector and the resting-HR fallback, and the fresh Health
/// Connect refresh behind it. The two are gated separately here so a
/// test can hold the fresh one open for as long as it likes.
class _PickerHistory extends HealthHistoryQueries {
  final Completer<HistoryUnion> gate = Completer();
  final Completer<HistoryUnion> freshGate = Completer();
  int reads = 0;
  int freshReads = 0;

  @override
  Future<HistoryUnion> loadDays(int days, {
    DateTime? end,
    Set<HistoryMetric> metrics = const {
      HistoryMetric.restingHr, HistoryMetric.sleep, HistoryMetric.calories, HistoryMetric.spikes,
    },
    bool fetchFromHealthConnect = true,
    Duration? readTimeout,
    Duration? unionBudget,
    int? maxFetchDays,
  }) {
    if (fetchFromHealthConnect) {
      freshReads++;
      return freshGate.future;
    }
    reads++;
    return gate.future;
  }

  HistoryUnion _union(Map<String,int> restingHr) => HistoryUnion(
      startDate:'2026-12-14', endDate:'2026-12-21', restingHr:restingHr);

  void finish({Map<String,int> restingHr=const {}, bool fresh=true}) {
    gate.complete(_union(restingHr));
    if (fresh && !freshGate.isCompleted) freshGate.complete(_union(restingHr));
  }

  void finishFresh({Map<String,int> restingHr=const {}}) {
    freshGate.complete(_union(restingHr));
  }
}

const _owner = 'metrics@example.invalid';

Future<OfflineSyncSnapshot> _snapshot() async {
  final store=OfflineSyncSnapshot.testInstance()..debugSetStore(
    read:(_) async => null, write:(_,_) async {},
  );
  await store.warmFromDisk(currentEmail:_owner);
  return store;
}

_Profile _profile({bool signedIn=true}) => _Profile(FakeSessionStore()
  ..token = signedIn ? 'test-token' : null
  ..email = signedIn ? _owner : null);

Future<void> _mount(WidgetTester tester, _Profile profile, _Device hc,
    _PickerHistory history, OfflineSyncSnapshot snapshot) async {
  tester.view.physicalSize=const Size(1000,1600);
  tester.view.devicePixelRatio=1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(home: KeyMetricsScreen(
    backend:profile,healthConnect:hc,historyQueries:history,snapshot:snapshot,
  )));
  for(var i=0;i<10;i++) {
    await tester.pump(const Duration(milliseconds:100));
  }
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  testWidgets('device readings appear before both network profile and selector history settle', (tester) async {
    final profile=_profile();
    final hc=_Device();
    final history=_PickerHistory();
    await _mount(tester,profile,hc,history,await _snapshot());
    expect(profile.reads,1);
    expect(hc.heartReads,1);
    expect(hc.weightReads,1);
    expect(history.reads,1);
    expect(history.freshReads,1);
    expect(profile.pull.isCompleted,isFalse);
    expect(history.gate.isCompleted,isFalse);
    expect(find.text('80'),findsOneWidget);
    expect(find.text('58'),findsOneWidget);
    expect(find.text('Waiting for synced profile'),findsOneWidget);
    expect(find.textContaining('Loading synced profile'),findsOneWidget);
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    expect(find.text('80'),findsOneWidget);
    expect(find.text('58'),findsOneWidget);
    expect(find.text('Synced profile unavailable'),findsOneWidget);
    expect(find.textContaining('showing device readings'),findsOneWidget);
    expect(find.textContaining('Could not load your metrics'),findsNothing);
  });

  testWidgets('slow resting HR fallback does not hide other direct readings', (tester) async {
    final profile=_profile();
    final hc=_Device(weight:71,resting:null);
    final history=_PickerHistory();
    await _mount(tester,profile,hc,history,await _snapshot());
    expect(history.reads,1);
    expect(history.gate.isCompleted,isFalse);
    expect(find.text('80'),findsOneWidget);
    expect(find.text('157'),findsOneWidget);
    expect(find.text('Loading resting HR history'),findsOneWidget);
    profile.pull.complete(null);
    final now=DateTime.now();
    final today='${now.year}-${now.month.toString().padLeft(2,'0')}-${now.day.toString().padLeft(2,'0')}';
    history.finish(restingHr:{today:57});
    await tester.pumpAndSettle();
    expect(find.text('80'),findsOneWidget);
    expect(find.text('157'),findsOneWidget);
    expect(find.text('57'),findsOneWidget);
    expect(find.text('Loading resting HR history'),findsNothing);
  });

  testWidgets('stored history alone makes past days selectable and answers resting HR while the fresh Health Connect read never returns', (tester) async {
    final profile=_profile();
    final hc=_Device(weight:71,resting:null);
    final history=_PickerHistory();
    await _mount(tester,profile,hc,history,await _snapshot());
    final now=DateTime.now();
    String key(int back){
      final d=DateTime(now.year,now.month,now.day-back);
      return '${d.year}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';
    }
    // Only the stored slice answers. The fresh read is left hanging,
    // exactly as it behaves on a device whose Health Connect reads
    // run long: the stored days must still be selectable and the
    // resting-HR fallback must still be answered from the store.
    history.gate.complete(HistoryUnion(startDate:key(6), endDate:key(0),
        restingHr:{key(0):57, key(2):55, key(3):56}));
    profile.pull.complete(null);
    await tester.pumpAndSettle();
    expect(history.freshGate.isCompleted,isFalse);
    expect(find.text('57'),findsOneWidget);
    expect(find.text('Loading resting HR history'),findsNothing);
    expect(find.text('No Data Recorded'),findsNothing);
    final day=DateTime(now.year,now.month,now.day-2).day.toString();
    final opacity=tester.widget<Opacity>(find.ancestor(
        of: find.text(day), matching: find.byType(Opacity)).first);
    expect(opacity.opacity,1);
    // Let the hanging read finish so its guard timer is not left
    // pending past the test.
    history.finishFresh();
    await tester.pumpAndSettle();
  });

  testWidgets('late successful profile fills only missing fallbacks without repeating device reads', (tester) async {
    final profile=_profile();
    final hc=_Device();
    final history=_PickerHistory();
    await _mount(tester,profile,hc,history,await _snapshot());
    expect(find.text('80'),findsOneWidget);
    history.finish();
    profile.pull.complete({'todayAvgHr':99,'weightKg':70.0});
    await tester.pumpAndSettle();
    expect(find.text('80'),findsOneWidget);
    expect(find.text('99'),findsNothing);
    expect(find.text('154'),findsOneWidget);
    expect(find.textContaining('Loading synced profile'),findsNothing);
    expect(hc.heartReads,1);
    expect(hc.weightReads,1);
  });

  testWidgets('profile retry keeps device values and does not repeat local or history reads', (tester) async {
    final profile=_profile();
    final hc=_Device();
    final history=_PickerHistory();
    await _mount(tester,profile,hc,history,await _snapshot());
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    profile.pull=Completer();
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(profile.reads,2);
    expect(find.text('80'),findsOneWidget);
    profile.pull.complete({'todayAvgHr':99,'weightKg':70.0});
    await tester.pumpAndSettle();
    expect(find.text('80'),findsOneWidget);
    expect(find.text('154'),findsOneWidget);
    expect(hc.heartReads,1);
    expect(history.reads,1);
    expect(history.freshReads,1);
  });

  testWidgets('account switch invalidates displayed readings and ignores both late results', (tester) async {
    final profile=_profile();
    final hc=_Device(weight:71);
    final history=_PickerHistory();
    await _mount(tester,profile,hc,history,await _snapshot());
    expect(find.text('80'),findsOneWidget);
    expect(find.text('157'),findsOneWidget);
    await profile.credentials.saveSession(token:'other-token',
      refreshToken:'other-refresh',email:'other@example.invalid');
    profile.pull.complete({'todayAvgHr':99,'weightKg':70.0});
    await tester.pump();
    history.finish();
    await tester.pumpAndSettle();
    expect(find.text('80'),findsNothing);
    expect(find.text('157'),findsNothing);
    expect(find.text('99'),findsNothing);
    expect(find.text('154'),findsNothing);
    expect(find.textContaining('Could not load your metrics'),findsOneWidget);
  });

  testWidgets('without a current owner the screen never queries profile or local Health Connect', (tester) async {
    final profile=_profile(signedIn:false);
    final hc=_Device();
    final history=_PickerHistory();
    await _mount(tester,profile,hc,history,await _snapshot());
    expect(profile.reads,0);
    expect(hc.probes,0);
    expect(hc.heartReads,0);
    expect(history.reads,0);
    expect(find.textContaining('Could not load your metrics'),findsOneWidget);
  });
}
