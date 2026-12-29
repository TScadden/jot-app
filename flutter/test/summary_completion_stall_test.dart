import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/summary_completeness.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';

import 'test_helpers.dart';

/// Completion-to-streak stall (founder report, Dec 29, 2026). The
/// long account is the optimization baseline's offline-snapshot
/// input: 1,095 consecutive days, one log entry and one note each.
const _owner = 'long@example.invalid';
const _snapshotKey = 'offline_sync_snapshot_v1';
const _journalKey = 'summary_completion_journal_v1';

Map<String, dynamic> _threeYearPull() {
  final days = [
    for (var i = 0; i < 1095; i++) DateTime(2025, 11, 20 + i),
  ];
  return {
    'entries': [
      for (final d in days)
        {
          'id': dateStrOf(d),
          'categoryId': 'note',
          'body': 'sample',
          'chips': '',
          'manualText': 'sample',
          'timestamp': d.millisecondsSinceEpoch,
        },
    ],
    'categories': [
      {'id': 4, 'name': 'Goals & Habits'},
    ],
    'profile': {
      'medications': '[]',
      'reminders': '[]',
      'userLists': [
        {
          'name': '__user_notes__',
          'items': [for (final d in days) '${dateStrOf(d)} sample'],
        },
      ],
    },
  };
}

class _Disk {
  final Map<String, String> values = {};
  final List<({String key, int length})> writes = [];
  Completer<void>? gate;
  bool fail = false;

  Future<String?> read(String key) async => values[key];

  Future<void> write(String key, String value) async {
    if (fail) throw StateError('synthetic write failure');
    writes.add((key: key, length: value.length));
    final pending = gate;
    if (pending != null) await pending.future;
    values[key] = value;
  }

  Future<void> delete(String key) async => values.remove(key);
}

/// The production session lock admits one holder at a time.
class _LockingSession extends FakeSessionStore {
  Future<void> _tail = Future<void>.value();

  @override
  Future<T> withCredentials<T>(Future<T> Function(int?) action) {
    final run = _tail.then((_) => super.withCredentials(action));
    _tail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }
}

Future<void> _until(bool Function() done, String reason) async {
  final sw = Stopwatch()..start();
  while (!done()) {
    if (sw.elapsed > const Duration(seconds: 5)) fail('timed out: $reason');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  test('a landed check-in reaches the completion trigger with no '
      'whole-history write; the snapshot is written after the mirror',
      () async {
    final disk = _Disk();
    final snapshot = OfflineSyncSnapshot.testInstance()
      ..debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
    await snapshot.savePull(_threeYearPull(), owner: _owner);
    await snapshot.saveHabits([
      {'id': 'h1', 'title': 'Stretch', 'logs': <String>[]},
    ], owner: _owner);
    expect(disk.values[_snapshotKey]!.length, greaterThan(100000));
    disk.writes.clear();

    final pullGate = Completer<void>();
    final client = MockClient((request) async {
      if (request.url.path == '/api/habits/log') {
        return http.Response('{"success":true}', 200);
      }
      if (request.url.path == '/api/sync/pull') {
        await pullGate.future;
        return http.Response(
            jsonEncode({
              'entries': <Object>[],
              'categories': [
                {'id': 4, 'name': 'Goals & Habits'},
              ],
              'profile': <String, Object>{},
            }),
            200);
      }
      return http.Response('{"success":true}', 200);
    });
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = _owner;
    final loader = TodaySummaryLoader(
      backend: TabsBackend(client: client, sessionStore: session),
      sessionStore: session,
      planStore: TodayPlanStore.testInstance()
        ..debugSetStore(
            read: disk.read, write: disk.write, delete: disk.delete),
      outbox: HabitLogOutbox.testInstance()
        ..debugSetStore(
            read: disk.read, write: disk.write, delete: disk.delete),
      offlineSnapshot: snapshot,
    );

    final at = DateTime.now();
    final landed = Completer<void>();
    final whole = loader.setHabitCompleted(
      const TodayPlanItem(
        kind: PlanItemKind.habit,
        id: 'habit_h1',
        title: 'Stretch',
        timeDisplay: 'Anytime',
        isCompleted: false,
        habitId: 'h1',
      ),
      true,
      now: at,
      onPrimaryLanded: landed.complete,
    );
    await landed.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(disk.writes, isEmpty,
        reason: 'nothing whole-history is serialized before the trigger');
    expect((await snapshot.habits(owner: _owner))!.single.logs,
        [dateStrOf(at)],
        reason: 'the evaluation already sees the check-in');

    pullGate.complete();
    expect(await whole, isTrue);
    await _until(() => disk.writes.isNotEmpty, 'the display copy is saved');
    final saved =
        jsonDecode(disk.values[_snapshotKey]!) as Map<String, dynamic>;
    expect((saved['habits'] as List).single['logs'], [dateStrOf(at)]);
  });

  test('a whole-history snapshot write does not hold the session lock',
      () async {
    final disk = _Disk();
    OfflineSyncSnapshot.instance.debugSetStore(
        read: disk.read, write: disk.write, delete: disk.delete);
    addTearDown(OfflineSyncSnapshot.instance.clear);
    final gate = disk.gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final body = jsonEncode(_threeYearPull());
    final backend = TabsBackend(
      client: MockClient((_) async => http.Response(body, 200)),
      sessionStore: _LockingSession()
        ..token = 'tok'
        ..email = _owner,
    );

    expect(await backend.fetchSyncPull(), isNotNull);
    await _until(() => disk.writes.isNotEmpty, 'the snapshot write starts');
    expect(disk.writes.single.key, _snapshotKey);
    expect(disk.writes.single.length, greaterThan(100000));

    // Every request and medication tap takes this lock first.
    final session = await backend
        .captureCoachActionSession()
        .timeout(const Duration(seconds: 2), onTimeout: () => null);
    expect(session?.owner, _owner);
    expect(gate.isCompleted, isFalse);
  });

  group('SummaryCompletionWatcher', () {
    final dayStart = DateTime(2026, 11, 5, 4);
    final now = DateTime(2026, 11, 5, 10);
    late _Disk streakDisk;
    late _Disk journalDisk;
    late Map<String, String> markers;
    late SummaryCompletionWatcher watcher;
    late int events;
    late bool journaledAtEvent;

    setUp(() {
      streakDisk = _Disk();
      journalDisk = _Disk();
      markers = {};
      events = 0;
      journaledAtEvent = false;
      StreakStore.instance
        ..debugReset()
        ..debugSetStore(
          read: streakDisk.read,
          write: streakDisk.write,
          delete: streakDisk.delete,
        );
      watcher = SummaryCompletionWatcher(
        journal: SummaryCompletionJournal.testInstance()
          ..debugSetStore(
            read: journalDisk.read,
            write: journalDisk.write,
            delete: journalDisk.delete,
          ),
        onCompletion: (_, _) {
          events++;
          journaledAtEvent = journalDisk.values.containsKey(_journalKey);
        },
      )..debugSetMarkerStore(
          read: (key) async => markers[key],
          write: (key, value) async {
            markers[key] = value;
          },
        );
    });

    tearDown(() {
      watcher.dispose();
      StreakStore.instance.debugReset();
    });

    Future<bool> evaluate({String? seedStateJson}) {
      final entries = [
        QuickLogEntry(
          id: '100',
          categoryId: '6',
          body: 'Feeling: 4/5 Today',
          chips: jsonEncode(const [feelingCheckInTag]),
          manualText: '',
          timestamp: DateTime(2026, 11, 5, 9).millisecondsSinceEpoch,
        ),
      ];
      return watcher.maybeFireSummaryCompletion(
        context: SummaryCompletionContext(
          attestedPlan: AttestedPlan(
            plan: buildPlanForFeelingDay(
              feelingDayStart: dayStart,
              medications: const [],
              reminders: const [],
              habits: const [],
              localState: const TodayPlanLocalState(),
              entries: entries,
              medicationCategoryId: '8',
              goalsCategoryId: '4',
            ),
            attestation: const PlanAttestation(
              medicationsResolved: true,
              remindersResolved: true,
              habitsResolved: true,
            ),
          ),
          entries: entries,
          moodCategoryId: '6',
        ),
        pullSucceeded: true,
        seedCurrent: null,
        seedBest: null,
        seedStateJson: seedStateJson,
        now: now,
        journalOwner: _owner,
      );
    }

    test('overlapping evaluations fire one completion', () async {
      final fired = await Future.wait([evaluate(), evaluate()]);
      expect(fired.where((f) => f), hasLength(1));
      expect(events, 1);
    });

    test('a three-year streak celebrates on a small journal receipt',
        () async {
      final days = {
        for (var i = 1; i <= 1095; i++) dateStrOf(DateTime(2026, 11, 5 - i)),
      };
      final record = StreakState(
        seeded: true,
        countedDays: days,
        summaryCompletedDays: days,
        lastEvaluatedDay: '2026-11-04',
      );
      expect(await evaluate(seedStateJson: jsonEncode(record.toJson())),
          isTrue);
      expect(events, 1);
      expect(journaledAtEvent, isTrue);
      expect(journalDisk.writes.single.length, lessThan(1024));
      expect(StreakStore.instance.state!.countedDays, contains('2026-11-05'));
    });

    test('nothing is celebrated until the completion is on disk; the next '
        'trigger retries', () async {
      streakDisk.fail = true;
      journalDisk.fail = true;
      expect(await evaluate(), isFalse);
      expect(events, 0);
      expect(markers, isEmpty);

      streakDisk.fail = false;
      expect(await evaluate(), isTrue);
      expect(events, 1);
      expect(streakDisk.values[StreakStore.storageKey],
          contains('2026-11-05'));
    });
  });
}
