import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';

/// Heart redesign (Dec 2026) — env-gated capture of the Heart screen
/// and Spike Review with a spiky, watch-like day. Writes PNGs to
/// $HEART_CAPTURE_OUT; skipped when unset.

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

class _FakeHc extends HealthConnectService {
  _FakeHc(this.samples);
  final List<HrSample> samples;

  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
    serviceAvailable: true,
    grantedPermissions: HealthConnectService.requiredPermissions,
    bridgeErrorCode: null,
    stepsProbe: null,
    persistedConnected: true,
  );

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome({
    required int startMs,
    required int endMs,
  }) async => HcReadOutcome(
    value: samples
        .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
        .toList(),
  );

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async => const HcReadOutcome(value: []);
}

/// A watch-like day: ~1 sample/min, low at night, busier in the
/// afternoon, with a dozen short spikes over 100 bpm.
List<HrSample> spikyDay(DateTime day) {
  final rnd = math.Random(7);
  final start = DateTime(day.year, day.month, day.day);
  final spikes = <int, int>{
    9 * 60 + 25: 133,
    11 * 60 + 48: 140,
    12 * 60 + 15: 141,
    13 * 60 + 30: 132,
    14 * 60 + 40: 112,
    16 * 60 + 58: 119,
    17 * 60 + 40: 108,
    19 * 60 + 21: 127,
    20 * 60 + 10: 104,
    21 * 60 + 5: 110,
    22 * 60 + 35: 130,
    7 * 60 + 50: 106,
  };
  final out = <HrSample>[];
  for (var m = 0; m < 24 * 60; m++) {
    final h = m / 60;
    var base = h < 7 ? 56.0 : (h < 9 ? 66.0 : 76.0);
    base += rnd.nextDouble() * 10 - 4;
    var bpm = base;
    for (final e in spikes.entries) {
      final d = (m - e.key).abs();
      if (d <= 4) bpm = math.max(bpm, e.value - d * 8.0);
    }
    out.add(
      HrSample(
        timeMs: start.add(Duration(minutes: m)).millisecondsSinceEpoch,
        bpm: bpm.round(),
      ),
    );
  }
  return out;
}

final _tag = Platform.environment['HEART_CAPTURE_TAG'] ?? 'shot';

void main() {
  final outPath = Platform.environment['HEART_CAPTURE_OUT'];
  final skip = outPath == null;
  final rootKey = GlobalKey();

  Future<void> loadFonts(WidgetTester tester) async {
    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      // Painters with no fontFamily fall back to the test font.
      for (final fam in ['FlutterTest', 'Ahem', '']) {
        final fb = FontLoader(fam);
        fb.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        fb.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await fb.load();
      }
      final p = Platform.environment['MATERIAL_ICONS_OTF'];
      if (p != null && File(p).existsSync()) {
        final bytes = await File(p).readAsBytes();
        final l = FontLoader('MaterialIcons');
        l.addFont(Future.value(ByteData.view(bytes.buffer)));
        await l.load();
      }
    });
  }

  Future<void> capture(WidgetTester tester, String name) async {
    final b =
        rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image img = await b.toImage(pixelRatio: 2.0);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      await Directory(outPath!).create(recursive: true);
      await File('$outPath/$name.png').writeAsBytes(bd!.buffer.asUint8List());
    });
  }

  Widget host(Widget child) => RepaintBoundary(
    key: rootKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: Brightness.dark, fontFamily: 'Roboto'),
      home: child,
    ),
  );

  final nowReal = DateTime.now();
  final day = DateTime(nowReal.year, nowReal.month, nowReal.day - 1);
  final samples = spikyDay(day);

  testWidgets('capture current Heart screen', (tester) async {
    await loadFonts(tester);
    tester.view.physicalSize = const Size(390 * 2, 1000 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    HeartDataCache.instance.debugReset();
    final values = <String, String>{};
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => values[k],
      write: (k, v) async => values[k] = v,
      delete: (k) async => values.remove(k),
    );
    store.bindToAccount('a@b.c');
    final days = <String, String>{};
    String? idx;
    final series = HeartDaySeriesStore.testInstance();
    series.debugSetIO(
      readDay: (d) async => days[d],
      writeDay: (d, j) async => days[d] = j,
      deleteDay: (d) async => days.remove(d),
      readIndex: () async => idx,
      writeIndex: (j) async => idx = j,
    );
    await series.writeDay(
      dateStr: _ds(day),
      samples: samples,
      coveredThroughMs: DateTime(
        day.year,
        day.month,
        day.day + 1,
      ).millisecondsSinceEpoch,
      complete: true,
      ownerEmail: 'a@b.c',
    );
    await tester.pumpWidget(
      host(
        HeartScreen(
          email: 'a@b.c',
          healthConnectService: _FakeHc(samples),
          cache: HeartDataCache.instance,
          historyStore: store,
          seriesStore: series,
          initialDate: day,
          staleCaptureTrigger: () async => false,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await capture(tester, '${_tag}_heart');
  }, skip: skip);

  testWidgets('capture current Spike Review', (tester) async {
    await loadFonts(tester);
    tester.view.physicalSize = const Size(390 * 2, 1250 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(HeartSpikeReviewScreen(samples: samples, dateStr: _ds(day))),
    );
    await tester.pump();
    await capture(tester, '${_tag}_spikes');
    await tester.tap(find.text('#1'));
    await tester.pump(const Duration(milliseconds: 400));
    await capture(tester, '${_tag}_spikes_open');
  }, skip: skip);
}
