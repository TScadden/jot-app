import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/support_report/install_id.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('support_report_install_id_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('install_id_rotates_30d_and_signout: rotates at 30 days', () async {
    var clock = DateTime.utc(2026, 12, 1, 10, 0, 0);
    final store = InstallIdStore(
      directoryProvider: () async => tempDir,
      now: () => clock,
      excludeFromBackup: (_) async {},
    );

    // Lazy creation: file does not exist before first call.
    final installFile = File(
      '${tempDir.path}${Platform.pathSeparator}support_report${Platform.pathSeparator}install.json',
    );
    expect(installFile.existsSync(), isFalse);

    final first = await store.getOrCreate();
    expect(isUuidV4(first), isTrue);
    expect(installFile.existsSync(), isTrue);

    // Persists across reload within 30 days (29d 23h).
    clock = clock.add(const Duration(days: 29, hours: 23));
    final reloaded = InstallIdStore(
      directoryProvider: () async => tempDir,
      now: () => clock,
      excludeFromBackup: (_) async {},
    );
    expect(await reloaded.getOrCreate(), equals(first));

    // Rotates at >= 30 days.
    clock = clock.add(const Duration(hours: 2));
    final rotated = await reloaded.getOrCreate();
    expect(isUuidV4(rotated), isTrue);
    expect(rotated, isNot(equals(first)));

    // Corrupt file is deleted and recreated with a fresh valid UUIDv4.
    await installFile.writeAsString('<<<corrupt>>>');
    final recovered = await reloaded.getOrCreate();
    expect(isUuidV4(recovered), isTrue);
    expect(recovered, isNot(equals(rotated)));
  });

  test('install_id_rotates_30d_and_signout: sign-out deletes', () async {
    final clock = DateTime.utc(2026, 12, 13, 10, 0, 0);
    final store = InstallIdStore(
      directoryProvider: () async => tempDir,
      now: () => clock,
      excludeFromBackup: (_) async {},
    );

    final first = await store.getOrCreate();
    final installFile = File(
      '${tempDir.path}${Platform.pathSeparator}support_report${Platform.pathSeparator}install.json',
    );
    expect(installFile.existsSync(), isTrue);

    await store.clearOnSignOut();
    expect(installFile.existsSync(), isFalse);

    final afterSignOut = await store.getOrCreate();
    expect(isUuidV4(afterSignOut), isTrue);
    expect(afterSignOut, isNot(equals(first)));
  });

  test('install_id_backup_excluded: Android rules + iOS handler declared', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml');
    expect(manifest.existsSync(), isTrue);
    final manifestText = manifest.readAsStringSync();
    expect(
      manifestText,
      contains('android:fullBackupContent="@xml/backup_rules"'),
    );
    expect(
      manifestText,
      contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
    );

    final backupRules = File('android/app/src/main/res/xml/backup_rules.xml');
    expect(backupRules.existsSync(), isTrue);
    final backupText = backupRules.readAsStringSync();
    expect(backupText, contains('domain="file"'));
    expect(backupText, contains('path="support_report/"'));

    final extractionRules = File('android/app/src/main/res/xml/data_extraction_rules.xml');
    expect(extractionRules.existsSync(), isTrue);
    final extractionText = extractionRules.readAsStringSync();
    expect(extractionText, contains('<cloud-backup>'));
    expect(extractionText, contains('<device-transfer>'));
    expect(
      RegExp(r'domain="file"[^>]*path="support_report/"').allMatches(extractionText).length,
      greaterThanOrEqualTo(2),
      reason: 'Both cloud-backup and device-transfer must exclude file/support_report/',
    );

    // iOS native backup-exclusion channel handler (NSURLIsExcludedFromBackupKey).
    final appDelegate = File('ios/Runner/AppDelegate.swift');
    expect(appDelegate.existsSync(), isTrue);
    final swiftText = appDelegate.readAsStringSync();
    expect(swiftText, contains('com.notel.tabs/support_report_backup'));
    expect(swiftText, contains('excludeFromBackup'));
    expect(swiftText, contains('isExcludedFromBackup'));
  });

  test('install_id_backup_excluded: iOS flag set on mint', () async {
    final excludedPaths = <String>[];
    final store = InstallIdStore(
      directoryProvider: () async => tempDir,
      now: () => DateTime.utc(2026, 12, 13, 10, 0, 0),
      excludeFromBackup: (path) async {
        excludedPaths.add(path);
      },
    );

    await store.getOrCreate();
    expect(excludedPaths.length, equals(1));
    expect(excludedPaths.single, endsWith('support_report'));
  });
}
