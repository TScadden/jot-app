import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';
import 'package:tabs_lab/src/features/support_report/send_report_sheet.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Juno's support-report copy (ruling Dec 11, 2026), BYTE-EXACT:
/// straight apostrophes (U+0027) only, no smart quotes, no em dashes.
/// Pinned by test/support_report_scan_test.dart (copy_byte_exact).
abstract final class SupportReportCopy {
  static const sendReportAction = 'Send report';
  static const revertNotice = "That didn't save, so we undid it.";
  static const sheetTitle = 'Send a support report?';
  static const sheetBody =
      'This sends technical details about what went wrong: the app and phone versions, your phone model, what failed, and the steps just before it. It never includes your habits, medications, symptoms, health readings, or anything you typed.';
  static const sheetSend = 'Send';
  static const sheetCancel = 'Cancel';
  static String sentToast(String code) =>
      'Report sent. If you contact us, mention code $code.';
  static const failedToast =
      "Couldn't send the report. You can try again from Settings.";
  static const settingsRow = 'Send support report';
  static const settingsRowSubtitle =
      'Sends technical details about recent problems. Never your health information or anything you typed.';
  static String lastReport(String code) => 'Last report: $code';
  static const autoToggle = 'Send reports automatically';
  static const autoToggleSubtitle =
      'When something goes wrong, send a support report without asking.';
  static const privacyHeading = 'Support reports';
  static const privacyBody =
      "If something goes wrong in Tabs, you can send us a support report, or turn on automatic reports in Settings. A report contains technical details only: the app and phone versions, your phone model, what failed and when, the error the app received, whether you were online, and the names of the last few screens and actions you used. It never contains your habits, medications, symptoms, health readings, anything you typed, your name, or your email. We don't link a report to your account unless you contact us and give us its code. Only the people fixing the problem can read reports, and we delete them automatically after 30 days.";
}

/// The `Send report` snackbar action for a failure message: present
/// only when there is a report and automatic sending is off.
SnackBarAction? sendReportAction(BuildContext context, ReportHandle? report) {
  if (report == null || SupportReporter.instance.autoSend) return null;
  return SnackBarAction(
    label: SupportReportCopy.sendReportAction,
    onPressed: () => offerSendReport(context, report),
  );
}

/// Juno copy #2: the sync-revert notice. The TEXT always shows (the
/// visibility rule, J-C 8); only the action follows [sendReportAction].
void showRevertNotice(BuildContext context, ReportHandle? report) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(appSnackBar(
    content: const Text(SupportReportCopy.revertNotice),
    action: sendReportAction(context, report),
  ));
}

/// Tap on `Send report`: the sheet, then (on `Send`) the upload and
/// the result toast. The UI never waits on the sender.
Future<void> offerSendReport(BuildContext context, ReportHandle report) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (!await showSendReportSheet(context)) return; // Cancel: stays queued
  showSendResult(messenger, await SupportReporter.instance.sendNow(report));
}

/// Juno copy #4.
void showSendResult(ScaffoldMessengerState? messenger, String? code) {
  messenger?.showSnackBar(appSnackBar(
    content: Text(code == null
        ? SupportReportCopy.failedToast
        : SupportReportCopy.sentToast(code)),
  ));
}
