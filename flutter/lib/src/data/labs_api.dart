import 'dart:async';

import 'package:tabs_lab/src/data/labs_document_classifier.dart';
import 'package:tabs_lab/src/data/labs_gate_verdict_store.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_offline_cache.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Labs (DRAFT) — client for jot-server `/api/labs` (src/routes/labs.js).
///
/// Every call goes through [TabsBackend.labsJsonRequest] (the shared
/// 401 → refresh → retry-once path). Paths carry ids only.
///
/// Telemetry (A4): failures surface as [LabsApiException] with a CODE.
/// Nothing in this file logs, prints, or reports a payload, and no lab
/// field ever becomes part of an exception message.
class LabsApiException implements Exception {
  /// `NO_SESSION_OR_NETWORK`, `NOT_FOUND`, `INVALID`, `FILE_NOT_ACCEPTED`,
  /// `SERVER`, `BAD_RESPONSE`.
  final String code;
  const LabsApiException(this.code);

  bool get invalidatesSavedView =>
      code == 'NOT_FOUND' || code == 'ACCESS_DENIED';

  @override
  String toString() => 'LabsApiException($code)';
}

/// One analyte's trend as served by GET /api/labs/results/:id/trend.
class LabTrend {
  final String analyteName;
  final String units;

  /// Oldest first. ONLY parsed draws on file (ACCEPTANCE B7).
  final List<LabTrendPoint> points;

  const LabTrend({
    required this.analyteName,
    required this.units,
    required this.points,
  });

  @override
  String toString() => 'LabTrend(points: ${points.length})';
}

class LabsApi {
  final TabsBackend backend;
  LabsSharingDecision? lastSharingDecision;
  static int _mutationEpoch = 0;

  LabsApi({TabsBackend? backend}) : backend = backend ?? TabsBackend();

  Future<PatternsCacheEpoch?> _capture() async {
    try {
      // Fast refusal for signed-out or test clients with no credentials.
      if ((await backend.readToken())?.trim().isNotEmpty != true) return null;
      final auth = await backend.captureCoachActionSession();
      final epoch = await LabsOfflineCache.capture();
      if (auth == null || epoch == null ||
          auth.owner != epoch.owner || auth.generation != epoch.generation) {
        return null;
      }
      return epoch;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _call(String method, String path,
      {Map<String, dynamic>? body}) async {
    final mutation = method != 'GET';
    final epoch = mutation ? await _capture() : null;
    if (mutation) _mutationEpoch++;
    final res = epoch == null
        ? await backend.labsJsonRequest(method, path, body: body)
        : await TabsBackend.forSession(epoch.generation,
            () => backend.labsJsonRequest(method, path, body: body));
    if (res == null) throw const LabsApiException('NO_SESSION_OR_NETWORK');
    if (res.status == 401 || res.status == 403) {
      throw const LabsApiException('ACCESS_DENIED');
    }
    if (res.status == 404) throw const LabsApiException('NOT_FOUND');
    if (res.status == 400) {
      final code = res.body?['code'];
      throw LabsApiException(
          code == 'FILE_NOT_ACCEPTED' ? 'FILE_NOT_ACCEPTED' : 'INVALID');
    }
    if (res.status != 200) throw const LabsApiException('SERVER');
    if (mutation) {
      _mutationEpoch++;
      if (method == 'DELETE') await LabsOfflineCache.invalidate(epoch);
    }
    final b = res.body;
    if (b == null) throw const LabsApiException('BAD_RESPONSE');
    return b;
  }

  static const _reportsPath = '/api/labs/reports';

  String _reportPath(String id) =>
      '$_reportsPath/${Uri.encodeComponent(id)}';
  String _trendPath(String id) =>
      '/api/labs/results/${Uri.encodeComponent(id)}/trend';

  /// The normal API still returns ONLY a live server result. The
  /// screen alone may ask for a separate, explicitly labelled saved view.
  Future<T> _readAndRemember<T>(String path,
      T Function(Map<String, dynamic>) parse,
      Map<String, dynamic> Function(T) encode) async {
    final epoch = await _capture();
    final revision = _mutationEpoch;
    try {
      final b = epoch == null ? await _call('GET', path)
          : await TabsBackend.forSession(epoch.generation,
              () => _call('GET', path));
      final value = parse(b);
      if (epoch != null && await _capture() != epoch) {
        throw const LabsApiException('ACCESS_DENIED');
      }
      await LabsOfflineCache.record(epoch, path, encode(value),
          isLatest: () => revision == _mutationEpoch);
      if (epoch != null && await _capture() != epoch) {
        throw const LabsApiException('ACCESS_DENIED');
      }
      return value;
    } on LabsApiException catch (error) {
      if (error.invalidatesSavedView) {
        _mutationEpoch++;
        await LabsOfflineCache.invalidate(epoch);
      }
      rethrow;
    }
  }

  Future<T?> _readSaved<T>(
      String path, T Function(Map<String, dynamic>) parse) async {
    try {
      final epoch = await _capture();
      if (epoch == null) return null;
      final body = await LabsOfflineCache.read(path);
      if (body == null || await _capture() != epoch) {
        return null;
      }
      return parse(body);
    } catch (_) {
      return null;
    }
  }

  Future<List<LabReportSummary>?> lastKnownReports() =>
      _readSaved(_reportsPath, _parseReports);
  Future<LabReportDetail?> lastKnownReport(String id) =>
      _readSaved(_reportPath(id), _parseReport);
  Future<LabTrend?> lastKnownTrend(String id) =>
      _readSaved(_trendPath(id), _parseTrend);

  Future<List<LabReportSummary>> listReports() =>
      _readAndRemember(_reportsPath, _parseReports,
          (rows) => {'reports': [for (final r in rows) _summaryJson(r)]});

  static List<LabReportSummary> _parseReports(Map<String, dynamic> b) {
    final raw = b['reports'];
    if (raw is! List) throw const LabsApiException('BAD_RESPONSE');
    final out = <LabReportSummary>[];
    for (final r in raw) {
      final s = LabReportSummary.fromJson(r);
      if (s == null) throw const LabsApiException('BAD_RESPONSE');
      out.add(s);
    }
    out.sort((a, b) => (b.drawDate ?? '').compareTo(a.drawDate ?? ''));
    return out;
  }

  Future<LabReportDetail> fetchReport(String id) =>
      _readAndRemember(_reportPath(id), _parseReport, (detail) => {
        'report': _summaryJson(detail.summary),
        'results': [
          for (final row in detail.results) {
            ...row.toImportJson(),
            'id': row.id,
            'printed_report_date': row.printedReportDate,
          },
        ],
      });

  static LabReportDetail _parseReport(Map<String, dynamic> b) {
    final summary = LabReportSummary.fromJson(b['report']);
    final raw = b['results'];
    if (summary == null || raw is! List) {
      throw const LabsApiException('BAD_RESPONSE');
    }
    final rows = <LabResultRow>[];
    for (final r in raw) {
      final row = LabResultRow.fromJson(r);
      if (row == null) throw const LabsApiException('BAD_RESPONSE');
      rows.add(row);
    }
    return LabReportDetail(summary: summary, results: rows);
  }

  static Map<String, dynamic> _summaryJson(LabReportSummary s) => {
    'id': s.id,
    'draw_date': s.drawDate,
    'reported_date': s.reportedDate,
    'ordering_clinician': s.orderingClinician,
    'source': s.source,
    'panel_count': s.panelCount,
    'result_count': s.resultCount,
    'flagged_count': s.flaggedCount,
    'panel_names': s.panelNames,
    'include_in_reports': s.includeInReports,
    'include_in_friend_sharing': s.includeInFriendSharing,
    if (s.aiProvenance case final p?) 'ai_provenance': {
      'model_id': p.modelId,
      'model_version': p.modelVersion,
      'route': p.route,
      'prompt_template_version': p.promptTemplateVersion,
      'label': p.label,
    },
  };

  /// Sends the PARSED report only — [LabReportDraft.toImportJson] has
  /// no file name and no file bytes (A5).
  Future<LabImportReceipt> importReport(LabReportDraft draft) async {
    final b = await _call('POST', '/api/labs/import', body: draft.toImportJson());
    final receipt = LabImportReceipt.fromJson(b);
    if (receipt == null) throw const LabsApiException('BAD_RESPONSE');
    return receipt;
  }

  Future<void> deleteReport(String id) async {
    await _call('DELETE', '/api/labs/reports/${Uri.encodeComponent(id)}');
  }

  Future<void> setIncludeInReports(String id, bool enabled) async {
    await _call('PUT',
        '/api/labs/reports/${Uri.encodeComponent(id)}/include-in-reports',
        body: {'enabled': enabled});
  }

  Future<void> setIncludeInFriendSharing(String id, bool enabled) async {
    await _call(
        'PUT',
        '/api/labs/reports/${Uri.encodeComponent(id)}'
            '/include-in-friend-sharing',
        body: {'enabled': enabled});
  }

  Future<int> setAllIncludeInReports(bool enabled) async {
    final b = await _call('PUT', '/api/labs/sharing/include-in-reports',
        body: {'enabled': enabled});
    final affected = b['affected'];
    if (affected is! num) throw const LabsApiException('BAD_RESPONSE');
    final decision = LabsSharingDecision(
        channel: 'include_in_reports',
        enabled: enabled,
        affected: affected.toInt());
    lastSharingDecision = decision;
    if (!decision.recorded) throw const LabsApiException('BAD_RESPONSE');
    return decision.affected;
  }

  Future<int> setAllIncludeInFriendSharing(bool enabled) async {
    final b = await _call('PUT', '/api/labs/sharing/include-in-friend-sharing',
        body: {'enabled': enabled});
    final affected = b['affected'];
    if (affected is! num) throw const LabsApiException('BAD_RESPONSE');
    final decision = LabsSharingDecision(
        channel: 'include_in_friend_sharing',
        enabled: enabled,
        affected: affected.toInt());
    lastSharingDecision = decision;
    if (!decision.recorded) throw const LabsApiException('BAD_RESPONSE');
    return decision.affected;
  }

  Future<LabTrend> fetchTrend(String resultId) =>
      _readAndRemember(_trendPath(resultId), _parseTrend, (t) => {
        'analyte_name': t.analyteName,
        'units': t.units,
        'points': [
          for (final p in t.points) {
            'report_id': p.reportId,
            'draw_date': p.drawDate,
            'result_literal': p.resultLiteral,
            'result_numeric': p.resultNumeric,
            'flag': p.flag?.wire,
            'units': p.units,
            'reference_interval': p.referenceInterval,
            'report_panel_names': p.reportPanelNames,
          },
        ],
      });

  static LabTrend _parseTrend(Map<String, dynamic> b) {
    final raw = b['points'];
    if (raw is! List) throw const LabsApiException('BAD_RESPONSE');
    final points = <LabTrendPoint>[];
    for (final p in raw) {
      final tp = LabTrendPoint.fromJson(p);
      if (tp == null) throw const LabsApiException('BAD_RESPONSE');
      points.add(tp);
    }
    points.sort((a, b) => a.drawDate.compareTo(b.drawDate));
    return LabTrend(
      analyteName: '${b['analyte_name'] ?? ''}',
      units: '${b['units'] ?? ''}',
      points: points,
    );
  }
}

const String labsSharingDefaultsMarker = 'labs_sharing_defaults_v1';

class LabsSharingDecision {
  final String channel;
  final bool enabled;
  final int affected;

  const LabsSharingDecision({
    required this.channel,
    required this.enabled,
    required this.affected,
  });

  String get marker => labsSharingDefaultsMarker;

  /// Whether this decision stands as recorded — evaluated through
  /// the runtime [marker] getter on the live bulk-call path and
  /// consumed by both bulk methods before they return (mirrors
  /// `LabsGateDecision.on`, the PR #248 shape whose string survived
  /// AOT in the shipped binary).
  ///
  /// MARKER FIX (Dec 5, 2026): this class's first shape fed
  /// [marker] only into [toString], which no live path calls, and
  /// [LabsApi.lastSharingDecision] was written but never read — so
  /// the AOT compiler tree-shook the string and the VC 100239 CI
  /// AAB's marker gate read 0 hits on every ABI while the feature
  /// itself was present (the labs_feature_v1 Attempt-2 failure mode
  /// exactly). The consumed [recorded] getter is the fix.
  bool get recorded => marker.isNotEmpty && affected >= 0;

  @override
  String toString() =>
      'LabsSharingDecision($marker channel=$channel enabled=$enabled affected=$affected)';
}

/// Ship marker for the Labs feature (PORT-PLAN §4.7): referenced by
/// the gate code below so it compiles into the shipped binary and can
/// be grepped from libapp.so to prove the feature is in a build.
///
/// MARKER FIX (Dec 4, 2026): a bare reference is NOT enough. The
/// previous shape — this top-level const's only use was
/// `labsFeatureMarker.isNotEmpty` in `LabsGate._decide` — is a
/// compile-time-known expression, so the AOT compiler const-folded
/// it and the string never materialized in libapp.so (HARBOR-SHIP
/// Attempt 2, Step 6: `labs_feature_v1` = 0 hits on every ABI in the
/// built VC 100235 AAB, while the Labs feature itself was present).
/// The marker now flows through [LabsGateDecision] — a runtime
/// instance getter + `toString()` interpolation on an object the
/// gate creates and stores on every decision — mirroring the
/// pattern that DID survive in the same binary for
/// `hr_chunked_read_v1` (1 hit per ABI): `HealthConnectService.
/// chunkedReadMarker` (health_connect_service.dart, a static const)
/// returned through the instance getter `HrWindowLedger.marker`
/// and interpolated in `HrWindowLedger.toString()`.
const String labsFeatureMarker = 'labs_feature_v1';

/// The outcome of one [LabsGate] decision: the resolved Labs
/// availability it was decided from, and the gate state it
/// produced. This is the Labs analogue of `HrWindowLedger` for the
/// chunked heart reader — a small runtime object created on the
/// shipped decision path, so its [marker] getter and [toString]
/// are runtime code, not const-foldable expressions.
///
/// FIELD NAME (pinned): [devAccess] keeps its original name — the
/// ship-marker guard (test/labs_marker_test.dart) pins this class's
/// shape. Since the Dec 7, 2026 split it records the RESOLVED Labs
/// availability (the pulled `labs_access` flag when the server
/// sends it, the `dev_access` fallback otherwise), not the raw dev
/// flag.
class LabsGateDecision {
  /// The resolved Labs availability this decision was made from
  /// (named `devAccess` for the pinned marker shape — see above).
  final bool devAccess;

  const LabsGateDecision({required this.devAccess});

  /// The feature that produced this decision — the ship marker,
  /// referenced here so the string is part of the shipped code
  /// path (binary marker gate). Mirrors `HrWindowLedger.marker`,
  /// which returns `HealthConnectService.chunkedReadMarker`.
  String get marker => labsFeatureMarker;

  /// The gate state: EXACTLY the pre-fix decision expression
  /// (`labsFeatureMarker.isNotEmpty && devAccess`), now evaluated
  /// through the runtime [marker] getter instead of directly on
  /// the const, so the AOT compiler cannot fold it away.
  bool get on => marker.isNotEmpty && devAccess;

  @override
  String toString() =>
      'LabsGateDecision($marker devAccess=$devAccess on=$on)';
}

/// Labs visibility gate (Dec 7, 2026: Labs is for every account).
/// Client side this is a DISPLAY gate only — the server gate
/// (jot-server src/middleware/labsAccess.js) is the real one.
///
/// GATE FIX (PORT-PLAN §3.1, Dec 4, 2026): the display gate is the
/// pulled server flag ONLY. The draft ALSO required the Lab
/// build flavor, which would have hidden Labs in the prod-flavor
/// internal build it ships in (com.notel.notel). No flavor
/// condition remains anywhere in this gate.
///
/// SPLIT (Dec 7, 2026): the pulled flag is now Labs' own
/// `labs_access` (server default TRUE for every account). Payloads
/// from an older server carry no `labs_access`; the gate then
/// falls back to the pre-split `dev_access` expression, so
/// behavior against an older server is exactly what it was.
/// The outcome of a pull-based gate revalidation (Dec 7, 2026,
/// the instant-paint fix). [on] / [off] are DEFINITIVE — a pull
/// body actually answered. [unknown] means no server answer
/// arrived (offline, failed pull): NOT a verdict, and paint
/// surfaces must leave whatever they already show standing.
enum LabsGateResolution { on, off, unknown }
abstract final class LabsGate {
  /// Test seam: when set, replaces the pulled-flag evaluation.
  static bool Function()? debugOverride;

  /// Test seam: when set, replaces [resolve]'s pull entirely.
  static Future<LabsGateResolution> Function()? debugResolveOverride;

  /// Test seam: when set, replaces the session-derived account
  /// identity used for the persisted verdict.
  static Future<String?> Function()? debugIdentityReader;

  /// The persisted-verdict store (display cache only — see
  /// [LabsGateVerdictStore]). Replaceable in tests.
  static LabsGateVerdictStore verdictStore =
      LabsGateVerdictStore.shared;

  /// The most recent gate decision, recorded on every [_decide]
  /// call (the [debugOverride] seam replaces the evaluation, so it
  /// does not record one). Storing the [LabsGateDecision] here is
  /// what keeps its runtime [LabsGateDecision.marker] path — and
  /// therefore the `labs_feature_v1` string — reachable from the
  /// shipped gate code, instead of const-folded away.
  static LabsGateDecision? lastDecision;

  static bool _decide(bool available, {bool definitive = false}) {
    // Route the decision through a runtime LabsGateDecision: its
    // marker getter + on getter + toString() carry the ship
    // marker through non-const-foldable runtime code (see
    // labsFeatureMarker). Decision semantics are unchanged. The
    // decision record's field keeps its pinned `devAccess` name;
    // it records the resolved availability (see LabsGateDecision).
    final decision = LabsGateDecision(devAccess: available);
    lastDecision = decision;
    final on = decision.on;
    LabsAiGuard.accountGateOn = on;
    if (definitive) {
      // Instant-paint fix (Dec 7, 2026): remember this verdict
      // for the display cache. Fire-and-forget and failure-
      // isolated — persistence must never break the gate.
      unawaited(_persistVerdict(on));
    }
    return on;
  }

  /// The account identity the persisted verdict is keyed by: the
  /// session's server user ID when the session carries one, else
  /// its email. Null when neither is readable (a pre-sign-in or
  /// storage-failure moment) — no identity, no persistence and
  /// no seeding: the gate behaves exactly as it did before the
  /// display cache existed.
  static Future<String?> _currentAccountIdentity() async {
    final reader = debugIdentityReader;
    if (reader != null) return reader();
    try {
      final session = SessionStore();
      final userId = await session.readUserId();
      if (userId != null && userId.isNotEmpty) return 'uid:$userId';
      final email = await session.readEmail();
      if (email != null && email.trim().isNotEmpty) {
        return 'email:${email.trim().toLowerCase()}';
      }
    } catch (_) {}
    return null;
  }

  static Future<void> _persistVerdict(bool on) async {
    try {
      final account = await _currentAccountIdentity();
      if (account == null) return;
      await verdictStore.record(account: account, on: on);
    } catch (_) {
      // Display cache only; the gate itself already decided.
    }
  }

  /// The persisted verdict for the signed-in account, or null
  /// when there is nothing usable (no record, a record belonging
  /// to a different account, or no readable identity). Paint
  /// surfaces seed from this; it is never an authorization and
  /// never an input to the gate's own decisions.
  static Future<bool?> cachedVerdict() async {
    try {
      final account = await _currentAccountIdentity();
      if (account == null) return null;
      return await verdictStore.readForAccount(account);
    } catch (_) {
      return null;
    }
  }

  /// Deletes the persisted verdict (logout / session expiry —
  /// the app flow also clears it beside the sync-pull cache
  /// invalidation, and SessionStore.clear() deletes the key).
  static Future<void> clearCachedVerdict() async {
    try {
      await verdictStore.clear();
    } catch (_) {}
  }

  /// For callers that already hold the pulled `dev_access` flag
  /// (Settings' SettingsProfileData.devAccess). A build-time
  /// evaluation of a flag the caller holds — NOT a recording
  /// decision: the same flag re-evaluates on every build, and a
  /// default-false `_data` before the first successful load is
  /// not a server verdict. (Settings records the definitive
  /// decision from the pull body itself, in its `_load`.)
  static bool enabledForDevAccess(bool devAccess) =>
      debugOverride?.call() ?? _decide(devAccess);

  /// For callers holding the parsed profile flags: the dedicated
  /// Labs availability wins when the pull carried it; [labsAccess]
  /// null (an older server) falls back to [devAccess], the
  /// pre-split behavior.
  static bool enabledForProfile({bool? labsAccess, required bool devAccess}) =>
      debugOverride?.call() ?? _decide(labsAccess ?? devAccess);

  /// [pullBody] is a GET /api/sync/pull body (or null). A non-null
  /// body is a DEFINITIVE decision — the server answered — and is
  /// persisted for the display cache. A null body is no answer at
  /// all: the gate still fails closed for THIS call, but nothing
  /// is persisted, so a transient failure can never overwrite a
  /// known verdict.
  static bool enabledForPull(Map<String, dynamic>? pullBody) {
    if (debugOverride != null) return debugOverride!.call();
    if (pullBody == null) return _decide(false);
    final profile = pullBody['profile'];
    final profileMap = profile is Map ? profile : const {};
    // The dedicated Labs flag decides when the payload carries it
    // (top level or inside `profile`, mirroring dev_access's two
    // homes) — including FALSE over a dev_access TRUE, matching the
    // server, which reads labs_access only.
    final labsAccess = pullBody['labs_access'] ?? profileMap['labs_access'];
    if (labsAccess != null) {
      return _decide(labsAccess == true, definitive: true);
    }
    return _decide(
      pullBody['dev_access'] == true || profileMap['dev_access'] == true,
      definitive: true,
    );
  }

  /// Convenience: reads the (TTL-cached) sync pull. False on any
  /// failure — Labs stays hidden rather than guessing.
  static Future<bool> isEnabled({TabsBackend? backend}) async {
    if (debugOverride != null) return debugOverride!.call();
    try {
      final body = await (backend ?? TabsBackend()).fetchSyncPull();
      return enabledForPull(body);
    } catch (_) {
      return _decide(false);
    }
  }

  /// The revalidation the instant-paint surfaces run after
  /// seeding from [cachedVerdict]: the same pull [isEnabled]
  /// reads, but tri-state — a definitive [LabsGateResolution.off]
  /// is distinguished from [LabsGateResolution.unknown] (no
  /// server answer), because only a definitive off may remove a
  /// tile the cache painted.
  static Future<LabsGateResolution> resolve(
      {TabsBackend? backend}) async {
    final resolveOverride = debugResolveOverride;
    if (resolveOverride != null) return resolveOverride();
    if (debugOverride != null) {
      return debugOverride!.call()
          ? LabsGateResolution.on
          : LabsGateResolution.off;
    }
    try {
      final body = await (backend ?? TabsBackend()).fetchSyncPull();
      if (body == null) {
        _decide(false);
        return LabsGateResolution.unknown;
      }
      return enabledForPull(body)
          ? LabsGateResolution.on
          : LabsGateResolution.off;
    } catch (_) {
      _decide(false);
      return LabsGateResolution.unknown;
    }
  }
}
