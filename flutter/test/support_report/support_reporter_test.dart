import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/support_report/install_id.dart';
import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';

void main() {
  late Directory tempDir;
  late Map<String, String> settingsBacking;
  late SettingsStore settingsStore;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('support_report_facade_test_');
    settingsBacking = <String, String>{};
    settingsStore = SettingsStore.withStorage(
      read: (k) async => settingsBacking[k],
      write: (k, v) async => settingsBacking[k] = v,
      delete: (k) async => settingsBacking.remove(k),
    );
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  FailureInput sampleFailure({DateTime? failedAt}) => FailureInput(
        operation: Operation.habitCheckin,
        failureKind: FailureKind.httpError,
        errorClass: ErrorClass.none,
        errorCode: ClientErrorCode.httpRefused,
        httpStatus: 400,
        serverCode: ServerCode.categoryRefInvalid,
        durationMs: 120,
        attempts: 1,
        failedAt: failedAt ?? DateTime.utc(2026, 12, 13, 12, 0, 0),
        utcOffsetMin: -360,
      );

  test('reporter_throw_never_breaks_write', () async {
    final zoneErrors = <Object>[];

    await runZonedGuarded(() async {
      // 1. Deliberately throwing builder leaves observed operation unchanged.
      final reporter = SupportReporter.forTesting(
        queue: ReportQueue(directoryProvider: () async => tempDir),
        installIdStore: InstallIdStore(
          directoryProvider: () async => tempDir,
          excludeFromBackup: (_) async {},
        ),
        sender: ReportSender(
          clientFactory: () => MockClient((_) async => http.Response('', 201)),
        ),
        settingsStore: settingsStore,
        builder: ({
          required input,
          required context,
          required ref,
          required breadcrumbs,
        }) {
          throw StateError('deliberate builder throw');
        },
        appVersionLoader: () async => (version: '1.0.0', buildNumber: '100270'),
        deviceInfoLoader: () async => (
          platform: ReportPlatform.android,
          osVersion: '14',
          deviceModel: 'Pixel 7',
        ),
        connectivityLoader: () async => Transport.wifi,
        connectivityStream: () => const Stream<Transport>.empty(),
      );
      await reporter.init();

      var observedWriteRolledBack = false;
      String? snackbarMessage;
      ReportHandle? handle;

      // Simulated observed operation: existing behavior runs first, reporter after.
      const backendOk = false;
      if (!backendOk) {
        observedWriteRolledBack = true;
        snackbarMessage = 'Could not update that habit. Check your connection and try again.';
        handle = reporter.captureFailure(sampleFailure());
      }

      expect(observedWriteRolledBack, isTrue);
      expect(
        snackbarMessage,
        equals('Could not update that habit. Check your connection and try again.'),
      );
      expect(handle, isNull);
      await reporter.flushPendingWorkForTest();
      reporter.dispose();

      // 2. Deliberately throwing queue store produces zero zone errors.
      final throwingQueue = ReportQueue(
        directoryProvider: () async => throw const FileSystemException('disk failed'),
      );
      final throwingReporter = SupportReporter.forTesting(
        queue: throwingQueue,
        installIdStore: InstallIdStore(
          directoryProvider: () async => throw const FileSystemException('disk failed'),
          excludeFromBackup: (_) async {},
        ),
        sender: ReportSender(
          clientFactory: () => MockClient((_) async => throw const SocketException('offline')),
        ),
        settingsStore: settingsStore,
        appVersionLoader: () async => throw Exception('pkg fail'),
        deviceInfoLoader: () async => throw Exception('device fail'),
        connectivityLoader: () async => throw Exception('conn fail'),
        connectivityStream: () => Stream<Transport>.error(Exception('stream fail')),
      );

      unawaited(throwingReporter.init());
      final h2 = throwingReporter.captureFailure(sampleFailure());
      expect(h2, isNotNull); // Built in memory; persistence drop is silent.
      await throwingReporter.flushPendingWorkForTest();
      throwingReporter.dispose();
    }, (error, stack) {
      zoneErrors.add(error);
    });

    expect(zoneErrors, isEmpty, reason: 'Reporter must never leak unhandled zone errors');
  });

  test('queue_unchanged_or_dropped_only', () async {
    var clock = DateTime.utc(2026, 12, 13, 12, 0, 0);
    var sentPayloads = <Map<String, Object?>>[];
    var nextStatus = 500;

    final queue = ReportQueue(
      directoryProvider: () async => tempDir,
      now: () => clock,
    );
    final installStore = InstallIdStore(
      directoryProvider: () async => tempDir,
      now: () => clock,
      excludeFromBackup: (_) async {},
    );
    final reporter = SupportReporter.forTesting(
      queue: queue,
      installIdStore: installStore,
      sender: ReportSender(
        clientFactory: () => MockClient((req) async {
          if (nextStatus == -1) {
            throw const SocketException('offline');
          }
          sentPayloads.add(<String, Object?>{'url': req.url.toString()});
          return http.Response('', nextStatus);
        }),
        now: () => clock,
      ),
      settingsStore: settingsStore,
      now: () => clock,
      appVersionLoader: () async => (version: '1.0.0', buildNumber: '100270'),
      deviceInfoLoader: () async => (
        platform: ReportPlatform.android,
        osVersion: '14',
        deviceModel: 'Pixel 7',
      ),
      connectivityLoader: () async => Transport.wifi,
      connectivityStream: () => const Stream<Transport>.empty(),
    );
    await reporter.init();

    // Auto-send defaults OFF (J-C 9).
    expect(reporter.autoSend, isFalse);

    // Capture a failure while auto-send is OFF -> queued with consent: none, not sent.
    final handle = reporter.captureFailure(sampleFailure(failedAt: clock));
    expect(handle, isNotNull);
    await reporter.flushPendingWorkForTest();

    var entries = await queue.listEntries();
    expect(entries.length, equals(1));
    expect(entries.single.consent, equals(QueuedReportConsent.none));
    expect(sentPayloads, isEmpty);

    // Turning auto-send ON must NOT send already-queued reports (J-C 9).
    await reporter.setAutoSend(true);
    await reporter.tryFlush();
    await reporter.flushPendingWorkForTest();
    expect(sentPayloads, isEmpty);
    expect((await queue.listEntries()).length, equals(1));

    // Offline manual send keeps report queued.
    nextStatus = -1;
    final offlineResult = await reporter.sendNow(handle!);
    expect(offlineResult.sent, isFalse);
    entries = await queue.listEntries();
    expect(entries.length, equals(1));
    expect(entries.single.consent, equals(QueuedReportConsent.manual));

    // 401 drops and deletes from queue with no fallback.
    nextStatus = 401;
    clock = clock.add(const Duration(minutes: 5));
    await reporter.tryFlush();
    expect(await queue.listEntries(), isEmpty);

    // Turning auto-send OFF downgrades auto-consented entries to none.
    nextStatus = -1;
    final autoHandle = reporter.captureRevert(
      operation: Operation.summaryComplete,
      revert: const RevertDetail(
        entity: RevertEntity.summaryCompletion,
        reason: RevertReason.completionEntryFailed,
        msSinceWrite: 200,
        pending: 0,
      ),
      errorClass: ErrorClass.none,
      errorCode: ClientErrorCode.writePartial,
      httpStatus: 400,
      serverCode: ServerCode.categoryRefInvalid,
      attempts: 1,
      failedAt: clock,
    );
    expect(autoHandle, isNotNull);
    await reporter.flushPendingWorkForTest();
    expect((await queue.listEntries()).single.consent, equals(QueuedReportConsent.auto));

    await reporter.setAutoSend(false);
    expect((await queue.listEntries()).single.consent, equals(QueuedReportConsent.none));

    // Sign-out deletes queue, install id, and clears breadcrumbs.
    reporter.crumb(Crumb.screenHabits);
    reporter.onSignedOut();
    await reporter.flushPendingWorkForTest();
    expect(await queue.listEntries(), isEmpty);

    reporter.dispose();
  });

  test('init_idempotent_and_unawaited_safe', () async {
    var appVersionCalls = 0;
    var deviceInfoCalls = 0;
    final connectivityController = StreamController<Transport>.broadcast();

    final reporter = SupportReporter.forTesting(
      queue: ReportQueue(directoryProvider: () async => tempDir),
      installIdStore: InstallIdStore(
        directoryProvider: () async => tempDir,
        excludeFromBackup: (_) async {},
      ),
      sender: ReportSender(
        clientFactory: () => MockClient((_) async => http.Response('', 201)),
      ),
      settingsStore: settingsStore,
      appVersionLoader: () async {
        appVersionCalls++;
        return (version: '1.0.0', buildNumber: '100270');
      },
      deviceInfoLoader: () async {
        deviceInfoCalls++;
        return (
          platform: ReportPlatform.android,
          osVersion: '14',
          deviceModel: 'Pixel 7',
        );
      },
      connectivityLoader: () async => Transport.wifi,
      connectivityStream: () => connectivityController.stream,
    );

    // Safe to call unawaited and safe to call captureFailure before init finishes.
    final initFuture1 = reporter.init();
    final initFuture2 = reporter.init();
    final earlyHandle = reporter.captureFailure(sampleFailure());
    expect(earlyHandle, isNotNull);

    await Future.wait([initFuture1, initFuture2]);
    // Third call after completion is also a no-op.
    await reporter.init();

    expect(reporter.isInitialized, isTrue);
    expect(appVersionCalls, equals(1));
    expect(deviceInfoCalls, equals(1));

    await reporter.flushPendingWorkForTest();
    await connectivityController.close();
    reporter.dispose();
  });

  test('unbootstrapped_reporter_is_inert_for_disk_and_timers', () async {
    var dirCalls = 0;
    var settingsWrites = 0;
    var sendCalls = 0;

    final unbootstrappedSettings = SettingsStore.withStorage(
      read: (_) async => null,
      write: (_, _) async {
        settingsWrites++;
      },
      delete: (_) async {
        settingsWrites++;
      },
    );

    final reporter = SupportReporter.forTesting(
      queue: ReportQueue(directoryProvider: () async {
        dirCalls++;
        return tempDir;
      }),
      installIdStore: InstallIdStore(
        directoryProvider: () async {
          dirCalls++;
          return tempDir;
        },
        excludeFromBackup: (_) async {},
      ),
      sender: ReportSender(
        clientFactory: () => MockClient((_) async {
          sendCalls++;
          return http.Response('', 201);
        }),
      ),
      settingsStore: unbootstrappedSettings,
      bootstrapped: false,
    );

    reporter.onSignedIn();
    expect(reporter.captureFailure(sampleFailure()), isNull);
    expect(
      reporter.captureOutboxRefusal(
        httpStatus: 400,
        serverCode: ServerCode.categoryRefInvalid,
      ),
      isNull,
    );
    reporter.setAppState(AppState.background);
    reporter.setAppState(AppState.foreground);
    await reporter.setAutoSend(true);
    expect(reporter.autoSend, isTrue);
    await reporter.setAutoSend(false);
    expect(reporter.autoSend, isFalse);
    await reporter.tryFlush();
    final sendNowResult =
        await reporter.sendNow(ReportHandle(ReportRef.generate()));
    expect(sendNowResult.sent, isFalse);
    final sendSettingsResult = await reporter.sendFromSettings();
    expect(sendSettingsResult.sent, isFalse);
    reporter.onSignedOut();
    await reporter.flushPendingWorkForTest();

    expect(dirCalls, 0);
    expect(settingsWrites, 0);
    expect(sendCalls, 0);
    reporter.dispose();
  });

  test('install_id_rotates_from_created_at_not_load (Vera F1)', () async {
    // Id created 29 days before the process loads it; 2 days later it is
    // 31 days old by created_at and must not appear in a new report.
    var clock = DateTime.utc(2026, 12, 13, 12, 0, 0);
    const oldId = '11111111-1111-4111-8111-111111111111';
    final supportDir = Directory('${tempDir.path}/${InstallIdStore.subDirName}')
      ..createSync(recursive: true);
    File('${supportDir.path}/${InstallIdStore.fileName}').writeAsStringSync(
      jsonEncode(<String, String>{
        'id': oldId,
        'created_at':
            clock.subtract(const Duration(days: 29)).toIso8601String(),
      }),
    );

    final seenIds = <String>[];
    final reporter = SupportReporter.forTesting(
      queue: ReportQueue(directoryProvider: () async => tempDir, now: () => clock),
      installIdStore: InstallIdStore(
        directoryProvider: () async => tempDir,
        now: () => clock,
        excludeFromBackup: (_) async {},
      ),
      sender: ReportSender(
        clientFactory: () => MockClient((_) async => http.Response('', 201)),
        now: () => clock,
      ),
      settingsStore: settingsStore,
      now: () => clock,
      builder: ({
        required input,
        required context,
        required ref,
        required breadcrumbs,
      }) {
        seenIds.add(context.installId);
        return ReportBuilder.build(
          input: input,
          context: context,
          ref: ref,
          breadcrumbs: breadcrumbs,
        );
      },
      appVersionLoader: () async => (version: '1.0.0', buildNumber: '100270'),
      deviceInfoLoader: () async => (
        platform: ReportPlatform.android,
        osVersion: '14',
        deviceModel: 'Pixel 7',
      ),
      connectivityLoader: () async => Transport.wifi,
      connectivityStream: () => const Stream<Transport>.empty(),
    );
    await reporter.init();

    reporter.captureFailure(sampleFailure(failedAt: clock)); // day 29
    await reporter.flushPendingWorkForTest();
    expect(seenIds.last, oldId);

    clock = clock.add(const Duration(days: 2)); // day 31 by created_at
    reporter.captureFailure(sampleFailure(failedAt: clock));
    await reporter.flushPendingWorkForTest();
    expect(seenIds.last, isNot(oldId));
    expect(
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
          .hasMatch(seenIds.last),
      isTrue,
    );
    reporter.dispose();
  });
}
