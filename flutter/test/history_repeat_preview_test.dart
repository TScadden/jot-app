import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';

import 'test_helpers.dart';

const _categories = <Map<String, dynamic>>[
  {
    'id': 3,
    'name': 'Symptoms',
    'icon': 'circle',
    'colorHex': '#4ECDC4',
    'isDefault': true,
    'sortOrder': 1,
  },
  {
    'id': 7,
    'name': 'General',
    'icon': 'circle',
    'colorHex': '#CCCCCC',
    'isDefault': true,
    'sortOrder': 0,
  },
];

Map<String, dynamic> _medicationEntry() => {
      'id': 42,
      'categoryId': 3,
      'body': 'Logged a medication',
      'chips': '["Symptoms"]',
      'manualText': '',
      'timestamp': DateTime(2026, 10, 12, 9, 30).millisecondsSinceEpoch,
    };

class _FakeServer {
  final List<Map<String, dynamic>> entries;

  final session = FakeSessionStore()
    ..token = 'test-token'
    ..email = 'first@example.test';
  int postCount = 0;

  _FakeServer(this.entries);

  TabsBackend backend() {
    final store = session;
    final client = MockClient((request) async {
      if (request.url.path == '/api/sync/pull') {
        return http.Response(
          jsonEncode({
            'entries': entries,
            'categories': _categories,
            'profile': <String, dynamic>{},
            'isUnlimited': true,
            'isAdmin': false,
          }),
          200,
        );
      }
      if (request.url.path == '/api/sync/entries' &&
          request.method == 'POST') {
        postCount++;
        return http.Response('not found', 404);
      }
      return http.Response('not found', 404);
    });
    return TabsBackend(client: client, sessionStore: store);
  }
}

LogEntryOutbox _freshOutbox() {
  final disk = <String, String>{};
  final outbox = LogEntryOutbox.instance;
  outbox.debugReset();
  outbox.debugSetStore(
    read: (key) async => disk[key],
    write: (key, value) async => disk[key] = value,
    delete: (key) async => disk.remove(key),
  );
  return outbox;
}

void main() {
  setUp(() => TabsBackend.debugResetSharedCaches());

  testWidgets('Repeat previews the exact entry; cancel saves nothing',
      (tester) async {
    final server = _FakeServer([_medicationEntry()]);
    final outbox = _freshOutbox();
    await tester.pumpWidget(MaterialApp(
      home: HistoryScreen(backend: server.backend(), outbox: outbox),
    ));
    await tester.pumpAndSettle();

    // Log polish (Dec 19) made the header action a round icon button;
    // the preview dialog still carries the 'Repeat entry' label.
    await tester.tap(find.byTooltip('Repeat last entry'));
    await tester.tap(find.byTooltip('Repeat last entry'));
    await tester.pumpAndSettle();
    expect(find.text('Repeat entry?'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Logged a medication'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Originally logged: Oct 12, 2026'), findsOneWidget);
    expect(outbox.entries, isEmpty);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(outbox.entries, isEmpty);
    expect(server.postCount, 0);

    await tester.tap(find.byTooltip('Repeat last entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Repeat entry'));
    await tester.pumpAndSettle();
    final copy = outbox.entries.single;
    expect(copy.body, 'Logged a medication');
    expect(copy.id, isNot('42'));
    expect(copy.timestamp, greaterThan(_medicationEntry()['timestamp'] as int));
  });

  testWidgets('Repeat cannot save after the preview session changes',
      (tester) async {
    final server = _FakeServer([_medicationEntry()]);
    final outbox = _freshOutbox();
    await tester.pumpWidget(MaterialApp(
      home: HistoryScreen(backend: server.backend(), outbox: outbox),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Repeat last entry'));
    await tester.pumpAndSettle();
    server.session.email = 'other@example.test';
    await tester.tap(find.widgetWithText(FilledButton, 'Repeat entry'));
    await tester.pumpAndSettle();
    expect(outbox.entries, isEmpty);
    expect(server.postCount, 0);
  });
}
