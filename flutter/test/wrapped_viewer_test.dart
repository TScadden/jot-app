import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_card_view.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_share.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_video_store.dart';

/// Tabs Wrapped viewer (ACCEPTANCE D-1/D-5/D-6/D-9, F-9/F-10):
/// centered topic faces on the uniform carousel swirl,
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

Future<void> _loadWrappedFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    await (FontLoader('Anton')
          ..addFont(rootBundle.load('assets/fonts/Anton-Regular.ttf')))
        .load();
    await (FontLoader('Montserrat')
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Bold.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-ExtraBold.ttf')))
        .load();
  });
}

void main() {
  group('centered topic face and swirl', () {
    testWidgets('a topic shows its glyph and inline comparison',
        (tester) async {
      await _loadWrappedFonts(tester);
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
      expect(find.byKey(const ValueKey('wrappedIcon_heart')), findsOneWidget);
      final summary = tester.widget<Text>(
          find.byKey(const ValueKey('wrappedBody_heart')));
      expect(summary.textSpan!.toPlainText(), _card('heart', 'g4').forScale);
      expect(find.byKey(const ValueKey('wrappedRow_heart_Row one')),
          findsNothing);
      expect(find.byKey(const ValueKey('wrappedRow_heart_Row two')),
          findsNothing);
      expect(find.text('FOR SCALE'), findsNothing);
      expect(find.byKey(const ValueKey('wrappedSource_heart')),
          findsOneWidget);
      // J-5 foot line (C-A5): the full ruled branding with the
      // payload's year — not just "Tabs".
      final foot = find.byKey(const ValueKey('wrappedFoot_heart'));
      expect(foot, findsOneWidget);
      expect(tester.widget<Text>(foot).data,
          'Tabs · Health Wrapped 2026');
    });

    testWidgets('different topics share the same swirl at phone size',
        (tester) async {
      await _loadWrappedFonts(tester);
      tester.view.physicalSize = const Size(1080, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      ImageProvider artworkOf(String cardId) => tester.widget<Image>(
          find.byKey(ValueKey('wrappedSwirl_$cardId'))).image;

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
      expect(artworkOf('heart'), const AssetImage('assets/wrapped/swirl_topic.webp'));
      expect(artworkOf('sleep'), artworkOf('heart'));
    });

    testWidgets('a card without a comparison uses its body as the summary',
        (tester) async {
      await _loadWrappedFonts(tester);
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
      expect(find.text('A fuller body sentence about logs.'), findsOneWidget);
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
      await _loadWrappedFonts(tester);
      await pumpDeck(tester);
      expect(find.byType(WrappedViewerScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('wrappedKicker_framing')),
          findsWidgets);
      expect(viewedCount, 1);
    });

    testWidgets('Tier 2 renders the Bandit cover and closing stat tiles',
        (tester) async {
      await _loadWrappedFonts(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload([
            _card('framing', 'g1'),
            _card('logs', 'g2'),
            const WrappedCard(
              cardId: 'closing',
              streamId: 'closing',
              fieldId: 'g12',
              kicker: 'Your top genre',
              heroValue: 'Showing up',
              heroLabel: '',
              body: 'See you next year.',
            ),
          ], tier: 2),
        ),
      ));
      await tester.pump();
      final cover = tester.widgetList<Image>(
          find.byKey(const ValueKey('wrappedSwirl_framing')));
      expect(cover.map((image) => image.image),
          everyElement(const AssetImage('assets/wrapped/swirl_cover.webp')));
      expect(find.byKey(const ValueKey('wrappedHero_framing')),
          findsWidgets);
      final entryTile = find.byKey(const ValueKey('wrappedRow_closing_entries logged'));
      expect(find.descendant(of: entryTile, matching: find.text('42')),
          findsOneWidget);
      for (final label in ['longest streak', 'heart spikes', 'hours slept']) {
        final tile = find.byKey(ValueKey('wrappedRow_closing_$label'));
        expect(find.descendant(of: tile, matching: find.text('—')),
            findsOneWidget);
      }
    });

    testWidgets(
        'share button is Icons.ios_share on shareable slides only, '
        'and exports exactly that slide', (tester) async {
      await _loadWrappedFonts(tester);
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
      await _loadWrappedFonts(tester);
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

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wrapped_video_test');
      shared = [];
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


    /// Let each export frame paint after the artwork has decoded, and
    /// give the real raster and file I/O time to complete between frames.
    Future<void> settleExport(WidgetTester tester) async {
      await tester.runAsync(() async {
        await tester
            .tap(find.byKey(const ValueKey('wrappedExportVideoButton')));
      });
      for (var frame = 0; frame < 50; frame++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        if (shared.isNotEmpty ||
            find.byKey(const ValueKey('wrappedVideoError')).evaluate().isNotEmpty) {
          return;
        }
      }
    }

        testWidgets('uploads every card in order, downloads, shares the mp4',
        (tester) async {
      await _loadWrappedFonts(tester);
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
      expect(uploaded!.map((f) => f.uri.pathSegments.last), [
        'tabs-wrapped-2026-framing.png',
        'tabs-wrapped-2026-heart.png',
      ]);
      expect(shared.single.path, mp4.path);
      expect(find.byKey(const ValueKey('wrappedVideoError')), findsNothing);
    });


    testWidgets('leaving Wrapped during frame preparation continues export '
        'and saves without an unexpected share sheet', (tester) async {
      await _loadWrappedFonts(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final navigator = GlobalKey<NavigatorState>();
      final store = WrappedVideoStore(directoryProvider: () async => tempDir);
      final gate = Completer<String?>();
      final mp4 = File('${tempDir.path}/download.mp4')..writeAsBytesSync([1,2,3]);
      var uploads = 0;
      Future<void> open() => navigator.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => WrappedViewerScreen(
            payload: _payload([_card('framing','g1'), _card('heart','g4')]),
            videoStore: store,
            videoUploader: (frames) {
              uploads++;
              expect(frames, hasLength(2));
              return gate.future;
            },
            videoDownloader: (_) async => mp4,
          ),
        ),
      );
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(body: TextButton(
          onPressed: () => unawaited(open()), child: const Text('Open Wrapped'),
        )),
      ));
      await tester.tap(find.text('Open Wrapped'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('wrappedExportVideoButton')));
        // Leave immediately, before the job's first PNG can finish.
        navigator.currentState!.pop();
      });
      for (var i = 0; i < 60 && uploads == 0; i++) {
        await tester.runAsync(() async {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
      }
      expect(uploads, 1);
      expect(find.text('Open Wrapped'), findsOneWidget);
      expect(shared, isEmpty);
      gate.complete('https://example.invalid/wrapped.mp4');
      File? saved;
      for (var i = 0; i < 60 && saved == null; i++) {
        await tester.runAsync(() async {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 100));
          saved = await store.localFile(year: 2026, owner: 'u1');
        });
      }
      expect(saved, isNotNull);
      expect(shared, isEmpty);
      // Return to Wrapped and use the saved video without another upload.
      await tester.tap(find.text('Open Wrapped'));
      await tester.pump();
      for (var i = 0; i < 30 &&
          find.byKey(const ValueKey('wrappedPlayVideoButton')).evaluate().isEmpty; i++) {
        await tester.runAsync(() async {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
      }
      expect(find.byKey(const ValueKey('wrappedPlayVideoButton')), findsOneWidget);
      expect(uploads, 1);
      expect(shared, isEmpty);
    });

    testWidgets('endpoint failure surfaces a plain error, no silent no-op',
        (tester) async {
      await _loadWrappedFonts(tester);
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
