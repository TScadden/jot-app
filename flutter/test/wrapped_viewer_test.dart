import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_card_view.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_share.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

/// Tabs Wrapped viewer (ACCEPTANCE D-1/D-5/D-6/D-9, F-9/F-10):
/// prototype density on every card, per-topic gradient fields,
/// the per-slide share button with the streak glyph exporting
/// exactly that slide, and the video export's success + plain
/// error paths.

WrappedCard _card(
  String id,
  String fieldId, {
  bool shareable = true,
  String? forScale = 'A real-world comparison, with a personal twist.',
  String? sourceLine = 'Estimated from your measured days.',
  String? shareBody,
  List<WrappedRow>? shareRows,
}) {
  return WrappedCard(
    cardId: id,
    streamId: id,
    fieldId: fieldId,
    kicker: 'KICKER $id',
    heroValue: '42',
    heroLabel: 'things this year',
    body: 'A fuller body sentence about $id.',
    rows: const [
      WrappedRow(label: 'Row one', value: '1'),
      WrappedRow(label: 'Row two', value: '2'),
    ],
    forScale: forScale,
    sourceLine: sourceLine,
    shareable: shareable,
    shareBody: shareBody,
    shareRows: shareRows,
  );
}

WrappedPayload _payload(List<WrappedCard> cards, {int tier = 1}) {
  return WrappedPayload(
    userId: 'u1',
    year: 2026,
    tier: tier,
    generatedAtMs: 1798761600000,
    partial: false,
    windowStart: '2026-01-01',
    windowEnd: '2026-12-31',
    cards: cards,
  );
}

/// Real Roboto (repo capture pattern): the default test font's
/// metrics inflate every line and overflow the composed card.
Future<void> _loadRoboto(WidgetTester tester) async {
  await tester.runAsync(() async {
    final loader = FontLoader('Roboto');
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    await loader.load();
  });
}

void main() {
  setUp(() {
    // The card composes in Roboto; tests that pump it load the
    // real font first (each testWidgets body calls _loadRoboto).
  });

  group('card density + fields (F-9 / F-10)', () {
    testWidgets('a stat card renders every prototype element',
        (tester) async {
      await _loadRoboto(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: Scaffold(
          body: WrappedCardView(
            card: _card('heart', 'g4'),
            year: 2026,
            width: 540,
            height: 960,
          ),
        ),
      ));
      expect(find.byKey(const ValueKey('wrappedKicker_heart')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('wrappedHero_heart')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('wrappedBody_heart')), findsOneWidget);
      expect(find.byKey(const ValueKey('wrappedRow_heart_Row one')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('wrappedRow_heart_Row two')),
          findsOneWidget);
      // The FOR SCALE panel: labeled + boxed.
      final panel = find.byKey(const ValueKey('wrappedForScale_heart'));
      expect(panel, findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.text('FOR SCALE')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('wrappedSource_heart')),
          findsOneWidget);
      // J-5 foot line (C-A5): the full ruled branding with the
      // payload's year — not just "Tabs".
      final foot = find.byKey(const ValueKey('wrappedFoot_heart'));
      expect(foot, findsOneWidget);
      expect(tester.widget<Text>(foot).data,
          'Tabs · Health Wrapped 2026');
    });

    testWidgets('adjacent different-topic cards render different fields',
        (tester) async {
      await _loadRoboto(tester);
      tester.view.physicalSize = const Size(1080, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      List<Color> gradientOf(String cardId) {
        final box = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byKey(ValueKey('cardHost_$cardId')),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final gradient = (box.decoration as BoxDecoration).gradient;
        return gradient is LinearGradient ? gradient.colors : const [];
      }

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: Scaffold(
          body: Row(
            children: [
              SizedBox(
                key: const ValueKey('cardHost_heart'),
                width: 300,
                height: 400,
                child: WrappedCardView(
                    card: _card('heart', 'g4'), year: 2026, width: 300, height: 400),
              ),
              SizedBox(
                key: const ValueKey('cardHost_sleep'),
                width: 300,
                height: 400,
                child: WrappedCardView(
                    card: _card('sleep', 'g5'), year: 2026, width: 300, height: 400),
              ),
            ],
          ),
        ),
      ));
      expect(gradientOf('heart'), kWrappedFields['g4']!.stops);
      expect(gradientOf('sleep'), kWrappedFields['g5']!.stops);
      expect(gradientOf('heart'), isNot(gradientOf('sleep')));
    });

    testWidgets('a card without forScale/sourceLine renders neither',
        (tester) async {
      await _loadRoboto(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: Scaffold(
          body: WrappedCardView(
            card: _card('logs', 'g2', forScale: null, sourceLine: null),
            year: 2026,
            width: 540,
            height: 960,
          ),
        ),
      ));
      expect(find.byKey(const ValueKey('wrappedForScale_logs')),
          findsNothing);
      expect(
          find.byKey(const ValueKey('wrappedSource_logs')), findsNothing);
      expect(find.byKey(const ValueKey('wrappedHero_logs')), findsOneWidget);
    });
  });

  group('viewer deck + per-slide share (D-5 / D-6 / D-9)', () {
    late List<String> sharedCardIds;
    late int viewedCount;

    Future<void> pumpDeck(WidgetTester tester) async {
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      sharedCardIds = [];
      viewedCount = 0;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload([
            _card('framing', 'g1'),
            _card('heart', 'g4'),
            _card('regimen', 'g9', shareable: false),
          ]),
          onViewed: () => viewedCount++,
          shareExecutor: (key, card) async {
            sharedCardIds.add(card.cardId);
            return true;
          },
        ),
      ));
      await tester.pump();
    }

    testWidgets('Tier 1 deck renders; viewed fires once', (tester) async {
      await _loadRoboto(tester);
      await pumpDeck(tester);
      expect(find.byType(WrappedViewerScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('wrappedKicker_framing')),
          findsWidgets);
      expect(viewedCount, 1);
    });

    testWidgets('Tier 2 deck renders the same density', (tester) async {
      await _loadRoboto(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload([
            _card('framing', 'g1'),
            _card('logs', 'g2'),
            _card('closing', 'g12'),
          ], tier: 2),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('wrappedForScale_framing')),
          findsWidgets);
      expect(find.byKey(const ValueKey('wrappedHero_framing')),
          findsWidgets);
    });

    testWidgets(
        'share button is Icons.ios_share on shareable slides only, '
        'and exports exactly that slide', (tester) async {
      await _loadRoboto(tester);
      await pumpDeck(tester);
      // Slide 1 (framing, shareable): the streak glyph, D-9.
      final framingBtn =
          find.byKey(const ValueKey('wrappedShareButton_framing'));
      expect(framingBtn, findsOneWidget);
      expect(
        find.descendant(of: framingBtn, matching: find.byIcon(Icons.ios_share)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: framingBtn, matching: find.byIcon(Icons.share)),
        findsNothing,
      );
      await tester.tap(framingBtn);
      await tester.pump();
      expect(sharedCardIds, ['framing']);

      // Slide 2 (heart, shareable).
      await tester.fling(
          find.byType(PageView), const Offset(0, -300), 1000);
      await tester.pumpAndSettle();
      final heartBtn = find.byKey(const ValueKey('wrappedShareButton_heart'));
      expect(heartBtn, findsOneWidget);
      await tester.tap(heartBtn);
      await tester.pump();
      expect(sharedCardIds, ['framing', 'heart']);

      // Slide 3 (regimen, shareable:false): NO share button (D-5
      // applies to shareable slides; the payload rules this one
      // out).
      await tester.fling(
          find.byType(PageView), const Offset(0, -300), 1000);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.ios_share), findsNothing);
      expect(sharedCardIds, ['framing', 'heart']);
    });

    testWidgets(
        'J-1.2 (C-A4): a redacted card missing its share variant '
        'shows NO share button; with the variant it shares',
        (tester) async {
      await _loadRoboto(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final shared = <String>[];
      // regimen is payload-shareable but carries NO shareBody /
      // shareRows: the fail-safe treats it as not shareable.
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload([_card('regimen', 'g9')]),
          shareExecutor: (key, card) async {
            shared.add(card.cardId);
            return true;
          },
        ),
      ));
      await tester.pump();
      expect(
          find.byKey(const ValueKey('wrappedShareButton_regimen')),
          findsNothing);
      expect(find.byIcon(Icons.ios_share), findsNothing);
      expect(shared, isEmpty);

      // The same card WITH both variant fields populated shares.
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload([
            _card(
              'regimen',
              'g9',
              shareBody: 'Redacted share body.',
              shareRows: const [WrappedRow(label: 'Total', value: '3')],
            ),
          ]),
          shareExecutor: (key, card) async {
            shared.add(card.cardId);
            return true;
          },
        ),
      ));
      await tester.pump();
      final btn = find.byKey(const ValueKey('wrappedShareButton_regimen'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pump();
      expect(shared, ['regimen']);
    });
  });

  group('video export', () {
    late Directory tempDir;
    late List<File> shared;
    late Completer<void> exportSettled;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wrapped_video_test');
      shared = [];
      exportSettled = Completer<void>();
      WrappedShareService.debugSetShareFn(
        (file) async => shared.add(file),
        tempDir: () async => tempDir,
      );
    });

    tearDown(() async {
      WrappedShareService.debugSetShareFn(null);
      await tempDir.delete(recursive: true);
    });

    Future<void> pumpDeck(
      WidgetTester tester, {
      required Future<String?> Function(List<File>) uploader,
      required Future<File?> Function(String) downloader,
    }) async {
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload([
            _card('framing', 'g1'),
            _card('heart', 'g4'),
          ]),
          videoUploader: uploader,
          videoDownloader: downloader,
          onVideoExportSettled: () {
            if (!exportSettled.isCompleted) exportSettled.complete();
          },
        ),
      ));
      await tester.pump();
      // Let the offscreen hosts paint so their boundaries can
      // render (the capture-test pattern: real async work runs
      // under runAsync).
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    }


    /// Drives the export flow: the tap must originate in the
    /// REAL zone (runAsync) — a fake-zone tap leaves the boundary
    /// raster (toImage) starved, exactly the artifact diag tests
    /// isolated. In the app the tap is real-zone by construction.
    ///
    /// Waits for the export to SETTLE (the viewer's
    /// onVideoExportSettled seam) rather than a fixed wall-clock
    /// window: the raster + PNG encode + file writes take as long
    /// as the host's load makes them, and a fixed window both
    /// asserted too early and let tearDown delete the temp dir
    /// under a still-open frame file. The timeout is only a hang
    /// guard — an export that never settles is itself a failure.
    Future<void> settleExport(WidgetTester tester) async {
      await tester.runAsync(() async {
        await tester
            .tap(find.byKey(const ValueKey('wrappedExportVideoButton')));
        await exportSettled.future.timeout(
          const Duration(minutes: 2),
          onTimeout: () => fail('video export never settled'),
        );
      });
      await tester.pump();
    }

        testWidgets('uploads every card in order, downloads, shares the mp4',
        (tester) async {
      await _loadRoboto(tester);
      List<File>? uploaded;
      final mp4 = File('${tempDir.path}/wrapped.mp4')
        ..writeAsBytesSync([1, 2, 3]);
      await pumpDeck(
        tester,
        uploader: (frames) async {
          uploaded = frames;
          return 'https://example.invalid/wrapped.mp4';
        },
        downloader: (url) async => mp4,
      );
      await settleExport(tester);
      expect(uploaded, isNotNull);
      // Basenames on the host's separator — the exporter builds
      // the path with Platform.pathSeparator ('\' on Windows).
      expect(
          uploaded!.map((f) => f.path.split(Platform.pathSeparator).last), [
        'tabs-wrapped-2026-framing.png',
        'tabs-wrapped-2026-heart.png',
      ]);
      expect(shared.single.path, mp4.path);
      expect(find.byKey(const ValueKey('wrappedVideoError')), findsNothing);
    });

    testWidgets('endpoint failure surfaces a plain error, no silent no-op',
        (tester) async {
      await _loadRoboto(tester);
      await pumpDeck(
        tester,
        uploader: (frames) async => null,
        downloader: (url) async => null,
      );
      await settleExport(tester);
      expect(find.byKey(const ValueKey('wrappedVideoError')), findsOneWidget);
      expect(shared, isEmpty);
    });
  });
}
