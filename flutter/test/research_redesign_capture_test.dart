// Capture harness for the Research tool redesign (option C,
// "Reading list", Dec 23 2026): the list with its progress line,
// hero entry and rows, and an entry's own page. Runs only when
// RESEARCH_CAPTURE_OUT is set.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/research_screen.dart';

import 'test_helpers.dart';

class _Bundle extends CachingAssetBundle {
  _Bundle(this.strings);
  final Map<String, String> strings;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      final manifest = <String, Object?>{
        for (final k in strings.keys)
          k: <Map<String, Object?>>[
            <String, Object?>{'asset': k},
          ],
      };
      return const StandardMessageCodec().encodeMessage(manifest)!;
    }
    final v = strings[key];
    if (v == null) throw FlutterError('missing asset $key');
    return ByteData.view(Uint8List.fromList(utf8.encode(v)).buffer);
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async =>
      strings[key] ?? (throw FlutterError('missing asset $key'));
}

void main() {
  testWidgets('capture the reading-list Research screens', (tester) async {
    final outPath = Platform.environment['RESEARCH_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('RESEARCH_CAPTURE_OUT unset — capture skipped');
      return;
    }
    final outDir = Directory(outPath)..createSync(recursive: true);

    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      final iconPath = Platform.environment['MATERIAL_ICONS_OTF'];
      if (iconPath != null) {
        final bytes = await File(iconPath).readAsBytes();
        final icons = FontLoader('MaterialIcons');
        icons.addFont(
            Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)));
        await icons.load();
      }
    });

    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final rootKey = GlobalKey();
    Future<void> shot(String name) async {
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      });
    }

    final files = <String, String>{};
    for (final f in Directory('assets/research')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))) {
      files['assets/research/${f.uri.pathSegments.last}'] =
          f.readAsStringSync();
    }

    final backend = TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
              jsonEncode({
                'profile': {
                  'conditions': jsonEncode(['ADHD (Attention-Deficit/Hyperactivity Disorder)', 'Asthma', 'Hypertension (High Blood Pressure)', 'Insomnia (Chronic)']),
                },
              }),
              200);
        }
        return http.Response('{}', 404);
      }),
      sessionStore: FakeSessionStore()..token = 'tok',
    );

    final disk = <String, String>{};
    final settings = SettingsStore.withStorage(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    await settings.setResearchReadEntryIds({'adhd_management'});

    await tester.pumpWidget(RepaintBoundary(
      key: rootKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto'),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            devicePixelRatio: 3,
            padding: EdgeInsets.only(top: 24),
          ),
          child: ResearchToolScreen(
            backend: backend,
            bundle: _Bundle(files),
            settingsStore: settings,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await shot('research_list');

    await tester.tap(find.textContaining('Read ·'));
    await tester.pumpAndSettle();
    await shot('research_entry');
  });
}
