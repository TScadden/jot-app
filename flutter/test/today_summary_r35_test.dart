import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/onboarding/welcome_screen.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';

import 'test_helpers.dart';

/// Round 35 — Today Summary audit regression suite.
///
/// Fixtures mimic the server's REAL shapes: int8 columns arrive as
/// JSON strings (node-pg), profile blobs are JSON strings, habit rows
/// carry `target_time` + `logs` date strings, and medication blob rows
/// use native's view-model shape (no timesPerDay).

String day(DateTime d) => dateStrOf(d);

DateTime get _now => DateTime.now();

/// Fixture entry timestamps: safely inside "today" but a few minutes
/// in the past — a fixture stamped at handler time would land a few
/// milliseconds AFTER the loader's captured `now` and read as a
/// future entry (the symptom window excludes those, like native).
/// Midnight fix (Dec 27, 2026): clamped to the start of today, so the
/// five minutes back can never land on YESTERDAY. Before the clamp, a
/// suite running in the first five minutes after midnight stamped its
/// fixtures into the previous day while `_today` resolved to the new
/// one, the entries read as not-today, and the assertions failed. That
/// is exactly what sank the 100338 release build, whose test step ran
/// 23:53 -> 00:11 UTC. The start of today is still strictly in the past
/// for any moment after midnight, so the future-entry rule above holds.
int get _pastMs {
  final now = DateTime.now();
  final startOfToday = DateTime(now.year, now.month, now.day);
  final back = now.subtract(const Duration(minutes: 5));
  return (back.isBefore(startOfToday) ? startOfToday : back)
      .millisecondsSinceEpoch;
}
String get _today => day(_now);
String daysAgo(int n) => day(calendarDaysBefore(_now, n));

/// In-memory secure-storage backing for the plan store / cache.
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

/// Lets real-async completions land in the fake-async test zone:
/// some loader flows have real-async hops whose completions land
/// on the real event loop while their continuations need a
/// fake-zone pump. Interleave the two, several rounds, or a flow
/// can sit mid-chain forever under fake async.
Future<void> bridgeRealAsync(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
  }
  await tester.pump();
}

class FakeSummaryHc extends HealthConnectService {
  final Map<String, int> sleepByDate;
  final List<({String date, int bpm})> rhrHistory;
  FakeSummaryHc({this.sleepByDate = const {}, this.rhrHistory = const []});

  @override
  Future<int?> readSleepMinutes(String dateStr) async =>
      sleepByDate[dateStr];

  // R70 WS2 — trends now read sleep through the union helper's
  // range read; the fake derives it from the same per-date map.
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    final dates = sleepByDate.keys.toList()..sort();
    return [
      for (final d in dates) (date: d, mins: sleepByDate[d]!, deep: 0),
    ];
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      rhrHistory;
}

HabitDto habit(String id, String title,
        {String target = 'Anytime', List<String> logs = const []}) =>
    HabitDto(id: id, title: title, logs: logs, targetTime: target);

QuickLogEntry entry(String id, String categoryId, String body, DateTime at) =>
    QuickLogEntry(
      id: id,
      categoryId: categoryId,
      body: body,
      chips: '[]',
      manualText: '',
      timestamp: at.millisecondsSinceEpoch,
    );

void main() {
  setUp(() {
    final disk = <String, String>{};
    LogEntryOutbox.instance
      ..debugReset()
      ..debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async { disk[key] = value; },
        delete: (key) async { disk.remove(key); },
      );
  });
  // Intraday gate harness (Dec 4, 2026): fail the HC channel fast so
  // the background capture's sequential walk leaves no timers pending.
  setUp(mockHealthConnectUnavailable);
  // Oct 26, 2026 perf package: the sync-pull/habits caches are STATIC
  // and session-keyed, and every case here reuses the token 'tok' —
  // reset between cases so one case's cached pull body cannot be
  // served to the next case's fresh fake server.
  setUp(TabsBackend.debugResetSharedCaches);
  // R70 WS2 — the union helper reads/writes the shared history
  // store; reset it (in-memory backing) so cases stay isolated.
  setUp(() {
    final mem = <String, String>{};
    HealthHistoryStore.instance.debugSetStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );
    HealthHistoryStore.instance.debugReset();
  });

  group('buildTodayPlan — native summaryText (TodayViewModel port)', () {
    TodayPlanData build({
      List<SummaryMedication> meds = const [],
      List<SummaryReminder> reminders = const [],
      List<HabitDto> habits = const [],
      TodayPlanLocalState local = const TodayPlanLocalState(),
      List<QuickLogEntry> entries = const [],
      String? medCategoryId,
      String? goalsCategoryId = '4',
      DateTime? now,
    }) =>
        buildTodayPlan(
          medications: meds,
          reminders: reminders,
          habits: habits,
          localState: local,
          entries: entries,
          medicationCategoryId: medCategoryId,
          goalsCategoryId: goalsCategoryId,
          now: now ?? DateTime(2026, 10, 13, 9, 0),
        );

    test('empty plan → "No plans recorded today"', () {
      expect(build().summaryText, 'No plans recorded today');
      expect(build().remainingCount, 0);
    });

    test('remaining counts + pluralization', () {
      final data = build(habits: [habit('h1', 'A'), habit('h2', 'B')]);
      expect(data.summaryText, '2 items remaining');
      final one = build(habits: [habit('h1', 'A')]);
      expect(one.summaryText, '1 item remaining');
    });

    test('all complete → "Everything planned for today is complete" '
        'and the completed item does not render (R41)', () {
      final data = build(
        habits: [habit('h1', 'A', logs: ['2026-10-13'])],
        entries: [
          entry('7', '4', 'Completed habit: A', DateTime(2026, 10, 13, 8, 5)),
        ],
      );
      expect(data.summaryText, 'Everything planned for today is complete');
      expect(data.items, isEmpty);
      expect(data.plannedCount, 1);
      expect(data.remainingCount, 0);
    });

    test('skip-counts-complete (founder ruling, Nov 25, 2026): '
        'skip-only plan → remaining 0, complete subtitle, nothing '
        'renders', () {
      final data = build(
        meds: const [
          SummaryMedication(key: 'm1', name: 'MedA', dose: '5mg'),
        ],
        medCategoryId: '8',
        entries: [
          entry('1', '8', '[Corrected to Skipped] Took MedA 5mg',
              DateTime(2026, 10, 13, 8)),
        ],
      );
      expect(data.plannedCount, 1);
      expect(data.items, isEmpty);
      expect(data.remainingCount, 0);
      expect(data.summaryText, 'Everything planned for today is complete');
    });

    test('skip-counts-complete: taken + skipped mix → remaining 0',
        () {
      final data = build(
        meds: const [
          SummaryMedication(key: 'm1', name: 'MedA', dose: '5mg'),
          SummaryMedication(key: 'm2', name: 'MedB', dose: '10mg'),
        ],
        medCategoryId: '8',
        entries: [
          entry('1', '8', 'Took MedA 5mg', DateTime(2026, 10, 13, 8)),
          entry('2', '8', '[Corrected to Skipped] Took MedB 10mg',
              DateTime(2026, 10, 13, 8, 5)),
        ],
      );
      expect(data.plannedCount, 2);
      expect(data.items, isEmpty);
      expect(data.remainingCount, 0);
      expect(data.summaryText, 'Everything planned for today is complete');
    });

    test('skip-counts-complete: skipped + SNOOZED → remaining 1 '
        '(a snooze is not a resolution)', () {
      final data = build(
        meds: const [
          SummaryMedication(key: 'm1', name: 'MedA', dose: '5mg'),
          SummaryMedication(key: 'm2', name: 'MedB', dose: '10mg'),
        ],
        medCategoryId: '8',
        local: const TodayPlanLocalState(medActions: {
          'm2|Daily': DoseStatus.snoozed,
        }),
        entries: [
          entry('1', '8', '[Corrected to Skipped] Took MedA 5mg',
              DateTime(2026, 10, 13, 8)),
        ],
      );
      expect(data.plannedCount, 2);
      expect(data.remainingCount, 1);
      expect(data.summaryText, '1 item remaining');
      expect(data.items.single.title, 'MedB');
      expect(data.items.single.status, DoseStatus.snoozed);
    });

    test('skip-counts-complete: skipped + pending habit → '
        'remaining 1 (only the skip resolved)', () {
      final data = build(
        meds: const [
          SummaryMedication(key: 'm1', name: 'MedA', dose: '5mg'),
        ],
        habits: [habit('h1', 'Stretch')],
        medCategoryId: '8',
        entries: [
          entry('1', '8', '[Corrected to Skipped] Took MedA 5mg',
              DateTime(2026, 10, 13, 8)),
        ],
      );
      expect(data.plannedCount, 2);
      expect(data.remainingCount, 1);
      expect(data.summaryText, '1 item remaining');
      expect(data.items.single.title, 'Stretch');
    });

    test('reminders contribute nothing — no items, no remaining, '
        'no overdue (Reminders train)', () {
      // 09:00 now; under the native rules an 08:00 reminder would
      // have been overdue and a 23:00 one remaining. Since the
      // Reminders train both are notifications only: the plan is
      // exactly as if they were never passed in.
      final data = build(reminders: [
        const SummaryReminder(
            id: 1, title: 'A', fixedHour: 8, fixedMinute: 0, isEnabled: true),
        const SummaryReminder(
            id: 2, title: 'B', fixedHour: 23, fixedMinute: 0, isEnabled: true),
      ]);
      expect(data.items, isEmpty);
      expect(data.plannedCount, 0);
      expect(data.remainingCount, 0);
      expect(data.overdueCount, 0);
      expect(data.summaryText, 'No plans recorded today');
    });

    test('disabled reminders are excluded (native: isEnabled only)', () {
      final data = build(reminders: [
        const SummaryReminder(
            id: 1, title: 'A', fixedHour: 8, fixedMinute: 0, isEnabled: false),
      ]);
      expect(data.items, isEmpty);
      expect(data.summaryText, 'No plans recorded today');
    });

    test('sort: open items by timeDisplay string order; a completed '
        'item is excluded entirely (R41)', () {
      final data = build(
        habits: [
          habit('h1', 'late', target: '21:00'),
          habit('h2', 'early', target: '07:30'),
          habit('h3', 'done', target: '06:00', logs: ['2026-10-13']),
        ],
        entries: [
          entry('7', '4', 'Completed habit: done',
              DateTime(2026, 10, 13, 6, 5)),
        ],
      );
      expect(data.items.map((i) => i.title).toList(), ['early', 'late']);
      expect(data.items.first.timeDisplay, '07:30');
      expect(data.plannedCount, 3);
    });

    test('habit completion follows server logs even when History differs', () {
      final fromLogsOnly = build(
        habits: [habit('h1', 'Stretch', logs: [_today])],
        now: _now,
      );
      expect(fromLogsOnly.items, isEmpty);
      expect(fromLogsOnly.plannedCount, 1);
      expect(fromLogsOnly.remainingCount, 0);

      final withStaleEntry = build(
        habits: [habit('h1', 'Stretch')],
        entries: [entry('9', '4', 'Completed habit: Stretch', _now)],
        now: _now,
      );
      expect(withStaleEntry.items.single.title, 'Stretch');
      expect(withStaleEntry.items.single.isCompleted, isFalse);
      expect(withStaleEntry.remainingCount, 1);
    });

    test('a Round 41 reminder entry and the local per-day set are '
        'both INERT now (Reminders train: reminders are '
        'notifications only, never plan items)', () {
      const rem = SummaryReminder(
          id: 1, title: 'A', fixedHour: 8, fixedMinute: 0, isEnabled: true);
      final fromSetOnly = build(
        reminders: [rem],
        local: const TodayPlanLocalState(completedReminderIds: {1}),
      );
      expect(fromSetOnly.items, isEmpty);
      expect(fromSetOnly.plannedCount, 0);
      expect(fromSetOnly.remainingCount, 0);
      final withEntry = build(
        reminders: [rem],
        entries: [
          entry('7', '4', 'Completed reminder: A', DateTime(2026, 10, 13, 8, 5)),
        ],
      );
      expect(withEntry.items, isEmpty);
      expect(withEntry.plannedCount, 0);
      expect(withEntry.remainingCount, 0);
    });
  });

  group('buildTodayPlan — medication status sources', () {
    const med = SummaryMedication(key: 'uuid-1', name: 'Ivabradine', dose: '7.5 mg');
    TodayPlanData build({
      TodayPlanLocalState local = const TodayPlanLocalState(),
      List<QuickLogEntry> entries = const [],
    }) =>
        buildTodayPlan(
          medications: const [med],
          reminders: const [],
          habits: const [],
          localState: local,
          entries: entries,
          medicationCategoryId: '8',
          now: _now,
        );

    test('default slot is Daily, status pending without any signal', () {
      final item = build().items.single;
      expect(item.slot, 'Daily');
      expect(item.timeDisplay, 'Daily');
      expect(item.status, DoseStatus.pending);
      expect(item.id, 'med_uuid-1_Daily');
    });

    test('a today "Took …" entry in the Medication category marks '
        'taken — and the dose leaves the rendered plan (R41)', () {
      final data = build(entries: [
        entry('10', '8', 'Took Ivabradine 7.5 mg', _now),
      ]);
      expect(data.items, isEmpty);
      expect(data.plannedCount, 1);
      expect(data.remainingCount, 0);
      expect(data.summaryText, 'Everything planned for today is complete');
    });

    test('R41 restore: the same fixture MINUS the "Took …" entry '
        'brings the dose back, present and actionable', () {
      final data = build(entries: const []);
      final item = data.items.single;
      expect(item.title, 'Ivabradine');
      expect(item.status, DoseStatus.pending);
      expect(item.isCompleted, isFalse);
      expect(data.remainingCount, 1);
    });

    test('a "[Corrected to Skipped]" entry marks SKIPPED (never '
        'taken) — and the dose leaves the rendered plan (R41)', () {
      final data = build(entries: [
        entry('10', '8', '[Corrected to Skipped] Took Ivabradine 7.5 mg', _now),
      ]);
      expect(data.items, isEmpty);
      expect(data.plannedCount, 1);
      // Founder ruling (Nov 25, 2026): a deliberately skipped dose
      // RESOLVES the item for completion counting — the subtitle
      // agrees with the rendered plan and the progress bar, which
      // already read this dose as resolved. (The pre-ruling native
      // count formula counted a skipped dose as not completed and
      // read "1 item remaining" here; that divergence is the bug
      // the ruling fixes.) The per-item record is unchanged: the
      // dose's status is SKIPPED, never taken.
      expect(data.remainingCount, 0);
      expect(data.summaryText, 'Everything planned for today is complete');
      // Deleting the corrected entry restores the dose to pending.
      final restored = build(entries: const []);
      expect(restored.items.single.status, DoseStatus.pending);
    });

    test('per-item record unchanged: skipped evidence stands as '
        'skipped and never as taken (adherence views unaffected)', () {
      final entries = [
        entry('10', '8', '[Corrected to Skipped] Took Ivabradine 7.5 mg', _now),
      ];
      expect(
        medSkippedFromEntries(
          medName: 'Ivabradine',
          todayEntries: entries,
          medicationCategoryId: '8',
        ),
        isTrue,
      );
      expect(
        medTakenFromEntries(
          medName: 'Ivabradine',
          todayEntries: entries,
          medicationCategoryId: '8',
        ),
        isFalse,
      );
    });

    test('yesterday\'s "Took …" entry does not leak into today', () {
      final data = build(entries: [
        entry('10', '8', 'Took Ivabradine 7.5 mg',
            calendarDaysBefore(_now, 1)),
      ]);
      expect(data.items.single.status, DoseStatus.pending);
    });

    test('R41 precedence: entry evidence wins over the local record '
        '— a "Took …" entry stands even when the local record says '
        'SKIPPED or PENDING', () {
      final skippedLocal = build(
        local: const TodayPlanLocalState(medActions: {
          'uuid-1|Daily': DoseStatus.skipped,
        }),
        entries: [entry('10', '8', 'Took Ivabradine 7.5 mg', _now)],
      );
      expect(skippedLocal.items, isEmpty); // taken per the entry
      expect(skippedLocal.remainingCount, 0);
      final pendingLocal = build(
        local: const TodayPlanLocalState(medActions: {
          'uuid-1|Daily': DoseStatus.pending,
        }),
        entries: [entry('10', '8', 'Took Ivabradine 7.5 mg', _now)],
      );
      expect(pendingLocal.items, isEmpty);
      expect(pendingLocal.remainingCount, 0);
    });

    test('R41 restore: a local TAKEN record whose entry was deleted '
        'no longer holds the dose out of the plan', () {
      final data = build(
        local: const TodayPlanLocalState(medActions: {
          'uuid-1|Daily': DoseStatus.taken,
        }),
        entries: const [],
      );
      expect(data.items.single.status, DoseStatus.pending);
      expect(data.remainingCount, 1);
    });

    test('a local SNOOZE remains visible: native logs nothing for '
        'a snooze, so the plan store is its only trace', () {
      final data = build(
        local: const TodayPlanLocalState(medActions: {
          'uuid-1|Daily': DoseStatus.snoozed,
        }),
      );
      expect(data.items.single.status, DoseStatus.snoozed);
    });

    test('blob rows: deleted + not-present meds are excluded', () {
      final deleted = SummaryMedication.fromBlobRow({
        'id': 'u1',
        'name': 'Gone',
        'dose': '5 mg',
        'isPresent': true,
        'isDeleted': true,
        'updatedAt': '1760000000000', // int8 as string — tolerated
      });
      final archived = SummaryMedication.fromBlobRow({
        'id': 'u2',
        'name': 'Old',
        'dose': '5 mg',
        'isPresent': false,
        'isDeleted': false,
      });
      final active = SummaryMedication.fromBlobRow({
        'id': 'u3',
        'name': 'Ivabradine',
        'dose': '7.5 mg',
        'isPresent': true,
        'isDeleted': false,
        'updatedAt': '1760000000000',
      });
      expect(deleted, isNull);
      expect(archived, isNull);
      expect(active?.name, 'Ivabradine');
      expect(active?.key, 'u3');
    });

    test('blob rows: string/num flag variants exclude archived + '
        'deleted meds (real payload shapes)', () {
      SummaryMedication? row(Map<String, dynamic> r) =>
          SummaryMedication.fromBlobRow({
            'id': 'u9',
            'name': 'Variant',
            'dose': '5 mg',
            ...r,
          });
      // Archived representations — every one must be excluded.
      expect(row({'isPresent': 'false'}), isNull);
      expect(row({'isPresent': 'False'}), isNull);
      expect(row({'isPresent': 0}), isNull);
      expect(row({'isPresent': '0'}), isNull);
      expect(row({'isArchived': true}), isNull);
      expect(row({'isArchived': 'true'}), isNull);
      expect(row({'isArchived': 1, 'isPresent': true}), isNull);
      // Deleted representations.
      expect(row({'isDeleted': 'true', 'isPresent': true}), isNull);
      expect(row({'isDeleted': 1, 'isPresent': true}), isNull);
      // Active representations — every one must survive.
      expect(row({'isPresent': 'true'})?.name, 'Variant');
      expect(row({'isPresent': 1})?.name, 'Variant');
      expect(row({'isPresent': '1'})?.name, 'Variant');
      expect(row({'isPresent': true, 'isArchived': 'false'})?.name,
          'Variant');
      expect(row({'isPresent': true, 'isDeleted': 'false'})?.name,
          'Variant');
    });

    test('blob rows: with no usable isPresent flag, a real end date '
        'marks the med ended; the "Present" sentinel stays active',
        () {
      SummaryMedication? row(Map<String, dynamic> r) =>
          SummaryMedication.fromBlobRow({
            'id': 'u10',
            'name': 'Ended',
            'dose': '5 mg',
            ...r,
          });
      expect(row({'endDate': '2026-08-01'}), isNull);
      expect(row({'endedDate': '2026-08-01'}), isNull);
      expect(row({'endDate': 'Present'})?.name, 'Ended');
      expect(row({'endDate': ''})?.name, 'Ended');
      expect(row({})?.name, 'Ended');
    });

    test('plan: archived meds in the real payload shape produce no '
        'rows and count nowhere; the active med remains', () {
      final rows = <Map<String, dynamic>>[
        {
          'id': 'a1',
          'name': 'Ivabradine',
          'dose': '7.5 mg',
          'isPresent': 'true', // string bool, real payload shape
          'isDeleted': 'false',
          'updatedAt': '1760000000000',
        },
        {
          'id': 'a2',
          'name': 'Sertraline', // stopped — archived via string flag
          'dose': '50 mg',
          'isPresent': 'false',
          'isDeleted': 'false',
        },
        {
          'id': 'a3',
          'name': 'Carvedilol', // stopped — archived via explicit stamp
          'dose': '3.125 mg',
          'isPresent': true,
          'isArchived': true,
        },
        {
          'id': 'a4',
          'name': 'Qulipta', // stopped — ended, no present flag
          'dose': '60 mg',
          'endDate': '2026-09-15',
        },
      ];
      // Mirrors TodaySummaryLoader._parseMeds exactly.
      final meds = rows
          .map(SummaryMedication.fromBlobRow)
          .whereType<SummaryMedication>()
          .toList();
      expect(meds.map((m) => m.name), ['Ivabradine']);
      final data = buildTodayPlan(
        medications: meds,
        reminders: const [],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: const [],
        medicationCategoryId: '8',
        now: _now,
      );
      expect(data.items.single.title, 'Ivabradine');
      expect(data.items.single.kind, PlanItemKind.medication);
      expect(data.remainingCount, 1);
      expect(data.overdueCount, 0);
      expect(data.summaryText, '1 item remaining');
    });

    test('reminder blob rows tolerate string-encoded ints', () {
      final rem = SummaryReminder.fromBlobRow({
        'id': '42',
        'title': 'Salt pills',
        'fixedHour': '8',
        'fixedMinute': '30',
        'isEnabled': true,
      }, fallbackId: -1);
      expect(rem?.id, 42);
      expect(rem?.fixedHour, 8);
      expect(rem?.fixedMinute, 30);
    });
  });

  group('overdue rules — summary count vs per-row badge (native has both)',
      () {
    test('reminder badge rule survives on a stored item (minute '
        'precision); the plan itself never counts a reminder '
        '(Reminders train)', () {
      // The per-row badge rule lives on TodayPlanItem so a stored
      // plan blob's parsed reminder item still answers isOverdue
      // exactly as native did — 09:30 has not passed at 09:15;
      // at 09:31 the badge fires (minute precision).
      const item = TodayPlanItem(
        kind: PlanItemKind.reminder,
        id: 'rem_1',
        title: 'A',
        timeDisplay: '09:30',
        isCompleted: false,
        reminderId: 1,
        reminderHour: 9,
        reminderMinute: 30,
      );
      expect(item.isOverdue(DateTime(2026, 10, 13, 9, 15)), isFalse);
      expect(item.isOverdue(DateTime(2026, 10, 13, 9, 31)), isTrue);
      // But buildTodayPlan produces no reminder item and no
      // overdue count from the same input, at either time.
      for (final at in [
        DateTime(2026, 10, 13, 9, 15),
        DateTime(2026, 10, 13, 9, 31),
      ]) {
        final data = buildTodayPlan(
          medications: const [],
          reminders: const [
            SummaryReminder(
                id: 1,
                title: 'A',
                fixedHour: 9,
                fixedMinute: 30,
                isEnabled: true),
          ],
          habits: const [],
          localState: const TodayPlanLocalState(),
          entries: const [],
          medicationCategoryId: null,
          now: at,
        );
        expect(data.items, isEmpty);
        expect(data.overdueCount, 0);
      }
    });

    test('med Daily badge fires at 18:00; summary count never counts '
        'a Daily slot', () {
      TodayPlanData at(DateTime now) => buildTodayPlan(
            medications: const [
              SummaryMedication(key: 'k', name: 'M', dose: '1'),
            ],
            reminders: const [],
            habits: const [],
            localState: const TodayPlanLocalState(),
            entries: const [],
            medicationCategoryId: null,
            now: now,
          );
      final evening = DateTime(2026, 10, 13, 18, 0);
      expect(at(evening).items.single.isOverdue(evening), isTrue);
      expect(at(evening).overdueCount, 0);
      final before = DateTime(2026, 10, 13, 17, 59);
      expect(at(before).items.single.isOverdue(before), isFalse);
    });

    test('habit badge fires after target_time; "Anytime" never; '
        'summary count never counts habits', () {
      final now = DateTime(2026, 10, 13, 9, 0);
      final data = buildTodayPlan(
        medications: const [],
        reminders: const [],
        habits: [
          habit('h1', 'Timed', target: '08:30'),
          habit('h2', 'Any', target: 'Anytime'),
        ],
        localState: const TodayPlanLocalState(),
        entries: const [],
        medicationCategoryId: null,
        now: now,
      );
      final timed = data.items.firstWhere((i) => i.title == 'Timed');
      final any = data.items.firstWhere((i) => i.title == 'Any');
      expect(timed.isOverdue(now), isTrue);
      expect(any.isOverdue(now), isFalse);
      expect(data.overdueCount, 0);
    });

    test('a skipped item is never overdue — and no longer renders '
        'at all (R41)', () {
      final now = DateTime(2026, 10, 13, 21, 0);
      final data = buildTodayPlan(
        medications: const [
          SummaryMedication(key: 'k', name: 'M', dose: '1'),
        ],
        reminders: const [],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: [
          entry('3', '8', '[Corrected to Skipped] Took M 1',
              DateTime(2026, 10, 13, 8, 0)),
        ],
        medicationCategoryId: '8',
        now: now,
      );
      expect(data.items, isEmpty);
      expect(data.overdueCount, 0);
    });
  });

  group('buildTrendComparisons — HealthComparisonRepository port', () {
    Map<String, int> sleepMap(Map<String, int> extra) => {
          _today: 420,
          daysAgo(1): 400,
          daysAgo(2): 410,
          daysAgo(3): 390,
          daysAgo(4): 405,
          ...extra,
        };

    test('sleep: longer than average produces native text + periods', () {
      final items = buildTrendComparisons(
        sleepMinutesByDate: sleepMap({}),
        restingHrByDate: const {},
        symptomLogCount: 0,
        todayStr: _today,
      );
      expect(items, hasLength(1));
      final sleep = items.single;
      expect(sleep.metricName, 'Sleep Duration');
      // avg prev = 401.25 → diff = 18 (truncated) → longer.
      expect(sleep.differenceText,
          'Sleep was 18 minutes longer than your seven-day average.');
      expect(sleep.currentPeriod, '7h0m today');
      expect(sleep.comparisonPeriod, '7-day avg (6h41m)');
      expect(sleep.dataSource, 'Health Connect');
    });

    test('sleep: diff boundaries −16 shorter / −15 close / +15 close', () {
      List<TrendComparison> withToday(int todayMins) =>
          buildTrendComparisons(
            sleepMinutesByDate: {
              _today: todayMins,
              daysAgo(1): 400,
              daysAgo(2): 400,
              daysAgo(3): 400,
            },
            restingHrByDate: const {},
            symptomLogCount: 0,
            todayStr: _today,
          );
      expect(withToday(384).single.differenceText,
          'Sleep was 16 minutes shorter than your seven-day average.');
      expect(withToday(385).single.differenceText,
          'Sleep was Close to your seven-day average.');
      expect(withToday(415).single.differenceText,
          'Sleep was Close to your seven-day average.');
      expect(withToday(416).single.differenceText,
          'Sleep was 16 minutes longer than your seven-day average.');
    });

    test('sleep: fewer than 3 previous days → no item; missing today '
        '→ no item; zero days never count as data', () {
      final twoPrev = buildTrendComparisons(
        sleepMinutesByDate: {_today: 400, daysAgo(1): 400, daysAgo(2): 400},
        restingHrByDate: const {},
        symptomLogCount: 0,
        todayStr: _today,
      );
      expect(twoPrev, isEmpty);
      final zeroToday = buildTrendComparisons(
        sleepMinutesByDate: {
          _today: 0, // failed read — excluded by the loader AND here
          daysAgo(1): 400,
          daysAgo(2): 400,
          daysAgo(3): 400,
        },
        restingHrByDate: const {},
        symptomLogCount: 0,
        todayStr: _today,
      );
      expect(zeroToday, isEmpty);
      final zeroPrev = buildTrendComparisons(
        sleepMinutesByDate: {
          _today: 400,
          daysAgo(1): 0,
          daysAgo(2): 0,
          daysAgo(3): 400,
          daysAgo(4): 400,
        },
        restingHrByDate: const {},
        symptomLogCount: 0,
        todayStr: _today,
      );
      expect(zeroPrev, isEmpty); // only 2 usable previous days
    });

    test('resting HR: higher / lower / close with truncated average', () {
      List<TrendComparison> withRhr(int todayBpm, List<int> prev) =>
          buildTrendComparisons(
            sleepMinutesByDate: const {},
            restingHrByDate: {
              _today: todayBpm,
              for (var i = 0; i < prev.length; i++) daysAgo(i + 1): prev[i],
            },
            symptomLogCount: 0,
            todayStr: _today,
          );
      // prev avg = 58.75 → truncated 58.
      expect(withRhr(64, [58, 59, 58, 60]).single.differenceText,
          'Resting heart rate is 6 bpm higher than your seven-day average.');
      expect(withRhr(52, [58, 59, 58, 60]).single.differenceText,
          'Resting heart rate is 6 bpm lower than your seven-day average.');
      expect(withRhr(63, [58, 59, 58, 60]).single.differenceText,
          'Resting heart rate is close to your recent average.');
      expect(withRhr(64, [58, 59, 58, 60]).single.currentPeriod,
          '64 bpm today');
      expect(withRhr(64, [58, 59, 58, 60]).single.comparisonPeriod,
          '7-day avg (58 bpm)');
    });

    test('symptom item: text + pluralization; zero → absent', () {
      final one = buildTrendComparisons(
        sleepMinutesByDate: const {},
        restingHrByDate: const {},
        symptomLogCount: 1,
        todayStr: _today,
      );
      expect(one.single.metricName, 'Symptom Logs');
      expect(one.single.differenceText,
          'Symptoms were logged 1 time this week.');
      expect(one.single.currentPeriod, '1 logged in past 7 days');
      expect(one.single.dataSource, 'Personal Log Entries');
      final three = buildTrendComparisons(
        sleepMinutesByDate: const {},
        restingHrByDate: const {},
        symptomLogCount: 3,
        todayStr: _today,
      );
      expect(three.single.differenceText,
          'Symptoms were logged 3 times this week.');
      expect(
          buildTrendComparisons(
            sleepMinutesByDate: const {},
            restingHrByDate: const {},
            symptomLogCount: 0,
            todayStr: _today,
          ),
          isEmpty);
    });

    test('order is Sleep, Resting HR, Symptoms (native order)', () {
      final items = buildTrendComparisons(
        sleepMinutesByDate: sleepMap({}),
        restingHrByDate: {
          _today: 62,
          daysAgo(1): 58,
          daysAgo(2): 59,
          daysAgo(3): 58,
          daysAgo(4): 60,
        },
        symptomLogCount: 2,
        todayStr: _today,
      );
      expect(items.map((i) => i.metricName).toList(),
          ['Sleep Duration', 'Resting Heart Rate', 'Symptom Logs']);
    });
  });

  group('countSymptomLogs — window + matching (native port)', () {
    test('category match, legacy fallback, and window edges', () {
      final now = DateTime(2026, 10, 13, 12, 0);
      final windowStart = DateTime(2026, 10, 6); // today − 7d midnight
      final entries = [
        entry('1', '1', 'Migraine', now), // category match
        entry('2', '0', 'bad Headache today', now), // legacy fallback
        entry('3', '0', 'Lunch', now), // categoryId 0, no keyword → no
        entry('4', '2', 'Headache', now), // keyword, wrong category → no
        entry('5', '1', 'At window start', windowStart), // inclusive → yes
        entry('6', '1', 'Before window',
            windowStart.subtract(const Duration(milliseconds: 1))),
        entry('7', '1', 'Future', now.add(const Duration(hours: 1))),
      ];
      expect(
        countSymptomLogs(
            entries: entries, symptomsCategoryId: '1', now: now),
        3,
      );
    });
  });

  group('TodayPlanStore — date + account binding', () {
    test('reminder completion + med action round-trip', () async {
      final mem = MemoryStore();
      final store = planStoreWith(mem);
      await store.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);
      await store.setMedAction(
          email: 'a@x.com',
          todayStr: _today,
          medKey: 'k',
          slot: 'Daily',
          status: DoseStatus.taken);
      final loaded = await store.load(email: 'a@x.com', todayStr: _today);
      expect(loaded.completedReminderIds, {7});
      expect(loaded.medActions['k|Daily'], DoseStatus.taken);
    });

    test('another day → empty (yesterday never bleeds into today)',
        () async {
      final mem = MemoryStore();
      final store = planStoreWith(mem);
      await store.setReminderCompleted(
          email: 'a@x.com',
          todayStr: daysAgo(1),
          reminderId: 7,
          completed: true);
      final loaded = await store.load(email: 'a@x.com', todayStr: _today);
      expect(loaded.completedReminderIds, isEmpty);
    });

    test('another account → empty and the blob is wiped', () async {
      final mem = MemoryStore();
      final store = planStoreWith(mem);
      await store.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);
      final loaded = await store.load(email: 'b@x.com', todayStr: _today);
      expect(loaded.completedReminderIds, isEmpty);
      expect(mem.map.containsKey(TodayPlanStore.storageKey), isFalse);
    });
  });

  group('TodaySummaryCache — account + date binding', () {
    TodayPlanData samplePlan() => buildTodayPlan(
          medications: const [
            SummaryMedication(key: 'k', name: 'M', dose: '1'),
          ],
          reminders: const [],
          habits: const [],
          localState: const TodayPlanLocalState(),
          entries: const [],
          medicationCategoryId: null,
          now: _now,
        );

    test('save → load round-trips plan + trends', () async {
      final mem = MemoryStore();
      final cache = cacheWith(mem);
      final trends = buildTrendComparisons(
        sleepMinutesByDate: const {},
        restingHrByDate: const {},
        symptomLogCount: 2,
        todayStr: _today,
      );
      await cache.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: samplePlan(),
          trends: trends);
      final loaded = await cache.load(email: 'a@x.com', todayStr: _today);
      expect(loaded?.plan.summaryText, '1 item remaining');
      expect(loaded?.trends.single.metricName, 'Symptom Logs');
    });

    test('different account never sees the cached summary', () async {
      final mem = MemoryStore();
      final cache = cacheWith(mem);
      await cache.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: samplePlan(),
          trends: const []);
      expect(await cache.load(email: 'b@x.com', todayStr: _today), isNull);
      expect(mem.map.containsKey(TodaySummaryCache.storageKey), isFalse);
    });

    test('different day → null (no stale yesterday)', () async {
      final mem = MemoryStore();
      final cache = cacheWith(mem);
      await cache.save(
          email: 'a@x.com',
          todayStr: daysAgo(1),
          plan: samplePlan(),
          trends: const []);
      expect(await cache.load(email: 'a@x.com', todayStr: _today), isNull);
    });
  });

  group('TodaySummaryLoader — real-shaped server payloads', () {
    /// A sync pull exactly as the server sends it: int8 fields as
    /// strings inside `entries`, blobs as JSON strings in `profile`.
    Map<String, dynamic> pullBody({List<dynamic>? entries}) {
      final meds = jsonEncode([
        {
          'id': 'med-uuid-1',
          'name': 'Ivabradine',
          'dose': '7.5 mg',
          'frequency': 'Daily',
          'startDate': '2026-01-01',
          'endDate': 'Present',
          'isPresent': true,
          'isDeleted': false,
          'updatedAt': '1760000000000',
        },
      ]);
      final reminders = jsonEncode([
        {
          'id': 5,
          'title': 'Salt pills',
          'type': 'FIXED',
          'fixedHour': 23,
          'fixedMinute': 45,
          'intervalHours': 2,
          'intervalMinutes': 0,
          'startHour': 8,
          'startMinute': 0,
          'endHour': 21,
          'endMinute': 0,
          'isEnabled': true,
          'daysOfWeekConfig': '',
        },
      ]);
      return {
        'entries': entries ??
            [
              {
                'id': '900',
                'categoryId': '1',
                'body': 'Migraine',
                'chips': '[]',
                'manualText': '',
                'timestamp': '$_pastMs',
                'updatedAt': '$_pastMs',
              },
            ],
        'categories': [
          {
            'id': 1,
            'name': 'Symptoms',
            'icon': 'Favorite',
            'colorHex': '#FF6B6B',
            'isDefault': true,
            'sortOrder': 0,
          },
          {
            'id': 4,
            'name': 'Goals & Habits',
            'icon': 'EmojiEvents',
            'colorHex': '#4D96FF',
            'isDefault': true,
            'sortOrder': 4,
          },
          {
            'id': 8,
            'name': 'Medication',
            'icon': 'Medication',
            'colorHex': '#4ECDC4',
            'isDefault': true,
            'sortOrder': 3,
          },
        ],
        'profile': {'medications': meds, 'reminders': reminders},
        'isUnlimited': true,
        'isAdmin': false,
      };
    }

    TodaySummaryLoader loaderFor(
      http.Client client, {
      HealthConnectService? hc,
      MemoryStore? planMem,
      MemoryStore? cacheMem,
      String email = 'a@x.com',
    }) {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = email;
      return TodaySummaryLoader(
        backend: TabsBackend(client: client, sessionStore: session),
        hc: hc ?? FakeSummaryHc(),
        planStore: planStoreWith(planMem ?? MemoryStore()),
        cache: cacheWith(cacheMem ?? MemoryStore()),
        sessionStore: session,
      );
    }

    MockClient healthyClient({List<String>? habitLogs}) {
      return MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(jsonEncode(pullBody()), 200);
        }
        if (request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Stretch',
                  'target_time': '07:15',
                  'created_at': '2026-01-01',
                  'logs': habitLogs ?? [_today],
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
    }

    test('load: plan + subtitle + trends from one real-shaped pull',
        () async {
      final hc = FakeSummaryHc(sleepByDate: {
        _today: 420,
        daysAgo(1): 400,
        daysAgo(2): 410,
        daysAgo(3): 390,
        daysAgo(4): 405,
      });
      final loader = loaderFor(healthyClient(), hc: hc);
      final data = await loader.load(now: _now);
      expect(data.pullSucceeded, isTrue);
      // Stretch is checked in according to the habits pull. Only the
      // medication is open; the reminder is outside the plan.
      expect(data.plan.summaryText, '1 item remaining');
      expect(data.plan.plannedCount, 2);
      expect(data.plan.items.map((i) => i.title), ['Ivabradine']);
      // Trends: sleep comparison + 1 symptom log (string-ts entry).
      expect(data.trends.map((t) => t.metricName).toList(),
          ['Sleep Duration', 'Symptom Logs']);
    });

    test('load: pull failure falls back to the account cache', () async {
      final cacheMem = MemoryStore();
      final cache = cacheWith(cacheMem);
      final plan = buildTodayPlan(
        medications: const [
          SummaryMedication(key: 'k', name: 'CachedMed', dose: '1'),
        ],
        reminders: const [],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: const [],
        medicationCategoryId: null,
        now: _now,
      );
      await cache.save(
          email: 'a@x.com', todayStr: _today, plan: plan, trends: const []);
      final failing = MockClient(
          (_) async => http.Response('{"error":"down"}', 500));
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      final loader = TodaySummaryLoader(
        backend: TabsBackend(client: failing, sessionStore: session),
        hc: FakeSummaryHc(),
        planStore: planStoreWith(MemoryStore()),
        cache: cache,
        sessionStore: session,
      );
      final data = await loader.load(now: _now);
      expect(data.fromCache, isTrue);
      expect(data.plan.summaryText, '1 item remaining');
      expect(data.plan.items.single.title, 'CachedMed');
    });

    test('load: pull failure with no cache → honest empty, no throw',
        () async {
      final failing = MockClient((_) async => throw http.ClientException('offline'));
      final loader = loaderFor(failing);
      final data = await loader.load(now: _now);
      expect(data.plan.summaryText, 'No plans recorded today');
      expect(data.trends, isEmpty);
    });

    test('habit toggle posts the native LogHabitRequest shape AND '
        'exactly one completion entry (R41)', () async {
      Map<String, dynamic>? posted;
      final postedEntries = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        if (request.url.path == '/api/habits/log') {
          posted = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/sync/pull') {
          return http.Response(jsonEncode(pullBody()), 200);
        }
        if (request.url.path == '/api/sync/entries') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final e in (body['entries'] as List)) {
            postedEntries.add(e as Map<String, dynamic>);
          }
          return http.Response('{"success":true}', 200);
        }
        return http.Response('{}', 404);
      });
      final loader = loaderFor(client);
      final item = TodayPlanItem(
        kind: PlanItemKind.habit,
        id: 'habit_h1',
        title: 'Stretch',
        timeDisplay: 'Anytime',
        isCompleted: false,
        habitId: 'h1',
      );
      final ok = await loader.setHabitCompleted(item, true, now: _now);
      expect(ok, isTrue);
      // The habit-side write is byte-identical to R35/native.
      expect(posted, {
        'habit_id': 'h1',
        'completed_date': _today,
        'is_completed': true,
      });
      // Plus exactly one real log entry, in the Goals & Habits
      // category, under a fresh v4 UUID (GAP-18; was max
      // existing (900) + 1 = 901).
      expect(postedEntries, hasLength(1));
      expect(postedEntries.single['body'], 'Completed habit: Stretch');
      expect(postedEntries.single['categoryId'], 4);
      expect(isUuidV4(postedEntries.single['id'] as String), isTrue);
    });

    test('med Take posts the native "Took …" entry and the next load '
        'shows Taken', () async {
      final postedEntries = <Map<String, dynamic>>[];
      var pullCount = 0;
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          pullCount++;
          // After the take, the server holds the new entry too.
          final extra = postedEntries
              .map((e) => {
                    'id': '${e['id']}',
                    'categoryId': '${e['categoryId']}',
                    'body': e['body'],
                    'chips': e['chips'],
                    'manualText': e['manualText'],
                    'timestamp': '${e['timestamp']}',
                    'updatedAt': '${e['timestamp']}',
                  })
              .toList();
          return http.Response(jsonEncode(pullBody(entries: extra)), 200);
        }
        if (request.url.path == '/api/sync/entries') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final e in (body['entries'] as List)) {
            postedEntries.add(e as Map<String, dynamic>);
          }
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/habits') {
          return http.Response('{"habits":[]}', 200);
        }
        return http.Response('{}', 404);
      });
      final planMem = MemoryStore();
      final loader = loaderFor(client, planMem: planMem);
      final before = await loader.load(now: _now);
      final medItem =
          before.plan.items.firstWhere((i) => i.title == 'Ivabradine');
      expect(medItem.status, DoseStatus.pending);
      await loader.setMedicationAction(medItem, DoseStatus.taken,
          now: _now);
      expect(postedEntries, hasLength(1));
      expect(postedEntries.single['body'], 'Took Ivabradine 7.5 mg');
      expect(postedEntries.single['categoryId'], 8);
      expect(pullCount, greaterThan(0));
      // R41: with the "Took …" entry standing, the dose is absent
      // from the rendered plan (no Taken row anywhere).
      final after = await loader.load(now: _now);
      expect(after.plan.items.map((i) => i.title),
          isNot(contains('Ivabradine')));
      // The med is the whole plan: the fixture's reminder counts
      // toward nothing since the Reminders train (was 2).
      expect(after.plan.plannedCount, 1);
    });

    test('med Skip after a Take posts the "[Corrected to Skipped]" '
        'rewrite of the same entry', () async {
      final posted = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode(pullBody(entries: [
              {
                'id': '55',
                'categoryId': '8',
                'body': 'Took Ivabradine 7.5 mg',
                'chips': '[]',
                'manualText': '',
                'timestamp': '$_pastMs',
                'updatedAt': '$_pastMs',
              },
            ])),
            200,
          );
        }
        if (request.url.path == '/api/sync/entries') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final e in (body['entries'] as List)) {
            posted.add(e as Map<String, dynamic>);
          }
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/habits') {
          return http.Response('{"habits":[]}', 200);
        }
        return http.Response('{}', 404);
      });
      final loader = loaderFor(client);
      // R41: the standing "Took …" entry already excludes the dose
      // from the rendered plan, so the item is built directly (the
      // shape buildTodayPlan produced while it was open).
      const medItem = TodayPlanItem(
        kind: PlanItemKind.medication,
        id: 'med_med-uuid-1_Daily',
        title: 'Ivabradine',
        timeDisplay: 'Daily',
        isCompleted: true,
        status: DoseStatus.taken,
        dose: '7.5 mg',
        medKey: 'med-uuid-1',
        slot: 'Daily',
      );
      await loader.setMedicationAction(medItem, DoseStatus.skipped,
          now: _now);
      expect(posted, hasLength(1));
      expect(posted.single['id'], 55);
      expect(posted.single['body'],
          '[Corrected to Skipped] Took Ivabradine 7.5 mg');
      // The mock pull still serves the uncorrected body (it does
      // not apply posts), so assert the end state at the plan
      // level: the corrected entry resolves the dose out of the
      // plan.
      final plan = buildTodayPlan(
        medications: const [
          SummaryMedication(
              key: 'med-uuid-1', name: 'Ivabradine', dose: '7.5 mg'),
        ],
        reminders: const [],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: [
          entry('55', '8', '[Corrected to Skipped] Took Ivabradine 7.5 mg',
              _now),
        ],
        medicationCategoryId: '8',
        now: _now,
      );
      expect(plan.items, isEmpty);
      expect(plan.plannedCount, 1);
    });

    // ── Round 41 verification matrix: one row per check-off type.
    // Each type: exactly one log entry on check-off → item absent
    // while the entry stands → entry deleted → item returns.

    /// A stateful fake server: posts to /api/sync/entries land in
    /// the entry list the pull serves; deleting = removing from
    /// that list (what a History delete does server-side).
    ({
      MockClient client,
      List<Map<String, dynamic>> serverEntries,
      Set<String> habitLogs,
    }) matrixServer() {
      final serverEntries = <Map<String, dynamic>>[];
      final habitLogs = <String>{};
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          final extra = serverEntries
              .map((e) => {
                    'id': '${e['id']}',
                    'categoryId': '${e['categoryId']}',
                    'body': e['body'],
                    'chips': e['chips'],
                    'manualText': e['manualText'],
                    'timestamp': '${e['timestamp']}',
                    'updatedAt': '${e['timestamp']}',
                  })
              .toList();
          return http.Response(jsonEncode(pullBody(entries: extra)), 200);
        }
        if (request.url.path == '/api/sync/entries') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final e in (body['entries'] as List)) {
            final row = e as Map<String, dynamic>;
            serverEntries
                .removeWhere((s) => s['id'] == row['id']);
            serverEntries.add(row);
          }
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Stretch',
                  'target_time': '07:15',
                  'created_at': '2026-01-01',
                  'logs': habitLogs.toList(),
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits/log') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final date = body['completed_date'] as String;
          if (body['is_completed'] == true) {
            habitLogs.add(date);
          } else {
            habitLogs.remove(date);
          }
          return http.Response('{"success":true}', 200);
        }
        return http.Response('{}', 404);
      });
      return (client: client, serverEntries: serverEntries, habitLogs: habitLogs);
    }

    test('Reminders train — the profile reminder never enters '
        'the plan, and a standing Round 41 reminder entry is '
        'inert (no check-off path exists anymore)', () async {
      final server = matrixServer();
      final loader = loaderFor(server.client);
      final before = await loader.load(now: _now);
      // The pull's profile carries the enabled Salt pills
      // reminder; the plan is the med + the habit only.
      expect(before.plan.items.map((i) => i.title),
          isNot(contains('Salt pills')));
      expect(before.plan.plannedCount, 2);
      expect(before.plan.remainingCount, 2);
      // A historical "Completed reminder:" entry standing in the
      // log changes nothing — it proves nothing, restores
      // nothing, counts toward nothing.
      server.serverEntries.add({
        'id': '77',
        'categoryId': 4,
        'body': 'Completed reminder: Salt pills',
        'chips': '[]',
        'manualText': '',
        'timestamp': _pastMs,
      });
      loader.backend.invalidateSyncPull();
      final during = await loader.load(now: _now);
      expect(during.plan.items.map((i) => i.title),
          isNot(contains('Salt pills')));
      expect(during.plan.plannedCount, 2);
      expect(during.plan.remainingCount, 2);
    });

    test('habit check-off mirrors to History and the row follows the server log',
        () async {
      final server = matrixServer();
      final loader = loaderFor(server.client);
      final before = await loader.load(now: _now);
      final hab = before.plan.items
          .firstWhere((i) => i.title == 'Stretch');
      final ok = await loader.setHabitCompleted(hab, true, now: _now);
      expect(ok, isTrue);
      expect(server.serverEntries, hasLength(1));
      expect(server.serverEntries.single['body'],
          'Completed habit: Stretch');
      expect(server.serverEntries.single['categoryId'], 4);
      final during = await loader.load(now: _now);
      expect(during.plan.items.map((i) => i.title),
          isNot(contains('Stretch')));
      server.serverEntries.clear();
      loader.backend.invalidateSyncPull();
      final withoutEntry = await loader.load(now: _now);
      expect(withoutEntry.plan.items.map((i) => i.title), isNot(contains('Stretch')));
      server.habitLogs.clear();
      loader.backend.invalidateHabits();
      final after = await loader.load(now: _now);
      expect(after.plan.items.map((i) => i.title), contains('Stretch'));
    });

    test('R41 matrix — med Take: one entry, absent while it '
        'stands, back when deleted', () async {
      final server = matrixServer();
      final loader = loaderFor(server.client);
      final before = await loader.load(now: _now);
      final med = before.plan.items
          .firstWhere((i) => i.title == 'Ivabradine');
      await loader.setMedicationAction(med, DoseStatus.taken, now: _now);
      expect(server.serverEntries, hasLength(1));
      expect(server.serverEntries.single['body'],
          'Took Ivabradine 7.5 mg');
      final during = await loader.load(now: _now);
      expect(during.plan.items.map((i) => i.title),
          isNot(contains('Ivabradine')));
      server.serverEntries.clear();
      loader.backend.invalidateSyncPull();
      final after = await loader.load(now: _now);
      final restored = after.plan.items
          .firstWhere((i) => i.title == 'Ivabradine');
      expect(restored.status, DoseStatus.pending);
    });

    test('R41 matrix — med Skip from pending: exactly one entry, '
        'in the corrected shape; absent while it stands, back when '
        'deleted', () async {
      final server = matrixServer();
      final loader = loaderFor(server.client);
      final before = await loader.load(now: _now);
      final med = before.plan.items
          .firstWhere((i) => i.title == 'Ivabradine');
      expect(med.status, DoseStatus.pending);
      await loader.setMedicationAction(med, DoseStatus.skipped,
          now: _now);
      expect(server.serverEntries, hasLength(1));
      expect(server.serverEntries.single['body'],
          '[Corrected to Skipped] Took Ivabradine 7.5 mg');
      expect(server.serverEntries.single['categoryId'], 8);
      final during = await loader.load(now: _now);
      expect(during.plan.items.map((i) => i.title),
          isNot(contains('Ivabradine')));
      server.serverEntries.clear();
      loader.backend.invalidateSyncPull();
      final after = await loader.load(now: _now);
      final restored = after.plan.items
          .firstWhere((i) => i.title == 'Ivabradine');
      expect(restored.status, DoseStatus.pending);
    });

    // (The R41 reminder check-off failure test is gone with the
    // reminder completion path itself — Reminders train, Dec 1,
    // 2026. The habit twin below pins the same no-phantom rule
    // for the surviving toggle kind.)

    test('Dec 19 — habit check-off whose entry post FAILS still '
        'reports true: the habit-side log landed, so the row must '
        'not be restored', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/habits/log') {
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/sync/pull') {
          return http.Response(jsonEncode(pullBody()), 200);
        }
        if (request.url.path == '/api/sync/entries') {
          return http.Response('{"error":"down"}', 500);
        }
        return http.Response('{}', 404);
      });
      final loader = loaderFor(client);
      const item = TodayPlanItem(
        kind: PlanItemKind.habit,
        id: 'habit_h1',
        title: 'Stretch',
        timeDisplay: 'Anytime',
        isCompleted: false,
        habitId: 'h1',
      );
      final ok = await loader.setHabitCompleted(item, true, now: _now);
      expect(ok, isTrue);
    });

    test('habit check-off whose LOG write fails still reports false',
        () async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/habits/log') {
          return http.Response('{"error":"down"}', 500);
        }
        if (request.url.path == '/api/sync/pull') {
          return http.Response(jsonEncode(pullBody()), 200);
        }
        return http.Response('{}', 404);
      });
      final loader = loaderFor(client);
      const item = TodayPlanItem(
        kind: PlanItemKind.habit,
        id: 'habit_h1',
        title: 'Stretch',
        timeDisplay: 'Anytime',
        isCompleted: false,
        habitId: 'h1',
      );
      expect(await loader.setHabitCompleted(item, true, now: _now), isFalse);
    });
  });

  group('TodaySummaryCard (widget)', () {
    TabsBackend backendFor(http.Client client, FakeSessionStore session) =>
        TabsBackend(client: client, sessionStore: session);

    Future<void> pumpCard(
      WidgetTester tester, {
      required http.Client client,
      HealthConnectService? hc,
      MemoryStore? planMem,
      MemoryStore? cacheMem,
      String email = 'a@x.com',
    }) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = email;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TodaySummaryCard(
                backend: backendFor(client, session),
                healthConnectService: hc ?? FakeSummaryHc(),
                planStore: planStoreWith(planMem ?? MemoryStore()),
                summaryCache: cacheWith(cacheMem ?? MemoryStore()),
                sessionStore: session,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    MockClient dataClient({bool habitDone = true}) {
      final meds = jsonEncode([
        {
          'id': 'med-uuid-1',
          'name': 'Ivabradine',
          'dose': '7.5 mg',
          'frequency': 'Daily',
          'startDate': '2026-01-01',
          'endDate': 'Present',
          'isPresent': true,
          'isDeleted': false,
          'updatedAt': '1760000000000',
        },
      ]);
      final reminders = jsonEncode([
        {
          'id': 5,
          'title': 'Salt pills',
          'type': 'FIXED',
          'fixedHour': 23,
          'fixedMinute': 45,
          'isEnabled': true,
          'daysOfWeekConfig': '',
        },
      ]);
      return MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': <dynamic>[],
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {'medications': meds, 'reminders': reminders},
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Stretch',
                  'target_time': '07:15',
                  'logs': habitDone ? [_today] : <String>[],
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
    }

    testWidgets('collapsed by default with real data; subtitle counts '
        'remaining; the sheet opens/closes repeatedly (home redesign: '
        'no in-place expansion, no chevron)', (tester) async {
      await pumpCard(tester, client: dataClient());
      expect(find.text('Today Summary'), findsOneWidget);
      // Stretch already has a server log for today.
      expect(find.text('1 item remaining'), findsOneWidget);
      expect(find.text("Today's Plan"), findsNothing);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsNothing);

      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Today Summary'));
        await tester.pumpAndSettle();
        expect(find.text("Today's Plan"), findsOneWidget);
        expect(find.text('Ivabradine'), findsOneWidget);
        expect(find.text('Salt pills'), findsNothing);
        expect(find.text('Stretch'), findsNothing);
        // Full-screen Daily Summary (Dec 19, 2026): close via Back.
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text("Today's Plan"), findsNothing);
      }
    });

    testWidgets('offline with a primed cache shows last-known values, '
        'not an error or a blank section', (tester) async {
      final cacheMem = MemoryStore();
      final cache = cacheWith(cacheMem);
      final plan = buildTodayPlan(
        medications: const [
          SummaryMedication(key: 'k', name: 'CachedMed', dose: '1'),
        ],
        reminders: const [],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: const [],
        medicationCategoryId: null,
        now: _now,
      );
      await cache.save(
          email: 'a@x.com', todayStr: _today, plan: plan, trends: const []);
      final failing =
          MockClient((_) async => http.Response('{"error":"x"}', 500));
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TodaySummaryCard(
              backend: backendFor(failing, session),
              healthConnectService: FakeSummaryHc(),
              planStore: planStoreWith(MemoryStore()),
              summaryCache: cache,
              sessionStore: session,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 item remaining'), findsOneWidget);
      await tester.tap(find.text('Today Summary'));
      await tester.pumpAndSettle();
      expect(find.text('CachedMed'), findsOneWidget);
    });

    testWidgets('a different account never sees the previous '
        'account\'s cached summary', (tester) async {
      final cacheMem = MemoryStore();
      final cache = cacheWith(cacheMem);
      final plan = buildTodayPlan(
        medications: const [
          SummaryMedication(key: 'k', name: 'OtherAccountMed', dose: '1'),
        ],
        reminders: const [],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: const [],
        medicationCategoryId: null,
        now: _now,
      );
      await cache.save(
          email: 'a@x.com', todayStr: _today, plan: plan, trends: const []);
      final failing =
          MockClient((_) async => http.Response('{"error":"x"}', 500));
      // pumpCard builds its own cache instance over the same store,
      // so the disk blob primed above is what the card can read —
      // owned by a@x.com, while the session is b@x.com.
      await pumpCard(tester,
          client: failing, cacheMem: cacheMem, email: 'b@x.com');
      expect(find.text('OtherAccountMed'), findsNothing);
      expect(find.text('1 item remaining'), findsNothing);
    });

    testWidgets('HC disconnected: symptom trend still renders, '
        'biometric trends honestly absent', (tester) async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': [
                {
                  'id': '1',
                  'categoryId': '1',
                  'body': 'Migraine',
                  'chips': '[]',
                  'manualText': '',
                  'timestamp': '$_pastMs',
                  'updatedAt': '$_pastMs',
                },
              ],
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {'medications': '[]', 'reminders': '[]'},
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response('{"habits":[]}', 200);
        }
        return http.Response('{}', 404);
      });
      await pumpCard(tester, client: client, hc: FakeSummaryHc());
      await tester.tap(find.text('Today Summary'));
      await tester.pumpAndSettle();
      expect(find.text('Symptom Logs'), findsOneWidget);
      expect(find.text('Symptoms were logged 1 time this week.'),
          findsOneWidget);
      expect(find.text('Sleep Duration'), findsNothing);
      expect(find.text('Not enough data yet'), findsNothing);
    });

    testWidgets('habit toggle tap posts the log and the row slides '
        'away (founder check-off rule supersedes the R35 '
        'completed-row display)', (tester) async {
      var habitLogged = false;
      final serverEntries = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        if (request.url.path == '/api/habits/log') {
          habitLogged = true;
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/sync/entries') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final e in (body['entries'] as List)) {
            serverEntries.add(e as Map<String, dynamic>);
          }
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': serverEntries
                  .map((e) => {
                        'id': '${e['id']}',
                        'categoryId': '${e['categoryId']}',
                        'body': e['body'],
                        'chips': e['chips'],
                        'manualText': e['manualText'],
                        'timestamp': '${e['timestamp']}',
                        'updatedAt': '${e['timestamp']}',
                      })
                  .toList(),
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 4, 'name': 'Goals & Habits'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {'medications': '[]', 'reminders': '[]'},
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Stretch',
                  'target_time': 'Anytime',
                  'logs': habitLogged ? [_today] : <String>[],
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      await pumpCard(tester, client: client);
      await tester.tap(find.text('Today Summary'));
      await tester.pumpAndSettle();
      expect(find.text('Stretch'), findsOneWidget);
      await tester.ensureVisible(find.text('Stretch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.radio_button_unchecked));
      await bridgeRealAsync(tester);
      await tester.pumpAndSettle();
      expect(habitLogged, isTrue);
      // R41: the check-off also left exactly one real log entry.
      expect(serverEntries, hasLength(1));
      expect(serverEntries.single['body'], 'Completed habit: Stretch');
      expect(serverEntries.single['categoryId'], 4);
      // Founder check-off rule: the checked item leaves the view
      // (slide-away). Home redesign: the sheet stays OPEN (no
      // in-place section to collapse); its plan area shows the
      // completed message, as does the card subtitle behind it.
      expect(find.text('Stretch'), findsNothing);
      expect(find.text("Today's Plan"), findsOneWidget);
      expect(find.text('Everything planned for today is complete'),
          findsWidgets);
    });

    testWidgets('freshness: a remounted card reflects a dose logged '
        'elsewhere (Quick Log path)', (tester) async {
      var tookLogged = false;
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': tookLogged
                  ? [
                      {
                        'id': '77',
                        'categoryId': '8',
                        'body': 'Took Ivabradine 7.5 mg',
                        'chips': '[]',
                        'manualText': '',
                        'timestamp': '$_pastMs',
                        'updatedAt': '$_pastMs',
                      },
                    ]
                  : <dynamic>[],
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {
                'medications': jsonEncode([
                  {
                    'id': 'med-uuid-1',
                    'name': 'Ivabradine',
                    'dose': '7.5 mg',
                    'frequency': 'Daily',
                    'startDate': '2026-01-01',
                    'endDate': 'Present',
                    'isPresent': true,
                    'isDeleted': false,
                    'updatedAt': '1760000000000',
                  },
                ]),
                'reminders': '[]',
              },
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response('{"habits":[]}', 200);
        }
        return http.Response('{}', 404);
      });
      await pumpCard(tester, client: client);
      expect(find.text('1 item remaining'), findsOneWidget);
      // Simulate the user logging the dose on another screen, then
      // returning Home (Home remounts on tab switch in MainShell).
      // pumpWidget alone would REUSE the card's State (same widget
      // type in the same slot), so unmount fully first — the tab
      // switch in MainShell replaces the whole body the same way.
      tookLogged = true;
      // The elsewhere log is simulated by flipping the fake
      // server; the real Quick Log write path invalidates the
      // shared sync-pull cache on save — mirror that invalidation
      // here so the remount reads the new body, not the TTL cache.
      TabsBackend.debugResetSharedCaches();
      await tester
          .pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      await tester.pumpAndSettle();
      await pumpCard(tester, client: client);
      expect(find.text('Everything planned for today is complete'),
          findsOneWidget);
    });

    testWidgets('R41: everything complete at load — expanding shows '
        'the completed message as the plan area content, no plan '
        'rows, and Trends still renders below it', (tester) async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': [
                {
                  'id': '11',
                  'categoryId': '8',
                  'body': 'Took Ivabradine 7.5 mg',
                  'chips': '[]',
                  'manualText': '',
                  'timestamp': '$_pastMs',
                  'updatedAt': '$_pastMs',
                },
                {
                  'id': '12',
                  'categoryId': '4',
                  'body': 'Completed reminder: Salt pills',
                  'chips': '[]',
                  'manualText': '',
                  'timestamp': '$_pastMs',
                  'updatedAt': '$_pastMs',
                },
                {
                  'id': '13',
                  'categoryId': '4',
                  'body': 'Completed habit: Stretch',
                  'chips': '[]',
                  'manualText': '',
                  'timestamp': '$_pastMs',
                  'updatedAt': '$_pastMs',
                },
                {
                  'id': '14',
                  'categoryId': '1',
                  'body': 'Migraine',
                  'chips': '[]',
                  'manualText': '',
                  'timestamp': '$_pastMs',
                  'updatedAt': '$_pastMs',
                },
              ],
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 4, 'name': 'Goals & Habits'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {
                'medications': jsonEncode([
                  {
                    'id': 'med-uuid-1',
                    'name': 'Ivabradine',
                    'dose': '7.5 mg',
                    'isPresent': true,
                    'isDeleted': false,
                  },
                ]),
                'reminders': jsonEncode([
                  {
                    'id': 5,
                    'title': 'Salt pills',
                    'type': 'FIXED',
                    'fixedHour': 23,
                    'fixedMinute': 45,
                    'isEnabled': true,
                    'daysOfWeekConfig': '',
                  },
                ]),
              },
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Stretch',
                  'target_time': '07:15',
                  'logs': [_today],
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      await pumpCard(tester, client: client);
      await tester.tap(find.text('Today Summary'));
      await tester.pumpAndSettle();
      // Full-screen Daily Summary (Dec 19, 2026): the page covers
      // the card, and its header carries the completed message once;
      // no completed item renders as a plan row — the finished items
      // appear only by name in the done strip.
      expect(find.text('Everything planned for today is complete'),
          findsOneWidget);
      expect(find.text('All done'), findsOneWidget);
      expect(find.textContaining('2 done today'), findsOneWidget);
      expect(find.text('Ivabradine'), findsNothing);
      expect(find.text('Salt pills'), findsNothing);
      expect(find.text('Stretch'), findsNothing);
      expect(find.text('No plans recorded today'), findsNothing);
      // Trends is not part of the plan — it renders normally (below
      // the fold on the full-screen page).
      await tester.dragUntilVisible(
        find.text('Symptom Logs'),
        find.byKey(const ValueKey('dailySummaryFullList')),
        const Offset(0, -200),
      );
      expect(find.text('Trends'), findsOneWidget);
      expect(find.text('Symptom Logs'), findsOneWidget);
    });

    testWidgets('R41: a day with nothing planned — expanding shows '
        'the no-plans state, NOT the completed message',
        (tester) async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': <dynamic>[],
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 4, 'name': 'Goals & Habits'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {'medications': '[]', 'reminders': '[]'},
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response('{"habits":[]}', 200);
        }
        return http.Response('{}', 404);
      });
      await pumpCard(tester, client: client);
      await tester.tap(find.text('Today Summary'));
      await tester.pumpAndSettle();
      expect(find.text('No plans recorded today'), findsWidgets);
      expect(find.text('Everything planned for today is complete'),
          findsNothing);
    });
  });

  group('Item 4 — check-off slide-away (founder)', () {
    Future<void> pumpMotionCard(
      WidgetTester tester, {
      required http.Client client,
      MemoryStore? planMem,
      bool disableAnimations = false,
    }) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      final card = TodaySummaryCard(
        backend: TabsBackend(client: client, sessionStore: session),
        healthConnectService: FakeSummaryHc(),
        planStore: planStoreWith(planMem ?? MemoryStore()),
        summaryCache: cacheWith(MemoryStore()),
        sessionStore: session,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: disableAnimations
                  ? MediaQuery(
                      data: const MediaQueryData(disableAnimations: true),
                      child: card,
                    )
                  : card,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Today Summary'));
      await tester.pumpAndSettle();
    }

    // Habit-only fixture: one habit (Stretch, optionally a
    // second, Meditate). This group originally ran on reminder
    // rows; since the Reminders train (Dec 1, 2026) reminders
    // never render, so the slide-away vehicle is the habit
    // toggle — the other _onToggleItem kind, with the same
    // optimistic slide + serialized write + reload shape.
    // Round 41: a habit check-off posts a real log entry, so
    // the fixture is a stateful fake server — posts to
    // /api/sync/entries land in the pull, exactly like
    // production, and the habit-side log endpoint answers.
    ({MockClient client, List<Map<String, dynamic>> serverEntries})
        habitFixture({bool second = false}) {
      final serverEntries = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/entries') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final e in (body['entries'] as List)) {
            serverEntries.add(e as Map<String, dynamic>);
          }
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/habits/log') {
          return http.Response('{"success":true}', 200);
        }
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': serverEntries
                  .map((e) => {
                        'id': '${e['id']}',
                        'categoryId': '${e['categoryId']}',
                        'body': e['body'],
                        'chips': e['chips'],
                        'manualText': e['manualText'],
                        'timestamp': '${e['timestamp']}',
                        'updatedAt': '${e['timestamp']}',
                      })
                  .toList(),
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 4, 'name': 'Goals & Habits'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {'medications': '[]', 'reminders': '[]'},
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response(
            jsonEncode({
              'habits': [
                {
                  'id': 'h1',
                  'title': 'Stretch',
                  'target_time': 'Anytime',
                  'created_at': '2026-01-01',
                  'logs': <String>[],
                },
                if (second)
                  {
                    'id': 'h2',
                    'title': 'Meditate',
                    'target_time': 'Anytime',
                    'created_at': '2026-01-01',
                    'logs': <String>[],
                  },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      return (client: client, serverEntries: serverEntries);
    }

    // Home redesign — the plan rows live in the summary SHEET,
    // whose own scroll view may place them below the fold of the
    // 600dp test surface; drag the sheet's scroll view until the
    // target is inside the sheet's visible band.
    Future<void> scrollSheetTo(WidgetTester tester, Finder target) async {
      for (var i = 0; i < 8; i++) {
        if (target.evaluate().isEmpty) return;
        final rect = tester.getRect(target);
        if (rect.center.dy > 150 && rect.center.dy < 560) return;
        await tester.drag(
            find.byType(SingleChildScrollView).last, const Offset(0, -180));
        await tester.pumpAndSettle();
      }
    }

    // Advances the check-off flow (write → reload → slot mount)
    // in small fake-clock steps and stops the FIRST time the
    // slide-away slot is on screen with its slide part-way through
    // — still mid-flight. Returns the slide offset observed at
    // that moment (null when the slot never appeared).
    Future<double?> pumpUntilSlide(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        final slot = find.byKey(const Key('slide-away-slot'));
        if (slot.evaluate().isNotEmpty) {
          final transition = tester.widget<SlideTransition>(
              find.byKey(const Key('slide-away-transition')));
          final dx = transition.position.value.dx;
          if (dx > 0) return dx;
        }
      }
      return null;
    }

    testWidgets('check-off slides away: the slide slot appears '
        'with the row sliding right and no dust overlay ever, the '
        'item leaves the view, remaining rows stay and the section '
        'stays expanded', (tester) async {
      await pumpMotionCard(tester,
          client: habitFixture(second: true).client);
      expect(find.text('Stretch'), findsOneWidget);
      expect(find.text('Meditate'), findsOneWidget);
      await tester.ensureVisible(find.text('Stretch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.radio_button_unchecked).first);
      final midDx = await pumpUntilSlide(tester);
      // The slot is up and the row is part-way out: offset strictly
      // between resting and fully off (slides right, toward +1).
      expect(find.byKey(const Key('slide-away-slot')), findsOneWidget);
      expect(midDx, isNotNull);
      expect(midDx!, greaterThan(0));
      expect(midDx, lessThan(1));
      // The exiting row is still the one rendering 'Stretch',
      // and the dust overlay NEVER appears.
      expect(find.text('Stretch'), findsOneWidget);
      expect(find.byKey(const Key('dust-particles')), findsNothing);
      expect(find.text('Meditate'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('slide-away-slot')), findsNothing);
      expect(find.byKey(const Key('dust-particles')), findsNothing);
      expect(find.text('Stretch'), findsNothing);
      expect(find.text('Meditate'), findsOneWidget);
      // Not the last item — the section stays open (founder rule).
      expect(find.text("Today's Plan"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('checking the LAST remaining item: the sheet '
        'stays open after the slide finishes (home redesign — no '
        'in-place section, no auto-collapse)', (tester) async {
      await pumpMotionCard(tester, client: habitFixture().client);
      await tester.ensureVisible(find.text('Stretch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.radio_button_unchecked));
      final midDx = await pumpUntilSlide(tester);
      expect(midDx, isNotNull);
      expect(find.byKey(const Key('slide-away-slot')), findsOneWidget);
      expect(find.text("Today's Plan"), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Stretch'), findsNothing);
      // The sheet remains open on its plan section, which now
      // shows the completed message.
      expect(find.text("Today's Plan"), findsOneWidget);
      expect(find.text('Everything planned for today is complete'),
          findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reduced motion: instant removal, no slide slot; '
        'the sheet stays open (home redesign)', (tester) async {
      await pumpMotionCard(tester,
          client: habitFixture().client, disableAnimations: true);
      await scrollSheetTo(tester, find.text('Stretch'));
      await tester.tap(find.byIcon(Icons.radio_button_unchecked));
      // Two frames: the vanish setStates the card, and the sheet
      // rebuilds on the post-frame tick that setState schedules.
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('slide-away-slot')), findsNothing);
      expect(find.byKey(const Key('dust-particles')), findsNothing);
      expect(find.text('Stretch'), findsNothing);
      expect(find.text("Today's Plan"), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('reduced motion: a non-final check-off stays '
        'expanded with the remaining rows present', (tester) async {
      await pumpMotionCard(tester,
          client: habitFixture(second: true).client,
          disableAnimations: true);
      await scrollSheetTo(tester, find.text('Stretch'));
      await tester.tap(find.byIcon(Icons.radio_button_unchecked).first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('slide-away-slot')), findsNothing);
      expect(find.byKey(const Key('dust-particles')), findsNothing);
      expect(find.text('Stretch'), findsNothing);
      expect(find.text('Meditate'), findsOneWidget);
      expect(find.text("Today's Plan"), findsOneWidget);
    });

    testWidgets('persisted state after an ANIMATED check-off is '
        'identical to a non-animated one', (tester) async {
      // The habit check-off's persisted state is the posted log
      // entry (Round 41) — the plan-store blob carries nothing
      // for a habit — so identity across animation modes is the
      // posted entry's body + category.
      final animated = habitFixture();
      await pumpMotionCard(tester, client: animated.client);
      await tester.ensureVisible(find.text('Stretch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.radio_button_unchecked));
      await tester.pumpAndSettle();
      expect(animated.serverEntries, hasLength(1));
      expect(animated.serverEntries.single['body'],
          'Completed habit: Stretch');
      expect(animated.serverEntries.single['categoryId'], 4);

      // Close the sheet before the second scenario re-pumps the
      // card: pumpWidget updates the same MaterialApp, so the modal
      // route would otherwise survive into the second tree and the
      // 'Today Summary' tap would match both headers.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text("Today's Plan"), findsNothing);

      // Second scenario, second fake server under the same token:
      // drop the shared pull cache so its pre-check-off body is
      // read, not the first server's post-check-off cached body.
      TabsBackend.debugResetSharedCaches();
      final reduced = habitFixture();
      await pumpMotionCard(tester,
          client: reduced.client, disableAnimations: true);
      await scrollSheetTo(tester, find.text('Stretch'));
      await tester.tap(find.byIcon(Icons.radio_button_unchecked));
      await tester.pumpAndSettle();
      expect(
        reduced.serverEntries
            .map((e) => [e['body'], e['categoryId']])
            .toList(),
        animated.serverEntries
            .map((e) => [e['body'], e['categoryId']])
            .toList(),
      );
    });

    testWidgets('a second check-off mid-slide finalizes the '
        'first instantly and loses neither write', (tester) async {
      final fixture = habitFixture(second: true);
      await pumpMotionCard(tester, client: fixture.client);
      await tester.ensureVisible(find.text('Stretch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.radio_button_unchecked).first);
      final midDx = await pumpUntilSlide(tester);
      expect(midDx, isNotNull);
      expect(find.byKey(const Key('slide-away-slot')), findsOneWidget);
      // Second row's toggle is live while the first still slides.
      // (.last: the exiting slot still renders the first row's —
      // inert — toggle icon ahead of it in the tree.)
      await tester.tap(find.byIcon(Icons.radio_button_unchecked).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Stretch'), findsNothing);
      expect(find.text('Meditate'), findsNothing);
      // Both writes landed — exactly one entry per habit.
      expect(
        fixture.serverEntries.map((e) => e['body']).toSet(),
        {'Completed habit: Stretch', 'Completed habit: Meditate'},
      );
      expect(fixture.serverEntries, hasLength(2));
    });

    testWidgets('med Take slides the dose row away after posting '
        'the entry; Skip on another med does the same',
        (tester) async {
      final posted = <String>[];
      // Stateful: posted entries land in the pull (R41 derives the
      // dose state from them, so the reload must see them).
      final serverEntries = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': serverEntries
                  .map((e) => {
                        'id': '${e['id']}',
                        'categoryId': '${e['categoryId']}',
                        'body': e['body'],
                        'chips': e['chips'],
                        'manualText': e['manualText'],
                        'timestamp': '${e['timestamp']}',
                        'updatedAt': '${e['timestamp']}',
                      })
                  .toList(),
              'categories': [
                {'id': 1, 'name': 'Symptoms'},
                {'id': 8, 'name': 'Medication'},
              ],
              'profile': {
                'medications': jsonEncode([
                  {
                    'id': 'med-uuid-1',
                    'name': 'Ivabradine',
                    'dose': '7.5 mg',
                    'isPresent': true,
                    'isDeleted': false,
                  },
                  {
                    'id': 'med-uuid-2',
                    'name': 'Pyridostigmine',
                    'dose': '60 mg',
                    'isPresent': true,
                    'isDeleted': false,
                  },
                ]),
                'reminders': '[]',
              },
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response(jsonEncode({'habits': []}), 200);
        }
        if (request.url.path == '/api/sync/entries') {
          posted.add(request.body);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final e in (body['entries'] as List)) {
            final row = e as Map<String, dynamic>;
            serverEntries.removeWhere((s) => s['id'] == row['id']);
            serverEntries.add(row);
          }
          return http.Response('{"success":true}', 200);
        }
        return http.Response('{}', 404);
      });
      await pumpMotionCard(tester, client: client);
      expect(find.text('Ivabradine'), findsOneWidget);
      await tester.ensureVisible(find.text('Ivabradine'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Take Medication').first);
      await bridgeRealAsync(tester);
      await tester.pumpAndSettle();
      expect(posted, isNotEmpty);
      expect(find.text('Ivabradine'), findsNothing);
      expect(find.text('Pyridostigmine'), findsOneWidget);
      // Skip resolves the second dose the same way. Home
      // redesign: the sheet stays open (no section to collapse).
      await tester.ensureVisible(find.text('Pyridostigmine'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Skip Medication'));
      await bridgeRealAsync(tester);
      await tester.pumpAndSettle();
      expect(find.text('Pyridostigmine'), findsNothing);
      expect(find.text("Today's Plan"), findsOneWidget);
      // R41: each check-off left exactly one entry — the take in
      // its "Took …" shape, the skip-from-pending directly in the
      // corrected shape.
      expect(serverEntries.map((e) => e['body']).toList(), [
        'Took Ivabradine 7.5 mg',
        '[Corrected to Skipped] Took Pyridostigmine 60 mg',
      ]);
      expect(tester.takeException(), isNull);
    });

    test('source scan: no dust effect remains in the card', () {
      // Founder directive (Oct 20, 2026): the check-off
      // disintegration effect is REMOVED, not just unrendered —
      // no particle model, painter, snapshot capture, or dust
      // naming may survive in the card's source.
      final source = File('lib/src/features/home/today_summary_card.dart')
          .readAsStringSync()
          .toLowerCase();
      expect(source, isNot(contains('dust')));
      expect(source, isNot(contains('particle')));
      expect(source, isNot(contains('disintegrat')));
    });
  });

  group('Vera R35 re-review — account binding fixes', () {
    TodayPlanData veraPlan(String medName) => buildTodayPlan(
          medications: [
            SummaryMedication(key: 'k', name: medName, dose: '1'),
          ],
          reminders: const [],
          habits: const [],
          localState: const TodayPlanLocalState(),
          entries: const [],
          medicationCategoryId: null,
          now: _now,
        );

    List<TrendComparison> veraTrends() => buildTrendComparisons(
          sleepMinutesByDate: const {},
          restingHrByDate: const {},
          symptomLogCount: 2,
          todayStr: _today,
        );

    /// Points the REAL store singletons back at genuine secure
    /// storage after a test that faked them (the logout-hook tests
    /// below exercise the production singletons on purpose).
    void restoreSingletonStorage() {
      const storage = FlutterSecureStorage();
      TodaySummaryCache.instance.debugSetStore(
        read: (k) => storage.read(key: k),
        write: (k, v) => storage.write(key: k, value: v),
        delete: (k) => storage.delete(key: k),
      );
      TodaySummaryCache.instance.debugReset();
      TodayPlanStore.instance.debugSetStore(
        read: (k) => storage.read(key: k),
        write: (k, v) => storage.write(key: k, value: v),
        delete: (k) => storage.delete(key: k),
      );
    }

    // ── BLOCKING 1: null-email loads/writes vs an owned blob ──────

    test('cache: null-email load never serves a known account\'s '
        'blob (memory + disk paths) and never wipes it', () async {
      final mem = MemoryStore();
      final cache = cacheWith(mem);
      await cache.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: veraTrends());
      // Memory path: the warmed instance itself must refuse.
      expect(await cache.load(email: null, todayStr: _today), isNull);
      // Disk path: a cold instance over the same disk.
      final cold = cacheWith(mem);
      expect(await cold.load(email: null, todayStr: _today), isNull);
      // No wipe and no memory poisoning: the owner's own load still
      // returns everything.
      expect(mem.map.containsKey(TodaySummaryCache.storageKey), isTrue);
      final own = await cold.load(email: 'a@x.com', todayStr: _today);
      expect(own?.plan.items.single.title, 'CachedMed');
      expect(own?.trends.single.metricName, 'Symptom Logs');
    });

    test('cache: null-email save cannot re-stamp or overwrite a '
        'known account\'s blob', () async {
      final mem = MemoryStore();
      final seeder = cacheWith(mem);
      await seeder.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: veraTrends());
      // Owner known from MEMORY (same instance, null email now).
      await seeder.save(
          email: null,
          todayStr: _today,
          plan: veraPlan('OtherMed'),
          trends: const []);
      // Owner known only from the DISK stamp (cold instance).
      final cold = cacheWith(mem);
      await cold.save(
          email: null,
          todayStr: _today,
          plan: veraPlan('OtherMed'),
          trends: const []);
      final blob = jsonDecode(mem.map[TodaySummaryCache.storageKey]!)
          as Map<String, dynamic>;
      expect(blob['ownerEmail'], 'a@x.com');
      final own =
          await cacheWith(mem).load(email: 'a@x.com', todayStr: _today);
      expect(own?.plan.items.single.title, 'CachedMed');
    });

    test('plan store: null-email load returns empty and never wipes',
        () async {
      final mem = MemoryStore();
      final store = planStoreWith(mem);
      await store.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);
      await store.setMedAction(
          email: 'a@x.com',
          todayStr: _today,
          medKey: 'k',
          slot: 'Daily',
          status: DoseStatus.taken);
      final anon = await store.load(email: null, todayStr: _today);
      expect(anon.completedReminderIds, isEmpty);
      expect(anon.medActions, isEmpty);
      expect(mem.map.containsKey(TodayPlanStore.storageKey), isTrue);
      final own = await store.load(email: 'a@x.com', todayStr: _today);
      expect(own.completedReminderIds, {7});
      expect(own.medActions['k|Daily'], DoseStatus.taken);
    });

    test('plan store: null-email write cannot re-stamp or overwrite '
        'a known account\'s blob', () async {
      final mem = MemoryStore();
      final store = planStoreWith(mem);
      await store.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);
      await store.setReminderCompleted(
          email: null, todayStr: _today, reminderId: 99, completed: true);
      final blob = jsonDecode(mem.map[TodayPlanStore.storageKey]!)
          as Map<String, dynamic>;
      expect(blob['ownerEmail'], 'a@x.com');
      expect(blob['completedReminderIds'], [7]);
      final own = await store.load(email: 'a@x.com', todayStr: _today);
      expect(own.completedReminderIds, {7});
    });

    test('loader: offline fallback with an unreadable (null) session '
        'email shows an empty summary — no cached meds or trends',
        () async {
      final cacheMem = MemoryStore();
      final cache = cacheWith(cacheMem);
      await cache.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: veraTrends());
      final failing =
          MockClient((_) async => http.Response('{"error":"down"}', 500));
      // Token present but the email read yields null — the exact
      // transient state Vera's BLOCKING 1 is about.
      final session = FakeSessionStore()..token = 'tok';
      final loader = TodaySummaryLoader(
        backend: TabsBackend(client: failing, sessionStore: session),
        hc: FakeSummaryHc(),
        planStore: planStoreWith(MemoryStore()),
        cache: cache,
        sessionStore: session,
      );
      final data = await loader.load(now: _now);
      expect(data.fromCache, isFalse);
      expect(data.plan.summaryText, 'No plans recorded today');
      expect(data.plan.items, isEmpty);
      expect(data.trends, isEmpty);
    });

    // ── HIGH 2: owner-mismatch enforcement + logout hooks ─────────

    test('clearIfOwnerMismatch: foreign owner wiped, same owner '
        'kept (summary cache, memory + cold-disk paths)', () async {
      final mem = MemoryStore();
      final cache = cacheWith(mem);
      await cache.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: veraTrends());
      // Unreadable email enforces nothing.
      expect(await cache.clearIfOwnerMismatch(null), isFalse);
      expect(mem.map.containsKey(TodaySummaryCache.storageKey), isTrue);
      // Same owner: everything kept (a re-login must not destroy
      // the last-known summary the offline fallback depends on).
      expect(await cache.clearIfOwnerMismatch('a@x.com'), isFalse);
      expect(
          await cache.load(email: 'a@x.com', todayStr: _today), isNotNull);
      // Foreign owner: wiped.
      expect(await cache.clearIfOwnerMismatch('b@x.com'), isTrue);
      expect(mem.map.containsKey(TodaySummaryCache.storageKey), isFalse);
      expect(await cache.load(email: 'a@x.com', todayStr: _today), isNull);
      // Cold-memory path: the blob's disk stamp decides.
      final mem2 = MemoryStore();
      await cacheWith(mem2).save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: const []);
      final coldCache = cacheWith(mem2);
      expect(await coldCache.clearIfOwnerMismatch('b@x.com'), isTrue);
      expect(mem2.map.containsKey(TodaySummaryCache.storageKey), isFalse);
    });

    test('clearIfOwnerMismatch: foreign owner wiped, same owner '
        'kept (plan store)', () async {
      final mem = MemoryStore();
      final store = planStoreWith(mem);
      await store.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);
      expect(await store.clearIfOwnerMismatch(null), isFalse);
      expect(await store.clearIfOwnerMismatch('a@x.com'), isFalse);
      expect(
          (await store.load(email: 'a@x.com', todayStr: _today))
              .completedReminderIds,
          {7});
      expect(await store.clearIfOwnerMismatch('b@x.com'), isTrue);
      expect(mem.map.containsKey(TodayPlanStore.storageKey), isFalse);
    });

    test('logout wipe (AccountActions.clearDefaultCaches) empties '
        'both Today Summary stores', () async {
      final cacheMem = MemoryStore();
      final planMem = MemoryStore();
      TodaySummaryCache.instance.debugSetStore(
          read: cacheMem.read, write: cacheMem.write, delete: cacheMem.delete);
      TodayPlanStore.instance.debugSetStore(
          read: planMem.read, write: planMem.write, delete: planMem.delete);
      addTearDown(restoreSingletonStorage);
      await TodaySummaryCache.instance.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: veraTrends());
      await TodayPlanStore.instance.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);
      await AccountActions.clearDefaultCaches();
      expect(cacheMem.map.containsKey(TodaySummaryCache.storageKey),
          isFalse);
      expect(planMem.map.containsKey(TodayPlanStore.storageKey), isFalse);
      expect(
          await TodaySummaryCache.instance
              .load(email: 'a@x.com', todayStr: _today),
          isNull);
      expect(
          (await TodayPlanStore.instance
                  .load(email: 'a@x.com', todayStr: _today))
              .completedReminderIds,
          isEmpty);
    });

    test('logout wipe is fault-isolated: a throwing plan-store '
        'delete does not block the summary cache clear', () async {
      final cacheMem = MemoryStore();
      final planMem = MemoryStore();
      TodaySummaryCache.instance.debugSetStore(
          read: cacheMem.read, write: cacheMem.write, delete: cacheMem.delete);
      TodayPlanStore.instance.debugSetStore(
        read: planMem.read,
        write: planMem.write,
        delete: (_) async => throw StateError('storage gone'),
      );
      addTearDown(restoreSingletonStorage);
      await TodaySummaryCache.instance.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: veraTrends());
      await TodayPlanStore.instance.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);
      // Must complete without throwing, and the healthy store's
      // clear must still land.
      await AccountActions.clearDefaultCaches();
      expect(cacheMem.map.containsKey(TodaySummaryCache.storageKey),
          isFalse);
    });

    testWidgets('session expiry (AppFlow) empties both Today Summary '
        'stores; the previous account\'s summary never renders',
        (tester) async {
      final cacheMem = MemoryStore();
      final planMem = MemoryStore();
      TodaySummaryCache.instance.debugSetStore(
          read: cacheMem.read, write: cacheMem.write, delete: cacheMem.delete);
      TodayPlanStore.instance.debugSetStore(
          read: planMem.read, write: planMem.write, delete: planMem.delete);
      addTearDown(restoreSingletonStorage);
      addTearDown(() => TabsBackend.onSessionExpired = null);
      // The previous account's summary + plan state sit on device.
      await TodaySummaryCache.instance.save(
          email: 'a@x.com',
          todayStr: _today,
          plan: veraPlan('CachedMed'),
          trends: veraTrends());
      await TodayPlanStore.instance.setReminderCompleted(
          email: 'a@x.com', todayStr: _today, reminderId: 7, completed: true);

      final onboardingMap = <String, String>{};
      final store = FakeSessionStore()
        ..token = 'fake-access'
        ..refreshToken = 'fake-refresh'
        ..email = 'b@x.com';
      await tester.pumpWidget(MaterialApp(
        home: AppFlow(
          authApi: AuthApiClient(
              client:
                  MockClient((_) async => http.Response('{}', 200))),
          sessionStore: store,
          onboardingStore: OnboardingStore.withStorage(
            read: (k) async => onboardingMap[k],
            write: (k, v) async => onboardingMap[k] = v,
            delete: (k) async => onboardingMap.remove(k),
          ),
          weatherApi: WeatherApiClient(
              client: MockClient((_) async => http.Response(
                  '{"current":{"temperature_2m":61.0,'
                  '"weather_code":2,"is_day":1}}',
                  200))),
        ),
      ));
      // Past the splash (3900ms opening + 550ms exit).
      await tester.pump(const Duration(milliseconds: 3900));
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump();
      expect(find.byType(HomeScreen), findsOneWidget);
      // Home knows the active account before the first frame. The
      // previous account's cached subtitle must stay hidden.
      expect(find.text('1 item remaining'), findsNothing);

      // The backend wrapper clears the session store BEFORE firing
      // this callback in production; mirror that order here.
      await store.clear();
      TabsBackend.onSessionExpired?.call();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(cacheMem.map.containsKey(TodaySummaryCache.storageKey),
          isFalse);
      expect(planMem.map.containsKey(TodayPlanStore.storageKey), isFalse);

      // V-2 drain (correction round): Home's snapshot capture now
      // bounds every Health Connect read at 30 s
      // (HealthConnectService.readTimeout); this harness leaves
      // the bridge channel unmocked, so the reads pend and each
      // bound must elapse before the fake-async teardown accepts
      // the test. All assertions above are already final.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(seconds: 30));
      }
    });
  });
}
