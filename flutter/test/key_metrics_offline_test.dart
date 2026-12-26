import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/withings_health_connect_service.dart';
import 'package:tabs_lab/src/features/tools/key_metrics_screen.dart';
import 'package:tabs_lab/src/features/connections/withings_readings_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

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
  final evidenceSources = <String>[];
  Future<RecentTrackerEvidence> Function()? evidenceRead;

  @override
  Future<RecentTrackerEvidence> readRecentTrackerEvidence(String sourceKey) async {
    evidenceSources.add(sourceKey);
    return evidenceRead == null ? RecentTrackerEvidence.noData : await evidenceRead!();
  }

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

class _SlowHeartDevice extends _Device {
  _SlowHeartDevice() : super(weight: 71);
  final heartGate = Completer<List<HrSample>>();
  final heartDates = <String>[];

  @override
  Future<List<HrSample>> readHeartRateSamples(String date) {
    heartReads++;
    heartDates.add(date);
    if (heartReads == 1) return heartGate.future;
    return Future.value(const []);
  }
}

class _SlowHrvDevice extends _Device {
  final hrvGate = Completer<double?>();

  @override
  Future<double?> readHrvRmssd(String date) => hrvGate.future;
}

class _EmptyGenericDevice extends _Device {
  _EmptyGenericDevice() : super(resting: null);
  @override
  Future<List<HrSample>> readHeartRateSamples(String date) async => const [];
  @override
  Future<double?> readRespiratoryRate(String date) async => null;
  @override
  Future<double?> readOxygenSaturation(String date) async => null;
  @override
  Future<double?> readHrvRmssd(String date) async => null;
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

  HistoryUnion _union(Map<String,int> restingHr, {Map<String,double> hrv = const {}}) => HistoryUnion(
      startDate:'2026-12-14', endDate:'2026-12-21', restingHr:restingHr, hrv: hrv);

  void finish({Map<String,int> restingHr=const {}, Map<String,double> hrv = const {}, bool fresh=true}) {
    gate.complete(_union(restingHr, hrv: hrv));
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
    _PickerHistory history, OfflineSyncSnapshot snapshot,
    {WithingsHealthConnectService? withings, GlobalKey? captureBoundary,
    Size viewport = const Size(1000,1600)}) async {
  // Existing source-specific fixture tests exercise a detected Withings
  // writer, not a generic Health Connect grant. Individual tests can
  // explicitly override this fake evidence before mounting.
  if (withings != null) {
    hc.evidenceRead ??= () async => RecentTrackerEvidence.detected;
  }
  tester.view.physicalSize=viewport;
  tester.view.devicePixelRatio=1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final app = MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: captureBoundary == null ? null :
        notelDarkTheme().copyWith(textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto')),
    home: KeyMetricsScreen(
      backend:profile,healthConnect:hc,historyQueries:history,snapshot:snapshot,
      withingsSessions: profile.credentials, withingsReadingsService: withings,
    ),
  );
  await tester.pumpWidget(captureBoundary == null ? app :
      RepaintBoundary(key: captureBoundary, child: app));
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
  testWidgets('Withings additions are source-only real Key Metrics tiles and honor selected date',
      (tester) async {
    final profile = _profile();
    final hc = _Device(weight: 71);
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_withings_test');
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 8);
    final yesterday = DateTime(now.year, now.month, now.day-1, 8);
    String key(DateTime d) => '${d.year}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';
    const values = <String,num>{'bodyFat':0,'leanBodyMass':50,'boneMass':2.25,
      'bodyTemperature':36.5,'bmr':1500};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final metric = call.arguments['metric'] as String;
      calls.add(metric);
      return {'status':'ready','source':WithingsHealthConnectService.sourcePackage,
        'metric':metric, 'records':[
          {'t':today.millisecondsSinceEpoch,'value':values[metric]},
          if(metric == 'bodyFat') {'t':yesterday.millisecondsSinceEpoch,'value':21.3},
        ]};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _mount(tester,profile,hc,history,await _snapshot(),
      withings:WithingsHealthConnectService(channel:channel));
    profile.pull.complete(null);
    history.finish(restingHr:{key(today):57,key(yesterday):55});
    await tester.pumpAndSettle();
    expect(calls,isEmpty);
    final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
    await tester.scrollUntilVisible(refresh, 300);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(calls, ['bodyFat','leanBodyMass','boneMass','bodyTemperature','bmr']);
    final expected = {'bodyFat':'0','leanBodyMass':'110.23','boneMass':'4.96',
      'bodyTemperature':'97.70','bmr':'1500'};
    for(final entry in expected.entries) {
      final card=find.byKey(ValueKey('key_metrics_withings_${entry.key}'));
      await tester.ensureVisible(card);
      final tile = tester.widget<MetricTile>(find.descendant(of:card,matching:find.byType(MetricTile)));
      expect(tile.value,entry.value);
      expect(tile.subtitle,contains('Withings'));
    }
    expect(find.byKey(const ValueKey('key_metrics_withings_weight')),findsNothing);
    expect(hc.weightReads,1);
    expect(hc.heartReads,1);
    final day = find.text(yesterday.day.toString());
    await tester.tap(day);
    await tester.pumpAndSettle();
    final bodyFat = find.byKey(const ValueKey('key_metrics_withings_bodyFat'));
    await tester.ensureVisible(bodyFat);
    expect(tester.widget<MetricTile>(find.descendant(of:bodyFat,matching:find.byType(MetricTile))).value,'21.30');
    final bone = find.byKey(const ValueKey('key_metrics_withings_boneMass'));
    await tester.ensureVisible(bone);
    expect(tester.widget<MetricTile>(find.descendant(of:bone,matching:find.byType(MetricTile))).value,isNull);
    expect(calls,hasLength(5));
    expect(hc.evidenceSources, ['withings', 'withings']);
    expect(find.text('Withings · Health Connect'), findsOneWidget);
  });

  for (final status in [RecentTrackerEvidence.noData, RecentTrackerEvidence.unverified]) {
    testWidgets('Withings section is hidden for $status despite generic access', (tester) async {
      final profile = _profile();
      final hc = _Device(weight: 71)..evidenceRead = () async => status;
      final history = _PickerHistory();
      const channel = MethodChannel('key_metrics_withings_hidden');
      var reads = 0;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async {
        reads++;
        return {'status':'permission'};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await _mount(tester, profile, hc, history, await _snapshot(),
          withings: WithingsHealthConnectService(channel: channel));
      profile.pull.complete(null);
      history.finish();
      await tester.pumpAndSettle();
      expect(hc.evidenceSources, ['withings']);
      expect(find.text('Withings · Health Connect'), findsNothing);
      expect(find.byKey(const ValueKey('key_metrics_withings_refresh')), findsNothing);
      expect(find.byKey(const ValueKey('key_metrics_withings_bodyFat')), findsNothing);
      expect(find.text('157'), findsOneWidget);
      expect(reads, 0);
    });
  }

  testWidgets('detected Withings writer with only other supported metrics still shows empty additional cards', (tester) async {
    final profile = _profile();
    final hc = _Device(weight: 71)..evidenceRead = () async => RecentTrackerEvidence.detected;
    final history = _PickerHistory();
    // The native source probe may have detected a recent Weight or Height
    // record; none of the five additional queries needs to return a row.
    const channel = MethodChannel('key_metrics_withings_other_metrics');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => {
      'status':'ready','source':WithingsHealthConnectService.sourcePackage,
      'metric':call.arguments['metric'],'records':[],
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _mount(tester, profile, hc, history, await _snapshot(),
        withings: WithingsHealthConnectService(channel: channel));
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(refresh, findsOneWidget);
    for (final metric in withingsAdditionalMetrics) {
      final card = find.byKey(ValueKey('key_metrics_withings_${metric.name}'));
      await tester.ensureVisible(card);
      final tile = tester.widget<MetricTile>(
          find.descendant(of:card, matching:find.byType(MetricTile)));
      expect(tile.value, isNull);
      expect(tile.customNote, 'No Withings reading for this date');
    }
  });

  testWidgets('Withings evidence is rechecked on resume and refresh, revocation hides group', (tester) async {
    final profile = _profile();
    var evidence = RecentTrackerEvidence.detected;
    final hc = _Device(weight: 71)..evidenceRead = () async => evidence;
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_withings_revoke');
    var reads = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async {
      reads++;
      return {'status':'permission'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _mount(tester, profile, hc, history, await _snapshot(),
        withings: WithingsHealthConnectService(channel: channel));
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
    expect(refresh, findsOneWidget);
    evidence = RecentTrackerEvidence.unverified;
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(refresh, findsNothing);
    expect(reads, 0);

    evidence = RecentTrackerEvidence.detected;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(refresh, findsOneWidget);
    final resumedCheck = Completer<RecentTrackerEvidence>();
    hc.evidenceRead = () => resumedCheck.future;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    // Flutter suspends rendering while paused. Assert on the first
    // resumed frame, with the revalidation deliberately still pending.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(refresh, findsNothing);
    resumedCheck.complete(RecentTrackerEvidence.noData);
    await tester.pumpAndSettle();
    expect(refresh, findsNothing);
    expect(reads, 0);
    expect(hc.evidenceSources, ['withings','withings','withings','withings']);
  });

  testWidgets('late positive Withings evidence cannot reveal section after owner switch', (tester) async {
    final profile = _profile();
    final pending = Completer<RecentTrackerEvidence>();
    final hc = _Device(weight: 71)..evidenceRead = () => pending.future;
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_withings_evidence_switch');
    await _mount(tester, profile, hc, history, await _snapshot(),
        withings: WithingsHealthConnectService(channel: channel));
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    expect(hc.evidenceSources, ['withings']);
    expect(find.text('Withings · Health Connect'), findsNothing);
    await profile.credentials.saveSession(token:'other',refreshToken:'other',email:'other@example.invalid');
    pending.complete(RecentTrackerEvidence.detected);
    await tester.pumpAndSettle();
    expect(find.text('Withings · Health Connect'), findsNothing);
    expect(find.byKey(const ValueKey('key_metrics_withings_bodyFat')), findsNothing);
  });

  testWidgets('stale evidence from before backgrounding cannot override resumed negative check', (tester) async {
    final profile = _profile();
    final pending = Completer<RecentTrackerEvidence>();
    var checks = 0;
    final hc = _Device(weight: 71)..evidenceRead = () =>
        ++checks == 1 ? pending.future : Future.value(RecentTrackerEvidence.noData);
    final history = _PickerHistory();
    await _mount(tester, profile, hc, history, await _snapshot());
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    expect(checks, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(checks, 2);
    pending.complete(RecentTrackerEvidence.detected);
    await tester.pumpAndSettle();
    expect(find.text('Withings · Health Connect'), findsNothing);
  });

  testWidgets('Withings refresh rejects a late response after account switch', (tester) async {
    final profile = _profile();
    final hc = _Device(weight: 71);
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_withings_switch');
    final completer = Completer<Object?>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel,(_) => completer.future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel,null));
    await _mount(tester,profile,hc,history,await _snapshot(),
      withings:WithingsHealthConnectService(channel:channel));
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
    await tester.scrollUntilVisible(refresh,300);
    await tester.tap(refresh);
    await tester.pump();
    await profile.credentials.saveSession(token:'other',refreshToken:'other',email:'other@example.invalid');
    completer.complete({'status':'ready','source':WithingsHealthConnectService.sourcePackage,
      'metric':'bodyFat','records':[{'t':DateTime.now().millisecondsSinceEpoch,'value':49.99}]});
    await tester.pumpAndSettle();
    expect(find.text('49.99'),findsNothing);
    expect(find.byKey(const ValueKey('key_metrics_withings_bodyFat')),findsNothing);
  });

  testWidgets('Withings-only local readings remain available during complete generic and profile outage',
      (tester) async {
    final profile = _profile();
    final hc = _EmptyGenericDevice();
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_withings_local_only');
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel,(call) async {
      final metric = call.arguments['metric'] as String;
      calls.add(metric);
      if (metric != 'bodyFat') return {'status':'permission'};
      return {'status':'ready','source':WithingsHealthConnectService.sourcePackage,
        'metric':metric,'records':[{'t':DateTime.now().millisecondsSinceEpoch,'value':24.2}]};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel,null));
    await _mount(tester,profile,hc,history,await _snapshot(),
      withings:WithingsHealthConnectService(channel:channel));
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not load your metrics'),findsOneWidget);
    expect(find.text('Try again'),findsOneWidget);
    expect(calls,isEmpty);
    final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
    await tester.scrollUntilVisible(refresh,300);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(calls,hasLength(5));
    final card = find.byKey(const ValueKey('key_metrics_withings_bodyFat'));
    await tester.ensureVisible(card);
    expect(tester.widget<MetricTile>(find.descendant(of:card,matching:find.byType(MetricTile))).value,'24.20');
    expect(find.textContaining('Could not load your metrics'),findsOneWidget);
    await profile.credentials.saveSession(token:'other',refreshToken:'other',email:'other@example.invalid');
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('key_metrics_withings_bodyFat')),findsNothing);
    expect(find.text('24.20'),findsNothing);
    expect(calls,hasLength(5));
  });

  testWidgets('slow full-day heart read never gates the other tiles or date navigation', (tester) async {
    final profile = _profile();
    final hc = _SlowHeartDevice();
    final history = _PickerHistory();
    await _mount(tester, profile, hc, history, await _snapshot());
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    String key(DateTime d) => '${d.year}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';
    profile.pull.complete(null);
    history.finish(restingHr: {key(now): 57, key(yesterday): 55});
    await tester.pump(const Duration(milliseconds: 200));
    expect(hc.heartGate.isCompleted, isFalse);
    expect(hc.heartReads, 1);
    expect(find.text('157'), findsOneWidget);
    expect(find.text('14.5'), findsOneWidget);
    expect(find.text('98.0'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    final day = find.text(yesterday.day.toString());
    await tester.tap(day);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text(formatMetricDate(yesterday)), findsOneWidget);
    expect(find.text('55'), findsOneWidget);
    expect(hc.heartReads, 1); // no second provider batch while the first is active
    hc.heartGate.complete([
      HrSample(timeMs: DateTime(now.year, now.month, now.day, 8).millisecondsSinceEpoch, bpm: 177),
    ]);
    await tester.pumpAndSettle();
    expect(hc.heartReads, 2);
    expect(hc.heartDates.last, key(yesterday));
    expect(find.text('177'), findsNothing);
    expect(find.text(formatMetricDate(yesterday)), findsOneWidget);
  });

  testWidgets('Withings slow card stays checking while siblings resolve, at most two calls in flight', (tester) async {
    final profile = _profile();
    final hc = _Device(weight: 71);
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_withings_slow');
    final gate = Completer<Object?>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    var active = 0;
    var maxActive = 0;
    final now = DateTime.now();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments['latestPerDay'], isTrue);
      final metric = call.arguments['metric'] as String;
      calls.add(metric);
      active++;
      if (active > maxActive) maxActive = active;
      try {
        if (metric == 'bodyFat') return await gate.future;
        return {'status':'ready', 'source': WithingsHealthConnectService.sourcePackage,
          'metric':metric, 'records': [
            {'t':now.millisecondsSinceEpoch, 'value':metric == 'leanBodyMass' ? 50 : 2},
          ]};
      } finally {
        active--;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _mount(tester, profile, hc, history, await _snapshot(),
        withings: WithingsHealthConnectService(channel:channel));
    profile.pull.complete(null);
    history.finish();
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
    await tester.scrollUntilVisible(refresh, 300);
    await tester.tap(refresh);
    for (var i=0; i<5; i++) { await tester.pump(const Duration(milliseconds:100)); }
    final fat = find.byKey(const ValueKey('key_metrics_withings_bodyFat'));
    await tester.ensureVisible(fat);
    final fatTile = tester.widget<MetricTile>(find.descendant(of: fat, matching: find.byType(MetricTile)));
    expect(fatTile.customNote, 'Checking…');
    expect(fatTile.value, isNull);
    expect(maxActive, lessThanOrEqualTo(2));
    final lean = find.byKey(const ValueKey('key_metrics_withings_leanBodyMass'));
    await tester.ensureVisible(lean);
    expect(tester.widget<MetricTile>(find.descendant(of: lean, matching: find.byType(MetricTile))).value, '110.23');
    gate.complete({'status':'unavailable'});
    await tester.pumpAndSettle();
    await tester.ensureVisible(fat);
    expect(tester.widget<MetricTile>(find.descendant(of: fat, matching: find.byType(MetricTile))).customNote, 'Read unavailable');
    expect(calls,hasLength(5));
  });

  testWidgets('saved selected-day HRV paints while its live provider read is suspended', (tester) async {
    final profile = _profile();
    final hc = _SlowHrvDevice();
    final history = _PickerHistory();
    await _mount(tester, profile, hc, history, await _snapshot());
    final now = DateTime.now();
    final today = '${now.year}-${now.month.toString().padLeft(2,'0')}-${now.day.toString().padLeft(2,'0')}';
    profile.pull.complete(null);
    history.finish(hrv: {today: 61.0});
    await tester.pump(const Duration(milliseconds: 200));
    expect(hc.hrvGate.isCompleted, isFalse);
    expect(find.text('61'), findsOneWidget);
    hc.hrvGate.complete(63);
    await tester.pumpAndSettle();
    expect(find.text('63'), findsOneWidget);
    expect(find.text('61'), findsNothing);
  });

  testWidgets('confirmed empty device day is not mislabeled as provider failure', (tester) async {
    final profile = _profile();
    final hc = _EmptyGenericDevice();
    final history = _PickerHistory();
    await _mount(tester, profile, hc, history, await _snapshot());
    profile.pull.complete({'todayAvgHr': 70});
    history.finish();
    await tester.pumpAndSettle();
    expect(find.text('70'), findsOneWidget);
    expect(find.text('Reading unavailable'), findsNothing);
    expect(find.text('No Data Recorded'), findsWidgets);
  });

  testWidgets('compact Key Metrics uses aligned Home-style tiles without clipping and history still opens',
      (tester) async {
    final profile = _profile();
    final hc = _Device(weight: 71);
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_compact_test');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final now = DateTime.now();
    final point = DateTime(now.year, now.month, now.day, 8).millisecondsSinceEpoch;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final metric = call.arguments['metric'] as String;
      return {
        'status': 'ready',
        'source': WithingsHealthConnectService.sourcePackage,
        'metric': metric,
        'records': [
          if (metric == 'bodyFat') {'t': point, 'value': 0},
        ],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _mount(tester, profile, hc, history, await _snapshot(),
        withings: WithingsHealthConnectService(channel: channel));
    tester.view.physicalSize = const Size(360, 780);
    profile.pull.complete({'todayAvgHr': 70});
    history.finish();
    await tester.pumpAndSettle();

    Finder tile(String title) => find.byWidgetPredicate(
        (widget) => widget is MetricTile && widget.title == title);
    final hr = tester.getRect(tile('Heart Rate'));
    final weight = tester.getRect(tile('Weight'));
    expect(hr.left, lessThan(weight.left));
    expect(hr.top, closeTo(weight.top, 0.1));
    expect(hr.height, closeTo(weight.height, 0.1));
    expect(hr.height, lessThan(180)); // lower than the old 180dp minimum
    expect(hr.height, greaterThanOrEqualTo(48));
    expect(find.descendant(of: tile('Heart Rate'), matching: find.text('80')),
        findsOneWidget);
    expect(find.descendant(of: tile('Weight'), matching: find.text('157')),
        findsOneWidget);
    expect(tester.takeException(), isNull);

    // The same real screen reflows to one column at a larger text
    // scale, rather than shrinking or clipping its long labels.
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    final largeHr = tester.getRect(tile('Heart Rate'));
    final largeWeight = tester.getRect(tile('Weight'));
    expect(largeHr.left, closeTo(largeWeight.left, 0.1));
    expect(largeHr.top, lessThan(largeWeight.top));
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();

    final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    final fat = find.byKey(const ValueKey('key_metrics_withings_bodyFat'));
    await tester.ensureVisible(fat);
    expect(find.descendant(of: fat, matching: find.text('0')), findsOneWidget);
    expect(tester.getSize(fat).height, greaterThanOrEqualTo(48));
    final lean = find.byKey(const ValueKey('key_metrics_withings_leanBodyMass'));
    expect(tester.widget<MetricTile>(
        find.descendant(of: lean, matching: find.byType(MetricTile))).value, isNull);
    expect(tester.takeException(), isNull);

    await tester.tap(fat);
    await tester.pumpAndSettle();
    expect(find.byType(WithingsMetricDetailScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(KeyMetricsScreen), findsOneWidget);
  });

  testWidgets('compact card supports large text, honest missing state, zero and live value during sync',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 240,
                child: Column(children: [
                  MetricTile(
                    title: 'Body fat percentage',
                    value: '0',
                    unit: '%',
                    icon: Icons.percent,
                    color: Colors.purple,
                    isLoading: true,
                    onTap: () => taps++,
                  ),
                  const MetricTile(
                    title: 'Lean body mass',
                    value: null,
                    unit: 'lbs',
                    icon: Icons.fitness_center,
                    color: Colors.purple,
                    customNote: 'No Withings reading for this date',
                  ),
                  const MetricTile(
                    title: 'Breathing Rate',
                    value: null,
                    unit: 'brpm',
                    icon: Icons.air,
                    color: Colors.green,
                    isLoading: true,
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    ));
    final cards = find.byType(MetricTile);
    expect(cards, findsNWidgets(3));
    expect(tester.getSize(cards.first).height, greaterThanOrEqualTo(48));
    expect(find.descendant(of: cards.first, matching: find.text('0')), findsOneWidget);
    expect(find.descendant(of: cards.first, matching: find.text('Syncing…')), findsOneWidget);
    expect(find.descendant(of: cards.at(1),
        matching: find.text('No Withings reading for this date')), findsOneWidget);
    expect(find.descendant(of: cards.at(2), matching: find.text('Syncing…')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(cards.first);
    expect(taps, 1);
  });


  // Branch CI can capture the actual Flutter view from synthetic data, not
  // a mock of the rendered widgets. Normal test runs need no file writes.
  final captureDir = Platform.environment['KEY_METRICS_CAPTURE_OUT'];
  if (captureDir != null) {
    testWidgets('capture compact Key Metrics with synthetic readings', (tester) async {
      await tester.runAsync(() async {
        final fonts = FontLoader('Roboto');
        fonts.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        fonts.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await fonts.load();
        final sdk = Platform.environment['FLUTTER_ROOT'];
        if (sdk != null) {
          final icons = await File(
              '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
              .readAsBytes();
          final iconLoader = FontLoader('MaterialIcons');
          iconLoader.addFont(Future.value(ByteData.view(icons.buffer)));
          await iconLoader.load();
        }
      });
      final profile = _profile();
      final hc = _Device(weight: 71);
      final history = _PickerHistory();
      const channel = MethodChannel('key_metrics_capture_test');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final metric = call.arguments['metric'] as String;
        return {
          'status': 'ready',
          'source': WithingsHealthConnectService.sourcePackage,
          'metric': metric,
          'records': [],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final boundaryKey = GlobalKey();
      await _mount(tester, profile, hc, history, await _snapshot(),
          withings: WithingsHealthConnectService(channel: channel),
          captureBoundary: boundaryKey, viewport: const Size(412, 915));
      profile.pull.complete({'todayAvgHr': 70});
      history.finish();
      await tester.pumpAndSettle();
      final refresh = find.byKey(const ValueKey('key_metrics_withings_refresh'));
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      final firstCard = find.byWidgetPredicate(
          (widget) => widget is MetricTile && widget.title == 'Heart Rate');
      await tester.ensureVisible(firstCard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final boundary = boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final rendered = await boundary.toImage(pixelRatio: 2);
        try {
          final bytes = await rendered.toByteData(format: ui.ImageByteFormat.png);
          final out = Directory(captureDir)..createSync(recursive: true);
          await File('${out.path}/key-metrics-synthetic.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          rendered.dispose();
        }
      });
    });
  }

}
