import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/spike_capture_v3.dart';

SpikeCaptureZoneDay zone(String label,[String id='UTC']) =>
    SpikeCaptureZoneDay.parse(label,id)!;
SpikeCaptureReadEvidence clean(SpikeCaptureZoneDay d) =>
    SpikeCaptureReadEvidence(totalWindows:12,landedWindows:12,missingWindows:0,
      coveredThroughMs:d.endMs,failedOrPartial:false);
HrSample at(int atMs,int bpm)=>HrSample(timeMs:atMs,bpm:bpm);
int utc(int year,int month,int day,int h,int m)=>
    DateTime.utc(year,month,day,h,m).millisecondsSinceEpoch;
SpikeCaptureV3 capture(SpikeCaptureZoneDay d,List<HrSample> readings) =>
    deriveSpikeCaptureV3(day:d,evidence:clean(d),samples:readings,finishedAtMs:d.endMs)!;
List<int> ints(SpikeCaptureV3 c,String key)=>(c.toWire()[key] as List).cast<int>();

void main() {
  test('all events, exact cutoff/peak and actual observed minute coverage from same clean capture', () {
    final d=zone('2026-12-20');
    final samples=<HrSample>[];
    for(var h=1;h<=8;h++) {
      final t=d.startMs+h*3600000;
      samples.addAll([at(t,100+h*5),at(t+60000,70)]);
    }
    // Add another >=100 exactly five minutes after a high; same group.
    samples.add(at(d.startMs+8*3600000+300000,125));
    samples.add(at(d.startMs+8*3600000+360000,71));
    final c=capture(d,samples);
    expect(c.spikeCount,8);
    expect(c.toWire()['topEvents'],hasLength(5));
    expect(ints(c,'hourlyEventCounts').sublist(1,9),List.filled(8,1));
    expect(c.toWire()['dailyPeakBpm'],140);
    expect(c.toWire()['peakAtMs'],d.startMs+8*3600000);
    expect(c.cutoffMs,d.startMs+8*3600000+360000);
    expect(c.coverageMinutes,17); // occupied completed minute bins, not eight elapsed hours
    expect(ints(c,'hourlyCoverageMinutes').fold<int>(0,(a,b)=>a+b),17);
    expect(c.toWire()['minutesOver100'],9);
    expect(c.toWire()['minutesOver120'],5);
    expect(c.captureOnlyRow().keys,containsAll(['date','spikeCapture']));
    expect(c.legacyCompatibleRow().containsKey('spikeHighMs'),isFalse);
    expect(SpikeCaptureV3.fromJson(c.toJson())!.sameObservation(c),isTrue);
  });

  test('clean actual below-threshold readings are a true zero, empty or too-thin are unknown', () {
    final d=zone('2026-12-20');
    final t=d.startMs+600000;
    final zero=capture(d,[at(t,92),at(t+60000,91)]);
    expect(zero.spikeCount,0);
    expect(zero.coverageMinutes,1);
    expect(zero.toWire()['peakBpm'],isNull);
    expect(zero.toWire()['dailyPeakBpm'],92);
    expect(zero.toWire()['minutesOver100'],0);
    for(final readings in <List<HrSample>>[
      [],[at(t,0)],[at(t,120)],[at(t,120),at(t+1000,121)],
      [at(t,251),at(t+60000,70)],
      [at(d.endMs,110),at(t,70)],[at(t,29),at(t+60000,28)],
    ]) {
      expect(deriveSpikeCaptureV3(day:d,evidence:clean(d),samples:readings,finishedAtMs:d.endMs),isNull);
    }
  });

  test('partial, uncovered or unexamined read cannot mint capture from any nonempty data', () {
    final d=zone('2026-12-20');
    final readings=[at(d.startMs,100),at(d.startMs+60000,110)];
    final invalid=[
      const SpikeCaptureReadEvidence(totalWindows:null,landedWindows:null,missingWindows:null,
        coveredThroughMs:null,failedOrPartial:false),
      SpikeCaptureReadEvidence(totalWindows:12,landedWindows:11,missingWindows:1,
        coveredThroughMs:d.endMs,failedOrPartial:false),
      SpikeCaptureReadEvidence(totalWindows:12,landedWindows:12,missingWindows:0,
        coveredThroughMs:d.endMs,failedOrPartial:true),
      SpikeCaptureReadEvidence(totalWindows:12,landedWindows:12,missingWindows:0,
        coveredThroughMs:d.endMs-60000,failedOrPartial:false),
    ];
    for(final e in invalid) {
      expect(deriveSpikeCaptureV3(day:d,evidence:e,samples:readings,finishedAtMs:d.endMs),isNull);
    }
    expect(deriveSpikeCaptureV3(day:d,evidence:clean(d),samples:readings,finishedAtMs:d.startMs),isNull);
  });

  test('sparse samples never turn elapsed query range into coverage or unsupported duration', () {
    final d=zone('2026-12-20');
    final t=d.startMs+3600000;
    final c=capture(d,[at(t,125),at(t+4*60000,126),at(t+5*60000,80)]);
    expect(c.coverageMinutes,2);
    expect(c.spikeCount,1);
    expect(c.toWire()['minutesOver100'],isNull);
    expect(c.toWire()['minutesOver120'],isNull);
    final lastHour=capture(d,[at(t,80),at(t+60000,81),at(t+3600000+10000,110)]);
    expect(lastHour.spikeCount,1);
    expect(ints(lastHour,'hourlyEventCounts')[2],1);
    expect(lastHour.toWire()['hourlyCoverageMinutes'],isNull);
    expect(lastHour.coverageMinutes,2);
  });

  test('DST spring skipped wall-clock hour; fall repeated hour merges two actual elapsed bins', () {
    final spring=zone('2026-03-08','America/New_York');
    expect((spring.endMs-spring.startMs)~/60000,1380);
    final s=capture(spring,[
      at(utc(2026,3,8,6,55),110),at(utc(2026,3,8,6,56),70),
      at(utc(2026,3,8,7,1),120),at(utc(2026,3,8,7,2),70),
    ]);
    expect(s.spikeCount,2);
    expect(ints(s,'hourlyEventCounts')[1],1);
    expect(ints(s,'hourlyEventCounts')[2],0);
    expect(ints(s,'hourlyEventCounts')[3],1);
    expect(ints(s,'hourlyCoverageMinutes')[2],0);
    final fall=zone('2026-11-01','America/New_York');
    expect((fall.endMs-fall.startMs)~/60000,1500);
    final f=capture(fall,[
      at(utc(2026,11,1,5,10),130),at(utc(2026,11,1,5,11),70),
      at(utc(2026,11,1,6,10),140),at(utc(2026,11,1,6,11),70),
    ]);
    expect(f.spikeCount,2);
    expect(ints(f,'hourlyEventCounts')[1],2);
    expect(ints(f,'hourlyCoverageMinutes')[1],3);
    expect(f.coverageMinutes,3);
  });

  test('Lord Howe half-hour spring shift counts an actual existing wall-hour two', () {
    final d=zone('2026-10-04','Australia/Lord_Howe');
    expect((d.endMs-d.startMs)~/60000,1410);
    final c=capture(d,[
      at(utc(2026,10,3,15,20),110),at(utc(2026,10,3,15,21),70),
      at(utc(2026,10,3,15,31),120),at(utc(2026,10,3,15,32),70),
    ]);
    expect(ints(c,'hourlyEventCounts')[1],1);
    expect(ints(c,'hourlyEventCounts')[2],1);
    expect(ints(c,'hourlyCoverageMinutes')[2],1);
  });

  test('Santiago midnight gap starts at first real hour, not preceding local date', () {
    final d=zone('2026-09-06','America/Santiago');
    expect(d.startMs,utc(2026,9,6,4,0));
    expect(d.endMs,utc(2026,9,7,3,0));
    expect((d.endMs-d.startMs)~/60000,1380);
    expect(d.hourAt(d.startMs),1);
    expect(d.completedHourCapacity(d.endMs)[0],0);
    expect(deriveSpikeCaptureV3(day:d,evidence:clean(d),
      samples:[at(utc(2026,9,6,3,15),110),at(d.startMs,70)],
      finishedAtMs:d.endMs),isNull);
    final c=capture(d,[at(d.startMs,120),at(d.startMs+60000,70)]);
    expect(ints(c,'hourlyEventCounts')[1],1);
    expect(d.matchesDeviceLocalBounds(DateTime(2026,9,6)),isFalse);
  });

  test('Havana repeated midnight chooses first instant and both passes', () {
    final d=zone('2026-11-01','America/Havana');
    expect(d.startMs,utc(2026,11,1,4,0));
    expect(d.endMs,utc(2026,11,2,5,0));
    expect(d.completedHourCapacity(d.endMs)[0],120);
    final c=capture(d,[
      at(utc(2026,11,1,4,10),120),at(utc(2026,11,1,4,11),70),
      at(utc(2026,11,1,5,10),130),at(utc(2026,11,1,5,11),70),
    ]);
    expect(ints(c,'hourlyEventCounts')[0],2);
    expect(ints(c,'hourlyCoverageMinutes')[0],3);
  });

  test('Apia skipped date refused; adjacent actual date ends at date-line jump', () {
    expect(SpikeCaptureZoneDay.parse('2011-12-30','Pacific/Apia'),isNull);
    final before=zone('2011-12-29','Pacific/Apia');
    expect(before.startMs,utc(2011,12,29,10,0));
    expect(before.endMs,utc(2011,12,30,10,0));
    expect((before.endMs-before.startMs)~/60000,1440);
    expect(zone('2011-12-31','Pacific/Apia').startMs,before.endMs);
  });

  test('strict normalized payload validation and ack semantics', () {
    final d=zone('2026-12-20');
    final t=d.startMs+3600000;
    final c=capture(d,[at(t,136),at(t+60000,70)]).withVersion(7);
    expect(SpikeCaptureV3.fromJson({'date':d.date,'capture':{
      ...c.toWire(),'hourlyEventCounts':List.filled(24,0)}}),isNull);
    expect(SpikeCaptureV3.fromJson({'date':d.date,'capture':{
      ...c.toWire(),'observationCutoffMs':d.endMs}}),isNull);
    Map<String,Object?> receipt(String status,{int? cutoff,int? cov,int? version,int synced=1})=>{
      'synced':synced,'spikeCaptures':[{
        'date':d.date,'status':status,'storedVersion':version??c.version,
        'storedObservationCutoffMs':cutoff??c.cutoffMs,
        'storedCoverageMinutes':cov??c.coverageMinutes,
      }],
    };
    for (final status in ['accepted','replayed']) {
      expect(parseSpikeCaptureAcknowledgements(receipt(status),[c],{})![d.date]!.landed,isTrue);
    }
    expect(parseSpikeCaptureAcknowledgements(receipt('rejected_stale',
        cutoff:c.cutoffMs+60000,cov:c.coverageMinutes+1,synced:0),[c],{})![d.date]!.landed,isFalse);
    expect(parseSpikeCaptureAcknowledgements(receipt('rejected_conflict',synced:0),[c],{})![d.date]!.landed,isFalse);
    expect(parseSpikeCaptureAcknowledgements(receipt('rejected_incomparable',
      cutoff:c.cutoffMs+60000,cov:0,synced:0),[c],{})![d.date]!.landed,isFalse);
    // Composite compatibility row increments synced even when capture rejects.
    expect(parseSpikeCaptureAcknowledgements(receipt('rejected_conflict'),[c],{d.date}),isNotNull);
    for(final invalid in [
      {'synced':1},
      receipt('accepted',cov:0),
      receipt('rejected_stale',synced:0),
      receipt('rejected_incomparable',cutoff:c.cutoffMs+60000,cov:c.coverageMinutes+1,synced:0),
      receipt('accepted',synced:0),
      {'synced':1,'spikeCaptures':[]},
    ]) {
      expect(parseSpikeCaptureAcknowledgements(invalid,[c],{}),isNull);
    }
  });
}
