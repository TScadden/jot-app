import 'package:flutter/material.dart';
import 'package:tabs_lab/src/features/support_report/report_toasts.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Juno copy #3: the send confirmation sheet. True on `Send`; false
/// on `Cancel` or dismiss (the report stays queued, consent none).
Future<bool> showSendReportSheet(BuildContext context) async {
  final send = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: NotelColors.surface,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(SupportReportCopy.sheetTitle,
                style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            Text(SupportReportCopy.sheetBody,
                style: TextStyle(color: NotelColors.textSecondary, fontSize: 14)),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('support_report_cancel'),
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text(SupportReportCopy.sheetCancel),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  key: const ValueKey('support_report_send'),
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text(SupportReportCopy.sheetSend),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return send ?? false;
}
