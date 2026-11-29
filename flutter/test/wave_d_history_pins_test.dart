import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';

import 'test_helpers.dart';

/// Wave D closing item C2 (Vera, PR #190 follow-ups §6 items
/// 1–2): two test-only pins for History's delete/Undo machinery.
///
/// (a) The _fetchGeneration guard (Vera Wave A Condition 3): a
/// stale fetch that started BEFORE a newer one must never apply
/// its snapshot over the newer state. Choreography: the delete's
/// revalidate (fetch A) is gated on a Completer at the HTTP pull;
/// the Undo's flush starts fetch B, which lands FIRST with the
/// restored entry; fetch A then lands with its stale pre-Undo
/// snapshot (and its epoch re-issue serves the same stale
/// snapshot), and the restored entry must still be on screen.
///
/// Load-bearing: deleting the post-pull `if (!isNewest()) return;`
/// in _fetchIntoState lets fetch A's stale snapshot overwrite
/// _entries — the restored entry vanishes and this test fails
/// (verified by mutation run, see BRAM-WAVE-D-REPORT).
///
/// (b) Tombstone × Condition 1 combined: a workout-linked entry
/// whose delete tombstoned its link, undone against a FAILING
/// outbox — the Condition-1 error surfaces, the entry stays
/// deleted, AND the link stays tombstoned (restoreLink must not
/// run on the failure path).
///
/// Load-bearing: an _undoDelete that ignores the stage/restore
/// bool (the pre-Condition-1 behavior) reinserts the entry and
/// restores the link — both assertions fail against that
/// mutation (verified by construction from the Condition-1 test
/// in wave_a_remainder_test.dart, whose harness this reuses).

Map<String, dynamic> _historyEntry(int id, String body) => {
      'id': id,
      'categoryId': 7,
      'body': body,
      'chips': '["General"]',
      'manualText': '',
      'timestamp': DateTime(2026, 11, 12, 12, id).millisecondsSinceEpoch,
    };

const _historyCategories = <Map<String, dynamic>>[
  {
    'id': 7,
    'name': 'General',
    'icon': 'circle',
    'colorHex': '#CCCCCC',
    'isDefault': true,
    'sortOrder': 0,
  },
];

String _pullBody(List<Map<String, dynamic>> entries) => jsonEncode({
      'entries': entries,
      'categories': _historyCategories,
      'profile': <String, dynamic>{},
      'isUnlimited': true,
      'isAdmin': false,
    });

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 200,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (condition()) return;
    await tester.pump(const Duration(milliseconds: 50));
  }
  fail('condition not met within $maxPumps pumps');
}

void main() {
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    WorkoutSyncStore.instance.debugReset();
  });

  testWidgets(
      'C2a stale fetch: fetch A (gated, pre-Undo snapshot) lands '
      'after fetch B and never reaches _entries', (tester) async {
    final serverEntries = <Map<String, dynamic>>[
      _historyEntry(42, 'newest entry'),
      _historyEntry(7, 'oldest entry'),
    ];
    final deletedIds = <int>[];
    final upsertedIds = <int>[];
    var pullCount = 0;
    final gateA = Completer<void>();

    TabsBackend backend() {
      final store = FakeSessionStore()..token = 'wave-d-token';
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          pullCount++;
          if (pullCount == 2) {
            // Fetch A: gated; when released it serves the stale
            // pre-Undo snapshot (the entry is deleted server-side
            // at this point, so the snapshot holds only id 7).
            await gateA.future;
            return http.Response(
              _pullBody([_historyEntry(7, 'oldest entry')]),
              200,
            );
          }
          if (pullCount == 4) {
            // Fetch A's epoch re-issue (the Undo's POST moved the
            // pull-mutation epoch): the re-issued GET still
            // serves the stale snapshot, so ONLY the generation
            // guard can keep it out of _entries.
            return http.Response(
              _pullBody([_historyEntry(7, 'oldest entry')]),
              200,
            );
          }
          // Live pulls serve the server's current rows.
          return http.Response(_pullBody(serverEntries), 200);
        }
        if (request.url.path.startsWith('/api/sync/entries/') &&
            request.method == 'DELETE') {
          final id = int.parse(request.url.pathSegments.last);
          deletedIds.add(id);
          serverEntries.removeWhere((e) => e['id'] == id);
          return http.Response('{"ok":true}', 200);
        }
        if (request.url.path == '/api/sync/entries' &&
            request.method == 'POST') {
          final decoded = jsonDecode(request.body) as Map<String, dynamic>;
          for (final raw in (decoded['entries'] as List)) {
            final entry = (raw as Map).cast<String, dynamic>();
            upsertedIds.add(entry['id'] as int);
            serverEntries.removeWhere((e) => e['id'] == entry['id']);
            serverEntries.add(entry);
          }
          return http.Response('{"ok":true}', 200);
        }
        return http.Response('not found', 404);
      });
      return TabsBackend(client: client, sessionStore: store);
    }

    LogEntryOutbox freshOutbox() {
      final disk = <String, String>{};
      final box = LogEntryOutbox.instance;
      box.debugReset();
      box.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async => disk[key] = value,
        delete: (key) async => disk.remove(key),
      );
      return box;
    }

    await tester.pumpWidget(MaterialApp(
      home: HistoryScreen(backend: backend(), outbox: freshOutbox()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('newest entry'), findsOneWidget);
    expect(find.text('oldest entry'), findsOneWidget);
    expect(pullCount, 1);

    // Delete the newest entry: the server DELETE lands, the
    // optimistic removal renders, and the quiet revalidate
    // (fetch A) starts — gated at its pull.
    await tester.tap(find.byIcon(Icons.delete).first);
    await _pumpUntil(tester, () => pullCount == 2);
    expect(deletedIds, [42]);
    expect(find.text('newest entry'), findsNothing);
    expect(find.text('Undo'), findsOneWidget);
    // Let the snackbar finish its entrance so the Undo tap lands
    // on its settled position.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    // Undo while fetch A is still in flight: the entry is
    // re-staged, the outbox flush POSTs it back, and the flush's
    // revalidate (fetch B) starts and lands with the restored
    // entry — all before A is released.
    await tester.tap(find.text('Undo'));
    await _pumpUntil(tester, () => pullCount == 3);
    await _pumpUntil(tester, () => upsertedIds.contains(42));
    await tester.pump();
    await tester.pump();
    expect(find.text('newest entry'), findsOneWidget);

    // Release fetch A: its stale snapshot lands (via the epoch
    // re-issue, pull 4), and the generation guard must drop it —
    // the restored entry stays on screen.
    gateA.complete();
    await _pumpUntil(tester, () => pullCount >= 4);
    await tester.pump();
    await tester.pump();
    expect(find.text('newest entry'), findsOneWidget,
        reason: 'the stale fetch A snapshot (without id 42) must '
            'never reach _entries after fetch B landed');
    expect(find.text('oldest entry'), findsOneWidget);
    // Drain the snackbar timers.
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
  });

  testWidgets(
      'C2b tombstone x Condition 1: Undo against a failing outbox '
      'keeps the entry deleted AND the workout link tombstoned',
      (tester) async {
    // Warmed workout store holding the live link for entry 581
    // (the wave_a_remainder harness pattern).
    final disk = <String, String>{};
    final store = WorkoutSyncStore.instance;
    store.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async => disk[key] = value,
      delete: (key) async => disk.remove(key),
    );
    await store.warmFromDisk(currentEmail: 'a@example.com');
    await store.recordLink(
      key: 'hc:uuid-581',
      entryId: '581',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
      hcId: 'uuid-581',
    );

    final serverEntries = <Map<String, dynamic>>[
      {
        'id': 581,
        'categoryId': 7,
        'body': 'Walking · 34 min',
        'chips': 'Workout, Health Connect',
        'manualText': 'avg HR 85 · max HR 119',
        'timestamp': DateTime(2026, 11, 26, 11).millisecondsSinceEpoch,
      },
    ];
    final deletedIds = <int>[];

    TabsBackend backend() {
      final session = FakeSessionStore()..token = 'wave-d-token';
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(_pullBody(serverEntries), 200);
        }
        if (request.url.path.startsWith('/api/sync/entries/') &&
            request.method == 'DELETE') {
          final id = int.parse(request.url.pathSegments.last);
          deletedIds.add(id);
          serverEntries.removeWhere((e) => e['id'] == id);
          return http.Response('{"ok":true}', 200);
        }
        if (request.url.path == '/api/sync/entries' &&
            request.method == 'POST') {
          return http.Response('{"ok":true}', 200);
        }
        return http.Response('not found', 404);
      });
      return TabsBackend(client: client, sessionStore: session);
    }

    // The Condition-1 outbox: loads fine (empty), every WRITE
    // fails, so the Undo's stage returns false.
    LogEntryOutbox failingOutbox() {
      final box = LogEntryOutbox.instance;
      box.debugReset();
      box.debugSetStore(
        read: (key) async => null,
        write: (key, value) async {
          throw StateError('failing outbox store: write failed');
        },
        delete: (key) async {},
      );
      return box;
    }

    await tester.pumpWidget(MaterialApp(
      home: HistoryScreen(backend: backend(), outbox: failingOutbox()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Walking · 34 min'), findsOneWidget);

    // Delete: the link is tombstoned by the delete hook and the
    // server DELETE lands.
    await tester.tap(find.byIcon(Icons.delete).first);
    await tester.pumpAndSettle();
    expect(deletedIds, [581]);
    expect(find.text('Walking · 34 min'), findsNothing);
    expect(
      store.linkForKey('hc:uuid-581')!.state,
      WorkoutLinkState.tombstoned,
    );
    expect(find.text('Undo'), findsOneWidget);

    // Undo with the failing outbox: Condition 1 fires — the
    // honest error shows, the entry stays deleted, and the
    // tombstone STANDS (restoreLink runs only on success).
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(
      find.text("Couldn't undo that delete — try again."),
      findsOneWidget,
    );
    expect(find.text('Walking · 34 min'), findsNothing);
    expect(
      store.linkForKey('hc:uuid-581')!.state,
      WorkoutLinkState.tombstoned,
      reason: 'a failed Undo must not lift the delete tombstone',
    );
    expect(store.keyForEntry('581'), isNull,
        reason: 'the tombstoned link keeps only its {state} — no '
            'live entry binding survives');
    // Drain the snackbar timers.
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
  });
}
