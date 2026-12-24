import 'dart:async';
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
import 'spike_capture_v3_test.dart' as fixture;

const owner='capture-owner@example.invalid';
DateTime _clock()=>DateTime.utc(2026,12,20,12);
final day=fixture.zone('2026-12-20');
final t=day.startMs+3600000;
SpikeCaptureV3 _candidate(List<(int,int)> points)=>fixture.capture(day,[
  for(final p in points)HrSample(timeMs:t+p.$1*60000,bpm:p.$2),
]);
SpikeCaptureV3 _initial()=>_candidate([(0,120),(1,70),(10,110),(11,70)]);
SpikeCaptureV3 _stronger()=>_candidate([(0,120),(1,70),(10,110),(11,70),(20,130),(21,70)]);
SpikeCaptureAck _ack(SpikeCaptureV3 c,{SpikeCaptureAckStatus status=SpikeCaptureAckStatus.accepted,
  int? version,int? cutoff,int? coverage})=>SpikeCaptureAck(c.date,status,
  SpikeCaptureFloor(version??c.version,cutoff??c.cutoffMs,coverage??c.coverageMinutes));
HcReadOutcome<List<HrSample>> _outcome({bool partial=false})=>HcReadOutcome(
    value:[HrSample(timeMs:t,bpm:120),HrSample(timeMs:t+60000,bpm:70)],
    windowsTotal:12,windowsLanded:partial?11:12,windowsMissing:partial?1:0,
    coveredThroughMs:day.endMs,partialCode:partial?'HR_SAMPLES_PARTIAL':null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SessionStore auth;
  late PatternsCacheEpoch epoch;
  setUp(() async {
    PatternsCacheSession.debugInProcessLocks=true;
    PatternsCacheSession.debugResetInProcessLocks();
    FlutterSecureStorage.setMockInitialValues({});
    auth=SessionStore();
    await auth.saveSession(token:'synthetic',refreshToken:'synthetic-refresh',email:owner);
    epoch=(await PatternsCacheSession.capture())!;
  });
  tearDown(() {
    FlutterSecureStorage.setMockInitialValues({});
    PatternsCacheSession.debugResetInProcessLocks();
    PatternsCacheSession.debugInProcessLocks=false;
  });

  test('durable pending retry and first-day clean legacy compatibility, identical read does not bump version', () async {
    final box=SpikeCaptureV3Outbox();
    expect(await box.record(epoch,_initial(),nowMs:_clock().millisecondsSinceEpoch),isTrue);
    final first=(await box.pending(epoch,nowMs:_clock().millisecondsSinceEpoch))!;
    expect(first.legacyDays,{day.date});
    final row=first.wireRows.single;
    expect(row['spikeCount'],2);
    expect(row['maxHrBpm'],120);
    expect(row.containsKey('spikeHighMs'),isFalse);
    expect(first.captures.single.toWire()['coverageMinutes'],3);
    final restarted=SpikeCaptureV3Outbox();
    expect(await restarted.record(epoch,_initial(),nowMs:_clock().millisecondsSinceEpoch+1),isTrue);
    final retry=(await restarted.pending(epoch,nowMs:_clock().millisecondsSinceEpoch+1))!;
    expect(retry.captures.single.toJson(),first.captures.single.toJson());
    expect(await restarted.verifiedDates(epoch),isEmpty);
  });

  test('later thinner and earlier fuller reads never overwrite a stronger persisted capture', () async {
    final box=SpikeCaptureV3Outbox();
    await box.record(epoch,_initial(),nowMs:_clock().millisecondsSinceEpoch);
    final existing=(await box.pending(epoch,nowMs:_clock().millisecondsSinceEpoch))!;
    final cap=existing.captures.single;
    final laterThinner=_candidate([(0,120),(30,70)]);
    expect(laterThinner.cutoffMs,greaterThan(cap.cutoffMs));
    expect(laterThinner.coverageMinutes,lessThan(cap.coverageMinutes));
    expect(await box.record(epoch,laterThinner,nowMs:_clock().millisecondsSinceEpoch+1),isFalse);
    final earlierFuller=_candidate([(0,120),(1,70),(2,70),(3,70),(4,70),(5,70),(6,70)]);
    expect(earlierFuller.cutoffMs,lessThan(cap.cutoffMs));
    expect(earlierFuller.coverageMinutes,greaterThan(cap.coverageMinutes));
    expect(await box.record(epoch,earlierFuller,nowMs:_clock().millisecondsSinceEpoch+2),isFalse);
    expect((await box.pending(epoch,nowMs:_clock().millisecondsSinceEpoch+3))!.captures.single.toJson(),cap.toJson());
  });

  test('late acknowledged old request cannot erase newer persisted capture; verified day updates capture-only', () async {
    final box=SpikeCaptureV3Outbox();
    final now=_clock().millisecondsSinceEpoch;
    await box.record(epoch,_initial(),nowMs:now);
    final old=(await box.pending(epoch,nowMs:now))!;
    await box.record(epoch,_stronger(),nowMs:now+1);
    expect(await box.acknowledge(epoch,old,{day.date:_ack(old.captures.single)}),isTrue);
    final newer=(await box.pending(epoch,nowMs:now+2))!;
    expect(newer.captures.single.spikeCount,3);
    expect(newer.legacyDays,isEmpty);
    expect(newer.wireRows.single.keys,unorderedEquals(['date','spikeCapture']));
    expect(await box.verifiedDates(epoch),{day.date});
    expect(await box.acknowledge(epoch,newer,{day.date:_ack(newer.captures.single)}),isTrue);
    expect(await box.pending(epoch,nowMs:now+3),isNull);
    // Same clean payload even after restart must not generate a new version.
    await SpikeCaptureV3Outbox().record(epoch,_stronger(),nowMs:now+4);
    expect(await box.pending(epoch,nowMs:now+4),isNull);

  });

  test('rejected capture does not blindly retry; fresh tie re-derivation can bump stored version', () async {
    final box=SpikeCaptureV3Outbox();
    final now=_clock().millisecondsSinceEpoch;
    await box.record(epoch,_initial(),nowMs:now);
    final original=(await box.pending(epoch,nowMs:now))!;
    final sent=original.captures.single;
    final floorVersion=sent.version+99;
    await box.acknowledge(epoch,original,{day.date:_ack(sent,status:SpikeCaptureAckStatus.rejectedStale,version:floorVersion)});
    expect(await box.pending(epoch,nowMs:now+1),isNull);
    expect(await box.verifiedDates(epoch),{day.date});
    // Fresh real read, identical observation axes, can tie-break version.
    expect(await box.record(epoch,_initial(),nowMs:now+1),isTrue);
    final retry=(await box.pending(epoch,nowMs:now+1))!;
    expect(retry.captures.single.version,greaterThan(floorVersion));
    expect(retry.legacyDays,isEmpty);
  });

  test('session change fences late result and wipes owner pending/floor, including same owner new epoch', () async {
    final box=SpikeCaptureV3Outbox();
    final now=_clock().millisecondsSinceEpoch;
    await box.record(epoch,_initial(),nowMs:now);
    final pending=(await box.pending(epoch,nowMs:now))!;
    await auth.saveSession(token:'other',refreshToken:'other',email:'other@example.invalid');
    final next=(await PatternsCacheSession.capture())!;
    expect(await box.acknowledge(epoch,pending,{day.date:_ack(pending.captures.single)}),isFalse);
    expect(await box.record(epoch,_stronger(),nowMs:now+1),isFalse);
    expect(await box.pending(next,nowMs:now+1),isNull);
    expect(await const FlutterSecureStorage().containsKey(key:SpikeCaptureV3Outbox.storageKey),isFalse);
    await box.record(next,_initial(),nowMs:now);
    await auth.saveSession(token:'new-token',refreshToken:'new-refresh',email:'other@example.invalid');
    final refreshed=(await PatternsCacheSession.capture())!;
    expect(refreshed.generation,isNot(next.generation));
    expect(await box.pending(refreshed,nowMs:now),isNull);
    expect(await auth.clear(),isTrue);
    expect(await const FlutterSecureStorage().containsKey(key:SpikeCaptureV3Outbox.storageKey),isFalse);
  });

  test('default-off sidecar makes no query capability and no capture; partial or changed zone rejected', () async {
    var postCalls=0,zoneCalls=0;
    final box=SpikeCaptureV3Outbox();
    final disabled=SpikeCaptureV3Sync.withDeps(outbox:box,enabled:false,
      zoneReader:() async {zoneCalls++;return 'UTC';},clock:_clock,
      post:(b,e) async {postCalls++;return (acks:null,capability:false);});
    expect(spikeCaptureV3Enabled,isFalse);
    expect(await disabled.begin(day:DateTime(2026,12,20),owner:owner),isNull);
    expect(await disabled.flush(owner),isEmpty);
    expect(postCalls,0);expect(zoneCalls,0);
    var currentZone='UTC';
    final enabled=SpikeCaptureV3Sync.withDeps(outbox:box,enabled:true,
      zoneReader:() async=>currentZone,clock:_clock,
      post:(b,e) async {postCalls++;return (acks:null,capability:false);});
    final obs=(await enabled.begin(day:DateTime(2026,12,20),owner:owner))!;
    expect(await enabled.record(observation:obs,outcome:_outcome(partial:true),finishedAtMs:_clock().millisecondsSinceEpoch),isFalse);
    currentZone='America/New_York';
    expect(await enabled.record(observation:obs,outcome:_outcome(),finishedAtMs:_clock().millisecondsSinceEpoch),isFalse);
    expect(await box.pending(epoch,nowMs:_clock().millisecondsSinceEpoch),isNull);
    currentZone='UTC';
    expect(await enabled.record(observation:obs,outcome:_outcome(),finishedAtMs:_clock().millisecondsSinceEpoch),isTrue);
    expect(await box.pending(epoch,nowMs:_clock().millisecondsSinceEpoch),isNotNull);
  });

  test('authenticated read-only capability absent/false means no POST, enabled exact version sends valid row, legacy receipt not verified', () async {
    var capability=false, validReceipt=false;
    var now=_clock();
    final requests=<http.Request>[];
    final sentRows=<Map<String,dynamic>>[];
    final backend=TabsBackend(sessionStore:auth,client:MockClient((request) async {
      requests.add(request);
      expect(request.headers['authorization']??request.headers['Authorization'],'Bearer synthetic');
      if(request.method=='GET') {
        expect(request.url.path,'/api/sync/capabilities');
        return http.Response(capability?'{"spikeCaptureVersion":3}':'{"unrelated":true}',200);
      }
      expect(request.url.path,'/api/sync/daily-biometrics');
      final rows=(jsonDecode(request.body) as Map)['days'] as List;
      sentRows.addAll(rows.cast<Map<String,dynamic>>());
      if(!validReceipt) return http.Response('{"synced":1}',200); // old/rollback
      return http.Response(jsonEncode({
        'synced':rows.length,
        'spikeCaptures':[for(final row in rows){
          'date':row['date'],'status':'accepted','storedVersion':row['spikeCapture']['version'],
          'storedObservationCutoffMs':row['spikeCapture']['observationCutoffMs'],
          'storedCoverageMinutes':row['spikeCapture']['coverageMinutes'],
        }],
      }),200);
    }));
    final box=SpikeCaptureV3Outbox();
    final sync=SpikeCaptureV3Sync.withDeps(outbox:box,enabled:true,
      clock:()=>now,zoneReader:() async=>'UTC',
      post:(b,e)=>backend.postVerifiedSpikeCaptures(captures:b.captures,legacyDays:b.legacyDays,owner:e.owner!,generation:e.generation));
    final initial=(await sync.begin(day:DateTime(2026,12,20),owner:owner))!;
    expect(await sync.record(observation:initial,outcome:_outcome(),finishedAtMs:now.millisecondsSinceEpoch),isTrue);
    expect(await sync.flush(owner),isEmpty);
    expect(requests.map((r)=>r.method),['GET']);
    expect(await box.verifiedDates(epoch),isEmpty);
    capability=true;
    now=now.add(const Duration(hours:1,seconds:1));
    expect(await sync.flush(owner),isEmpty);
    expect(requests.map((r)=>r.method),['GET','GET','POST']);
    expect(sentRows.single['spikeCount'],1);
    expect(sentRows.single.containsKey('spikeHighMs'),isFalse);
    expect(await box.verifiedDates(epoch),isEmpty);
    expect(await box.pending(epoch,nowMs:now.millisecondsSinceEpoch),isNull); // backoff
    now=now.add(const Duration(minutes:16));
    validReceipt=true;
    expect(await sync.flush(owner),{day.date});
    expect(sentRows[1],sentRows[0]); // same persisted version, replay-safe
    expect(await box.verifiedDates(epoch),{day.date});
    expect(await box.pending(epoch,nowMs:now.millisecondsSinceEpoch),isNull);
  });

  test('accepted 26 then rollback keeps legacy 30 transport alive; verified capture unchanged by legacy writes', () async {
    var now=_clock();
    var capability='supported';
    int? verifiedServerCount;
    int? legacyServerCount;
    final legacyRows=<Map<String,dynamic>>[];
    var atomicPosts=0;
    final backend=TabsBackend(sessionStore:auth,client:MockClient((request) async {
      if(request.method=='GET') {
        expect(request.url.path,'/api/sync/capabilities');
        return switch(capability) {
          'supported'=>http.Response('{"spikeCaptureVersion":3}',200),
          'missing'=>http.Response('{}',200),
          'malformed'=>http.Response('{"spikeCaptureVersion":"3"}',200),
          _=>http.Response('{}',404),
        };
      }
      expect(request.url.path,'/api/sync/daily-biometrics');
      final rows=(jsonDecode(request.body) as Map)['days'] as List;
      final row=(rows.single as Map).cast<String,dynamic>();
      final atomic=row['spikeCapture'];
      if(atomic is Map) {
        atomicPosts++;
        expect(capability,'supported');
        verifiedServerCount=atomic['spikeCount'] as int;
        return http.Response(jsonEncode({'synced':1,'spikeCaptures':[{
          'date':row['date'],'status':'accepted','storedVersion':atomic['version'],
          'storedObservationCutoffMs':atomic['observationCutoffMs'],
          'storedCoverageMinutes':atomic['coverageMinutes'],
        }]}),200);
      }
      // Mock the documented server contract: legacy write updates only
      // its own row, while v3 reads independently prefer the atomic table.
      legacyRows.add(row);
      legacyServerCount=row['spikeCount'] as int;
      return http.Response('{"synced":1}',200);
    }));
    final box=SpikeCaptureV3Outbox();
    final sidecar=SpikeCaptureV3Sync.withDeps(outbox:box,enabled:true,
      clock:()=>now,zoneReader:() async=>'UTC',
      post:(b,e)=>backend.postVerifiedSpikeCaptures(captures:b.captures,
        legacyDays:b.legacyDays,owner:e.owner!,generation:e.generation));
    SpikeCaptureV3 count(int n)=>_candidate([
      for(var i=0;i<n;i++) ...[(i*6,120),(i*6+1,70)],
    ]);
    expect(await box.record(epoch,count(26),nowMs:now.millisecondsSinceEpoch),isTrue);
    expect(await sidecar.flush(owner),{day.date});
    expect(verifiedServerCount,26);
    expect(await box.verifiedDates(epoch),{day.date});

    final store=HealthHistoryStore.testInstance();
    final disk=<String,String>{};
    store.debugSetStore(read:(k) async=>disk[k],write:(k,v) async=>disk[k]=v,
      delete:(k) async=>disk.remove(k));
    await store.warmFromDisk(currentEmail:owner);
    final sync=DailyBiometricsSync.withDeps(store:store,backend:backend,v3:sidecar,
      ownerProvider:() async=>owner,fetcher:() async=>const [],
      watchHint:(date,postedAtMs) async {});
    final stamp=store.ownerStamp;
    expect(await box.record(epoch,count(30),nowMs:now.millisecondsSinceEpoch+1),isTrue);
    final high=List.generate(30,(i)=>t+i*6*60000);
    for(final mode in ['404','missing','malformed']) {
      capability=mode;
      expect(await sidecar.flush(owner),isEmpty);
      expect(await sync.sendSpikeInputFor(day.date,highMs:high,spikeCount:30,stamp:stamp),isTrue);
      expect(legacyServerCount,30);
      expect(legacyRows.last['spikeCount'],30);
      expect(legacyRows.last['spikeHighMs'],high);
      expect(legacyRows.last.containsKey('spikeCapture'),isFalse);
      expect(verifiedServerCount,26);
      expect(atomicPosts,1);
      now=now.add(const Duration(hours:1,seconds:1));
    }
    // Capability returns: retry the still-pending genuine capture,
    // then legacy partial count cannot replace verified atomic evidence.
    capability='supported';
    expect(await sidecar.flush(owner),{day.date});
    expect(atomicPosts,2);
    expect(verifiedServerCount,30);
    expect(await sync.sendSpikeInputFor(day.date,highMs:high.take(8).toList(),
      spikeCount:8,stamp:stamp),isTrue);
    expect(legacyServerCount,8);
    expect(verifiedServerCount,30);
    expect(await box.verifiedDates(epoch),{day.date});
  });

  test('late transport receipt cannot apply after owner switch', () async {
    final box=SpikeCaptureV3Outbox();
    final completer=Completer<({Map<String,SpikeCaptureAck>? acks,bool capability})>();
    final started=Completer<SpikeCaptureV3Batch>();
    final sync=SpikeCaptureV3Sync.withDeps(outbox:box,enabled:true,clock:_clock,
      post:(b,e){started.complete(b);return completer.future;});
    await box.record(epoch,_initial(),nowMs:_clock().millisecondsSinceEpoch);
    final flight=sync.flush(owner);
    final batch=await started.future;
    await auth.saveSession(token:'new',refreshToken:'new',email:'other@example.invalid');
    completer.complete((acks:{day.date:_ack(batch.captures.single)},capability:true));
    expect(await flight,isEmpty);
    expect(await box.verifiedDates((await PatternsCacheSession.capture())!),isEmpty);
    expect(await const FlutterSecureStorage().containsKey(key:SpikeCaptureV3Outbox.storageKey),isFalse);
  });
}
