import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/features/tools/key_metrics_screen.dart';

import 'test_helpers.dart';

// ── Vera NO SIGN discharge (PR #287, crew/apple-p1-ios-audit) ────
//
// Fail-first regression tests for the two iOS file hand-off
// defects fixed on the branch:
//
//  (1) Report flows on iOS wired the Android-only Downloads copy
//      unconditionally, so every generated report claimed "could
//      not be saved to Downloads" even though the report itself
//      saved and shared fine. The fix gates the wiring on
//      Android (`_platformSaveToDownloads` in the page): off
//      Android no Downloads copy is attempted and the ready
//      outcome's `downloadsSaved` stays null, which hides the
//      dialog's Downloads line and selects the plain decline
//      snackbar. These tests drive the REAL page with NO injected
//      saveToDownloads seam — the production wiring decides —
//      under an off-Android platform override, with the bridge
//      channel mocked to behave exactly like the iOS bridge
//      (savePdfToDownloads not implemented).
//
//  (2) Key Metrics CSV export on iOS always called the
//      Android-only bridge method `exportCsvFile`, which the iOS
//      bridge does not implement, so export always failed. The
//      fix branches on iOS to a temp-file + SharePlus share. The
//      test drives the REAL screen's export dialog under an iOS
//      platform override with the SharePlus and path_provider
//      channels mocked, and asserts the share path is taken and
//      `exportCsvFile` is never called.
//
// Both groups include an Android control that passes on base and
// fix alike, proving the failures are specific to the off-Android
// wiring. Every symbol used here exists on the base
// (release/vc100116 @ c1527cf6): the iOS tests fail there on
// assertions, not on compile errors.

// ── Report fakes (mirrors of the report_pdf_trio_fix fakes) ─────

class _FakeBackend extends TabsBackend {
  List<QuickLogCategory> categories = const [];
  List<QuickLogEntry> entries = const [];

  _FakeBackend() : super(sessionStore: FakeSessionStore());

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => <String, dynamic>{};

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => categories;

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => entries;

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => const [];

  @override
  Future<
    ({
      int? statusCode,
      Map<String, dynamic>? body,
      String? serverError,
      AiTransportFailure? transportFailure,
    })
  >
  postAiDetailed(
    String path,
    Map<String, dynamic> body, {
    Duration? timeoutOverride,
  }) async {
    return (
      statusCode: 200,
      body: {'result': '[SECTION] USER SUMMARY\nAll good.'},
      serverError: null,
      transportFailure: null,
    );
  }
}

class _FakeHc extends HealthConnectService {
  bool connected = true;

  @override
  Future<bool> isConnected() async => connected;
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async => const [];
  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      const [];
  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days) async =>
      const [];
  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      const [];
  @override
  Future<double?> readHrvRmssd(String dateStr) async => null;
  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days) async {
    return const [];
  }
}

QuickLogCategory _cat(String id, String name) => QuickLogCategory(
  id: id,
  name: name,
  icon: 'x',
  colorHex: '#FF0000',
  isDefault: true,
  sortOrder: int.tryParse(id) ?? 0,
);

QuickLogEntry _entry(String id, String catId, int ts) => QuickLogEntry(
  id: id,
  categoryId: catId,
  body: 'b$id',
  chips: '',
  manualText: '',
  timestamp: ts,
);

// ── Key Metrics fake HC (mirrors the ws2_migration_r70 fake) ────

class _FakeHcKm extends HealthConnectService {
  bool connected = true;

  /// True: the bridge implements exportCsvFile and it succeeds
  /// (Android). False: the bridge does not implement it — the
  /// real service's MissingPluginException path, which records
  /// NO_CHANNEL and returns false (iOS).
  bool csvBridgeImplemented = true;

  int exportCsvCalls = 0;
  String? exportedFileName;

  @override
  Future<HcAvailability> probeAvailability() async => HcAvailability(
    serviceAvailable: true,
    grantedPermissions: connected
        ? HealthConnectService.requiredPermissions
        : const <String>{},
    bridgeErrorCode: null,
    stepsProbe: connected ? HcReadProbeOutcome.ok : null,
    persistedConnected: connected,
  );

  @override
  Future<HcAvailability> probeGrantState() => probeAvailability();

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
    int days,
  ) async => [(date: _today(), bpm: 58)];
  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
    int days,
  ) async => const [];
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async => [(date: _today(), mins: 450, deep: 60)];
  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      const [];
  @override
  Future<double?> readHrvRmssd(String dateStr) async => null;
  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async =>
      const [];
  @override
  Future<int?> readRestingHeartRate(String dateStr) async => null;
  @override
  Future<double?> readLatestWeightKg() async => null;
  @override
  Future<double?> readRespiratoryRate(String dateStr) async => null;
  @override
  Future<double?> readOxygenSaturation(String dateStr) async => null;

  @override
  Future<bool> exportCsvFile({
    required String fileName,
    required String content,
  }) async {
    exportCsvCalls++;
    exportedFileName = fileName;
    if (!csvBridgeImplemented) {
      // The iOS bridge returns notImplemented; the real Dart
      // wrapper catches MissingPluginException, notes NO_CHANNEL
      // and returns false.
      lastReadErrorCode = 'NO_CHANNEL';
      return false;
    }
    return true;
  }
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _today() {
  final now = DateTime.now();
  return _ds(DateTime(now.year, now.month, now.day));
}

void main() {
  // ── (a) Report Downloads gating ───────────────────────────────

  group('iOS hand-off (a): report Downloads wiring off Android', () {
    const hcChannel = MethodChannel(HealthConnectService.channelName);
    final bridgeCalls = <MethodCall>[];

    setUp(() {
      bridgeCalls.clear();
      final mem = <String, String>{};
      HealthHistoryStore.instance.debugSetStore(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      HealthHistoryStore.instance.debugReset();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(hcChannel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    /// Mock the bridge channel. On iOS the bridge does not
    /// implement savePdfToDownloads (MissingPluginException,
    /// exactly what the Swift plugin's notImplemented produces);
    /// on Android it succeeds.
    void mockBridge({required bool iosBridge}) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(hcChannel, (call) async {
            bridgeCalls.add(call);
            if (call.method == 'savePdfToDownloads') {
              if (iosBridge) {
                throw MissingPluginException(
                  'savePdfToDownloads not implemented on iOS',
                );
              }
              return true;
            }
            return null;
          });
    }

    int downloadsAttempts() =>
        bridgeCalls.where((c) => c.method == 'savePdfToDownloads').length;

    /// Pump the real page with production Downloads wiring (no
    /// saveToDownloads seam injected) and generate a report,
    /// landing on the share confirmation dialog.
    Future<void> pumpAndGenerate(WidgetTester tester) async {
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      final backend = _FakeBackend()
        ..categories = [_cat('1', 'Symptoms'), _cat('5', 'Sleep')]
        ..entries = [_entry('1', '1', DateTime.now().millisecondsSinceEpoch)];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ProgressReportsPage(
                  profileData: const SettingsProfileData(isUnlimited: true),
                  backend: backend,
                  store: store,
                  healthConnectService: _FakeHc(),
                  savePdf: (bytes, name) async => '/tmp/$name',
                  sharePdf: (bytes, name) async {},
                  // NOTE: no saveToDownloads — the page's own
                  // platform wiring under test decides.
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('progress_generate_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('progress_generate_button')));
      // Generation includes real-async work (asset/font loads and
      // bridge probes) whose futures only complete on the real
      // event loop; interleave runAsync turns with fake-async
      // pumps until the confirmation dialog lands. (The same flow
      // in report_pdf_trio_fix_test only completes standalone with
      // this interleave; in a full-file run earlier tests warm it.)
      for (
        var i = 0;
        i < 100 && find.text('Share health report').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () async =>
              Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Share health report'), findsOneWidget);
    }

    testWidgets(
      'iOS platform: no Downloads copy attempted, downloadsSaved '
      'stays null (no Downloads line, plain decline snackbar)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        mockBridge(iosBridge: true);
        await pumpAndGenerate(tester);

        // No Downloads copy was attempted over the bridge.
        expect(downloadsAttempts(), 0);
        // downloadsSaved == null → the dialog carries NO Downloads
        // line at all (neither the success nor the failure copy).
        expect(
          find.text('A copy was also saved to your Downloads folder.'),
          findsNothing,
        );
        expect(
          find.text(
            'This report could not be saved to Downloads. It is saved in the app and you can still share it now.',
          ),
          findsNothing,
        );
        // Declining shows the null-branch snackbar: the report is
        // saved in the app, with no false Downloads failure claim.
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Report saved in the app. Export again any time to share it.',
          ),
          findsOneWidget,
        );
        // Reset inside the body: the test binding verifies
        // foundation debug vars are unset before tearDown runs.
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'Android control: Downloads copy attempted once and reported '
      'as saved (passes on base and fix alike)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        mockBridge(iosBridge: false);
        await pumpAndGenerate(tester);

        expect(downloadsAttempts(), 1);
        expect(
          find.text('A copy was also saved to your Downloads folder.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Report saved in Downloads and in the app. Export again any time to share it.',
          ),
          findsOneWidget,
        );
        debugDefaultTargetPlatformOverride = null;
      },
    );
  });

  // ── (b) Key Metrics CSV export branch ─────────────────────────

  group('iOS hand-off (b): Key Metrics CSV export branch', () {
    const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
    const pathProviderChannel = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    final shareCalls = <MethodCall>[];
    late Directory tempDir;

    setUp(() {
      shareCalls.clear();
      tempDir = Directory.systemTemp.createTempSync('km_ios_export_');
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, null);
      debugDefaultTargetPlatformOverride = null;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    void mockShareAndPaths() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, (call) async {
            shareCalls.add(call);
            return 'dev.fluttercommunity.plus/share/success';
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
            if (call.method == 'getTemporaryDirectory') return tempDir.path;
            if (call.method == 'getApplicationDocumentsDirectory') {
              return tempDir.path;
            }
            if (call.method == 'getApplicationSupportDirectory') {
              return tempDir.path;
            }
            return null;
          });
    }

    TabsBackend backend() {
      final store = FakeSessionStore()..token = 'tok';
      return TabsBackend(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'profile': {'weightKg': 70},
            }),
            200,
          ),
        ),
        sessionStore: store,
      );
    }

    Future<_FakeHcKm> pumpScreen(
      WidgetTester tester, {
      required bool csvBridgeImplemented,
    }) async {
      final mem = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      store.debugReset();
      await store.mergeRefresh([
        DailyBiometrics(date: _today(), restingHrBpm: 61, sleepMinutes: 432),
      ]);
      final hc = _FakeHcKm()..csvBridgeImplemented = csvBridgeImplemented;
      await tester.pumpWidget(
        MaterialApp(
          home: KeyMetricsScreen(
            backend: backend(),
            healthConnect: hc,
            historyQueries: HealthHistoryQueries(hc: hc, store: store),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return hc;
    }

    /// Tap through the export dialog, then alternate real-async
    /// turns (the iOS path writes a real temp file via dart:io)
    /// with fake-async pumps until the hand-off lands.
    Future<void> driveExport(
      WidgetTester tester,
      _FakeHcKm hc,
    ) async {
      await tester.tap(find.byIcon(Icons.download));
      await tester.pumpAndSettle();
      expect(find.text('Export Biometrics CSV'), findsOneWidget);
      await tester.tap(find.text('Export'));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () async =>
              Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (shareCalls.isNotEmpty || hc.exportCsvCalls > 0) break;
      }
      await tester.pumpAndSettle();
    }

    testWidgets(
      'iOS platform: share path taken (temp CSV + SharePlus), '
      'exportCsvFile never called',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        mockShareAndPaths();
        // The iOS bridge does not implement exportCsvFile.
        final hc = await pumpScreen(tester, csvBridgeImplemented: false);
        await driveExport(tester, hc);

        // The Android-only bridge export was NOT used.
        expect(hc.exportCsvCalls, 0);
        // The share sheet was invoked exactly once.
        expect(shareCalls, hasLength(1));
        expect(shareCalls.single.method, 'share');
        // The CSV was written to the temp directory for the share,
        // carrying the seeded day's row.
        final written = File('${tempDir.path}/jot_metrics_30d.csv');
        expect(written.existsSync(), isTrue);
        expect(written.readAsStringSync(), contains(_today()));
        // And no failure was reported to the user.
        expect(find.textContaining('Export failed'), findsNothing);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'Android control: exportCsvFile used, share sheet untouched '
      '(passes on base and fix alike)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        mockShareAndPaths();
        final hc = await pumpScreen(tester, csvBridgeImplemented: true);
        await driveExport(tester, hc);

        expect(hc.exportCsvCalls, 1);
        expect(hc.exportedFileName, 'jot_metrics_30d.csv');
        expect(shareCalls, isEmpty);
        expect(find.textContaining('Export failed'), findsNothing);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  });
}
