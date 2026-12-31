import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';

import 'test_helpers.dart';

/// Workout dedup (Dec 8, 2026) — History surface pins: a
/// merged Push-Up entry presents the COMBINED line (reps/sets
/// from Tabs, duration from the Health Connect session) on
/// the card and in the detail dialog, with the ruled
/// provenance banner; the stored body and the machine payload
/// never render. Un-merged, the same entry renders exactly as
/// Push-Up View left it. Harness mirrors
/// workout_sync_history_test.dart.

const _categories = <Map<String, dynamic>>[
  {
    'id': 7,
    'name': 'General',
    'icon': 'circle',
    'colorHex': '#CCCCCC',
    'isDefault': true,
    'sortOrder': 0,
  },
  {
    'id': 5,
    'name': 'Exercise',
    'icon': 'circle',
    'colorHex': '#7C6EFF',
    'isDefault': false,
    'sortOrder': 2,
  },
];

final _now = DateTime(2026, 11, 26, 12).millisecondsSinceEpoch;
const _puId = 777;

/// The Push-Up entry as the server carries it: stored body
/// with the Tabs timer duration (6:40), the reserved chip,
/// the strict payload in manualText.
Map<String, dynamic> _pushUpEntryJson() => {
      'id': _puId,
      'categoryId': 5,
      'body': '15 push-ups · 3 sets · 6:40',
      'chips': '["Push-Up View"]',
      'manualText': const PushUpSessionPayload(
        reps: 15,
        sets: [5, 5, 5],
        seconds: 400,
        mode: PushUpSessionMode.camera,
      ).encode(),
      'timestamp': _now - 3600000,
    };

class _FakeServer {
  final List<Map<String, dynamic>> entries;

  _FakeServer(this.entries);

  TabsBackend backend() {
    final store = FakeSessionStore()..token = 'test-token';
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

/// The singleton workout store over an in-memory disk, warmed
/// owner-bound; with [merged], it holds the adoption link
/// (with session facts) for the Push-Up entry — a 20-minute
/// HC window around the entry's own 6:40.
Future<WorkoutSyncStore> _freshWorkoutStore({bool merged = true}) async {
  final disk = <String, String>{};
  final store = WorkoutSyncStore.instance;
  store.debugReset();
  store.debugSetStore(
    read: (key) async => disk[key],
    write: (key, value) async => disk[key] = value,
    delete: (key) async => disk.remove(key),
  );
  await store.warmFromDisk(currentEmail: 'a@example.com');
  if (merged) {
    final start = _now - 3600000;
    await store.recordNewSession(WorkoutSession(
      startMs: start - 120000,
      endMs: start + 1080000,
      exerciseType: 70,
      hcId: 'uuid-pu',
    ), entryId: '$_puId',
      state: WorkoutLinkState.adopted,
      origin: WorkoutLinkOrigin.manual,
    );
  }
  return store;
}

Future<void> _pumpHistory(WidgetTester tester, _FakeServer server) async {
  await tester.pumpWidget(
    MaterialApp(
      home: HistoryScreen(backend: server.backend(), outbox: _freshOutbox()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => TabsBackend.debugResetSharedCaches());

  group('pure display helpers', () {
    test('entryCombinedText never renders the Push-Up payload',
        () {
      final entry = buildPushUpSessionEntry(
        id: '777',
        categoryId: '5',
        payload: const PushUpSessionPayload(
          reps: 15,
          sets: [5, 5, 5],
          seconds: 400,
          mode: PushUpSessionMode.camera,
        ),
        timestampMs: _now - 3600000,
      );
      expect(entryCombinedText(entry), entry.body);
      expect(entryCombinedText(entry), '15 push-ups · 3 sets · 6:40');
    });

    test('mergedPushUpDisplayBody composes from the warmed '
        'store and is null without the link', () async {
      final entry = buildPushUpSessionEntry(
        id: '777',
        categoryId: '5',
        payload: const PushUpSessionPayload(
          reps: 15,
          sets: [5, 5, 5],
          seconds: 400,
          mode: PushUpSessionMode.camera,
        ),
        timestampMs: _now - 3600000,
      );
      final mergedStore = await _freshWorkoutStore(merged: true);
      expect(
        mergedPushUpDisplayBody(entry, store: mergedStore),
        '15 push-ups · 3 sets · 20 min',
      );
      final bareStore = await _freshWorkoutStore(merged: false);
      expect(mergedPushUpDisplayBody(entry, store: bareStore), isNull);
    });
  });

  group('rendering', () {
    testWidgets('merged card shows the combined line; the '
        'stored body and the payload never render',
        (tester) async {
      await _freshWorkoutStore();
      final server = _FakeServer([_pushUpEntryJson()]);
      await _pumpHistory(tester, server);

      expect(find.text('15 push-ups · 3 sets · 20 min'), findsOneWidget);
      expect(find.text('15 push-ups · 3 sets · 6:40'), findsNothing);
      expect(find.textContaining('"reps"'), findsNothing);
    });

    testWidgets('merged detail: combined body + provenance '
        'banner, entry stays editable', (tester) async {
      await _freshWorkoutStore();
      final server = _FakeServer([_pushUpEntryJson()]);
      await _pumpHistory(tester, server);

      await tester.tap(find.text('15 push-ups · 3 sets · 20 min'));
      await tester.pumpAndSettle();

      expect(find.text('SYNCED FROM HEALTH CONNECT'), findsOneWidget);
      expect(
        find.text('15 push-ups · 3 sets · 20 min'),
        findsWidgets,
      );
      expect(find.byTooltip('Edit'), findsOneWidget);
      expect(find.textContaining('"reps"'), findsNothing);
    });

    testWidgets('un-merged Push-Up card renders exactly as '
        'stored, no banner in detail', (tester) async {
      await _freshWorkoutStore(merged: false);
      final server = _FakeServer([_pushUpEntryJson()]);
      await _pumpHistory(tester, server);

      expect(find.text('15 push-ups · 3 sets · 6:40'), findsOneWidget);
      await tester.tap(find.text('15 push-ups · 3 sets · 6:40'));
      await tester.pumpAndSettle();
      expect(find.text('SYNCED FROM HEALTH CONNECT'), findsNothing);
      expect(find.textContaining('"reps"'), findsNothing);
    });
  });
}
