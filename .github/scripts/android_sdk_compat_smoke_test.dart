// Device-QA-only integration test copied into flutter/integration_test/ at CI
// runner time. Production code never imports this file, and pubspec.yaml is
// kept unchanged in git.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/migraine_notification.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/widget_sync.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/shell/heart_sleep_mode.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

const String _hostBase = 'http://127.0.0.1:18765';
const String _syntheticEmail = 'qa-smoke@example.test';

class _UnavailableHc extends HealthConnectService {
  static const _snapshot = HcAvailability(
    serviceAvailable: false,
    grantedPermissions: {},
    bridgeErrorCode: null,
    stepsProbe: HcReadProbeOutcome.securityFailure,
    persistedConnected: false,
  );

  @override
  Future<HcAvailability> probeAvailability() async => _snapshot;

  @override
  Future<HcAvailability> probeGrantState() async => _snapshot;
}

class _FakeNotifier implements MigraineNotifier {
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showAttack(int elapsedMin) async => true;
  @override
  Future<void> cancel() async {}
  @override
  Future<bool> areNotificationsEnabled() async => true;
  @override
  Future<bool> launchMigrainePayload() async => false;
}

class _FakeGateway implements MigraineTrendsGateway {
  @override
  Future<bool> postEntry(QuickLogEntry entry) async => true;
  @override
  Future<String> resolveMigraineCategoryId() async => '7';
  @override
  Future<String> generateEntryId() async => '100';
  @override
  Future<bool?> entryExists(String entryId) async => true;
}

class _SyntheticSessionStore extends SessionStore {
  @override
  Future<String?> readToken() async => 'qa-synthetic-token';
  @override
  Future<String?> readRefreshToken() async => 'qa-synthetic-refresh';
  @override
  Future<String?> readEmail() async => _syntheticEmail;
  @override
  Future<String?> readUserId() async => 'qa-synthetic-user';
  @override
  Future<bool?> readEmailVerified() async => true;
}

MigraineController _testMigraineController() {
  final map = <String, String>{};
  return MigraineController(
    store: MigraineAttackStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    ),
    notifier: _FakeNotifier(),
    gateway: _FakeGateway(),
  );
}

MockClient _syntheticBackendClient() {
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  return MockClient((request) async {
    final path = request.url.path;
    final headers = {'content-type': 'application/json'};
    if (request.url.host == 'ipinfo.io') {
      return http.Response(
        '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
        200,
        headers: headers,
      );
    }
    if (path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'profile': {
            'reminders': '[]',
            'userLists': '[]',
            'medications': '[]',
            'conditions': '[]',
            'manualBloodPressureLogs': '[]',
            'focusState': '[]',
            'eventCounters': '[]',
            'isUnlimited': true,
            'isAdmin': false,
            'labs_access': false,
          },
          'entries': [
            {
              'id': '28',
              'categoryId': 7,
              'body': 'Synthetic morning walk',
              'timestamp': nowMs,
            },
          ],
          'categories': [
            {
              'id': 7,
              'name': 'General',
              'colorHex': '#CCCCCC',
              'isDefault': true,
              'sortOrder': 0,
            },
          ],
          'coachSessions': [],
          'coachMessages': [],
          'documents': [],
          'insights': [],
          'isUnlimited': true,
          'isAdmin': false,
        }),
        200,
        headers: headers,
      );
    }
    if (path == '/api/membership/status') {
      return http.Response(
        jsonEncode({'isUnlimited': true, 'isAdmin': false}),
        200,
        headers: headers,
      );
    }
    if (path == '/api/habits') {
      return http.Response(jsonEncode({'habits': []}), 200, headers: headers);
    }
    return http.Response(
      jsonEncode({'error': 'synthetic fixture unavailable'}),
      404,
      headers: headers,
    );
  });
}

Future<Map<String, dynamic>> _hostGet(
  String path, [
  Map<String, String>? query,
]) async {
  final uri = Uri.parse('$_hostBase$path').replace(queryParameters: query);
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(uri);
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) {
      throw StateError('Host request $uri failed (${res.statusCode}): $body');
    }
    return jsonDecode(body) as Map<String, dynamic>;
  } finally {
    client.close(force: true);
  }
}

Future<void> _hostLog(String event, Object detail) async {
  debugPrint('[smoke:$event] $detail');
  try {
    await _hostGet('/log', {'event': event, 'detail': detail.toString()});
  } catch (e) {
    debugPrint('[smoke:host_log_warn] $e');
  }
}

Future<void> _setMode({
  String? night,
  String? orient,
}) async {
  final params = <String, String>{
    if (night != null) 'night': night,
    if (orient != null) 'orient': orient,
  };
  final res = await _hostGet('/mode', params);
  await _hostLog('mode_switched', jsonEncode(res));
}

Future<void> _capture(String name) async {
  final res = await _hostGet('/capture', {'name': name});
  expect(res['ok'], isTrue, reason: 'capture $name failed: $res');
  debugPrint('[smoke:capture] ${res['file']} (${res['bytes']} bytes, '
      'nav=${res['navbar_overlay']}, ime=${res['ime_shown']}, rot=${res['rotation']})');
}

Future<void> _pumpFrames(WidgetTester tester, [int count = 10]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _activeDockFinder() => find.byType(NavDockSolid).evaluate().isNotEmpty
    ? find.byType(NavDockSolid)
    : find.byType(NavDock);

Future<void> _checkDockInsets(
  WidgetTester tester,
  String stepName,
) async {
  final dockFinder = _activeDockFinder();
  expect(dockFinder, findsOneWidget, reason: '$stepName: dock missing');
  final isSolid = find.byType(NavDockSolid).evaluate().isNotEmpty;
  final ctx = tester.element(dockFinder);
  final mq = MediaQuery.of(ctx);
  final dockClip =
      find.descendant(of: dockFinder, matching: find.byType(ClipRRect)).first;
  final dockRect = tester.getRect(dockClip);
  final expectedMargin = isSolid ? kNavDockSolidSideMargin : 16.0;
  final expectedBottomPad = isSolid
      ? navDockSolidBottomPadding(mq.viewPadding.bottom)
      : navDockBottomPadding(mq.viewPadding.bottom);

  await _hostLog(
    'insets',
    jsonEncode({
      'step': stepName,
      'size': {'w': mq.size.width, 'h': mq.size.height},
      'viewPadding': {
        'l': mq.viewPadding.left,
        't': mq.viewPadding.top,
        'r': mq.viewPadding.right,
        'b': mq.viewPadding.bottom,
      },
      'viewInsetsBottom': mq.viewInsets.bottom,
      'dock': {
        'solid': isSolid,
        'left': dockRect.left,
        'right': dockRect.right,
        'bottom': dockRect.bottom,
      },
    }),
  );

  // Only check dock clearances while the soft keyboard is closed.
  if (mq.viewInsets.bottom == 0) {
    expect(
      dockRect.left,
      greaterThanOrEqualTo(mq.viewPadding.left + expectedMargin - 1.0),
      reason: '$stepName: dock left overlaps left inset',
    );
    expect(
      dockRect.right,
      lessThanOrEqualTo(
        mq.size.width - mq.viewPadding.right - expectedMargin + 1.0,
      ),
      reason: '$stepName: dock right overlaps right inset',
    );
    expect(
      mq.size.height - dockRect.bottom,
      closeTo(expectedBottomPad, 1.5),
      reason: '$stepName: dock bottom inset mismatch',
    );
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('live Health Connect 1.1.0 native bridge responds without linkage error',
      (tester) async {
    const channel = MethodChannel(HealthConnectService.channelName);
    final available = await channel.invokeMethod<bool>('isAvailable');
    await _hostLog('hc_is_available', 'available=$available');
    expect(available, isA<bool>());

    try {
      final granted =
          await channel.invokeMethod<List<dynamic>>('getGrantedPermissions');
      await _hostLog(
        'hc_get_granted_permissions',
        'count=${granted?.length ?? 0} perms=$granted',
      );
      expect(granted, isA<List<dynamic>>());
    } on PlatformException catch (e) {
      // On API 33 without the Health Connect APK installed (or unavailable
      // provider on an emulator), CLIENT_UNAVAILABLE / GRANTED_CHECK_FAILED is
      // expected and confirms connect-client:1.1.0 loaded without crashing.
      await _hostLog(
        'hc_get_granted_permissions_platform_exception',
        'code=${e.code} message=${e.message}',
      );
      expect(
        const {'CLIENT_UNAVAILABLE', 'GRANTED_CHECK_FAILED'},
        contains(e.code),
        reason: 'Unexpected PlatformException from HC bridge: $e',
      );
    }
  });

  testWidgets(
      'MainShell Android 15/16/13 edge-to-edge, nav modes, keyboard, themes, rotation, and 5 screens',
      (tester) async {
    await _hostGet('/health');

    final mem = <String, String>{};
    Future<String?> readMem(String k) async => mem[k];
    Future<void> writeMem(String k, String v) async => mem[k] = v;
    Future<void> deleteMem(String k) async => mem.remove(k);

    HealthHistoryStore.instance
      ..debugReset()
      ..debugSetStore(read: readMem, write: writeMem, delete: deleteMem);
    OfflineSyncSnapshot.instance
      ..debugReset()
      ..debugSetStore(read: readMem, write: writeMem, delete: deleteMem);
    LogEntryOutbox.instance
      ..debugReset()
      ..debugSetStore(read: readMem, write: writeMem, delete: deleteMem);
    QuickLogCache.instance
      ..debugReset()
      ..debugSetStore(read: readMem, write: writeMem, delete: deleteMem);
    HomeDataCache.instance
      ..debugReset()
      ..debugSetStore(read: readMem, write: writeMem, delete: deleteMem);
    WidgetSync.debugSetBridge(save: (_, _) async {}, update: () async {});
    TabsBackend.debugResetSharedCaches();

    final settingsMap = <String, String>{};
    final settingsStore = SettingsStore.withStorage(
      read: (k) async => settingsMap[k],
      write: (k, v) async => settingsMap[k] = v,
      delete: (k) async => settingsMap.remove(k),
    );
    String? heartSleepRaw;
    final heartSleepStore = HeartSleepModeStore()
      ..debugSetIO(
        read: (_) async => heartSleepRaw,
        write: (_, v) async => heartSleepRaw = v,
      );

    final mockClient = _syntheticBackendClient();
    final backend = TabsBackend(
      client: mockClient,
      sessionStore: _SyntheticSessionStore(),
    );
    final weather = WeatherApiClient(client: mockClient);
    final phaseRes = await _hostGet('/phase');
    final phase = (phaseRes['phase'] as String?) ?? 'gestural';
    await _hostLog('smoke_phase', phase);
    final initialBrightness =
        phase == 'threebutton' ? Brightness.light : Brightness.dark;
    final brightnessNotifier = ValueNotifier<Brightness>(initialBrightness);
    final flutterErrors = <String>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      final summary = details.exceptionAsString();
      flutterErrors.add(summary);
      debugPrint('[smoke:flutter_error] $summary\n${details.stack}');
    };

    try {
      NotelColors.setBrightness(initialBrightness);

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            ValueListenableBuilder<Brightness>(
              valueListenable: brightnessNotifier,
              builder: (_, brightness, _) {
                final theme = brightness == Brightness.light
                    ? notelLightTheme()
                    : notelDarkTheme();
                return MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: theme,
                  builder: (_, child) => AnnotatedRegion<SystemUiOverlayStyle>(
                    value: notelSystemUiOverlayStyle(brightness),
                    child: child ?? const SizedBox.shrink(),
                  ),
                  home: MainShell(
                    email: _syntheticEmail,
                    settingsStore: settingsStore,
                    heartSleepModeStore: heartSleepStore,
                    quickLogBackend: backend,
                    weatherApi: weather,
                    healthConnectService: _UnavailableHc(),
                    migraineController: _testMigraineController(),
                  ),
                );
              },
            ),
          );
          await _pumpFrames(tester, 14);

          double currentBottomViewPadding() {
            final ctx = tester.element(_activeDockFinder());
            return MediaQuery.viewPaddingOf(ctx).bottom;
          }

          Future<void> tapDock(IconData icon) async {
            final f = find.descendant(
              of: _activeDockFinder(),
              matching: find.byIcon(icon),
            );
            expect(f, findsOneWidget, reason: 'dock icon $icon not found');
            await tester.tap(f);
            await _pumpFrames(tester, 12);
          }

          Future<void> visitAllAndCapture({
            required String prefix,
            required bool checkKeyboard,
          }) async {
            await tapDock(Icons.home);
            expect(find.byType(HomeScreen), findsOneWidget);
            await _checkDockInsets(tester, '${prefix}_home');
            await _capture('${prefix}_home');

            await tapDock(Icons.assignment);
            expect(find.byType(ToolsScreen), findsOneWidget);
            await _checkDockInsets(tester, '${prefix}_tools');
            await _capture('${prefix}_tools');

            await tapDock(Icons.edit);
            expect(find.byType(QuickLogScreen), findsOneWidget);
            await _checkDockInsets(tester, '${prefix}_quicklog');
            await _capture('${prefix}_quicklog');

            if (checkKeyboard) {
              final field = find.descendant(
                of: find.byType(QuickLogScreen),
                matching: find.byType(TextField),
              );
              expect(field, findsOneWidget, reason: '$prefix: Quick Log field');
              await tester.ensureVisible(field);
              await _pumpFrames(tester, 4);
              // Real tap (not enterText) so the actual Android soft keyboard opens.
              await tester.tap(field);
              await _pumpFrames(tester, 18);
              final ctx = tester.element(find.byType(QuickLogScreen));
              final imeInset = MediaQuery.viewInsetsOf(ctx).bottom;
              await _hostLog('${prefix}_keyboard_inset', 'bottom=$imeInset');
              expect(
                imeInset,
                greaterThan(0),
                reason: '$prefix: soft keyboard did not open (viewInsets.bottom=$imeInset)',
              );
              await _capture('${prefix}_quicklog_keyboard');

              FocusManager.instance.primaryFocus?.unfocus();
              await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
              await _hostGet('/ime', {'action': 'hide'});
              await _pumpFrames(tester, 12);
            }

            await tapDock(Icons.favorite);
            if (find.byType(SleepScreen).evaluate().isNotEmpty) {
              await tester.tap(find.byTooltip('Heart'));
              await _pumpFrames(tester, 10);
            }
            expect(find.byType(HeartScreen), findsOneWidget);
            await _checkDockInsets(tester, '${prefix}_heart');
            await _capture('${prefix}_heart');

            if (prefix == '03_landscape_dark') {
              final heartScroll = find.descendant(
                of: find.byType(HeartScreen),
                matching: find.byType(SingleChildScrollView),
              );
              expect(
                heartScroll,
                findsOneWidget,
                reason: '$prefix: HeartScreen SingleChildScrollView missing',
              );
              await tester.drag(heartScroll, const Offset(0, -240));
              await _pumpFrames(tester, 8);
              await tester.drag(heartScroll, const Offset(0, -240));
              await _pumpFrames(tester, 8);

              final dockFinder = _activeDockFinder();
              final appBarRect = tester.getRect(
                find.descendant(
                  of: find.byType(HeartScreen),
                  matching: find.byType(AppBar),
                ),
              );
              final dockRect = tester.getRect(
                find
                    .descendant(of: dockFinder, matching: find.byType(ClipRRect))
                    .first,
              );
              final titleRect =
                  tester.getRect(find.text('Connect Vital Signs'));
              final buttonRect = tester.getRect(
                find
                    .ancestor(
                      of: find.text('Link Health Connect'),
                      matching: find.byType(Material),
                    )
                    .first,
              );
              final clearanceDp = dockRect.top - buttonRect.bottom;
              await _hostLog(
                'landscape_heart_scrolled',
                jsonEncode({
                  'appBarBottom': appBarRect.bottom,
                  'dockTop': dockRect.top,
                  'titleTop': titleRect.top,
                  'titleBottom': titleRect.bottom,
                  'buttonTop': buttonRect.top,
                  'buttonBottom': buttonRect.bottom,
                  'titleClearanceDp': dockRect.top - titleRect.bottom,
                  'clearanceDp': clearanceDp,
                }),
              );
              expect(
                titleRect.top,
                greaterThanOrEqualTo(appBarRect.bottom - 0.5),
                reason: '$prefix: Connect Vital Signs clips behind AppBar',
              );
              expect(
                titleRect.bottom,
                lessThanOrEqualTo(dockRect.top),
                reason: '$prefix: Connect Vital Signs overlaps dock',
              );
              expect(
                buttonRect.top,
                greaterThanOrEqualTo(appBarRect.bottom - 0.5),
                reason: '$prefix: Link Health Connect clips behind AppBar',
              );
              expect(
                buttonRect.bottom,
                lessThanOrEqualTo(dockRect.top - 12.0),
                reason:
                    '$prefix: Link Health Connect must clear dock by >=12dp '
                    '(got ${clearanceDp.toStringAsFixed(1)}dp)',
              );
              await _capture('${prefix}_heart_scrolled');

              await tester.tap(find.text('Link Health Connect'));
              await _pumpFrames(tester, 10);
              expect(
                find.text('Connect Health Connect?'),
                findsOneWidget,
                reason: '$prefix: MF-3 disclosure dialog did not open on tap',
              );
              await _capture('${prefix}_heart_disclosure');

              await tester.tap(find.text('Not now'));
              await _pumpFrames(tester, 10);
              expect(find.text('Connect Health Connect?'), findsNothing);
            }

            final sleepToggle = find.byTooltip('Sleep');
            expect(sleepToggle, findsOneWidget, reason: '$prefix: Sleep toggle');
            await tester.tap(sleepToggle);
            await _pumpFrames(tester, 12);
            expect(find.byType(SleepScreen), findsOneWidget);
            await _checkDockInsets(tester, '${prefix}_sleep');
            await _capture('${prefix}_sleep');

            await tester.tap(find.byTooltip('Heart'));
            await _pumpFrames(tester, 10);
          }

          if (phase == 'gestural') {
            // 1. Gesture navigation + Dark theme + Portrait (+ soft keyboard)
            final gestureBottom = currentBottomViewPadding();
            await _hostGet('/kv', {
              'k': 'gesture_bottom',
              'v': gestureBottom.toString(),
            });
            await visitAllAndCapture(
              prefix: '01_gesture_dark_portrait',
              checkKeyboard: true,
            );

            // 3. Landscape + Dark theme + Gesture navigation (orientation only)
            await _setMode(orient: 'landscape');
            await _pumpFrames(tester, 16);
            final landscapeSize =
                MediaQuery.sizeOf(tester.element(_activeDockFinder()));
            await _hostLog(
              'landscape_size',
              'w=${landscapeSize.width} h=${landscapeSize.height}',
            );
            expect(
              landscapeSize.width,
              greaterThan(landscapeSize.height),
              reason: 'Expected landscape dimensions, got $landscapeSize',
            );
            await visitAllAndCapture(
              prefix: '03_landscape_dark',
              checkKeyboard: false,
            );

            // Restore portrait orientation before tearing down.
            await _setMode(orient: 'portrait');
            await _pumpFrames(tester, 6);
          } else if (phase == 'threebutton') {
            // 2. 3-Button navigation + Light theme + Portrait (+ soft keyboard)
            final threeButtonBottom = currentBottomViewPadding();
            final saved = await _hostGet('/kv', {'k': 'gesture_bottom'});
            final gestureRaw = saved['v'] as String?;
            final gestureBottom =
                gestureRaw != null ? double.tryParse(gestureRaw) : null;
            await _hostLog(
              'nav_bottom_compare',
              'gesture=$gestureBottom threebutton=$threeButtonBottom',
            );
            if (gestureBottom != null) {
              expect(
                threeButtonBottom,
                greaterThan(gestureBottom),
                reason:
                    '3-button bottom inset ($threeButtonBottom) should exceed '
                    'gesture bottom inset ($gestureBottom)',
              );
            }
            await visitAllAndCapture(
              prefix: '02_threebutton_light_portrait',
              checkKeyboard: true,
            );
          } else {
            fail('Unknown smoke phase from host: $phase');
          }
        },
        () => mockClient,
      );
    } finally {
      FlutterError.onError = previousOnError;
      brightnessNotifier.dispose();
      NotelColors.setBrightness(Brightness.dark);
      WidgetSync.debugResetBridge();
      OfflineSyncSnapshot.instance.debugReset();
      LogEntryOutbox.instance.debugReset();
      QuickLogCache.instance.debugReset();
      HomeDataCache.instance.debugReset();
      HealthHistoryStore.instance.debugReset();
    }

    expect(
      flutterErrors,
      isEmpty,
      reason: 'Flutter runtime/layout errors detected:\n${flutterErrors.join('\n---\n')}',
    );
  });
}
