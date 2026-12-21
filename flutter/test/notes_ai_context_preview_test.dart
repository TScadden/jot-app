import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/tools/notes_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

const _demo = NoteEntry(title: 'Morning routine',
  text: 'Walked for 20 minutes. Felt more rested after taking a break.',
  timestampMs: 1797768000000, rawText: 'Morning routine_||_Demo_||_1797768000000');

Future<void> _open(WidgetTester tester, NotesEditorScreen editor) async {
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
    TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => editor)),
      child: const Text('Open editor'))))));
  await tester.tap(find.text('Open editor'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('new note never opts in by default; consent is included only in atomic save',
      (tester) async {
    final calls = <(String, String, bool)>[];
    var oldCalls = 0;
    await _open(tester, NotesEditorScreen(note: null, onSave: (_, _) async {
      oldCalls++;
      return NotesSaveOutcome.saved;
    }, aiContext: NoteAiContextEdit(initialEnabled: true,
      save: (title, body, enabled) async {
        calls.add((title, body, enabled));
        return NotesSaveOutcome.saved;
      })));
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.enterText(find.byType(TextField).first, 'Demo');
    await tester.enterText(find.byType(TextField).last, 'New body');
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(calls, isEmpty);
    expect(find.textContaining('Save to allow'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(calls, [('Demo', 'New body', true)]);
    expect(oldCalls, 0);
    expect(find.byType(NotesEditorScreen), findsNothing);
  });

  testWidgets('revocation is explicit and failed save does not claim it was applied', (tester) async {
    final values = <bool>[];
    await _open(tester, NotesEditorScreen(note: _demo,
      onSave: (_, _) async => throw StateError('legacy save must not be used'),
      aiContext: NoteAiContextEdit(initialEnabled: true, save: (_, _, enabled) async {
        values.add(enabled);
        return values.length == 1 ? NotesSaveOutcome.retry : NotesSaveOutcome.saved;
      })));
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(find.textContaining('previous permission remains active'), findsOneWidget);
    expect(values, isEmpty);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(values, [false]);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.textContaining('Could not save this note or its AI permission'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(values, [false, false]);
    expect(find.byType(NotesEditorScreen), findsNothing);
  });

  testWidgets('no switch when no live contract or in read-only offline mode', (tester) async {
    await _open(tester, NotesEditorScreen(note: _demo, onSave: (_, _) async => NotesSaveOutcome.saved));
    expect(find.text('Use in AI context'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, NotesEditorScreen(note: _demo, readOnly: true,
      onSave: (_, _) async => NotesSaveOutcome.saved,
      aiContext: NoteAiContextEdit(initialEnabled: true, save: (_, _, _) async => NotesSaveOutcome.saved)));
    expect(find.text('Use in AI context'), findsNothing);
    expect(find.text('Save'), findsNothing);
  });

  testWidgets('a permission-only change asks before discarding', (tester) async {
    await _open(tester, NotesEditorScreen(note: _demo, onSave: (_, _) async => NotesSaveOutcome.saved,
      aiContext: NoteAiContextEdit(initialEnabled: false, save: (_, _, _) async => NotesSaveOutcome.saved)));
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('capture actual privacy switch in Notes editor with demo note', (tester) async {
    final out = Platform.environment['NOTES_AI_CAPTURE_OUT'];
    tester.view.physicalSize = const Size(1080,2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    NotelColors.setBrightness(Brightness.dark);
    final key = GlobalKey();
    if (out != null) {
      await tester.runAsync(() async {
        await Directory(out).create(recursive: true);
        final font = FontLoader('Roboto');
        font.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        font.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await font.load();
        final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
        if (await icons.exists()) {
          final loader = FontLoader('MaterialIcons');
          loader.addFont(Future.value(ByteData.sublistView(await icons.readAsBytes())));
          await loader.load();
        }
      });
    }
    Future<void> capture(String name) async {
      if (out == null) return;
      final rb = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final img = await rb.toImage(pixelRatio: 3);
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        await File('$out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
        img.dispose();
      });
    }
    await tester.pumpWidget(RepaintBoundary(key: key,
      child: MaterialApp(debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true).copyWith(
          textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'Roboto')),
        home: NotesEditorScreen(note: _demo,
          onSave: (_, _) async => NotesSaveOutcome.saved,
          aiContext: NoteAiContextEdit(initialEnabled: false, save: (_, _, _) async => NotesSaveOutcome.saved)))));
    await tester.pumpAndSettle();
    expect(find.text('Use in AI context'), findsOneWidget);
    await capture('note-ai-off');
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.textContaining('Save to allow'), findsOneWidget);
    await capture('note-ai-on');
  });
}
