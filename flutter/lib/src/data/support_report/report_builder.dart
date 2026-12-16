import 'dart:math';

import 'package:tabs_lab/src/data/support_report/report_vocab.dart';

/// The allowlist builder (design §1.4, J-C 1): typed inputs → a map
/// with EXACTLY the wire-schema keys. Nothing else is reachable from
/// here. Its public API takes no free `String`: the only strings
/// enter through [ReportContext], whose constructor pattern-checks
/// each one (a mismatch becomes null), and [RequestId.tryParse].

/// Wire schema version.
const reportSchemaVersion = 1;

/// A server request id, only ever UUID-shaped (J-field 14).
class RequestId {
  final String value;
  const RequestId._(this.value);

  static final _uuid = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

  static RequestId? tryParse(String? raw) {
    final v = raw?.trim().toLowerCase();
    return v != null && _uuid.hasMatch(v) ? RequestId._(v) : null;
  }
}

/// Field 16 (present iff the kind is `sync_revert`). Counts are of
/// the app's own writes, never of anything the user tracks.
class RevertDetail {
  final RevertEntity entity;
  final RevertReason reason;
  final int msSinceWrite;
  final int pending;
  const RevertDetail({
    required this.entity,
    required this.reason,
    required this.msSinceWrite,
    required this.pending,
  });
}

/// One breadcrumb as it leaves the ring buffer: whole seconds before
/// the failure, no wall-clock time.
class CrumbEntry {
  final Crumb crumb;
  final int secondsBefore;
  final bool ok;
  const CrumbEntry(this.crumb, this.secondsBefore, this.ok);
}

/// What failed: typed values only.
class FailureInput {
  final Operation operation;
  final FailureKind kind;
  final ClientErrorCode? errorCode;
  final ErrorClass? errorClass;

  /// The OBSERVED transport status; never inferred from [serverCode].
  final int? httpStatus;
  final ServerCode? serverCode;
  final int? durationMs;
  final RequestId? requestId;
  final int attempts;
  final RevertDetail? revert;
  final AuthState authState;

  /// H3: one report per (operation, status, serverCode) per 24 h.
  final bool dedupe24h;

  const FailureInput({
    required this.operation,
    required this.kind,
    this.errorCode,
    this.errorClass,
    this.httpStatus,
    this.serverCode,
    this.durationMs,
    this.requestId,
    this.attempts = 0,
    this.revert,
    this.authState = AuthState.signedIn,
    this.dedupe24h = false,
  });
}

/// Device/app context, captured once at init (nulls are legal until
/// it finishes). Every string is pattern-checked here.
class ReportContext {
  final String? platform;
  final String? appVersion;
  final String? appBuild;
  final String? osVersion;
  final String? deviceModel;
  final String installId;
  final Reachability reachability;
  final Transport transport;
  final AppState appState;

  static final _appPattern = RegExp(r'^[0-9A-Za-z.+-]{1,20}$');
  static final _osPattern = RegExp(r'^[0-9.]{1,12}$');
  static final _modelPattern = RegExp(r'^[A-Za-z0-9 ,._()+-]{1,40}$');

  static String? _check(String? v, RegExp p) =>
      v != null && p.hasMatch(v) ? v : null;

  ReportContext({
    required String? platform,
    String? appVersion,
    String? appBuild,
    String? osVersion,
    String? deviceModel,
    required this.installId,
    this.reachability = Reachability.unknown,
    this.transport = Transport.unknown,
    this.appState = AppState.foreground,
  })  : platform =
            platform == 'ios' || platform == 'android' ? platform : null,
        appVersion = _check(appVersion, _appPattern),
        appBuild = _check(appBuild, _appPattern),
        osVersion = _check(osVersion, _osPattern),
        deviceModel = _check(deviceModel, _modelPattern);
}

/// Crockford base32 (no I, L, O, U).
const _crockford = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// `XXXXXXXX` → `XXXX-XXXX` for display.
String displayRef(String ref) =>
    ref.length == 8 ? '${ref.substring(0, 4)}-${ref.substring(4)}' : ref;

/// Value kinds of the const schema table.
enum _T { v, platform, app, os, model, isoSecond, offset, uuid, uuidOrNull,
  operation, errorClass, errorCode, status, serverCode, reachability,
  transport, breadcrumbs, ref, failureKind, intOrNull, attempts, revert,
  authState, appState }

/// The wire schema (v1): every key and its value kind. `revert` is
/// handled separately (present iff `failure_kind == sync_revert`).
const Map<String, _T> _schema = {
  'v': _T.v,
  'app_version': _T.app,
  'app_build': _T.app,
  'platform': _T.platform,
  'os_version': _T.os,
  'device_model': _T.model,
  'failed_at': _T.isoSecond,
  'utc_offset_min': _T.offset,
  'install_id': _T.uuid,
  'operation': _T.operation,
  'error_class': _T.errorClass,
  'error_code': _T.errorCode,
  'http_status': _T.status,
  'server_code': _T.serverCode,
  'reachability': _T.reachability,
  'transport': _T.transport,
  'breadcrumbs': _T.breadcrumbs,
  'ref': _T.ref,
  'failure_kind': _T.failureKind,
  'duration_ms': _T.intOrNull,
  'request_id': _T.uuidOrNull,
  'attempts': _T.attempts,
  'revert': _T.revert,
  'auth_state': _T.authState,
  'app_state': _T.appState,
};

/// Every key the schema allows, for tests and the server fixture.
Set<String> get reportSchemaKeys => _schema.keys.toSet();

class ReportBuilder {
  final Random _random;
  final DateTime Function() _now;

  ReportBuilder({Random? random, DateTime Function()? now})
      : _random = random ?? Random.secure(),
        _now = now ?? DateTime.now;

  /// Builds the report, or null when ANY value fails the schema — a
  /// null build means no report, never a partial one.
  Map<String, Object?>? build(
    FailureInput input,
    ReportContext context, {
    List<CrumbEntry> breadcrumbs = const [],
  }) {
    final local = _now();
    final utc = local.toUtc();
    final failedAt = DateTime.utc(
        utc.year, utc.month, utc.day, utc.hour, utc.minute, utc.second);
    final map = <String, Object?>{
      'v': reportSchemaVersion,
      'app_version': context.appVersion,
      'app_build': context.appBuild,
      'platform': context.platform,
      'os_version': context.osVersion,
      'device_model': context.deviceModel,
      'failed_at': '${failedAt.toIso8601String().substring(0, 19)}Z',
      'utc_offset_min': local.timeZoneOffset.inMinutes,
      'install_id': context.installId,
      'operation': input.operation.wire,
      'error_class': input.errorClass?.wire,
      'error_code': input.errorCode?.wire,
      'http_status': input.httpStatus,
      'server_code': input.serverCode?.wire,
      'reachability': context.reachability.wire,
      'transport': context.transport.wire,
      'breadcrumbs': [
        for (final c in breadcrumbs.take(20))
          {'a': c.crumb.wire, 's': c.secondsBefore, 'o': c.ok ? 'ok' : 'failed'},
      ],
      'ref': newRef(),
      'failure_kind': input.kind.wire,
      'duration_ms': input.durationMs,
      'request_id': input.requestId?.value,
      'attempts': input.attempts,
      if (input.revert case final r?)
        'revert': {
          'entity': r.entity.wire,
          'reason': r.reason.wire,
          'ms_since_write': r.msSinceWrite,
          'pending': r.pending,
        },
      'auth_state': input.authState.wire,
      'app_state': context.appState.wire,
    };
    return validate(map) ? map : null;
  }

  /// 8 Crockford base32 chars (40 bits) from the secure RNG; stored
  /// without the dash.
  String newRef() =>
      String.fromCharCodes(List.generate(8, (_) => _crockford.codeUnitAt(_random.nextInt(32))));

  static final _uuidPattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  static final _isoPattern =
      RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$');
  static final _refPattern = RegExp('^[$_crockford]{8}\$');

  /// Validates an assembled map against the const schema table: the
  /// exact key set, every value's kind and vocabulary.
  static bool validate(Map<String, Object?> map) {
    final isRevert = map['failure_kind'] == FailureKind.syncRevert.wire;
    final expected = _schema.keys.where((k) => k != 'revert' || isRevert);
    if (map.length != expected.length) return false;
    for (final key in expected) {
      if (!map.containsKey(key)) return false;
      if (!_valid(_schema[key]!, map[key])) return false;
    }
    return true;
  }

  static bool _inVocab(String vocab, Object? v) =>
      v is String && wireVocab[vocab]!.contains(v);

  static bool _nullOr(Object? v, bool Function(Object) ok) =>
      v == null || ok(v);

  static bool _matches(Object? v, RegExp p) => v is String && p.hasMatch(v);

  static bool _valid(_T t, Object? v) {
    switch (t) {
      case _T.v:
        return v == reportSchemaVersion;
      case _T.platform:
        return _inVocab('platform', v);
      case _T.app:
        return _nullOr(v, (x) => _matches(x, ReportContext._appPattern));
      case _T.os:
        return _nullOr(v, (x) => _matches(x, ReportContext._osPattern));
      case _T.model:
        return _nullOr(v, (x) => _matches(x, ReportContext._modelPattern));
      case _T.isoSecond:
        return _matches(v, _isoPattern);
      case _T.offset:
        return v is int && v >= -720 && v <= 840;
      case _T.uuid:
        return _matches(v, _uuidPattern);
      case _T.uuidOrNull:
        return _nullOr(v, (x) => _matches(x, _uuidPattern));
      case _T.operation:
        return _inVocab('operation', v);
      case _T.errorClass:
        return _nullOr(v, (x) => _inVocab('error_class', x));
      case _T.errorCode:
        return _nullOr(v, (x) => _inVocab('error_code', x));
      case _T.status:
        return _nullOr(v, (x) => x is int && x >= 100 && x <= 599);
      case _T.serverCode:
        return _nullOr(v, (x) => _inVocab('server_code', x));
      case _T.reachability:
        return _inVocab('reachability', v);
      case _T.transport:
        return _inVocab('transport', v);
      case _T.breadcrumbs:
        return v is List &&
            v.length <= 20 &&
            v.every((c) =>
                c is Map &&
                c.length == 3 &&
                _inVocab('crumb', c['a']) &&
                c['s'] is int &&
                (c['s'] as int) >= 0 &&
                (c['s'] as int) <= 900 &&
                _inVocab('crumb_outcome', c['o']));
      case _T.ref:
        return _matches(v, _refPattern);
      case _T.failureKind:
        return _inVocab('failure_kind', v);
      case _T.intOrNull:
        return _nullOr(v, (x) => x is int && x >= 0);
      case _T.attempts:
        return v is int && v >= 0;
      case _T.revert:
        return v is Map &&
            v.length == 4 &&
            _inVocab('revert_entity', v['entity']) &&
            _inVocab('revert_reason', v['reason']) &&
            v['ms_since_write'] is int &&
            (v['ms_since_write'] as int) >= 0 &&
            v['pending'] is int &&
            (v['pending'] as int) >= 0;
      case _T.authState:
        return _inVocab('auth_state', v);
      case _T.appState:
        return _inVocab('app_state', v);
    }
  }
}
