import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/support_report/send_report_sheet.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Byte-exact user-facing strings from SPEC-P3-DESIGN.md Chapter 2
/// USER-FACING COPY (Juno's binding ruling).
///
/// Rules: straight ASCII apostrophes (U+0027) only, ASCII periods (U+002E),
/// no smart quotes, no em dashes.
abstract final class SupportReportCopy {
  // 1. Failure message action (appended to existing write-failure messages)
  static const String actionSendReport = 'Send report';

  // 2. Sync-revert notice (new; required)
  static const String revertMessage = "That didn't save, so we undid it.";

  // 3. Send confirmation sheet
  static const String sheetTitle = 'Send a support report?';
  static const String sheetBody =
      'This sends technical details about what went wrong: the app and phone versions, your phone model, what failed, and the steps just before it. It never includes your habits, medications, symptoms, health readings, or anything you typed.';
  static const String sheetPrimaryButton = 'Send';
  static const String sheetSecondaryButton = 'Cancel';

  // 4. Send result
  static String toastSuccess(String code) =>
      'Report sent. If you contact us, mention code $code.';
  static const String toastFailure =
      "Couldn't send the report. You can try again from Settings.";

  // 5. Settings
  static const String settingsRowLabel = 'Send support report';
  static const String settingsRowSubtitle =
      'Sends technical details about recent problems. Never your health information or anything you typed.';
  static String settingsRowFootnote(String code) => 'Last report: $code';
  static const String settingsToggleLabel = 'Send reports automatically';
  static const String settingsToggleSubtitle =
      'When something goes wrong, send a support report without asking.';

  // 6. Privacy materials (new section)
  static const String privacyHeading = 'Support reports';
  static const String privacyBody =
      "If something goes wrong in Tabs, you can send us a support report, or turn on automatic reports in Settings. A report contains technical details only: the app and phone versions, your phone model, what failed and when, the error the app received, whether you were online, a random ID for this install of the app (not tied to your account), and the names of the last few screens and actions you used. It never contains your habits, medications, symptoms, health readings, anything you typed, your name, or your email. We don't link a report to your account unless you contact us and give us its code. Only the people fixing the problem can read reports, and we delete them automatically after 30 days.";
}

/// Builds a `Send report` [SnackBarAction] when [report] is non-null and
/// automatic sending is OFF; returns null otherwise (design section 1.8).
SnackBarAction? buildSendReportAction(
  BuildContext context, {
  ReportHandle? report,
}) {
  if (report == null || SupportReporter.instance.autoSend) return null;
  return SnackBarAction(
    label: SupportReportCopy.actionSendReport,
    onPressed: () {
      unawaited(promptAndSendSupportReport(context, handle: report));
    },
  );
}

/// Shows the ruled sync-revert notice (J-copy 2 / J-C 8) with a `Send report`
/// action when [report] is non-null and auto-send is OFF.
void showSyncRevertNotice(
  BuildContext context, {
  ReportHandle? report,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger.showSnackBar(
    SnackBar(
      duration: kAppSnackBarDuration,
      content: const Text(SupportReportCopy.revertMessage),
      action: buildSendReportAction(context, report: report),
    ),
  );
}

/// Shows the ruled send-result toast (J-copy 4) after an explicit user-tapped
/// send from the confirmation sheet.
void showSupportReportResultToast(
  BuildContext context,
  SendActionResult result,
) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final message = (result.sent && result.formattedRef != null)
      ? SupportReportCopy.toastSuccess(result.formattedRef!)
      : SupportReportCopy.toastFailure;
  messenger.showSnackBar(
    SnackBar(
      duration: kAppSnackBarDuration,
      content: Text(message),
    ),
  );
}

/// Maps a failed [WriteOutcome] to the closed-vocabulary failure fields
/// defined in SPEC-P3-DESIGN.md Chapter 3 section 1.4.
({
  FailureKind failureKind,
  ClientErrorCode errorCode,
  AuthState? authState,
}) classifyWriteOutcome(
  WriteOutcome? outcome, {
  bool isPartialWrite = false,
}) {
  if (outcome == null) {
    return (
      failureKind: FailureKind.localValidation,
      errorCode: isPartialWrite
          ? ClientErrorCode.writePartial
          : ClientErrorCode.clientPreDispatch,
      authState: null,
    );
  }
  switch (outcome.failure) {
    case AiTransportFailure.timeout:
      return (
        failureKind: FailureKind.timeout,
        errorCode: isPartialWrite
            ? ClientErrorCode.writePartial
            : ClientErrorCode.netTimeout,
        authState: null,
      );
    case AiTransportFailure.noResponse:
      return (
        failureKind: FailureKind.noResponse,
        errorCode: isPartialWrite
            ? ClientErrorCode.writePartial
            : ClientErrorCode.netNoResponse,
        authState: null,
      );
    case AiTransportFailure.noSession:
      return (
        failureKind: FailureKind.authRejected,
        errorCode: isPartialWrite
            ? ClientErrorCode.writePartial
            : ClientErrorCode.authNoSession,
        authState: AuthState.signedOut,
      );
    case AiTransportFailure.preDispatch:
      return (
        failureKind: FailureKind.localValidation,
        errorCode: isPartialWrite
            ? ClientErrorCode.writePartial
            : ClientErrorCode.clientPreDispatch,
        authState: null,
      );
    case null:
      final status = outcome.statusCode;
      if (status == 401) {
        return (
          failureKind: FailureKind.authRejected,
          errorCode: isPartialWrite
              ? ClientErrorCode.writePartial
              : (outcome.refreshFailed
                  ? ClientErrorCode.authRefreshFailed
                  : ClientErrorCode.authExpired),
          authState: outcome.refreshFailed
              ? AuthState.tokenRefreshFailed
              : AuthState.tokenExpired,
        );
      }
      if (status != null && status >= 500) {
        return (
          failureKind: FailureKind.httpError,
          errorCode: isPartialWrite
              ? ClientErrorCode.writePartial
              : ClientErrorCode.httpServerError,
          authState: null,
        );
      }
      return (
        failureKind: FailureKind.httpError,
        errorCode: isPartialWrite
            ? ClientErrorCode.writePartial
            : ClientErrorCode.httpRefused,
        authState: null,
      );
  }
}
