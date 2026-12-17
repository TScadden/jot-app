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

import 'dart:async';

import 'package:tabs_lab/src/data/health_data.dart'
    show computeDailyHrSpikeSummary;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/spike_input.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

class DailyBiometricsSync {
  static final DailyBiometricsSync instance = DailyBiometricsSync._internal();
  DailyBiometricsSync._internal()
      : store = HealthHistoryStore.instance,
        _backend = TabsBackend();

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
    required Future<List<DailyBiometrics>> Function() this._fetcher,
    required Future<String?> Function() this._ownerProvider,
  }) : _backend = null;

  final HealthHistoryStore store;
  final TabsBackend? _backend;
  Future<bool> Function(List<DailyBiometrics> days)? _poster;
  Future<bool> Function(List<Map<String, dynamic>> rows)? _rowPoster;
  Future<List<DailyBiometrics>> Function()? _fetcher;
  Future<String?> Function()? _ownerProvider;

  /// S2 — the pending Spikes inputs (`spikeHighMs`) from fully
  /// clean day reads, keyed by walked date. In memory only (see
  /// [SpikeInputLedger]); the history store is untouched.
  final SpikeInputLedger spikeInputs = SpikeInputLedger();

  /// Rows per POST — far under the server's batch cap (5000);
  /// keeps any single request body modest even with spike-event
  /// JSON on every row.
  static const int postChunkSize = 1000;

  Future<bool> _postRows(List<Map<String, dynamic>> rows) =>
      _rowPoster?.call(rows) ?? _backend!.postDailyBiometricsRows(rows);

  /// Whether this instance's POST carries Spikes inputs: always in
  /// production (the backend row POST) and with a [rowPoster];
  /// never through a test's typed-row [poster].
  bool get _sendsInputs => _rowPoster != null || _poster == null;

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

  /// One full sync run: POST the store's series, then GET-merge
  /// the server's rows fill-only. Concurrent calls join the
  /// in-flight run. Returns true when the POST landed in full;
  /// the GET merge's outcome never fails the run (nothing to
  /// merge is an honest result). Never throws.
  Future<bool> syncAfterCapture({HealthCaptureCompletion? repair}) {
    // A receipt for a repair must come from the verified series. An
    // ordinary in-flight sync can be posting a different snapshot.
    if (repair != null) return _run(repair: repair);
    final existing = _inFlight;
    if (existing != null) return existing;
    late final Future<bool> future;
    future = _run().whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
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
      return await _postRows([
        dailyBiometricsPayloadRow(
          DailyBiometrics(date: date, spikeCount: spikeCount),
          spikeHighMs: highMs,
        ),
      ]);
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

  Future<bool> _run({HealthCaptureCompletion? repair}) async {
    var sent = false;
    try {
      await store.warmFromDisk();
      final stamp = store.ownerStamp;
      final gate = await _ownerGate();
      if (gate == null) return false;
      final owner = gate.owner;
      final storeOwner = gate.storeOwner;

      // POST the full series, chunked. Any chunk failing stops
      // the run: the next trigger re-sends everything (the merge
      // is idempotent), so a partial run leaves no corrupt state.
      // S2: each chunk's rows carry their dates' pending Spikes
      // inputs; a landed chunk releases exactly what it sent, a
      // failed chunk keeps them pending for the next run.
      final rows = repair == null
          ? (await store.readAll()).values.toList()
          : await store.readCaptureRepairRows(repair);
      if (rows == null || !store.stampIsCurrent(stamp)) return false;
      rows.sort((a, b) => a.date.compareTo(b.date));
      for (var i = 0; i < rows.length; i += postChunkSize) {
        final end =
            i + postChunkSize > rows.length ? rows.length : i + postChunkSize;
        final chunk = rows.sublist(i, end);
        if (!_sendsInputs) {
          if (!await _poster!(chunk)) return false;
          continue;
        }
        final recorded = {
          for (final row in chunk)
            if (spikeInputs.isForOwner(row.date, stamp))
              row.date: (
                highMs: spikeInputs.highMsFor(row.date),
                count: spikeInputs.countFor(row.date),
              ),
        };
        final inputs = <String, List<int>>{};
        final payload = <Map<String, dynamic>>[];
        for (final row in chunk) {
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
        if (await _resolveOwner() != owner || !store.stampIsCurrent(stamp)) {
          return false;
        }
        if (!await _postRows(payload)) return false;
        spikeInputs.releaseSent(inputs);
      }
      sent = rows.isNotEmpty;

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
      // local values always win.
      final serverRows = await _fetch();
      if (serverRows.isNotEmpty) {
        await store.mergeFillGaps(serverRows);
      }
    } catch (_) {
      // A read or merge failure cannot undo a settled POST.
    }
    return sent;
  }
}
