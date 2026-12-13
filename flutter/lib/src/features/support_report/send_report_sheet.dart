import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';
import 'package:tabs_lab/src/features/support_report/report_toasts.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Shows the ruled confirmation sheet (SPEC-P3-DESIGN.md Chapter 2 J-copy 3):
/// title, body, primary `Send` button, and secondary `Cancel` button.
///
/// Returns `true` if the user confirmed `Send`, `false` otherwise.
Future<bool> showSendReportSheet(BuildContext context) async {
  final confirmed = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: NotelColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              SupportReportCopy.sheetTitle,
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              SupportReportCopy.sheetBody,
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 14,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('support_report_sheet_cancel'),
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text(SupportReportCopy.sheetSecondaryButton),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    key: const ValueKey('support_report_sheet_send'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: NotelColors.primary,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: const Text(SupportReportCopy.sheetPrimaryButton),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return confirmed ?? false;
}

/// Opens the confirmation sheet and, if the user taps `Send`, sends either
/// the specific [handle] (from a failure/revert snackbar) or the Settings
/// queue / `user_initiated` report (when [handle] is null), then shows the
/// ruled result toast (J-copy 4).
Future<void> promptAndSendSupportReport(
  BuildContext context, {
  ReportHandle? handle,
}) async {
  final confirmed = await showSendReportSheet(context);
  if (!confirmed) return;

  final result = handle != null
      ? await SupportReporter.instance.sendNow(handle)
      : await SupportReporter.instance.sendFromSettings();

  if (!context.mounted) return;
  showSupportReportResultToast(context, result);
}
