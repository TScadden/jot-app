import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';

void main() {
  test('vocab_matches_server_fixture', () {
    final fixtureFile = File('test/support_report/fixtures/server_vocab.json');
    expect(
      fixtureFile.existsSync(),
      isTrue,
      reason: 'Server vocab fixture must exist at test/support_report/fixtures/server_vocab.json',
    );

    final decoded = jsonDecode(fixtureFile.readAsStringSync()) as Map<String, dynamic>;
    final fixtureCodes = (decoded['server_codes'] as List<dynamic>).cast<String>();
    final clientCodes = ServerCode.values.map((e) => e.wire).toList();

    expect(clientCodes, equals(fixtureCodes));

    for (final code in fixtureCodes) {
      final parsed = ServerCode.tryParse(code);
      expect(parsed, isNotNull, reason: 'ServerCode.tryParse must accept $code');
      expect(parsed!.wire, equals(code));
    }

    expect(ServerCode.tryParse(null), isNull);
    expect(ServerCode.tryParse(''), isNull);
    expect(ServerCode.tryParse('UNKNOWN_CODE'), isNull);
    expect(ServerCode.tryParse('category_ref_invalid'), isNull);
  });

  test('closed vocabularies match design wire strings', () {
    expect(
      Operation.values.map((e) => e.wire).toList(),
      equals([
        'habit.checkin',
        'habit.uncheck',
        'summary.complete',
        'medication.log',
        'entry.sync',
        'user.report',
      ]),
    );
    expect(
      FailureKind.values.map((e) => e.wire).toList(),
      equals([
        'no_response',
        'timeout',
        'http_error',
        'auth_rejected',
        'local_validation',
        'sync_revert',
        'user_initiated',
      ]),
    );
    expect(
      Reachability.values.map((e) => e.wire).toList(),
      equals(['online', 'offline', 'unknown']),
    );
    expect(
      Transport.values.map((e) => e.wire).toList(),
      equals(['wifi', 'cellular', 'other', 'none', 'unknown']),
    );
    expect(
      RevertEntity.values.map((e) => e.wire).toList(),
      equals(['habit_checkin', 'summary_completion']),
    );
    expect(
      RevertReason.values.map((e) => e.wire).toList(),
      equals([
        'habit_log_failed',
        'completion_entry_failed',
        'write_threw',
        'write_not_found_on_reload',
      ]),
    );
    expect(
      AuthState.values.map((e) => e.wire).toList(),
      equals(['signed_in', 'signed_out', 'token_expired', 'token_refresh_failed']),
    );
    expect(
      AppState.values.map((e) => e.wire).toList(),
      equals(['foreground', 'background']),
    );
    expect(
      ReportPlatform.values.map((e) => e.wire).toList(),
      equals(['ios', 'android']),
    );
  });
}
