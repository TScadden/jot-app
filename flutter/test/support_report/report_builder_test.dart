import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/support_report/breadcrumbs.dart';
import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';

void main() {
  const validInstallId = '550e8400-e29b-41d4-a716-446655440000';
  const validRequestId = '3b9e8400-e29b-41d4-a716-446655440001';
  const validRef = ReportRef.fromValidated('K7Q29M4D');

  ReportContext makeContext({
    String? appVersion = '1.0.0',
    String? appBuild = '100270',
    ReportPlatform platform = ReportPlatform.android,
    String? osVersion = '14',
    String? deviceModel = 'Pixel 7',
    String installId = validInstallId,
  }) {
    return ReportContext(
      appVersion: appVersion,
      appBuild: appBuild,
      platform: platform,
      osVersion: osVersion,
      deviceModel: deviceModel,
      installId: installId,
      reachability: Reachability.online,
      transport: Transport.wifi,
      authState: AuthState.signedIn,
      appState: AppState.foreground,
    );
  }

  test('builder_key_allowlist_exact', () {
    final failedAt = DateTime.utc(2026, 12, 12, 2, 9, 13, 456);
    final nonRevert = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.habitCheckin,
        failureKind: FailureKind.httpError,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.writePartial,
        httpStatus: 400,
        serverCode: ServerCode.categoryRefInvalid,
        durationMs: 212,
        requestId: RequestId.tryParse(validRequestId),
        attempts: 1,
        failedAt: failedAt,
        utcOffsetMin: -360,
      ),
      context: makeContext(),
      ref: validRef,
      breadcrumbs: const [
        BreadcrumbEntry(action: Crumb.screenHabits, offsetSeconds: 94, ok: true),
        BreadcrumbEntry(action: Crumb.apiEntryWrite, offsetSeconds: 0, ok: false),
      ],
    );

    expect(nonRevert, isNotNull);
    expect(nonRevert!['v'], equals(1));
    expect(nonRevert['failed_at'], equals('2026-12-12T02:09:13Z'));
    expect(nonRevert['ref'], equals('K7Q29M4D'));
    expect(nonRevert.containsKey('revert'), isFalse);
    expect(
      nonRevert.keys.toSet(),
      equals(reportWireSchemaKeys.difference({'revert'})),
    );
    expect(ReportBuilder.validate(nonRevert), isTrue);

    final withRevert = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.summaryComplete,
        failureKind: FailureKind.syncRevert,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.writePartial,
        httpStatus: 400,
        serverCode: ServerCode.categoryRefInvalid,
        durationMs: 380,
        requestId: RequestId.tryParse(validRequestId),
        attempts: 1,
        failedAt: failedAt,
        utcOffsetMin: -360,
        revert: const RevertDetail(
          entity: RevertEntity.summaryCompletion,
          reason: RevertReason.completionEntryFailed,
          msSinceWrite: 380,
          pending: 0,
        ),
      ),
      context: makeContext(),
      ref: validRef,
      breadcrumbs: const [],
    );

    expect(withRevert, isNotNull);
    expect(withRevert!.keys.toSet(), equals(reportWireSchemaKeys));
    expect(
      (withRevert['revert'] as Map<String, Object?>).keys.toSet(),
      equals({'entity', 'reason', 'ms_since_write', 'pending'}),
    );
    expect(ReportBuilder.validate(withRevert), isTrue);
  });

  test('builder_refuses_unknown_value', () {
    final failedAt = DateTime.utc(2026, 12, 12, 2, 9, 13);
    final valid = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.habitCheckin,
        failureKind: FailureKind.timeout,
        errorClass: ErrorClass.timeoutException,
        errorCode: ClientErrorCode.netTimeout,
        attempts: 1,
        failedAt: failedAt,
        utcOffsetMin: 0,
      ),
      context: makeContext(),
      ref: validRef,
      breadcrumbs: const [],
    )!;

    // Extra top-level key rejected by schema validator.
    final withExtraKey = Map<String, Object?>.from(valid)..['habit_name'] = 'Drink water';
    expect(ReportBuilder.validate(withExtraKey), isFalse);

    // Unknown enum value rejected.
    final withBadOp = Map<String, Object?>.from(valid)..['operation'] = 'habit.checkin.water';
    expect(ReportBuilder.validate(withBadOp), isFalse);

    // Revert present when failure_kind != sync_revert -> build returns null.
    final revertOnNonRevert = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.habitCheckin,
        failureKind: FailureKind.httpError,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.httpRefused,
        httpStatus: 400,
        attempts: 1,
        failedAt: failedAt,
        utcOffsetMin: 0,
        revert: const RevertDetail(
          entity: RevertEntity.habitCheckin,
          reason: RevertReason.habitLogFailed,
          msSinceWrite: 100,
          pending: 0,
        ),
      ),
      context: makeContext(),
      ref: validRef,
      breadcrumbs: const [],
    );
    expect(revertOnNonRevert, isNull);

    // Revert missing when failure_kind == sync_revert -> build returns null.
    final missingRevert = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.summaryComplete,
        failureKind: FailureKind.syncRevert,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.writePartial,
        attempts: 1,
        failedAt: failedAt,
        utcOffsetMin: 0,
      ),
      context: makeContext(),
      ref: validRef,
      breadcrumbs: const [],
    );
    expect(missingRevert, isNull);

    // Breadcrumbs > 20 -> build returns null.
    final tooManyCrumbs = List<BreadcrumbEntry>.generate(
      21,
      (i) => BreadcrumbEntry(action: Crumb.screenHome, offsetSeconds: i, ok: true),
    );
    final overCap = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.userReport,
        failureKind: FailureKind.userInitiated,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.userReport,
        attempts: 0,
        failedAt: failedAt,
        utcOffsetMin: 0,
      ),
      context: makeContext(),
      ref: validRef,
      breadcrumbs: tooManyCrumbs,
    );
    expect(overCap, isNull);

    // Unmatched device_model is sanitized to null (per design section 1.4).
    final badModel = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.userReport,
        failureKind: FailureKind.userInitiated,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.userReport,
        attempts: 0,
        failedAt: failedAt,
        utcOffsetMin: 0,
      ),
      context: makeContext(deviceModel: "Tyson's iPhone!@#\$"),
      ref: validRef,
      breadcrumbs: const [],
    );
    expect(badModel, isNotNull);
    expect(badModel!['device_model'], isNull);

    // Unmatched os_version fails validation -> null.
    final badOs = ReportBuilder.build(
      input: FailureInput(
        operation: Operation.userReport,
        failureKind: FailureKind.userInitiated,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.userReport,
        attempts: 0,
        failedAt: failedAt,
        utcOffsetMin: 0,
      ),
      context: makeContext(osVersion: '14 (build TQ3A.230901.001)'),
      ref: validRef,
      breadcrumbs: const [],
    );
    expect(badOs, isNull);
  });

  test('builder_no_free_strings', () {
    final source = File('lib/src/data/support_report/report_builder.dart').readAsStringSync();

    // No parameter may accept habit, medication, goal, entry, or user-content names.
    final forbiddenParamPattern = RegExp(
      r'\b(habitName|medicationName|medName|goalName|entryText|noteText|userName|email|userId|displayName|message|rawError|stackTrace)\b',
      caseSensitive: false,
    );
    expect(
      forbiddenParamPattern.hasMatch(source),
      isFalse,
      reason: 'report_builder.dart must not declare any user-content or identity parameter',
    );

    // FailureInput itself must have zero raw String fields/parameters.
    final failureInputMatch = RegExp(
      r'class FailureInput\s*\{[\s\S]*?\n\}',
    ).firstMatch(source);
    expect(failureInputMatch, isNotNull);
    final failureInputBody = failureInputMatch!.group(0)!;
    expect(
      RegExp(r'\bString\??\b').hasMatch(failureInputBody),
      isFalse,
      reason: 'FailureInput must take only closed enums, ints, DateTime, and typed IDs — no raw String',
    );
  });
}
