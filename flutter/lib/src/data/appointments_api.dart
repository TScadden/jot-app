import 'dart:convert';

import 'appointment_models.dart';
import 'appointments_repository.dart';
import 'health_record_models.dart';
import 'health_records_repository.dart';
import 'patterns_cache_session.dart';
import 'tabs_backend.dart';

/// Server-backed Appointments (upcoming care) for the Health Records
/// screen. Same session discipline as [ClinicalEventsApi]: one
/// instance per authenticated generation, every failure visible, no
/// guessed empty list.
///
/// Appointments live on the server rather than on the device so the
/// owner's own AI (MCP) can read them with `get_appointments` — the
/// same route this class writes. See
/// /mnt/project-files/appointments/server/appointments-endpoint.md
/// for the route contract.
class AppointmentsApi extends AppointmentsRepository {
  static const _path = '/api/appointments';
  final TabsBackend _backend;
  final ({String owner, int generation}) _session;
  final bool _ownsBackend;
  bool _active = true;
  bool _fresh = false;
  final _rows = <String, Appointment>{};
  final _dismissed = <String>{};
  String? _pendingCreate;
  bool _writing = false;

  AppointmentsApi._(this._backend, this._session, this._ownsBackend) {
    PatternsCacheSession.authChanges.addListener(invalidate);
  }

  /// Null when there is no verified owner or the route is not
  /// deployed, which keeps the Appointments section hidden instead of
  /// showing an empty one.
  static Future<AppointmentsApi?> connect({
    TabsBackend? backend,
    String? expectedOwner,
  }) async {
    final service = backend ?? TabsBackend();
    AppointmentsApi? api;
    try {
      final session = await service.captureClinicalSession();
      if (session == null ||
          (expectedOwner != null &&
              session.owner != expectedOwner.trim().toLowerCase())) {
        if (backend == null) service.close();
        return null;
      }
      api = AppointmentsApi._(service, session, backend == null);
      await api.read();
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

  void invalidate() {
    if (!_active) return;
    _active = false;
    _fresh = false;
    _pendingCreate = null;
    _rows.clear();
    _dismissed.clear();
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
    final reply = await _backend.appointmentsJsonRequest(
      method,
      path,
      generation: _session.generation,
      body: body,
    );
    await _checkOwner(); // late replies from a departed owner are discarded.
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
  Future<AppointmentsSnapshot> read() async {
    _fresh = false;
    final rows = <String, Appointment>{};
    final dismissed = <String>{};
    const limit = 200;
    try {
      for (var page = 0; page < 100; page++) {
        final reply = await _call(
          'GET',
          '$_path?limit=$limit&offset=${page * limit}',
        );
        final raw = reply.body['appointments'];
        final keys = reply.body['dismissed_keys'];
        if (reply.status != 200 ||
            raw is! List ||
            raw.length > limit ||
            reply.body['count'] != raw.length ||
            keys is! List) {
          throw const ClinicalEventException('bad_response');
        }
        for (final key in keys) {
          if (key is! String || key.isEmpty) {
            throw const ClinicalEventException('bad_response');
          }
          dismissed.add(key);
        }
        for (final item in raw) {
          final row = Appointment.fromJson(item);
          if (rows.containsKey(row.id)) {
            throw const ClinicalEventException('conflict');
          }
          rows[row.id] = row;
        }
        if (raw.length < limit) {
          await _checkOwner();
          _rows
            ..clear()
            ..addAll(rows);
          _dismissed
            ..clear()
            ..addAll(dismissed);
          _fresh = true;
          return AppointmentsSnapshot(
            appointments: rows.values,
            dismissedKeys: dismissed,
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
  Future<void> create(AppointmentDraft draft) => _write(() async {
    final payload = draft.toPayload();
    final frozen = jsonEncode(payload);
    if (!_fresh && _pendingCreate != frozen) {
      throw const ClinicalEventException('stale');
    }
    _pendingCreate = frozen;
    try {
      final reply = await _call('POST', _path, body: payload);
      final result = Appointment.fromJson(reply.body['appointment']);
      if (result.appointment.clientAppointmentId != draft.clientAppointmentId) {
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
      // A malformed success may already have committed; keep the key.
      throw const ClinicalEventException('transport');
    }
  });

  @override
  Future<void> update(Appointment appointment, AppointmentDraft draft) =>
      _write(() async {
        final stored = _rows[appointment.id];
        if (!_fresh ||
            stored == null ||
            stored.revision != appointment.revision ||
            draft.clientAppointmentId !=
                stored.appointment.clientAppointmentId) {
          throw const ClinicalEventException('stale');
        }
        final reply = await _call(
          'PATCH',
          '$_path/${_id(appointment.id)}',
          body: {
            ...draft.toPayload(create: false),
            'revision': stored.revision,
          },
        );
        final updated = Appointment.fromJson(reply.body['appointment']);
        if (updated.id != appointment.id ||
            updated.revision != appointment.revision + 1) {
          throw const ClinicalEventException('bad_response');
        }
      });

  @override
  Future<void> dismiss(Appointment appointment) => _write(() async {
    if (!_fresh || _rows[appointment.id]?.revision != appointment.revision) {
      throw const ClinicalEventException('stale');
    }
    final reply = await _call(
      'DELETE',
      '$_path/${_id(appointment.id)}',
      body: {'revision': appointment.revision, 'dismiss': true},
    );
    if (reply.body['deleted'] != true ||
        reply.body['dismissed_key'] !=
            appointment.appointment.clientAppointmentId) {
      throw const ClinicalEventException('bad_response');
    }
  });

  @override
  void dispose() {
    PatternsCacheSession.authChanges.removeListener(invalidate);
    invalidate();
    if (_ownsBackend) _backend.close();
    super.dispose();
  }
}
