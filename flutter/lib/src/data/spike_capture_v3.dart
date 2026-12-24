import 'dart:convert';

import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'health_data.dart';

/// Verified capture wire contract from jot-server PR #184,
/// docs/spike-capture-api.md v3. This type holds derived aggregates only.
const spikeCaptureV3Enabled =
    bool.fromEnvironment('TABS_SPIKE_CAPTURE_V3', defaultValue: false);

const _minuteMs = 60000;
const _maxSafeInt = 9007199254740991;

String _date(int year, int month, int day) =>
    '${year.toString().padLeft(4,'0')}-${month.toString().padLeft(2,'0')}-${day.toString().padLeft(2,'0')}';

/// Exact IANA day bounds and wall-clock bins. Device-local query bounds
/// must agree with these before any capture can be derived. No fixed-offset
/// guess is made when the actual IANA zone cannot be identified.
class SpikeCaptureZoneDay {
  final String date;
  final String tzId;
  final tz.Location location;
  final int startMs;
  final int endMs;
  final int offsetMinutes;
  static bool _zonesReady = false;

  const SpikeCaptureZoneDay._(this.date, this.tzId, this.location,
      this.startMs, this.endMs, this.offsetMinutes);

  static SpikeCaptureZoneDay? forDate(DateTime civilDay, String zoneId) {
    if (zoneId.isEmpty || zoneId.length > 80 ||
        zoneId.runes.any((c) => c <= 31)) { return null; }
    try {
      if (!_zonesReady) {
        tzdata.initializeTimeZones();
        _zonesReady = true;
      }
      final loc = tz.getLocation(zoneId);
      final label=_date(civilDay.year,civilDay.month,civilDay.day);
      bool belongs(int ms) {
        final local=tz.TZDateTime.fromMillisecondsSinceEpoch(loc,ms);
        return local.year==civilDay.year && local.month==civilDay.month &&
            local.day==civilDay.day;
      }
      var startMs=tz.TZDateTime(loc,civilDay.year,civilDay.month,civilDay.day)
          .millisecondsSinceEpoch;
      var endMs=tz.TZDateTime(loc,civilDay.year,civilDay.month,civilDay.day+1)
          .millisecondsSinceEpoch;
      // The timezone constructor can resolve a missing local midnight to
      // the previous date or a repeated midnight to the second occurrence.
      // Verify both sides of both boundaries, not just their hour fields.
      // Normal dates take the fast path. Resolve exceptional dates using
      // actual minute instants; UTC search includes every supported offset.
      if(startMs%_minuteMs!=0 || endMs%_minuteMs!=0 ||
          endMs<=startMs || !belongs(startMs) ||
          belongs(startMs-_minuteMs) || !belongs(endMs-_minuteMs) ||
          belongs(endMs)) {
        final nominal=DateTime.utc(civilDay.year,civilDay.month,civilDay.day)
            .millisecondsSinceEpoch;
        int? first,last;
        for(var ms=nominal-15*60*_minuteMs;
            ms<=nominal+40*60*_minuteMs;ms+=_minuteMs) {
          if(belongs(ms)) {
            // A discontiguous civil date cannot be represented as a single
            // clean native day range. Refuse instead of inventing coverage.
            if(last!=null) return null;
            first??=ms;
          } else if(first!=null && last==null) {
            last=ms;
          }
        }
        if(first==null || last==null) return null; // fully skipped civil date
        startMs=first;
        endMs=last;
      }
      final offset=tz.TZDateTime.fromMillisecondsSinceEpoch(loc,startMs)
          .timeZoneOffset.inMinutes;
      if (offset < -720 || offset > 840 ||
          endMs-startMs > 1500*_minuteMs) { return null; }
      return SpikeCaptureZoneDay._(label,zoneId,loc,startMs,endMs,offset);
    } catch (_) {
      return null;
    }
  }

  static SpikeCaptureZoneDay? parse(String date, String zone) {
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(date);
    if (match == null) return null;
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    if (year < 2000 || year > 2100) return null;
    final civil = DateTime.utc(year,month,day);
    if (_date(civil.year,civil.month,civil.day) != date) return null;
    return forDate(civil,zone);
  }

  int hourAt(int ms) => tz.TZDateTime.fromMillisecondsSinceEpoch(location,ms).hour;

  bool matchesDeviceLocalBounds(DateTime day) =>
      DateTime(day.year,day.month,day.day).millisecondsSinceEpoch == startMs &&
      DateTime(day.year,day.month,day.day+1).millisecondsSinceEpoch == endMs;

  List<int> completedHourCapacity(int cutoff) {
    final bins = List<int>.filled(24,0);
    for (var t = startMs; t + _minuteMs <= cutoff; t += _minuteMs) {
      bins[hourAt(t)]++;
    }
    return bins;
  }
}

/// Proof from ONE full-day chunked read. No delta-merged cache, sample
/// subset, top-event summary, or successful elapsed window can substitute.
class SpikeCaptureReadEvidence {
  final int? totalWindows;
  final int? landedWindows;
  final int? missingWindows;
  final int? coveredThroughMs;
  final bool failedOrPartial;
  const SpikeCaptureReadEvidence({
    required this.totalWindows,required this.landedWindows,
    required this.missingWindows,required this.coveredThroughMs,
    required this.failedOrPartial,
  });
  bool fullClean(SpikeCaptureZoneDay day) => !failedOrPartial &&
      totalWindows != null && totalWindows! > 0 &&
      landedWindows == totalWindows && missingWindows == 0 &&
      coveredThroughMs == day.endMs;
}

class SpikeCaptureV3 {
  final String date;
  final Map<String,Object?> _fields;
  const SpikeCaptureV3._(this.date,this._fields);

  int get version => _fields['version'] as int;
  int get spikeCount => _fields['spikeCount'] as int;
  int get cutoffMs => _fields['observationCutoffMs'] as int;
  int get coverageMinutes => _fields['coverageMinutes'] as int;
  String get zoneId => _fields['tzId'] as String;
  Map<String,Object?> toWire() => Map<String,Object?>.unmodifiable(_fields);
  Map<String,Object?> toJson() => {'date':date,'capture':toWire()};
  SpikeCaptureV3 withVersion(int version) =>
      SpikeCaptureV3._(date,{..._fields,'version':version});

  bool observesAtLeast(int cutoff,int coverage) =>
      cutoffMs >= cutoff && coverageMinutes >= coverage;
  bool sameObservation(SpikeCaptureV3 other) {
    if (date != other.date) return false;
    Map<String,Object?> withoutVersion(Map<String,Object?> m) =>
        {...m}..remove('version');
    return jsonEncode(withoutVersion(_fields)) ==
        jsonEncode(withoutVersion(other._fields));
  }

  /// Compatibility for a day whose server floor is not known. Include
  /// only actual same-query aggregate fields. An old server can safely
  /// accept these known fields, but its receipt-less response never
  /// proves an atomic capture. No raw samples or high timestamps.
  Map<String,Object?> legacyCompatibleRow() => {
    'date':date,
    'spikeCount':spikeCount,
    'maxHrBpm':_fields['dailyPeakBpm'],
    'maxHrAtMs':_fields['dailyPeakAtMs'],
    if (_fields['minutesOver100'] != null) 'minutesOver100':_fields['minutesOver100'],
    if (_fields['minutesOver120'] != null) 'minutesOver120':_fields['minutesOver120'],
    'spikeEvents':_fields['topEvents'],
    'spikeCapture':toWire(),
  };

  Map<String,Object?> captureOnlyRow() => {'date':date,'spikeCapture':toWire()};

  /// Parse/validate persisted aggregates before using them as network
  /// payloads. Only this explicitly enumerated v3 shape is admitted.
  static SpikeCaptureV3? fromJson(Object? raw) {
    if (raw is! Map || raw['date'] is! String || raw['capture'] is! Map) return null;
    return _validate(raw['date'] as String, raw['capture'] as Map);
  }
  static SpikeCaptureV3? _validate(String date, Map raw) {
    final vid=raw['version'], count=raw['spikeCount'], cutoff=raw['observationCutoffMs'];
    final cov=raw['coverageMinutes'], zone=raw['tzId'], offset=raw['tzOffsetMinutes'];
    if (vid is! int || vid < 1 || vid > _maxSafeInt ||
        count is! int || count < 0 || count > 1000 ||
        cutoff is! int || cov is! int || cov <= 0 ||
        zone is! String || offset is! int) { return null; }
    final day=SpikeCaptureZoneDay.parse(date,zone);
    if (day==null || offset!=day.offsetMinutes ||
        cutoff < day.startMs || cutoff >= day.endMs ||
        cov > (cutoff-day.startMs)~/_minuteMs) { return null; }
    List<int>? bins(Object? v) => v is List && v.length == 24 &&
        v.every((e)=>e is int && e>=0)
        ? List<int>.unmodifiable(v.cast<int>()) : null;
    final hourly=bins(raw['hourlyEventCounts']);
    if (hourly==null || hourly.fold<int>(0,(a,b)=>a+b)!=count) return null;
    final capacity=day.completedHourCapacity(cutoff);
    final fullCapacity=day.completedHourCapacity(day.endMs);
    for (var h=0;h<24;h++) {
      if (hourly[h]>0 && fullCapacity[h]==0) return null;
    }
    final hcov=raw['hourlyCoverageMinutes']==null ? null : bins(raw['hourlyCoverageMinutes']);
    if (raw['hourlyCoverageMinutes']!=null && hcov==null) return null;
    if (hcov!=null) {
      if (hcov.fold<int>(0,(a,b)=>a+b)!=cov) return null;
      for(var h=0;h<24;h++) {
        if (hcov[h]>capacity[h] || (hourly[h]>0 && hcov[h]==0)) return null;
      }
    }
    final peak=raw['peakBpm'],peakAt=raw['peakAtMs'];
    final dailyPeak=raw['dailyPeakBpm'],dailyAt=raw['dailyPeakAtMs'];
    bool inDay(Object? t)=>t is int && t>=day.startMs && t<=cutoff;
    if (dailyPeak is! int || dailyPeak<30 || dailyPeak>250 || !inDay(dailyAt)) return null;
    if (count==0) {
      if (peak!=null || peakAt!=null || dailyPeak>=100) return null;
    } else if (peak is! int || peak<100 || peak>250 || !inDay(peakAt) ||
        peak!=dailyPeak || peakAt!=dailyAt) { return null; }
    final over100=raw['minutesOver100'],over120=raw['minutesOver120'];
    bool goodMinutes(Object? n)=>n==null || (n is int && n>=0 && n<=cov);
    if (!goodMinutes(over100) || !goodMinutes(over120) ||
        (over100 is int && over120 is int && over120>over100)) { return null; }
    final top=raw['topEvents'];
    if (top is! List || top.length!=(count<5?count:5)) return null;
    final events=<Map<String,int>>[];
    for(final e in top) {
      if(e is! Map) return null;
      final t=e['start_ms'], p=e['peak_bpm'], d=e['duration_minutes'];
      if(t is! int || !inDay(t) || p is! int || p<100 || p>dailyPeak ||
          d is! int || d<1 || d>1440) { return null; }
      events.add(Map.unmodifiable({'start_ms':t,'peak_bpm':p,'duration_minutes':d}));
    }
    if (count>0 && events.first['peak_bpm']!=dailyPeak) return null;
    for(var i=1;i<events.length;i++) {
      final prev=events[i-1], cur=events[i];
      if(cur['peak_bpm']!>prev['peak_bpm']! ||
          (cur['peak_bpm']==prev['peak_bpm'] && cur['start_ms']!<=prev['start_ms']!)) { return null; }
    }
    return SpikeCaptureV3._(date,Map.unmodifiable({
      'version':vid,'spikeCount':count,'peakBpm':peak,'peakAtMs':peakAt,
      'dailyPeakBpm':dailyPeak,'dailyPeakAtMs':dailyAt,
      'minutesOver100':over100,'minutesOver120':over120,
      'topEvents':List.unmodifiable(events),'observationCutoffMs':cutoff,
      'coverageMinutes':cov,'hourlyEventCounts':hourly,
      'hourlyCoverageMinutes':hcov,'tzOffsetMinutes':offset,'tzId':zone,
    }));
  }
}

/// Build from the exact observed samples of a clean, full-day query.
/// Coverage is distinct completed minute slots actually containing a
/// valid reading. This is observed-minute evidence, NOT continuous wear
/// or elapsed query time. Last actual sample sets cutoff. Empty/too-thin
/// reads never become a verified zero; genuine zero has observations.
/// The current unfinished minute does not contribute to coverage.
SpikeCaptureV3? deriveSpikeCaptureV3({
  required SpikeCaptureZoneDay day,
  required SpikeCaptureReadEvidence evidence,
  required List<HrSample> samples,
  required int finishedAtMs,
}) {
  if (!evidence.fullClean(day) || finishedAtMs < day.startMs) return null;
  final usable=samples.where((s)=>s.bpm>0).toList()
    ..sort((a,b)=>a.timeMs.compareTo(b.timeMs));
  if (usable.isEmpty || usable.any((s)=>s.timeMs<day.startMs ||
      s.timeMs>=day.endMs || s.timeMs>finishedAtMs || s.bpm>250)) { return null; }
  final cutoff=usable.last.timeMs;
  final minutes = <int>{};
  for(final sample in usable) {
    final bin=sample.timeMs~/_minuteMs*_minuteMs;
    if(bin>=day.startMs && bin+_minuteMs<=cutoff) minutes.add(bin);
  }
  if(minutes.isEmpty) return null;
  final summary=computeDailyHrSpikeSummary(usable)!;
  if(summary.spikeCount>1000 || summary.maxBpm<30 || summary.maxBpm>250) return null;
  final hourly=List<int>.filled(24,0);
  for(final start in summary.allEventStarts) {
    hourly[day.hourAt(start)]++;
  }
  final hourlyCoverage=List<int>.filled(24,0);
  for(final minute in minutes) {
    hourlyCoverage[day.hourAt(minute)]++;
  }
  final hasHourlyCoverage=List.generate(24,(h)=>h)
      .every((h)=>hourly[h]==0 || hourlyCoverage[h]>0);
  // Existing threshold-duration summary is time weighted. Do not use
  // that estimate where a high reading is followed by a gap over one
  // minute or has no next observation, or estimated duration exceeds
  // our actual observed-minute evidence.
  var minutesSupported=true;
  for(var i=0;i<usable.length;i++) {
    if(usable[i].bpm>100 && (i+1==usable.length ||
        usable[i+1].timeMs-usable[i].timeMs>_minuteMs)) {
      minutesSupported=false;
      break;
    }
  }
  minutesSupported=minutesSupported &&
      summary.minutesOver100<=minutes.length && summary.minutesOver120<=minutes.length;
  final fields=<String,Object?>{
    'version':1,'spikeCount':summary.spikeCount,
    'peakBpm':summary.spikeCount==0?null:summary.maxBpm,
    'peakAtMs':summary.spikeCount==0?null:summary.maxAtMs,
    'dailyPeakBpm':summary.maxBpm,'dailyPeakAtMs':summary.maxAtMs,
    'minutesOver100':minutesSupported?summary.minutesOver100:null,
    'minutesOver120':minutesSupported?summary.minutesOver120:null,
    'topEvents':[
      for(final e in summary.spikeEvents)
        {'start_ms':e.startMs,'peak_bpm':e.peakBpm,'duration_minutes':e.durationMinutes},
    ],
    'observationCutoffMs':cutoff,'coverageMinutes':minutes.length,
    'hourlyEventCounts':hourly,
    'hourlyCoverageMinutes':hasHourlyCoverage?hourlyCoverage:null,
    'tzOffsetMinutes':day.offsetMinutes,'tzId':day.tzId,
  };
  return SpikeCaptureV3._validate(day.date,fields);
}

enum SpikeCaptureAckStatus {
  accepted, replayed, rejectedStale, rejectedConflict, rejectedIncomparable,
}

class SpikeCaptureFloor {
  final int version;
  final int cutoffMs;
  final int coverageMinutes;
  const SpikeCaptureFloor(this.version,this.cutoffMs,this.coverageMinutes);
  Map<String,int> toJson()=>{'version':version,'cutoffMs':cutoffMs,'coverageMinutes':coverageMinutes};
  static SpikeCaptureFloor? fromJson(Object? raw) {
    if(raw is! Map) return null;
    final v=raw['version'],c=raw['cutoffMs'],m=raw['coverageMinutes'];
    if(v is! int || v<1 || v>_maxSafeInt ||
        c is! int || c<946684800000 || c>4102444800000 ||
        m is! int || m<0 || m>1500) { return null; }
    return SpikeCaptureFloor(v,c,m);
  }
  bool dominates(SpikeCaptureFloor other) => cutoffMs>=other.cutoffMs &&
      coverageMinutes>=other.coverageMinutes &&
      (cutoffMs>other.cutoffMs || coverageMinutes>other.coverageMinutes ||
          version>other.version);
  bool same(SpikeCaptureFloor other)=>version==other.version &&
      cutoffMs==other.cutoffMs && coverageMinutes==other.coverageMinutes;
}

class SpikeCaptureAck {
  final String date;
  final SpikeCaptureAckStatus status;
  final SpikeCaptureFloor floor;
  const SpikeCaptureAck(this.date,this.status,this.floor);
  bool get landed=>status==SpikeCaptureAckStatus.accepted ||
      status==SpikeCaptureAckStatus.replayed;
}

/// The server reports a receipt per day, even when rejected and synced=0.
/// Never interpret generic 200/synced as verified atomic acceptance.
Map<String,SpikeCaptureAck>? parseSpikeCaptureAcknowledgements(
    Object? raw, List<SpikeCaptureV3> sent, Set<String> legacyDays) {
  if(raw is! Map || raw['spikeCaptures'] is! List ||
      raw['synced'] is! int || sent.isEmpty) { return null; }
  final expected={for(final capture in sent) capture.date:capture};
  if(expected.length!=sent.length || !expected.keys.toSet().containsAll(legacyDays)) return null;
  final receipts=raw['spikeCaptures'] as List;
  if(receipts.length!=expected.length) return null;
  final acks=<String,SpikeCaptureAck>{};
  var synced=0;
  for(final rec in receipts) {
    if(rec is! Map || rec['date'] is! String) return null;
    final date=rec['date'] as String;
    final capture=expected[date];
    if(capture==null || acks.containsKey(date)) return null;
    final status=switch(rec['status']) {
      'accepted'=>SpikeCaptureAckStatus.accepted,
      'replayed'=>SpikeCaptureAckStatus.replayed,
      'rejected_stale'=>SpikeCaptureAckStatus.rejectedStale,
      'rejected_conflict'=>SpikeCaptureAckStatus.rejectedConflict,
      'rejected_incomparable'=>SpikeCaptureAckStatus.rejectedIncomparable,
      _=>null,
    };
    final stored=SpikeCaptureFloor.fromJson({
      'version':rec['storedVersion'],'cutoffMs':rec['storedObservationCutoffMs'],
      'coverageMinutes':rec['storedCoverageMinutes'],
    });
    if(status==null || stored==null) return null;
    final submitted=SpikeCaptureFloor(capture.version,capture.cutoffMs,capture.coverageMinutes);
    final valid=switch(status) {
      SpikeCaptureAckStatus.accepted || SpikeCaptureAckStatus.replayed=>stored.same(submitted),
      SpikeCaptureAckStatus.rejectedConflict=>stored.same(submitted),
      SpikeCaptureAckStatus.rejectedStale=>stored.dominates(submitted),
      SpikeCaptureAckStatus.rejectedIncomparable=>
        (stored.cutoffMs>submitted.cutoffMs && stored.coverageMinutes<submitted.coverageMinutes) ||
        (stored.cutoffMs<submitted.cutoffMs && stored.coverageMinutes>submitted.coverageMinutes),
    };
    if(!valid) return null;
    final ack=SpikeCaptureAck(date,status,stored);
    acks[date]=ack;
    if(legacyDays.contains(date) || ack.landed) synced++;
  }
  return raw['synced']==synced ? Map.unmodifiable(acks) : null;
}
