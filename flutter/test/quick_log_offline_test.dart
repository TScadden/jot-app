import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/widget_sync.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';

import 'test_helpers.dart';

const _owner = 'offline-owner@example.com';
const _other = 'another-owner@example.com';
const _cat = {
  'id': 7,
  'name': 'General',
  'colorHex': '#CCCCCC',
  'isDefault': true,
  'sortOrder': 0,
};
Map<String, dynamic> _pull() => {
  'categories': [_cat],
  'entries': [
    {
      'id': 123, 'categoryId': 7, 'body': 'Saved walk',
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    },
  ],
  'profile': {'medications': '[]'},
  'isUnlimited': true,
  'isAdmin': false,
};

Future<void> _pump(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.pump(const Duration(milliseconds: 25));
  }
}

void main() {
  late Map<String, String> disk;
  late FakeSessionStore session;
  late LogEntryOutbox outbox;
  late OfflineSyncSnapshot snapshot;
  setUp(() {
    disk = <String, String>{};
    session = FakeSessionStore()..token = 'test-token'..email = _owner;
    TabsBackend.debugResetSharedCaches();
    outbox = LogEntryOutbox.instance;
    outbox.debugReset();
    outbox.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    snapshot = OfflineSyncSnapshot.instance;
    snapshot.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    QuickLogCache.instance.debugReset();
    QuickLogCache.instance.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    HomeDataCache.instance.debugReset();
    HomeDataCache.instance.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async { disk[key] = value; },
      delete: (key) async { disk.remove(key); },
    );
    WidgetSync.debugSetBridge(save: (key, value) async {}, update: () async {});
  });

  tearDown(() {
    snapshot.debugReset();
    outbox.debugReset();
    QuickLogCache.instance.debugReset();
    HomeDataCache.instance.debugReset();
    WidgetSync.debugResetBridge();
  });

  testWidgets('cold Quick Log paints saved roster and recents before network, queues offline', (t) async {
    await snapshot.savePull(_pull(), owner: _owner);
    snapshot.debugReset(); // simulate a cold app / rehydrated secure disk
    await snapshot.warmFromDisk(currentEmail: _owner);
    expect(QuickLogCache.instance.snapshot.categoriesLoaded, isFalse);
    final pullGate = Completer<http.Response>();
    var aiPosts = 0;
    var categoryPosts = 0;
    final backend = TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        if (request.url.path == '/api/sync/pull') return pullGate.future;
        if (request.url.path == '/api/sync/categories') categoryPosts++;
        if (request.url.path == '/api/ai/suggestions') aiPosts++;
        return http.Response('offline', 503);
      }),
    );
    final draft = QuickLogTabDraft(owner: _owner);
    await t.pumpWidget(MaterialApp(home: QuickLogScreen(
      backend: backend, outbox: outbox, tabDraft: draft,
    )));
    await _pump(t);
    expect(pullGate.isCompleted, isFalse);
    expect(find.text('General'), findsWidgets);
    expect(find.text('Saved walk'), findsOneWidget);
    expect(find.text('AI suggestions require a connection.'), findsOneWidget);
    expect(find.text('Add'), findsNothing, reason: 'never write a stale full-list roster');
    await t.enterText(find.byType(TextField).first, 'Offline walk');
    await t.pump();
    await t.tap(find.byTooltip('Log typed note'));
    await _pump(t);
    expect(outbox.records, hasLength(1));
    expect(outbox.records.single.entry.body, 'Offline walk');
    expect(outbox.records.single.entry.categoryId, '7');
    expect(disk[LogEntryOutbox.storageKey], contains('Offline walk'));
    expect(find.text('Entry saved on device · Pending sync'), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField).first).controller!.text, isEmpty);
    expect(aiPosts, 0);
    expect(categoryPosts, 0);
    pullGate.complete(http.Response('offline', 503));
    await _pump(t);
    expect(find.text('General'), findsWidgets);
    expect(find.text('Saved walk'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 25));
  });

  testWidgets('no local roster: draft remains editable but no fabricated category or save', (t) async {
    final backend = TabsBackend(sessionStore: session,
      client: MockClient((_) async => http.Response('offline', 503)));
    await t.pumpWidget(MaterialApp(home: QuickLogScreen(
      backend: backend, outbox: outbox, tabDraft: QuickLogTabDraft(owner: _owner),
    )));
    await _pump(t);
    expect(find.textContaining("Couldn't reach the Tabs server"), findsOneWidget);
    expect(find.textContaining('Saved categories unavailable'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, 'Keep this draft');
    await t.pump();
    expect(t.widget<IconButton>(find.byWidgetPredicate((widget) =>
        widget is IconButton && widget.tooltip == 'Log typed note')).onPressed, isNull);
    expect(outbox.records, isEmpty);
    await t.tap(find.text('Try again'));
    await _pump(t);
    expect(t.widget<TextField>(find.byType(TextField).first).controller!.text, 'Keep this draft');
  });

  testWidgets('different signed-in owner cannot see old disk or quick cache content', (t) async {
    await snapshot.savePull(_pull(), owner: _owner);
    QuickLogCache.instance.applyLoad(
      categories: await snapshot.categories(owner: _owner) ?? [],
      recentSuggestions: await snapshot.entries(owner: _owner) ?? [],
      todayCount: 1, isUnlimited: true, isAdmin: false, ownerEmail: _owner,
    );
    await session.saveSession(
      token: 'new-owner-token', refreshToken: '', email: _other,
    );
    final backend = TabsBackend(sessionStore: session,
      client: MockClient((_) async => http.Response('offline', 503)));
    await t.pumpWidget(MaterialApp(home: QuickLogScreen(
      backend: backend, outbox: outbox, tabDraft: QuickLogTabDraft(owner: _other),
    )));
    await _pump(t);
    expect(find.text('Saved walk'), findsNothing);
    expect(find.text('General'), findsNothing);
    expect(find.textContaining('Saved categories unavailable'), findsOneWidget);
  });

  testWidgets('reconnecting restores draft, clears offline notice, enables live category controls', (t) async {
    var online = false;
    final backend = TabsBackend(sessionStore: session,
      client: MockClient((request) async => online
        ? http.Response(jsonEncode(_pull()), 200)
        : http.Response('offline', 503)));
    await t.pumpWidget(MaterialApp(home: QuickLogScreen(
      backend: backend, outbox: outbox, tabDraft: QuickLogTabDraft(owner: _owner),
    )));
    await _pump(t);
    await t.enterText(find.byType(TextField).first, 'Retained draft');
    online = true;
    await t.tap(find.text('Try again'));
    await _pump(t);
    expect(find.text('General'), findsWidgets);
    expect(find.text('Add'), findsWidgets);
    expect(find.text('Try again'), findsNothing);
    expect(t.widget<TextField>(find.byType(TextField).first).controller!.text, 'Retained draft');
    expect(t.widget<IconButton>(find.byWidgetPredicate((widget) =>
        widget is IconButton && widget.tooltip == 'Log typed note')).onPressed, isNotNull);
  });
}
