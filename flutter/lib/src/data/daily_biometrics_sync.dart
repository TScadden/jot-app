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
/// each per-day row may also carry the OPTIONAL `spikeHighMs`
/// field (the day's ≥100 bpm reading timestamps) from
/// [spikeInputs], filled only by fully clean day reads — the
/// capture's spike walk, and the light today-only send
/// ([sendSpikeInputFor], driven by
/// `HealthHistorySync.sendTodaySpikeInput`). A day without a
/// pending input OMITS the key entirely (never `[]`). The rows'
/// existing fields — `spikeCount` included — are the store's
/// [DailyBiometrics.toJson], exactly as before. The input send
/// runs under the same owner discipline and the same
/// fire-and-forget, merge-upsert, next-run-re-sends tolerance as
/// the full-series POST.
library;

import 'dart:async';

import 'package:tabs_lab/src/data/health_history_store.dart';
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

  /// POST [days], each row carrying its pending input from
  /// [inputs] when one exists. True only when the batch landed.
  Future<bool> _post(
      List<DailyBiometrics> days, Map<String, List<int>> inputs) {
    final legacyPoster = _poster;
    if (!_sendsInputs && legacyPoster != null) return legacyPoster(days);
    final rows = [
      for (final d in days)
        dailyBiometricsPayloadRow(d, spikeHighMs: inputs[d.date]),
    ];
    return _rowPoster?.call(rows) ?? _backend!.postDailyBiometricsRows(rows);
  }

  /// Whether this instance's POST carries Spikes inputs: always in
  /// production (the backend row POST) and with a [rowPoster];
  /// never through a test's typed-row [poster].
  bool get _sendsInputs => _rowPoster != null || _poster == null;

  /// The pending inputs for [days]' dates (dates with none are
  /// simply not in the map — absence).
  Map<String, List<int>> _pendingInputsFor(List<DailyBiometrics> days) {
    final out = <String, List<int>>{};
    for (final d in days) {
      final highMs = spikeInputs.highMsFor(d.date);
      if (highMs != null) out[d.date] = highMs;
    }
    return out;
  }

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
    final storeOwner = _normalizeEmail(store.ownerEmail);
    if (owner != null && storeOwner != null && owner != storeOwner) {
      return null;
    }
    return (owner: owner, storeOwner: storeOwner);
  }

  /// S2 — the light today-only send's POST: one single-day row,
  /// `{date, spikeHighMs}`, for [date]'s pending input, through
  /// this service's POST under its owner gate. The row carries
  /// ONLY the input (the merge-upsert never erases an absent
  /// field), so no stored value — the count included — is
  /// re-sent by this trigger. No pending input → nothing is sent
  /// (absence) and the result is false. True only when the POST
  /// landed; the input is then released. Never throws.
  Future<bool> sendSpikeInputFor(String date) async {
    try {
      final highMs = spikeInputs.highMsFor(date);
      if (highMs == null || !_sendsInputs) return false;
      if (await _ownerGate() == null) return false;
      final sent = {date: highMs};
      final ok = await _post([DailyBiometrics(date: date)], sent);
      if (ok) spikeInputs.releaseSent(sent);
      return ok;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _run({HealthCaptureCompletion? repair}) async {
    var sent = false;
    try {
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
      if (rows == null || (repair != null && !store.stampIsCurrent(stamp))) {
        return false;
      }
      rows.sort((a, b) => a.date.compareTo(b.date));
      for (var i = 0; i < rows.length; i += postChunkSize) {
        final end =
            i + postChunkSize > rows.length ? rows.length : i + postChunkSize;
        final chunk = rows.sublist(i, end);
        final inputs = _pendingInputsFor(chunk);
        final ok = await _post(chunk, inputs);
        if (!ok) return false;
        if (_sendsInputs) spikeInputs.releaseSent(inputs);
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
