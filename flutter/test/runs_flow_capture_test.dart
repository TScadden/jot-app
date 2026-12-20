import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/run_auto_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/run_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/run_share_card.dart';
import 'package:tabs_lab/src/features/tools/runs_tool_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

final _now = DateTime(2026, 12, 20, 9, 30);
final _start = DateTime(2026, 12, 20, 7).millisecondsSinceEpoch;
const _owner = 'synthetic-fixture@example.invalid';
final _route = <List<RunRoutePoint>>[[
  for (final p in const [(0.0,0.0),(.001,.002),(.0008,.004),(.002,.006),
    (.004,.007),(.005,.010),(.004,.012),(.006,.014),(.007,.018),
    (.009,.020),(.008,.023),(.005,.025),(.002,.023),(.001,.020),
    (-.001,.017),(-.001,.013),(-.003,.011),(-.002,.008),(-.004,.006),
    (-.003,.003),(0.0,0.0)])
      RunRoutePoint(latitude: p.$1, longitude: p.$2),
]];
ParsedRun _run() => ParsedRun(
  format: RunFileFormat.gpx, fileName: 'morning-run.gpx', title: 'Morning Run', sportLabel: 'Running',
  startMs: _start, endMs: _start + 2820 * 1000, elapsedSec: 2820,
  movingSec: null, distanceMeters: 8046.72, avgHrBpm: 148, maxHrBpm: 173,
  calories: 460, elevationGainM: 34.138, routeSegments: _route,
  hrSeries: [for (var i = 0; i < 80; i++) HrSample(timeMs: _start + i * 35000,
    bpm: i < 5 ? 100 + i * 9 : 142 + (i * 17 % 31))],
  fileSha256: 'synthetic-gpx', fingerprint: 'synthetic-run',
);

void main() {
  testWidgets('capture actual runs flow with synthetic data', (tester) async {
    final out = Platform.environment['RUNS_CAPTURE_OUT'];
    if (out == null) return;
    final dir = Directory(out)..createSync(recursive: true);
    NotelColors.setBrightness(Brightness.dark);
    tester.view.physicalSize = const Size(824, 1780);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final fonts = FontLoader('Roboto')..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await fonts.load();
      final iconPath = Platform.environment['MATERIAL_ICONS_OTF'];
      if (iconPath != null) {
        final bytes = await File(iconPath).readAsBytes();
        await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('tabs/run_share'), (call) async => call.method == 'supportsSavePng');
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('tabs/run_share'), null));
    final key = GlobalKey();
    final store = RunStore.testInstance();
    final sync = WorkoutSyncStore.testInstance();
    final disk = <String,String>{};
    store.debugSetStore(read: (k) async => disk[k], write: (k,v) async => disk[k]=v,
      delete: (k) async => disk.remove(k));
    final scDisk = <String,String>{};
    sync.debugSetStore(read: (k) async => scDisk[k], write: (k,v) async => scDisk[k]=v,
      delete: (k) async => scDisk.remove(k));
    await store.warmFromDisk(currentEmail: _owner);
    await sync.warmFromDisk(currentEmail: _owner);
    Future<void> shot(String name, [RenderRepaintBoundary? target]) async {
      await tester.pumpAndSettle();
      final boundary = target ?? key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        await File('${dir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List(data.offsetInBytes,data.lengthInBytes));
      });
    }
    Widget frame(Widget child) => RepaintBoundary(key: key, child: MaterialApp(
      debugShowCheckedModeBanner: false, theme: notelDarkTheme().copyWith(
        textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto')),
      home: child));
    var status = WorkoutConnectionStatus.permissionNeeded;
    await tester.pumpWidget(frame(RunsToolScreen(store: store, syncStore: sync,
      connectionProbe: () async => status,
      requestConnection: () async {status=WorkoutConnectionStatus.connected;return status;},
      refreshWorkouts: () async => true, now: () => _now)));
    await shot('01-connect');
    await tester.tap(find.text('Connect'));
    await shot('02-permission');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    final record = RunRecord.fromParsed(_run(), id:'fixture-local', importedAtMs: _start+2820000);
    expect(await store.addRun(record), isTrue);
    Future<void> auto(String id, int days, double meters, int sec) async {
      final time = DateTime(2026,12,20-days,7).millisecondsSinceEpoch;
      await sync.recordLink(key: id, entryId: id, state: WorkoutLinkState.linked,
        origin: WorkoutLinkOrigin.synced, hcId: id);
      await sync.recordSummary(id, WorkoutSessionSummary(exerciseType: 56, startMs: time,
        endMs: time+sec*1000, distanceMeters: meters, elevationGainM: 20,
        hrAvg: 145, hrMax: 168, kcalActive: 320, entryId: id, origin: WorkoutLinkOrigin.synced));
    }
    await auto('fixture-connected-1',2,4988.97,1690);
    await auto('fixture-connected-2',4,6920.18,2482);
    await tester.tap(find.byTooltip('Refresh workouts'));
    await shot('03-runs-dashboard');
    final ctx = tester.element(find.byType(RunsToolScreen));
    unawaited(showDialog<bool>(context:ctx,builder:(_)=>RunImportPreviewDialog(run:_run())));
    await shot('04-import-preview');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('5.00 mi'));
    await tester.tap(find.text('5.00 mi'));
    await shot('05-run-details');
    await tester.drag(find.byType(ListView).last,const Offset(0,-450));
    await shot('06-run-metrics');
    await tester.tap(find.byTooltip('Share activity'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Include GPS route'));
    await tester.tap(find.text('Include GPS route'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last,const Offset(0,500));
    await shot('07-share-preview');
    RenderObject node = tester.renderObject(find.byType(RunShareCard));
    while (node is! RenderRepaintBoundary) {
      node = node.parent!;
    }
    await shot('08-transparent-sticker',node);
    await tester.ensureVisible(find.text('Stacked'));
    await tester.tap(find.text('Stacked'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last,const Offset(0,600));
    await shot('09-stacked-share');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    final connected = sync.summaries['fixture-connected-1']!;
    await tester.pumpWidget(frame(RunAutoDetailScreen(summary: connected)));
    await shot('10-connected-details');
    expect(tester.takeException(), isNull);
  });
}
