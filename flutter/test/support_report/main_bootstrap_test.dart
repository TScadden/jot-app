import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/main.dart' show startSupportReporterBootstrap;
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/support_report/install_id.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';

void main() {
  test('reporter_init_unawaited', () async {
    final neverCompletes = Completer<({String version, String buildNumber})?>();
    final tempDir = await Directory.systemTemp.createTemp('bootstrap_unawaited_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final reporter = SupportReporter.forTesting(
      queue: ReportQueue(directoryProvider: () async => tempDir),
      installIdStore: InstallIdStore(
        directoryProvider: () async => tempDir,
        excludeFromBackup: (_) async {},
      ),
      settingsStore: SettingsStore(),
      appVersionLoader: () => neverCompletes.future,
      deviceInfoLoader: () async => (
        platform: ReportPlatform.android,
        osVersion: '15',
        deviceModel: 'Pixel 8',
      ),
      connectivityLoader: () async => Transport.wifi,
      connectivityStream: () => const Stream<Transport>.empty(),
    );
    addTearDown(() async {
      if (!neverCompletes.isCompleted) {
        neverCompletes.complete(null);
      }
      reporter.dispose();
    });

    // Must return immediately without awaiting init().
    final sw = Stopwatch()..start();
    startSupportReporterBootstrap(reporter: reporter);
    sw.stop();

    expect(sw.elapsedMilliseconds, lessThan(200));
    expect(reporter.isInitialized, isFalse);

    // Also verify main.dart invokes startSupportReporterBootstrap() inside _bootstrap.
    final mainSource = File('lib/main.dart').readAsStringSync();
    expect(mainSource.contains('startSupportReporterBootstrap'), isTrue);
  });
}
