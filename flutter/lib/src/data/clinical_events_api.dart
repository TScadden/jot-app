import 'dart:convert';

import 'health_record_models.dart';
import 'health_records_repository.dart';
import 'patterns_cache_session.dart';
import 'tabs_backend.dart';

/// Exact draft server contract; no fallback to notes, appointments or logs.
/// Successful grant GET on the verified owner route is also feature discovery.
class ClinicalEventsApi extends HealthRecordsRepository {
  static const _path = '/api/clinical-events';
  final TabsBackend _backend;
  final ({String owner, int generation}) _session;
  final bool _ownsBackend;
  bool _active = true;
  bool _fresh = false;
  ClinicalMcpGrant? _grant;
  final _records = <String, HealthRecord>{};
  String? _pendingCreate;
  bool _writing = false;

  ClinicalEventsApi._(this._backend, this._session, this._ownsBackend) {
    PatternsCacheSession.authChanges.addListener(invalidate);
  }

  /// No owner, unavailable, unverified, undeployed route: no tool tile.
  static Future<ClinicalEventsApi?> connect({
    TabsBackend? backend,
    String? expectedOwner,
  }) async {
    final service = backend ?? TabsBackend();
    ClinicalEventsApi? api;
    try {
      final session = await service.captureClinicalSession();
      if (session == null ||
          (expectedOwner != null &&
              session.owner != expectedOwner.trim().toLowerCase())) {
        if (backend == null) service.close();
        return null;
      }
      api = ClinicalEventsApi._(service, session, backend == null);
      await api.readGrant();
      if (!api.active) {
        api.dispose();
        return null;
      }
      return api;
    } catch (_) {
      if (api != null) {
        api.dispose();
      } else if (backend == null) {
        service.close();
      }
      return null;
    }
  }

  @override
  bool get active => _active;

  @override
  bool get supportsIdentityPreservation =>
      _active && _grant?.identityPreservationSupported == true;

  void invalidate() {
    if (!_active) return;
    _active = false;
    _fresh = false;
    _grant = null;
    _pendingCreate = null;
    _records.clear();
    notifyListeners();
  }

  Future<void> _checkOwner() async {
    if (!_active) throw const ClinicalEventException('session');
    try {
      final current = await _backend.captureClinicalSession();
      if (!_active || current != _session) {
        invalidate();
        throw const ClinicalEventException('session');
      }
    } catch (_) {
      invalidate();
      throw const ClinicalEventException('session');
    }
  }

  Future<({int status, Map<String, dynamic> body})> _call(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    await _checkOwner();
    final reply = await _backend.clinicalEventsJsonRequest(
      method,
      path,
      generation: _session.generation,
      body: body,
    );
    await _checkOwner(); // late responses from departed owners are discarded.
    if (reply == null) throw const ClinicalEventException('transport');
    final status = reply.status;
    if (status == 401 || status == 403) {
      invalidate();
      throw const ClinicalEventException('session');
    }
    if (status == 409) throw const ClinicalEventException('conflict');
    if (status == 404) throw const ClinicalEventException('not_found');
    if (status == 400) throw const ClinicalEventException('invalid');
    if (status >= 500) throw const ClinicalEventException('transport');
    if ((status != 200 && status != 201) || reply.body == null) {
      throw const ClinicalEventException('bad_response');
    }
    return (status: status, body: reply.body!);
  }

  static String _id(String id) => Uri.encodeComponent(id);

  @override
  Future<HealthRecordsSnapshot> read() async {
    _fresh = false;
    final rows = <String, HealthRecord>{};
    const limit = 200;
    try {
      for (var page = 0; page < 100; page++) {
        final reply = await _call(
          'GET',
          '$_path?limit=$limit&offset=${page * limit}',
        );
        final raw = reply.body['events'];
        if (reply.status != 200 ||
            raw is! List ||
            raw.length > limit ||
            reply.body['count'] != raw.length) {
          throw const ClinicalEventException('bad_response');
        }
        for (final item in raw) {
          final record = HealthRecord.fromJson(item);
          if (rows.containsKey(record.id)) {
            // Concurrent offset changes: fail, never pretend partial list is fresh.
            throw const ClinicalEventException('conflict');
          }
          rows[record.id] = record;
        }
        if (raw.length < limit) {
          await _checkOwner();
          _records
            ..clear()
            ..addAll(rows);
          _fresh = true;
          return HealthRecordsSnapshot(
            records: rows.values,
            freshness: HealthRecordsFreshness.live,
            asOf: DateTime.now(),
          );
        }
      }
      throw const ClinicalEventException('too_many');
    } on ClinicalEventException {
      rethrow;
    } catch (_) {
      throw const ClinicalEventException('bad_response');
    }
  }

  Future<void> _write(Future<void> Function() action) async {
    if (_writing) throw const ClinicalEventException('busy');
    _writing = true;
    try {
      await action();
    } finally {
      _writing = false;
      _fresh = false;
    }
  }

  @override
  Future<void> create(HealthRecordDraft draft) => _write(() async {
    final payload = draft.toPayload();
    final frozen = jsonEncode(payload);
    // Retry only the same explicitly confirmed immutable payload and UUID.
    // No automatic retry/queued record or fresh creation from stale data.
    if (!_fresh && _pendingCreate != frozen) {
      throw const ClinicalEventException('stale');
    }
    _pendingCreate = frozen;
    try {
      final reply = await _call('POST', _path, body: payload);
      final result = HealthRecord.fromJson(reply.body['event']);
      if (result.event.clientEventId != draft.clientEventId ||
          (reply.status == 201 && reply.body['replayed'] != false) ||
          (reply.status == 200 && reply.body['replayed'] != true)) {
        throw const ClinicalEventException('bad_response');
      }
      _pendingCreate = null;
    } on ClinicalEventException catch (error) {
      if (error.code == 'bad_response') {
        throw const ClinicalEventException('transport');
      }
      if (!error.uncertain) _pendingCreate = null;
      rethrow;
    } catch (_) {
      // A malformed success may have committed; do not substitute a new id.
      throw const ClinicalEventException('transport');
    }
  });

  @override
  Future<void> update(HealthRecord record, HealthRecordDraft draft) =>
      _write(() async {
        final stored = _records[record.id];
        if (!_fresh ||
            stored == null ||
            stored.revision != record.revision ||
            !stored.canEditWith(supportsIdentityPreservation) ||
            draft.clientEventId != stored.event.clientEventId ||
            draft.providerLabel != null ||
            draft.facilityLabel != null) {
          throw const ClinicalEventException('stale');
        }
        // PATCH v1 ignored unknown flags, so require an affirmative capability
        // and revalidate it live before ever submitting an identity edit.
        if (stored.hasIdentity) {
          final grant = await readGrant();
          if (!grant.identityPreservationSupported) {
            throw const ClinicalEventException('identity_unsupported');
          }
        }
        final reply = await _call(
          'PATCH',
          '$_path/${_id(record.id)}',
          body: {
            ...draft.toPayload(create: false),
            'revision': stored.revision,
            if (stored.hasProviderIdentity) 'preserve_provider_identity': true,
            if (stored.hasFacilityIdentity) 'preserve_facility_identity': true,
          },
        );
        final updated = HealthRecord.fromJson(reply.body['event']);
        if (updated.id != record.id ||
            updated.revision != record.revision + 1 ||
            updated.event.clientEventId != record.event.clientEventId ||
            updated.hasProviderIdentity != stored.hasProviderIdentity ||
            updated.hasFacilityIdentity != stored.hasFacilityIdentity ||
            updated.privateProviderLabel != stored.privateProviderLabel ||
            updated.privateFacilityLabel != stored.privateFacilityLabel) {
          throw const ClinicalEventException('bad_response');
        }
      });

  @override
  Future<void> delete(HealthRecord record) => _write(() async {
    if (!_fresh || _records[record.id]?.revision != record.revision) {
      throw const ClinicalEventException('stale');
    }
    final reply = await _call(
      'DELETE',
      '$_path/${_id(record.id)}',
      body: {'revision': record.revision},
    );
    if (reply.body['deleted'] != true ||
        reply.body['revision'] != record.revision + 1) {
      throw const ClinicalEventException('bad_response');
    }
  });

  @override
  Future<ClinicalMcpGrant> readGrant() async {
    _grant = null;
    final reply = await _call('GET', '$_path/mcp-grant');
    return _grant = ClinicalMcpGrant.fromJson(reply.body);
  }

  @override
  Future<ClinicalMcpGrant> setGrant(bool enabled) async {
    if (_grant == null || _writing) throw const ClinicalEventException('stale');
    _writing = true;
    final before = _grant!;
    _grant = null;
    try {
      final reply = await _call(
        'PUT',
        '$_path/mcp-grant',
        body: {'enabled': enabled},
      );
      final next = ClinicalMcpGrant.fromJson(reply.body);
      if (next.enabled != enabled || next.version <= before.version) {
        throw const ClinicalEventException('bad_response');
      }
      return _grant = next;
    } finally {
      _writing = false;
    }
  }

  @override
  void dispose() {
    PatternsCacheSession.authChanges.removeListener(invalidate);
    invalidate();
    if (_ownsBackend) _backend.close();
    super.dispose();
  }
}
