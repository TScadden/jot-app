import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_entry_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

class _NoDeck extends WrappedService {
  @override
  Future<WrappedPayload?> fetchAvailable() async => null;
}

void main() {
  testWidgets('capture the real Wrapped viewer with synthetic data', (tester) async {
    final out = Platform.environment['WRAPPED_CAPTURE_OUT'];
    if (out == null) return;
    final key = GlobalKey();
    final navigatorKey = GlobalKey<NavigatorState>();
    final outDir = Directory(out);
    final raw = jsonDecode(File('test/fixtures/wrapped_catalog_demo.json').readAsStringSync())
      as Map<String, dynamic>;
    final original = WrappedPayload.fromJson(raw);
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      await outDir.create(recursive: true);
      await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'))).load();
      await (FontLoader('Anton')..addFont(rootBundle.load('assets/fonts/Anton-Regular.ttf'))).load();
      await (FontLoader('Montserrat')
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Bold.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-ExtraBold.ttf'))).load();
      final flutterRoot = Platform.environment['FLUTTER_ROOT'];
      if (flutterRoot != null) {
        final font = File('$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
        if (font.existsSync()) {
          final bytes = await font.readAsBytes();
          await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(bytes)))).load();
        }
      }
    });
    Future<void> mount(Widget child) async {
      await tester.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notelDarkTheme().copyWith(textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto')),
        navigatorKey: navigatorKey,
        home: child,
      )));
      await tester.pumpAndSettle();
    }
    Future<void> capture(String name) async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final shot = await boundary.toImage(pixelRatio: 2);
        final data = await shot.toByteData(format: ui.ImageByteFormat.png);
        shot.dispose();
        await File('${outDir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List());
      });
    }
    Future<void> prewarm() async {
      await tester.runAsync(() async {
        for (final asset in [
          'assets/images/bandit_avatar.png',
          ...Directory('assets/wrapped').listSync().whereType<File>()
              .map((file) => file.path).where((p) => p.endsWith('.png') || p.endsWith('.webp'))
        ]) {
          await precacheImage(AssetImage(asset), key.currentContext!);
        }
      });
      await tester.pumpAndSettle();
    }

    if (Platform.environment['WRAPPED_ENTRY_ONLY'] != '1') {
    await mount(WrappedViewerScreen(payload: original));
    await prewarm();
    for (var i = 0; i < original.cards.length; i++) {
      final card = original.cards[i];
      expect(find.byKey(ValueKey('wrappedHero_${card.cardId}')), findsWidgets);
      await capture('${(i + 1).toString().padLeft(2, '0')}-${card.cardId}');
      if (i + 1 < original.cards.length) {
        await tester.tapAt(const Offset(405, 500));
        await tester.pumpAndSettle();
      }
    }

    }
    await mount(const Scaffold());
    navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => WrappedEntryScreen(wrappedService: _NoDeck())));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wrappedNotReady')), findsOneWidget);
    await capture('19-not-ready');
  });
}
