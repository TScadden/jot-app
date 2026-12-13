import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';

void main() {
  List<File> dartFilesUnder(String dirPath) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return const <File>[];
    return dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
  }

  test('no_third_party_sink', () {
    final supportFiles = <File>[
      ...dartFilesUnder('lib/src/data/support_report'),
      ...dartFilesUnder('lib/src/features/support_report'),
    ];
    expect(supportFiles, isNotEmpty);

    final forbidden = <RegExp>[
      RegExp(r'\bcrash_reporting\b', caseSensitive: false),
      RegExp(r'\bCrashReporting\b'),
      RegExp(r'\bcaptureError\b'),
      RegExp(r'package:sentry', caseSensitive: false),
      RegExp(r'\bsentry\b', caseSensitive: false),
      RegExp(r'firebase_crashlytics', caseSensitive: false),
      RegExp(r'\bcrashlytics\b', caseSensitive: false),
      RegExp(r'posthog', caseSensitive: false),
      RegExp(r'''import\s+['"][^'"]*analytics\.dart['"]'''),
    ];

    for (final file in supportFiles) {
      final content = file.readAsStringSync();
      for (final pattern in forbidden) {
        expect(
          pattern.hasMatch(content),
          isFalse,
          reason: 'Forbidden third-party sink reference ${pattern.pattern} in ${file.path}',
        );
      }
    }
  });

  test('sender_no_session_material', () async {
    final senderFile = File('lib/src/data/support_report/report_sender.dart');
    expect(senderFile.existsSync(), isTrue);
    final source = senderFile.readAsStringSync();

    final forbiddenInSender = <RegExp>[
      RegExp(r'Authorization', caseSensitive: false),
      RegExp(r'SessionStore', caseSensitive: false),
      RegExp(r'session_store', caseSensitive: false),
      RegExp(r'readToken', caseSensitive: false),
      RegExp(r'tabs_backend', caseSensitive: false),
      RegExp(r'\bCookie\b', caseSensitive: false),
    ];

    for (final pattern in forbiddenInSender) {
      expect(
        pattern.hasMatch(source),
        isFalse,
        reason: 'Forbidden session reference ${pattern.pattern} in report_sender.dart',
      );
    }

    // Runtime captured-request header scan.
    http.Request? captured;
    final sender = ReportSender(
      clientFactory: () => MockClient((request) async {
        captured = request;
        return http.Response('{"ref":"K7Q29M4D"}', 201);
      }),
    );

    final result = await sender.send(<String, Object?>{
      'v': 1,
      'ref': 'K7Q29M4D',
      'operation': 'user.report',
    });
    expect(result.isSent, isTrue);
    expect(captured, isNotNull);
    expect(
      captured!.headers.keys.map((k) => k.toLowerCase()).toSet(),
      equals(<String>{'content-type'}),
    );
    expect(captured!.headers['Content-Type'], equals('application/json'));
  });

  test('vocab_confinement', () {
    final allLibFiles = dartFilesUnder('lib');
    expect(allLibFiles, isNotEmpty);

    final deviceInfoImport = RegExp(r'package:device_info_plus/');
    final connectivityImport = RegExp(r'package:connectivity_plus/');

    for (final file in allLibFiles) {
      final normalized = file.path.replaceAll('\\', '/');
      final isInsideSupportReport =
          normalized.contains('/lib/src/data/support_report/') ||
          normalized.startsWith('lib/src/data/support_report/');
      final content = file.readAsStringSync();

      if (deviceInfoImport.hasMatch(content)) {
        expect(
          isInsideSupportReport,
          isTrue,
          reason: 'device_info_plus must be confined to support_report/, found in ${file.path}',
        );
      }
      if (connectivityImport.hasMatch(content)) {
        expect(
          isInsideSupportReport,
          isTrue,
          reason: 'connectivity_plus must be confined to support_report/, found in ${file.path}',
        );
      }
    }

    // Also verify banned OS/device identifiers are never read in support_report/.
    final supportFiles = dartFilesUnder('lib/src/data/support_report');
    final bannedDeviceReads = <RegExp>[
      RegExp(r'operatingSystemVersion'),
      RegExp(r'identifierForVendor'),
      RegExp(r'\.fingerprint\b'),
    ];
    for (final file in supportFiles) {
      final content = file.readAsStringSync();
      for (final pattern in bannedDeviceReads) {
        expect(
          pattern.hasMatch(content),
          isFalse,
          reason: 'Banned device/OS field ${pattern.pattern} in ${file.path}',
        );
      }
    }
  });
}
