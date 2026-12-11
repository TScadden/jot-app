import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';

import 'test_helpers.dart';

/// Sheet-reload suite (founder report, Dec 10, 2026, VC 100260):
/// archiving a medication on the Medications & Side Effects screen
/// did NOT remove it from Today's Plan in the Daily Summary — the
/// row and the "items remaining" count stayed stale until an app
/// restart.
///
/// Diagnosis (FOUNDER-ARCHIVE-PLAN.md): the archive write, the plan
/// filter, and the pull cache are all correct. The break is
/// view-layer: the TodaySummaryCard loads the plan at mount and
/// after its OWN plan-row actions, and `_openSheet` renders the
/// retained `_data` with NO load — so any mutation made outside the
/// card (archive / un-archive a medication, Habits-screen edits) is
/// invisible to the sheet until a drain reload or a restart.
///
/// The fix (today_summary_card.dart): `_openSheet` fires the card's
/// existing reload — `unawaited(_load(includeTrends: false))`, the
/// same call the action-chain drain uses. When nothing changed the
/// reload's pull is served from the epoch+TTL cache (no network);
/// when a profile push landed, the epoch moved and the sheet
/// reconciles against the new blob.
///
/// Fixtures mirror test/today_plan_instant_tap_test.dart: a stateful
/// MockClient fake server whose pull reflects the stored profile,
/// and whose /api/sync/profile POST replaces the medications blob
/// wholesale (the real route's semantics). The "external write" in
/// each test goes through the SAME backend the card uses, via the
/// exact calls the Medications screen's save path makes
/// (invalidateSyncPull + postSyncProfile), so the profile-mutation
/// epoch moves exactly as it does on device.

class MemoryStore {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

TodayPlanStore planStoreWith(MemoryStore s) {
  final store = TodayPlanStore.testInstance();
  store.debugSetStore(read: s.read, write: s.write, delete: s.delete);
  return store;
}

TodaySummaryCache cacheWith(MemoryStore s) {
  final cache = TodaySummaryCache.testInstance();
  cache.debugSetStore(read: s.read, write: s.write, delete: s.delete);
  return cache;
}

class FakeSummaryHc extends HealthConnectService {
  @override
  Future<int?> readSleepMinutes(String dateStr) async => null;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    return const [];
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      const [];
}

Map<String, dynamic> medRow({
  required String id,
  required String name,
  required String dose,
  required bool present,
  String endDate = 'Present',
}) {
  return {
    'id': id,
    'name': name,
    'dose': dose,
    'frequency': 'Daily',
    'startDate': '2026-01-01',
    'endDate': endDate,
    'isPresent': present,
    'isDeleted': false,
    'updatedAt': '1760000000000',
  };
}

List<Map<String, dynamic>> activeMeds() => [
      medRow(
        id: 'med-uuid-1',
        name: 'Desvenlafaxine Succinate ER',
        dose: '50mg',
        present: true,
      ),
      medRow(
        id: 'med-uuid-2',
        name: 'Ivabradine',
        dose: '7.5 mg',
        present: true,
      ),
    ];

List<Map<String, dynamic>> desvenlafaxineArchivedMeds() => [
      medRow(
        id: 'med-uuid-1',
        name: 'Desvenlafaxine Succinate ER',
        dose: '50mg',
        present: false,
        endDate: 'Dec 10, 2026',
      ),
      medRow(
        id: 'med-uuid-2',
        name: 'Ivabradine',
        dose: '7.5 mg',
        present: true,
      ),
    ];

/// Stateful fake server. The pull serves the CURRENT [medRows];
/// a POST /api/sync/profile replaces them wholesale, exactly like
/// the production route. [pullCount] counts pull GETs so a test can
/// prove whether a reload cost network or was cache-served.
class SheetServer {
  List<Map<String, dynamic>> medRows;
  int pullCount = 0;

  SheetServer(this.medRows);

  http.Client get client => MockClient(_handle);

  Map<String, dynamic> _pullBody() {
    return {
      'entries': const [],
      'categories': [
        {'id': 1, 'name': 'Symptoms'},
        {'id': 4, 'name': 'Goals & Habits'},
        {'id': 8, 'name': 'Medication'},
      ],
      'profile': {'medications': jsonEncode(medRows), 'reminders': '[]'},
      'isUnlimited': true,
      'isAdmin': false,
    };
  }

  Future<http.Response> _handle(http.Request request) async {
    if (request.url.path == '/api/sync/pull') {
      pullCount++;
      return http.Response(jsonEncode(_pullBody()), 200);
    }
    if (request.url.path == '/api/sync/profile') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final meds = body['medications'];
      if (meds is String) {
        medRows = (jsonDecode(meds) as List)
            .map((e) => (e as Map).cast<String, dynamic>())
            .toList();
      }
      return http.Response('{"success":true}', 200);
    }
    if (request.url.path == '/api/habits') {
      return http.Response('{"habits":[]}', 200);
    }
    if (request.url.path == '/api/sync/entries') {
      return http.Response('{"success":true}', 200);
    }
    return http.Response('{}', 404);
  }
}

/// Lets real-async completions land in the fake-async test zone
/// (same bridge the R35 / instant-tap suites use).
Future<void> bridgeRealAsync(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
  }
  await tester.pump();
}

/// Mounts the card (sheet closed) and returns the backend the card
/// shares with the rest of the app, so a test can make the same
/// "outside" writes another screen would make.
Future<TabsBackend> pumpCard(WidgetTester tester, SheetServer server) async {
  final session = FakeSessionStore()
    ..token = 'tok'
    ..email = 'a@x.com';
  final backend = TabsBackend(client: server.client, sessionStore: session);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: TodaySummaryCard(
            backend: backend,
            healthConnectService: FakeSummaryHc(),
            planStore: planStoreWith(MemoryStore()),
            summaryCache: cacheWith(MemoryStore()),
            sessionStore: session,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await bridgeRealAsync(tester);
  return backend;
}

Future<void> openSheet(WidgetTester tester) async {
  await tester.tap(find.text('Today Summary'));
  await tester.pumpAndSettle();
  // Post-fix, opening the sheet fires the reconciling reload; let
  // it land before asserting.
  await bridgeRealAsync(tester);
  await tester.pumpAndSettle();
}

Future<void> closeSheet(WidgetTester tester) async {
  // Tap the barrier above the sheet (the sheet caps at ~80% of the
  // screen height, so the top strip is the modal barrier).
  await tester.tapAt(const Offset(20, 20));
  await tester.pumpAndSettle();
}

/// The Medications screen's save, at the backend level: the same
/// invalidate + postSyncProfile sequence `_mutateDoc` runs, which
/// is what moves the profile-mutation epoch on device.
Future<void> externalMedWrite(
    TabsBackend backend, List<Map<String, dynamic>> rows) async {
  backend.invalidateSyncPull();
  final ok =
      await backend.postSyncProfile({'medications': jsonEncode(rows)});
  expect(ok, isTrue, reason: 'the outside profile write must land');
  backend.invalidateSyncPull();
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);
  setUp(() {
    final mem = <String, String>{};
    HealthHistoryStore.instance.debugSetStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );
    HealthHistoryStore.instance.debugReset();
  });

  testWidgets(
      'archive outside the card: reopening the sheet drops the '
      'archived medication and corrects the remaining count',
      (tester) async {
    final server = SheetServer(activeMeds());
    final backend = await pumpCard(tester, server);

    await openSheet(tester);
    expect(find.text('Desvenlafaxine Succinate ER'), findsOneWidget);
    expect(find.text('Ivabradine'), findsOneWidget);
    expect(find.textContaining('2 items remaining'), findsWidgets);
    await closeSheet(tester);

    // The founder's action, on another screen: archive
    // Desvenlafaxine. The write lands; the epoch moves.
    await externalMedWrite(backend, desvenlafaxineArchivedMeds());
    final pullsAfterWrite = server.pullCount;

    await openSheet(tester);

    // The sheet must reflect the write: the archived med is gone,
    // the surviving med stays, the count is corrected, and the
    // reload really re-fetched (the epoch had moved).
    expect(find.text('Desvenlafaxine Succinate ER'), findsNothing,
        reason: 'an archived medication must leave Today\'s Plan '
            'when the sheet is reopened');
    expect(find.text('Ivabradine'), findsOneWidget);
    expect(find.textContaining('1 item remaining'), findsWidgets);
    expect(server.pullCount, greaterThan(pullsAfterWrite),
        reason: 'the reopen reload must refetch after a profile '
            'push moved the epoch');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'un-archive outside the card: reopening the sheet restores '
      'the medication to the plan', (tester) async {
    final server = SheetServer(desvenlafaxineArchivedMeds());
    final backend = await pumpCard(tester, server);

    await openSheet(tester);
    expect(find.text('Desvenlafaxine Succinate ER'), findsNothing);
    expect(find.text('Ivabradine'), findsOneWidget);
    await closeSheet(tester);

    // Restore the medication on the Medications screen.
    await externalMedWrite(backend, activeMeds());

    await openSheet(tester);

    expect(find.text('Desvenlafaxine Succinate ER'), findsOneWidget,
        reason: 'a restored medication must reappear in Today\'s '
            'Plan when the sheet is reopened');
    expect(find.text('Ivabradine'), findsOneWidget);
    expect(find.textContaining('2 items remaining'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'no-change reopen: the sheet still renders the plan and the '
      'reload costs no network (epoch+TTL cache serve)',
      (tester) async {
    final server = SheetServer(activeMeds());
    await pumpCard(tester, server);

    await openSheet(tester);
    expect(find.text('Desvenlafaxine Succinate ER'), findsOneWidget);
    expect(find.text('Ivabradine'), findsOneWidget);
    await closeSheet(tester);

    final pullsBeforeReopen = server.pullCount;
    await openSheet(tester);

    expect(find.text('Desvenlafaxine Succinate ER'), findsOneWidget);
    expect(find.text('Ivabradine'), findsOneWidget);
    expect(server.pullCount, pullsBeforeReopen,
        reason: 'with no intervening write, the reopen reload must '
            'be served from the pull cache — no network');
    expect(tester.takeException(), isNull);
  });
}
