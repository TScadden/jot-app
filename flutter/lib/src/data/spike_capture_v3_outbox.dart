import 'dart:convert';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'patterns_cache_session.dart';
import 'spike_capture_v3.dart';

String _fingerprint(SpikeCaptureV3 capture) {
  final fields={...capture.toWire()}..remove('version');
  return sha256.convert(utf8.encode(jsonEncode({'date':capture.date,'capture':fields}))).toString();
}

class _Entry {
  final SpikeCaptureFloor? floor;
  final SpikeCaptureV3? pending;
  final String? acceptedHash;
  const _Entry({this.floor,this.pending,this.acceptedHash});
  Map<String,Object?> toJson()=>{'floor':floor?.toJson(),'pending':pending?.toJson(),'acceptedHash':acceptedHash};
  static _Entry? fromJson(String date,Object? raw) {
    if(raw is! Map || !RegExp(r'^\d{4}-\d{2}-\d{2}raw['floor']==null ? null : SpikeCaptureFloor.fromJson(raw['floor']);
    final p=raw['pending']==null ? null : SpikeCaptureV3.fromJson(raw['pending']);
    final h=raw['acceptedHash'];
    if((raw['floor']!=null && f==null) || (raw['pending']!=null && p==null) ||
        (p!=null && p.date!=date) || (h!=null && (h is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(h))) ||
        (h!=null && f==null) || (f==null && p==null)) return null;
    return _Entry(floor:f,pending:p,acceptedHash:h as String?);
  }
}
class _State {
  final Map<String,_Entry> entries;
  int retryAfterMs;
  _State(this.entries,{this.retryAfterMs=0});
}

class SpikeCaptureV3Batch {
  final List<SpikeCaptureV3> captures;
  final Set<String> legacyDays;
  const SpikeCaptureV3Batch(this.captures,this.legacyDays);
  List<Map<String,Object?>> get wireRows=>[
    for(final capture in captures)
      if(legacyDays.contains(capture.date)) capture.legacyCompatibleRow()
      else capture.captureOnlyRow(),
  ];
}

/// Durable per-owner/per-auth-generation aggregate outbox. Atomic storage
/// transactions use the existing session commit lock; no network call holds
/// that lock. No raw samples are persisted. Separate engines may send a
/// duplicate already-persisted version; server replay is idempotent and a
/// late receipt cannot erase a newer pending observation.
class SpikeCaptureV3Outbox {
  static const storageKey='tabs_spike_capture_v3_outbox';
  static const _maxEntries=400;
  static const _maxBatch=10;
  final FlutterSecureStorage _storage;
  SpikeCaptureV3Outbox({FlutterSecureStorage? storage}):
      _storage=storage ?? const FlutterSecureStorage();

  Future<_State?> _read(PatternsCacheEpoch epoch) async {
    final raw=await _storage.read(key:storageKey);
    if(raw==null) return _State({});
    final map=jsonDecode(raw);
    if(map is! Map || map['version']!=1) return null;
    // A new auth generation, even same account, never replays old pending
    // data. Actual server dominance still protects earlier verified captures.
    if(map['owner']!=epoch.owner || map['generation']!=epoch.generation) return _State({});
    final days=map['days'];
    final retry=map['retryAfterMs'];
    if(days is! Map || days.length>_maxEntries || retry is! int || retry<0) return null;
    final entries=<String,_Entry>{};
    for(final item in days.entries) {
      if(item.key is! String) return null;
      final date=item.key as String;
      final entry=_Entry.fromJson(date,item.value);
      if(entry==null) return null;
      entries[date]=entry;
    }
    return _State(entries,retryAfterMs:retry);
  }

  Future<void> _write(PatternsCacheEpoch epoch,_State state) async {
    await _storage.write(key:storageKey,value:jsonEncode({
      'version':1,'owner':epoch.owner,'generation':epoch.generation,
      'retryAfterMs':state.retryAfterMs,
      'days':{for(final item in state.entries.entries)item.key:item.value.toJson()},
    }));
  }

  /// Persist only newly examined evidence. No version bump on an identical
  /// retry, no replacement if cutoff or observed coverage would decrease,
  /// no guess at rejected capture contents.
  Future<bool> record(PatternsCacheEpoch epoch,SpikeCaptureV3 candidate,
      {required int nowMs}) async {
    if(epoch.owner==null) return false;
    var recorded=false;
    try {
      final current=await PatternsCacheSession.runIfCurrent(epoch,() async {
        final state=await _read(epoch);
        if(state==null) return;
        final entry=state.entries[candidate.date];
        final floor=entry?.floor,pending=entry?.pending;
        if(floor!=null && !candidate.observesAtLeast(floor.cutoffMs,floor.coverageMinutes)) return;
        if(pending!=null && !candidate.observesAtLeast(pending.cutoffMs,pending.coverageMinutes)) return;
        if(pending!=null && candidate.sameObservation(pending)) {
          recorded=true; return;
        }
        if(pending==null && entry?.acceptedHash==_fingerprint(candidate)) {
          recorded=true; return;
        }
        if(entry==null && state.entries.length>=_maxEntries) {
          // The oldest acknowledged, nonpending floor may be evicted.
          // Server-side atomic dominance remains authoritative for it.
          // Never evict queued evidence merely to add a newer day.
          final removable=state.entries.keys.where((d)=>state.entries[d]!.pending==null).toList()..sort();
          if(removable.isEmpty) return;
          state.entries.remove(removable.first);
        }
        final version=math.max(nowMs,math.max(pending?.version??0,floor?.version??0)+1);
        if(version<1 || version>9007199254740991) return;
        state.entries[candidate.date]=_Entry(floor:floor,
          pending:candidate.withVersion(version),acceptedHash:entry?.acceptedHash);
        await _write(epoch,state);
        recorded=true;
      });
      return current && recorded;
    } catch (_) {
      return false;
    }
  }

  /// Snapshot the saved batch, newest day first, with bounded size and
  /// persisted retry backoff. A day with no floor carries the same clean
  /// legacy aggregate row, avoiding all-null insert on server rollback.
  Future<SpikeCaptureV3Batch?> pending(PatternsCacheEpoch epoch,{required int nowMs}) async {
    try {
      return await PatternsCacheSession.read((current) async {
        if(current!=epoch || current.owner==null) return null;
        final state=await _read(epoch);
        if(state==null || state.retryAfterMs>nowMs) return null;
        final keys=state.entries.keys.where((d)=>state.entries[d]!.pending!=null).toList()
          ..sort((a,b)=>b.compareTo(a));
        final selected=keys.take(_maxBatch).toList();
        if(selected.isEmpty) return null;
        return SpikeCaptureV3Batch(
          List.unmodifiable([for(final date in selected)state.entries[date]!.pending!]),
          Set.unmodifiable({for(final date in selected)
            if(state.entries[date]!.floor==null)date}),
        );
      });
    } catch (_) {
      return null;
    }
  }

  Future<void> delay(PatternsCacheEpoch epoch,int retryAfterMs) async {
    try {
      await PatternsCacheSession.runIfCurrent(epoch,() async {
        final state=await _read(epoch);
        if(state==null) return;
        state.retryAfterMs=math.max(state.retryAfterMs,retryAfterMs);
        await _write(epoch,state);
      });
    } catch (_) {}
  }

  /// Return verified, observed server dates only. A rejected capture can
  /// prove an existing stored floor, but zero coverage never proves a zero.
  Future<Set<String>> verifiedDates(PatternsCacheEpoch epoch) async {
    try {
      return await PatternsCacheSession.read((current) async {
        if(current!=epoch) return <String>{};
        final state=await _read(epoch);
        if(state==null) return <String>{};
        return {for(final item in state.entries.entries)
          if((item.value.floor?.coverageMinutes??0)>0)item.key};
      }) ?? <String>{};
    } catch (_) {
      return <String>{};
    }
  }

  /// Per-day receipt from exactly the sent capture. A newer observation
  /// raced with this POST: retain it only if it genuinely dominates the
  /// newly learned floor. A loser is removed and must re-derive, never
  /// blindly resubmit a rejected payload with a guessed higher version.
  Future<bool> acknowledge(PatternsCacheEpoch epoch,SpikeCaptureV3Batch batch,
      Map<String,SpikeCaptureAck> acks) async {
    try {
      var persisted=false;
      final current=await PatternsCacheSession.runIfCurrent(epoch,() async {
        final state=await _read(epoch);
        if(state==null) return;
        for(final sent in batch.captures) {
          final ack=acks[sent.date],entry=state.entries[sent.date];
          if(ack==null || entry==null) continue;
          final oldFloor=entry.floor;
          final floor=ack.floor;
          if(oldFloor!=null && !floor.same(oldFloor) && !floor.dominates(oldFloor)) continue;
          var pending=entry.pending;
          final sentIsPending=pending!=null && pending.version==sent.version && pending.sameObservation(sent);
          if(sentIsPending || (pending!=null &&
              (!pending.observesAtLeast(floor.cutoffMs,floor.coverageMinutes) ||
                  (pending.cutoffMs==floor.cutoffMs &&
                      pending.coverageMinutes==floor.coverageMinutes &&
                      pending.version<=floor.version)))) {
            pending=null;
          }
          final hash=ack.landed ? _fingerprint(sent) :
              (oldFloor!=null && floor.same(oldFloor) ? entry.acceptedHash:null);
          state.entries[sent.date]=_Entry(floor:floor,pending:pending,acceptedHash:hash);
        }
        // Do not clear concurrent failure's newer backoff here.
        await _write(epoch,state);
        persisted=true;
      });
      return current && persisted;
    } catch (_) {
      return false;
    }
  }
}

/// Legacy spike fields must not rewrite a day already known to have an
/// observed atomic server floor. Other daily metrics stay exactly as before.
List<Map<String,dynamic>> stripAcknowledgedLegacySpikes(
    List<Map<String,dynamic>> rows,Set<String> verifiedDates) {
  if(verifiedDates.isEmpty) return rows;
  const fields={'spikeCount','maxHrBpm','maxHrAtMs','maxHrAt','minutesOver100',
    'minutesOver120','spikeEvents','spikeHighMs'};
  final result=<Map<String,dynamic>>[];
  for(final row in rows) {
    if(!verifiedDates.contains(row['date'])) {
      result.add(row);
      continue;
    }
    final next={...row}..removeWhere((key,value)=>fields.contains(key));
    // Avoid all-null input-only rows on legacy servers.
    if(next.entries.any((entry)=>entry.key!='date' && entry.value!=null)) result.add(next);
  }
  return result;
}
).hasMatch(date)) return null;
    final f=raw['floor']==null ? null : SpikeCaptureFloor.fromJson(raw['floor']);
    final p=raw['pending']==null ? null : SpikeCaptureV3.fromJson(raw['pending']);
    final h=raw['acceptedHash'];
    if((raw['floor']!=null && f==null) || (raw['pending']!=null && p==null) ||
        (p!=null && p.date!=date) || (h!=null && (h is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(h))) ||
        (h!=null && f==null) || (f==null && p==null)) return null;
    return _Entry(floor:f,pending:p,acceptedHash:h as String?);
  }
}
class _State {
  final Map<String,_Entry> entries;
  int retryAfterMs;
  _State(this.entries,{this.retryAfterMs=0});
}

class SpikeCaptureV3Batch {
  final List<SpikeCaptureV3> captures;
  final Set<String> legacyDays;
  const SpikeCaptureV3Batch(this.captures,this.legacyDays);
  List<Map<String,Object?>> get wireRows=>[
    for(final capture in captures)
      if(legacyDays.contains(capture.date)) capture.legacyCompatibleRow()
      else capture.captureOnlyRow(),
  ];
}

/// Durable per-owner/per-auth-generation aggregate outbox. Atomic storage
/// transactions use the existing session commit lock; no network call holds
/// that lock. No raw samples are persisted. Separate engines may send a
/// duplicate already-persisted version; server replay is idempotent and a
/// late receipt cannot erase a newer pending observation.
class SpikeCaptureV3Outbox {
  static const storageKey='tabs_spike_capture_v3_outbox';
  static const _maxEntries=400;
  static const _maxBatch=10;
  final FlutterSecureStorage _storage;
  SpikeCaptureV3Outbox({FlutterSecureStorage? storage}):
      _storage=storage ?? const FlutterSecureStorage();

  Future<_State?> _read(PatternsCacheEpoch epoch) async {
    final raw=await _storage.read(key:storageKey);
    if(raw==null) return _State({});
    final map=jsonDecode(raw);
    if(map is! Map || map['version']!=1) return null;
    // A new auth generation, even same account, never replays old pending
    // data. Actual server dominance still protects earlier verified captures.
    if(map['owner']!=epoch.owner || map['generation']!=epoch.generation) return _State({});
    final days=map['days'];
    final retry=map['retryAfterMs'];
    if(days is! Map || days.length>_maxEntries || retry is! int || retry<0) return null;
    final entries=<String,_Entry>{};
    for(final item in days.entries) {
      if(item.key is! String) return null;
      final date=item.key as String;
      final entry=_Entry.fromJson(date,item.value);
      if(entry==null) return null;
      entries[date]=entry;
    }
    return _State(entries,retryAfterMs:retry);
  }

  Future<void> _write(PatternsCacheEpoch epoch,_State state) async {
    await _storage.write(key:storageKey,value:jsonEncode({
      'version':1,'owner':epoch.owner,'generation':epoch.generation,
      'retryAfterMs':state.retryAfterMs,
      'days':{for(final item in state.entries.entries)item.key:item.value.toJson()},
    }));
  }

  /// Persist only newly examined evidence. No version bump on an identical
  /// retry, no replacement if cutoff or observed coverage would decrease,
  /// no guess at rejected capture contents.
  Future<bool> record(PatternsCacheEpoch epoch,SpikeCaptureV3 candidate,
      {required int nowMs}) async {
    if(epoch.owner==null) return false;
    var recorded=false;
    try {
      final current=await PatternsCacheSession.runIfCurrent(epoch,() async {
        final state=await _read(epoch);
        if(state==null) return;
        final entry=state.entries[candidate.date];
        final floor=entry?.floor,pending=entry?.pending;
        if(floor!=null && !candidate.observesAtLeast(floor.cutoffMs,floor.coverageMinutes)) return;
        if(pending!=null && !candidate.observesAtLeast(pending.cutoffMs,pending.coverageMinutes)) return;
        if(pending!=null && candidate.sameObservation(pending)) {
          recorded=true; return;
        }
        if(pending==null && entry?.acceptedHash==_fingerprint(candidate)) {
          recorded=true; return;
        }
        if(entry==null && state.entries.length>=_maxEntries) {
          // The oldest acknowledged, nonpending floor may be evicted.
          // Server-side atomic dominance remains authoritative for it.
          // Never evict queued evidence merely to add a newer day.
          final removable=state.entries.keys.where((d)=>state.entries[d]!.pending==null).toList()..sort();
          if(removable.isEmpty) return;
          state.entries.remove(removable.first);
        }
        final version=math.max(nowMs,math.max(pending?.version??0,floor?.version??0)+1);
        if(version<1 || version>9007199254740991) return;
        state.entries[candidate.date]=_Entry(floor:floor,
          pending:candidate.withVersion(version),acceptedHash:entry?.acceptedHash);
        await _write(epoch,state);
        recorded=true;
      });
      return current && recorded;
    } catch (_) {
      return false;
    }
  }

  /// Snapshot the saved batch, newest day first, with bounded size and
  /// persisted retry backoff. A day with no floor carries the same clean
  /// legacy aggregate row, avoiding all-null insert on server rollback.
  Future<SpikeCaptureV3Batch?> pending(PatternsCacheEpoch epoch,{required int nowMs}) async {
    try {
      return await PatternsCacheSession.read((current) async {
        if(current!=epoch || current.owner==null) return null;
        final state=await _read(epoch);
        if(state==null || state.retryAfterMs>nowMs) return null;
        final keys=state.entries.keys.where((d)=>state.entries[d]!.pending!=null).toList()
          ..sort((a,b)=>b.compareTo(a));
        final selected=keys.take(_maxBatch).toList();
        if(selected.isEmpty) return null;
        return SpikeCaptureV3Batch(
          List.unmodifiable([for(final date in selected)state.entries[date]!.pending!]),
          Set.unmodifiable({for(final date in selected)
            if(state.entries[date]!.floor==null)date}),
        );
      });
    } catch (_) {
      return null;
    }
  }

  Future<void> delay(PatternsCacheEpoch epoch,int retryAfterMs) async {
    try {
      await PatternsCacheSession.runIfCurrent(epoch,() async {
        final state=await _read(epoch);
        if(state==null) return;
        state.retryAfterMs=math.max(state.retryAfterMs,retryAfterMs);
        await _write(epoch,state);
      });
    } catch (_) {}
  }

  /// Return verified, observed server dates only. A rejected capture can
  /// prove an existing stored floor, but zero coverage never proves a zero.
  Future<Set<String>> verifiedDates(PatternsCacheEpoch epoch) async {
    try {
      return await PatternsCacheSession.read((current) async {
        if(current!=epoch) return <String>{};
        final state=await _read(epoch);
        if(state==null) return <String>{};
        return {for(final item in state.entries.entries)
          if((item.value.floor?.coverageMinutes??0)>0)item.key};
      }) ?? <String>{};
    } catch (_) {
      return <String>{};
    }
  }

  /// Per-day receipt from exactly the sent capture. A newer observation
  /// raced with this POST: retain it only if it genuinely dominates the
  /// newly learned floor. A loser is removed and must re-derive, never
  /// blindly resubmit a rejected payload with a guessed higher version.
  Future<bool> acknowledge(PatternsCacheEpoch epoch,SpikeCaptureV3Batch batch,
      Map<String,SpikeCaptureAck> acks) async {
    try {
      var persisted=false;
      final current=await PatternsCacheSession.runIfCurrent(epoch,() async {
        final state=await _read(epoch);
        if(state==null) return;
        for(final sent in batch.captures) {
          final ack=acks[sent.date],entry=state.entries[sent.date];
          if(ack==null || entry==null) continue;
          final oldFloor=entry.floor;
          final floor=ack.floor;
          if(oldFloor!=null && !floor.same(oldFloor) && !floor.dominates(oldFloor)) continue;
          var pending=entry.pending;
          final sentIsPending=pending!=null && pending.version==sent.version && pending.sameObservation(sent);
          if(sentIsPending || (pending!=null &&
              (!pending.observesAtLeast(floor.cutoffMs,floor.coverageMinutes) ||
                  (pending.cutoffMs==floor.cutoffMs &&
                      pending.coverageMinutes==floor.coverageMinutes &&
                      pending.version<=floor.version)))) {
            pending=null;
          }
          final hash=ack.landed ? _fingerprint(sent) :
              (oldFloor!=null && floor.same(oldFloor) ? entry.acceptedHash:null);
          state.entries[sent.date]=_Entry(floor:floor,pending:pending,acceptedHash:hash);
        }
        // Do not clear concurrent failure's newer backoff here.
        await _write(epoch,state);
        persisted=true;
      });
      return current && persisted;
    } catch (_) {
      return false;
    }
  }
}

/// Legacy spike fields must not rewrite a day already known to have an
/// observed atomic server floor. Other daily metrics stay exactly as before.
List<Map<String,dynamic>> stripAcknowledgedLegacySpikes(
    List<Map<String,dynamic>> rows,Set<String> verifiedDates) {
  if(verifiedDates.isEmpty) return rows;
  const fields={'spikeCount','maxHrBpm','maxHrAtMs','maxHrAt','minutesOver100',
    'minutesOver120','spikeEvents','spikeHighMs'};
  final result=<Map<String,dynamic>>[];
  for(final row in rows) {
    if(!verifiedDates.contains(row['date'])) {
      result.add(row);
      continue;
    }
    final next={...row}..removeWhere((key,value)=>fields.contains(key));
    // Avoid all-null input-only rows on legacy servers.
    if(next.entries.any((entry)=>entry.key!='date' && entry.value!=null)) result.add(next);
  }
  return result;
}
