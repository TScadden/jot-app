import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';

import 'test_helpers.dart';

const _quick = ValueKey('quicklog_screen');
const _first = 'first@example.test';

Finder _draftField() =>
    find.descendant(of: find.byKey(_quick), matching: find.byType(TextField));

String _draft(WidgetTester tester) =>
    tester.widget<TextField>(_draftField()).controller!.text;

Future<void> _switch(WidgetTester tester, IconData icon) async {
  await tester.tap(find.descendant(
      of: find.byType(NavDockSolid), matching: find.byIcon(icon)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 550));
  await tester.pump();
}

TabsBackend _backend(FakeSessionStore session) => TabsBackend(
  sessionStore: session,
  client: MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(jsonEncode({
        'entries': [],
        'categories': [
          {'id': '7', 'name': 'General', 'icon': 'circle', 'colorHex': '#CCCCCC', 'isDefault': true, 'sortOrder': 0},
          {'id': '9', 'name': 'Symptoms', 'icon': 'circle', 'colorHex': '#AAAAAA', 'isDefault': true, 'sortOrder': 1},
        ],
        'profile': {'autoAiSuggestions': true},
        'isUnlimited': true,
        'isAdmin': false,
      }), 200);
    }
    if (request.url.path == '/api/ai/suggestions') {
      return http.Response(jsonEncode({'result': ['Brain fog']}), 200);
    }
    return http.Response('not found', 404);
  }),
);

void main() {
  setUp(() {
    mockHealthConnectUnavailable();
    mockHcPersistedGrantUnset();
    TabsBackend.debugResetSharedCaches();
    QuickLogCache.instance.debugReset();
    final disk = <String, String>{};
    LogEntryOutbox.instance
      ..debugReset()
      ..debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async => disk[key] = value,
        delete: (key) async => disk.remove(key),
      );
  });

  testWidgets('dock remount restores Quick Log text, subject and chips',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = FakeSessionStore()
      ..email = _first
      ..token = 'first-token';
    await tester.pumpWidget(MaterialApp(home:
      MainShell(email: _first, quickLogBackend: _backend(session)),
    ));
    await _switch(tester, Icons.edit);
    await tester.tap(find.text('Symptoms'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.tap(find.text('Brain fog').first);
    await tester.enterText(_draftField(), 'draft detail');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await _switch(tester, Icons.assignment);
    expect(find.byKey(_quick), findsNothing);
    await _switch(tester, Icons.edit);
    expect(_draft(tester), 'draft detail');
    expect(find.text('Brain fog · draft detail'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byTooltip('Log typed note'));
    await tester.pump();
    await tester.pump();
    expect(LogEntryOutbox.instance.entries.single.categoryId, '9');
    expect(LogEntryOutbox.instance.entries.single.manualText, 'draft detail');
    await _switch(tester, Icons.assignment);
    await _switch(tester, Icons.edit);
    expect(_draft(tester), isEmpty);
  });

  testWidgets('changing the dock account never restores its previous draft',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final owner = ValueNotifier<String>(_first);
    addTearDown(owner.dispose);
    final session = FakeSessionStore()
      ..email = _first
      ..token = 'first-token';
    final backend = _backend(session);
    await tester.pumpWidget(MaterialApp(
      home: ValueListenableBuilder(
        valueListenable: owner,
        builder: (context, email, child) =>
            MainShell(email: email, quickLogBackend: backend),
      ),
    ));
    await _switch(tester, Icons.edit);
    await tester.enterText(_draftField(), 'private previous-owner text');
    await tester.pump();
    await _switch(tester, Icons.assignment);
    session.email = 'second@example.test';
    session.token = 'second-token';
    owner.value = session.email!;
    await tester.pump();
    await _switch(tester, Icons.edit);
    expect(_draft(tester), isEmpty);
    expect(find.textContaining('private previous-owner text'), findsNothing);
  });
}
