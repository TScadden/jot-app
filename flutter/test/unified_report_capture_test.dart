// Unified Report — visual capture harness for the rebuilt
// Progress Reports screen (Mock B v3 comparison). Frames:
// 360dp + 390dp dark, 390dp light. Output dir:
// $UNIFIED_CAPTURE_OUT, default ~/workspace/build-unified-report/captures.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/report_ready_notification.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_notification.dart';
import 'package:tabs_lab/src/data/weekly_report.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

import 'test_helpers.dart';
import 'unified_report_app_test.dart' as fixtures;

class _Backend extends TabsBackend {
  _Backend() : super(sessionStore: FakeSessionStore());

  @override
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      (isUnlimited: true, isAdmin: false);

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => <String, dynamic>{};

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => [
        QuickLogCategory(
            id: '1',
            name: 'Symptoms',
            icon: 'x',
            colorHex: '#FF0000',
            isDefault: true,
            sortOrder: 0),
      ];

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => [
        for (var h = 0; h < 12; h++)
          QuickLogEntry(
            id: 'e$h',
            categoryId: '1',
            body: 'entry',
            chips: '',
            manualText: '',
            timestamp: DateTime(2026, 11, 20, 6 + h).millisecondsSinceEpoch,
          ),
      ];

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => const [];
}

class _Notifier implements ReportReadyNotifier {
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showReportReady() async => true;
}

void main() {
  testWidgets('capture the rebuilt Progress Reports screen', (tester) async {
    final outDir = Directory(
      Platform.environment['UNIFIED_CAPTURE_OUT'] ??
          '${Platform.environment['HOME']}/workspace/build-unified-report/captures',
    );
    await tester.runAsync(() => outDir.create(recursive: true));
    final rootKey = GlobalKey();

    await tester.runAsync(() async {
      final loader = FontLoader('Nunito');
      loader.addFont(rootBundle.load('assets/fonts/Nunito-Variable.ttf'));
      await loader.load();
      final iconsFile = File(
        '${Platform.environment['HOME']}/workspace/tools/flutter/bin/cache/'
        'artifacts/material_fonts/MaterialIcons-Regular.otf',
      );
      if (await iconsFile.exists()) {
        final icons = await iconsFile.readAsBytes();
        final iconLoader = FontLoader('MaterialIcons');
        iconLoader.addFont(
          Future.value(ByteData.view(Uint8List.fromList(icons).buffer)),
        );
        await iconLoader.load();
      }
    });

    Future<void> capture(String name) async {
      final boundary = rootKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
        final byteData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(byteData!.buffer.asUint8List());
      });
    }

    Future<void> pumpFrame(double width, Brightness brightness) async {
      NotelColors.setBrightness(brightness);
      tester.view.physicalSize = Size(width * 2, 1700 * 2);
      tester.view.devicePixelRatio = 2.0;
      final mem = <String, String>{
        SettingsStore.reportLastMetricsKey:
            jsonEncode(fixtures.unifiedObject()),
        SettingsStore.reportLastPdfPathKey: '/tmp/r.pdf',
        SettingsStore.reportLastPdfNameKey: 'r.pdf',
      };
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      final weeklyStore = WeeklyReportStore.inMemory({});
      for (final (ws, we) in [
        ('2026-11-09', '2026-11-15'),
        ('2026-11-16', '2026-11-22'),
      ]) {
        await weeklyStore.upsert(WeeklyArchiveRecord(
          weekStartKey: ws,
          weekEndKey: we,
          generatedAtMs: DateTime(2026, 11, 23).millisecondsSinceEpoch,
          fileName: 'weekly.pdf',
          savedPath: '/tmp/weekly.pdf',
          label: WeeklyCompleteness.complete,
          blockedSections: const [],
          dailyScoreDays: 7,
          sleepNights: 7,
          loggedDays: 5,
          completeDays: 6,
          avgScoreCompleteDays: 60.0,
        ));
      }
      await tester.pumpWidget(
        RepaintBoundary(
          key: rootKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              fontFamily: 'Nunito',
              brightness: brightness,
              scaffoldBackgroundColor: NotelColors.background,
            ),
            home: Scaffold(
              backgroundColor: NotelColors.background,
              appBar: AppBar(
                backgroundColor: NotelColors.background,
                title: const Text('Progress Reports'),
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ProgressReportsPage(
                  profileData: const SettingsProfileData(),
                  backend: _Backend(),
                  store: store,
                  reportReadyNotifier: _Notifier(),
                  healthConnectService: HealthConnectService(),
                  savePdf: (bytes, name) async => '/tmp/$name',
                  saveToDownloads: (bytes, name) async => true,
                  sharePdf: (bytes, name) async {},
                  weeklyStore: weeklyStore,
                  weeklyNotifier: WeeklySilentNotifier(),
                  weeklyBackgroundAccessCheck: () async => true,
                  weeklyClock: () => DateTime(2026, 11, 23, 12),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pumpFrame(360, Brightness.dark);
    await capture('progress_reports_unified_360_dark_20261130');
    await pumpFrame(390, Brightness.dark);
    await capture('progress_reports_unified_390_dark_20261130');
    await pumpFrame(390, Brightness.light);
    await capture('progress_reports_unified_390_light_20261130');
    NotelColors.setBrightness(Brightness.dark);
  });
}
