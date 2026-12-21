import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_live.dart';

import 'test_helpers.dart';

void main() {
  const owner = 'habits-offline@example.test';
  final snapshot = OfflineSyncSnapshot.instance;
  final outbox = HabitLogOutbox.instance;
  late Map<String, String> disk;
  late FakeSessionStore session;
  final today = todayDateString();
  final rows = [
    {'id': '1', 'title': 'Stretch', 'logs': [today], 'color': '#9067ff'},
    {'id': '2', 'title': 'Journal', 'logs': <String>[]},
  ];
  setUp(() async {
    TabsBackend.debugResetSharedCaches();
    disk = {};
    Future<String?> read(String key) async => disk[key];
    Future<void> write(String key, String value) async { disk[key] = value; }
    Future<void> delete(String key) async { disk.remove(key); }
    snapshot.debugSetStore(read: read, write: write, delete: delete);
    outbox.debugSetStore(read: read, write: write, delete: delete);
    session = FakeSessionStore()..token = 'tok'..email = owner;
    await snapshot.saveHabits(rows, owner: owner);
    // Simulate a process restart; an in-memory roster cannot satisfy this.
    snapshot.debugReset();
    await snapshot.warmFromDisk(currentEmail: owner);
  });

  TabsBackend backend(MockClient client) =>
      TabsBackend(client: client, sessionStore: session);
  Widget screen(TabsBackend b) => MaterialApp(home: HabitsScreen(
        backend: b,
        notificationService: FakeReminderNotificationService(enabled: false),
        habitReminderEnabled: false,
      ));

  testWidgets('saved roster renders before GET, survives 503 and retries',
      (tester) async {
    final gates = [Completer<http.Response>(), Completer<http.Response>()];
    var reads = 0;
    final b = backend(MockClient((r) {
      if (r.url.path == '/api/habits') return gates[reads++].future;
      return Future.value(http.Response('{}', 503));
    }));
    await tester.pumpWidget(screen(b));
    await tester.pump();
    await tester.pump();
    expect(find.text('Stretch'), findsOneWidget);
    expect(find.text('Journal'), findsOneWidget);
    expect(find.text('No habits yet'), findsNothing);
    expect(find.text('1/2 DONE'), findsOneWidget);
    gates[0].complete(http.Response('{}', 503));
    // A completed habit's continuously animated flame never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Stretch'), findsOneWidget);
    expect(find.textContaining('waiting to sync'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    gates[1].complete(http.Response(jsonEncode({'habits': rows}), 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Stretch'), findsOneWidget);
    expect(find.textContaining('waiting to sync'), findsNothing);
  });

  testWidgets('cold start with no saved roster and 503 is not empty',
      (tester) async {
    await snapshot.clear();
    final b = backend(MockClient((r) async => http.Response('{}', 503)));
    await tester.pumpWidget(screen(b));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't load habits"), findsOneWidget);
    expect(find.text('No habits yet'), findsNothing);
  });

  testWidgets('different account does not paint previous account habits',
      (tester) async {
    session.email = 'second@example.test';
    final b = backend(MockClient((r) async => http.Response('{}', 503)));
    await tester.pumpWidget(screen(b));
    await tester.pumpAndSettle();
    expect(find.text('Stretch'), findsNothing);
    expect(find.text("Couldn't load habits"), findsOneWidget);
  });

  test('Tools cached glance reads disk without network', () async {
    var requests = 0;
    final b = backend(MockClient((r) async {
      requests++;
      return http.Response('{}', 503);
    }));
    final glance = await toolsCachedReads(backend: b)['habits']!();
    expect(glance?.value, '1');
    expect(glance?.unit, '/2');
    expect(glance?.items.map((i) => i.label), ['Stretch', 'Journal']);
    expect(requests, 0);
  });

  test('failed durable queue write is not reported saved', () async {
    outbox.debugSetStore(
      read: (key) async => null,
      write: (key, value) async => throw StateError('disk unavailable'),
    );
    final b = backend(MockClient((r) async => http.Response('{}', 503)));
    final active = await b.captureCoachActionSession();
    expect(await b.stageHabitDisplayCheckIn(PendingHabitLog(
      habitId: '2', title: 'Journal', date: today,
      completed: true, at: DateTime.now(),
    ), active!), isFalse);
    expect(await outbox.pending(owner: owner), isEmpty);
  });

  test('late delivery cannot remove a newer queued check-in', () async {
    final gate = Completer<http.Response>();
    final sent = Completer<void>();
    final b = backend(MockClient((r) {
      if (r.url.path == '/api/habits/log') {
        if (!sent.isCompleted) sent.complete();
        return gate.future;
      }
      return Future.value(http.Response('{}', 503));
    }));
    final active = (await b.captureCoachActionSession())!;
    PendingHabitLog log(bool checked) => PendingHabitLog(
        habitId: '2', title: 'Journal', date: today,
        completed: checked, at: DateTime.now());
    expect(await b.stageHabitDisplayCheckIn(log(true), active), isTrue);
    final mirrored = <bool>[];
    final flushing = outbox.flush(b, owner: owner,
        mirror: (log) async { mirrored.add(log.completed); });
    await sent.future;
    expect(await b.stageHabitDisplayCheckIn(log(false), active), isTrue);
    gate.complete(http.Response('{}', 200));
    await flushing;
    expect((await outbox.pending(owner: owner)).single.completed, isFalse);
    expect(mirrored, isEmpty, reason: 'newer queued state owns History mirror');
  });

  test('offline check-in overlays saved row and remains pending', () async {
    final b = backend(MockClient((r) async => http.Response('{}', 503)));
    final ownerSession = await b.captureCoachActionSession();
    expect(ownerSession, isNotNull);
    expect(await b.stageHabitDisplayCheckIn(PendingHabitLog(
      habitId: '2', title: 'Journal', date: today,
      completed: true, at: DateTime.now(),
    ), ownerSession!), isTrue);
    expect(outbox.retryChanges.value, greaterThan(0));
    final displayed = await b.readHabitsDisplaySnapshot();
    expect(displayed!.where((h) => h.logs.contains(today)).length, 2);
    expect(await outbox.pending(owner: owner), hasLength(1));
  });
}
