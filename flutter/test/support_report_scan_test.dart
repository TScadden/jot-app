import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/features/support_report/report_toasts.dart';
import 'package:tabs_lab/src/features/support_report/send_report_sheet.dart';

/// P3 support report: source scans, byte-exact copy, the server vocab
/// fixture, and the backup exclusions.

String _src(String path) => File(path).readAsStringSync();

/// Dart source with comments stripped (scans must not trip on docs).
String _code(String path) => _src(path)
    .split('\n')
    .map((l) => l.replaceFirst(RegExp(r'//.*$'), ''))
    .join('\n');

List<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .toList();

void main() {
  test('copy_byte_exact: every Juno string, ASCII apostrophes only', () {
    const juno = {
      'Send report': SupportReportCopy.sendReportAction,
      "That didn't save, so we undid it.": SupportReportCopy.revertNotice,
      'Send a support report?': SupportReportCopy.sheetTitle,
      'This sends technical details about what went wrong: the app and phone versions, your phone model, what failed, and the steps just before it. It never includes your habits, medications, symptoms, health readings, or anything you typed.':
          SupportReportCopy.sheetBody,
      'Send': SupportReportCopy.sheetSend,
      'Cancel': SupportReportCopy.sheetCancel,
      "Couldn't send the report. You can try again from Settings.":
          SupportReportCopy.failedToast,
      'Send support report': SupportReportCopy.settingsRow,
      'Sends technical details about recent problems. Never your health information or anything you typed.':
          SupportReportCopy.settingsRowSubtitle,
      'Send reports automatically': SupportReportCopy.autoToggle,
      'When something goes wrong, send a support report without asking.':
          SupportReportCopy.autoToggleSubtitle,
      'Support reports': SupportReportCopy.privacyHeading,
      "If something goes wrong in Tabs, you can send us a support report, or turn on automatic reports in Settings. A report contains technical details only: the app and phone versions, your phone model, what failed and when, the error the app received, whether you were online, and the names of the last few screens and actions you used. It never contains your habits, medications, symptoms, health readings, anything you typed, your name, or your email. We don't link a report to your account unless you contact us and give us its code. Only the people fixing the problem can read reports, and we delete them automatically after 30 days.":
          SupportReportCopy.privacyBody,
    };
    juno.forEach((expected, actual) {
      expect(utf8.encode(actual), utf8.encode(expected));
    });
    expect(SupportReportCopy.sentToast('K7Q2-9M4D'),
        'Report sent. If you contact us, mention code K7Q2-9M4D.');
    expect(SupportReportCopy.lastReport('K7Q2-9M4D'), 'Last report: K7Q2-9M4D');
    final all = [
      ...juno.values,
      SupportReportCopy.sentToast('X'),
      SupportReportCopy.lastReport('X'),
    ].join();
    for (final bad in ['‘', '’', '“', '”', '—', '–']) {
      expect(all.contains(bad), isFalse, reason: 'no smart quotes or dashes');
    }
    expect(all.codeUnits.every((c) => c < 128), isTrue, reason: 'pure ASCII');
  });

  testWidgets('copy_byte_exact: the sheet renders title, body, Send, Cancel',
      (tester) async {
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async => result = await showSendReportSheet(ctx),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Send a support report?'), findsOneWidget);
    expect(find.text(SupportReportCopy.sheetBody), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  test('vocab_matches_server_fixture', () {
    final fixture = jsonDecode(
        _src('test/fixtures/support_report/vocab.json')) as Map<String, dynamic>;
    final codes = (fixture['server_codes'] as Map).cast<String, int>();
    expect({for (final c in ServerCode.values) c.wire: c.status}, codes);
    for (final key in wireVocab.keys) {
      if (key == 'server_code') continue;
      expect(wireVocab[key], (fixture[key] as List).cast<String>(),
          reason: 'vocabulary "$key" must equal the server copy, in order');
    }
    expect(reportSchemaKeys, (fixture['report_keys'] as List).toSet());
  });

  test('server_code_unknown_header_is_null (parser)', () {
    expect(ServerCode.tryParse('CATEGORY_REF_INVALID'),
        ServerCode.categoryRefInvalid);
    expect(ServerCode.tryParse(' INTERNAL '), ServerCode.internal);
    expect(ServerCode.tryParse('category_ref_invalid'), isNull);
    expect(ServerCode.tryParse('CATEGORY_REF_INVALID: uuid_v1 abc-123'), isNull);
    expect(ServerCode.tryParse(''), isNull);
    expect(ServerCode.tryParse(null), isNull);
  });

  test('builder_no_free_strings: no public String parameter except the '
      'pattern-checked platform strings', () {
    final src = _code('lib/src/data/support_report/report_builder.dart');
    // Every `String` / `String?` parameter in a constructor or method
    // signature in the builder file.
    final params = RegExp(r'[(,{]\s*(?:required\s+)?String\??\s+(\w+)')
        .allMatches(src)
        .map((m) => m.group(1)!)
        .toSet();
    expect(params, {
      // ReportContext: each pattern-checked in its initializer.
      // (installId is an initializing formal, UUID-checked by validate.)
      'platform', 'appVersion', 'appBuild', 'osVersion', 'deviceModel',
      // RequestId.tryParse: UUID-pattern gate; displayRef: output only.
      'raw', 'ref',
      // Private validators (_check, _inVocab): not public API.
      'v', 'vocab',
    });
    expect(src.contains('String? raw'), isTrue);
    // FailureInput carries no String at all.
    final failureInput = RegExp(r'class FailureInput \{([\s\S]*?)\n\}')
        .firstMatch(src)!
        .group(1)!;
    expect(failureInput.contains('String'), isFalse);
    // The build() signature is typed inputs only.
    final build = RegExp(r'Map<String, Object\?>\? build\(([\s\S]*?)\)\s*\{')
        .firstMatch(src)!
        .group(1)!;
    expect(build.contains('String'), isFalse);
  });

  test('breadcrumbs_never_persisted: the buffer is never written, encoded '
      'or logged outside a queued report', () {
    final src = _code('lib/src/data/support_report/breadcrumbs.dart');
    for (final banned in ['dart:io', 'jsonEncode', 'File(', 'print(',
      'debugPrint', 'write', 'SecureStorage', 'SharedPreferences', 'toJson']) {
      expect(src.contains(banned), isFalse, reason: 'breadcrumbs.dart: $banned');
    }
    // The only reader of the buffer is the reporter's build call.
    final readers = _dartFiles('lib')
        .where((f) => _code(f.path).contains('crumbs.snapshot()'))
        .map((f) => f.path.replaceAll('\\', '/'))
        .toList();
    expect(readers, ['lib/src/data/support_report/support_reporter.dart']);
  });

  test('sender_no_session_material: report_sender.dart source scan', () {
    final src = _code('lib/src/data/support_report/report_sender.dart');
    for (final banned in ['Authorization', 'SessionStore', 'session_store',
      'readToken', 'Cookie', 'cookie', 'tabs_backend', 'TabsBackend',
      'Bearer']) {
      expect(src.contains(banned), isFalse, reason: banned);
    }
    expect(src.contains("'Content-Type': 'application/json'"), isTrue);
    expect(src.contains('https://diag.jottracker.com/v1/reports'), isTrue);
  });

  test('no_third_party_sink: support_report/ imports no sentry/firebase/'
      'posthog and never calls the crash reporter', () {
    final files = [
      ..._dartFiles('lib/src/data/support_report'),
      ..._dartFiles('lib/src/features/support_report'),
    ];
    expect(files, isNotEmpty);
    for (final f in files) {
      final src = _code(f.path).toLowerCase();
      for (final banned in ['sentry', 'firebase', 'crashlytics', 'posthog',
        'analytics', 'crash_reporting', 'captureerror', 'recorderror']) {
        expect(src.contains(banned), isFalse, reason: '${f.path}: $banned');
      }
    }
    // The backend gains no reporter imports (vocab enums only).
    final backend = _code('lib/src/data/tabs_backend.dart');
    expect(
        RegExp(r"import '[^']*support_report/([a-z_]+)\.dart'")
            .allMatches(backend)
            .map((m) => m.group(1))
            .toList(),
        ['report_vocab']);
  });

  test('new dependencies are confined to support_report/ and use only the '
      'ruled fields', () {
    for (final f in _dartFiles('lib')) {
      final path = f.path.replaceAll('\\', '/');
      final src = _code(f.path);
      final uses = src.contains('device_info_plus') ||
          src.contains('connectivity_plus');
      if (!path.startsWith('lib/src/data/support_report/')) {
        expect(uses, isFalse, reason: path);
      }
    }
    final reporter = _code('lib/src/data/support_report/support_reporter.dart');
    for (final banned in ['.name', '.device', '.fingerprint', '.id',
      'identifierForVendor', 'operatingSystemVersion', 'timeZoneName',
      'localeName', 'Platform.version']) {
      final hits = RegExp('(androidInfo|iosInfo|a|i|info)\\${RegExp.escape(banned)}\\b')
          .hasMatch(reporter);
      expect(hits, isFalse, reason: 'device field $banned');
    }
    expect(reporter.contains('identifierForVendor'), isFalse);
    expect(reporter.contains('operatingSystemVersion'), isFalse);
    for (final ruled in ['a.version.release', 'a.model', 'i.systemVersion',
      'i.utsname.machine']) {
      expect(reporter.contains(ruled), isTrue, reason: ruled);
    }
    final pubspec = _src('pubspec.yaml');
    expect(RegExp(r'^  device_info_plus: \d+\.\d+\.\d+$', multiLine: true)
        .hasMatch(pubspec), isTrue, reason: 'pinned exactly');
    expect(RegExp(r'^  connectivity_plus: \d+\.\d+\.\d+$', multiLine: true)
        .hasMatch(pubspec), isTrue, reason: 'pinned exactly');
  });

  test('install_id_backup_excluded: Android rules XML + iOS flag', () {
    final manifest = _src('android/app/src/main/AndroidManifest.xml');
    expect(manifest.contains('android:fullBackupContent="@xml/backup_rules"'),
        isTrue);
    expect(
        manifest.contains(
            'android:dataExtractionRules="@xml/data_extraction_rules"'),
        isTrue);
    final legacy = _src('android/app/src/main/res/xml/backup_rules.xml');
    expect(legacy.contains('<full-backup-content>'), isTrue);
    expect(legacy.contains('<exclude domain="file" path="support_report/" />'),
        isTrue);
    final rules = _src('android/app/src/main/res/xml/data_extraction_rules.xml');
    final cloud = RegExp(r'<cloud-backup>([\s\S]*?)</cloud-backup>')
        .firstMatch(rules)!
        .group(1)!;
    final transfer = RegExp(r'<device-transfer>([\s\S]*?)</device-transfer>')
        .firstMatch(rules)!
        .group(1)!;
    for (final section in [cloud, transfer]) {
      expect(section.contains('<exclude domain="file" path="support_report/" />'),
          isTrue);
    }
    // The files live where the rules point: <appSupport>/support_report/
    // (Android: files/), never the Keychain.
    final queue = _code('lib/src/data/support_report/report_queue.dart');
    expect(queue.contains('getApplicationSupportDirectory()'), isTrue);
    expect(queue.contains("'\${base.path}/support_report'"), isTrue);
    expect(queue.contains("'excludeFromBackup'"), isTrue);
    for (final f in _dartFiles('lib/src/data/support_report')) {
      expect(_code(f.path).contains('FlutterSecureStorage'), isFalse,
          reason: 'no Keychain: it survives reinstall');
    }
    // iOS: the channel sets NSURLIsExcludedFromBackupKey on the dir.
    final swift = _src('ios/Runner/AppDelegate.swift');
    expect(swift.contains('"tabs/support_report_backup"'), isTrue);
    expect(swift.contains('isExcludedFromBackup = true'), isTrue);
  });

  test('crash reporting is untouched: no reporter reference in its files', () {
    for (final path in [
      'lib/src/data/crash_reporting.dart',
      'test/crashlytics_fanout_test.dart',
      'test/crash_reporting_test.dart',
    ]) {
      expect(_src(path).contains('support_report'), isFalse, reason: path);
    }
  });
}
