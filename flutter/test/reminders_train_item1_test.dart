import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/summary_completeness.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';

/// Reminders train, item 1 (Dec 1, 2026): reminders are
/// notifications only. They produce NO Daily Summary plan items,
/// count toward NO remaining/overdue/completion math, and — per
/// Juno's binding §1.4 ruling — the plan attestation's
/// `remindersResolved` flag is INERT: a day whose only unresolved
/// element is a reminder still completes. Stored plan blobs that
/// contain reminder items (written by older builds) must still
/// parse (stored-state compatibility).
void main() {
  final now = DateTime(2026, 11, 30, 9, 0);

  TodayPlanData build({
    required bool withReminder,
    List<QuickLogEntry> entries = const [],
  }) =>
      buildTodayPlan(
        medications: const [
          SummaryMedication(key: 'k1', name: 'Ivabradine', dose: '7.5mg'),
        ],
        reminders: withReminder
            ? const [
                SummaryReminder(
                  id: 9,
                  title: 'Take meds',
                  fixedHour: 10,
                  fixedMinute: 0,
                  isEnabled: true,
                ),
              ]
            : const [],
        habits: [
          HabitDto(id: 'h1', title: 'Stretch', logs: const []),
        ],
        localState: const TodayPlanLocalState(),
        entries: entries,
        medicationCategoryId: '8',
        now: now,
      );

  group('plan math — reminders contribute nothing', () {
    test('an enabled reminder in the inputs yields NO reminder '
        'item, and every count is identical to the same plan '
        'without the reminder', () {
      final withR = build(withReminder: true);
      final withoutR = build(withReminder: false);
      expect(
        withR.items.where((i) => i.kind == PlanItemKind.reminder),
        isEmpty,
      );
      expect(withR.items.map((i) => i.title).toList(),
          withoutR.items.map((i) => i.title).toList());
      expect(withR.plannedCount, withoutR.plannedCount);
      expect(withR.remainingCount, withoutR.remainingCount);
      expect(withR.overdueCount, withoutR.overdueCount);
      expect(withR.summaryText, withoutR.summaryText);
      // The med + habit are the whole plan.
      expect(withR.plannedCount, 2);
      expect(withR.remainingCount, 2);
    });

    test('a reminder alone plans nothing at all', () {
      final data = buildTodayPlan(
        medications: const [],
        reminders: const [
          SummaryReminder(
            id: 9,
            title: 'Take meds',
            fixedHour: 8, // would have been "overdue" natively
            fixedMinute: 0,
            isEnabled: true,
          ),
        ],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: const [],
        medicationCategoryId: '8',
        now: now,
      );
      expect(data.items, isEmpty);
      expect(data.plannedCount, 0);
      expect(data.remainingCount, 0);
      expect(data.overdueCount, 0);
      expect(data.summaryText, 'No plans recorded today');
    });
  });

  group('stored-state compatibility', () {
    test('a stored plan blob containing a reminder item still '
        'parses, with its reminder fields intact', () {
      const stored = TodayPlanData(
        items: [
          TodayPlanItem(
            kind: PlanItemKind.reminder,
            id: 'rem_9',
            title: 'Take meds',
            timeDisplay: '10:00',
            isCompleted: false,
            reminderId: 9,
            reminderHour: 10,
            reminderMinute: 0,
          ),
        ],
        plannedCount: 1,
        remainingCount: 1,
        overdueCount: 0,
        summaryText: '1 item remaining',
      );
      final parsed = TodayPlanData.fromJson(
        jsonDecode(jsonEncode(stored.toJson())) as Map<String, dynamic>,
      );
      expect(parsed, isNotNull);
      final item = parsed!.items.single;
      expect(item.kind, PlanItemKind.reminder);
      expect(item.reminderId, 9);
      expect(item.reminderHour, 10);
      expect(item.reminderMinute, 0);
      // The badge rule on a parsed stored item is unchanged
      // (minute precision).
      expect(item.isOverdue(DateTime(2026, 11, 30, 9, 59)), isFalse);
      expect(item.isOverdue(DateTime(2026, 11, 30, 10, 1)), isTrue);
    });
  });

  group('cache-load strip — a pre-upgrade cached blob never '
      'renders a reminder row (delta fix)', () {
    test('a cached blob JSON containing a reminder item loads '
        'with ZERO reminder items; fromJson parse-compat is '
        'untouched', () async {
      const stored = TodayPlanData(
        items: [
          TodayPlanItem(
            kind: PlanItemKind.medication,
            id: 'med_k1_Daily',
            title: 'Ivabradine',
            timeDisplay: 'Daily',
            isCompleted: false,
          ),
          TodayPlanItem(
            kind: PlanItemKind.reminder,
            id: 'rem_9',
            title: 'Take meds',
            timeDisplay: '10:00',
            isCompleted: false,
            reminderId: 9,
            reminderHour: 10,
            reminderMinute: 0,
          ),
        ],
        plannedCount: 2,
        remainingCount: 2,
        overdueCount: 0,
        summaryText: '2 items remaining',
      );
      // Parse compatibility stays: fromJson alone still surfaces
      // the reminder item exactly as stored.
      final parsedOnly = TodayPlanData.fromJson(
        jsonDecode(jsonEncode(stored.toJson()))
            as Map<String, dynamic>,
      );
      expect(
        parsedOnly!.items
            .where((i) => i.kind == PlanItemKind.reminder),
        hasLength(1),
      );

      final mem = <String, String>{};
      final cache = TodaySummaryCache.testInstance();
      cache.debugSetStore(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      mem[TodaySummaryCache.storageKey] = jsonEncode({
        'ownerEmail': 'a@x.com',
        'date': '2026-11-30',
        'plan': stored.toJson(),
        'trends': const [],
      });
      final loaded =
          await cache.load(email: 'a@x.com', todayStr: '2026-11-30');
      expect(loaded, isNotNull);
      expect(
        loaded!.plan.items
            .where((i) => i.kind == PlanItemKind.reminder),
        isEmpty,
        reason: 'the materialized cached plan carries no '
            'reminder rows for the card to render or toggle',
      );
      expect(loaded.plan.items.map((i) => i.title), ['Ivabradine']);
      // The synchronous snapshot path materializes the same
      // stripped plan.
      final snap =
          cache.snapshot(email: 'a@x.com', todayStr: '2026-11-30');
      expect(
        snap!.plan.items
            .where((i) => i.kind == PlanItemKind.reminder),
        isEmpty,
      );
    });
  });

  group('attestation — remindersResolved is inert (Juno §1.4)', () {
    // A feeling day whose plan is fully resolved on the legs that
    // still count (medications + habits) and EMPTY (nothing
    // planned), plus a feeling check-in. The profile for this
    // account has meds + habits but NO `reminders` field at all,
    // so its attestation carries remindersResolved: false.
    // (dayStart 04:00 = the feeling-day boundary the completeness
    // harness uses; the check-in stands inside that window.)
    final dayStart = DateTime(2026, 11, 30, 4, 0);
    final checkIn = QuickLogEntry(
      id: '100',
      categoryId: '6',
      body: 'Feeling: 4/5 Today',
      chips: jsonEncode(const [feelingCheckInTag]),
      manualText: '',
      timestamp: DateTime(2026, 11, 30, 9).millisecondsSinceEpoch,
    );

    bool complete(PlanAttestation attestation) => isSummaryComplete(
          feelingDayStart: dayStart,
          attestedPlan: AttestedPlan(
            plan: TodayPlanData.empty,
            attestation: attestation,
          ),
          entries: [checkIn],
          moodCategoryId: '6',
        );

    test('a day whose ONLY unresolved element is the reminder '
        'input still completes (meds + habits resolved, check-in '
        'present)', () {
      expect(
        complete(const PlanAttestation(
          medicationsResolved: true,
          remindersResolved: false, // no `reminders` field at all
          habitsResolved: true,
        )),
        isTrue,
      );
    });

    test('PlanAttestation.resolved does not consult '
        'remindersResolved in either direction', () {
      expect(
        const PlanAttestation(
          medicationsResolved: true,
          remindersResolved: false,
          habitsResolved: true,
        ).resolved,
        isTrue,
      );
      expect(
        const PlanAttestation(
          medicationsResolved: true,
          remindersResolved: true,
          habitsResolved: true,
        ).resolved,
        isTrue,
      );
    });

    test('medications unresolved still blocks completion '
        '(the surviving legs still gate)', () {
      expect(
        complete(const PlanAttestation(
          medicationsResolved: false,
          remindersResolved: true,
          habitsResolved: true,
        )),
        isFalse,
      );
      expect(
        complete(const PlanAttestation(
          medicationsResolved: true,
          remindersResolved: true,
          habitsResolved: false,
        )),
        isFalse,
      );
    });
  });
}
