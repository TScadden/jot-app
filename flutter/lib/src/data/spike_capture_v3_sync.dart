import 'dart:async';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'health_connect_service.dart';
import 'health_data.dart';
import 'patterns_cache_session.dart';
import 'spike_capture_v3.dart';
import 'spike_capture_v3_outbox.dart';
import 'tabs_backend.dart';

typedef SpikeCaptureV3Post = Future<({Map<String,SpikeCaptureAck>? acks,bool capability})>
    Function(SpikeCaptureV3Batch batch,PatternsCacheEpoch epoch);

/// Proof captured immediately before ONE unbounded native day query.
/// No cache / delta / later merged series can make this proof.
class SpikeCaptureObservation {
  final SpikeCaptureZoneDay day;
  final DateTime civilDay;
  final PatternsCacheEpoch epoch;
  final int startedAtMs;
  const SpikeCaptureObservation(this.day,this.civilDay,this.epoch,this.startedAtMs);
}

/// Optional v3 sidecar. Default off in every ordinary build. Existing
/// legacy sync, permission handling, health history cadence and battery
/// sampling remain unchanged when the server has no verified capability.
class SpikeCaptureV3Sync {
  final SpikeCaptureV3Outbox outbox;
  final SpikeCaptureV3Post _post;
  final Future<String?> Function() _zoneReader;
  final DateTime Function() _clock;
  final bool enabled;
  final _flights=<PatternsCacheEpoch,Future<Set<String>>>{};

  SpikeCaptureV3Sync({
    required TabsBackend backend,
    SpikeCaptureV3Outbox? outbox,
    bool enabled=spikeCaptureV3Enabled,
  }): this.withDeps(
    outbox:outbox??SpikeCaptureV3Outbox(),
    enabled:enabled,
    post:(batch,epoch)=>backend.postVerifiedSpikeCaptures(
      captures:batch.captures,legacyDays:batch.legacyDays,
      owner:epoch.owner!,generation:epoch.generation),
  );

  SpikeCaptureV3Sync.withDeps({
    required this.outbox,required SpikeCaptureV3Post post,
    required this.enabled,Future<String?> Function()? zoneReader,
    DateTime Function()? clock,
  }): // ignore: prefer_initializing_formals
      _post=post,_zoneReader=zoneReader??_deviceZone,_clock=clock??DateTime.now;

  static Future<String?> _deviceZone() async {
    try {
      final info=await FlutterTimezone.getLocalTimezone().timeout(const Duration(seconds:1));
      return info.identifier;
    } catch (_) {
      return null;
    }
  }

  Future<PatternsCacheEpoch?> epochFor(String? owner) async {
    if(!enabled || owner==null || owner.isEmpty) return null;
    try {
      final current=await PatternsCacheSession.capture();
      return current?.owner==owner.trim().toLowerCase() ? current:null;
    } catch (_) {
      return null;
    }
  }

  Future<SpikeCaptureObservation?> begin({
    required DateTime day,required String? owner,
  }) async {
    if(!enabled) return null;
    try {
      final epoch=await epochFor(owner);
      if(epoch==null) return null;
      final zone=await _zoneReader();
      if(zone==null || await PatternsCacheSession.capture()!=epoch) return null;
      final resolved=SpikeCaptureZoneDay.forDate(day,zone);
      if(resolved==null || !resolved.matchesDeviceLocalBounds(day)) return null;
      return SpikeCaptureObservation(resolved,day,epoch,_clock().millisecondsSinceEpoch);
    } catch (_) {
      return null;
    }
  }

  Future<bool> record({
    required SpikeCaptureObservation? observation,
    required HcReadOutcome<List<HrSample>> outcome,
    required int finishedAtMs,
  }) async {
    if(!enabled || observation==null || finishedAtMs<observation.startedAtMs) return false;
    try {
      final current=await PatternsCacheSession.capture();
      if(current!=observation.epoch) return false;
      // A device zone change while reading invalidates the civil-day
      // association. DST inside that unchanged IANA location is fine.
      if(await _zoneReader()!=observation.day.tzId ||
          !observation.day.matchesDeviceLocalBounds(observation.civilDay) ||
          await PatternsCacheSession.capture()!=observation.epoch) { return false; }
      final candidate=deriveSpikeCaptureV3(
        day:observation.day,
        evidence:SpikeCaptureReadEvidence(
          totalWindows:outcome.windowsTotal,landedWindows:outcome.windowsLanded,
          missingWindows:outcome.windowsMissing,coveredThroughMs:outcome.coveredThroughMs,
          failedOrPartial:outcome.errorCode?.isNotEmpty==true ||
              outcome.partialCode?.isNotEmpty==true || outcome.budgetExhausted || outcome.windowUnanswered,
        ),
        samples:outcome.value,finishedAtMs:finishedAtMs,
      );
      if(candidate==null) return false;
      return await outbox.record(observation.epoch,candidate,nowMs:finishedAtMs);
    } catch (_) {
      return false;
    }
  }

  Future<Set<String>> verifiedDates(String? owner) async {
    final epoch=await epochFor(owner);
    return epoch==null ? <String>{}:outbox.verifiedDates(epoch);
  }

  /// Bounded batch; existing ordinary sync triggers retry after restart.
  /// Never network while holding the durable session lock. Same-session
  /// concurrent callers coalesce. Separate isolate replay is server-safe.
  Future<Set<String>> flush(String? owner) async {
    final epoch=await epochFor(owner);
    if(epoch==null) return <String>{};
    final previous=_flights[epoch];
    if(previous!=null) return previous;
    late final Future<Set<String>> run;
    run=_flush(epoch).whenComplete(() {
      if(identical(_flights[epoch],run)) _flights.remove(epoch);
    });
    _flights[epoch]=run;
    return run;
  }

  Future<Set<String>> _flush(PatternsCacheEpoch epoch) async {
    try {
      final batch=await outbox.pending(epoch,nowMs:_clock().millisecondsSinceEpoch);
      if(batch==null || await PatternsCacheSession.capture()!=epoch) return <String>{};
      final result=await _post(batch,epoch);
      if(await PatternsCacheSession.capture()!=epoch) return <String>{};
      final acks=result.acks;
      if(acks==null) {
        // An absent/unavailable capability or legacy receipt-less result
        // means no proven atomic write. Never mark verified or drop pending.
        final wait=result.capability ? const Duration(minutes:15) : const Duration(hours:1);
        await outbox.delay(epoch,_clock().add(wait).millisecondsSinceEpoch);
        return <String>{};
      }
      if(!await outbox.acknowledge(epoch,batch,acks) ||
          await PatternsCacheSession.capture()!=epoch) { return <String>{}; }
      return {for(final ack in acks.values)if(ack.landed && ack.floor.coverageMinutes>0)ack.date};
    } catch (_) {
      await outbox.delay(epoch,_clock().add(const Duration(minutes:2)).millisecondsSinceEpoch);
      return <String>{};
    }
  }
}
