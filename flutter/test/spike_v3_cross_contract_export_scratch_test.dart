import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/spike_capture_v3.dart';
import 'package:tabs_lab/src/data/spike_capture_v3_outbox.dart';
import 'package:tabs_lab/src/data/spike_capture_v3_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

const owner = 'cross-contract-device@example.invalid';
const zone = 'America/Chicago';
const ms = 60000;
final now = DateTime.utc(2026, 12, 24, 18);

class SyntheticHc extends HealthConnectService {
  final List<HrSample> samples;
  final SpikeCaptureZoneDay zoneDay;
  final bool partial;
  SyntheticHc(this.samples, this.zoneDay, {this.partial = false});
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample>, HrWindowLedger)? onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs, int? untilMs, bool runToCompletion = false,
  }) async {
    expect(fromMs, isNull);
    expect(untilMs, isNull);
    return HcReadOutcome(value: samples, windowsTotal: 12,
      windowsLanded: partial ? 11 : 12, windowsMissing: partial ? 1 : 0,
      coveredThroughMs: partial ? zoneDay.startMs + 60 * ms : zoneDay.endMs,
      partialCode: partial ? 'HR_SAMPLES_PARTIAL' : null);
  }
}

DateTime civil(String d) => DateTime.parse(d);
SpikeCaptureZoneDay dayFor(String d) => SpikeCaptureZoneDay.forDate(civil(d),zone)!;
List<HrSample> series(SpikeCaptureZoneDay d,int first,int duration,
    Map<int,int> highs) => [
  for(var i=0;i<=duration;i++)
    HrSample(timeMs:d.startMs+(first+i)*ms,bpm:highs[i]??70),
];
Map<int,int> highEvents(int n,int step,int peak) =>
    {for(var i=0;i<n;i++) i*step:(i==n-1?peak:112)};
void exportBody(String label,String body) {
  // Exact HTTP JSON bytes only, all fictional health data; no auth header.
  print('CROSS_CONTRACT_PAYLOAD '+label+' '+base64Encode(utf8.encode(body)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual enabled sidecar exports HTTP bytes from clean synthetic HC days and legacy rollback',() async {
    PatternsCacheSession.debugInProcessLocks=true;
    addTearDown(() {
      FlutterSecureStorage.setMockInitialValues({});
      PatternsCacheSession.debugResetInProcessLocks();
      PatternsCacheSession.debugInProcessLocks=false;
    });

    Future<void> run(String label,String date,List<HrSample> samples,
        {bool partial=false,bool empty=false,bool rollback=false}) async {
      FlutterSecureStorage.setMockInitialValues({});
      PatternsCacheSession.debugResetInProcessLocks();
      final auth=SessionStore();
      await auth.saveSession(token:'synthetic-cross-contract',refreshToken:'synthetic-refresh',email:owner);
      bool cap=true;
      var posts=0;
      var capabilities=0;
      final box=SpikeCaptureV3Outbox();
      final backend=TabsBackend(sessionStore:auth,client:MockClient((request) async {
        expect(request.headers['authorization']??request.headers['Authorization'],'Bearer synthetic-cross-contract');
        if(request.method=='GET') {
          capabilities++;
          expect(request.url.path,'/api/sync/capabilities');
          return cap ? http.Response('{"spikeCaptureVersion":3}',200) : http.Response('{}',404);
        }
        expect(request.url.path,'/api/sync/daily-biometrics');
        final rows=(jsonDecode(request.body) as Map)['days'] as List;
        final row=rows.single as Map;
        final wire=row['spikeCapture'];
        posts++;
        if(wire is Map) {
          expect(cap,isTrue);
          expect(row.containsKey('spikeHighMs'),isFalse);
          exportBody(label,request.body);
          return http.Response(jsonEncode({'synced':1,'spikeCaptures':[{
            'date':row['date'],'status':'accepted','storedVersion':wire['version'],
            'storedObservationCutoffMs':wire['observationCutoffMs'],
            'storedCoverageMinutes':wire['coverageMinutes'],
          }]}),200);
        }
        expect(rollback,isTrue);
        expect(row['spikeCount'],30);
        exportBody('rollback_legacy',request.body);
        return http.Response('{"synced":1}',200);
      }));
      var clock=now;
      final sidecar=SpikeCaptureV3Sync.withDeps(outbox:box,enabled:true,
        clock:()=>clock,zoneReader:() async=>zone,
        post:(b,e)=>backend.postVerifiedSpikeCaptures(captures:b.captures,
          legacyDays:b.legacyDays,owner:e.owner!,generation:e.generation));
      final day=dayFor(date);
      final observation=await sidecar.begin(day:civil(date),owner:owner);
      expect(observation,isNotNull,reason:'actual Dart IANA and native day bounds agree');
      final hc=SyntheticHc(samples,day,partial:partial);
      final outcome=await hc.readHrDayChunked(day:civil(date));
      final recorded=await sidecar.record(observation:observation,outcome:outcome,
        finishedAtMs:clock.millisecondsSinceEpoch);
      if(partial || empty) {
        expect(recorded,isFalse);
        expect(await sidecar.flush(owner),isEmpty);
        expect(posts,0);
        expect(capabilities,0);
        print('CROSS_CONTRACT_REFUSED '+label);
        return;
      }
      expect(recorded,isTrue);
      expect(await sidecar.flush(owner),{date});
      expect(posts,1);
      if(rollback) {
        // A real new locally observed capture is queued, but old server
        // capability absence prevents its atomic POST, not legacy transport.
        clock=clock.add(const Duration(seconds:1));
        final obs=await sidecar.begin(day:civil(date),owner:owner);
        final stronger=series(day,60,630,highEvents(30,20,136));
        expect(await sidecar.record(observation:obs,
          outcome:await SyntheticHc(stronger,day).readHrDayChunked(day:civil(date)),
          finishedAtMs:clock.millisecondsSinceEpoch),isTrue);
        cap=false;
        expect(await sidecar.flush(owner),isEmpty);
        expect(posts,1);
        final store=HealthHistoryStore.testInstance();
        final disk=<String,String>{};
        store.debugSetStore(read:(k) async=>disk[k],write:(k,v) async=>disk[k]=v,
          delete:(k) async=>disk.remove(k));
        await store.warmFromDisk(currentEmail:owner);
        final sync=DailyBiometricsSync.withDeps(store:store,backend:backend,v3:sidecar,
          ownerProvider:() async=>owner,fetcher:() async=>const [],
          watchHint:(date,postedAtMs) async {});
        final highs=List.generate(30,(i)=>day.startMs+(60+i*20)*ms);
        expect(await sync.sendSpikeInputFor(date,highMs:highs,spikeCount:30,stamp:store.ownerStamp),isTrue);
        expect(posts,2);
      }
    }

    final core=dayFor('2026-12-20');
    final original=series(core,60,600,highEvents(26,20,136));
    final summary=computeDailyHrSpikeSummary(original)!;
    expect(summary.spikeCount,26);
    expect(summary.maxBpm,136);
    await run('core26',core.date,original,rollback:true);
    await run('stale8',core.date,series(core,60,120,highEvents(8,12,160)));
    await run('later_thinner',core.date,series(core,660,30,{0:118}));
    await run('account_b3',core.date,series(core,60,60,highEvents(3,20,118)));
    final zero=dayFor('2026-12-19');
    await run('zero',zero.date,series(zero,480,60,{30:92}));
    await run('empty','2026-12-17',[],empty:true);
    await run('partial',core.date,original,partial:true);
    final midnight=dayFor('2026-12-16');
    await run('midnight',midnight.date,series(midnight,1438,1,{0:136}));
    for(final d in ['2026-03-08','2026-11-01']) {
      final dst=dayFor(d);
      final length=(dst.endMs-dst.startMs)~/ms;
      expect(length,d=='2026-03-08'?1380:1500);
      await run(d=='2026-03-08'?'dst_spring':'dst_fall',d,
        series(dst,0,length-1,{180:120}));
    }
  });
}
