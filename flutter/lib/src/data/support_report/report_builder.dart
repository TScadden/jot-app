import '../uuid_v4.dart';
import 'breadcrumbs.dart';
import 'report_vocab.dart';

/// Wire schema version (design section 1.4).
const int reportSchemaVersion = 1;

enum _FieldKind {
  schemaVersion,
  patternString,
  enumString,
  integer,
  breadcrumbs,
  revert,
}

class _FieldSpec {
  const _FieldSpec({
    required this.kind,
    this.nullable = false,
    this.optional = false,
    this.allowedValues,
    this.pattern,
    this.minInt,
    this.maxInt,
  });

  final _FieldKind kind;
  final bool nullable;
  final bool optional;
  final Set<String>? allowedValues;
  final String? pattern;
  final int? minInt;
  final int? maxInt;
}

/// Const schema table governing the exact wire key set and value rules
/// (SPEC-P3-DESIGN.md Chapter 2 & Chapter 3 section 1.4).
const Map<String, _FieldSpec> _reportWireSchema = {
  'v': _FieldSpec(kind: _FieldKind.schemaVersion),
  'app_version': _FieldSpec(
    kind: _FieldKind.patternString,
    nullable: true,
    pattern: r'^[0-9A-Za-z.+-]{1,20}$',
  ),
  'app_build': _FieldSpec(
    kind: _FieldKind.patternString,
    nullable: true,
    pattern: r'^[0-9A-Za-z.+-]{1,20}$',
  ),
  'platform': _FieldSpec(
    kind: _FieldKind.enumString,
    allowedValues: ReportPlatform.wireValues,
  ),
  'os_version': _FieldSpec(
    kind: _FieldKind.patternString,
    nullable: true,
    pattern: r'^[0-9.]{1,12}$',
  ),
  'device_model': _FieldSpec(
    kind: _FieldKind.patternString,
    nullable: true,
    pattern: r'^[A-Za-z0-9 ,._()+-]{1,40}$',
  ),
  'failed_at': _FieldSpec(
    kind: _FieldKind.patternString,
    pattern: r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$',
  ),
  'utc_offset_min': _FieldSpec(
    kind: _FieldKind.integer,
    minInt: -720,
    maxInt: 840,
  ),
  'install_id': _FieldSpec(
    kind: _FieldKind.patternString,
    pattern: r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  ),
  'operation': _FieldSpec(
    kind: _FieldKind.enumString,
    allowedValues: Operation.wireValues,
  ),
  'error_class': _FieldSpec(
    kind: _FieldKind.enumString,
    nullable: true,
    allowedValues: ErrorClass.wireValues,
  ),
  'error_code': _FieldSpec(
    kind: _FieldKind.enumString,
    nullable: true,
    allowedValues: ClientErrorCode.wireValues,
  ),
  'http_status': _FieldSpec(
    kind: _FieldKind.integer,
    nullable: true,
    minInt: 100,
    maxInt: 599,
  ),
  'server_code': _FieldSpec(
    kind: _FieldKind.enumString,
    nullable: true,
    allowedValues: ServerCode.wireValues,
  ),
  'reachability': _FieldSpec(
    kind: _FieldKind.enumString,
    allowedValues: Reachability.wireValues,
  ),
  'transport': _FieldSpec(
    kind: _FieldKind.enumString,
    allowedValues: Transport.wireValues,
  ),
  'breadcrumbs': _FieldSpec(kind: _FieldKind.breadcrumbs),
  'ref': _FieldSpec(
    kind: _FieldKind.patternString,
    pattern: r'^[0-9A-HJKMNP-TV-Z]{8}$',
  ),
  'failure_kind': _FieldSpec(
    kind: _FieldKind.enumString,
    allowedValues: FailureKind.wireValues,
  ),
  'duration_ms': _FieldSpec(
    kind: _FieldKind.integer,
    nullable: true,
    minInt: 0,
  ),
  'request_id': _FieldSpec(
    kind: _FieldKind.patternString,
    nullable: true,
    pattern: r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  ),
  'attempts': _FieldSpec(
    kind: _FieldKind.integer,
    minInt: 0,
  ),
  'revert': _FieldSpec(
    kind: _FieldKind.revert,
    optional: true,
  ),
  'auth_state': _FieldSpec(
    kind: _FieldKind.enumString,
    allowedValues: AuthState.wireValues,
  ),
  'app_state': _FieldSpec(
    kind: _FieldKind.enumString,
    allowedValues: AppState.wireValues,
  ),
};

/// Exact set of all wire keys permitted in a v1 support report.
const Set<String> reportWireSchemaKeys = {
  'v',
  'app_version',
  'app_build',
  'platform',
  'os_version',
  'device_model',
  'failed_at',
  'utc_offset_min',
  'install_id',
  'operation',
  'error_class',
  'error_code',
  'http_status',
  'server_code',
  'reachability',
  'transport',
  'breadcrumbs',
  'ref',
  'failure_kind',
  'duration_ms',
  'request_id',
  'attempts',
  'revert',
  'auth_state',
  'app_state',
};

/// Sync-revert detail (Juno field 16). Present iff `failure_kind == sync_revert`.
class RevertDetail {
  const RevertDetail({
    required this.entity,
    required this.reason,
    required this.msSinceWrite,
    required this.pending,
  });

  final RevertEntity entity;
  final RevertReason reason;
  final int msSinceWrite;
  final int pending;

  Map<String, Object> toWire() => <String, Object>{
        'entity': entity.wire,
        'reason': reason.wire,
        'ms_since_write': msSinceWrite,
        'pending': pending,
      };
}

/// Typed per-failure input supplied by call sites.
/// Takes ONLY closed enums, ints, [DateTime], and validated typed IDs —
/// never any raw string or user content.
class FailureInput {
  const FailureInput({
    required this.operation,
    required this.failureKind,
    required this.errorClass,
    required this.errorCode,
    required this.attempts,
    required this.failedAt,
    this.httpStatus,
    this.serverCode,
    this.durationMs,
    this.requestId,
    this.revert,
    this.utcOffsetMin,
  });

  final Operation operation;
  final FailureKind failureKind;
  final ErrorClass errorClass;
  final ClientErrorCode errorCode;
  final int? httpStatus;
  final ServerCode? serverCode;
  final int? durationMs;
  final RequestId? requestId;
  final int attempts;
  final RevertDetail? revert;
  final DateTime failedAt;
  final int? utcOffsetMin;
}

/// Cached device/app/runtime context assembled by the reporter.
/// The two platform strings ([osVersion], [deviceModel]) plus [appVersion]
/// and [appBuild] are pattern-checked against the const schema table.
class ReportContext {
  const ReportContext({
    required this.platform,
    required this.installId,
    required this.reachability,
    required this.transport,
    required this.authState,
    required this.appState,
    this.appVersion,
    this.appBuild,
    this.osVersion,
    this.deviceModel,
  });

  final String? appVersion;
  final String? appBuild;
  final ReportPlatform platform;
  final String? osVersion;
  final String? deviceModel;
  final String installId;
  final Reachability reachability;
  final Transport transport;
  final AuthState authState;
  final AppState appState;
}

/// Allowlist builder and strict schema validator for v1 support reports.
class ReportBuilder {
  ReportBuilder._();

  static final RegExp _deviceModelPattern = RegExp(r'^[A-Za-z0-9 ,._()+-]{1,40}$');
  static final Map<String, RegExp> _compiledPatterns = <String, RegExp>{};

  static RegExp _patternFor(String source) {
    return _compiledPatterns.putIfAbsent(source, () => RegExp(source));
  }

  /// Formats a [DateTime] in UTC at whole-second ISO 8601 precision (`Z`).
  static String formatUtcSeconds(DateTime dt) {
    final u = dt.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    String four(int n) => n.toString().padLeft(4, '0');
    return '${four(u.year)}-${two(u.month)}-${two(u.day)}'
        'T${two(u.hour)}:${two(u.minute)}:${two(u.second)}Z';
  }

  /// Builds a fixed-key wire map from typed inputs and validates it against
  /// [_reportWireSchema]. Returns `null` on any mismatch.
  static Map<String, Object?>? build({
    required FailureInput input,
    required ReportContext context,
    required ReportRef ref,
    required List<BreadcrumbEntry> breadcrumbs,
  }) {
    if (!isUuidV4(context.installId)) return null;

    // Design section 1.4: device_model pattern `^[A-Za-z0-9 ,._()+-]{1,40}$`,
    // otherwise null.
    final sanitizedModel = context.deviceModel != null &&
            _deviceModelPattern.hasMatch(context.deviceModel!)
        ? context.deviceModel
        : null;

    final utcOffsetMin = input.utcOffsetMin ?? input.failedAt.timeZoneOffset.inMinutes;

    final map = <String, Object?>{
      'v': reportSchemaVersion,
      'app_version': context.appVersion,
      'app_build': context.appBuild,
      'platform': context.platform.wire,
      'os_version': context.osVersion,
      'device_model': sanitizedModel,
      'failed_at': formatUtcSeconds(input.failedAt),
      'utc_offset_min': utcOffsetMin,
      'install_id': context.installId,
      'operation': input.operation.wire,
      'error_class': input.errorClass.wire,
      'error_code': input.errorCode.wire,
      'http_status': input.httpStatus,
      'server_code': input.serverCode?.wire,
      'reachability': context.reachability.wire,
      'transport': context.transport.wire,
      'breadcrumbs': breadcrumbs.map((b) => b.toWire()).toList(growable: false),
      'ref': ref.wire,
      'failure_kind': input.failureKind.wire,
      'duration_ms': input.durationMs,
      'request_id': input.requestId?.wire,
      'attempts': input.attempts,
      if (input.revert != null) 'revert': input.revert!.toWire(),
      'auth_state': context.authState.wire,
      'app_state': context.appState.wire,
    };

    if (!validate(map)) return null;
    return map;
  }

  /// Validates an assembled wire map against [_reportWireSchema].
  /// Rejects unknown keys, missing required keys, invalid types/patterns/enums,
  /// >20 breadcrumbs, and any violation of the `revert` <-> `sync_revert` rule.
  static bool validate(Map<String, Object?> payload) {
    // 1. Reject any key not in the allowlist schema.
    for (final key in payload.keys) {
      if (!_reportWireSchema.containsKey(key)) return false;
    }

    // 2. Enforce revert presence iff failure_kind == 'sync_revert'.
    final failureKind = payload['failure_kind'];
    final isSyncRevert = failureKind == FailureKind.syncRevert.wire;
    final hasRevert = payload.containsKey('revert');
    if (isSyncRevert && !hasRevert) return false;
    if (!isSyncRevert && hasRevert) return false;

    // 3. Validate every schema field.
    for (final entry in _reportWireSchema.entries) {
      final key = entry.key;
      final spec = entry.value;
      if (!payload.containsKey(key)) {
        if (spec.optional) continue;
        return false;
      }

      final value = payload[key];
      if (value == null) {
        if (spec.nullable) continue;
        return false;
      }

      switch (spec.kind) {
        case _FieldKind.schemaVersion:
          if (value != reportSchemaVersion) return false;
          break;
        case _FieldKind.patternString:
          if (value is! String) return false;
          if (!_patternFor(spec.pattern!).hasMatch(value)) return false;
          break;
        case _FieldKind.enumString:
          if (value is! String) return false;
          if (!spec.allowedValues!.contains(value)) return false;
          break;
        case _FieldKind.integer:
          if (value is! int) return false;
          if (spec.minInt != null && value < spec.minInt!) return false;
          if (spec.maxInt != null && value > spec.maxInt!) return false;
          break;
        case _FieldKind.breadcrumbs:
          if (!_validateBreadcrumbs(value)) return false;
          break;
        case _FieldKind.revert:
          if (!_validateRevert(value)) return false;
          break;
      }
    }

    return true;
  }

  static bool _validateBreadcrumbs(Object value) {
    if (value is! List) return false;
    if (value.length > Breadcrumbs.capacity) return false;
    for (final item in value) {
      if (item is! Map) return false;
      if (item.length != 3) return false;
      if (!item.containsKey('a') || !item.containsKey('s') || !item.containsKey('o')) {
        return false;
      }
      final action = item['a'];
      final offset = item['s'];
      final outcome = item['o'];
      if (action is! String || !Crumb.wireValues.contains(action)) return false;
      if (offset is! int || offset < 0 || offset > Breadcrumbs.maxWindowSeconds) {
        return false;
      }
      if (outcome is! String || !CrumbOutcome.wireValues.contains(outcome)) {
        return false;
      }
    }
    return true;
  }

  static bool _validateRevert(Object value) {
    if (value is! Map) return false;
    if (value.length != 4) return false;
    if (!value.containsKey('entity') ||
        !value.containsKey('reason') ||
        !value.containsKey('ms_since_write') ||
        !value.containsKey('pending')) {
      return false;
    }
    final entity = value['entity'];
    final reason = value['reason'];
    final msSinceWrite = value['ms_since_write'];
    final pending = value['pending'];
    if (entity is! String || !RevertEntity.wireValues.contains(entity)) return false;
    if (reason is! String || !RevertReason.wireValues.contains(reason)) return false;
    if (msSinceWrite is! int || msSinceWrite < 0) return false;
    if (pending is! int || pending < 0) return false;
    return true;
  }
}
