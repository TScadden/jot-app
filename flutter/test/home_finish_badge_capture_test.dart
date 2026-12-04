import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

import 'test_helpers.dart';

/// Home finish package — staged capture of the Today Summary
/// progress finish badge (A5). The full-Home fixture carries no
/// plan, so the badge never renders there; this stage pumps the
/// card on its cache seed (the production offline path, same
/// fixture as home_redesign_test's pumpSeededCard) and captures
/// it alone. Output dir: $HOME_FINISH_CAPTURE_OUT.

class _FakeHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: HcReadProbeOutcome.ok,
        persistedConnected: true,
      );
}

class _MemStore {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('capture: today finish badge stage (dark)', (tester) async {
    NotelColors.setBrightness(Brightness.dark);
    tester.view.physicalSize = const Size(1170, 1200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final planMem = _MemStore();
    final cacheMem = _MemStore();
    final planStore = TodayPlanStore.testInstance();
    planStore.debugSetStore(
        read: planMem.read, write: planMem.write, delete: planMem.delete);
    final cache = TodaySummaryCache.testInstance();
    cache.debugSetStore(
        read: cacheMem.read, write: cacheMem.write, delete: cacheMem.delete);
    await cache.save(
      email: 'a@x.com',
      todayStr: dateStrOf(DateTime.now()),
      plan: const TodayPlanData(
        items: [],
        plannedCount: 4,
        remainingCount: 3,
        overdueCount: 0,
        summaryText: '3 items remaining',
      ),
      trends: const [],
    );
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            backgroundColor: NotelColors.palette.background,
            body: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: TodaySummaryCard(
                backend: TabsBackend(
                  client: MockClient(
                      (request) async => http.Response('boom', 500)),
                  sessionStore: session,
                ),
                healthConnectService: _FakeHc(),
                planStore: planStore,
                summaryCache: cache,
                sessionStore: session,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    final badge = find.byKey(const ValueKey('todaySummaryProgressFinish'));
    expect(badge, findsOneWidget);
    final badgeRect = tester.getRect(badge);

    final outDir = Platform.environment['HOME_FINISH_CAPTURE_OUT'];
    if (outDir == null) {
      // Capture harness, not a behavior test: stand down when
      // no output dir is requested (e.g. the full gate suite).
      debugPrint('HOME_FINISH_CAPTURE_OUT unset — capture skipped');
      return;
    }
    await tester.runAsync(() async {
      final boundary = boundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 3.0);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$outDir/badge_dark.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      await File('$outDir/badge_dark.rects.json').writeAsString(jsonEncode({
        'finishBadge': {
          'left': badgeRect.left,
          'top': badgeRect.top,
          'width': badgeRect.width,
          'height': badgeRect.height,
        },
      }));
    });
  });
}
