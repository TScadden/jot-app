/// Support report vocabularies (design §1.4, Juno ruling Dec 11, 2026).
///
/// Every value names a KIND of thing, never an item. These enums are
/// the single source of truth on the client; the server's
/// `src/shared/vocab.json` is a byte copy, pinned by
/// `test/support_report_scan_test.dart` (vocab_matches_server_fixture).
/// Adding a value that names a specific item or carries content needs
/// a new Juno ruling.
library;

enum Operation {
  habitCheckin('habit.checkin'),
  habitUncheck('habit.uncheck'),
  summaryComplete('summary.complete'),
  medicationLog('medication.log'),
  entrySync('entry.sync'),
  userReport('user.report');

  const Operation(this.wire);
  final String wire;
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
}

/// Closed mapping of a caught exception's runtime type. Only the
/// type NAME is ever compared; the message is never read.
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

  /// Maps a caught object through the closed table. Subclasses
  /// (`_ClientSocketException`, `IOClientException`) resolve to their
  /// family by name suffix; anything else is [other].
  static ErrorClass of(Object? error) {
    if (error == null) return none;
    final name = error.runtimeType.toString();
    for (final c in values) {
      if (c == none || c == other) continue;
      if (name == c.wire || name.endsWith(c.wire)) return c;
    }
    return other;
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
}

/// Byte copy of the server's fixed error-code vocabulary (design
/// §5.2). [tryParse] is the ONLY way a header value becomes a code:
/// an unknown value is null and is never forwarded as a string.
enum ServerCode {
  entryIdInvalid('ENTRY_ID_INVALID', 400),
  categoryRefInvalid('CATEGORY_REF_INVALID', 400),
  entryTextTooLong('ENTRY_TEXT_TOO_LONG', 400),
  payloadInvalid('PAYLOAD_INVALID', 400),
  habitNotFound('HABIT_NOT_FOUND', 404),
  authTokenInvalid('AUTH_TOKEN_INVALID', 401),
  authForbidden('AUTH_FORBIDDEN', 403),
  rateLimited('RATE_LIMITED', 429),
  internal('INTERNAL', 500),
  diagSchemaInvalid('DIAG_SCHEMA_INVALID', 400);

  const ServerCode(this.wire, this.status);
  final String wire;
  final int status;

  static ServerCode? tryParse(String? raw) {
    if (raw == null) return null;
    final v = raw.trim();
    for (final c in values) {
      if (c.wire == v) return c;
    }
    return null;
  }
}

enum Crumb {
  screenHome('screen.home'),
  screenHabits('screen.habits'),
  screenHistory('screen.history'),
  screenQuickLog('screen.quick_log'),
  screenSettings('screen.settings'),
  screenMedications('screen.medications'),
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
}

enum Reachability {
  online('online'),
  offline('offline'),
  unknown('unknown');

  const Reachability(this.wire);
  final String wire;
}

enum Transport {
  wifi('wifi'),
  cellular('cellular'),
  other('other'),
  none('none'),
  unknown('unknown');

  const Transport(this.wire);
  final String wire;
}

enum RevertEntity {
  habitCheckin('habit_checkin'),
  summaryCompletion('summary_completion');

  const RevertEntity(this.wire);
  final String wire;
}

enum RevertReason {
  habitLogFailed('habit_log_failed'),
  completionEntryFailed('completion_entry_failed'),
  writeThrew('write_threw'),

  /// Reserved (design OPEN QUESTIONS Q5); not emitted in v1.
  writeNotFoundOnReload('write_not_found_on_reload');

  const RevertReason(this.wire);
  final String wire;
}

enum AuthState {
  signedIn('signed_in'),
  signedOut('signed_out'),
  tokenExpired('token_expired'),
  tokenRefreshFailed('token_refresh_failed');

  const AuthState(this.wire);
  final String wire;
}

enum AppState {
  foreground('foreground'),
  background('background');

  const AppState(this.wire);
  final String wire;
}

/// Breadcrumb outcome (J-field 10).
const crumbOutcomes = ['ok', 'failed'];

/// Every vocabulary as wire strings, keyed the way the server
/// fixture (`vocab.json`) keys them. The builder's schema table and
/// the fixture test both read this.
final Map<String, List<String>> wireVocab = {
  'operation': [for (final v in Operation.values) v.wire],
  'error_code': [for (final v in ClientErrorCode.values) v.wire],
  'error_class': [for (final v in ErrorClass.values) v.wire],
  'failure_kind': [for (final v in FailureKind.values) v.wire],
  'server_code': [for (final v in ServerCode.values) v.wire],
  'crumb': [for (final v in Crumb.values) v.wire],
  'crumb_outcome': crumbOutcomes,
  'reachability': [for (final v in Reachability.values) v.wire],
  'transport': [for (final v in Transport.values) v.wire],
  'revert_entity': [for (final v in RevertEntity.values) v.wire],
  'revert_reason': [for (final v in RevertReason.values) v.wire],
  'auth_state': [for (final v in AuthState.values) v.wire],
  'app_state': [for (final v in AppState.values) v.wire],
  'platform': const ['ios', 'android'],
};
