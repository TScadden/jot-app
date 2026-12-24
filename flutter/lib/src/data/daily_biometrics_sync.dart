/// Daily biometrics server sync (MCP spike-data package,
/// Nov 23, 2026): push the [HealthHistoryStore]'s daily rows to
/// `POST /api/sync/daily-biometrics` and merge the server's rows
/// back via `GET /api/sync/daily-biometrics`, so the server holds
/// the same per-day biometrics the phone does — resting HR,
/// sleep, spike count, calories, HRV, and (new in this package)
/// the spike summary: max HR + when, minutes over 100/120, and
/// the top-5 spike events.
///
/// Until this package the server endpoint existed but NO app
/// client called it: the Flutter capture wrote only the local
/// store. This service is that client, modeled on
/// [DailyScoreSync]'s discipline with two deliberate
/// simplifications the endpoint's semantics make safe:
///
/// - NO durable queue: the POST is a merge-upsert (server-side
///   COALESCE per field — a sent value fills/overwrites, an
///   absent field never erases), and every run re-sends the
///   store's FULL series. A failed run therefore needs no retry
///   state: the next capture's run re-sends everything and the
///   server converges. Nothing can be lost by a dropped run and
///   nothing can shrink on either side.
/// - The GET merge is FILL-ONLY ([HealthHistoryStore.mergeFillGaps]):
///   Health Connect (via the local store) is the source of truth
///   for biometrics, so a server row fills only fields the local
///   day does not hold — it never overwrites a local value. This
///   is the same hydration discipline [DailyScoreSync] applies to
///   biometric inputs.
///
/// OWNER DISCIPLINE (the VC 100107 lesson, same as
/// [DailyScoreSync]): a run resolves the session owner (the
/// backend's stored session email, falling back to the store's
/// bound owner) and refuses to send or merge when it conflicts
/// with the store's bound owner, when the owner changes mid-run,
/// or while the store sits in its owner-unverified read-only
/// state ([HealthHistoryStore.warmLoadedUnownedData]). The
/// server scopes every row to the session user, so a run under
/// the wrong account could only ever write that account's rows —
/// the checks exist so it never even tries with another
/// account's local data in flight.
///
/// TRIGGERS: after every successful history capture
/// ([HealthHistorySync] calls [syncAfterCapture] when wired).
/// Fire-and-forget from the caller: sync never blocks or delays
/// capture, scoring, or display, and never throws.
///
/// NO user-visible copy exists in this file and sync adds none
/// anywhere: this sync is invisible, exactly like the Daily
/// Score sync.
///
/// SPIKES INPUT SEND (S2, Dec 12, 2026 — `spike_input.dart`):
/// The paired Spikes fields come from the capture's clean day read,
/// an owner-matched saved HR series, or the light send's fresh read.
/// `spikeHighMs` is omitted on days without qualifying readings.
library;

import 'device_diagnostics_upload.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'package:flutter/services.dart';

import 'package:tabs_lab/src/data/health_data.dart'
    show HrSample, computeDailyHrSpikeSummary;
import 'package:tabs_lab/src/data/health_connect_service.dart' show HcReadOutcome;
import 'package:tabs_lab/src/data/spike_capture_v3.dart';
import 'package:tabs_lab/src/data/spike_capture_v3_outbox.dart';
import 'package:tabs_lab/src/data/spike_capture_v3_sync.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/spike_input.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

typedef DailyBiometricsPostOutcome = ({bool ok, String code, String? reason});

class DailyBiometricsSync {
  static final DailyBiometricsSync instance = DailyBiometricsSync._internal();
  DailyBiometricsSync._internal()
      : store = HealthHistoryStore.instance,
        _backend = TabsBackend(),
        _outcomePoster = null,
        _watchHint = null,
        _v3Override = null;

  /// Injectable for tests: [poster] / [fetcher] replace the
  /// backend calls, [ownerProvider] replaces the session-email
  /// read. Production uses [instance].
  ///
  /// [rowPoster] (S2) replaces the backend POST at the WIRE-ROW
  /// level — it receives exactly the per-day maps production
  /// sends ([dailyBiometricsPayloadRow], `spikeHighMs` included
  /// where pending) and wins over [poster] when both are given.
  /// [poster] keeps its pre-S2 typed-row contract (no input
  /// field) for the existing tests.
  DailyBiometricsSync.withDeps({
    required this.store,
    this._poster,
    this._rowPoster,
    this._outcomePoster,
    this._watchHint,
    SpikeCaptureV3Sync? v3,
    required Future<List<DailyBiometrics>> Function() this._fetcher,
    required Future<String?> Function() this._ownerProvider,
  }) : _backend = null, _v3Override = v3;

  final HealthHistoryStore store;
  final TabsBackend? _backend;
  final SpikeCaptureV3Sync? _v3Override;
  late final SpikeCaptureV3Sync? _v3 = _v3Override ??
      (_backend != null && spikeCaptureV3Enabled
          ? SpikeCaptureV3Sync(backend:_backend) : null);
  Future<bool> Function(List<DailyBiometrics> days)? _poster;
  Future<bool> Function(List<Map<String, dynamic>> rows)? _rowPoster;
  final Future<DailyBiometricsPostOutcome> Function(
      List<Map<String, dynamic>> rows)? _outcomePoster;
  final Future<void> Function(String date, int postedAtMs)? _watchHint;
  bool get supportsLiveWatchDelivery => _backend != null || _watchHint != null;
  bool get supportsSpikeCaptureV3 => _v3?.enabled == true;
  static const _wearChannel =
      MethodChannel('com.notel.notel.playground.flutter/wear');

  Future<void> _notifyWatch(String date) async {
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (_watchHint != null) {
        await _watchHint(date, nowMs);
      } else if (_backend != null) {
        await _wearChannel.invokeMethod<void>('notifySummaryChanged', {
          'date': date, 'postedAtMs': nowMs,
        });
      }
    } catch (_) {
      // Cloud receipt remains valid; ordinary watch refresh is the fallback.
    }
  }
  Future<List<DailyBiometrics>> Function()? _fetcher;
  Future<String?> Function()? _ownerProvider;

  /// S2 — the pending Spikes inputs (`spikeHighMs`) from fully
  /// clean day reads, keyed by walked date. In memory only (see
  /// [SpikeInputLedger]); the history store is untouched.
  final SpikeInputLedger spikeInputs = SpikeInputLedger();

  /// Only called immediately before an unbounded clean native day read.
  /// Default-off makes this a no-op for every existing ordinary build.
  Future<SpikeCaptureObservation?> beginSpikeCaptureV3(
      DateTime day, HealthHistoryStoreStamp stamp) async {
    final v3=_v3;
    if(v3==null || !store.stampIsCurrent(stamp) || stamp.email==null ||
        store.warmLoadedUnownedData) { return null; }
    final owner=_normalizeEmail(await _sessionEmail());
    if (owner!=stamp.email || !store.stampIsCurrent(stamp)) return null;
    return v3.begin(day:day,owner:owner);
  }

  Future<void> recordSpikeCaptureV3({
    required SpikeCaptureObservation? observation,
    required HcReadOutcome<List<HrSample>> outcome,
    required HealthHistoryStoreStamp stamp,
    required int finishedAtMs,
  }) async {
    final v3=_v3;
    if(v3==null || observation==null || !store.stampIsCurrent(stamp) ||
        stamp.email==null || observation.epoch.owner!=stamp.email ||
        _normalizeEmail(await _sessionEmail())!=stamp.email ||
        !store.stampIsCurrent(stamp)) { return; }
    final queued=await v3.record(observation:observation,outcome:outcome,finishedAtMs:finishedAtMs);
    if(queued && store.stampIsCurrent(stamp) &&
        observation.day.date==DateTime.now().toIso8601String().substring(0,10)) {
      // Current-day capture shouldn't wait behind historical upload. Only a
      // typed v3 receipt may notify the watch of a new atomic observation.
      unawaited(_flushSpikeCapturesV3());
    }
  }

  Future<void> _flushSpikeCapturesV3() async {
    final v3=_v3;
    if(v3==null) return;
    try {
      final stamp=store.ownerStamp;
      final owner=_normalizeEmail(await _sessionEmail());
      if(owner==null || stamp.email!=owner || store.warmLoadedUnownedData ||
          !store.stampIsCurrent(stamp)) { return; }
      final dates=await v3.flush(owner);
      if (!store.stampIsCurrent(stamp) || _normalizeEmail(await _sessionEmail())!=owner) return;
      final today=DateTime.now().toIso8601String().substring(0,10);
      if(dates.contains(today)) await _notifyWatch(today);
    } catch (_) {}
  }

  /// Rows per POST in the bulk series send — far under the
  /// server's batch cap (5000), and small enough that one failed
  /// chunk strands only its own days (Packet E, Dec 17, 2026:
  /// the pre-fix 1000 put the whole series in a single call, so
  /// one durable POST failure starved every day at once).
  static const int postChunkSize = 50;

  /// Packet E (watch-sync, Dec 17, 2026): names the post-path
  /// shape that cannot starve the newest day — the newest day
  /// posts alone first, the bulk follows newest-first in small
  /// chunks, and a failed chunk no longer stops the chunks
  /// behind it. Logged once per run so a field diagnosis can
  /// tell which shape a build carries; the string is also the
  /// release-bundle verification marker.
  static const String watchSyncPostMarker = 'watch_sync_post_v2';

  // A conservative wire-size budget, not an assertion about the proxy limit.
  // Leave margin below 1 MiB. A smaller upstream cap may still return 413.
  static const int maxPostBytes = 900 * 1024;
  static const int _emptyPayloadBytes = 11; // {"days":[]}
  static int payloadBytes(List<Map<String, dynamic>> rows) =>
      utf8.encode(jsonEncode({'days': rows})).length;

  Future<bool> _postRows(List<Map<String, dynamic>> rows) async =>
      (await _postRowsOutcome(rows)).ok;

  Future<DailyBiometricsPostOutcome> _postRowsOutcome(
      List<Map<String, dynamic>> rows) async {
    final outcomePoster = _outcomePoster;
    if (outcomePoster != null) return outcomePoster(rows);
    final poster = _rowPoster;
    if (poster != null) {
      final ok = await poster(rows);
      return (ok: ok, code: ok ? 'sent' : 'failed', reason: null);
    }
    // The enabled v3 lane must not send independently merged legacy
    // spike fields for days with a verified observed atomic server floor.
    // Pin the existing auth generation across the extra local lookup.
    var outbound=rows;
    final backend=_backend!;
    final v3=_v3;
    DailyBiometricsPostOutcome outcome;
    if(v3!=null && v3.enabled) {
      final stamp=store.ownerStamp;
      final session=await backend.captureCoachActionSession();
      if(session==null || session.owner!=stamp.email || !store.stampIsCurrent(stamp)) {
        return (ok:false,code:'no_session',reason:null);
      }
      final verified=await v3.verifiedDates(session.owner);
      outbound=stripAcknowledgedLegacySpikes(rows,verified);
      if(!store.stampIsCurrent(stamp) || await backend.captureCoachActionSession()!=session) {
        return (ok:false,code:'no_session',reason:null);
      }
      if(outbound.isEmpty) {
        // Existing verified receipt, no new legacy network write or false
        // transport/stamp claim. The v3 flush owns any newer observation.
        return (ok:true,code:'verified_capture_present',reason:null);
      }
      outcome=await TabsBackend.forSession(session.generation,
        ()=>backend.postDailyBiometricsRowsWithOutcome(outbound));
    } else {
      outcome=await backend.postDailyBiometricsRowsWithOutcome(outbound);
    }
    // Watch freeze diagnosis (Dec 19, 2026): every production send
    // leaves its outcome on the Heart read diagnostics card.
    await store.recordBiometricsPostOutcome(
      code: outcome.code,
      reason: outcome.reason,
      rows: outbound.length,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    unawaited(DeviceDiagnosticsUpload.instance.send('biometrics-${outcome.code}'));
    return outcome;
  }

  /// Whether this instance's POST carries Spikes inputs: always in
  /// production (the backend row POST) and with a [rowPoster];
  /// never through a test's typed-row [poster].
  bool get _sendsInputs =>
      _outcomePoster != null || _rowPoster != null || _poster == null;

  Future<List<DailyBiometrics>> _fetch() =>
      _fetcher?.call() ?? _backend!.fetchDailyBiometrics();

  Future<String?> _sessionEmail() async {
    final provider = _ownerProvider;
    if (provider != null) return provider();
    try {
      return await _backend!.readEmail();
    } catch (_) {
      return null;
    }
  }

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// The session owner for this run: the provider (the backend's
  /// stored session email) first, the store's bound owner as the
  /// fallback — the [DailyScoreSync] resolution order.
  Future<String?> _resolveOwner() async {
    final fromProvider = _normalizeEmail(await _sessionEmail());
    if (fromProvider != null) return fromProvider;
    return _normalizeEmail(store.ownerEmail);
  }

  Future<bool>? _inFlight;
  Future<void>? _todayPrioritySettled;
  Future<bool>? _fastTodayFlight;
  Future<bool>? _repairFlight;
  ({String date, HealthHistoryStoreStamp stamp, int count, int atMs})? _fastReceipt;

  /// Immediately publish the already-computed, examined count. No new reads
  /// or historical rows; the complete timestamp input remains in the ledger
  /// for the ordinary background upload. Zero is allowed only when the
  /// caller had a valid, complete reading set. A server receipt, not a local
  /// cache write, triggers the paired watch to fetch its own account.
  Future<bool> sendFreshTodaySpikes(
    String date, {
    required int spikeCount,
    required List<int>? highMs,
    required HealthHistoryStoreStamp stamp,
    required int readAtMs,
  }) {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    if (date != today || spikeCount < 0 || stamp.email == null ||
        !store.stampIsCurrent(stamp) || !_sendsInputs) {
      return Future.value(false);
    }
    final priorRead = spikeInputs.recordedAtMs(date);
    if (spikeInputs.isForOwner(date, stamp) &&
        priorRead != null && priorRead > readAtMs) {
      return Future.value(false);
    }
    spikeInputs.record(date, highMs, atMs: readAtMs, count: spikeCount,
        owner: stamp);
    final prior = _fastTodayFlight;
    final priority = _todayPrioritySettled;
    final repair = _repairFlight;
    late final Future<bool> work;
    work = (() async {
      try {
        await prior;
        await priority;
        await repair;
        // An even fresher completed read supersedes this queued send.
        if (!store.stampIsCurrent(stamp) ||
            _normalizeEmail(await _sessionEmail()) != stamp.email ||
            !store.stampIsCurrent(stamp) || store.ownerEmail != stamp.email ||
            store.warmLoadedUnownedData ||
            date != DateTime.now().toIso8601String().substring(0, 10) ||
            (spikeInputs.recordedAtMs(date) ?? 0) > readAtMs) {
          return false;
        }
        // Keep Home/Weekly/Synced storage on the same examined count.
        // This memory merge schedules persistence; no disk round-trip gates
        // the small server write. A later bulk flight sees this count too.
        if (!store.applyRefreshMergeNow(
          [DailyBiometrics(date: date, spikeCount: spikeCount)],
          stamp: stamp, obtainedAtMs: readAtMs,
        )) {
          return false;
        }
        final receipt = _fastReceipt;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (receipt != null && receipt.date == date &&
            receipt.stamp == stamp && receipt.count == spikeCount &&
            nowMs - receipt.atMs >= 0 && nowMs - receipt.atMs < 60000) {
          return true;
        }
        final landed = await _postRows([
          {'date': date, 'spikeCount': spikeCount},
        ]);
        if (!landed || !store.stampIsCurrent(stamp) ||
            _normalizeEmail(await _sessionEmail()) != stamp.email ||
            !store.stampIsCurrent(stamp)) {
          return false;
        }
        _fastReceipt = (date: date, stamp: stamp, count: spikeCount, atMs: nowMs);
        await _notifyWatch(date);
        return true;
      } catch (_) {
        return false;
      }
    })().whenComplete(() {
      if (identical(_fastTodayFlight, work)) _fastTodayFlight = null;
    });
    _fastTodayFlight = work;
    return work;
  }

  /// One full sync run: POST the store's series, then GET-merge
  /// the server's rows fill-only. Concurrent calls join the
  /// in-flight run. Returns true when the POST landed in full;
  /// the GET merge's outcome never fails the run (nothing to
  /// merge is an honest result). Never throws.
  Future<bool> syncAfterCapture({HealthCaptureCompletion? repair}) {
    // A receipt for a repair must come from the verified series. An
    // ordinary in-flight sync can be posting a different snapshot.
    if (repair != null) {
      final fastAtStart = _fastTodayFlight;
      late final Future<bool> repairWork;
      repairWork = (() async {
        await fastAtStart;
        return _run(repair: repair);
      })().whenComplete(() {
        if (identical(_repairFlight, repairWork)) _repairFlight = null;
      });
      _repairFlight = repairWork;
      return repairWork;
    }
    final existing = _inFlight;
    if (existing != null) return existing;
    final fastAtStart = _fastTodayFlight;
    final priority = Completer<void>();
    _todayPrioritySettled = priority.future;
    late final Future<bool> future;
    future = (() async {
      await fastAtStart;
      final landed=await _run(todayPriority: priority);
      // Retry durable v3 aggregates independently of the legacy batch result.
      // Never block phone/watch legacy delivery on capability or v3 retry.
      unawaited(_flushSpikeCapturesV3());
      return landed;
    })().whenComplete(() {
      if (!priority.isCompleted) priority.complete();
      if (identical(_inFlight, future)) {
        _inFlight = null;
        _todayPrioritySettled = null;
      }
    });
    _inFlight = future;
    return future;
  }

  /// The run-start owner gate shared by [syncAfterCapture] and
  /// [sendSpikeInputFor]: refused while the store is
  /// owner-unverified (H1-04) or when the session owner conflicts
  /// with the store's bound owner. Returns null when refused.
  Future<({String? owner, String? storeOwner})?> _ownerGate() async {
    // Owner-unverified store state is read-only (H1-04): never
    // send its rows under an account we cannot prove owns them.
    if (store.warmLoadedUnownedData) return null;
    final owner = await _resolveOwner();
    if (store.warmLoadedUnownedData) return null;
    final storeOwner = _normalizeEmail(store.ownerEmail);
    if (owner != null && storeOwner != null && owner != storeOwner) {
      return null;
    }
    return (owner: owner, storeOwner: storeOwner);
  }

  /// POST today's timestamps and count from the same clean read. Never throws.
  Future<bool> sendSpikeInputFor(
    String date, {
    required List<int> highMs,
    required int spikeCount,
    required HealthHistoryStoreStamp stamp,
  }) async {
    try {
      if (highMs.isEmpty || !_sendsInputs) return false;
      // Let an older full-series POST settle before sending today's newer read.
      await _inFlight;
      if (await _ownerGate() == null) return false;
      if (!store.stampIsCurrent(stamp)) return false;
      final rows = [
        dailyBiometricsPayloadRow(
          DailyBiometrics(date: date, spikeCount: spikeCount),
          spikeHighMs: highMs,
        ),
      ];
      if (payloadBytes(rows) > maxPostBytes) return false;
      final landed = await _postRows(rows);
      if (landed && store.stampIsCurrent(stamp) &&
          stamp.email != null && _normalizeEmail(await _sessionEmail()) == stamp.email) {
        await _notifyWatch(date);
      }
      return landed;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> _rowWithSavedSpikes(
    DailyBiometrics row,
    String? owner, {
    required bool repair,
  }) async {
    final saved = await HeartDaySeriesStore.instance.readSavedDayForSync(
      row.date,
      owner,
    );
    if (saved == null) return row.toJson();
    final today = DateTime.now().toIso8601String().substring(0, 10);
    if (!saved.complete && row.date != today) return row.toJson();
    // The cache can hold partial samples beyond its verified coverage.
    final samples = saved.complete
        ? saved.samples
        : saved.samples.where((s) => s.timeMs < saved.coveredThroughMs).toList();
    final highMs = extractSpikeHighMs(samples);
    if (highMs == null) return row.toJson();
    final count = computeDailyHrSpikeSummary(samples)!.spikeCount;
    // A watch repair certifies the exact stored biometrics snapshot.
    if (repair && count != row.spikeCount) return row.toJson();
    return dailyBiometricsPayloadRow(row, spikeHighMs: highMs)
      ..['spikeCount'] = count;
  }

  Future<bool> _run({HealthCaptureCompletion? repair, Completer<void>? todayPriority}) async {
    var sent = false;
    try {
      developer.log(watchSyncPostMarker, name: 'DailyBiometricsSync');
      await store.warmFromDisk();
      final stamp = store.ownerStamp;
      final gate = await _ownerGate();
      if (gate == null) return false;
      final owner = gate.owner;
      final storeOwner = gate.storeOwner;

      // POST the full series, chunked. S2: each chunk's rows
      // carry their dates' pending Spikes inputs; a landed chunk
      // releases exactly what it sent, a failed chunk keeps them
      // pending for the next run.
      //
      // Packet E (watch-sync, Dec 17, 2026) — batch order and
      // failure semantics. The shipped shape sent the series
      // OLDEST-first in chunks of 1000 and stopped the run at
      // the first failed chunk: with the whole series in a
      // single call, one durable POST failure starved EVERY
      // day — including the newest, the only row the watch
      // summary reads — and every later run repeated the
      // identical failure (the founder's watch froze at a
      // 9:12 AM server stamp for 11+ hours). An ordinary run
      // now posts the newest day ALONE first, then the bulk
      // NEWEST-first in [postChunkSize] chunks, and a failed
      // chunk no longer stops the chunks behind it. The merge
      // is idempotent, so a partial run still leaves no corrupt
      // state and the next trigger re-sends everything, exactly
      // as before; the run returns true only when every batch
      // landed. A repair run keeps the shipped shape exactly
      // (ascending order, shipped chunk size, stop at the first
      // failure): its certified-snapshot semantics are not this
      // packet's to change.
      final rows = repair == null
          ? (await store.readAll()).values.toList()
          : await store.readCaptureRepairRows(repair);
      if (rows == null || !store.stampIsCurrent(stamp)) return false;

      // Set when the run's owner or stamp moves mid-run: the
      // run must stop entirely (never post past an owner
      // change), which [postBatch] reports as an ordinary
      // not-landed batch plus this flag.
      var ownerMoved = false;
      var priorityFallbackAttempted = false;
      var splitBudget = 8; // Bound extra attempts if an upstream cap is lower.

      // One batch of the series POST: builds the batch's
      // payload exactly as the shipped loop did and posts it.
      // Returns true only when the batch landed.
      Future<bool> postBatch(List<DailyBiometrics> batch,
          {bool priority = false}) async {
        if (!_sendsInputs) return _poster!(batch);
        final recorded = {
          for (final row in batch)
            if (spikeInputs.isForOwner(row.date, stamp))
              row.date: (
                highMs: spikeInputs.highMsFor(row.date),
                count: spikeInputs.countFor(row.date),
              ),
        };
        final inputs = <String, List<int>>{};
        final payload = <Map<String, dynamic>>[];
        for (final row in batch) {
          final spike = recorded[row.date];
          final highMs = spike?.highMs;
          final count = spike?.count;
          if (highMs != null && (repair == null || count == row.spikeCount)) {
            final json = dailyBiometricsPayloadRow(row, spikeHighMs: highMs);
            if (count != null) json['spikeCount'] = count;
            payload.add(json);
            inputs[row.date] = highMs;
          } else if ((spike != null && (count == null || count == 0)) ||
              (owner == null && _backend != null)) {
            payload.add(row.toJson());
          } else {
            payload.add(
              await _rowWithSavedSpikes(row, owner, repair: repair != null),
            );
          }
        }
        Future<bool> stillCurrent() async {
          if (await _resolveOwner() != owner || !store.stampIsCurrent(stamp)) {
            ownerMoved = true;
            return false;
          }
          return true;
        }

        Future<bool> sendChunk(List<Map<String, dynamic>> chunk) async {
          if (!await stillCurrent()) return false;
          final outcome = payloadBytes(chunk) <= maxPostBytes
              ? await _postRowsOutcome(chunk)
              : (ok: false, code: 'local_oversize', reason: null);
          if (outcome.ok) {
            if (!await stillCurrent()) return false;
            spikeInputs.releaseSent({
              for (final row in chunk)
                if (inputs.containsKey(row['date']))
                  (row['date'] as String): inputs[row['date']]!,
            });
            return true;
          }
          final overflow = outcome.code == 'http_413' ||
              outcome.code == 'local_oversize';
          if (!overflow || repair != null) return false;
          if (chunk.length > 1 && splitBudget > 0) {
            splitBudget--;
            final mid = chunk.length ~/ 2;
            final first = await sendChunk(chunk.sublist(0, mid));
            if (ownerMoved) return false;
            final second = await sendChunk(chunk.sublist(mid));
            return first && second;
          }
          if (!priority || chunk.length != 1) return false;
          priorityFallbackAttempted = true; // Do not repeat this row in bulk.
          if (!chunk.single.containsKey('spikeHighMs') ||
              owner == null ||
              owner != storeOwner ||
              !await stillCurrent()) {
            return false;
          }
          final candidate = batch.single;
          final current = store.peekDay(candidate.date);
          if (current == null ||
              jsonEncode(current.toJson()) != jsonEncode(candidate.toJson())) {
            return false; // A newer local capture already replaced the row.
          }
          final source = chunk.single;
          final compact = <String, dynamic>{
            'date': candidate.date,
            for (final key in const [
              'restingHrBpm', 'sleepMinutes', 'deepSleepMinutes',
              'caloriesKcal', 'hrvRmssdMs',
            ])
              if (source[key] is num && (source[key] as num) > 0)
                key: source[key],
          };
          // Omit spikeHighMs altogether: [] would replace the stored series.
          // Never ack the full row, release its inputs, or certify a repair.
          if (compact.length > 1) await _postRows([compact]);
          return false;
        }

        if (repair != null) {
          // Preserve the repair certificate's exact all-or-nothing result.
          return sendChunk(payload);
        }
        var complete = true;
        var chunk = <Map<String, dynamic>>[];
        var bytes = _emptyPayloadBytes;
        for (final row in payload) {
          final rowBytes = utf8.encode(jsonEncode(row)).length;
          if (chunk.isNotEmpty && bytes + 1 + rowBytes > maxPostBytes) {
            if (!await sendChunk(chunk)) complete = false;
            if (ownerMoved) return false;
            chunk = <Map<String, dynamic>>[];
            bytes = _emptyPayloadBytes;
          }
          bytes += rowBytes + (chunk.isEmpty ? 0 : 1);
          chunk.add(row);
        }
        if (chunk.isNotEmpty && !await sendChunk(chunk)) complete = false;
        return complete;
      }

      var allLanded = true;
      if (repair != null) {
        rows.sort((a, b) => a.date.compareTo(b.date));
        const repairChunkSize = 1000; // the shipped repair shape
        for (var i = 0; i < rows.length; i += repairChunkSize) {
          final end = i + repairChunkSize > rows.length
              ? rows.length
              : i + repairChunkSize;
          if (!await postBatch(rows.sublist(i, end))) return false;
        }
      } else {
        rows.sort((a, b) => b.date.compareTo(a.date));
        // The newest day first, alone: it is the row the watch
        // summary — and the server's per-date freshness stamp —
        // reads, so it must never wait behind the bulk series.
        // When the priority batch lands, the bulk skips that row
        // (its payload already went out whole, ledger input
        // included); when it fails, the row stays in the bulk
        // and gets its second chance there.
        var priorityLanded = false;
        if (rows.isNotEmpty) {
          priorityLanded = await postBatch([rows.first], priority: true);
          if (!priorityLanded) {
            if (ownerMoved) return false;
            allLanded = false;
          }
        }
        final bulkRows = priorityLanded || priorityFallbackAttempted
            ? rows.skip(1).toList()
            : rows;
        // Once the newest row was sent (or its fallback was attempted), the
        // remaining requests cannot overwrite that date: a new count can post
        // without waiting for the historical backlog. On failure, wait for
        // its existing retry before publishing a newer count.
        if ((priorityLanded || priorityFallbackAttempted || rows.isEmpty) &&
            todayPriority != null && !todayPriority.isCompleted) {
          todayPriority.complete();
        }
        for (var i = 0; i < bulkRows.length; i += postChunkSize) {
          final end = i + postChunkSize > bulkRows.length
              ? bulkRows.length
              : i + postChunkSize;
          if (!await postBatch(bulkRows.sublist(i, end))) {
            if (ownerMoved) return false;
            allLanded = false;
          }
        }
      }
      sent = allLanded && rows.isNotEmpty;

      // The session may have changed while the POST was in
      // flight: refuse to merge under a different owner than the
      // one the run started with.
      final ownerNow = await _resolveOwner();
      if (owner != null && ownerNow != null && ownerNow != owner) {
        return sent;
      }
      if (ownerNow != null &&
          storeOwner != null &&
          ownerNow != storeOwner) {
        return sent;
      }

      // GET + fill-only merge: server rows populate fields the
      // local day lacks (e.g. days synced from another device);
      // local values always win. The merge runs only after a
      // fully landed POST (the shipped contract): a run whose
      // batches did not all land reports false and merges
      // nothing — the partial sends it did land stay landed,
      // and the next trigger re-sends and merges then.
      if (sent) {
        final serverRows = await _fetch();
        if (serverRows.isNotEmpty) {
          await store.mergeFillGaps(serverRows);
        }
      }
    } catch (_) {
      // A read or merge failure cannot undo a settled POST.
    }
    return sent;
  }
}
