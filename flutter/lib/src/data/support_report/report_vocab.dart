import 'dart:async';
import 'dart:io';
import 'dart:math';

/// Closed vocabularies for the P3 client diagnostics ("support report")
/// reporter. Single source of truth for wire values (SPEC-P3-DESIGN.md
/// Chapter 2 & Chapter 3 sections 1.4 and 5.2).
///
/// Every enum value names a *kind* of thing and never a user item,
/// health value, or free-text string.

enum ReportPlatform {
  ios('ios'),
  android('android');

  const ReportPlatform(this.wire);
  final String wire;

  static const Set<String> wireValues = {'ios', 'android'};
}

enum Operation {
  habitCheckin('habit.checkin'),
  habitUncheck('habit.uncheck'),
  summaryComplete('summary.complete'),
  medicationLog('medication.log'),
  entrySync('entry.sync'),
  userReport('user.report');

  const Operation(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'habit.checkin',
    'habit.uncheck',
    'summary.complete',
    'medication.log',
    'entry.sync',
    'user.report',
  };
}

enum ClientErrorCode {
  netTimeout('NET_TIMEOUT'),
  netNoResponse('NET_NO_RESPONSE'),
  authNoSession('AUTH_NO_SESSION'),
  authExpired('AUTH_EXPIRED'),
  authRefreshFailed('AUTH_REFRESH_FAILED'),
  httpRefused('HTTP_REFUSED'),
  httpServerError('HTTP_SERVER_ERROR'),
  writePartial('WRITE_PARTIAL'),
  clientPreDispatch('CLIENT_PRE_DISPATCH'),
  unexpectedThrow('UNEXPECTED_THROW'),
  userReport('USER_REPORT');

  const ClientErrorCode(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'NET_TIMEOUT',
    'NET_NO_RESPONSE',
    'AUTH_NO_SESSION',
    'AUTH_EXPIRED',
    'AUTH_REFRESH_FAILED',
    'HTTP_REFUSED',
    'HTTP_SERVER_ERROR',
    'WRITE_PARTIAL',
    'CLIENT_PRE_DISPATCH',
    'UNEXPECTED_THROW',
    'USER_REPORT',
  };
}

enum ErrorClass {
  timeoutException('TimeoutException'),
  socketException('SocketException'),
  handshakeException('HandshakeException'),
  clientException('ClientException'),
  httpException('HttpException'),
  formatException('FormatException'),
  platformException('PlatformException'),
  stateError('StateError'),
  none('none'),
  other('other');

  const ErrorClass(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'TimeoutException',
    'SocketException',
    'HandshakeException',
    'ClientException',
    'HttpException',
    'FormatException',
    'PlatformException',
    'StateError',
    'none',
    'other',
  };

  /// Closed mapping from a caught error object to [ErrorClass].
  /// Never reads or forwards the error's message string.
  static ErrorClass fromObject(Object error) {
    if (error is TimeoutException) return ErrorClass.timeoutException;
    if (error is HandshakeException) return ErrorClass.handshakeException;
    if (error is SocketException) return ErrorClass.socketException;
    if (error is HttpException) return ErrorClass.httpException;
    if (error is FormatException) return ErrorClass.formatException;
    if (error is StateError) return ErrorClass.stateError;
    final typeName = error.runtimeType.toString();
    if (typeName == 'ClientException' || typeName.endsWith('ClientException')) {
      return ErrorClass.clientException;
    }
    if (typeName == 'PlatformException') {
      return ErrorClass.platformException;
    }
    return ErrorClass.other;
  }
}

enum FailureKind {
  noResponse('no_response'),
  timeout('timeout'),
  httpError('http_error'),
  authRejected('auth_rejected'),
  localValidation('local_validation'),
  syncRevert('sync_revert'),
  userInitiated('user_initiated');

  const FailureKind(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'no_response',
    'timeout',
    'http_error',
    'auth_rejected',
    'local_validation',
    'sync_revert',
    'user_initiated',
  };
}

/// Byte-copy of the server's fixed error-code vocabulary (design section 5.2).
/// Pinned against `test/support_report/fixtures/server_vocab.json`.
enum ServerCode {
  entryIdInvalid('ENTRY_ID_INVALID'),
  categoryRefInvalid('CATEGORY_REF_INVALID'),
  entryTextTooLong('ENTRY_TEXT_TOO_LONG'),
  payloadInvalid('PAYLOAD_INVALID'),
  habitNotFound('HABIT_NOT_FOUND'),
  authTokenInvalid('AUTH_TOKEN_INVALID'),
  authForbidden('AUTH_FORBIDDEN'),
  rateLimited('RATE_LIMITED'),
  internal('INTERNAL'),
  diagSchemaInvalid('DIAG_SCHEMA_INVALID');

  const ServerCode(this.wire);
  final String wire;

  static const Map<String, ServerCode> _byWire = {
    'ENTRY_ID_INVALID': ServerCode.entryIdInvalid,
    'CATEGORY_REF_INVALID': ServerCode.categoryRefInvalid,
    'ENTRY_TEXT_TOO_LONG': ServerCode.entryTextTooLong,
    'PAYLOAD_INVALID': ServerCode.payloadInvalid,
    'HABIT_NOT_FOUND': ServerCode.habitNotFound,
    'AUTH_TOKEN_INVALID': ServerCode.authTokenInvalid,
    'AUTH_FORBIDDEN': ServerCode.authForbidden,
    'RATE_LIMITED': ServerCode.rateLimited,
    'INTERNAL': ServerCode.internal,
    'DIAG_SCHEMA_INVALID': ServerCode.diagSchemaInvalid,
  };

  static const Set<String> wireValues = {
    'ENTRY_ID_INVALID',
    'CATEGORY_REF_INVALID',
    'ENTRY_TEXT_TOO_LONG',
    'PAYLOAD_INVALID',
    'HABIT_NOT_FOUND',
    'AUTH_TOKEN_INVALID',
    'AUTH_FORBIDDEN',
    'RATE_LIMITED',
    'INTERNAL',
    'DIAG_SCHEMA_INVALID',
  };

  /// Parses an inbound `X-Error-Code` header value against the closed
  /// vocabulary. Unknown values become null and are never forwarded.
  static ServerCode? tryParse(String? raw) {
    if (raw == null) return null;
    return _byWire[raw.trim()];
  }
}

enum Crumb {
  // Screens
  screenHome('screen.home'),
  screenHabits('screen.habits'),
  screenHistory('screen.history'),
  screenQuickLog('screen.quick_log'),
  screenSettings('screen.settings'),
  screenMedications('screen.medications'),
  // Actions
  habitToggle('habit.toggle'),
  habitCreate('habit.create'),
  habitDelete('habit.delete'),
  summaryToggle('summary.toggle'),
  entryCreate('entry.create'),
  apiHabitLog('api.habit_log'),
  apiEntryWrite('api.entry_write'),
  apiSyncPull('api.sync_pull'),
  authRefresh('auth.refresh'),
  authSignIn('auth.sign_in'),
  appForeground('app.foreground'),
  appBackground('app.background'),
  reportSent('report.sent');

  const Crumb(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'screen.home',
    'screen.habits',
    'screen.history',
    'screen.quick_log',
    'screen.settings',
    'screen.medications',
    'habit.toggle',
    'habit.create',
    'habit.delete',
    'summary.toggle',
    'entry.create',
    'api.habit_log',
    'api.entry_write',
    'api.sync_pull',
    'auth.refresh',
    'auth.sign_in',
    'app.foreground',
    'app.background',
    'report.sent',
  };
}

enum CrumbOutcome {
  ok('ok'),
  failed('failed');

  const CrumbOutcome(this.wire);
  final String wire;

  static const Set<String> wireValues = {'ok', 'failed'};
}

enum Reachability {
  online('online'),
  offline('offline'),
  unknown('unknown');

  const Reachability(this.wire);
  final String wire;

  static const Set<String> wireValues = {'online', 'offline', 'unknown'};
}

enum Transport {
  wifi('wifi'),
  cellular('cellular'),
  other('other'),
  none('none'),
  unknown('unknown');

  const Transport(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'wifi',
    'cellular',
    'other',
    'none',
    'unknown',
  };
}

enum RevertEntity {
  habitCheckin('habit_checkin'),
  summaryCompletion('summary_completion');

  const RevertEntity(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'habit_checkin',
    'summary_completion',
  };
}

enum RevertReason {
  habitLogFailed('habit_log_failed'),
  completionEntryFailed('completion_entry_failed'),
  writeThrew('write_threw'),
  writeNotFoundOnReload('write_not_found_on_reload');

  const RevertReason(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'habit_log_failed',
    'completion_entry_failed',
    'write_threw',
    'write_not_found_on_reload',
  };
}

enum AuthState {
  signedIn('signed_in'),
  signedOut('signed_out'),
  tokenExpired('token_expired'),
  tokenRefreshFailed('token_refresh_failed');

  const AuthState(this.wire);
  final String wire;

  static const Set<String> wireValues = {
    'signed_in',
    'signed_out',
    'token_expired',
    'token_refresh_failed',
  };
}

enum AppState {
  foreground('foreground'),
  background('background');

  const AppState(this.wire);
  final String wire;

  static const Set<String> wireValues = {'foreground', 'background'};
}

/// 8-character random Crockford base32 report reference code (40 bits).
/// Stored on the wire without the dash (`XXXXXXXX`), displayed to users
/// as `XXXX-XXXX`.
class ReportRef {
  const ReportRef.fromValidated(this.wire);

  static const String crockfordAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static final RegExp wirePattern = RegExp(r'^[0-9A-HJKMNP-TV-Z]{8}$');

  final String wire;

  String get formatted => '${wire.substring(0, 4)}-${wire.substring(4, 8)}';

  static ReportRef generate({Random? random}) {
    final rng = random ?? Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 8; i++) {
      buffer.write(crockfordAlphabet[rng.nextInt(crockfordAlphabet.length)]);
    }
    return ReportRef.fromValidated(buffer.toString());
  }

  static ReportRef? tryParse(String? raw) {
    if (raw == null) return null;
    final normalized = raw.trim().replaceAll('-', '').toUpperCase();
    if (!wirePattern.hasMatch(normalized)) return null;
    return ReportRef.fromValidated(normalized);
  }

  @override
  bool operator ==(Object other) => other is ReportRef && other.wire == wire;

  @override
  int get hashCode => wire.hashCode;

  @override
  String toString() => formatted;
}

/// Typed, UUID-pattern-checked wrapper for the server `X-Request-Id` header.
class RequestId {
  const RequestId._(this.wire);

  static final RegExp uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  final String wire;

  static RequestId? tryParse(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (!uuidPattern.hasMatch(trimmed)) return null;
    return RequestId._(trimmed);
  }

  @override
  bool operator ==(Object other) => other is RequestId && other.wire == wire;

  @override
  int get hashCode => wire.hashCode;

  @override
  String toString() => wire;
}
