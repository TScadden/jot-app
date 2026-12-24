import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/withings_health_connect_service.dart';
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
    _PickerHistory history, OfflineSyncSnapshot snapshot,
    {WithingsHealthConnectService? withings}) async {
  tester.view.physicalSize=const Size(1000,1600);
  tester.view.devicePixelRatio=1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(home: KeyMetricsScreen(
    backend:profile,healthConnect:hc,historyQueries:history,snapshot:snapshot,
    withingsSessions: profile.credentials, withingsReadingsService: withings,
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
      'bodyTemperature':'36.50','bmr':'1500'};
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

  testWidgets('synthetic actual Key Metrics preview', (tester) async {
    await tester.runAsync(() async {
      final root = Platform.environment['FLUTTER_ROOT'];
      final roboto = File('$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf');
      final font = await roboto.exists() ? roboto : File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf');
      await (FontLoader('PreviewSans')..addFont(Future.value(ByteData.sublistView(await font.readAsBytes())))).load();
      final material = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
      final icons = FontLoader('MaterialIcons');
      if (await material.exists()) {
        icons.addFont(Future.value(ByteData.sublistView(await material.readAsBytes())));
      } else {
        icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      }
      await icons.load();
    });
    tester.view.physicalSize = const Size(430, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final profile = _profile();
    final hc = _Device(weight:70);
    final history = _PickerHistory();
    const channel = MethodChannel('key_metrics_withings_preview');
    const renderKey = ValueKey('synthetic_preview');
    final values = <String,num>{'bodyFat':22.1,'leanBodyMass':50,'boneMass':2.25,
      'bodyTemperature':36.6,'bmr':1550};
    final now = DateTime.now();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final metric = call.arguments['metric'] as String;
      return {'status':'ready','source':WithingsHealthConnectService.sourcePackage,
        'metric':metric,'records':[
          {'t':now.millisecondsSinceEpoch,'value':values[metric]},
          {'t':now.subtract(const Duration(days:1)).millisecondsSinceEpoch,'value':values[metric]! - 0.1},
        ]};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel,null));
    final snapshot = await _snapshot();
    final theme = notelDarkTheme();
    await tester.pumpWidget(RepaintBoundary(key:renderKey, child: MaterialApp(
      theme:theme.copyWith(textTheme:theme.textTheme.apply(fontFamily:'PreviewSans')),
      builder:(context, child)=>Directionality(textDirection:TextDirection.ltr,child:Column(children:[
        Container(width:double.infinity,color:const Color(0xff40307e),padding:const EdgeInsets.all(6),
          child:const Text('SYNTHETIC PREVIEW • FICTIONAL DATA',textAlign:TextAlign.center,
            style:TextStyle(fontFamily:'PreviewSans',color:Colors.white,fontSize:11))),
        Expanded(child:child!),
      ])),
      home:KeyMetricsScreen(backend:profile,healthConnect:hc,historyQueries:history,snapshot:snapshot,
        withingsSessions:profile.credentials,withingsReadingsService:WithingsHealthConnectService(channel:channel)),
    )));
    for(var i=0;i<10;i++) await tester.pump(const Duration(milliseconds:100));
    profile.pull.complete({'weightKg':70});
    history.finish();
    await tester.pumpAndSettle();
    Future<void> save(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(renderKey));
      await tester.runAsync(() async {
        final image=await boundary.toImage(pixelRatio:2);
        final bytes=await image.toByteData(format:ui.ImageByteFormat.png);
        await Directory('preview').create(recursive:true);
        await File('preview/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    await save('01-existing-key-metrics');
    final refresh=find.byKey(const ValueKey('key_metrics_withings_refresh'));
    await tester.scrollUntilVisible(refresh,300);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(refresh),alignment:0.0);
    await tester.pumpAndSettle();
    expect(find.text('22.10'),findsOneWidget);
    await save('02-withings-additional-key-metrics');
    final bone = find.byKey(const ValueKey('key_metrics_withings_boneMass'));
    await tester.ensureVisible(bone);
    await tester.tap(bone);
    await tester.pumpAndSettle();
    expect(find.text('Observed readings'),findsOneWidget);
    await save('03-withings-bone-mass-detail');
  });

}
