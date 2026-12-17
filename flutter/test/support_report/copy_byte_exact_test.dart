import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/support_report/report_toasts.dart';

void main() {
  test('copy_byte_exact', () {
    const sampleCode = 'K7Q2-9M4D';

    // Chapter 2 USER-FACING COPY — byte-exact comparison.
    expect(SupportReportCopy.actionSendReport, equals('Send report'));
    expect(
      SupportReportCopy.revertMessage,
      equals("That didn't save, so we undid it."),
    );
    expect(SupportReportCopy.sheetTitle, equals('Send a support report?'));
    expect(
      SupportReportCopy.sheetBody,
      equals(
        'This sends technical details about what went wrong: the app and phone versions, your phone model, what failed, and the steps just before it. It never includes your habits, medications, symptoms, health readings, or anything you typed.',
      ),
    );
    expect(SupportReportCopy.sheetPrimaryButton, equals('Send'));
    expect(SupportReportCopy.sheetSecondaryButton, equals('Cancel'));
    expect(
      SupportReportCopy.toastSuccess(sampleCode),
      equals('Report sent. If you contact us, mention code K7Q2-9M4D.'),
    );
    expect(
      SupportReportCopy.toastFailure,
      equals("Couldn't send the report. You can try again from Settings."),
    );
    expect(SupportReportCopy.settingsRowLabel, equals('Send support report'));
    expect(
      SupportReportCopy.settingsRowSubtitle,
      equals(
        'Sends technical details about recent problems. Never your health information or anything you typed.',
      ),
    );
    expect(
      SupportReportCopy.settingsRowFootnote(sampleCode),
      equals('Last report: K7Q2-9M4D'),
    );
    expect(
      SupportReportCopy.settingsToggleLabel,
      equals('Send reports automatically'),
    );
    expect(
      SupportReportCopy.settingsToggleSubtitle,
      equals('When something goes wrong, send a support report without asking.'),
    );
    expect(SupportReportCopy.privacyHeading, equals('Support reports'));
    expect(
      SupportReportCopy.privacyBody,
      equals(
        "If something goes wrong in Tabs, you can send us a support report, or turn on automatic reports in Settings. A report contains technical details only: the app and phone versions, your phone model, what failed and when, the error the app received, whether you were online, a random ID for this install of the app (not tied to your account), and the names of the last few screens and actions you used. It never contains your habits, medications, symptoms, health readings, anything you typed, your name, or your email. We don't link a report to your account unless you contact us and give us its code. Only the people fixing the problem can read reports, and we delete them automatically after 30 days.",
      ),
    );

    // Every string must use straight ASCII apostrophes only, no smart quotes, no em dashes.
    final allStrings = <String>[
      SupportReportCopy.actionSendReport,
      SupportReportCopy.revertMessage,
      SupportReportCopy.sheetTitle,
      SupportReportCopy.sheetBody,
      SupportReportCopy.sheetPrimaryButton,
      SupportReportCopy.sheetSecondaryButton,
      SupportReportCopy.toastSuccess(sampleCode),
      SupportReportCopy.toastFailure,
      SupportReportCopy.settingsRowLabel,
      SupportReportCopy.settingsRowSubtitle,
      SupportReportCopy.settingsRowFootnote(sampleCode),
      SupportReportCopy.settingsToggleLabel,
      SupportReportCopy.settingsToggleSubtitle,
      SupportReportCopy.privacyHeading,
      SupportReportCopy.privacyBody,
    ];

    for (final s in allStrings) {
      expect(s.contains('\u2018'), isFalse, reason: 'Smart left single quote in: $s');
      expect(s.contains('\u2019'), isFalse, reason: 'Smart right single quote in: $s');
      expect(s.contains('\u201C'), isFalse, reason: 'Smart left double quote in: $s');
      expect(s.contains('\u201D'), isFalse, reason: 'Smart right double quote in: $s');
      expect(s.contains('\u2014'), isFalse, reason: 'Em dash in: $s');
      expect(s.contains('\u2013'), isFalse, reason: 'En dash in: $s');
    }
  });
}
